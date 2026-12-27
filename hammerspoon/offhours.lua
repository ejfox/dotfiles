-- offhours: full-screen evening cover, drawn from ~/.local/state/offhours/tonight.json.
-- The iMac gets the one thing; the Dell gets Things Today, mail from people and the robots,
-- with Messages, Weather and Discord gridded behind it. A double-click lifts the cover for
-- 10 minutes, then it comes back (until 23:00). `offhours off` ends it for the night.
-- "actually, I'm gonna record a VO" (bottom right, one click) lifts it for an hour. It never
-- comes down while OBS is recording or streaming: it waits and asks again every 10 minutes.
-- Loaded on demand by bin/offhours via `hs -c dofile(...)`; init.lua stays untouched.
local M = {}
local SELF = "/Users/ejfox/.dotfiles/hammerspoon/offhours.lua"
local FONT, BOLD = ".AppleSystemUIFont", ".AppleSystemUIFontBold"
local GREY, DIM, FAINT = { white = 0.85 }, { white = 0.45 }, { white = 0.22 }
local BREAK, VO, LAST_HOUR = 600, 3600, 23
local MAX_THINGS = 8 -- a longer Today list would run into the footer

local function delete()
  for _, c in ipairs(_G.offhoursCov or {}) do c:delete() end
  _G.offhoursCov = nil
end

local function after(seconds, fn)
  if _G.offhoursTimer then _G.offhoursTimer:stop() end
  _G.offhoursTimer = hs.timer.doAfter(seconds, fn)
end

-- Cover down now, back after this many seconds.
local function lift(seconds)
  delete()
  local path = _G.offhoursPath
  after(seconds, function()
    _G.offhoursTimer = nil
    if tonumber(os.date("%H")) < LAST_HOUR then dofile(SELF).show(path) end
  end)
  return "off for " .. seconds // 60 .. " minutes"
end

local function onAir()
  if not hs.application.get("OBS") then return false end
  return (hs.execute("/Users/ejfox/.dotfiles/bin/obs-cmd busy") or ""):find("busy") ~= nil
end

-- final=true: done for tonight. Otherwise the cover returns after BREAK seconds.
function M.off(final)
  if final then
    delete()
    if _G.offhoursTimer then _G.offhoursTimer:stop() end
    _G.offhoursTimer = nil
    if _G.offhoursStop then _G.offhoursStop:stop() end
    _G.offhoursStop = nil
    return "off for tonight"
  end
  return lift(BREAK)
end

local function text(t, size, color, font, x, y, w, h)
  return { type = "text", text = t, textSize = size, textColor = color, textFont = font or FONT,
    frame = { x = x, y = y, w = w, h = h } }
end

-- An hour for a voiceover, no argument. `path` is only needed when no cover has been up yet.
function M.vo(path)
  _G.offhoursPath = _G.offhoursPath or path
  local up = _G.offhoursCov or {}
  if #up == 0 then return lift(VO) end
  for _, c in ipairs(up) do
    local f = c:frame()
    local size = math.floor(math.min(f.w, f.h) * 0.07)
    c:replaceElements({ type = "rectangle", action = "fill", fillColor = { white = 0 } },
      text("Oh, that's fine.\nHere, have an hour.", size, { white = 1 }, BOLD, f.w * 0.08, f.h * 0.4, f.w * 0.84, size * 3))
  end
  after(2, function() lift(VO) end)
  return "have an hour"
end

local function voButton(w, h)
  local size = math.floor(math.min(w, h) * 0.016)
  local e = text("actually, I'm gonna record a VO", size, DIM, FONT, w * 0.92 - size * 16, h - w * 0.048, size * 16, size * 2)
  e.id, e.textAlignment, e.trackMouseDown = "vo", "right", true
  return e
end

local function cover(screen, build)
  local f = screen:fullFrame()
  local c = hs.canvas.new(f)
  c:level(hs.canvas.windowLevels.screenSaver)
  c:behavior({ "canJoinAllSpaces", "stationary" })
  local els = { { type = "rectangle", action = "fill", fillColor = { white = 0 }, trackMouseDown = true } }
  for _, e in ipairs(build(f.w, f.h)) do els[#els + 1] = e end
  els[#els + 1] = voButton(f.w, f.h)
  c:appendElements(els)
  c:mouseCallback(function(_, msg, id)
    if msg ~= "mouseDown" then return end
    if id == "vo" then M.vo() return end
    local now = hs.timer.secondsSinceEpoch()
    if _G.offhoursClick and now - _G.offhoursClick < 0.5 then M.off() end
    _G.offhoursClick = now
  end)
  c:show()
  table.insert(_G.offhoursCov, c)
end

-- iMac: the one thing, huge.
local function imac(p)
  return function(w, h)
    local pad, big = math.floor(w * 0.08), math.floor(math.min(w, h) * 0.15)
    local mid, small = math.floor(big * 0.3), math.floor(big * 0.16)
    local y = math.floor(h * 0.24)
    return {
      text("OFF THE COMPUTER", small, DIM, FONT, pad, y - small * 2.4, w - 2 * pad, small * 1.6),
      text(p.headline, big, { white = 1 }, BOLD, pad, y, w - 2 * pad, big * 1.3),
      text(table.concat(p.steps, "\n"), mid, GREY, FONT, pad, y + big * 1.55, w - 2 * pad, mid * 5),
      text("double-click for 10 minutes", math.floor(small * 0.6), FAINT, FONT, pad, h - pad * 0.6, w, small),
    }
  end
end

-- Dell (portrait): the list, mail from people, the robots, the midori rule.
local function dell(p)
  return function(w, h)
    local pad = math.floor(w * 0.08)
    local head, body = math.floor(w * 0.022), math.floor(w * 0.04)
    local y, els = math.floor(h * 0.12), {}
    local function section(label, lines, empty)
      els[#els + 1] = { type = "rectangle", action = "fill", fillColor = { white = 0.25 },
        frame = { x = pad, y = y, w = w - 2 * pad, h = 1 } }
      els[#els + 1] = text(label, head, DIM, FONT, pad, y + head, w - 2 * pad, head * 1.8)
      y = y + head * 3.4
      if #lines == 0 then lines = { empty } end
      local t = table.concat(lines, "\n")
      local n = select(2, t:gsub("\n", "")) + 1
      local tall = body * 1.35 * n
      -- long robot lines wrap; leave room for it
      local perLine = math.floor((w - 2 * pad) / (body * 0.42))
      for _, l in ipairs(lines) do tall = tall + body * 1.35 * math.floor(#l / perLine) end
      els[#els + 1] = text(t, body, GREY, FONT, pad, y, w - 2 * pad, tall + body)
      y = y + tall + body * 2
    end
    els[#els + 1] = text(os.date("%A, %B ") .. tonumber(os.date("%d")), head, DIM, FONT, pad, y - head * 2.6,
      w - 2 * pad, head * 1.8)
    -- A section whose data couldn't be read is left out; an empty one says so.
    if type(p.things) == "table" then
      local things = {}
      for i, t in ipairs(p.things) do
        if i > MAX_THINGS then
          things[#things + 1] = "+ " .. (#p.things - MAX_THINGS) .. " more"
          break
        end
        things[#things + 1] = "○  " .. t
      end
      section("THINGS, TODAY", things, "Nothing. Good.")
    end
    if type(p.mail) == "number" then
      local mail = "Nothing from people."
      if p.mail == 1 then mail = "1 unread from a person." end
      if p.mail > 1 then mail = p.mail .. " unread from people." end
      section("MAIL", { mail })
    end
    if type(p.robots) == "table" then
      section("THE ROBOTS HAVE IT", p.robots, "Nothing running. Nothing to check.")
    end
    els[#els + 1] = text("Behind this: Messages, Weather, Discord."
      .. "\nJust one more thing? Next step in the midori, arrow, tomorrow.",
      head * 1.2, DIM, FONT, pad, h - pad - head * 4.6, w - 2 * pad, head * 3.8)
    els[#els + 1] = text("double-click for 10 minutes", math.floor(head * 0.7), FAINT, FONT, pad, h - pad * 0.6, w, head)
    return els
  end
end

-- Messages on top, Weather in the middle, Discord below, on the Dell, behind the cover.
function M.arrange()
  local dellScreen
  for _, s in ipairs(hs.screen.allScreens()) do
    local f = s:frame()
    if f.h > f.w then dellScreen = s end
  end
  if not dellScreen then return "no portrait screen" end
  local f = dellScreen:frame()
  local slots = {
    -- Weather won't go shorter than about 640 px, so it gets 26%
    Messages = { 0, 0.38 },
    Weather = { 0.38, 0.26 },
    Discord = { 0.64, 0.36 },
  }
  local placed = {}
  for name, s in pairs(slots) do
    local app = hs.application.get(name)
    local win = app and app:mainWindow()
    if win then
      win:setFrame({ x = f.x, y = f.y + f.h * s[1], w = f.w, h = f.h * s[2] }, 0)
      placed[#placed + 1] = name
    end
  end
  return "arranged: " .. table.concat(placed, ", ")
end

-- Failsafes: ⌃⌥⌘O ends it for the night, and nothing survives past 23:00.
local function failsafes()
  if not _G.offhoursKey then
    _G.offhoursKey = hs.hotkey.bind({ "ctrl", "alt", "cmd" }, "o", function() dofile(SELF).off(true) end)
  end
  if _G.offhoursStop then _G.offhoursStop:stop() end
  local t = os.date("*t")
  local secs = (LAST_HOUR - t.hour) * 3600 - t.min * 60 - t.sec
  if secs < 60 then secs = 60 end
  _G.offhoursStop = hs.timer.doAfter(secs, function() dofile(SELF).off(true) end)
end

function M.show(path)
  if onAir() then
    _G.offhoursPath = path
    lift(BREAK)
    return "on air, trying again in 10 minutes"
  end
  delete()
  if _G.offhoursTimer then _G.offhoursTimer:stop() end
  _G.offhoursTimer = nil
  failsafes()
  _G.offhoursCov, _G.offhoursPath = {}, path
  local p = hs.json.read(path)
  if not p then return "no pick at " .. path end
  local shown = 0
  for _, s in ipairs(hs.screen.allScreens()) do
    local f = s:fullFrame()
    if f.h > f.w then cover(s, dell(p)) else cover(s, imac(p)) end
    shown = shown + 1
  end
  -- apps opened with `open -g` take a few seconds to make their windows
  hs.timer.doAfter(6, function() M.arrange() end)
  return shown .. " screens: " .. p.headline
end

return M
