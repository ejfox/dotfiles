return {
  -- Cursor leaves a short smear when it jumps. Same opts as LazyVim's
  -- ui.smear-cursor extra, declared here so it can stay off inside tmux,
  -- where the extra repaints stutter. Kill it for a session: :SmearCursorToggle
  {
    "sphamba/smear-cursor.nvim",
    event = "VeryLazy",
    cond = not vim.env.TMUX and vim.g.neovide == nil,
    opts = { hide_target_hack = true, cursor_color = "none" },
  },

  {
    "folke/snacks.nvim",
    opts = {
      -- Statuscolumn: separates git and diagnostic signs into own columns
      -- so you never lose info when both appear on the same line
      statuscolumn = {
        left = { "mark", "sign" },
        right = { "fold", "git" },
        folds = {
          open = false,   -- don't show icon on open folds (minimal)
          git_hl = false, -- don't color fold icons by git status
        },
      },

      -- Disable smooth scrolling (you have vim.opt.smoothscroll = false already)
      scroll = { enabled = false },

      -- Inline images in markdown / Obsidian notes (kitty graphics protocol).
      -- WHY not in tmux: tmux needs passthrough for it. Rex answers the
      -- protocol query with OK (checked 2026-12-19); options.lua tells snacks
      -- to treat Rex as ghostty, since it doesn't know the name "rex".
      image = { enabled = not vim.env.TMUX },

      -- File explorer configuration
      picker = {
        sources = {
          explorer = {
            win = {
              list = {
                wo = {
                  winhighlight = "Normal:ExplorerNormal,NormalNC:ExplorerNormal,EndOfBuffer:ExplorerNormal,SignColumn:ExplorerNormal",
                },
              },
            },
          },
          -- Git diff: bottom layout, tall preview (75%)
          git_diff = {
            layout = {
              preset = "bottom",
              layout = { height = 0.75 },
            },
          },
          -- Git status: ivy style (horizontal at bottom)
          git_status = {
            layout = {
              preset = "ivy",
            },
          },
        },
      },

      -- Dashboard on startup
      dashboard = {
        width = 80,
        preset = {
          -- Plain text, no art (EJ 2026-12-19: "brutalist utilitarian").
          -- The old 41-row fox was taller than most panes, so the centered
          -- dashboard pushed its top off-screen.
          header = vim.fn.fnamemodify(vim.fn.getcwd(), ":t") .. "\n"
            .. vim.fn.fnamemodify(vim.fn.getcwd(), ":~") .. " · nvim "
            .. string.format("%d.%d.%d", vim.version().major, vim.version().minor, vim.version().patch),
          keys = {
            { key = "f", desc = "Find File", action = ":lua Snacks.dashboard.pick('files')" },
            { key = "n", desc = "New File", action = ":ene | startinsert" },
            { key = "r", desc = "Recent Files", action = ":lua Snacks.dashboard.pick('oldfiles')" },
            { key = "g", desc = "Find Text", action = ":lua Snacks.dashboard.pick('live_grep')" },
            { key = "c", desc = "Config", action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})" },
            { key = "s", desc = "Restore Session", section = "session" },
            { key = "L", desc = "Lazy", action = ":Lazy", enabled = package.loaded.lazy ~= nil },
            { key = "q", desc = "Quit", action = ":qa" },
          },
        },
        sections = {
          { section = "header" },
          { section = "keys", gap = 0, padding = 1 },
          { pane = 2, title = "Projects", section = "projects", indent = 2, padding = 1 },
          { pane = 2, title = "Recent Files", section = "recent_files", indent = 2, padding = 1 },
        },
      },
    },
  },
}
