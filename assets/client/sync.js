// Scroll sync: Neovim's cursor on the page, and the reader's scrolling and
// selections back to Neovim.
import { anchorAt, cursorY, readingAt } from './places.js';
import { es, post } from './server.js';

const main = document.getElementById('org-preview-root');
// Neovim's cursor: the page scrolls so its place (see places.js) sits at the
// same relative height of the viewport as the cursor in its window, and a
// bar in the left margin marks the spot. syncOn is false while sync is off; the page then neither moves
// nor sends anything.
const cursorMarker = document.getElementById('org-preview-cursor');
let syncOn = true;
// scrollY right after a scroll the page made itself. A scroll event that
// still reports it is that scroll's echo, not the reader's.
let syncScrollY = null;
const scrollCausedBySync = () => scrollY === syncScrollY;
const placeMarker = y => {
  cursorMarker.style.top = y + 'px';
  cursorMarker.style.left = main.getBoundingClientRect().left + scrollX - 12 + 'px';
};
es.addEventListener('sync', e => {
  const s = JSON.parse(e.data);
  syncOn = s.on;
  cursorMarker.hidden = !s.on;
  if (!s.on) return;
  const y = cursorY(s);
  // scroll: false moves the marker only, after Neovim moved its view.
  if (s.scroll !== false) {
    scrollTo({ top: y - s.ratio * innerHeight, behavior: 'instant' });
    syncScrollY = scrollY;
  }
  placeMarker(y);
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
const noteInput = () => { lastInput = performance.now(); };
for (const type of ['wheel', 'keydown', 'touchmove']) addEventListener(type, noteInput, { passive: true });
addEventListener('pointerdown', () => { pointerHeld = true; noteInput(); });
addEventListener('pointerup', () => { pointerHeld = false; noteInput(); });
addEventListener('pointercancel', () => { pointerHeld = false; });
const readerScrolled = () => pointerHeld || performance.now() - lastInput < 500;
let scrollTimer = null;
addEventListener('scroll', () => {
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
  const range = sel.getRangeAt(0);
  if (!main.contains(range.startContainer) || range.startContainer.parentElement?.closest('#TOC')) return;
  const y = scrollY + range.getBoundingClientRect().top;
  placeMarker(y);
  post('select', { ...anchorAt(y), text: sel.toString().slice(0, 500) }).catch(() => {});
});
