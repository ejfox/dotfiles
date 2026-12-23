-- trainbar: a strip across the top of the Dell showing the next Metro-North
-- trains from your station to Grand Central, and every live train on the line.
--
--   data   ~/.dotfiles/trainbar/trainbar-data  (uv script; MTA GTFS + GTFS-RT, no key)
--   page   ~/.dotfiles/trainbar/trainbar.html  (data pushed in via window.trainbar())
--   config ~/.config/trainbar.json             {"from": "<stop_id>", "backup": "<stop_id>", "leave_min": 15}
--   menu   the train menu bar item: show/hide, height presets
--   size   drag the bar's bottom edge (an in-page grip); saved as "height" in the config
--
-- Off unless asked for (2026-12-19). The bar is up only while "show" is true in the config,
-- which the menu's Show/Hide and trainbarToggle() write. Hidden used to live in memory only, so
-- every Hammerspoon reload (any .lua saved in this folder) brought the bar back. Now a reload
-- changes nothing, and a hidden bar runs nothing: no window, no fetching.
--
-- Windows and the strip: snaps (init.lua's snapRectFor), bin/show and bin/dell-mcp ask
-- trainbar.inset() for the room under it. When the bar appears or changes height, the windows
-- it would cover are moved out from under it, and they go back when it hides.
-- Loaded pcall-guarded from init.lua, so a failure here never touches window mode.

local M = {}
local HOME = os.getenv("HOME")
local DATA = HOME .. "/.dotfiles/trainbar/trainbar-data"
local PAGE = "file://" .. HOME .. "/.dotfiles/trainbar/trainbar.html"
local CONFIG = HOME .. "/.config/trainbar.json"
local MIN_H, MAX_H = 120, 600
local HEIGHT = 300 -- replaced by "height" from the config, if set
local EVERY = 45 -- seconds; the MTA feed itself refreshes about every 30 s
-- the same apps bin/dell-mcp never moves
local HANDS_OFF = { ["OBS"] = true, ["OBS Studio"] = true, ["1Password"] = true, ["Deskflow"] = true, ["Hammerspoon"] = true }

local view, timer, task, screenWatcher, sleepWatcher, menu, saveTimer, roomTimer
local pushed = {} -- window id -> { from, to }: what makeRoom moved, until the next reload

local function readConfig()
  local ok, cfg = pcall(hs.json.read, CONFIG)
  if ok and type(cfg) == "table" then return cfg end
  return {}
end
do
  local h = tonumber(readConfig().height)
  if h then HEIGHT = math.max(MIN_H, math.min(MAX_H, math.floor(h))) end
end

-- Save one setting into the shared config (trainbar-data ignores keys it doesn't know).
local function save(key, value)
  local cfg = readConfig()
  if cfg[key] == value then return end
  cfg[key] = value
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
  if s then
    view:frame(frameFor(s)):show()
  else
    view:hide()
  end
end

-- Usable area for window snaps: the screen frame minus the strip, when it's up, and minus the
-- OBS scene strip at the bottom (scenedeck.lua), when that is up.
function M.inset(screen, f)
  if type(_G.scenedeck) == "table" and _G.scenedeck.inset then f = _G.scenedeck.inset(screen, f) end
  if view and view:isVisible() and screen and (screen:name() or ""):find("DELL") then
    return hs.geometry.rect(f.x, f.y + HEIGHT, f.w, f.h - HEIGHT)
  end
  return f
end

local function same(a, b)
  return math.abs(a.x - b.x) <= 2 and math.abs(a.y - b.y) <= 2 and math.abs(a.w - b.w) <= 2 and math.abs(a.h - b.h) <= 2
end

-- Hand the room back: a window makeRoom moved, and that nobody has moved since, returns to
-- where it was.
local function giveBack()
  for id, p in pairs(pushed) do
    local w = hs.window.get(id)
    if w and same(w:frame(), p.to) then w:setFrame(p.from, 0) end
  end
  pushed = {}
end

-- Move the Dell's windows out from under the strip. A window's top edge comes down to the
-- strip's bottom and its own bottom edge stays put. One that would lose too much height that
-- way (a timer, a small video) keeps its size and moves down whole instead.
local function makeRoom()
  local s = dell()
  if not (s and view) then return end
  local sf = s:frame()
  local top = sf.y + HEIGHT
  for _, w in ipairs(hs.window.orderedWindows()) do
    local ws, app, name = w:screen(), w:application(), ""
    if app then name = app:name() or "" end
    if ws and ws:id() == s:id() and w:isStandard() and not w:isFullScreen() and not HANDS_OFF[name] then
      local f = w:frame()
      if f.y < top - 1 then
        local to = hs.geometry.rect(f.x, top, f.w, f.y + f.h - top)
        if to.h < math.max(300, f.h * 0.6) then
          to.h = math.min(f.h, sf.y + sf.h - top)
        end
        local from, was = f, pushed[w:id()]
        if was and same(was.to, f) then from = was.from end -- already moved once: remember the first place
        w:setFrame(to, 0)
        pushed[w:id()] = { from = from, to = w:frame() }
      end
    end
  end
end

local function setHeight(h)
  HEIGHT = math.max(MIN_H, math.min(MAX_H, math.floor(h)))
  place()
  if saveTimer then saveTimer:stop() end
  saveTimer = hs.timer.doAfter(1, function() -- once the drag settles, not on every tick of it
    save("height", HEIGHT)
    giveBack()
    makeRoom()
  end)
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
  if roomTimer then roomTimer:stop() roomTimer = nil end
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
  roomTimer = hs.timer.doAfter(0.5, makeRoom) -- after the bar is up, and never during a config load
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

-- Show or hide the bar, and remember the choice. Global so `hs -c "trainbarToggle()"` works.
function trainbarToggle()
  if view then
    giveBack()
    M.stop()
    save("show", false)
  else
    save("show", true)
    M.start()
  end
end

-- Menu bar item: always there, so the bar is one click away when it is wanted.
local function menuItems()
  local title = "Show trainbar"
  if view then title = "Hide trainbar" end
  local items = { { title = title, fn = trainbarToggle }, { title = "-" } }
  for _, h in ipairs({ 150, 200, 250, 300, 400 }) do
    table.insert(items, { title = h .. " px tall", checked = (HEIGHT == h), disabled = (view == nil),
      fn = function() setHeight(h) end })
  end
  table.insert(items, { title = "(or drag the bar's bottom edge)", disabled = true })
  if view then
    table.insert(items, { title = "-" })
    table.insert(items, { title = "Refresh now", fn = refresh })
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

if readConfig().show == true then M.start() end
return M
