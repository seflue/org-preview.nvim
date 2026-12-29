# Changelog

All notable changes to `org-preview.nvim` are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!-- next-header -->

## [Unreleased]

### Added

- The browser tab shows the file, its project and an icon with the project's
  initials. Put an `.org-preview.svg` into the project root to use your own
  icon.

### Changed

- On a line of a D2 diagram's source, the page shows the board of that line and
  highlights the shape or connection there. While the cursor is in a D2 or
  Mermaid diagram, the page stays at the diagram and no longer jumps to similar
  words elsewhere.
- A click in the table of contents moves the cursor in Neovim to that heading.
  `C-o` or the browser's Back button returns.
- D2 diagrams have a margin of 24 px instead of 100 and appear in their natural
  size, so a small one is no longer blown up to the full width. A `pad` in the
  diagram's `d2-config` wins.
- The line with the cursor stays in view when the window, the sidebar or the
  theme changes.
- The block around a D2 diagram is as high as the board it shows. Before, it
  kept the height of the tallest one.
- The cursor marker is as high as the line it marks. On a heading that wraps, it
  covers all lines.
- Subtrees tagged `ARCHIVE` appear in the preview. Before, only their heading
  did. `#+OPTIONS: arch:headline` brings that back.
- Mermaid diagrams use Mermaid 13 and its new look. Set
  `mermaid_style = "classic"` to keep the old one.
- When pandoc cannot read a line, the banner that names it appears sooner on
  long files.

### Removed

- Mermaid diagrams no longer support the ELK layout or `$$` math in labels.
  Mermaid 13 moved both to separate packages.

### Fixed

- Scrolling the page past a diagram or a block with tabs moves Neovim evenly
  through the source.
- pandoc processes no longer pile up when pandoc hangs on a line, for example
  on a table cell with `\{x\}`.
- A followed link shows its target in the upper part of the page. Before, a
  target near the end of a file appeared at the bottom.
- The browser's Back and Forward buttons return to the place on the page where
  you left it. They also work after a click in the table of contents.
- The title of the browser tab changes when the preview switches to another
  file.
- A D2 diagram stays on the board you selected when you add its first
  scenario or step.
- Scroll sync finds the cursor's line when it contains symbols such as `→` or
  is a heading of level 4 or deeper.
- Scroll sync no longer drifts after a heading of level 4 or deeper or after
  an archived subtree.
- The cursor marker stays at the heading while the cursor is in a section that
  shows no text.
- Links to a heading no longer end in a code block that contains the same
  heading. If two headings have the same name, the page scrolls to the one
  the link leads to.
- The cursor marker stays at its line when the layout changes, for example
  when you toggle the sidebar or switch the theme.

## [0.2.1] - 2026-12-27

### Fixed

- The `theme` option applies until you pick a theme in the browser. Before,
  a later change of the option had no effect.

## [0.2.0] - 2026-12-26

### Added

- Preview Markdown files.
- Render Mermaid and D2 diagrams. Click one to open it fullscreen, zoom,
  pan and download it as SVG. D2 needs the `d2` CLI.
- Render LaTeX math.
- Render citations from `#+bibliography:`.
- Show local images.
- Show src blocks in Markdown, Org, AsciiDoc and reStructuredText rendered,
  with the code on a second tab.
- Scroll the preview and Neovim in sync, in both directions.
- Move the cursor in Neovim by selecting text in the preview.
- Switch the preview to the Org or Markdown buffer you enter.
- Open links to files and headings in Neovim. `id:` links need
  nvim-orgmode.
- Pick one of eight themes, light or dark, and change fonts and text size
  in the preview.
- Show the table of contents in a sidebar or above the text.
- Set the new options `theme`, `mermaid_style`, `csl`, `follow`, `sync` and
  `on_navigate`. See `:help org-preview`.

### Changed

- The preview uses the bundled VitePress theme instead of water.css.
  Stylesheets set in `css` are loaded on top of it.
- The preview works offline, except for stylesheets set in `css`.

### Fixed

- The preview keeps updating when pandoc cannot read a line. The line is
  shown as plain text, and a banner links to it.
- `file_name` keeps its underscore in Org files, and only `a_{b}` is a
  subscript. Put `#+OPTIONS: ^:t` at the top of a file to make `a_b` a
  subscript again.

### Security

- Scripts in the previewed file no longer run in the browser.
- Other websites can no longer read the preview through DNS rebinding.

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
[Unreleased]: https://github.com/seflue/org-preview.nvim/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/seflue/org-preview.nvim/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/seflue/org-preview.nvim/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/seflue/org-preview.nvim/commits/v0.1.0
