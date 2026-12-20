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

-- Rex focus-mono: an unfocused nvim pane goes gray, like every other unfocused
-- Rex pane (~/.config/rex/focus-mono.lua grays the 16-color palette, which
-- nvim's hex colors ignore). Each color becomes a neutral gray of the same
-- lightness at 60%, the same math as the Rex script. Dark mode only.
if vim.env.REX_BLOCK and not vim.env.TMUX then
  local saved = nil

  local function lin(c)
    if c <= 0.04045 then return c / 12.92 end
    return ((c + 0.055) / 1.055) ^ 2.4
  end
  local function gray(rgb)
    local r, g, b = bit.rshift(rgb, 16) / 255, bit.band(bit.rshift(rgb, 8), 255) / 255, bit.band(rgb, 255) / 255
    local y = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    local l = 903.3 * y
    if y > 0.008856 then l = 116 * y ^ (1 / 3) - 16 end
    l = l * 0.60
    local y2 = l / 903.3
    if l > 8 then y2 = ((l + 16) / 116) ^ 3 end
    local v = 12.92 * y2
    if y2 > 0.0031308 then v = 1.055 * y2 ^ (1 / 2.4) - 0.055 end
    local n = math.floor(v * 255 + 0.5)
    return n * 65536 + n * 256 + n
  end

  local group = vim.api.nvim_create_augroup("RexFocusMono", { clear = true })
  vim.api.nvim_create_autocmd("FocusLost", {
    group = group,
    callback = function()
      if saved or vim.o.background ~= "dark" then return end
      saved = vim.api.nvim_get_hl(0, {})
      for name, hl in pairs(saved) do
        if not hl.link then
          local mono = vim.deepcopy(hl)
          for _, key in ipairs({ "fg", "bg", "sp" }) do
            if mono[key] then mono[key] = gray(mono[key]) end
          end
          vim.api.nvim_set_hl(0, name, mono)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      if not saved then return end
      for name, hl in pairs(saved) do
        if not hl.link then vim.api.nvim_set_hl(0, name, hl) end
      end
      saved = nil
    end,
  })
  -- A colorscheme change while unfocused makes the saved copy stale.
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = function() saved = nil end })
end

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
