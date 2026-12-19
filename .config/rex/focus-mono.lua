-- focus-mono: only the focused pane gets vulpes pink; every other pane goes
-- gray. Pink means "you are here", like the active border in vulpes.tmux.
--
-- Run: rex do --all ~/.config/rex/focus-mono.lua
-- launchd keeps it alive: LaunchAgents/com.ejfox.rex-focus-mono.plist. Pairs
-- with inactive content_opacity 100, so unfocused panes stay on black.
--
-- How: unfocused panes get a gray palette by OSC 4/10 written to their tty;
-- focus resets them to the theme with OSC 104/110, so light mode and theme
-- changes stay right. Only colors drawn from the 16-color palette change.
-- Programs that draw exact hex colors (nvim) handle FocusLost themselves.

-- Each vulpes ANSI color as a neutral gray of the same perceived lightness,
-- scaled to 72% so unfocused panes recede (CIE L*; generated, see git log).
local GRAY = { "0;#0a0a0a", "1;#525252", "2;#979797", "3;#838383", "4;#5e5e5e",
  "5;#626262", "6;#989898", "7;#969696", "8;#454545", "9;#6c6c6c", "10;#9d9d9d",
  "11;#929292", "12;#636363", "13;#676767", "14;#a1a1a1", "15;#b0b0b0" }
local GRAY_FG = "#969696"

local MONO = "\27]4;" .. table.concat(GRAY, ";") .. "\7\27]10;" .. GRAY_FG .. "\7"
local RESET = "\27]104\7\27]110\7"

local tty_of = {}   -- block_id -> "/dev/ttysNNN"
local state = {}    -- block_id -> "mono" | "color"

local function tty(block_id)
  if tty_of[block_id] then return tty_of[block_id] end
  local p = rex.block.call("com.superlogical.terminal", "process", { block_id = block_id })
  local pid = p and p.child and p.child.pid
  if not pid then return nil end
  local r = rex.exec({ "/bin/ps", "-o", "tty=", "-p", tostring(pid) })
  local name = r and r.stdout and r.stdout:match("(ttys%d+)")
  if not name then return nil end
  tty_of[block_id] = "/dev/" .. name
  return tty_of[block_id]
end

local function paint(block_id, want)
  if state[block_id] == want then return end
  local path = tty(block_id)
  if not path then return end
  local f = io.open(path, "w")
  if not f then return end
  if want == "mono" then f:write(MONO) else f:write(RESET) end
  f:close()
  state[block_id] = want
end

local function dark_mode()
  local r = rex.exec({ "/usr/bin/defaults", "read", "-g", "AppleInterfaceStyle" })
  return r and r.stdout and r.stdout:match("Dark") ~= nil
end

local function each_block(node, fn)
  if not node then return end
  if node.block_id then fn(node.block_id) end
  each_block(node.before, fn)
  each_block(node.after, fn)
  each_block(node.split, fn)
end

local function refresh()
  local view = rex.session.view{}
  if not view then return end
  view = view.view or view
  local dark = dark_mode()
  for _, w in ipairs(view.windows or {}) do
    local focused = w.window_id == view.active_window_id and w.focused_block_id
    for _, layer in ipairs(w.layers or {}) do
      each_block(layer.layout, function(id)
        if dark and id ~= focused then paint(id, "mono") else paint(id, "color") end
      end)
    end
  end
end

rex.on("session_view_changed", function() refresh() end)
rex.on("block_closed", function(ctx, ev)
  tty_of[ev.block_id] = nil
  state[ev.block_id] = nil
end)
refresh()
