// The page's client. It patches <main> with morphdom on each SSE message:
// unchanged nodes stay, so scroll position and open <details> survive
// updates.
//
// Client-side rendering (math, diagrams) goes through `renderers`: a
// renderer names the backend's source node by selector and rewrites that
// node's contents in place. A rendered node keeps its backend HTML in
// data-org-preview-src. morphdom compares against the new backend output,
// which still holds the source, so it would reset rendered nodes on every
// update; onBeforeElUpdated skips them instead. When the source changed,
// the node is handed to its renderer with the new source after the patch,
// still showing the old output until the renderer replaces it.
//
// A click on a rendered diagram opens a copy of it in a <dialog> after
// <main>, out of morphdom's reach, with zoom, pan and SVG download. A d2
// diagram brings its board navigation along.
import { D2, DIAGRAM, SRC, renderD2, renderDiagram, showsDrawing } from './diagrams.js';
import { es } from './server.js';
import './links.js';
import './sync.js';

const main = document.getElementById('org-preview-root');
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
// The tab names the file and its project; both change when the preview
// follows another buffer.
es.addEventListener('tab', e => {
  const { title, icon } = JSON.parse(e.data);
  const link = document.querySelector('link[rel="icon"]');
  document.title = title;
  if (link.getAttribute('href') !== icon) link.href = icon;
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
// A block with tabs (from the pandoc filter) shows the tab its data-tab
// names; the wrap button flips data-wrap. org.css does the rest.
main.addEventListener('click', e => {
  const button = e.target.closest('.org-preview-tabbar button');
  if (!button) return;
  const block = button.closest('.org-preview-tabs');
  if (button.dataset.tab) {
    block.dataset.tab = button.dataset.tab;
    showsDrawing(block);
  } else block.dataset.wrap = block.dataset.wrap === 'on' ? 'off' : 'on';
});
