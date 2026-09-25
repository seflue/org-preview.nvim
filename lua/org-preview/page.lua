-- Wraps a backend fragment into a full HTML document with the plugin's and
-- the configured stylesheets and the live-reload client. The client patches
-- <main> with morphdom on each SSE message: unchanged nodes stay, so scroll
-- position and open <details> survive updates.
--
-- Client-side rendering (math, later diagrams) goes through `renderers`: a
-- renderer names the backend's source node by selector and rewrites that
-- node's contents in place. A rendered node keeps its backend HTML in
-- data-org-preview-src. morphdom compares against the new backend output,
-- which still holds the source, so it would reset rendered nodes on every
-- update; onBeforeElUpdated skips them instead. When the source changed,
-- the node is handed to its renderer with the new source after the patch,
-- still showing the old output until the renderer replaces it.
local M = {}

-- Before the configured css, so a user stylesheet can override them.
local stylesheets = { "/vendor/katex.min.css", "/style/highlight.css", "/style/org.css" }

local client_script = [[
<script src="/vendor/morphdom.min.js"></script>
<script src="/vendor/katex.min.js"></script>
<script>
const main = document.getElementById('org-preview-root');
const SRC = 'data-org-preview-src';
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
      return true;
    },
  });
  for (const [el, source] of changed) render(el, source);
  renderNew();
};
</script>]]

---@param opts { title: string, css: string[], fragment: string }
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
    "</head><body>",
    '<main id="org-preview-root">',
    opts.fragment,
    "</main>",
    client_script,
    "</body></html>",
  }, "\n")
end

--- Prepare backend output for the page: checkboxes become read-only, since
--- ticking one in the browser would not change the Org file.
---@param html string
---@return string
function M.fragment(html)
  return (
    html:gsub('<input type="checkbox"([^>]*)>', function(rest)
      if not (rest .. " "):find("%sdisabled[%s=/]") then
        return '<input type="checkbox" disabled=""' .. rest .. ">"
      end
    end)
  )
end

function M.escape(s)
  return (s:gsub('[<>&"]', { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;", ['"'] = "&quot;" }))
end

return M
