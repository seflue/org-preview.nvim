import { es, post } from './server.js';
import { headingText } from './words.js';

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
// top when there is none above. Headings match by text, with priority
// cookies, tags and emphasis markers left out on both sides. Headings of a
// previewed snippet are not the document's.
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
