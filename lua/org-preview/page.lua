-- Wraps a backend fragment into a full HTML document with the plugin's and
-- the configured stylesheets and the browser client (assets/client/main.js).
local M = {}

-- Before the configured css, so a user stylesheet can override them.
local stylesheets = { "/vendor/katex.min.css", "/style/highlight.css", "/style/org.css" }

local client_script = [[
<script src="/vendor/morphdom.min.js"></script>
<script src="/vendor/katex.min.js"></script>
<script src="/vendor/mermaid.min.js"></script>
<script src="/vendor/theme.js"></script>
<script type="module" src="/client/main.js"></script>]]

-- Content-Security-Policy of the page. Raw HTML from the Org file reaches
-- the page as is, so an onerror= or javascript: in it would run in the
-- preview origin and could read /asset and /events. Only the served files
-- run, which are the plugin's scripts. object-src and base-uri keep a file
-- from loading plugins or moving the page's relative URLs.
M.csp = "script-src 'self'; object-src 'none'; base-uri 'none'"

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

-- Values for the mermaid_style option: the mermaid theme they use on a light
-- and on a dark page. classic is the look mermaid had up to version 12.
M.mermaid_styles = {
  modern = { light = "default", dark = "dark" },
  classic = { light = "classic", dark = "classic-dark" },
}

---@param opts { title: string, icon?: string, css: string[], fragment: string, mermaid_style?: string, theme?: string }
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
    opts.icon and ('<link rel="icon" type="image/svg+xml" href="%s">'):format(M.escape(opts.icon)) or "",
    table.concat(links, "\n"),
    "</head>",
    ('<body class="org-preview-toc-sidebar" data-org-preview-theme="%s" data-org-preview-mermaid="%s">'):format(
      M.escape(opts.theme or M.themes[1]),
      M.escape(vim.json.encode(M.mermaid_styles[opts.mermaid_style or "modern"]))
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
