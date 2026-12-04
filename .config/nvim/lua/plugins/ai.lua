-- ============================================================================
-- AI: autocomplete-style only (no chat)
-- ============================================================================
-- Ghost text: LazyVim ai.copilot-native extra -> nvim 0.12's built-in
--   vim.lsp.inline_completion + copilot-language-server (replaced copilot.lua).
-- Next Edit Suggestions: LazyVim ai.sidekick extra. Copilot predicts the
--   *next* edit elsewhere in the file; <Tab> jumps to it / applies it.
--
--   <Tab>       accept ghost text / jump+apply next edit (insert + normal)
--   <Right>     accept one word (tap again for the next); plain → when no ghost
--               text. Same gesture as accepting a zsh autosuggestion.
--               (Not <C-Right>: macOS "Move right a space" eats Ctrl+→.)
--   <C-l>       accept rest of line
--   <M-]>/<M-[> cycle suggestions      <leader>uN  toggle next-edit
-- ============================================================================

-- WHY: 0.12's inline completion only accepts whole suggestions. These ports of
-- copilot.lua's accept_word/accept_line insert just the next chunk at the
-- cursor; copilot then re-suggests the remainder as you keep typing.
local function accept_partial(patterns, fallback)
  return function()
    local accepted = vim.lsp.inline_completion.get({
      on_accept = function(item)
        local text = type(item.insert_text) == "string" and item.insert_text or item.insert_text.value
        local row, col = unpack(vim.api.nvim_win_get_cursor(0))
        row = row - 1
        local typed = ""
        if item.range and item.range.start_row == row and item.range.start_col <= col then
          typed = vim.api.nvim_buf_get_text(0, row, item.range.start_col, row, col, {})[1]
        end
        -- Can't line the suggestion up with what's typed: accept it whole.
        if text:sub(1, #typed) ~= typed then return item end
        local rest = text:sub(#typed + 1)
        local chunk
        for _, pat in ipairs(patterns) do
          chunk = chunk or rest:match(pat)
        end
        local lines = vim.split(chunk or rest, "\n")
        vim.api.nvim_buf_set_text(0, row, col, row, col, lines)
        local end_col = (#lines == 1 and col or 0) + #lines[#lines]
        vim.api.nvim_win_set_cursor(0, { row + #lines, end_col })
        return nil -- we applied it ourselves
      end,
    })
    -- expr maps replace keycodes on the returned string themselves; returning
    -- vim.keycode() here double-converts and types "kr" instead of moving →.
    if not accepted then return fallback or "" end
  end
end

-- WHY: the colorscheme leaves ComplHint (ghost text) at #262626, about 1.4:1 on
-- OLED black, so suggestions were nearly invisible. Vulpes muted mauve reads
-- as "not yet yours" and stays distinct from teal italic comments.
local function ghost_hl()
  local dark = vim.o.background == "dark"
  local fg = dark and "#735865" or "#9c7a8a"
  vim.api.nvim_set_hl(0, "ComplHint", { fg = fg })
  vim.api.nvim_set_hl(0, "ComplHintMore", { fg = dark and "#4a3540" or "#c4aab6" })
end
ghost_hl()
vim.api.nvim_create_autocmd({ "ColorScheme", "OptionSet" }, {
  group = vim.api.nvim_create_augroup("VulpesGhostText", { clear = true }),
  pattern = { "*", "background" },
  callback = ghost_hl,
})

-- WHY: copilot attaches to every buffer and uploads its contents to GitHub.
-- 1. Special buffers: oil (38% of EJ's opens) got ghost text while renaming
--    files and spent Free-plan quota. Oil is "acwrite"; pickers are
--    "prompt"/"nofile". gitcommit is a normal buffer, so it stays.
-- 2. Secrets: .env, ssh config and key files were sent too (Copilot's own
--    content exclusion is business-plan only). See the Secrets section of
--    ~/.claude/CLAUDE.md for why this matters here.
local SECRET_FT = { env = true, sshconfig = true, pem = true, gpg = true, netrc = true }
local SECRET_NAME = {
  "^%.env", "^%.envrc$", "%.pem$", "%.key$", "%.p12$", "%.pfx$", "^id_[%w_]+$",
  "secret", "credential", "^%.netrc$", "^%.npmrc$", "^%.pypirc$", "token",
}
local function is_secret(buf)
  if SECRET_FT[vim.bo[buf].filetype] then return true end
  local path = vim.api.nvim_buf_get_name(buf)
  if path:match("/%.ssh/") or path:match("/%.gnupg/") or path:match("/%.aws/") then return true end
  local base = vim.fs.basename(path):lower()
  for _, pat in ipairs(SECRET_NAME) do
    if base:match(pat) then return true end
  end
  return false
end

local function copilot_allowed(buf)
  local bt, ft = vim.bo[buf].buftype, vim.bo[buf].filetype
  -- Generated or huge files: nobody hand-writes them, and copilot re-uploads the
  -- whole buffer on edits. "bigfile" is snacks' marker for minified/huge files.
  if ft == "bigfile" then return false end
  local name = vim.api.nvim_buf_get_name(buf)
  local base = vim.fs.basename(name)
  if base:match("%-lock%.json$") or base:match("%.lock$") or base:match("%-lock%.yaml$") or base == "go.sum" then
    return false
  end
  if vim.fn.getfsize(name) > 512 * 1024 then return false end
  return bt == "" and ft ~= "oil" and not is_secret(buf)
end

-- Gate: root_dir runs BEFORE attach, so a refused buffer is never sent
-- (didOpen) and can't ride along as context for other files' completions.
local function copilot_root_dir(buf, on_dir)
  if not copilot_allowed(buf) then return end
  local name = vim.api.nvim_buf_get_name(buf)
  on_dir(vim.fs.root(buf, { ".git" }) or (name ~= "" and vim.fs.dirname(name)) or vim.fn.getcwd())
end

-- Backstop: detach if a buffer only reveals itself after attach (e.g. buftype
-- or filetype set late by a plugin).
vim.api.nvim_create_autocmd("LspAttach", {
  group = vim.api.nvim_create_augroup("CopilotRealFilesOnly", { clear = true }),
  callback = function(ev)
    local client = vim.lsp.get_client_by_id(ev.data.client_id)
    if not client or client.name ~= "copilot" then return end
    if not copilot_allowed(ev.buf) then
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(ev.buf) then vim.lsp.buf_detach_client(ev.buf, client.id) end
      end)
    end
  end,
})

return {
  {
    "neovim/nvim-lspconfig",
    opts = { servers = { copilot = { root_dir = copilot_root_dir } } },
    keys = {
      {
        "<Right>",
        -- leading punctuation, one optional space, next word (".reduce",
        -- "- bread", "= total"), else the next non-space run
        accept_partial({ "^%s*[^%w_%s]*%s?[%w_]+", "^%s*%S+" }, "<Right>"),
        mode = "i",
        expr = true,
        desc = "Accept AI word",
      },
      {
        "<C-l>",
        accept_partial({ "^\n?[^\n]*" }), -- no fallback: insert-mode <C-l> would type ^L
        mode = "i",
        expr = true,
        desc = "Accept AI line",
      },
    },
  },

  -- Keep sidekick to next-edit suggestions only: turn off its AI-CLI/chat keys.
  {
    "folke/sidekick.nvim",
    -- WHY: upstream spec only lazy-loads on keys, and LazyVim relies on its
    -- lualine component to load it early — our custom statusline replaces that,
    -- so NES would never start until the first normal-mode <Tab>.
    event = "VeryLazy",
    keys = {
      { "<c-.>", false, mode = { "n", "t", "i", "x" } },
      { "<leader>a", false, mode = { "n", "v" } },
      { "<leader>aa", false },
      { "<leader>as", false },
      { "<leader>ad", false },
      { "<leader>at", false, mode = { "x", "n" } },
      { "<leader>af", false },
      { "<leader>av", false, mode = { "x" } },
      { "<leader>ap", false, mode = { "n", "x" } },
    },
  },
}
