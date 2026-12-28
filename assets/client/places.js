// Places on the page: where something named by Neovim sits, and what the
// page shows at a height. Everything that turns a place in the document
// into a height or back goes through here.
//
// A place is an anchor (see sync.lua): the index of the heading it lies
// under (0 = before the first) and the fraction of that section above it.
// Words make it exact. Heights are document y.
import { longestRun, wordsIn } from './words.js';

const main = document.getElementById('org-preview-root');
// The document's headings, as outline.lua counts them. Every heading pandoc
// writes has an id; one of a previewed snippet and a raw <h2> in an export
// block have none.
const headings = () => [...main.querySelectorAll(':is(h1, h2, h3, h4, h5, h6)[id]')];
// The number of the heading a link of the table of contents leads to, 0 when
// it is none of the document's.
export const headingIndex = a =>
  headings().indexOf(document.getElementById(decodeURIComponent(a.hash.slice(1)))) + 1;
// Document y of the top of each section (0 = before the first heading) and
// of the end of the last one.
const sectionTops = () => {
  const { top, bottom } = main.getBoundingClientRect();
  return [top, ...headings().map(h => h.getBoundingClientRect().top), bottom].map(y => scrollY + y);
};
const anchorY = ({ index, fraction }) => {
  const tops = sectionTops();
  const i = Math.min(index, tops.length - 2);
  return tops[i] + fraction * (tops[i + 1] - tops[i]);
};
// The inverse: the anchor of document height y.
export const anchorAt = y => {
  const tops = sectionTops();
  let index = 0;
  while (index < tops.length - 2 && tops[index + 1] <= y) index++;
  const height = tops[index + 1] - tops[index];
  return { index, fraction: height > 0 ? Math.min(Math.max((y - tops[index]) / height, 0), 1) : 0 };
};
// What the viewport shows: the section at its top, and how far below the top
// of that section it starts, in pixels. That survives a change of height in
// the sections above, such as a diagram that is drawn late.
export const viewNow = () => {
  const { index } = anchorAt(scrollY);
  return { index, offset: scrollY - sectionTops()[index] };
};
// The scroll position that shows such a view again.
export const viewY = ({ index, offset }) => {
  const tops = sectionTops();
  return tops[Math.min(index, tops.length - 2)] + offset;
};
// Every word the page shows in section `index` (see sectionTops), in order,
// with its text node: the heading, the TOC, hidden tabs and the MathML copy
// of formulas left out.
const sectionWords = index => {
  const heads = headings();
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
  return rangeBox(r);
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
// The top and bottom of what a range shows, in document y.
export const rangeBox = range => {
  const { top, bottom } = range.getBoundingClientRect();
  return { top: scrollY + top, bottom: scrollY + bottom };
};
export const middle = ({ top, bottom }) => (top + bottom) / 2;
// The box of Neovim's cursor line on the page: all lines of a heading, or
// the line with the cursor's words. Without a height of its own (the section
// fraction, or the edge of the words it lent) top and bottom are the same.
export const cursorBox = s => {
  const y = anchorY(s);
  const point = at => ({ top: at, bottom: at });
  const h = s.heading && headings()[s.index - 1];
  if (h) {
    const text = document.createRange();
    text.selectNodeContents(h);
    return rangeBox(text);
  }
  const box = Array.isArray(s.words) && s.words.length ? findWords(s.index, s.words, y) : null;
  if (!box) return point(y);
  // A line the page does not show sits just before or after the words it lent.
  return s.near > 0 ? point(box.top) : s.near < 0 ? point(box.bottom) : box;
};
// What the page shows at document height y, for Neovim to find (see scroll
// in init.lua): the anchor, and the section's heading or the words from
// there on. Where y falls on no text (an image, the space between blocks),
// `gap` says how far it lies from the text above to those words.
export const readingAt = y => {
  const anchor = anchorAt(y);
  const head = headings()[anchor.index - 1];
  const headBottom = head ? scrollY + head.getBoundingClientRect().bottom : null;
  if (head && y <= headBottom) return { ...anchor, heading: true };
  const words = sectionWords(anchor.index);
  let lo = 0, hi = words.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (wordBox(words[mid]).bottom < y) lo = mid + 1; else hi = mid;
  }
  if (lo === words.length) return anchor;
  const text = words.slice(lo, lo + 8).map(w => w.word).join(' ');
  const next = wordBox(words[lo]);
  const above = lo > 0 ? wordBox(words[lo - 1]).bottom : headBottom ?? next.top;
  // Less than a line of space is the leading between two lines of text.
  if (next.top <= y || next.top - above <= next.bottom - next.top) return { ...anchor, text };
  return { ...anchor, text, gap: Math.min(Math.max((y - above) / (next.top - above), 0), 1) };
};
