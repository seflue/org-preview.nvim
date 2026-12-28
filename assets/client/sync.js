// Scroll sync: Neovim's cursor on the page, and the reader's scrolling and
// selections back to Neovim.
import { es, post } from './server.js';
import { longestRun, wordsIn } from './words.js';

const main = document.getElementById('org-preview-root');
// Neovim's cursor, as an anchor (see sync.lua): the index of the heading it
// lies under (0 = before the first) and the fraction of that section above
// it. The page scrolls so the anchor sits at the same relative height of the
// viewport as the cursor in its window, and a bar in the left margin marks
// the spot. syncOn is false while sync is off; the page then neither moves
// nor sends anything.
const cursorMarker = document.getElementById('org-preview-cursor');
let syncOn = true;
// scrollY right after a scroll the page made itself. A scroll event that
// still reports it is that scroll's echo, not the reader's.
let syncScrollY = null;
const scrollCausedBySync = () => scrollY === syncScrollY;
// Document y of the top of each section (0 = before the first heading) and
// of the end of the last one.
const sectionTops = () => {
  // Every heading pandoc writes has an id; a raw <h2> in an export block has none.
  const heads = [...main.querySelectorAll(':is(h1, h2, h3, h4, h5, h6)[id]')];
  return [main.getBoundingClientRect().top, ...heads.map(h => h.getBoundingClientRect().top),
          main.getBoundingClientRect().bottom].map(top => scrollY + top);
};
const anchorY = ({ index, fraction }) => {
  const tops = sectionTops();
  const i = Math.min(index, tops.length - 2);
  return tops[i] + fraction * (tops[i + 1] - tops[i]);
};
// The inverse: the anchor of document height y.
const yAnchor = y => {
  const tops = sectionTops();
  let index = 0;
  while (index < tops.length - 2 && tops[index + 1] <= y) index++;
  const height = tops[index + 1] - tops[index];
  return { index, fraction: height > 0 ? Math.min(Math.max((y - tops[index]) / height, 0), 1) : 0 };
};
// Every word the page shows in section `index` (see sectionTops), in order,
// with its text node: the heading, the TOC, hidden tabs and the MathML copy
// of formulas left out.
const headsWithId = () => [...main.querySelectorAll(':is(h1, h2, h3, h4, h5, h6)[id]')];
const sectionWords = index => {
  const heads = headsWithId();
  const start = heads[index - 1], end = heads[index];
  const words = [];
  const walk = document.createTreeWalker(main, NodeFilter.SHOW_TEXT);
  if (start) walk.currentNode = start;
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    if (end && (end.compareDocumentPosition(n) & Node.DOCUMENT_POSITION_FOLLOWING)) break;
    const el = n.parentElement;
    if ((start && start.contains(n)) || el.closest('#TOC, .katex-mathml') || !el.getClientRects().length) continue;
    for (const w of wordsIn(n.data)) words.push({ ...w, node: n });
  }
  return words;
};
// Document-y box of a word from sectionWords.
const wordBox = w => {
  const r = document.createRange();
  r.setStart(w.node, w.at);
  r.setEnd(w.node, w.at + w.word.length);
  const box = r.getBoundingClientRect();
  return { top: scrollY + box.top, bottom: scrollY + box.bottom };
};
// Where `want` (words from Neovim) sits in section `index`: the longest
// leading run of them that matches, the match nearest `near` y if several.
const findWords = (index, want, near) => {
  const words = sectionWords(index);
  let best = null;
  for (const j of longestRun(words, want)) {
    const box = wordBox(words[j]);
    if (!best || Math.abs(box.top - near) < Math.abs(best.top - near)) best = box;
  }
  return best;
};
// The y Neovim's cursor line has on the page: its words when they are
// found, the section fraction when not.
const cursorY = s => {
  const y = anchorY(s);
  if (s.heading) {
    const h = headsWithId()[s.index - 1];
    if (h) {
      const box = h.getBoundingClientRect();
      return scrollY + box.top + box.height / 2;
    }
  }
  const box = Array.isArray(s.words) && s.words.length ? findWords(s.index, s.words, y) : null;
  if (!box) return y;
  // A line the page does not show sits just before or after the words it lent.
  return s.near > 0 ? box.top : s.near < 0 ? box.bottom : (box.top + box.bottom) / 2;
};
// What the page shows at document height y in section `index`, for Neovim
// to find (see scroll in init.lua): the section's heading, or the words from
// there on. Where y falls on no text (an image, the space between blocks),
// `gap` says how far it lies from the text above to those words.
const readingAt = (index, y) => {
  const head = headsWithId()[index - 1];
  const headBottom = head ? scrollY + head.getBoundingClientRect().bottom : null;
  if (head && y <= headBottom) return { heading: true };
  const words = sectionWords(index);
  let lo = 0, hi = words.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (wordBox(words[mid]).bottom < y) lo = mid + 1; else hi = mid;
  }
  if (lo === words.length) return {};
  const text = words.slice(lo, lo + 8).map(w => w.word).join(' ');
  const next = wordBox(words[lo]);
  const above = lo > 0 ? wordBox(words[lo - 1]).bottom : headBottom ?? next.top;
  // Less than a line of space is the leading between two lines of text.
  if (next.top <= y || next.top - above <= next.bottom - next.top) return { text };
  return { text, gap: Math.min(Math.max((y - above) / (next.top - above), 0), 1) };
};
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
    const y = scrollY + ratio * innerHeight;
    const anchor = yAnchor(y);
    post('scroll', { ...anchor, ratio, ...readingAt(anchor.index, y) }).catch(() => {});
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
  post('select', { ...yAnchor(y), text: sel.toString().slice(0, 500) }).catch(() => {});
});
