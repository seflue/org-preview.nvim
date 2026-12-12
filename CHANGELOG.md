# Changelog

All notable changes to `org-preview.nvim` are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!-- next-header -->

## [Unreleased]

### Added

- Local images (`[[file:img.png]]`, `[[../img.png]]`) are shown, also from
  outside the note's repository. Only the images the note links are
  served, and only image types. Scripts in an SVG do not run, even when
  the image is opened on its own.
- Org look: a bundled stylesheet for TODO/DONE, priorities, tags and
  special blocks as callouts; code highlighting follows the light/dark
  setting.
- Eight themes: VitePress, Zensical, Starlight, mdBook, and Flexoki and
  Modus each with serif or sans text. A picker at the foot of the contents
  sidebar switches the theme and light/dark, and under "Advanced" single
  values such as fonts, size and line height; the browser remembers the
  choice. The `theme` option sets the theme a page starts with
  (`"VitePress"` by default). The fonts are bundled with their licences
  (SIL OFL 1.1).
- Wide tables and code blocks scroll sideways within the page; code in a
  table cell stays on one line.
- Math renders with KaTeX 0.18.9 (bundled). Rendered math survives live
  updates and re-renders only when its source changes.
- `#+begin_src mermaid` blocks render as diagrams with Mermaid 12.0.0
  (bundled). A diagram with an error keeps its last good version and shows
  the message above it.
- A line pandoc cannot read no longer leaves the page empty: it shows as
  marked plain text and the rest of the document renders. A banner above
  the content names the line and links to it. When no line explains the
  failure, the page keeps its last good content under the error.
- Src blocks in Markdown, Org, AsciiDoc or reStructuredText, and Mermaid
  blocks, show on two tabs: rendered first, the code second, with a
  switch for line wrapping. Headings in such a snippet stay out of the
  table of contents; raw HTML in it shows as code.
- `#+begin_src d2` blocks (and `d2` fences in markdown) render with the
  `d2` CLI, if installed (0.9.0 or newer). A diagram with layers,
  scenarios or steps gets a board navigation with a breadcrumb and a
  stepper, also in the fullscreen view. `hjkl` or the arrow keys move
  between boards, `n`/`p` or PageDown/PageUp between steps; links between
  boards work. The diagram's own `d2-config` wins;
  otherwise TALA and a theme that follows the page's light/dark scheme.
  Icon URLs that do not load show as a dashed frame.
- Clicking a diagram opens it fullscreen: the wheel zooms, dragging pans,
  and it downloads as `.svg`. Live updates leave the open view alone.
- `mermaid_style` option: `"classic"` (dagre layout, classic look, the
  default) or `"modern"` (Mermaid 12's ELK layout and neo look).
  `:OrgPreviewMermaidToggle` switches between them; an open page re-renders
  its diagrams without a reload.
- Citations via `--citeproc` and `#+bibliography:`; `csl` option for the
  citation style. pandoc reads `org+smart`.
- Checkboxes in the preview are read-only.
- Org links in the page open their target in Neovim: `file:` links (also
  to `.md`), `::*Heading`, `::#custom-id`, `::42` and `::text` searches,
  `[[*Heading]]`, and `id:` links through nvim-orgmode. The page scrolls
  to a heading the link led to. Browser Back and Forward are `C-o` and
  `C-i` in Neovim. Other link types such as `shell:` are refused, and so
  are links to binary files such as PDFs; a refusal shows as one line in
  Neovim.
- The preview follows the active Org or markdown buffer; markdown is read
  as GitHub markdown. `follow` option and `:OrgPreviewFollowToggle` turn
  it off; an `on_navigate(bufnr, filetype)` hook can take a buffer over.

- Scroll sync between Neovim and the page. Moving the cursor or scrolling
  the window (also from a picker) scrolls the page to the same text at the same relative height and shows a marker in
  the left margin; scrolling the page scrolls the Neovim window; selecting
  text in the page jumps to it in Neovim. Positions are matched by exported
  heading and, in Org files, by the words of the line within its section,
  so the marker sits on the cursor's line under large headings, after
  drawers and images, and inside wrapped paragraphs; `COMMENT` and
  `noexport` headings are skipped as pandoc skips them. A scroll that
  Neovim animates does not pull the page back. `sync` option and
  `:OrgPreviewSyncToggle` turn it off.

### Changed

- The `css` option is empty by default: the bundled themes replace
  water.css. Set `css` to keep a stylesheet on top of them.
- Live updates patch the changed nodes with morphdom instead of replacing
  `<body>`; morphdom 2.7.8 is bundled and served from `/vendor/`.
- The pandoc backend reads Org with `#+OPTIONS: ^:{}`: `file_name` stays as
  written, only `a_{b}` is a subscript. A `^:` option in the file applies
  from its line on.

### Security

- Requests whose `Host` header is not `127.0.0.1:<port>`, `localhost:<port>`
  or the configured host are refused, which blocks DNS rebinding.
- The page's requests to Neovim (`POST /open`, `/jump`) need the page's
  own `Origin` and a JSON body of at most 4 KiB, so other sites cannot
  send them. Followed files stay below the note's git root.
- The page runs only the plugin's scripts (`Content-Security-Policy`).
  Raw HTML from an Org file is shown, but its scripts, event handlers and
  `javascript:` links do not run.

## [0.1.0] - 2026-09-20

### Added

- `:OrgPreview` / `:OrgPreviewStop` / `:OrgPreviewToggle`: live browser
  preview of the current Org buffer, unsaved, via pandoc and a pure-Lua
  `vim.uv` HTTP server with Server-Sent Events.
- Pluggable backends (`cmd` or `render` function); `pandoc` built in.
- Configurable stylesheets, default water.css; table of contents.
- Free port per Neovim instance (`port = 0`), kept across stop/start so open
  tabs reconnect; fixed port still configurable.
- `:checkhealth org-preview`.

<!-- next-url -->
[Unreleased]: https://github.com/seflue/org-preview.nvim/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/seflue/org-preview.nvim/commits/v0.1.0
