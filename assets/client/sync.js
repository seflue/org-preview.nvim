// Scroll sync: Neovim's cursor on the page, and the reader's scrolling and
// selections back to Neovim.
import { CURSOR_SHAPE, followBoard } from './diagrams.js';
import { anchorAt, cursorBox, drawingAt, middle, rangeBox, readingAt, shapesAt, viewY } from './places.js';
import { es, post } from './server.js';

const main = document.getElementById('org-preview-root');
// Neovim's cursor: the page scrolls so its place (see places.js) sits at the
// same relative height of the viewport as the cursor in its window, and a
// bar in the left margin marks the spot, as high as the line. syncOn is false while sync is off;
// the page then neither moves nor sends anything.
const cursorMarker = document.getElementById('org-preview-cursor');
let syncOn = true;
export const syncing = () => syncOn;
// Gives the box of the place under the marker, null before the first one.
let markedBox = null;
// scrollY right after a scroll the page made itself. A scroll event that
// still reports it is that scroll's echo, not the reader's.
let syncScrollY = null;
const scrollCausedBySync = () => scrollY === syncScrollY;
const scrollPage = y => {
  scrollTo({ top: y, behavior: 'instant' });
  syncScrollY = scrollY;
};
// Neovim's last message, null once the marker follows a selection instead.
let place = null;
// Whether the page still shows what Neovim asked for: false from the
// reader's next input on.
let neovimLeads = false;
// Lights up the shapes under the cursor in a d2 diagram.
let lit = [];
const lightShapes = () => {
  for (const g of lit) g.classList.remove(CURSOR_SHAPE);
  lit = syncOn && place ? shapesAt(place) : [];
  for (const g of lit) g.classList.add(CURSOR_SHAPE);
};
const placeMarker = box => {
  cursorMarker.style.top = middle(box) + 'px';
  cursorMarker.style.height = box.bottom - box.top + 'px';
  cursorMarker.style.left = main.getBoundingClientRect().left + scrollX - 12 + 'px';
};
// The text moves under the marker without a word from Neovim: the sidebar or
// the theme changes, the window gets narrower, a late diagram arrives. The
// marker goes along. When the whole page is laid out anew (hold), a marker in
// view also keeps its height in the window; otherwise the page does not
// scroll, so a diagram stays under the mouse that switches its board.
let markerDue = false;
let holdDue = false;
// The marker's height in the window, 0 to 1 in view, after the last scroll. A
// scroll the layout causes does not count: it comes while markerDue is set.
let markedRatio = null;
const noteRatio = () => { markedRatio = (parseFloat(cursorMarker.style.top) - scrollY) / innerHeight; };
const followLayout = hold => {
  if (!markedBox || !syncOn) return;
  holdDue ||= hold;
  if (markerDue) return;
  markerDue = true;
  requestAnimationFrame(() => {
    const held = holdDue && markedRatio >= 0 && markedRatio <= 1;
    markerDue = holdDue = false;
    if (!syncOn) return;
    const box = markedBox();
    placeMarker(box);
    if (held) scrollPage(middle(box) - markedRatio * innerHeight);
  });
};
addEventListener('resize', () => followLayout(true));
new ResizeObserver(() => followLayout(false)).observe(main);
// The sidebar (on <body>) can shift <main> without a change of its size; the
// theme is on <html>.
for (const el of [document.body, document.documentElement]) {
  new MutationObserver(() => followLayout(true)).observe(el, { attributes: true });
}
// In a drawn diagram the source and the picture run in different orders. The
// page keeps still there and scrolls only as far as it must to show the
// whole block or, if that is higher than the window, the shape.
const MARGIN = 16;
const intoView = ({ top, bottom, around }) => {
  const box = around.bottom - around.top + 2 * MARGIN <= innerHeight ? around : { top, bottom };
  const edges = [box.top - MARGIN, box.bottom + MARGIN - innerHeight].sort((a, b) => a - b);
  return Math.min(Math.max(scrollY, edges[0]), edges[1]);
};
const follow = () => {
  const box = markedBox();
  if (neovimLeads) {
    scrollPage(box.around ? intoView(box) : middle(box) - place.ratio * innerHeight);
    if (place.board) followBoard(drawingAt(place), place.board);
  }
  placeMarker(box);
  lightShapes();
  noteRatio();
};
es.addEventListener('sync', e => {
  const s = JSON.parse(e.data);
  syncOn = s.on;
  cursorMarker.hidden = !s.on;
  place = s.on ? s : null;
  if (!s.on) return lightShapes();
  markedBox = () => cursorBox(s);
  // scroll: false while the page leads (see init.lua): only the marker moves.
  neovimLeads = s.scroll !== false;
  follow();
});
// A diagram, or another board of it, was drawn.
main.addEventListener('org-preview-drawn', e => {
  if (syncOn && place && drawingAt(place) === e.target) follow();
});
// A click on the page led somewhere, also with sync off: to a view the page
// had before (Back, Forward), or to a place, shown in the upper quarter.
es.addEventListener('reveal', e => {
  const { view, place } = JSON.parse(e.data);
  scrollPage(view ? viewY(view) : middle(cursorBox(place)) - innerHeight / 4);
});
// The reader's scrolling goes to Neovim as the anchor at the height of the
// viewport that matches how far the page is scrolled: its top at the start,
// its middle halfway, its bottom at the end. Neovim shows that line at the
// same height of its window, so both are at the start together. Scrolls the
// page made for Neovim are not sent back, nor are those the layout made
// (a patch, late diagrams): only a scroll soon after the reader's own
// input, or while a button is held (the scrollbar), counts.
let lastInput = -Infinity;
let pointerHeld = false;
const noteInput = () => {
  lastInput = performance.now();
  neovimLeads = false;
  // From now on a scroll is the reader's, also back to the same height.
  syncScrollY = null;
};
for (const type of ['wheel', 'keydown', 'touchmove']) addEventListener(type, noteInput, { passive: true });
addEventListener('pointerdown', () => { pointerHeld = true; noteInput(); });
addEventListener('pointerup', () => { pointerHeld = false; noteInput(); });
addEventListener('pointercancel', () => { pointerHeld = false; });
const readerScrolled = () => pointerHeld || performance.now() - lastInput < 500;
let scrollTimer = null;
addEventListener('scroll', () => {
  if (markedBox && !markerDue) noteRatio();
  if (!syncOn || scrollCausedBySync() || !readerScrolled() || scrollTimer) return;
  scrollTimer = setTimeout(() => {
    scrollTimer = null;
    if (!syncOn || scrollCausedBySync()) return;
    const range = document.documentElement.scrollHeight - innerHeight;
    const ratio = range > 0 ? Math.min(Math.max(scrollY / range, 0), 1) : 0;
    post('scroll', { ratio, ...readingAt(scrollY + ratio * innerHeight) }).catch(() => {});
  }, 100);
});
// A selection goes to Neovim as the anchor of its first line, with the text;
// the cursor lands there. Neovim does not scroll the page for it, so the
// marker moves here. Link clicks and selections outside the text are left.
document.addEventListener('mouseup', e => {
  const sel = getSelection();
  if (!syncOn || e.target.closest('a') || sel.isCollapsed || !sel.toString().trim()) return;
  const range = sel.getRangeAt(0).cloneRange();
  if (!main.contains(range.startContainer) || range.startContainer.parentElement?.closest('#TOC')) return;
  const y = scrollY + range.getBoundingClientRect().top;
  const anchor = anchorAt(y);
  place = null;
  lightShapes();
  // The range moves with its text, also after the reader drops the selection.
  // An update can remove the text; then the anchor is what is left.
  markedBox = () => range.getClientRects().length ? rangeBox(range) : cursorBox(anchor);
  placeMarker(markedBox());
  noteRatio();
  post('select', { ...anchor, text: sel.toString().slice(0, 500) }).catch(() => {});
});
