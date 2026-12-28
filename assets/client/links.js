import { headingNamed } from './places.js';
import { es, post } from './server.js';

const main = document.getElementById('org-preview-root');
// Org links (data-org-link) go to Neovim, which opens the target; the
// preview then follows the buffer. Each followed link adds a history
// entry, so Back and Forward walk Neovim's jumplist (C-o, C-i). Entries
// without our state (in-page #anchors) are the browser's own.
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
// top when there is none above.
es.addEventListener('reveal', e => {
  const { heading, nth } = JSON.parse(e.data);
  if (heading === null) return scrollTo(0, 0);
  headingNamed(heading, nth)?.scrollIntoView();
});
