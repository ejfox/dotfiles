-- trainbar: a 300px strip across the top of the Dell showing the next Metro-North
-- trains from your station to Grand Central, and every live train on the line.
--
--   data   ~/.dotfiles/trainbar/trainbar-data  (uv script; MTA GTFS + GTFS-RT, no key)
--   page   ~/.dotfiles/trainbar/trainbar.html  (data pushed in via window.trainbar())
--   config ~/.config/trainbar.json             {"from": "<stop_id>", "backup": "<stop_id>", "leave_min": 15}
--   menu   the train menu bar item: hide/show, height presets, quit
--   size   drag the bar's bottom edge (an in-page grip); saved as "height" in the config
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
local CONFIG = HOME .. "/.config/trainbar.json"
local MIN_H, MAX_H = 120, 600
local HEIGHT = 300 -- replaced by "height" from the config, if set
local EVERY = 45 -- seconds; the MTA feed itself refreshes about every 30 s

local view, timer, task, screenWatcher, sleepWatcher, menu
local hidden = false -- hidden from the menu: keeps running, just not on screen

local function readConfig()
  local ok, cfg = pcall(hs.json.read, CONFIG)
  if ok and type(cfg) == "table" then return cfg end
  return {}
end
do
  local h = tonumber(readConfig().height)
  if h then HEIGHT = math.max(MIN_H, math.min(MAX_H, math.floor(h))) end
end

-- Save the height into the shared config (trainbar-data ignores keys it doesn't know).
local function saveHeight()
  local cfg = readConfig()
  if cfg.height == HEIGHT then return end
  cfg.height = HEIGHT
  hs.json.write(cfg, CONFIG, true, true)
end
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
  if s and not hidden then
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

local saveTimer
local function setHeight(h)
  HEIGHT = math.max(MIN_H, math.min(MAX_H, math.floor(h)))
  place()
  if saveTimer then saveTimer:stop() end
  saveTimer = hs.timer.doAfter(1, saveHeight) -- once the drag settles
end

-- Frame changes from anything else (window managers, macOS): keep the height,
-- but pin the bar back to the top, full width.
local function onWindowEvent(action, _, frame)
  if action ~= "frameChange" or not frame then return end
  local s = dell()
  if not s then return end
  local want = frameFor(s)
  if math.abs(frame.h - HEIGHT) >= 1 then
    setHeight(frame.h)
  elseif math.abs(frame.x - want.x) >= 1 or math.abs(frame.y - want.y) >= 1 or math.abs(frame.w - want.w) >= 1 then
    place()
  end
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
  -- The page's bottom-edge grip posts {height = n} while dragging; borderless
  -- windows have no native resize edge. (Page -> Lua only, no JS callbacks.)
  local uc = hs.webview.usercontent.new("trainbar"):setCallback(function(msg)
    local b = msg and msg.body
    if type(b) == "table" and tonumber(b.height) then setHeight(tonumber(b.height)) end
  end)
  view = hs.webview.new(frameFor(s or hs.screen.mainScreen()), { javaScriptEnabled = true }, uc)
    :windowStyle({ "borderless" })   -- not a "standard" window: loggers/autoplace skip it
    :level(hs.drawing.windowLevels.floating)
    :behavior(hs.drawing.windowBehaviors.canJoinAllSpaces + hs.drawing.windowBehaviors.stationary)
    :allowTextEntry(false)
    :shadow(false)
    :windowCallback(onWindowEvent)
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
function M.setHeight(h) setHeight(h) end -- `hs -c "trainbar.setHeight(200)"`
function M.height() return HEIGHT end
function M.webview() return view end -- debugging from `hs -c`

-- global so `hs -c "trainbarToggle()"` works. Off survives reloads (OFF file).
function trainbarToggle()
  if view then
    M.stop()
    io.open(OFF, "w"):close()
  else
    os.remove(OFF)
    hidden = false
    M.start()
  end
end

-- Menu bar item: always there, so a quit bar can come back without a terminal.
local function menuItems()
  local items = {}
  if view then
    table.insert(items, { title = hidden and "Show trainbar" or "Hide trainbar", fn = function()
      hidden = not hidden
      place()
    end })
  else
    table.insert(items, { title = "Start trainbar", fn = trainbarToggle })
  end
  table.insert(items, { title = "-" })
  for _, h in ipairs({ 150, 200, 250, 300, 400 }) do
    table.insert(items, { title = h .. " px tall", checked = (HEIGHT == h), disabled = (view == nil),
      fn = function() setHeight(h) end })
  end
  table.insert(items, { title = "(or drag the bar's bottom edge)", disabled = true })
  table.insert(items, { title = "-" })
  if view then
    table.insert(items, { title = "Refresh now", fn = refresh })
    table.insert(items, { title = "Quit trainbar", fn = trainbarToggle })
  end
  return items
end

-- Menu bar icon: a train seen head-on (body, windshield, headlights, rails),
-- drawn as a template image so macOS tints it like every other menu bar icon.
local function trainIcon()
  local c = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
  local black = { white = 0, alpha = 1 }
  c:appendElements(
    { type = "rectangle", frame = { x = 3.5, y = 1, w = 11, h = 12 }, roundedRectRadii = { xRadius = 3, yRadius = 3 },
      action = "fill", fillColor = black },
    { type = "rectangle", frame = { x = 5.5, y = 3, w = 7, h = 4 }, roundedRectRadii = { xRadius = 1, yRadius = 1 },
      action = "fill", fillColor = black, compositeRule = "clear" },
    { type = "circle", center = { x = 6.5, y = 10 }, radius = 1.1, action = "fill", fillColor = black, compositeRule = "clear" },
    { type = "circle", center = { x = 11.5, y = 10 }, radius = 1.1, action = "fill", fillColor = black, compositeRule = "clear" },
    { type = "segments", coordinates = { { x = 6, y = 13 }, { x = 3.5, y = 17 } }, action = "stroke", strokeColor = black, strokeWidth = 1.5 },
    { type = "segments", coordinates = { { x = 12, y = 13 }, { x = 14.5, y = 17 } }, action = "stroke", strokeColor = black, strokeWidth = 1.5 })
  local img = c:imageFromCanvas()
  c:delete()
  return img
end

-- re-running this file (dofile) must not stack a second ◆
if _G.__trainbarMenu then _G.__trainbarMenu:delete() end
menu = hs.menubar.new(true, "trainbar")
_G.__trainbarMenu = menu
if menu then
  menu:setIcon(trainIcon(), true)
  menu:setTooltip("trainbar")
  menu:setMenu(menuItems)
end
M.menu = menu

if hs.fs.attributes(OFF) == nil then M.start() end
return M
