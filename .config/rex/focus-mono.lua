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
-- scaled to 60% so unfocused panes recede (CIE L*; generated, see git log).
-- Was 72% until the pane backgrounds went true black (2026-12-19); nvim uses
-- the same factor in nvim/lua/config/autocmds.lua.
local GRAY = { "0;#0a0a0a", "1;#444444", "2;#7c7c7c", "3;#6c6c6c", "4;#4e4e4e",
  "5;#515151", "6;#7d7d7d", "7;#7b7b7b", "8;#3a3a3a", "9;#595959", "10;#818181",
  "11;#787878", "12;#525252", "13;#555555", "14;#848484", "15;#909090" }
local GRAY_FG = "#7b7b7b"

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

-- Fleet counts for the Claude statusline (bin/claude-statusline reads it):
-- ~/.local/state/rex/fleet.json = { t, blocked, done, working }. "done"
-- counts only agents you haven't focused since they finished. Rewritten on
-- every status change, and every 30s so readers can tell a dead watcher.
local FLEET = os.getenv("HOME") .. "/.local/state/rex/fleet.json"
rex.exec({ "/bin/mkdir", "-p", os.getenv("HOME") .. "/.local/state/rex" })
local seen = {}    -- block_id -> updated_at of the done record you've looked at
local pending = false
local last_lit = nil

local function write_fleet()
  pending = false
  local n = { blocked = 0, done = 0, working = 0 }
  local focused = {}
  local tab_of = {}   -- window_id -> tab number (1-based, as the Voyager number keys)
  local lit = {}      -- tab numbers holding a blocked agent you aren't looking at
  local list = rex.call("session.list")
  for _, sess in ipairs((list and list.sessions) or {}) do
    local v = rex.session.view{ session_id = sess.session_id }
    v = (v and v.view) or v
    for i, w in ipairs((v and v.windows) or {}) do
      tab_of[w.window_id] = i
      if w.window_id == v.active_window_id and w.focused_block_id then focused[w.focused_block_id] = true end
    end
    local bl = rex.session.list_blocks{ session_id = sess.session_id }
    for _, b in ipairs((bl and bl.blocks) or {}) do
      local st = rex.block.call("com.superlogical.terminal", "program_status", { block_id = b.block_id, session_id = sess.session_id })
      for _, r in ipairs((st and type(st.records) == "table" and st.records) or {}) do
        if r.app then
          if r.state == "blocked" or r.state == "error" then
            n.blocked = n.blocked + 1
            local tab = tab_of[b.window_id]
            if tab and tab <= 10 and not focused[b.block_id] then lit[tab % 10] = true end
          elseif r.state == "working" then n.working = n.working + 1
          elseif r.state == "done" then
            if focused[b.block_id] then seen[b.block_id] = r.updated_at end
            if seen[b.block_id] ~= r.updated_at then n.done = n.done + 1 end
          end
        end
      end
    end
  end
  local keys = {}
  for k in pairs(lit) do table.insert(keys, k) end
  table.sort(keys)
  n.lit = table.concat(keys, " ")
  n.t = os.time()
  local f = io.open(FLEET .. ".tmp", "w")
  if not f then return end
  f:write(rex.json.encode(n))
  f:close()
  os.rename(FLEET .. ".tmp", FLEET)
  -- Voyager number keys glow teal for tabs with a blocked agent (EJ: blocked only).
  if n.lit ~= last_lit then
    last_lit = n.lit
    rex.exec.start({ os.getenv("HOME") .. "/.dotfiles/bin/tmux-kb-lights" }, {
      detach = true, stdout = false, stderr = false,
      env = { PATH = os.getenv("HOME") .. "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" },
    })
  end
end

local function soon()
  if pending then return end
  pending = true
  rex.after(0.3, write_fleet)
end

rex.on("session_view_changed", function() refresh(); soon() end)
rex.on("terminal.program_status_changed", soon)
rex.on("terminal.program_status_removed", soon)
rex.on("block_closed", function(ctx, ev)
  tty_of[ev.block_id] = nil
  state[ev.block_id] = nil
  seen[ev.block_id] = nil
  soon()
end)
rex.every(30, write_fleet)
refresh()
write_fleet()
