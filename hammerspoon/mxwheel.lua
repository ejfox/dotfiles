-- mxwheel: MX Master thumb wheel flips tmux windows while Ghostty is frontmost (Rex tabs while
-- Rex is, via bin/mux); forward/thumb buttons below.
-- Stepped: sideways scroll piles up until STEP points, fires ONE next/previous-window,
-- then ignores the wheel for COOLDOWN seconds, so a long roll walks windows at a steady
-- pace instead of spinning through them.
-- The tap runs ONLY while Ghostty is frontmost (an active tap holds every scroll event
-- until Hammerspoon answers; see the hue-key note in init.lua), and it ignores
-- trackpad / Magic Mouse swipes, which carry a scroll or momentum phase.
local M = {}

M.STEP = 30          -- points of sideways scroll per step (bigger = more roll per window)
M.COOLDOWN = 0.18    -- seconds the wheel is ignored after each step
M.INVERT = true      -- flip if the direction feels backwards

local P = hs.eventtap.event.properties
local acc, quietUntil = 0, 0

local STEP_SH = [[
c=$(tmux list-clients -F '#{client_activity} #{client_name}' | sort -rn | head -1 | cut -d' ' -f2)
[ -n "$c" ] && tmux switch-client -c "$c" -t "$(tmux display -p -c "$c" '#{session_name}'):$1"
]]

local MUX = os.getenv("HOME") .. "/.dotfiles/bin/mux"
local function rexFront()
  local a = hs.application.frontmostApplication()
  return a and a:bundleID() == "com.superlogical.rex"
end

local function step(dir)
  -- Rex: the wheel flips Rex tabs (EJ, 2026-12-19). Ghostty: tmux windows, below.
  if rexFront() then
    local which = "prev"
    if dir > 0 then which = "next" end
    hs.task.new(MUX, nil, { "tab", which }):start()
    return
  end
  hs.task.new("/bin/sh", nil, { "-c", "PATH=/usr/local/bin:/opt/homebrew/bin:$PATH; " .. STEP_SH,
    "mxwheel", dir > 0 and "+" or "-" }):start()
end

M.tap = hs.eventtap.new({ hs.eventtap.event.types.scrollWheel }, function(e)
  if e:getProperty(P.scrollWheelEventScrollPhase) ~= 0
    or e:getProperty(P.scrollWheelEventMomentumPhase) ~= 0 then return false end
  local dx = e:getProperty(P.scrollWheelEventPointDeltaAxis2)
  local dy = e:getProperty(P.scrollWheelEventPointDeltaAxis1)
  if dx == 0 or math.abs(dy) > math.abs(dx) then return false end
  local now = hs.timer.secondsSinceEpoch()
  if now < quietUntil then return true end
  acc = acc + dx
  if math.abs(acc) >= M.STEP then
    local dir = acc > 0 and -1 or 1
    if M.INVERT then dir = -dir end
    acc, quietUntil = 0, now + M.COOLDOWN
    step(dir)
  end
  return true
end)

local function sync()
  local front = hs.application.frontmostApplication()
  local id = front and front:bundleID()
  local want = id == "com.mitchellh.ghostty" or id == "com.superlogical.rex"
  if want and not M.tap:isEnabled() then acc = 0; M.tap:start()
  elseif not want and M.tap:isEnabled() then M.tap:stop() end
end

M.appWatcher = hs.application.watcher.new(function(_, ev)
  if ev == hs.application.watcher.activated then sync() end
end):start()
-- macOS drops taps after sleep; restart it on wake if Ghostty is up front
M.wakeWatcher = hs.caffeinate.watcher.new(function(ev)
  if ev == hs.caffeinate.watcher.systemDidWake or ev == hs.caffeinate.watcher.screensDidWake then
    M.tap:stop(); sync()
  end
end):start()
sync()

-- ── Forward + thumb buttons ─────────────────────────────────────────────────
-- Karabiner 17 takes these straight off the mouse over HID++ (device "logitech_hidpp" in
-- karabiner.json): forward (control 86) → F17, thumb/gesture (195) → F16. Carbon hotkeys, no tap.
--   forward: Enter in Ghostty; anywhere else, jump to the next waiting Claude pane (bin/agent-next)
--   thumb:   jump to the next waiting Claude pane from anywhere
-- A forward press within 1 s of a jump is ignored, so a double-tap can't approve something unread.
-- Every press logs to /tmp/mx-buttons.log. M.DRY = true logs without acting (for testing).
M.DRY = false
local lastJump = 0
local AGENT_NEXT = os.getenv("HOME") .. "/.dotfiles/bin/agent-next"

local function act(tag, fn)
  local f = io.open("/tmp/mx-buttons.log", "a")
  if f then f:write(os.date("%H:%M:%S ") .. tag .. (M.DRY and " (dry)" or "") .. "\n"); f:close() end
  if not M.DRY then fn() end
end
local function ghosttyFront()
  local a = hs.application.frontmostApplication()
  return a and a:bundleID() == "com.mitchellh.ghostty"
end
local function jump()
  lastJump = hs.timer.secondsSinceEpoch()
  act("agent-next", function() hs.task.new(AGENT_NEXT, nil, {}):start() end)
end

function M.forward()
  if not ghosttyFront() then return jump() end
  if hs.timer.secondsSinceEpoch() - lastJump < 1 then return act("fwd swallowed (just jumped)", function() end) end
  act("fwd enter", function() hs.eventtap.keyStroke({}, "return", 0) end)
end
M.thumb = jump

if M.fwdKey then M.fwdKey:delete() end
if M.thumbKey then M.thumbKey:delete() end
M.fwdKey = hs.hotkey.bind({}, "f17", M.forward)
M.thumbKey = hs.hotkey.bind({}, "f16", M.thumb)

return M
