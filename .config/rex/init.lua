-- Rex config: tmux muscle memory on native tabs/panes.
-- Prefix is ctrl+a, same as ~/.tmux.conf. Reload with `rex config reload`.
-- Docs: https://www.superlogical.com/rex/docs/customize/key-sequences
-- Look lives in the app's settings, not here. Themes are themes/vulpes (from
-- vulpes.nvim extras) and themes/vulpes-light; re-import on a new machine with
-- `rex -C <client> do client.theme.import path=$HOME/.config/rex/themes/vulpes`.
-- Chrome (app settings, not init.lua; opacity is a percent), set 2026-12-19:
--   rex -C <client> do client.setting.interface.appearance.tint value=true
--   rex -C <client> do client.setting.interface.inactive_panes.surface_opacity value=100
--   (WHY tint on: with it off the window behind the panes is macOS gray #323232,
--   and an unfocused pane's surface is see-through, so it read #212121, not black.
--   Tinting with the theme makes that backdrop the theme's #000. 2026-12-19)
--   rex -C <client> do client.setting.interface.tabs.color value=active_tabs
--   (WHY: the current tab was black on near-black. Only its icon is in color now. Rex 1.0.2 has no
--   color setting for the tab itself, and the hidden tabIconTintMode=accent does nothing. 2026-12-31)
--   rex -C <client> do client.setting.interface.active_panes.active_border value=true
--   ...active_panes.active_border_color value=cyan; active_border_opacity value=45;
--   active_border_animation value=off; ...interface.panes.headers value=always_show
--   (WHY: stands in for tmux's pane-border-indicators arrows, which Rex can't draw.
--   Pink read too loud, gray too faint; EJ picked vulpes teal at 45% plus headers, 2026-12-21.
--   Rex can't draw a single side, so headers are the "top border".)
--   rex -C <client> do client.setting.interface.inactive_panes.content_opacity value=100
-- Cursor: block, no blink, no trail. All motion is off (EJ 2026-12-21: "get rid of all
-- fancypants graphics junk"; it didn't change OBS's frame rate, 42 fps before and after).
--   ...terminal.cursor.shaders value=false; cursor.blink value=off; scrolling.smooth value=false;
--   selection.play_animation_on_copy value=false; ...interface.animation.style value=off
--   Before: shaders on with "sweep" (blaze read as too red), blink slow (750ms; normal felt too fast).
-- Agents that need you (blocked/error): Dock badge + macOS notification, no
-- sound. Done/working only mark the tab. (2026-12-19, EJ's pick.)
--   ...notifications.activity.{tab_activity,system_notifications,dock_badge} value=true, sounds value=false
--   ...notifications.activity.status_blocked --args '{"tabs":true,"dock_badge":true,"notifications":true,"sound":false}'
--   (status_error same; status_done and status_working: tabs only)
-- Unfocused panes go gray instead of dim: focus-mono.lua, run by
-- LaunchAgents/com.ejfox.rex-focus-mono.plist.

-- Neovim comes back after a server restart: nvim reports `nvim -S <session>`
-- (nvim/lua/config/options.lua). -S runs the file, so trust one directory only.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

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
-- Stock tmux keys, kept because the Talon "mux …" voice commands send them
-- (talon-overrides/tmux.talon): arrows, o, % and ", &, and alt+n for "mux alert".
bind("left", "pane.focus", { direction = "left" })
bind("down", "pane.focus", { direction = "down" })
bind("up", "pane.focus", { direction = "up" })
bind("right", "pane.focus", { direction = "right" })
bind("o", "pane.focus_next")
bind("shift+5", "pane.split", { direction = "right" })
bind("shift+'", "pane.split", { direction = "down" })
bind("shift+7", "client.tab.close")
bind("alt+n", "agent_next")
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

-- Popups, same keys as the tmux display-popup binds. Each closes when its
-- program quits. No border: the gray on the panes behind is the frame.
-- shell = "none" starts the command directly; the login shell costs a second.
local function popup(size, command, label, shell)
  local m = (1 - size) / 2
  local _, err = rex.session.new_layer{
    bounds = { m, m, size, size },
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = command, cwd = focused_dir(), shell = shell },
      label = label,
    },
  }
  if err ~= nil then error(err, 0) end
end

rex.action{ name = "lazygit_popup", title = "Lazygit Popup", run = function()
  popup(0.85, { "lazygit" })
end }
rex.action{ name = "tips_popup", title = "Tips", run = function()
  popup(0.6, { "sh", "-c", "fzf --reverse < ~/.dotfiles/docs/tips.txt" })
end }
-- Link grab (ctrl+a s), the tmux-link-grab plugin: fzf over the URLs and file
-- paths on screen. Paths open in a new tab or Finder (see the script header).
-- ~/.local/bin/linkgrab is the fast build, written in Blood (rex-link-grab/build.sh);
-- a machine without it uses the Python script.
rex.action{ name = "link_grab", title = "Link Grab", run = function(ctx)
  local grab = os.getenv("HOME") .. "/.local/bin/linkgrab"
  local f = io.open(grab, "r")
  if f then f:close() else grab = os.getenv("HOME") .. "/.dotfiles/bin/rex-link-grab" end
  popup(0.6, { grab, ctx.block_id, focused_dir() or "" }, nil, "none")
end }
bind("s", "link_grab")
bind("g", "lazygit_popup")
bind("shift+/", "tips_popup")

-- Scratch shell (ctrl+a S): one per tab, hides and comes back with its
-- history, like tmux-scratch-toggle.
local function find_layer(label)
  local view = rex.session.view{}
  view = (view and view.view) or view
  for _, w in ipairs((view and view.windows) or {}) do
    if w.window_id == view.active_window_id then
      for _, layer in ipairs(w.layers or {}) do
        local node = layer.layout
        if layer.kind ~= "tiled" and node and node.block_id then
          local blocks = rex.session.list_blocks{}
          for _, b in ipairs((blocks and blocks.blocks) or {}) do
            if b.block_id == node.block_id and b.label == label then return layer end
          end
        end
      end
    end
  end
end

rex.action{ name = "scratch_toggle", title = "Scratch Shell", run = function()
  local layer = find_layer("scratch")
  if not layer then return popup(0.8, nil, "scratch") end
  if layer.state == "minimized" then
    rex.session.set_layer_state{ layer_id = layer.layer_id, state = "normal", focus = true }
  else
    rex.session.set_layer_state{ layer_id = layer.layer_id, state = "minimized" }
  end
end }
bind("shift+s", "scratch_toggle")

-- Toast: a one-line strip at the top of the active tab for 2.5s that never
-- takes focus. Stands in for tmux display-message: `rex do toast msg=...`,
-- or `mux toast ...` from scripts.
rex.action{ name = "toast", title = "Toast", run = function(ctx, args)
  local msg = tostring((args and args.msg) or "")
  if msg == "" then return end
  rex.session.new_layer{
    bounds = { 0.3, 0.01, 0.4, 0.022 },
    focus = false,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      -- Hide the cursor and center the text in however many columns we got.
      options = { command = { "/bin/sh", "-c",
        'sleep 0.08; c=$(stty size 2>/dev/null | cut -d" " -f2); c=${c:-80}; n=$(printf %s "$0" | wc -m); p=$(( (c - n) / 2 )); [ $p -lt 0 ] && p=0; printf "\\033[?25l%*s%s" $p "" "$0"; sleep 2.5',
        msg }, shell = "none" },
    },
  }
end }

-- Quick note (ctrl+a N): same line as the tmux binding, into the Obsidian inbox.
local INBOX = os.getenv("HOME") .. "/Library/Mobile Documents/iCloud~md~obsidian/Documents/ejfox/inbox.md"
rex.action{ name = "quick_note", title = "Quick Note", run = function()
  local text = rex.ui.input{ title = "Quick note" }
  if type(text) ~= "string" or text == "" then return end
  local view = rex.session.view{}
  view = (view and view.view) or view
  local tab = "rex"
  for _, w in ipairs((view and view.windows) or {}) do
    if w.window_id == view.active_window_id and w.label then tab = w.label end
  end
  local f = io.open(INBOX, "a")
  if not f then error("can't open inbox.md", 0) end
  f:write("- " .. text .. " (captured " .. tab .. ")\n")
  f:close()
end }
bind("shift+n", "quick_note")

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

-- ======================================================================
-- Agent fleet. Claude Code reports its state to Rex on its own, so the fleet
-- is a read of every pane's program_status across sessions.
--   ctrl+a a  jump to the next agent that needs you (◆ blocked, then ● done)
--   ctrl+a A  pick any agent from a list
-- ◆ blocked/error  ● done, not looked at  ◇ working  ○ idle or already seen
-- ======================================================================
local TERM = "com.superlogical.terminal"
local RANK = { blocked = 1, error = 1, done = 2, working = 3 }
local GLYPH = { "◆", "●", "◇", "○" }
local seen = {} -- block_id -> updated_at of the record we jumped to

local function age(ts)
  local y, mo, d, h, mi, s = (ts or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return 0 end
  return os.time() - os.time{ year = y, month = mo, day = d, hour = h, min = mi, sec = s }
end

local function ago(sec)
  if sec < 60 then return sec .. "s" end
  if sec < 3600 then return math.floor(sec / 60) .. "m" end
  return math.floor(sec / 3600) .. "h"
end

local function fleet_scan()
  local agents = {}
  local list = rex.call("session.list")
  for _, sess in ipairs((list and list.sessions) or {}) do
    local bl = rex.session.list_blocks{ session_id = sess.session_id }
    for _, b in ipairs((bl and bl.blocks) or {}) do
      local st = rex.block.call(TERM, "program_status", { block_id = b.block_id, session_id = sess.session_id })
      for _, r in ipairs((st and type(st.records) == "table" and st.records) or {}) do
        if r.app then
          local rank = RANK[r.state] or 4
          if rank == 2 and seen[b.block_id] == r.updated_at then rank = 4 end
          table.insert(agents, { rank = rank, age = age(r.updated_at), stamp = r.updated_at,
            msg = r.msg or r.state, session = sess, block = b })
        end
      end
    end
  end
  table.sort(agents, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.age > b.age
  end)
  return agents
end

local function go(ctx, agent)
  seen[agent.block.block_id] = agent.stamp
  if agent.session.session_id ~= ctx.session_id then
    rex.client.queue("session.select", { session_id = agent.session.session_id, window_id = agent.block.window_id })
  end
  rex.session.focus_block{ session_id = agent.session.session_id, block_id = agent.block.block_id }
end

rex.action{ name = "agent_next", title = "Next Agent That Needs You", run = function(ctx)
  local waiting = {}
  for _, a in ipairs(fleet_scan()) do
    if a.rank <= 2 and a.block.block_id ~= ctx.block_id then table.insert(waiting, a) end
  end
  if waiting[1] then go(ctx, waiting[1]) end
end }

rex.action{ name = "fleet", title = "Agent Fleet", run = function(ctx)
  local agents = fleet_scan()
  local items = {}
  for i, a in ipairs(agents) do
    table.insert(items, { id = tostring(i), title = GLYPH[a.rank] .. "  " .. a.session.label,
      subtitle = a.msg, detail = ago(a.age) })
  end
  if not items[1] then return end
  local pick = rex.ui.pick{ title = "Agents", items = items }
  if pick and agents[tonumber(pick)] then go(ctx, agents[tonumber(pick)]) end
end }

-- ctrl+a C: a project tab. Pick a ~/code folder (most recently touched first),
-- or `rex do project dir=...`. Opens a tab named after it: nvim left 60%,
-- Claude top right, and a strip below that runs `npm run dev` when package.json
-- has a dev script (EJ's pick), else a shell. Each pane drops to a shell when
-- its program quits, so the layout never collapses. An open tab of that name
-- is reused instead of making a second one.
local function then_shell(cmd)
  return { "/bin/sh", "-c", cmd .. '; exec "${SHELL:-/bin/zsh}" -l' }
end

rex.action{ name = "project", title = "Open Project Tab", run = function(ctx, args)
  local dir = args and args.dir
  if not dir then
    local r = rex.exec({ "/bin/sh", "-c", 'ls -td "$HOME"/code/*/ 2>/dev/null | head -40' })
    local items = {}
    for line in ((r and r.stdout) or ""):gmatch("[^\n]+") do
      local d = line:gsub("/$", "")
      table.insert(items, { id = d, title = d:match("[^/]+$") })
    end
    if not items[1] then return end
    dir = rex.ui.pick{ title = "Project", items = items }
    if not dir then return end
  end
  local name = dir:gsub("/$", ""):match("[^/]+$")

  local view = rex.session.view{}
  view = (view and view.view) or view
  for _, w in ipairs((view and view.windows) or {}) do
    if w.label == name then
      rex.client.queue("session.select", { session_id = view.session_id, window_id = w.window_id })
      return
    end
  end

  local dev = "true"
  local pkg = io.open(dir .. "/package.json")
  if pkg then
    local body = pkg:read("*a") or ""
    pkg:close()
    if body:find('"dev"%s*:') then dev = "npm run dev" end
  end
  local function pane(cmd, label)
    return rex.layout.block{ flavor = "com.superlogical.terminal.shell",
      options = { command = then_shell(cmd), cwd = dir }, label = label }
  end
  local made, err = rex.call("session.new_window", {
    session_id = view.session_id,
    window_label = name,
    layout = rex.layout.horizontal(0.6, pane("nvim", "edit"),
      rex.layout.vertical(0.65, pane("claude", "claude"), pane(dev, "dev"))),
  })
  if err ~= nil then error(err, 0) end
  -- The app keeps showing its own tab unless told, and a label given at
  -- creation loses to the program's title, so set it again and select it.
  rex.call("session.set_window_label", { session_id = view.session_id, window_id = made.window_id, label = name })
  rex.client.queue("session.select", { session_id = view.session_id, window_id = made.window_id })
end }

bind("shift+c", "project")
-- ctrl+a r: answer an agent without going to its pane (built for the phone).
-- Pick an agent (needs-you first), type the reply; it is typed into that pane
-- and submitted. Enter goes as its own write so Claude doesn't read text and
-- Enter as one paste. `rex do agent_reply block=... text=...` skips the UI.
rex.action{ name = "agent_reply", title = "Reply to Agent", run = function(ctx, args)
  local target = nil
  local agents = fleet_scan()
  if args and args.block then
    for _, a in ipairs(agents) do
      if a.block.block_id == args.block then target = a end
    end
  else
    local items = {}
    for i, a in ipairs(agents) do
      table.insert(items, { id = tostring(i), title = GLYPH[a.rank] .. "  " .. a.session.label,
        subtitle = a.msg, detail = ago(a.age) })
    end
    if not items[1] then return end
    local pick = rex.ui.pick{ title = "Reply to", items = items }
    if pick then target = agents[tonumber(pick)] end
  end
  local where = nil
  local label = "pane"
  if target then
    where = { session_id = target.session.session_id, block_id = target.block.block_id }
    label = target.session.label
  elseif args and args.block then
    where = { block_id = args.block }   -- any pane in this session (scripts)
  end
  if not where then return end
  local text = args and args.text
  if not text then text = rex.ui.input{ title = "Reply to " .. label } end
  if not text or text == "" then return end
  rex.block.call(TERM, "write", { session_id = where.session_id, block_id = where.block_id, data = text })
  -- Config actions have no timer (rex.after is scripts only): a detached sleep
  -- presses Enter a beat later, as the resize timeout does.
  rex.exec.start({ "/bin/sh", "-c", 'sleep 0.15; exec "$0" send-key -b "$1" enter',
    REX, where.block_id }, { detach = true, stdout = false, stderr = false })
end }

bind("r", "agent_reply")
bind("a", "agent_next")
bind("shift+a", "fleet")
