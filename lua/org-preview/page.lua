-- Wraps a backend fragment into a full HTML document with the configured
-- stylesheets and the live-reload client. The client patches <main> with
-- morphdom on each SSE message: unchanged nodes stay, so scroll position and
-- open <details> survive updates. morphdom compares against the new backend
-- output, so a node a script rewrites after rendering (math, diagrams) is
-- reset to its source on the next update unless skipped in onBeforeElUpdated.
local M = {}

local client_script = [[
<script src="/vendor/morphdom-2.7.8.min.js"></script>
<script>
const main = document.getElementById('org-preview-root');
const es = new EventSource('/events');
es.onmessage = e => {
  morphdom(main, '<main>' + JSON.parse(e.data) + '</main>', {
    childrenOnly: true,
    onBeforeElUpdated: (from, to) => {
      // The backend never emits `open`; keep what the reader toggled.
      if (from.tagName === 'DETAILS') to.open = from.open;
      return true;
    },
  });
};
</script>]]

---@param opts { title: string, css: string[], fragment: string }
---@return string html
function M.build(opts)
  local links = {}
  for _, href in ipairs(opts.css) do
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

function M.escape(s)
  return (s:gsub('[<>&"]', { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;", ['"'] = "&quot;" }))
end

return M
