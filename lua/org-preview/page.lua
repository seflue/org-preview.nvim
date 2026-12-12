-- Wraps a backend fragment into a full HTML document with the plugin's and
-- the configured stylesheets and the live-reload client. The client patches
-- <main> with morphdom on each SSE message: unchanged nodes stay, so scroll
-- position and open <details> survive updates.
--
-- Client-side rendering (math, diagrams) goes through `renderers`: a
-- renderer names the backend's source node by selector and rewrites that
-- node's contents in place. A rendered node keeps its backend HTML in
-- data-org-preview-src. morphdom compares against the new backend output,
-- which still holds the source, so it would reset rendered nodes on every
-- update; onBeforeElUpdated skips them instead. When the source changed,
-- the node is handed to its renderer with the new source after the patch,
-- still showing the old output until the renderer replaces it.
--
-- A click on a rendered diagram opens a copy of it in a <dialog> after
-- <main>, out of morphdom's reach, with zoom, pan and SVG download. A d2
-- diagram brings its board navigation along.
local M = {}

-- Before the configured css, so a user stylesheet can override them.
local stylesheets = { "/vendor/katex.min.css", "/style/highlight.css", "/style/org.css" }

local client_script = [[
<script src="/vendor/morphdom.min.js"></script>
<script src="/vendor/katex.min.js"></script>
<script src="/vendor/mermaid.min.js"></script>
<script src="/vendor/theme.js"></script>
<script>
const main = document.getElementById('org-preview-root');
const SRC = 'data-org-preview-src';
// A diagram's code tab holds a copy of its source, which stays code.
const DIAGRAM = 'pre.mermaid:not(.org-preview-code pre)';
const D2 = 'pre.d2:not(.org-preview-code pre)';
const DIAGRAMS = DIAGRAM + ', ' + D2;
const scheme = document.documentElement.dataset.scheme;
const theme = (scheme ? scheme === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'default';
// Layout and look from the mermaid_style option, as JSON; a mermaid event
// replaces it while the page is open.
let mermaidStyle = document.body.dataset.orgPreviewMermaid;
// Diagrams render only through renderDiagram, never through mermaid's own
// scan for .mermaid nodes. initialize() starts from mermaid's defaults on
// every call, so a style switch leaves nothing of the previous one behind.
const initMermaid = () => mermaid.initialize({
  ...JSON.parse(mermaidStyle),
  startOnLoad: false,
  // Sanitised labels, no click handlers: the previewed file may be foreign.
  securityLevel: 'strict',
  suppressErrorRendering: true,
  theme,
});
initMermaid();
let diagramSeq = 0;
const latestDiagram = new WeakMap();
// Renders offscreen and swaps the SVG in only on success. On an error the
// previous output (the last SVG, or the source before the first) stays and
// a message shows above it until the next success.
const renderDiagram = async (el, source) => {
  const id = 'org-preview-diagram-' + ++diagramSeq;
  latestDiagram.set(el, id);
  let svg, error;
  try {
    ({ svg } = await mermaid.render(id, source.textContent));
  } catch (err) {
    error = err;
  } finally {
    // Mermaid can leave its scratch node in <body> when rendering fails.
    document.getElementById('d' + id)?.remove();
  }
  // A newer source for this node started rendering meanwhile.
  if (latestDiagram.get(el) !== id) return;
  el.querySelector(':scope > .org-preview-diagram-error')?.remove();
  if (error) {
    const msg = document.createElement('div');
    msg.className = 'org-preview-diagram-error';
    msg.textContent = String(error.message || error);
    el.prepend(msg);
  } else {
    // Parsed apart from the page, so a <script> in it stays inert.
    const doc = new DOMParser().parseFromString(svg, 'text/html');
    el.replaceChildren(...doc.body.childNodes);
  }
};
// d2 diagrams render on the server (d2.lua). The page asks for the
// diagram's boards in its scheme and shows the selected board's SVG; a
// diagram with several boards gets a board navigation above it. The
// selection lives as data-board on the block's tabs wrapper.
const d2Scheme = theme === 'dark' ? 'dark' : 'light';
const d2Waiting = new Map();
// Resolves on the next d2 event for key (hash/scheme), or after 10 s in
// case the event stream missed it.
const d2Done = key => new Promise(resolve => {
  if (!d2Waiting.has(key)) d2Waiting.set(key, []);
  d2Waiting.get(key).push(resolve);
  setTimeout(resolve, 10000);
});
// Per rendered block: { base, boards, board }.
const d2State = new WeakMap();
const latestBoard = new WeakMap();
const fetchBoard = async (base, path) => {
  const res = await fetch(base + path.split('/').map(encodeURIComponent).join('/') + '.svg').catch(() => null);
  if (!res?.ok) return null;
  // Parsed apart from the page, so a <script> in it stays inert.
  return new DOMParser().parseFromString(await res.text(), 'text/html').body.querySelector('svg');
};
// A board gone from the source falls back to its nearest ancestor still
// there, else Root. Board paths are file paths: a board with children is
// <name>/index, one without is <name>.
const nearestBoard = (boards, path) => {
  const have = new Set(boards.map(b => b.path));
  const segs = (path || '').split('/').filter(s => s && s !== 'index');
  for (let n = segs.length; n > 0; n--) {
    const p = segs.slice(0, n).join('/');
    if (have.has(p + '/index')) return p + '/index';
    if (have.has(p)) return p;
  }
  return 'index';
};
// The steps a board walks with: its own, or its siblings when it is a
// step. at is its place among them, 0 for their parent (before step 1).
const stepsOf = (boards, path) => {
  const cur = boards.find(b => b.path === path);
  const owner = cur?.kind === 'step' ? cur.parent : path;
  const steps = boards.filter(b => b.parent === owner && b.kind === 'step');
  return { owner, steps, at: steps.findIndex(b => b.path === path) + 1 };
};
const stepTarget = (boards, path, delta) => {
  const { owner, steps, at } = stepsOf(boards, path);
  const to = at + delta;
  if (!steps.length || to < 0 || to > steps.length) return null;
  return to === 0 ? owner : steps[to - 1].path;
};
const boardButton = (path, label) => {
  const b = document.createElement('button');
  b.type = 'button';
  b.dataset.board = path ?? '';
  b.textContent = label;
  return b;
};
// Breadcrumb from Root, the layers and scenarios below the board, and a
// stepper through its steps. Buttons carry the board they select.
const boardNav = (boards, path) => {
  const byPath = new Map(boards.map(b => [b.path, b]));
  const label = b => b.parent == null ? 'Root' : b.name ?? b.path;
  const nav = document.createElement('nav');
  nav.className = 'org-preview-boards';
  nav.setAttribute('aria-label', 'Boards');
  const crumbs = document.createElement('span');
  crumbs.className = 'org-preview-board-crumbs';
  const chain = [];
  for (let b = byPath.get(path); b; b = byPath.get(b.parent)) chain.unshift(b);
  chain.forEach((b, i) => {
    if (i) crumbs.append(' › ');
    if (b.path !== path) return crumbs.append(boardButton(b.path, label(b)));
    const here = document.createElement('strong');
    here.textContent = label(b);
    here.setAttribute('aria-current', 'true');
    crumbs.append(here);
  });
  nav.append(crumbs);
  // Spread over lines: two closing brackets in a row would end the Lua string.
  const groups = [
    ['layer', 'Layers'],
    ['scenario', 'Scenarios'],
    [null, 'Boards'],
  ];
  for (const [kind, title] of groups) {
    const kids = boards.filter(b => b.parent === path && (b.kind ?? null) === kind);
    if (!kids.length) continue;
    const group = document.createElement('span');
    group.className = 'org-preview-board-group';
    group.append(title + ':', ...kids.map(b => boardButton(b.path, label(b))));
    nav.append(group);
  }
  const { steps, at } = stepsOf(boards, path);
  if (steps.length) {
    const stepper = document.createElement('span');
    stepper.className = 'org-preview-stepper';
    const back = boardButton(stepTarget(boards, path, -1), '‹');
    const next = boardButton(stepTarget(boards, path, 1), '›');
    back.setAttribute('aria-label', 'Previous step');
    next.setAttribute('aria-label', 'Next step');
    back.disabled = at === 0;
    next.disabled = at === steps.length;
    const where = document.createElement('span');
    where.textContent = at ? 'Step ' + at + '/' + steps.length + ' · ' + steps[at - 1].name : steps.length + ' steps';
    stepper.append(back, where, next);
    nav.append(stepper);
  }
  return nav;
};
const showD2 = (el, svg) => {
  const { boards, board } = d2State.get(el);
  el.replaceChildren(...(boards.length > 1 ? [boardNav(boards, board)] : []), svg);
};
// Like renderDiagram: the previous output stays until the new one is
// there, and an error shows above it.
const renderD2 = async (el, source) => {
  const id = 'org-preview-diagram-' + ++diagramSeq;
  latestDiagram.set(el, id);
  const current = () => latestDiagram.get(el) === id;
  const key = source.dataset.d2 + '/' + d2Scheme;
  const base = '/d2/' + key + '/';
  let res;
  for (;;) {
    const done = d2Done(key);
    res = await fetch(base + 'boards.json').catch(() => null);
    if (!current() || res?.status !== 202) break;
    await done;
  }
  if (!current()) return;
  let boards, board, svg, error;
  if (res?.ok) {
    boards = await res.json();
    board = nearestBoard(boards, el.closest('.org-preview-tabs')?.dataset.board);
    svg = await fetchBoard(base, board);
    if (!svg) error = 'd2: cannot load board ' + board;
  } else {
    error = res ? await res.text() : 'd2: the preview server did not answer';
  }
  if (!current()) return;
  el.querySelector(':scope > .org-preview-diagram-error')?.remove();
  if (error) {
    const msg = document.createElement('div');
    msg.className = 'org-preview-diagram-error';
    msg.textContent = error;
    return el.prepend(msg);
  }
  d2State.set(el, { base, boards, board });
  const tabs = el.closest('.org-preview-tabs');
  if (tabs) tabs.dataset.board = board;
  showD2(el, svg);
};
// render(el, source) rewrites el's contents from source, the backend's node
// (detached). el still shows its previous output while render runs, so a
// renderer may keep it when the new source fails.
const renderers = [
  {
    selector: 'span.math',
    render: (el, source) => katex.render(source.textContent, el, {
      displayMode: source.classList.contains('display'),
      throwOnError: false,
    }),
  },
  { selector: DIAGRAM, render: renderDiagram },
  { selector: D2, render: renderD2 },
];
const rendererFor = node => renderers.find(r => node.matches(r.selector));
const render = (el, source) => {
  for (const a of [...el.attributes]) {
    if (!source.hasAttribute(a.name)) el.removeAttribute(a.name);
  }
  for (const a of source.attributes) el.setAttribute(a.name, a.value);
  el.setAttribute(SRC, source.outerHTML);
  try { rendererFor(source).render(el, source); } catch (err) { console.error('org-preview:', err); }
};
// Nodes the backend just emitted, i.e. not rendered yet.
const renderNew = () => {
  for (const { selector } of renderers) {
    for (const el of main.querySelectorAll(selector)) {
      if (!el.hasAttribute(SRC)) render(el, el.cloneNode(true));
    }
  }
};
renderNew();
const es = new EventSource('/events');
es.onmessage = e => {
  const changed = [];
  morphdom(main, '<main>' + JSON.parse(e.data) + '</main>', {
    childrenOnly: true,
    onBeforeElUpdated: (from, to) => {
      if (from.hasAttribute(SRC)) {
        // Rendered output stays; a changed source re-renders it in place.
        if (from.getAttribute(SRC) === to.outerHTML) return false;
        if (rendererFor(to)) {
          changed.push([from, to]);
          return false;
        }
      }
      // The backend never emits `open`; keep what the reader toggled.
      if (from.tagName === 'DETAILS') to.open = from.open;
      // Same for the tab and the wrapping a block with tabs shows.
      if (from.classList.contains('org-preview-tabs')) {
        Object.assign(to.dataset, { tab: from.dataset.tab, wrap: from.dataset.wrap });
        if (from.dataset.board) to.dataset.board = from.dataset.board;
      }
      return true;
    },
  });
  for (const [el, source] of changed) render(el, source);
  renderNew();
};
// A d2 run ended: the blocks waiting for it ask again.
es.addEventListener('d2', e => {
  const { hash, scheme } = JSON.parse(e.data);
  const key = hash + '/' + scheme;
  for (const resolve of d2Waiting.get(key) ?? []) resolve();
  d2Waiting.delete(key);
});
// Re-renders every diagram from its stored source in the new style. The
// server replays the current style on connect, which a fresh page has.
es.addEventListener('mermaid', e => {
  if (e.data === mermaidStyle) return;
  mermaidStyle = e.data;
  initMermaid();
  for (const el of main.querySelectorAll(DIAGRAM + '[' + SRC + ']')) {
    const doc = new DOMParser().parseFromString(el.getAttribute(SRC), 'text/html');
    renderDiagram(el, doc.body.firstElementChild);
  }
});
// Org links (data-org-link) go to Neovim, which opens the target; the
// preview then follows the buffer. Each followed link adds a history
// entry, so Back and Forward walk Neovim's jumplist (C-o, C-i). Entries
// without our state (in-page #anchors) are the browser's own.
const post = (type, msg) => fetch('/' + type, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(msg),
});
if (!Number.isInteger(history.state?.orgPreview)) history.replaceState({ orgPreview: 0 }, '');
let historyPos = history.state.orgPreview;
main.addEventListener('click', async e => {
  const a = e.target.closest('a[data-org-link]');
  if (!a) return;
  e.preventDefault();
  const res = await post('open', { target: a.dataset.orgLink }).catch(() => null);
  if (res?.ok) history.pushState({ orgPreview: ++historyPos }, '');
});
addEventListener('popstate', e => {
  const pos = e.state?.orgPreview;
  if (!Number.isInteger(pos) || pos === historyPos) return;
  const delta = pos - historyPos;
  historyPos = pos;
  post('jump', { delta }).catch(() => {});
});
// A followed link led to a place under a heading: scroll to it, or to the
// top when there is none above. Headings match by text, with priority
// cookies, tags and emphasis markers left out on both sides. Headings of a
// previewed snippet are not the document's.
const headingText = s => s.replace(/[*\/_=~+]/g, '').replace(/\s+/g, ' ').trim();
es.addEventListener('reveal', e => {
  const { heading } = JSON.parse(e.data);
  if (heading === null) return scrollTo(0, 0);
  const want = headingText(heading);
  for (const h of main.querySelectorAll(':is(h1, h2, h3, h4, h5, h6):not(.org-preview-preview *)')) {
    const copy = h.cloneNode(true);
    for (const n of copy.querySelectorAll('.priority, .tag')) n.remove();
    if (headingText(copy.textContent) === want) return h.scrollIntoView();
  }
});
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
// of formulas left out. Words split as sync.lua splits them.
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
    for (const m of n.data.matchAll(/[\p{L}\p{N}]+/gu)) words.push({ word: m[0], node: n, at: m.index });
  }
  return words;
};
const fold = s => s.replace(/[A-Z]/g, c => c.toLowerCase());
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
  const goal = want.map(fold);
  for (let k = goal.length; k > 0; k--) {
    let best = null;
    for (let j = 0; j + k <= words.length; j++) {
      let i = 0;
      while (i < k && fold(words[j + i].word) === goal[i]) i++;
      if (i < k) continue;
      const box = wordBox(words[j]);
      if (!best || Math.abs(box.top - near) < Math.abs(best.top - near)) best = box;
    }
    if (best) return best;
  }
  return null;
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
// The table of contents sits in a sidebar or, toggled, above the text. The
// page starts with the sidebar; a choice to turn it off outlives a reload
// while storage is available.
const tocToggle = document.getElementById('org-preview-toc-toggle');
const setTocSidebar = on => {
  document.body.classList.toggle('org-preview-toc-sidebar', on);
  tocToggle.setAttribute('aria-pressed', on);
  try { localStorage.setItem('org-preview-toc-sidebar', on ? '1' : ''); } catch {}
};
try { if (localStorage.getItem('org-preview-toc-sidebar') === '') setTocSidebar(false); } catch {}
tocToggle.addEventListener('click', () =>
  setTocSidebar(!document.body.classList.contains('org-preview-toc-sidebar')));
// Fullscreen view of one diagram: a copy of its SVG taken on open, so live
// updates leave an open view alone. Zoom and pan move the copy's viewBox;
// the download is the diagram as rendered.
const overlay = document.getElementById('org-preview-overlay');
const stage = overlay.querySelector('.org-preview-overlay-stage');
const overlayBoards = overlay.querySelector('.org-preview-overlay-boards');
let view = null;
const showBox = () => view.svg.setAttribute('viewBox', view.box.join(' '));
// d2: the block the view shows a board of; its board navigation goes into
// the dialog's bar. Opening again while open swaps the board and fits it.
const openDiagram = (svg, name, d2) => {
  const copy = svg.cloneNode(true);
  copy.removeAttribute('style');
  // d2 pins its drawing to the top left; the view centres it.
  copy.removeAttribute('preserveAspectRatio');
  if (!copy.getAttribute('viewBox')) {
    copy.setAttribute('viewBox', '0 0 ' + (parseFloat(svg.getAttribute('width')) || 0) + ' '
      + (parseFloat(svg.getAttribute('height')) || 0));
  }
  const { x, y, width, height } = copy.viewBox.baseVal;
  view = { svg: copy, fit: [x, y, width, height], box: [x, y, width, height], name, d2,
           file: new XMLSerializer().serializeToString(svg) };
  showBox();
  stage.replaceChildren(copy);
  const st = d2 && d2State.get(d2);
  overlayBoards.replaceChildren(...(st?.boards.length > 1 ? [boardNav(st.boards, st.board)] : []));
  if (!overlay.open) overlay.showModal();
};
// diagram-<n>.svg, n counting the page's diagrams in order; a d2 board
// other than Root adds its path.
const diagramName = pre => {
  const n = [...main.querySelectorAll(DIAGRAMS)].indexOf(pre) + 1;
  const board = d2State.get(pre)?.board;
  return 'diagram-' + n + (board && board !== 'index' ? '-' + board.replace(/\//g, '-') : '') + '.svg';
};
// Shows another board of a d2 block, and in the open view if it shows
// that block.
const selectBoard = async (el, path) => {
  const st = d2State.get(el);
  if (!st || !path) return;
  const seq = ++diagramSeq;
  latestBoard.set(el, seq);
  const svg = await fetchBoard(st.base, path);
  if (latestBoard.get(el) !== seq || !svg || d2State.get(el) !== st) return;
  st.board = path;
  const tabs = el.closest('.org-preview-tabs');
  if (tabs) tabs.dataset.board = path;
  showD2(el, svg);
  if (view?.d2 === el) openDiagram(svg, diagramName(el), el);
};
// A link in a d2 diagram: one to a board of it is resolved against the
// current board's file and selects that board; http, https and mailto open
// in a new tab; anything else does nothing.
const followD2Link = (el, a) => {
  const st = d2State.get(el);
  const href = a.getAttribute('href') ?? a.getAttribute('xlink:href');
  if (!st || !href) return;
  const origin = 'http://d2.invalid';
  let url;
  try { url = new URL(href, origin + '/' + st.board + '.svg'); } catch { return; }
  if (url.origin === origin) {
    const path = decodeURIComponent(url.pathname.slice(1)).replace(/\.svg$/, '');
    if (st.boards.some(b => b.path === path)) selectBoard(el, path);
  } else if (['http:', 'https:', 'mailto:'].includes(url.protocol)) {
    open(url.href, '_blank', 'noopener');
  }
};
main.addEventListener('click', e => {
  const el = e.target.closest(D2);
  if (!el || !d2State.has(el)) return;
  const button = e.target.closest('.org-preview-boards button');
  if (button) return selectBoard(el, button.dataset.board);
  const a = e.target.closest('a');
  if (!a) return;
  e.preventDefault();
  followD2Link(el, a);
});
// A block with tabs (from the pandoc filter) shows the tab its data-tab
// names; the wrap button flips data-wrap. org.css does the rest.
main.addEventListener('click', e => {
  const button = e.target.closest('.org-preview-tabbar button');
  if (!button) return;
  const block = button.closest('.org-preview-tabs');
  if (button.dataset.tab) block.dataset.tab = button.dataset.tab;
  else block.dataset.wrap = block.dataset.wrap === 'on' ? 'off' : 'on';
});
main.addEventListener('click', e => {
  if (e.target.closest('a, .org-preview-boards')) return;
  const pre = e.target.closest(DIAGRAMS);
  const svg = pre?.querySelector(':scope > svg');
  if (!svg) return;
  openDiagram(svg, diagramName(pre), pre.matches(D2) ? pre : undefined);
});
overlay.addEventListener('close', () => {
  stage.replaceChildren();
  overlayBoards.replaceChildren();
  view = null;
});
// Left and right walk a d2 view through its steps.
overlay.addEventListener('keydown', e => {
  if (!view?.d2 || (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight')) return;
  const st = d2State.get(view.d2);
  const to = st && stepTarget(st.boards, st.board, e.key === 'ArrowLeft' ? -1 : 1);
  if (!to) return;
  e.preventDefault();
  selectBoard(view.d2, to);
});
// The dialog itself is hit only on its ::backdrop. A drag that ends there
// started on the stage and must not close the view.
let pressedBackdrop = false;
overlay.addEventListener('pointerdown', e => { pressedBackdrop = e.target === overlay; });
overlay.addEventListener('click', e => {
  if (e.target === overlay) {
    if (pressedBackdrop) overlay.close();
    return;
  }
  const board = e.target.closest('.org-preview-boards button');
  if (board) return view?.d2 && selectBoard(view.d2, board.dataset.board);
  const link = view?.d2 && (pressedLink ?? e.target.closest('.org-preview-overlay-stage a'));
  pressedLink = null;
  if (link) {
    e.preventDefault();
    return followD2Link(view.d2, link);
  }
  const action = e.target.closest('button')?.dataset.action;
  if (action === 'close') overlay.close();
  if (action === 'fit') {
    view.box = [...view.fit];
    showBox();
  }
  if (action === 'download') {
    const a = document.createElement('a');
    a.href = URL.createObjectURL(new Blob([view.file], { type: 'image/svg+xml' }));
    a.download = view.name;
    a.click();
    // Revoked late: some browsers cancel a download whose URL goes early.
    setTimeout(() => URL.revokeObjectURL(a.href), 40000);
  }
});
// An icon URL in a d2 diagram that does not load (offline, gone) becomes
// a dashed frame of its size, with the URL as its tooltip. error does not
// bubble, so the listener catches it on the way down.
addEventListener('error', e => {
  const img = e.target;
  if (!(img instanceof SVGImageElement) || !img.closest('pre.d2, .org-preview-overlay-stage')) return;
  const ns = 'http://www.w3.org/2000/svg';
  const frame = document.createElementNS(ns, 'g');
  const title = document.createElementNS(ns, 'title');
  title.textContent = img.getAttribute('href') ?? img.getAttribute('xlink:href') ?? '';
  const rect = document.createElementNS(ns, 'rect');
  for (const name of ['x', 'y', 'width', 'height', 'transform']) {
    const value = img.getAttribute(name);
    if (value !== null) rect.setAttribute(name, value);
  }
  rect.setAttribute('class', 'org-preview-icon-missing');
  frame.append(title, rect);
  img.replaceWith(frame);
}, true);
// Zooms around the cursor: the point under it keeps its place.
stage.addEventListener('wheel', e => {
  e.preventDefault();
  const at = new DOMPoint(e.clientX, e.clientY).matrixTransform(view.svg.getScreenCTM().inverse());
  const [x, y, w, h] = view.box;
  const delta = e.deltaY * (e.deltaMode === WheelEvent.DOM_DELTA_LINE ? 40 : 1);
  // The zoom stays between 1/4 and 40 times the fitted scale.
  const k = Math.min(Math.max(Math.exp(-delta / 500), w / view.fit[2] / 4), w / view.fit[2] * 40);
  view.box = [at.x - (at.x - x) / k, at.y - (at.y - y) / k, w / k, h / k];
  showBox();
}, { passive: false });
// The pointer capture below sends the click to the stage, so a link in a
// d2 view is remembered here and followed on click unless it was dragged.
let pressedLink = null;
stage.addEventListener('pointerdown', e => {
  if (e.button !== 0 || !view) return;
  pressedLink = view.d2 ? e.target.closest('a') : null;
  let last = e;
  stage.setPointerCapture(e.pointerId);
  // Moves by the step since the last event, so a zoom mid-drag holds.
  const move = m => {
    // Esc may close the view mid-drag; a second finger does not pan.
    if (!view || m.pointerId !== e.pointerId) return;
    if (Math.hypot(m.clientX - e.clientX, m.clientY - e.clientY) > 3) pressedLink = null;
    const scale = view.svg.getScreenCTM().a;
    const [x, y, w, h] = view.box;
    view.box = [x - (m.clientX - last.clientX) / scale, y - (m.clientY - last.clientY) / scale, w, h];
    last = m;
    showBox();
  };
  const end = l => {
    if (l.pointerId !== e.pointerId) return;
    stage.removeEventListener('pointermove', move);
    stage.removeEventListener('lostpointercapture', end);
  };
  stage.addEventListener('pointermove', move);
  stage.addEventListener('lostpointercapture', end);
});
</script>]]

-- Content-Security-Policy of the page. Raw HTML from the Org file reaches
-- the page as is, so an onerror= or javascript: in it would run in the
-- preview origin and could read /asset and /events. Only the plugin's
-- scripts run: the served files and the inline client, by its hash.
-- object-src and base-uri keep a file from loading plugins or moving the
-- page's relative URLs.
local inline_hex = vim.fn.sha256(client_script:match("<script>(.-)</script>"))
M.csp = ("script-src 'self' 'sha256-%s'; object-src 'none'; base-uri 'none'"):format(
  vim.base64.encode((inline_hex:gsub("%x%x", function(h)
    return string.char(tonumber(h, 16))
  end)))
)

-- Outside <main>, so morphdom keeps it. Shown only when the page has a TOC.
local toc_toggle = [[
<button type="button" id="org-preview-toc-toggle" aria-pressed="true">Contents</button>]]

-- Outside <main>, so morphdom keeps it. Positioned by the client.
local cursor_marker = [[
<div id="org-preview-cursor" hidden></div>]]

-- A <dialog> outside <main>, so morphdom never patches or removes it.
local overlay = [[
<dialog id="org-preview-overlay" aria-label="Diagram">
<div class="org-preview-overlay-bar">
<div class="org-preview-overlay-boards"></div>
<button type="button" data-action="fit">Fit</button>
<button type="button" data-action="download">Download SVG</button>
<button type="button" data-action="close">Close</button>
</div>
<div class="org-preview-overlay-stage"></div>
</dialog>]]

-- Values for the theme option: the presets of the theme picker
-- (assets/vendor/theme.js), which a reader can switch on the page.
M.themes = {
  "VitePress",
  "Zensical",
  "Starlight",
  "mdBook",
  "Flexoki serif",
  "Flexoki sans",
  "Modus serif",
  "Modus sans",
}

-- Values for the mermaid_style option: the layout and look they set in
-- mermaid's config. modern sets nothing and keeps mermaid 12's defaults,
-- ELK layout and neo look.
M.mermaid_styles = {
  modern = vim.empty_dict(),
  classic = { layout = "dagre", look = "classic" },
}

---@param opts { title: string, css: string[], fragment: string, mermaid_style?: string, theme?: string }
---@return string html
function M.build(opts)
  local links = {}
  for _, href in ipairs(vim.list_extend(vim.list_extend({}, stylesheets), opts.css)) do
    links[#links + 1] = ('<link rel="stylesheet" href="%s">'):format(M.escape(href))
  end
  return table.concat({
    "<!DOCTYPE html>",
    '<html><head><meta charset="utf-8">',
    "<title>" .. M.escape(opts.title) .. "</title>",
    table.concat(links, "\n"),
    "</head>",
    ('<body class="org-preview-toc-sidebar" data-org-preview-theme="%s" data-org-preview-mermaid="%s">'):format(
      M.escape(opts.theme or M.themes[1]),
      M.escape(vim.json.encode(M.mermaid_styles[opts.mermaid_style or "classic"]))
    ),
    '<main id="org-preview-root">',
    opts.fragment,
    "</main>",
    toc_toggle,
    cursor_marker,
    overlay,
    client_script,
    "</body></html>",
  }, "\n")
end

--- Prepare backend output for the page: checkboxes become read-only, since
--- ticking one in the browser would not change the Org file. The TOC copies
--- a defused heading's markup; its copy loses id and tooltip, so the
--- banner links to the heading and the TOC entry stays a plain link.
---@param html string
---@return string
function M.fragment(html)
  html = html:gsub('<input type="checkbox"([^>]*)>', function(rest)
    if not (rest .. " "):find("%sdisabled[%s=/]") then
      return '<input type="checkbox" disabled=""' .. rest .. ">"
    end
  end)
  return (
    html:gsub('<nav id="TOC".-</nav>', function(toc)
      return (
        toc
          :gsub(' id="org%-preview%-unparsed%-%d+" tabindex="0" aria%-describedby="org%-preview%-reason%-%d+"', "")
          :gsub('<span class="org%-preview%-reason".-</code></span>', "")
      )
    end, 1)
  )
end

--- The notice above the content when the backend could not read the
--- document. Without err the page shows the document with the problem
--- lines defused, and each entry links to its line. With err the render
--- failed and the page keeps its last good content, so there is no line to
--- link to. Callout markup, so every theme styles it; no heading, since
--- the scroll sync maps headings to lines.
---@param problems { line: integer, message: string }[]|nil
---@param err string|nil
---@return string
function M.banner(problems, err)
  problems = problems or {}
  local items = {}
  for _, p in ipairs(problems) do
    local label = ("Line %d"):format(p.line)
    if not err then
      label = ('<a href="#org-preview-unparsed-%d">%s</a>'):format(p.line, label)
    end
    items[#items + 1] = ("<li>%s: %s</li>"):format(label, M.escape(p.message))
  end
  local title = err and "The preview could not render this document."
    or "The preview could not read these lines and shows them as plain text."
  return table.concat({
    '<div class="caution org-preview-banner" role="alert">',
    '<div class="title"><p>' .. title .. "</p></div>",
    #items > 0 and "<ul>" .. table.concat(items) .. "</ul>" or "",
    err and "<pre>" .. M.escape(err) .. "</pre>" or "",
    "</div>",
  })
end

function M.escape(s)
  return (s:gsub('[<>&"]', { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;", ['"'] = "&quot;" }))
end

return M
