-- Rex config: tmux muscle memory on native tabs/panes.
-- Prefix is ctrl+a, same as ~/.tmux.conf. Reload with `rex config reload`.
-- Docs: https://www.superlogical.com/rex/docs/customize/key-sequences
-- Look lives in the app's settings, not here. Themes are themes/vulpes (from
-- vulpes.nvim extras) and themes/vulpes-light; re-import on a new machine with
-- `rex -C <client> do client.theme.import path=$HOME/.config/rex/themes/vulpes`.
-- Chrome (app settings, not init.lua; opacity is a percent), set 2026-12-19:
--   rex -C <client> do client.setting.interface.appearance.tint value=false
--   rex -C <client> do client.setting.interface.tabs.color value=never
--   rex -C <client> do client.setting.interface.active_panes.active_border value=false
--   rex -C <client> do client.setting.interface.inactive_panes.content_opacity value=100
-- Unfocused panes go gray instead of dim: focus-mono.lua, run by
-- LaunchAgents/com.ejfox.rex-focus-mono.plist.

local P = "ctrl+a>"
local function bind(keys, action, args) rex.bind(P .. keys, action, args) end

-- ctrl+a twice sends a literal ctrl+a (tmux send-prefix)
bind("ctrl+a", "pane.send_key", { key = "ctrl+a" })

-- Windows = tabs
bind("c", "client.tab.new")
bind("n", "client.tab.next")
bind("p", "client.tab.previous")
for i = 1, 9 do bind(tostring(i), "client.tab.goto", { index = i }) end
bind(",", "client.tab.rename")
bind("w", "session.switch")
rex.bind("alt+h", "client.tab.previous")
rex.bind("alt+l", "client.tab.next")
rex.bind("shift+left", "client.tab.previous")
rex.bind("shift+right", "client.tab.next")

-- Panes: - below, _ beside (same as tmux.conf)
bind("-", "pane.split", { direction = "down" })
bind("shift+-", "pane.split", { direction = "right" })
bind("h", "pane.focus", { direction = "left" })
bind("j", "pane.focus", { direction = "down" })
bind("k", "pane.focus", { direction = "up" })
bind("l", "pane.focus", { direction = "right" })
-- Resize repeats like tmux's bind -r: after ctrl+a H, keep tapping HJKL with
-- no prefix. Each tap restarts a 600ms window; when it runs out the "resize"
-- mode exits. Rex modes have no timeout, so a detached sleep calls back in
-- with the tap's number, and only the latest tap's callback exits.
local REX = "/Users/ejfox/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
local resize_tap = 0

local function resize(ctx, dir)
  rex.client.queue("pane.resize", { direction = dir, amount = 5 })
  resize_tap = resize_tap + 1
  rex.exec.start({ "/bin/sh", "-c", 'sleep 0.6; exec "$0" -C "$1" do resize_timeout tap="$2"',
    REX, ctx.client_id, tostring(resize_tap) }, { detach = true, stdout = false, stderr = false })
end

rex.action{ name = "resize_start", title = "Resize Pane (repeatable)", run = function(ctx, args)
  resize(ctx, args.direction)
  rex.client.queue("client.mode.enter", { name = "resize" })
end }
rex.action{ name = "resize_step", title = "Resize Pane Again", run = function(ctx, args)
  resize(ctx, args.direction)
end }
rex.action{ name = "resize_timeout", title = "End Resize", run = function(ctx, args)
  if tonumber(args.tap) == resize_tap then rex.client.queue("client.mode.exit") end
end }

for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  bind("shift+" .. key, "resize_start", { direction = dir })
  rex.bind("resize/shift+" .. key, "resize_step", { direction = dir })
end
bind("z", "pane.zoom")
bind("x", "pane.close")
bind("[", "pane.copy_mode.enter")

-- Lazygit popup: 85% floating pane in the focused pane's directory.
-- Closes itself when lazygit quits.
local function focused_dir()
  local r = rex.block.call("com.superlogical.terminal", "pwd", {})
  local d = r and r.pwd
  if not d then return nil end
  d = d:gsub("^file://[^/]*", "")
  return (d:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

rex.action{
  name = "lazygit_popup",
  title = "Lazygit Popup",
  run = function(ctx, args)
    local _, err = rex.session.new_layer{
      bounds = { 0.075, 0.075, 0.85, 0.85 },
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "lazygit" }, cwd = focused_dir() },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}
bind("g", "lazygit_popup")

-- ======================================================================
-- Migrated from tmux (~/.tmux.conf), 2026-12-13
-- Already bound identically above via bind(): alt+h, alt+l, shift+left,
-- shift+right, and ctrl+a then ctrl+a, h/j/k/l, H/J/K/L, -, _, c, w.
-- ======================================================================
rex.bind("ctrl+a>shift+.", "pane.move", { direction = "down" })
rex.bind("ctrl+a>shift+,", "pane.move", { direction = "up" })
rex.bind("alt+0", "pane.balance")
rex.bind("ctrl+a>alt+3", "pane.balance")
rex.bind("ctrl+a>ctrl+c", "session.new")
rex.bind("ctrl+a>shift+d", "pane.split", { direction = "down" })

-- Repeat mode stands in for tmux's bind -r: ctrl+a r enters, enter/esc leaves.
rex.mode("repeat", { exclusive = true })
rex.bind("ctrl+a>r", "client.mode.enter", { name = "repeat" })
rex.bind("repeat/enter", "client.mode.exit")
rex.bind("repeat/escape", "client.mode.exit")
rex.bind("repeat/h", "pane.focus", { direction = "left" })
rex.bind("repeat/j", "pane.focus", { direction = "down" })
rex.bind("repeat/k", "pane.focus", { direction = "up" })
rex.bind("repeat/l", "pane.focus", { direction = "right" })
rex.bind("repeat/shift+h", "pane.resize", { amount = 5, direction = "left" })
rex.bind("repeat/shift+j", "pane.resize", { amount = 5, direction = "down" })
rex.bind("repeat/shift+k", "pane.resize", { amount = 5, direction = "up" })
rex.bind("repeat/shift+l", "pane.resize", { amount = 5, direction = "right" })

-- ======================================================================
-- Migrated from Ghostty (~/.config/ghostty/config), 2026-12-13
-- cmd+k clears; the session picker moves to ctrl+a f.
-- ======================================================================
rex.bind("cmd+k", "com.superlogical.terminal.clear")
rex.bind("ctrl+a>f", "session.switch")
rex.bind("shift+cmd+enter", "client.window.fullscreen.toggle")
rex.bind("shift+cmd+r", "client.config.reload")

-- ======================================================================
-- Migrated from iTerm2 (com.googlecode.iterm2.plist), 2026-12-13
-- GlobalKeyMap, plus the profile keymap (Default, IRC, Typing and Light are identical).
-- ======================================================================
rex.bind("shift+cmd+left", "client.tab.move", { direction = "backward" })
rex.bind("shift+cmd+right", "client.tab.move", { direction = "forward" })
rex.bind("cmd+right", "pane.focus_next")
rex.bind("cmd+left", "pane.focus_previous")
rex.bind("ctrl+2", "pane.send_key", { key = "ctrl+space" })
rex.bind("ctrl+3", "pane.send_key", { key = "esc" })
rex.bind("ctrl+4", "pane.send_key", { key = "ctrl+\\" })
rex.bind("ctrl+5", "pane.send_key", { key = "ctrl+]" })
rex.bind("ctrl+6", "pane.send_key", { key = "ctrl+shift+6" })
rex.bind("ctrl+7", "pane.send_key", { key = "ctrl+shift+-" })
rex.bind("ctrl+8", "pane.send_key", { key = "backspace" })
rex.bind("ctrl+-", "pane.send_key", { key = "ctrl+shift+-" })

-- ======================================================================
-- vim-tmux-navigator: ctrl+h/j/k/l move between Rex panes, but pass the key
-- through when the focused pane runs vim, nvim or fzf (same check as the plugin).
-- ======================================================================
-- Moves remember where they came from, like tmux: after moving left, moving
-- right returns to the pane you left even when another pane is nearer.
local opposite = { left = "right", right = "left", up = "down", down = "up" }
local last_move = nil

local function move(block_id, dir)
  local back = last_move
  last_move = { from = block_id, dir = dir }
  if back and back.from ~= block_id and opposite[back.dir] == dir then
    local ok, _, err = pcall(rex.session.focus_block, { block_id = back.from })
    if ok and err == nil then return end
  end
  -- Key handlers only get rex.client.queue (actions only) in 1.0.1; the
  -- server-side focus call works anywhere.
  rex.session.focus_direction{ direction = dir, wrap = true }
end

-- nvim calls this at the edge of its splits: `rex do pane_nav direction=left`.
rex.action{
  name = "pane_nav",
  title = "Move to Pane",
  run = function(ctx, args) move(ctx.block_id, args.direction) end,
}

local passthrough = { vim = true, nvim = true, view = true, vi = true, fzf = true }
for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  rex.bind("ctrl+" .. key, function(ctx, ev)
    local p = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
    local name = p and p.foreground and p.foreground.name
    if name and passthrough[name] then return false end
    move(ctx.block_id, dir)
    return true
  end)
end
