-- Autocmds are automatically loaded on the VeryLazy event
-- Default autocmds that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/autocmds.lua
--
-- Add any additional autocmds here
-- with `vim.api.nvim_create_autocmd`
--
-- Or remove existing autocmds by their group name (which is prefixed with `lazyvim_` for the defaults)
-- e.g. vim.api.nvim_del_augroup_by_name("lazyvim_wrap_spell")

-- WHY: LazyVim turns spellcheck on for markdown/text/gitcommit. Notes full of
-- code names (compatibleTrackTypes, OneDrive) light up yellow. Off.
pcall(vim.api.nvim_del_augroup_by_name, "lazyvim_wrap_spell")

local obsidian_vault = "/Users/ejfox/Library/Mobile Documents/iCloud~md~obsidian/Documents/"

-- Prose: soft wrap at word boundaries, and show markup as typed (LazyVim's
-- conceallevel=2 hides backticks/asterisks, so the cursor seems to jump
-- sideways). Obsidian vaults keep concealing: obsidian.nvim's UI needs it.
vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("ProseWrap", { clear = true }),
  pattern = { "markdown", "text" },
  callback = function(ev)
    vim.wo.wrap = true
    vim.wo.linebreak = true
    vim.opt_local.spell = false
    if not vim.api.nvim_buf_get_name(ev.buf):find(obsidian_vault, 1, true) then
      vim.opt_local.conceallevel = 0
    end
  end,
})

-- Check all plugin configs on startup (silent if OK, notify if broken)
vim.api.nvim_create_autocmd("VimEnter", {
  group = vim.api.nvim_create_augroup("CheckPlugins", { clear = true }),
  callback = function()
    local check_script = vim.fn.stdpath("config") .. "/check-plugins.sh"
    vim.fn.jobstart({ "bash", check_script }, {
      stdout_buffered = true,
      on_stdout = function(_, data)
        if data and #data > 1 and data[1] ~= "" then
          -- Show errors
          vim.notify(table.concat(data, "\n"), vim.log.levels.WARN)
        end
      end,
    })
  end,
})
