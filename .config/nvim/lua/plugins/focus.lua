-- ============================================================================
-- FOCUS: Zen mode and prose mode for distraction-free editing
-- WHY snacks.zen: replaces folke/zen-mode.nvim + twilight.nvim (snacks is
-- already loaded; its zen toggles snacks.dim, which replaces twilight).
-- ============================================================================

-- WHY zoom: zen should fill the whole terminal window, not just nvim's pane.
-- Rex and tmux each zoom their own pane. `on` is true on open, false on close.
local function pane_zoom(on)
  if vim.env.TMUX then
    vim.fn.system("tmux resize-pane -Z")
    return
  end
  if vim.env.REX_BLOCK then
    local flag = "--off"
    if on then flag = "--on" end
    vim.system({ "rex", "zoom", flag, vim.env.REX_BLOCK })
  end
end

local zen_wo = {
  signcolumn = "no",
  number = false,
  relativenumber = false,
  cursorline = false,
}

return {
  {
    "folke/snacks.nvim",
    opts = {
      zen = {
        toggles = { dim = true, git_signs = false, mini_diff_signs = false },
        win = { width = 100, wo = zen_wo },
        on_open = function() pane_zoom(true) end,
        on_close = function() pane_zoom(false) end,
      },
    },
    keys = {
      { "<leader>Z", function() Snacks.zen() end, desc = "Zen Mode" },
      {
        "<leader>uw",
        function()
          if vim.wo.wrap then
            vim.wo.wrap = false
            vim.wo.linebreak = false
            vim.notify("Wrap OFF")
          else
            vim.wo.wrap = true
            vim.wo.linebreak = true
            vim.notify("Wrap ON")
          end
        end,
        desc = "Toggle word wrap",
      },
      {
        "<leader>up",
        function()
          Snacks.zen({
            win = {
              width = 38,
              wo = vim.tbl_extend("force", zen_wo, { wrap = true, linebreak = true }),
            },
          })
        end,
        desc = "Prose mode (34ch narrow)",
      },
    },
  },
}
