local eq = MiniTest.expect.equality
local page = require("org-preview.page")

local T = MiniTest.new_set()

T["build wraps fragment with css links and reload client"] = function()
  local html = page.build({ title = "a<b", css = { "x.css", "y.css" }, fragment = "<p>hi</p>" })
  eq(html:find("<title>a&lt;b</title>", 1, true) ~= nil, true)
  eq(html:find('<link rel="stylesheet" href="x.css">', 1, true) ~= nil, true)
  eq(html:find('<link rel="stylesheet" href="y.css">', 1, true) ~= nil, true)
  eq(html:find("<p>hi</p>", 1, true) ~= nil, true)
  eq(html:find("new EventSource('/events')", 1, true) ~= nil, true)
end

T["build puts the fragment in main and patches it with morphdom"] = function()
  local html = page.build({ title = "t", css = {}, fragment = "<p>hi</p>" })
  eq(html:find('<main id="org-preview-root">\n<p>hi</p>\n</main>', 1, true) ~= nil, true)
  eq(html:find('<script src="/vendor/morphdom-2.7.8.min.js"></script>', 1, true) ~= nil, true)
  eq(html:find("innerHTML", 1, true), nil)
  -- The client must sit outside <main>, or a patch would remove it.
  eq(html:find("</main>", 1, true) < html:find("EventSource", 1, true), true)
end

return T
