-- pandoc Lua filter for the builtin backend.
--
-- The org reader keeps a heading's priority cookie ([#A]) as plain text.
-- Wrap it in <span class="priority" data-priority="A"> so org.css can style
-- it. A cookie is only one at the start of the title, after an optional
-- TODO keyword, as in Org itself.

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
