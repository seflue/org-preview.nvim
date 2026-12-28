import { viewNow } from './places.js';
import { es, post } from './server.js';

const main = document.getElementById('org-preview-root');
// Org links (data-org-link) go to Neovim, which opens the target; the
// preview then follows the buffer. Each followed link adds a history
// entry, so Back and Forward walk Neovim's jumplist (C-o, C-i). Entries
// without our state (in-page #anchors) are the browser's own.
if (!Number.isInteger(history.state?.orgPreview)) history.replaceState({ orgPreview: 0 }, '');
let historyPos = history.state.orgPreview;
// What the page showed at each entry when the reader left it. The browser
// would restore its own scroll position at once, in the document that is
// still there, so entries around a followed link leave that to us. A reload
// is the browser's again.
const views = new Map();
let returning = false; // the view asked for is not there yet
addEventListener('pagehide', () => { history.scrollRestoration = 'auto'; });
main.addEventListener('click', async e => {
  // The browser scrolls back over an #anchor in the same document itself.
  if (e.target.closest('a[href^="#"]')) history.scrollRestoration = 'auto';
  const a = e.target.closest('a[data-org-link]');
  if (!a) return;
  e.preventDefault();
  const view = viewNow();
  const res = await post('open', { target: a.dataset.orgLink }).catch(() => null);
  if (!res?.ok) return;
  returning = false;
  views.set(historyPos, view);
  // The entry may be an #anchor without our state; Back has to find it.
  history.replaceState({ orgPreview: historyPos }, '');
  history.scrollRestoration = 'manual';
  history.pushState({ orgPreview: ++historyPos }, '');
});
addEventListener('popstate', e => {
  const pos = e.state?.orgPreview;
  if (!Number.isInteger(pos) || pos === historyPos) return;
  const delta = pos - historyPos;
  // While the last view is on its way, the page still shows another entry's.
  if (!returning) views.set(historyPos, viewNow());
  returning = true;
  historyPos = pos;
  post('jump', { delta, view: views.get(pos) }).catch(() => {});
});
es.addEventListener('reveal', () => { returning = false; });
