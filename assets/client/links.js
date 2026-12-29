import { headingIndex, viewNow } from './places.js';
import { es, post } from './server.js';
import { syncing } from './sync.js';

const main = document.getElementById('org-preview-root');
// Org links (data-org-link) go to Neovim, which opens the target; the
// preview then follows the buffer. So does the table of contents while sync
// is on, as a link to the heading. Each followed link adds a history entry, so Back and Forward walk Neovim's jumplist (C-o, C-i). Entries
// without our state (in-page #anchors) are the browser's own.
if (!Number.isInteger(history.state?.orgPreview)) history.replaceState({ orgPreview: 0 }, '');
let historyPos = history.state.orgPreview;
// What the page showed at each entry when the reader left it. The browser
// would restore its own scroll position at once, in the document that is
// still there, so entries around a followed link leave that to us. A reload
// is the browser's again.
const views = new Map();
// Neovim notes its cursor under this name; another tab has other entries.
const entryName = pos => performance.timeOrigin + '/' + pos;
let returning = false; // the view asked for is not there yet
addEventListener('pagehide', () => { history.scrollRestoration = 'auto'; });
// The message for Neovim when a is clicked, null for a link that is the
// browser's own.
const messageFor = a => {
  if (a.dataset.orgLink) return ['open', { target: a.dataset.orgLink }];
  const index = syncing() && a.closest('#TOC') ? headingIndex(a) : 0;
  return index ? ['heading', { index }] : null;
};
main.addEventListener('click', async e => {
  const a = e.target.closest('a');
  // With a modifier the browser opens an #anchor in a new tab or window.
  const elsewhere = e.ctrlKey || e.metaKey || e.shiftKey || e.altKey;
  const message = a && !(elsewhere && !a.dataset.orgLink) && messageFor(a);
  if (!message) {
    // The browser scrolls back over an #anchor in the same document itself.
    if (a?.getAttribute('href')?.startsWith('#')) history.scrollRestoration = 'auto';
    return;
  }
  e.preventDefault();
  const view = viewNow();
  const [type, msg] = message;
  const res = await post(type, { ...msg, from: entryName(historyPos) }).catch(() => null);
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
  const from = entryName(historyPos);
  // While the last view is on its way, the page still shows another entry's.
  if (!returning) views.set(historyPos, viewNow());
  returning = true;
  historyPos = pos;
  post('jump', { delta, from, to: entryName(pos), view: views.get(pos) }).catch(() => {});
});
es.addEventListener('reveal', () => { returning = false; });
