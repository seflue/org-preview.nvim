// Diagrams: Mermaid, drawn in the page, and d2, drawn by the server
// (d2.lua), with the board bar above a d2 diagram and the fullscreen view.
import { es } from './server.js';
import { boardLabel, boardTree, startLabel, stepLabel } from './boards.js';

const main = document.getElementById('org-preview-root');
// Holds the backend's HTML of a node the client has drawn (see main.js).
export const SRC = 'data-org-preview-src';
// A diagram's code tab holds a copy of its source, which stays code.
export const DIAGRAM = 'pre.mermaid:not(.org-preview-code pre)';
export const D2 = 'pre.d2:not(.org-preview-code pre)';
const DIAGRAMS = DIAGRAM + ', ' + D2;
// The class of the shapes Neovim's cursor stands on (see sync.js).
export const CURSOR_SHAPE = 'org-preview-cursor-shape';
const scheme = document.documentElement.dataset.scheme;
const pageScheme = (scheme ? scheme === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'light';
// Mermaid's themes for a light and a dark page from the mermaid_style option,
// as JSON; a mermaid event replaces it while the page is open.
let mermaidStyle = document.body.dataset.orgPreviewMermaid;
// Diagrams render only through renderDiagram, never through mermaid's own
// scan for .mermaid nodes. initialize() starts from mermaid's defaults on
// every call, so a style switch leaves nothing of the previous one behind.
const initMermaid = () => mermaid.initialize({
  startOnLoad: false,
  // Sanitised labels, no click handlers: the previewed file may be foreign.
  securityLevel: 'strict',
  suppressErrorRendering: true,
  theme: JSON.parse(mermaidStyle)[pageScheme],
});
initMermaid();
let diagramSeq = 0;
const latestDiagram = new WeakMap();
// Renders offscreen and swaps the SVG in only on success. On an error the
// previous output (the last SVG, or the source before the first) stays and
// a message shows above it until the next success.
export const renderDiagram = async (el, source) => {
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
// selection lives as data-board, a board id, on the block's tabs wrapper.
const d2Scheme = pageScheme;
const d2Waiting = new Map();
// Resolves on the next d2 event for key (hash/scheme), or after 10 s in
// case the event stream missed it.
const d2Done = key => new Promise(resolve => {
  if (!d2Waiting.has(key)) d2Waiting.set(key, []);
  d2Waiting.get(key).push(resolve);
  setTimeout(resolve, 10000);
});
// Per rendered block: { base, tree, board }, board being an id.
const d2State = new WeakMap();
const latestBoard = new WeakMap();
const fetchBoard = async (base, path) => {
  const res = await fetch(base + path.split('/').map(encodeURIComponent).join('/') + '.svg').catch(() => null);
  if (!res?.ok) return null;
  // Parsed apart from the page, so a <script> in it stays inert.
  return new DOMParser().parseFromString(await res.text(), 'text/html').body.querySelector('svg');
};
const boardButton = (id, label) => {
  const b = document.createElement('button');
  b.type = 'button';
  b.dataset.board = id ?? '';
  b.textContent = label;
  return b;
};
const boardTitle = (tree, b) => {
  if (b.kind !== 'scenario') return null;
  const parent = tree.get(b.parent);
  return 'Scenario: builds on ' + (parent.parent == null ? 'the top level' : boardLabel(parent));
};
// A tooltip names the board and the keys that reach it, one per line.
const titleOf = (...lines) => lines.filter(Boolean).join('\n');
// Per block, the child last shown under each board (see boards.js).
const lastChild = new WeakMap();
let boardMenuSeq = 0;
// A › opens the children of the board left of it, as in a file manager's
// address bar: between two links they are the right one and its siblings,
// at the end the level below. Without children there is no › at the end.
const boardMenu = (tree, parent, here, key, title) => {
  const menu = document.createElement('div');
  menu.id = 'org-preview-board-menu-' + ++boardMenuSeq;
  menu.className = 'org-preview-board-menu';
  menu.popover = 'auto';
  for (const k of tree.childrenOf(parent.id)) {
    const item = boardButton(k.id, boardLabel(k));
    item.dataset.nav = key;
    item.title = titleOf(boardTitle(tree, k));
    if (k === here) item.setAttribute('aria-current', 'true');
    menu.append(item);
  }
  const toggle = document.createElement('button');
  toggle.type = 'button';
  toggle.className = 'org-preview-board-sep';
  toggle.dataset.nav = key;
  toggle.textContent = '›';
  toggle.title = title;
  toggle.setAttribute('popovertarget', menu.id);
  return [toggle, menu];
};
// The breadcrumb from the top board down, then the steps of the board in a
// slot of its own at the right: ‹ › and a select that counts them. The
// slot stays in place with one width for the whole diagram, disabled and
// empty when the board has no steps.
const boardNav = (tree, id) => {
  const { chain, level: here, steps, step } = tree.at(id);
  const nav = document.createElement('nav');
  nav.className = 'org-preview-boards';
  nav.setAttribute('aria-label', 'Boards');
  nav.tabIndex = -1;
  const crumbs = document.createElement('span');
  crumbs.className = 'org-preview-board-crumbs';
  chain.forEach((b, i) => {
    if (i) {
      crumbs.append(...boardMenu(tree, chain[i - 1], b, 'sep:' + i,
        titleOf('Boards in ' + boardLabel(chain[i - 1]), b === here && '(j k, ↓ ↑)')));
    }
    let name;
    if (b === here) {
      name = document.createElement('strong');
      name.textContent = boardLabel(b);
      name.setAttribute('aria-current', 'true');
    } else {
      name = boardButton(b.id, boardLabel(b));
      name.dataset.nav = 'crumb:' + i;
    }
    name.className = 'org-preview-board-crumb';
    name.title = titleOf(b.parent == null && 'Top level', boardTitle(tree, b),
      i === chain.length - 2 && 'Up a level (h, ←)');
    crumbs.append(name);
  });
  if (tree.childrenOf(here.id).length) {
    crumbs.append(...boardMenu(tree, here, null, 'sep:' + chain.length,
      'One level down (l, →)'));
  }
  const stepTexts = tree.stepRuns().flatMap(run =>
    [startLabel(run.length), ...run.map((s, i) => stepLabel(s, i, run.length))]);
  const stepper = document.createElement('span');
  stepper.className = 'org-preview-stepper';
  const back = boardButton(tree.move(id, 'stepPrev'), '‹');
  const next = boardButton(tree.move(id, 'stepNext'), '›');
  back.dataset.nav = 'back';
  next.dataset.nav = 'next';
  back.setAttribute('aria-label', 'Previous step');
  next.setAttribute('aria-label', 'Next step');
  back.title = 'Previous step (p, Page Up)';
  next.title = 'Next step (n, Page Down)';
  back.disabled = step === 0;
  next.disabled = step === steps.length;
  const pick = document.createElement('select');
  pick.dataset.nav = 'step';
  pick.title = 'Steps (n p, Page Down Page Up)';
  // One width for the whole diagram, so the slot never moves.
  pick.style.width = Math.min(28, Math.max(4, ...stepTexts.map(t => t.length))) + 4 + 'ch';
  if (steps.length) {
    pick.append(new Option(startLabel(steps.length), here.id, step === 0, step === 0),
      ...steps.map((s, i) => new Option(stepLabel(s, i, steps.length), s.id, step === i + 1, step === i + 1)));
    for (const o of pick.options) o.title = o.text;
    pick.title = titleOf(pick.selectedOptions[0]?.text, pick.title);
  }
  pick.disabled = !steps.length;
  stepper.append(back, next, pick);
  nav.append(crumbs, stepper);
  return nav;
};
// Rebuilding a bar drops the control that had focus: the same control in
// the new bar takes it back, else the bar itself, so keys keep reaching it.
// After a pick in the step select the bar takes it, so hjkl work at once.
const swapNav = (box, nav, ...rest) => {
  const had = box.contains(document.activeElement)
    ? document.activeElement.closest('[data-nav]')?.dataset.nav ?? '' : null;
  box.replaceChildren(...(nav ? [nav] : []), ...rest);
  if (had === null || !nav) return;
  const same = had && had !== 'step' && [...nav.querySelectorAll('[data-nav]')].find(c => c.dataset.nav === had && !c.disabled);
  (same || nav).focus();
};
// Tells sync.js that a diagram was drawn: its shapes are new elements.
const drawn = el => el.dispatchEvent(new Event('org-preview-drawn', { bubbles: true }));
// The same after a change of tabs, if the drawing is in view again.
export const showsDrawing = tabs => {
  const el = tabs.dataset.tab === 'preview' && tabs.querySelector(D2);
  if (el) drawn(el);
};
const showD2 = (el, svg) => {
  const { tree, board } = d2State.get(el);
  if (!lastChild.has(el)) lastChild.set(el, new Map());
  tree.remember(lastChild.get(el), board);
  swapNav(el, tree.size > 1 ? boardNav(tree, board) : null, svg);
  drawn(el);
};
// Like renderDiagram: the previous output stays until the new one is
// there, and an error shows above it.
export const renderD2 = async (el, source) => {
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
  let tree, board, svg, error;
  if (res?.ok) {
    tree = boardTree(await res.json());
    board = tree.nearest(el.closest('.org-preview-tabs')?.dataset.board);
    const path = tree.get(board)?.path;
    svg = path && await fetchBoard(base, path);
    if (!svg) error = 'd2: cannot load board ' + (path ?? 'index');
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
  d2State.set(el, { base, tree, board });
  const tabs = el.closest('.org-preview-tabs');
  if (tabs) tabs.dataset.board = board;
  showD2(el, svg);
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
  for (const g of copy.querySelectorAll('.' + CURSOR_SHAPE)) g.classList.remove(CURSOR_SHAPE);
  const file = new XMLSerializer().serializeToString(copy);
  // Only the size limit: mermaid keeps the diagram's colours in style too.
  copy.style.removeProperty('max-width');
  // d2 pins its drawing to the top left; the view centres it.
  copy.removeAttribute('preserveAspectRatio');
  if (!copy.getAttribute('viewBox')) {
    copy.setAttribute('viewBox', '0 0 ' + (parseFloat(svg.getAttribute('width')) || 0) + ' '
      + (parseFloat(svg.getAttribute('height')) || 0));
  }
  const { x, y, width, height } = copy.viewBox.baseVal;
  view = { svg: copy, fit: [x, y, width, height], box: [x, y, width, height], name, d2,
           file };
  showBox();
  stage.replaceChildren(copy);
  const st = d2 && d2State.get(d2);
  swapNav(overlayBoards, st?.tree.size > 1 ? boardNav(st.tree, st.board) : null);
  if (!overlay.open) overlay.showModal();
};
// diagram-<n>.svg, n counting the page's diagrams in order; a d2 board
// other than Root adds its id.
const diagramName = pre => {
  const n = [...main.querySelectorAll(DIAGRAMS)].indexOf(pre) + 1;
  const board = d2State.get(pre)?.board;
  return 'diagram-' + n + (board && board !== '/' ? '-' + board.replace(/\//g, '-') : '') + '.svg';
};
// Shows another board of a d2 block, and in the open view if it shows
// that block.
const selectBoard = async (el, id) => {
  const st = d2State.get(el);
  const board = st?.tree.get(id);
  if (!board) return;
  const seq = ++diagramSeq;
  latestBoard.set(el, seq);
  const svg = await fetchBoard(st.base, board.path);
  if (latestBoard.get(el) !== seq || !svg || d2State.get(el) !== st) return;
  st.board = id;
  const tabs = el.closest('.org-preview-tabs');
  if (tabs) tabs.dataset.board = id;
  showD2(el, svg);
  if (view?.d2 === el) openDiagram(svg, diagramName(el), el);
};
// Shows what Neovim's cursor stands on: board id, unless the shown board
// builds on it or the diagram has no such board (yet).
export const followBoard = (el, id) => {
  const st = d2State.get(el);
  if (st?.tree.get(id) && !st.tree.shows(st.board, id)) selectBoard(el, id);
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
  try { url = new URL(href, origin + '/' + st.tree.get(st.board).path + '.svg'); } catch { return; }
  if (url.origin === origin) {
    const path = decodeURIComponent(url.pathname.slice(1)).replace(/\.svg$/, '');
    selectBoard(el, st.tree.idOf(path));
  } else if (['http:', 'https:', 'mailto:'].includes(url.protocol)) {
    open(url.href, '_blank', 'noopener');
  }
};
main.addEventListener('click', e => {
  const el = e.target.closest(D2);
  if (!el || !d2State.has(el)) return;
  const button = e.target.closest('.org-preview-boards button[data-board]');
  if (button) return selectBoard(el, button.dataset.board);
  const a = e.target.closest('a');
  if (!a) return;
  e.preventDefault();
  followD2Link(el, a);
});
// The selects of a board bar: their value is the board to show.
main.addEventListener('change', e => {
  const select = e.target.closest('.org-preview-boards select');
  const el = select?.closest(D2);
  if (el && select.value) selectBoard(el, select.value);
});
overlay.addEventListener('change', e => {
  const select = e.target.closest('.org-preview-boards select');
  if (select?.value && view?.d2) selectBoard(view.d2, select.value);
});
// A board menu opens under its ▾: a popover sits in the top layer, away
// from the bar it belongs to.
addEventListener('toggle', e => {
  const menu = e.target;
  if (e.newState !== 'open' || !menu.classList?.contains('org-preview-board-menu')) return;
  const at = menu.previousElementSibling.getBoundingClientRect();
  menu.style.left = at.left + 'px';
  menu.style.top = at.bottom + 4 + 'px';
}, true);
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
// h ← up a level, l → down, j ↓ and k ↑ to the next and previous board
// of the level, n and Page Down, p and Page Up through the steps; no wrap
// at either end. In the full view always, inline while focus is in a
// block's bar. On the document: a rebuilt bar can leave the focus outside
// the dialog. A focused select keeps its keys.
const boardMoves = {
  h: 'up', ArrowLeft: 'up', l: 'down', ArrowRight: 'down',
  j: 'next', ArrowDown: 'next', k: 'prev', ArrowUp: 'prev',
  n: 'stepNext', PageDown: 'stepNext', p: 'stepPrev', PageUp: 'stepPrev',
};
document.addEventListener('keydown', e => {
  const move = boardMoves[e.key];
  if (!move || e.ctrlKey || e.altKey || e.metaKey) return;
  if (e.target.closest?.('select, input, textarea, .org-preview-board-menu')) return;
  if (document.querySelector('.org-preview-board-menu:popover-open')) return;
  const el = overlay.open ? view?.d2 : e.target.closest?.('.org-preview-boards')?.closest(D2);
  if (!el || !d2State.has(el)) return;
  e.preventDefault();
  const { tree, board } = d2State.get(el);
  const to = tree.move(board, move, lastChild.get(el));
  if (to) selectBoard(el, to);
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
  const board = e.target.closest('.org-preview-boards button[data-board]');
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
