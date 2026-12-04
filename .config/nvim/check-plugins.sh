#!/usr/bin/env bash
# Auto-validate nvim config files for Lua syntax errors.
# Runs in the background on VimEnter (lua/config/autocmds.lua); prints only on error.
#
# WHY one process with loadfile(): this used to start one `nvim --headless` per
# file (~27 per launch) without -i NONE. Each wrote ShaDa, and quitting nvim
# killed them mid-write, leaving main.shada.tmp.[a-z] behind. Once all 26 slots
# filled, ShaDa failed with E138 and history/marks/registers stopped saving
# (2026-10-26 → 2026-12-03). loadfile() only parses, it never runs the file.

NVIM_CONFIG="$HOME/.config/nvim"

exec nvim --headless -u NONE -i NONE -n -l /dev/stdin "$NVIM_CONFIG" <<'EOF'
local root = arg[1]
local bad = {}
for _, dir in ipairs({ "lua/plugins", "lua/custom", "lua/config" }) do
  for _, f in ipairs(vim.fn.glob(root .. "/" .. dir .. "/*.lua", false, true)) do
    local _, err = loadfile(f)
    if err then bad[#bad + 1] = "  - " .. err end
  end
end
if #bad > 0 then
  io.stdout:write("❌ Nvim config errors:\n" .. table.concat(bad, "\n") .. "\n")
  os.exit(1)
end
os.exit(0)
EOF
