local eq = MiniTest.expect.equality
local page = require("org-preview.page")

local T = MiniTest.new_set()

--- Source of a client file.
local function client(name)
  return table.concat(vim.fn.readfile("assets/client/" .. name), "\n")
end

T["build wraps fragment with css links and reload client"] = function()
  local html = page.build({ title = "a<b", css = { "x.css", "y.css" }, fragment = "<p>hi</p>" })
  eq(html:find("<title>a&lt;b</title>", 1, true) ~= nil, true)
  eq(html:find('<link rel="stylesheet" href="x.css">', 1, true) ~= nil, true)
  eq(html:find('<link rel="stylesheet" href="y.css">', 1, true) ~= nil, true)
  eq(html:find("<p>hi</p>", 1, true) ~= nil, true)
  eq(html:find('<script type="module" src="/client/main.js"></script>', 1, true) ~= nil, true)
end

T["build puts the fragment in main and patches it with morphdom"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "<p>hi</p>" })
  eq(html:find('<main id="org-preview-root">\n<p>hi</p>\n</main>', 1, true) ~= nil, true)
  eq(html:find('<script src="/vendor/morphdom.min.js"></script>', 1, true) ~= nil, true)
  for _, file in ipairs(vim.fn.glob("assets/client/*.js", true, true)) do
    eq(client(vim.fs.basename(file)):find("innerHTML", 1, true), nil)
  end
  -- The client must sit outside <main>, or a patch would remove it.
  eq(html:find("</main>", 1, true) < html:find("/client/main.js", 1, true), true)
end

T["build links the plugin stylesheets before the configured ones"] = function()
  local html = page.build({ title = "t", css = { "user.css" }, fragment = "" })
  local katex = html:find('<link rel="stylesheet" href="/vendor/katex.min.css">', 1, true)
  local highlight = html:find('<link rel="stylesheet" href="/style/highlight.css">', 1, true)
  local org = html:find('<link rel="stylesheet" href="/style/org.css">', 1, true)
  local user = html:find('<link rel="stylesheet" href="user.css">', 1, true)
  eq(katex ~= nil and highlight ~= nil and org ~= nil, true)
  -- Configured stylesheets come last so they can override the plugin's.
  eq(katex < user and highlight < user and org < user, true)
end

T["banner links each defused line"] = function()
  local html = page.banner({ { line = 79, message = "unexpected <end>" } })
  eq(html:find('<div class="caution org-preview-banner" role="alert">', 1, true) ~= nil, true)
  eq(html:find('<a href="#org-preview-unparsed-79">Line 79</a>: unexpected &lt;end&gt;', 1, true) ~= nil, true)
end

T["banner of a failed render shows the error, lines without links"] = function()
  local html = page.banner({ { line = 3, message = "m" } }, "pandoc exited 64: <x>")
  eq(html:find("<li>Line 3: m</li>", 1, true) ~= nil, true)
  eq(html:find("<pre>pandoc exited 64: &lt;x&gt;</pre>", 1, true) ~= nil, true)
  eq(html:find("<a ", 1, true), nil)
end

T["build loads KaTeX for math rendering"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "" })
  eq(html:find('<script src="/vendor/katex.min.js"></script>', 1, true) ~= nil, true)
end

T["build loads mermaid for diagram rendering"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "" })
  eq(html:find('<script src="/vendor/mermaid.min.js"></script>', 1, true) ~= nil, true)
end

local function mermaid_config(html)
  local attr = html:match(' data%-org%-preview%-mermaid="([^"]*)">')
  return attr and vim.json.decode((attr:gsub("&quot;", '"'):gsub("&amp;", "&")))
end

T["build hands the mermaid style to the client"] = function()
  local classic = page.build({ title = "t", css = {}, fragment = "", mermaid_style = "classic" })
  eq(mermaid_config(classic), { light = "classic", dark = "classic-dark" })
  local modern = page.build({ title = "t", css = {}, fragment = "", mermaid_style = "modern" })
  eq(mermaid_config(modern), { light = "default", dark = "dark" })
  eq(mermaid_config(page.build({ title = "t", css = {}, fragment = "" })), { light = "default", dark = "dark" })
end

T["build hands the default theme to the theme picker"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "", theme = "Zensical" })
  eq(html:find(' data-org-preview-theme="Zensical" ', 1, true) ~= nil, true)
  eq(html:find('<script src="/vendor/theme.js"></script>', 1, true) ~= nil, true)
end

T["client switches the mermaid style on a mermaid event"] = function()
  local js = client("diagrams.js")
  eq(js:find("es.addEventListener('mermaid'", 1, true) ~= nil, true)
  -- The style only sets the theme, never the security level.
  eq(js:find("theme: JSON.parse(mermaidStyle)[pageScheme]", 1, true) ~= nil, true)
  eq(js:find("securityLevel: 'strict'", 1, true) ~= nil, true)
end

T["client draws diagrams, not their copies on a code tab"] = function()
  local js = client("diagrams.js")
  local _, defined = js:find("const DIAGRAM = 'pre.mermaid:not(.org-preview-code pre)';", 1, true)
  eq(defined ~= nil, true)
  eq(client("main.js"):find("{ selector: DIAGRAM, render: renderDiagram }", 1, true) ~= nil, true)
  -- Rendering, the style switch and the overlay's numbering all go by DIAGRAM.
  eq(js:find("pre.mermaid", defined, true), nil)
  eq(client("main.js"):find("pre.mermaid", 1, true), nil)
end

T["client switches a block's tab and wrapping, and keeps them across updates"] = function()
  local js = client("main.js")
  eq(js:find("e.target.closest('.org-preview-tabbar button')", 1, true) ~= nil, true)
  -- The backend always emits the defaults; the reader's choice stays.
  eq(js:find("Object.assign(to.dataset, { tab: from.dataset.tab, wrap: from.dataset.wrap });", 1, true) ~= nil, true)
end

T["client counts headings of the document, not of a previewed snippet"] = function()
  -- The filter leaves the id off a snippet's headings (test_backends.lua).
  local js = client("places.js")
  eq(js:find("main.querySelectorAll(':is(h1, h2, h3, h4, h5, h6)[id]')", 1, true) ~= nil, true)
  eq(select(2, js:gsub("h1, h2", "")), 1)
end

T["build puts the diagram overlay outside main"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "" })
  local overlay = html:find('<dialog id="org-preview-overlay"', 1, true)
  eq(overlay ~= nil, true)
  -- morphdom patches only <main>; live updates must not touch an open overlay.
  eq(html:find("</main>", 1, true) < overlay, true)
end

T["build puts the TOC toggle outside main"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "" })
  local toggle = html:find('<button type="button" id="org-preview-toc-toggle"', 1, true)
  eq(toggle ~= nil, true)
  -- morphdom patches only <main>; an update must not reset the toggle.
  eq(html:find("</main>", 1, true) < toggle, true)
end

T["fragment makes checkboxes read-only"] = function()
  local html = page.fragment(
    '<li><label><input type="checkbox" />open</label></li>\n'
      .. '<li><label><input type="checkbox" checked="" />done</label></li>'
  )
  eq(
    html,
    '<li><label><input type="checkbox" disabled="" />open</label></li>\n'
      .. '<li><label><input type="checkbox" disabled="" checked="" />done</label></li>'
  )
end

T["fragment leaves checkboxes that are already disabled alone"] = function()
  local html = '<input type="checkbox" disabled="" />'
  eq(page.fragment(html), html)
  eq(
    page.fragment('<input type="checkbox" class="not-disabled" />'),
    '<input type="checkbox" disabled="" class="not-disabled" />'
  )
end

T["fragment leaves a defused heading's id to the heading, not its TOC entry"] = function()
  local span = '<span class="org-preview-unparsed" id="org-preview-unparsed-9" tabindex="0"'
    .. ' aria-describedby="org-preview-reason-9">H<span class="org-preview-reason"'
    .. ' id="org-preview-reason-9" role="tooltip"><span>why</span><code>x</code></span></span>'
  local html = page.fragment(
    '<nav id="TOC" role="doc-toc"><ul><li><a href="#h">'
      .. span
      .. '</a></li></ul></nav>\n<h2 id="h">'
      .. span
      .. "</h2>"
  )
  eq(
    html,
    '<nav id="TOC" role="doc-toc"><ul><li><a href="#h"><span class="org-preview-unparsed">H</span></a></li></ul></nav>\n'
      .. '<h2 id="h">'
      .. span
      .. "</h2>"
  )
end

T["build sends org link clicks to Neovim and maps history to the jumplist"] = function()
  local js = client("links.js")
  eq(js:find("a.dataset.orgLink", 1, true) ~= nil, true)
  eq(js:find("['open', { target: a.dataset.orgLink }]", 1, true) ~= nil, true)
  eq(js:find("history.pushState(", 1, true) ~= nil, true)
  eq(js:find("post('jump', { delta, from, to: entryName(pos), view: views.get(pos) })", 1, true) ~= nil, true)
  eq(js:find("es.addEventListener('reveal'", 1, true) ~= nil, true)
end

T["build places Neovim's cursor on a sync event, outside main"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "" })
  local marker = html:find('<div id="org-preview-cursor"', 1, true)
  eq(marker ~= nil, true)
  -- morphdom patches only <main>; an update must not remove the marker.
  eq(html:find("</main>", 1, true) < marker, true)
  local js = client("sync.js")
  eq(js:find("es.addEventListener('sync'", 1, true) ~= nil, true)
  -- Lets the scroll listener tell its own scrolls from the reader's.
  eq(js:find("scrollCausedBySync", 1, true) ~= nil, true)
end

return T
