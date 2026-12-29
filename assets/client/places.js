// Places on the page: where something named by Neovim sits, and what the
// page shows at a height. Everything that turns a place in the document
// into a height or back goes through here.
//
// A place is an anchor (see sync.lua): the index of the heading it lies
// under (0 = before the first) and the fraction of that section above it.
// Words make it exact. Heights are document y.
import { D2, DIAGRAM } from './diagrams.js';
import { findParts } from './shapes.js';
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
// with its text node: the heading, the TOC, tab bars, hidden tabs, drawn
// diagrams and the MathML copy of formulas left out.
const sectionWords = index => {
  const heads = headings();
  const start = heads[index - 1], end = heads[index];
  const words = [];
  const walk = document.createTreeWalker(main, NodeFilter.SHOW_TEXT);
  if (start) walk.currentNode = start;
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    if (end && (end.compareDocumentPosition(n) & Node.DOCUMENT_POSITION_FOLLOWING)) break;
    const el = n.parentElement;
    if ((start && start.contains(n)) || el.closest('#TOC, .org-preview-tabbar, .katex-mathml') || el.closest(DIAGRAM + ', ' + D2) || !el.getClientRects().length) continue;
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
// Only words inside the element `within` count, if given.
const findWords = (index, want, near, within) => {
  const words = sectionWords(index).filter(w => !within || within.contains(w.node));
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
const elementBox = el => {
  const { top, bottom } = el.getBoundingClientRect();
  return { top: scrollY + top, bottom: scrollY + bottom };
};
// The tabs of diagram number n of section `index`, as sync.lua counts them.
const diagramTabs = (index, n) => {
  const heads = headings();
  const start = heads[index - 1], end = heads[index];
  const before = (a, b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING;
  return [...main.querySelectorAll('.org-preview-tabs')].filter(el =>
    el.querySelector(':scope > .org-preview-code :is(.d2, .mermaid)')
    && (!start || before(start, el)) && (!end || before(el, end)))[n - 1];
};
// The drawn block of the diagram a place is in, undefined when the place is
// in none or the page shows its code.
export const drawingAt = s => {
  const tabs = s.diagram && diagramTabs(s.index, s.diagram);
  return tabs?.dataset.tab === 'preview' ? tabs.querySelector(DIAGRAM + ', ' + D2) : undefined;
};
// The id d2 gives an element as its first class, base64 of HTML; '' if none.
const d2Id = g => {
  try {
    const bytes = Uint8Array.from(atob(g.classList[0]), c => c.charCodeAt(0));
    const html = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    return new DOMParser().parseFromString(html, 'text/html').body.textContent;
  } catch { return ''; }
};
// The elements a place in a d2 diagram names on the shown board.
export const shapesAt = s => {
  const svg = s.parts?.length && drawingAt(s)?.querySelector(':scope > svg');
  if (!svg) return [];
  const els = [...svg.querySelectorAll('g[class]')];
  return findParts(els.map(d2Id), s.parts).map(i => els[i]);
};
const diagramBox = (s, y) => {
  const tabs = diagramTabs(s.index, s.diagram);
  if (!tabs) return null;
  const around = elementBox(tabs);
  if (s.near) return s.near > 0 ? { top: around.top, bottom: around.top } : { top: around.bottom, bottom: around.bottom };
  const drawing = drawingAt(s);
  if (!drawing) return s.words?.length && findWords(s.index, s.words, y, tabs) || { ...around, around };
  const boxes = shapesAt(s).map(elementBox);
  if (!boxes.length) boxes.push(elementBox(drawing.querySelector(':scope > svg') ?? drawing));
  return { top: Math.min(...boxes.map(b => b.top)), bottom: Math.max(...boxes.map(b => b.bottom)), around };
};
// The box of Neovim's cursor line on the page: all lines of a heading, the
// line with the cursor's words, or in a drawn diagram the shapes it stands
// on, else the drawing. There `around` is the box of the whole block. Without a height of its own (the section
// fraction, or the edge of the words it lent) top and bottom are the same.
export const cursorBox = s => {
  const y = anchorY(s);
  const point = at => ({ top: at, bottom: at });
  const h = s.heading && headings()[s.index - 1];
  if (h) {
    const text = document.createRange();
    text.selectNodeContents(h);
    // A heading just begun has no text yet.
    return text.getClientRects().length ? rangeBox(text) : elementBox(h);
  }
  const inDiagram = s.diagram && diagramBox(s, y);
  if (inDiagram) return inDiagram;
  const box = Array.isArray(s.words) && s.words.length ? findWords(s.index, s.words, y) : null;
  if (!box) return point(y);
  // A line the page does not show sits just before or after the words it lent.
  return s.near > 0 ? point(box.top) : s.near < 0 ? point(box.bottom) : box;
};
// What the page shows at document height y, for Neovim to find (see scroll
// in init.lua): the anchor, and the section's heading or the words from
// there on. Where y falls on no text (an image, the space between blocks),
// `gap` says how far it lies from the text above to those words, and
// `drawing` whether a drawn diagram is there.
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
  // Up to the next block with tabs or code: in the source, its #+begin_src
  // line and a diagram's source stand between the words.
  const drawings = [...main.querySelectorAll(DIAGRAM + ', ' + D2)];
  const first = words[lo].node;
  const block = n => n.parentElement.closest('.org-preview-tabs, pre');
  const between = (a, el, b) => a.compareDocumentPosition(el) & el.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING;
  const run = words.slice(lo, lo + 8);
  const end = run.findIndex(({ node }) => block(node) !== block(first) || drawings.some(el => between(first, el, node)));
  const text = run.slice(0, end < 0 ? run.length : end).map(w => w.word).join(' ');
  const next = wordBox(words[lo]);
  const above = lo > 0 ? wordBox(words[lo - 1]).bottom : headBottom ?? next.top;
  // Less than a line of space is the leading between two lines of text.
  if (next.top <= y || next.top - above <= next.bottom - next.top) return { ...anchor, text };
  const drawing = drawings.some(el => {
    const box = elementBox(el);
    return el.getClientRects().length && box.top >= above && box.bottom <= next.top;
  });
  return { ...anchor, text, gap: Math.min(Math.max((y - above) / (next.top - above), 0), 1), drawing };
};
