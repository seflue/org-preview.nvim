# Changelog

All notable changes to `org-preview.nvim` are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!-- next-header -->

## [Unreleased]

### Added

- Local images (`[[file:img.png]]`, `[[../img.png]]`) are shown. They are
  served from the note's git root, or its directory outside a repository;
  only image types, nothing outside that root.

### Changed

- Live updates patch the changed nodes with morphdom instead of replacing
  `<body>`; morphdom 2.7.8 is bundled and served from `/vendor/`.

### Security

- Requests whose `Host` header is not `127.0.0.1:<port>`, `localhost:<port>`
  or the configured host are refused, which blocks DNS rebinding.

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
