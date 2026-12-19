-- ============================================================================
-- GIT: Gutter signs, conflict resolution, oil.nvim git status
-- Consolidates: minimal-git.lua, oil-git-status.lua
-- ============================================================================

-- The current buffer's file as it is at a git ref, or nil (untracked, or not in that ref).
local function text_at(ref)
  local file = vim.api.nvim_buf_get_name(0)
  local dir = vim.fs.dirname(file)
  local rel = vim.fn.systemlist({ "git", "-C", dir, "ls-files", "--full-name", "--", file })[1]
  if vim.v.shell_error ~= 0 or not rel or rel == "" then return nil end
  local text = vim.fn.system({ "git", "-C", dir, "show", ref .. ":" .. rel })
  if vim.v.shell_error ~= 0 then return nil end
  return text, rel
end

-- Point this buffer's gutter (and ]h / [h) at a ref instead of the index.
-- WHY the "none" source: mini.diff's git source re-reads the index on every
-- change and would put the reference text back.
local function gutter_vs(ref)
  local text = text_at(ref)
  if not text then
    vim.notify("No " .. ref .. " version of this file", vim.log.levels.WARN)
    return
  end
  local diff = require("mini.diff")
  vim.b.minidiff_config = { source = diff.gen_source.none() }
  diff.disable(0)
  diff.enable(0)
  diff.set_ref_text(0, text)
  vim.notify("Gutter: diff vs " .. ref)
end

local function gutter_reset()
  local diff = require("mini.diff")
  vim.b.minidiff_config = nil
  diff.disable(0)
  diff.enable(0)
  vim.notify("Gutter: diff vs index")
end

-- Side-by-side diff of this buffer against a ref, in a throwaway split.
local function split_vs(ref)
  local text, rel = text_at(ref)
  if not text then
    vim.notify("No " .. ref .. " version of this file", vim.log.levels.WARN)
    return
  end
  local ft = vim.bo.filetype
  vim.cmd("diffthis")
  vim.cmd("leftabove vnew")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, "\n", { plain = true, trimempty = true }))
  vim.bo.buftype = "nofile"
  vim.bo.bufhidden = "wipe"
  vim.bo.modifiable = false
  vim.bo.filetype = ft
  pcall(vim.api.nvim_buf_set_name, 0, ref .. ":" .. rel)
  vim.cmd("diffthis")
end

return {
  -- Diff vs main / PR base. These keys used to live on gitsigns.nvim, which the
  -- LazyVim mini-diff extra disables, so they were silently unmapped. Same keys,
  -- now on mini.diff. They act on the current buffer.
  {
    "nvim-mini/mini.diff",
    optional = true,
    keys = {
      -- Diff against main: gutter signs show what changed vs main, ]h/[h to jump
      { "<leader>gm", function() gutter_vs("main") end, desc = "Diff vs main" },
      -- Diff against PR base branch (auto-detects via gh cli)
      { "<leader>gp", function()
        local base = vim.fn.system("gh pr view --json baseRefName -q .baseRefName"):gsub("%s+", "")
        if vim.v.shell_error ~= 0 or base == "" then
          vim.notify("No active PR found, diffing vs main")
          base = "main"
        end
        gutter_vs(base)
      end, desc = "Diff vs PR base" },
      -- Reset back to default (diff vs index)
      { "<leader>gH", gutter_reset, desc = "Diff vs index (reset)" },
      -- Side-by-side split diff against main
      { "<leader>gM", function() split_vs("main") end, desc = "Split diff vs main" },
    },
  },

  -- Merge conflict resolution
  {
    "akinsho/git-conflict.nvim",
    version = "*",
    config = function()
      -- Keybindings: co=ours, ct=theirs, cb=both, c0=none, [x/]x=prev/next
      -- WHY default_mappings: the plugin maps these buffer-locally, only while a
      -- buffer has conflict markers. Global maps shadowed `ct)` / `cb` everywhere.
      require("git-conflict").setup({
        default_mappings = true,
        default_commands = true,
        disable_diagnostics = false,
        highlights = { incoming = "DiffAdd", current = "DiffText" },
      })
    end,
  },

  -- Git status icons in oil.nvim file explorer
  {
    "refractalize/oil-git-status.nvim",
    dependencies = { "stevearc/oil.nvim" },
    opts = {
      symbols = {
        index = {
          ["!"] = "◌", ["?"] = "?", ["A"] = "+", ["C"] = "+",
          ["D"] = "✗", ["M"] = "+", ["R"] = "→", ["T"] = "+", ["U"] = "‼",
        },
        working_tree = {
          ["!"] = "◌", ["?"] = "?", ["A"] = "+", ["C"] = "C",
          ["D"] = "✗", ["M"] = "!", ["R"] = "→", ["T"] = "T", ["U"] = "‼",
        },
      },
    },
  },
}
