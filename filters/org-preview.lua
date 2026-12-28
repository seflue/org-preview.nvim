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

-- A src block in a markup language pandoc reads, or a mermaid diagram,
-- shows on two tabs: rendered first, then as code. The page switches them
-- through data-tab. A format this pandoc cannot read leaves the block as it
-- is.
local readers = {
  markdown = "gfm",
  md = "gfm",
  gfm = "gfm",
  org = "org+smart",
  asciidoc = "asciidoc",
  adoc = "asciidoc",
  rst = "rst",
}

-- What the builtin backend's prelude does for the document: only a_{b} is
-- a subscript, and archived subtrees show. A filter cannot require backends.lua, so a change to its
-- prelude or reader belongs here too.
local prelude = { ["org+smart"] = "#+OPTIONS: ^:{} arch:t\n" }

-- A snippet is an example inside the document, not part of it: its
-- headings stay out of the TOC and the anchors scroll sync counts, and raw
-- content shows as code: HTML would enter the page, other formats would
-- vanish. Its links work like the document's.
--
-- The wrappers look the globals up at call time: Span is defined further
-- down.
local snippet_filter = {
  Header = function(h)
    h = Header(h) or h
    h.identifier = ""
    h.classes:insert("unlisted")
    return h
  end,
  Link = function(link)
    return Link(link)
  end,
  Span = function(span)
    return Span(span)
  end,
  RawInline = function(raw)
    return pandoc.Code(raw.text)
  end,
  RawBlock = function(raw)
    return pandoc.CodeBlock(raw.text, { class = raw.format })
  end,
}

local tabbar = pandoc.RawBlock(
  "html",
  '<div class="org-preview-tabbar">'
    .. '<button type="button" data-tab="preview">Preview</button>'
    .. '<button type="button" data-tab="code">Code</button>'
    .. '<button type="button" class="org-preview-wrap">Wrap</button></div>'
)

local function tabs(preview, code)
  return pandoc.Div({
    tabbar,
    pandoc.Div(preview, { class = "org-preview-preview" }),
    pandoc.Div({ code }, { class = "org-preview-code" }),
  }, pandoc.Attr("", { "org-preview-tabs" }, { { "data-tab", "preview" }, { "data-wrap", "on" } }))
end

-- d2 diagrams render on the server (lua/org-preview/d2.lua), from the
-- source this filter leaves in ORG_PREVIEW_D2_DIR. The file is named by the
-- SHA1 of the note's directory and the source: imports and images are
-- relative, so the same source in another directory is another diagram. A
-- source with imports also gets ORG_PREVIEW_D2_REVISION into its hash, which
-- changes when a d2 file is saved. The preview pane's block carries the hash
-- as data-d2. Without ORG_PREVIEW_D2_DIR nothing is written and the page
-- still gets the block.
local d2_dir = os.getenv("ORG_PREVIEW_D2_DIR")
math.randomseed(os.time())

local function keep_d2_source(hash, text)
  if not d2_dir then
    return
  end
  local path = d2_dir .. "/" .. hash .. ".d2"
  local f = io.open(path, "rb")
  if f then
    f:close()
    return
  end
  -- Renamed into place, so d2 never reads a half-written file.
  local tmp = path .. ".tmp" .. math.random(1, 1000000000)
  f = io.open(tmp, "wb")
  if not f then
    return
  end
  f:write(text)
  f:close()
  os.rename(tmp, path)
end

function CodeBlock(block)
  -- The page draws the diagram from the block on the preview tab.
  if block.classes[1] == "mermaid" then
    return tabs({ block }, block)
  end
  if block.classes[1] == "d2" then
    local id = pandoc.system.get_working_directory() .. "\n" .. block.text
    if block.text:find("@", 1, true) then
      id = id .. "\n" .. (os.getenv("ORG_PREVIEW_D2_REVISION") or "")
    end
    local hash = pandoc.utils.sha1(id)
    keep_d2_source(hash, block.text)
    local diagram = block:clone()
    diagram.attributes.d2 = hash
    return tabs({ diagram }, block)
  end
  local reader = readers[block.classes[1]]
  if not reader then
    return nil
  end
  local ok, doc = pcall(pandoc.read, (prelude[reader] or "") .. block.text, reader)
  if not ok then
    return nil
  end
  return tabs(doc:walk(snippet_filter).blocks, block)
end

-- A wide table scrolls in its box instead of overflowing the page; the
-- table itself keeps its own width rules.
function Table(tbl)
  return pandoc.Div({ tbl }, { class = "org-preview-table" })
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
