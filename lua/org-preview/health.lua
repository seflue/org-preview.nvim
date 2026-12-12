local M = {}

function M.check()
  vim.health.start("org-preview")

  if vim.fn.has("nvim-0.10") == 1 then
    vim.health.ok("Neovim " .. tostring(vim.version()))
  else
    vim.health.error("Neovim >= 0.10 required (vim.system, vim.uv, vim.ui.open)")
  end

  local ok, backend = pcall(require("org-preview.backends").get, require("org-preview").opts.backend)
  if not ok then
    vim.health.error(tostring(backend))
  elseif backend.render then
    vim.health.ok("backend: custom render function")
  elseif vim.fn.executable(backend.cmd[1]) == 1 then
    vim.health.ok("backend: " .. backend.cmd[1] .. " found (" .. vim.fn.exepath(backend.cmd[1]) .. ")")
  else
    vim.health.error(
      "backend command not executable: " .. backend.cmd[1],
      { "Install " .. backend.cmd[1] .. " or configure another backend" }
    )
  end

  -- d2 is optional: without it d2 blocks show their source with a notice.
  if vim.fn.executable("d2") == 1 then
    local out = vim.system({ "d2", "--version" }, { text = true }):wait(5000)
    local version = vim.version.parse(vim.trim(out.stdout or ""))
    if not version then
      vim.health.warn("d2 found, but d2 --version names no version")
    elseif vim.version.cmp(version, { 0, 9, 0 }) >= 0 then
      vim.health.ok(("d2 %s found (%s)"):format(tostring(version), vim.fn.exepath("d2")))
    else
      vim.health.warn(
        "d2 older than 0.9.0: " .. vim.trim(out.stdout or ""),
        { "Install d2 0.9.0 or newer; older versions lack the TALA layout" }
      )
    end
  else
    vim.health.info("d2 not found: d2 blocks show as code with a notice")
  end

  if pcall(require, "orgmode") then
    vim.health.ok("nvim-orgmode found: id: links resolve")
  else
    vim.health.info("nvim-orgmode not found: id: links are refused")
  end
end

return M
