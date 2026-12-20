-- ============================================================================
-- NEOVIM OPTIONS
-- ============================================================================
-- These settings override LazyVim defaults. Most are about creating a
-- minimal, distraction-free editing experience with smart defaults.
--
-- LazyVim defaults: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua

-- ============================================================================
-- ANIMATIONS (via snacks.nvim, replaces mini.animate)
-- ============================================================================
vim.g.snacks_animate = true

-- Rex speaks the kitty graphics protocol (it's built on libghostty), but
-- snacks.image only knows kitty / ghostty / wezterm by name. Say "ghostty".
if vim.env.REX_BLOCK and not vim.env.TMUX then
  vim.env.SNACKS_GHOSTTY = "1"
end

-- ============================================================================
-- REX RESUME (OSC 7577): nvim comes back after a Rex server restart
-- ============================================================================
-- Each time a session file is written, tell Rex "nvim -S <that file>". Rex only
-- trusts files under ~/.local/state/nvim/sessions (rule in ~/.config/rex/init.lua),
-- which is where persistence.nvim keeps one session per directory.
-- WHY here: the token must be taken out of the environment before anything
-- nvim starts (LSPs, terminals) can inherit it.
-- Recipe: https://www.superlogical.com/rex/docs/customize/resume-rules#example-neovim-sessions
local rex_token = vim.env.OSC7577_TOKEN
vim.env.OSC7577_TOKEN = nil
if rex_token and not vim.env.TMUX then
  vim.api.nvim_create_autocmd("SessionWritePost", {
    callback = function()
      local argv = { "nvim", "-S", vim.v.this_session }
      for i, arg in ipairs(argv) do argv[i] = vim.base64.encode(arg) end
      -- This process is nvim's server; Rex runs its parent, the TUI.
      local body = ("pid=%d:time=%d:argv=%s"):format(vim.uv.os_getppid(), os.time(), table.concat(argv, ","))
      local mac = vim.fn.sha256(body .. ":" .. rex_token)
      io.stderr:write("\27]7577;", body, ":mac=", mac, "\27\\")
    end,
  })
  -- WHY save while running: persistence only writes the session on exit, and
  -- Rex forgets a program 2 seconds after it exits. Save whenever a real file
  -- is opened or written, so there is always a current session to come back to.
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
    callback = function()
      vim.schedule(function()
        if vim.g.SessionLoad or vim.v.exiting ~= vim.NIL then return end
        local ok, persistence = pcall(require, "persistence")
        if ok then pcall(persistence.save) end
      end)
    end,
  })
end

-- ============================================================================
-- PROVIDERS
-- ============================================================================
-- WHY off: no plugin here uses remote-plugin hosts (no rplugin/ dirs), so
-- probing for python/node/ruby/perl only costs startup and :checkhealth noise.

vim.g.loaded_python3_provider = 0
vim.g.loaded_node_provider = 0
vim.g.loaded_ruby_provider = 0
vim.g.loaded_perl_provider = 0

-- ============================================================================
-- CLIPBOARD
-- ============================================================================
-- WHY pbcopy instead of OSC52: OSC52 causes clipboard spam on refocus in
-- tmux/ghostty. Using native macOS clipboard is more reliable and instant.

vim.g.clipboard = {
  name = 'macOS-clipboard',
  copy = {
    ['+'] = 'pbcopy',
    ['*'] = 'pbcopy',
  },
  paste = {
    ['+'] = 'pbpaste',
    ['*'] = 'pbpaste',
  },
  cache_enabled = true,
}
vim.g.clipboard_osc52 = false      -- Disable OSC52 (neovim 0.11+ feature)
vim.opt.clipboard = 'unnamedplus'  -- Sync vim register with system clipboard

-- ============================================================================
-- LINE NUMBERS
-- ============================================================================
-- WHY hybrid numbers: Relative numbers for quick j/k jumps (5j, 12k),
-- absolute on cursor line for orientation.
-- WHY snacks statuscolumn: Separates git signs and diagnostic signs into
-- their own columns. Without this, neovim silently drops one sign when
-- both appear on the same line.

vim.opt.number = true
vim.opt.relativenumber = true

-- ============================================================================
-- EDITING BEHAVIOR
-- ============================================================================

-- WHY block, not all: "all" let j/k carry the cursor past EOL on short lines,
-- and typing there padded the line with trailing spaces.
vim.opt.virtualedit = "block"    -- Past-EOL only in visual-block (column editing)
vim.opt.scrolloff = 8            -- WHY: Keep cursor 8 lines from edge (always see context)
vim.opt.sidescrolloff = 8
vim.opt.wrap = true              -- WHY: Wrapped lines are easier to read than horizontal scrolling
vim.opt.cursorline = true        -- WHY: Highlight current line for visual orientation
vim.opt.updatetime = 250         -- WHY: Faster CursorHold events (better for plugins)
vim.opt.inccommand = "split"     -- WHY: Live preview of :s/foo/bar substitutions
vim.opt.smoothscroll = false     -- WHY: Instant scrolling feels snappier

-- Case insensitive search UNLESS you type a capital letter
vim.opt.ignorecase = true
vim.opt.smartcase = true

-- ============================================================================
-- INVISIBLE CHARACTERS
-- ============================================================================
-- WHY show them: Catch trailing whitespace and mixed tabs/spaces.
-- WHY subtle: They shouldn't distract from actual code.

vim.opt.list = true
vim.opt.listchars = { tab = "→ ", trail = "·", nbsp = "␣", eol = "·" }

-- Make end-of-line markers nearly invisible
vim.api.nvim_create_autocmd("ColorScheme", {
  pattern = "*",
  callback = function()
    vim.api.nvim_set_hl(0, "NonText", { fg = "#262626", ctermfg = 235 })
  end,
})

-- ============================================================================
-- MINIMAL UI
-- ============================================================================
-- WHY hide everything: Screen space is precious. Statusline shows what you need.

vim.opt.cmdheight = 0            -- Hide command line unless typing
vim.opt.laststatus = 3           -- Global statusline (not per-window)
vim.opt.showmode = false         -- Mode shown in statusline, not below it
vim.opt.ruler = false            -- Position shown in statusline
vim.opt.showcmd = false          -- Don't show partial commands
vim.opt.signcolumn = "yes:1"     -- Always show, 1 char wide (no layout shift)

-- Simple statusline: filename [modified]           line:col
vim.opt.statusline = "%f %m%=%l:%c"

-- ============================================================================
-- WRAPPING & INDENTATION
-- ============================================================================

vim.opt.showbreak = "↪ "         -- Visual indicator for wrapped lines
vim.opt.breakindent = true       -- Wrapped lines match original indent
vim.opt.breakindentopt = "shift:2"

-- ============================================================================
-- COLORS & FONTS
-- ============================================================================

vim.opt.termguicolors = true     -- WHY: 24-bit color support

-- Cursor shape per mode: block (normal/visual), line (insert), underline (replace)
-- WHY the a: part: without it nvim asks the terminal for a steady cursor, which
-- overrides Rex's blink. 500ms on / 500ms off matches Rex's "normal".
vim.opt.guicursor = "n-v-c-sm:block,i-ci-ve:ver25,r-cr-o:hor20,a:blinkwait500-blinkon500-blinkoff500"
vim.opt.guifont = "Monaspace Krypton:h13"

-- Neovide-specific (GUI nvim)
vim.g.neovide_theme = "auto"
vim.g.neovide_floating_shadow = false

-- Make UI elements transparent in light mode (matches Ghostty transparency)
vim.api.nvim_create_autocmd("ColorScheme", {
  pattern = { "catppuccin-latte" },
  callback = function()
    vim.api.nvim_set_hl(0, "StatusLine", { bg = "none" })
    vim.api.nvim_set_hl(0, "StatusLineNC", { bg = "none" })
    vim.api.nvim_set_hl(0, "TabLine", { bg = "none" })
    vim.api.nvim_set_hl(0, "TabLineFill", { bg = "none" })
    vim.api.nvim_set_hl(0, "TabLineSel", { bg = "none" })
  end,
})

-- ============================================================================
-- AUTO-RELOAD
-- ============================================================================
-- WHY: When you edit a file externally (or git checkout), nvim picks it up
-- automatically. No more "file changed on disk" prompts.

vim.opt.autoread = true
vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold" }, {
  callback = function()
    if vim.fn.getcmdwintype() == "" then
      vim.cmd("checktime")
    end
  end,
})

-- ============================================================================
-- FOLDING
-- ============================================================================
-- Handled by nvim-ufo plugin (see plugins/nvim-ufo.lua)
