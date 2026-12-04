-- trainbar: a 300px strip across the top of the Dell showing the next Metro-North
-- trains from your station to Grand Central, and every live train on the line.
--
--   data   ~/.dotfiles/trainbar/trainbar-data  (uv script; MTA GTFS + GTFS-RT, no key)
--   page   ~/.dotfiles/trainbar/trainbar.html  (data pushed in via window.trainbar())
--   config ~/.config/trainbar.json             {"from": "<stop_id>", "backup": "<stop_id>", "leave_min": 15}
--   off    touch ~/.config/trainbar-disabled, then reload (or trainbarToggle())
--
-- Window snaps leave the strip free: init.lua's snapRectFor and bin/show call
-- trainbar.inset(). Windows placed any other way can still slide under it.
-- Loaded pcall-guarded from init.lua, so a failure here never touches window mode.

local M = {}
local HOME = os.getenv("HOME")
local DATA = HOME .. "/.dotfiles/trainbar/trainbar-data"
local PAGE = "file://" .. HOME .. "/.dotfiles/trainbar/trainbar.html"
local OFF = HOME .. "/.config/trainbar-disabled"
local HEIGHT = 300
local EVERY = 45 -- seconds; the MTA feed itself refreshes about every 30 s

local view, timer, task, screenWatcher, sleepWatcher
local lastJson = nil

local function dell()
  for _, s in ipairs(hs.screen.allScreens()) do
    if (s:name() or ""):find("DELL") then return s end
  end
end

local function frameFor(s)
  local f = s:frame() -- below the menu bar
  return hs.geometry.rect(f.x, f.y, f.w, HEIGHT)
end

local function push()
  if view and lastJson then
    -- no callback: fire and forget (callbacks over hs IPC have crashed Hammerspoon)
    view:evaluateJavaScript("window.trainbar && window.trainbar(" .. lastJson .. ")")
  end
end

local function refresh()
  if task and task:isRunning() then return end
  task = hs.task.new(DATA, function(code, out, err)
    task = nil
    if code == 0 and out and out:sub(1, 1) == "{" then
      lastJson = out
      push()
    else
      hs.printf("[trainbar] data failed (%s): %s", tostring(code), (err or ""):sub(1, 300))
    end
  end)
  if task then task:start() end
end

local function place()
  local s = dell()
  if not view then return end
  if s then
    view:frame(frameFor(s)):show()
  else
    view:hide()
  end
end

-- Usable area for window snaps: the screen frame minus the strip, when it's up.
function M.inset(screen, f)
  if view and view:isVisible() and screen and (screen:name() or ""):find("DELL") then
    return hs.geometry.rect(f.x, f.y + HEIGHT, f.w, f.h - HEIGHT)
  end
  return f
end

function M.stop()
  if timer then timer:stop() timer = nil end
  if screenWatcher then screenWatcher:stop() screenWatcher = nil end
  if sleepWatcher then sleepWatcher:stop() sleepWatcher = nil end
  if task and task:isRunning() then task:terminate() end
  if view then view:delete() view = nil end
end

function M.start()
  M.stop()
  local s = dell()
  view = hs.webview.new(frameFor(s or hs.screen.mainScreen()), { javaScriptEnabled = true })
    :windowStyle({ "borderless" })   -- not a "standard" window: loggers/autoplace skip it
    :level(hs.drawing.windowLevels.floating)
    :behavior(hs.drawing.windowBehaviors.canJoinAllSpaces + hs.drawing.windowBehaviors.stationary)
    :allowTextEntry(false)
    :shadow(false)
    :navigationCallback(function(action)
      if action == "didFinishNavigation" then push() end
    end)
    :url(PAGE)
  place()
  refresh()
  timer = hs.timer.doEvery(EVERY, refresh)
  screenWatcher = hs.screen.watcher.new(function() hs.timer.doAfter(1, place) end):start()
  -- pause fetching while the screens sleep; catch up on wake
  sleepWatcher = hs.caffeinate.watcher.new(function(ev)
    local w = hs.caffeinate.watcher
    if ev == w.screensDidSleep or ev == w.systemWillSleep then
      if timer then timer:stop() end
    elseif ev == w.screensDidWake or ev == w.systemDidWake then
      if timer then timer:start() end
      refresh()
    end
  end):start()
  return M
end

function M.visible() return view ~= nil and view:isVisible() end

-- global so `hs -c "trainbarToggle()"` works
function trainbarToggle()
  if view then
    M.stop()
    io.open(OFF, "w"):close()
  else
    os.remove(OFF)
    M.start()
  end
end

if hs.fs.attributes(OFF) == nil then M.start() end
return M
