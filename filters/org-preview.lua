-- pandoc Lua filter for the builtin backend.
--
-- The org reader keeps a heading's priority cookie ([#A]) as plain text.
-- Wrap it in <span class="priority" data-priority="A"> so org.css can style
-- it. A cookie is only one at the start of the title, after an optional
-- TODO keyword, as in Org itself.
--
-- Also runs on markdown buffers (pandoc -f gfm).

local function is_keyword(el)
  return el and el.t == "Span" and (el.classes:includes("todo") or el.classes:includes("done"))
end

function Header(h)
  local i = is_keyword(h.content[1]) and 3 or 1
  local el = h.content[i]
  local p = el and el.t == "Str" and el.text:match("^%[#(%w)%]$")
  if not p then
    return nil
  end
  h.content[i] = pandoc.Span({ pandoc.Str(p) }, { class = "priority", priority = p })
  return h
end

-- Links the browser cannot follow carry data-org-link="<org target>"; the
-- page sends that target to Neovim, which decides whether to follow it.
-- Web links and in-page anchors stay plain. A link without a scheme is a
-- file link (pandoc drops the file: prefix), so it gets it back.
local web = { http = true, https = true, mailto = true }

function Link(link)
  local target = link.target
  -- "other.org::*Sec" has no scheme: "::" starts an org search.
  local scheme = not target:match("^[^:]*::") and target:match("^(%a[%w+.-]*):")
  if web[scheme and scheme:lower()] or target:match("^#") or target:match("^//") or target == "" then
    return nil
  end
  if not scheme and not target:find("::", 1, true) then
    -- Markdown links are URLs: "my%20note.md#setup" is the file "my note.md";
    -- the #fragment has no Org counterpart and is dropped.
    target = target:gsub("#.*$", ""):gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  end
  if not scheme then
    target = "file:" .. target
  end
  link.attributes["org-link"] = target
  return link
end

-- The org reader turns [[*Heading]] into an unlinked span around
-- emphasised text; it becomes a plain link.
function Span(span)
  if not span.classes:includes("spurious-link") or not span.attributes.target then
    return nil
  end
  local text = pandoc.Str(pandoc.utils.stringify(span.content))
  return pandoc.Link({ text }, "#", "", { ["org-link"] = span.attributes.target })
end
