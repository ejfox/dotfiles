-- ============================================================================
-- UTILITIES: Small utility plugins
-- Consolidates: surround.lua, vim-tmux-navigator.lua, formatting.lua
-- ============================================================================

-- In Rex there is no tmux to hand off to: move between nvim splits, and at the
-- edge ask Rex to focus the next pane. Inside tmux, the plugin does its usual thing.
local function nav(wincmd, dir, tmux_cmd)
  return function()
    if vim.env.TMUX or not vim.env.REX_BLOCK then
      vim.cmd(tmux_cmd)
      return
    end
    local win = vim.api.nvim_get_current_win()
    vim.cmd("wincmd " .. wincmd)
    if vim.api.nvim_get_current_win() == win then
      vim.fn.jobstart({ "rex", "do", "pane_nav", "direction=" .. dir })
    end
  end
end

return {
  -- Text surrounding (ys, cs, ds)
  {
    "kylechui/nvim-surround",
    version = "*",
    event = "VeryLazy",
    config = function()
      require("nvim-surround").setup({
        keymaps = {
          insert = "<C-g>s",
          insert_line = "<C-g>S",
          normal = "ys",
          normal_cur = "yss",
          normal_line = "yS",
          normal_cur_line = "ySS",
          visual = "S",
          visual_line = "gS",
          delete = "ds",
          change = "cs",
          change_line = "cS",
        },
        aliases = {
          ["a"] = ">",
          ["b"] = ")",
          ["B"] = "}",
          ["r"] = "]",
          ["q"] = { '"', "'", "`" },
          ["s"] = { "}", "]", ")", ">", '"', "'", "`" },
        },
        highlight = { duration = 0 },
      })
    end,
  },

  -- Seamless tmux/nvim navigation with C-hjkl
  {
    "christoomey/vim-tmux-navigator",
    -- Keep the plugin from overwriting the keys below with its own mappings.
    init = function() vim.g.tmux_navigator_no_mappings = 1 end,
    cmd = { "TmuxNavigateLeft", "TmuxNavigateDown", "TmuxNavigateUp", "TmuxNavigateRight", "TmuxNavigatePrevious" },
    keys = {
      { "<c-h>", nav("h", "left", "TmuxNavigateLeft"), desc = "Navigate Left" },
      { "<c-j>", nav("j", "down", "TmuxNavigateDown"), desc = "Navigate Down" },
      { "<c-k>", nav("k", "up", "TmuxNavigateUp"), desc = "Navigate Up" },
      { "<c-l>", nav("l", "right", "TmuxNavigateRight"), desc = "Navigate Right" },
      { "<c-\\>", "<cmd><C-U>TmuxNavigatePrevious<cr>", desc = "Navigate Previous" },
    },
  },

  -- Prettier formatting
  {
    "stevearc/conform.nvim",
    opts = {
      formatters = {
        prettier = { prepend_args = { "--config-precedence", "prefer-file" } },
      },
    },
  },
}
