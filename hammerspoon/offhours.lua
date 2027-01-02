-- Last Callscreen (LCS, first called offhours): full-screen evening cover, drawn from ~/.local/state/offhours/tonight.json.
-- The iMac gets the one thing; the Dell gets Things Today, mail from people and the robots,
-- with Messages, Weather and Discord gridded behind it.
-- wait(minutes) brings it up: never on a recording, stream or call (or in the 10 minutes after
-- one), after a minute's notice, and only once the typing pauses. The line on the cover goes to
-- `offhours say`, which decides how long EJ gets. Gone at 23:00; `offhours off` ends it sooner.
-- Loaded on demand by bin/offhours via `hs -c dofile(...)`. init.lua calls resume(), so a
-- Hammerspoon reload picks the evening up where it was.
-- Every move is a line in ~/.local/share/usage-logs/offhours/YYYY-MM-DD.jsonl.
local M = {}
local SELF = "/Users/ejfox/.dotfiles/hammerspoon/offhours.lua"
local CLI = "/Users/ejfox/.dotfiles/bin/offhours"
local FONT, BOLD = ".AppleSystemUIFont", ".AppleSystemUIFontBold"
local GREY, DIM, FAINT = { white = 0.85 }, { white = 0.45 }, { white = 0.22 }
local LAST_HOUR = 23
local AFTER_AIR = 600       -- seconds of quiet after a recording or call before the cover may come
local PAUSE, PATIENCE = 8, 300 -- wait for 8 s without typing; after 5 minutes of waiting, 2 s will do
local MAX_THINGS = 8 -- a longer Today list would run into the footer

local STATE = os.getenv("HOME") .. "/.local/state/offhours/evening.json"
local LOGS = os.getenv("HOME") .. "/.local/share/usage-logs/offhours/"
local BEAT = 300 -- seconds between samples of whether EJ is at the computer

-- A page that stays on the Dell through the cover, as a strip along the top: { "url": "...", "until": unix seconds }.
-- Written by hand or by whatever EJ wants to keep an eye on. Delete the file to stop.
local KEEP = os.getenv("HOME") .. "/.local/state/offhours/keep.json"

local clock = hs.timer.secondsSinceEpoch

local function log(evt, d)
  d = d or {}
  d.ts, d.evt, d.idle = os.date("!%Y-%m-%dT%H:%M:%SZ"), evt, math.floor(hs.host.idleTime())
  local f = io.open(LOGS .. os.date("%Y-%m-%d") .. ".jsonl", "a")
  if not f then return end
  f:write(hs.json.encode(d), "\n")
  f:close()
end

-- Where the evening stands (waiting, up or off), for resume() after a reload.
local function remember(is, path, due)
  _G.offhoursIs = is
  hs.json.write({ is = is, path = path, due = due, date = os.date("%Y-%m-%d") }, STATE, false, true)
end

-- Until 23:00, note every 5 minutes what the cover is doing, how long since EJ touched anything
-- and which app is in front. This goes on after "off": that's how we see whether it worked.
local function beat()
  if _G.offhoursBeat then return end
  _G.offhoursBeat = hs.timer.doEvery(BEAT, function()
    if tonumber(os.date("%H")) >= LAST_HOUR then
      _G.offhoursBeat:stop()
      _G.offhoursBeat = nil
      return
    end
    local app = hs.application.frontmostApplication()
    log("beat", { cover = _G.offhoursIs, app = app and app:name() })
  end)
end

local function delete()
  for _, c in ipairs(_G.offhoursCov or {}) do c:delete() end
  _G.offhoursCov = nil
end

-- Only one thing is ever pending. Starting another makes late answers from the old one count for nothing.
local function pending()
  _G.offhoursGen = (_G.offhoursGen or 0) + 1
  if _G.offhoursTimer then _G.offhoursTimer:stop() end
  _G.offhoursTimer = nil
  return _G.offhoursGen
end

local function after(seconds, fn)
  if _G.offhoursTimer then _G.offhoursTimer:stop() end
  _G.offhoursTimer = hs.timer.doAfter(seconds, fn)
end

-- Run bin/offhours without holding Hammerspoon up; fn gets the output, or nil if it failed.
local function cli(args, fn)
  local gen = _G.offhoursGen
  _G.offhoursTask = hs.task.new(CLI, function(code, out)
    if gen ~= _G.offhoursGen or not fn then return end
    if code ~= 0 then out = nil end
    fn(out)
  end, args)
  _G.offhoursTask:start()
end

-- Down for the night.
function M.off(why)
  if _G.offhoursIs ~= "off" then log("off", { why = why or "command" }) end
  pending()
  delete()
  remember("off")
  if _G.offhoursStop then _G.offhoursStop:stop() end
  _G.offhoursStop = nil
  return "off for tonight"
end

local function text(t, size, color, font, x, y, w, h)
  return { type = "text", text = t, textSize = size, textColor = color, textFont = font or FONT,
    frame = { x = x, y = y, w = w, h = h } }
end

local function put(c)
  _G.offhoursCov = _G.offhoursCov or {}
  table.insert(_G.offhoursCov, c)
end

-- Show a line big on every cover in place of what was there.
local function speak(line)
  local keep = {}
  for _, c in ipairs(_G.offhoursCov or {}) do
    if c.replaceElements then
      local f = c:frame()
      local size = math.floor(math.min(f.w, f.h) * 0.06)
      c:replaceElements({ type = "rectangle", action = "fill", fillColor = { white = 0 } },
        text(line, size, { white = 1 }, BOLD, f.w * 0.08, f.h * 0.38, f.w * 0.84, size * 6))
      keep[#keep + 1] = c
    else
      c:delete()
    end
  end
  _G.offhoursCov = keep
end

-- EJ said something. Ask bin/offhours what that's worth, answer, then lift or stay.
function M.say(words, how)
  if not words:find("%S") then return end
  local asked, coverFor = clock(), nil
  if _G.offhoursShown then coverFor = math.floor(asked - _G.offhoursShown) end
  pending()
  speak("…")
  cli({ "say", words }, function(out)
    local a = out and hs.json.decode(out) or { reply = "Okay, 10 minutes.", minutes = 10, kind = "break", by = "failed" }
    log("say", { words = words, how = how or "typed", reply = a.reply, minutes = a.minutes, kind = a.kind, by = a.by,
      asks = a.asks, took = math.floor((clock() - asked) * 10) / 10, coverFor = coverFor })
    speak(a.reply)
    after(3, function()
      if a.kind == "off" then
        M.off("said so")
      elseif a.minutes > 0 then
        M.wait(a.minutes, _G.offhoursPath)
      else
        M.show(_G.offhoursPath, 0)
      end
    end)
  end)
end

local PAGE = [[<!doctype html><meta charset="utf-8"><style>
html,body{margin:0;height:100%%;background:#000;overflow:hidden}
input{width:100%%;height:100%%;box-sizing:border-box;background:#000;color:#fff;border:0;border-bottom:1px solid #555;
outline:0;padding:0;font:%dpx -apple-system,sans-serif;caret-color:#fff}
input:focus{border-color:#fff}input::placeholder{color:#777}</style>
<input maxlength="300" autocomplete="off" spellcheck="false" placeholder="what are you up to?">
<script>const i=document.querySelector("input");i.addEventListener("keydown",e=>{
if(e.key==="Enter"&&i.value.trim())webkit.messageHandlers.offhours.postMessage(i.value)})</script>]]

-- The line to type into. It takes the keyboard only when clicked.
local function ask(f, y)
  local size = math.floor(math.min(f.w, f.h) * 0.026)
  local uc = hs.webview.usercontent.new("offhours")
  uc:setCallback(function(msg) M.say(tostring(msg.body)) end)
  local v = hs.webview.new({ x = f.x + f.w * 0.08, y = f.y + y, w = math.min(f.w * 0.84, 1100), h = size * 2.2 },
    { developerExtrasEnabled = false }, uc)
  v:windowStyle({ "borderless", "nonactivating" }):allowTextEntry(true)
  v:level(hs.canvas.windowLevels.screenSaver + 1)
  v:behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
  v:html(PAGE:format(size))
  v:show()
  put(v)
end

-- The page in KEEP, above the cover and above where the Dell's list starts. Clicks don't take the keyboard.
local function keep(f)
  local k = hs.fs.attributes(KEEP) and hs.json.read(KEEP)
  if not k or not k.url or (k["until"] and clock() > k["until"]) then return end
  local v = hs.webview.new({ x = f.x, y = f.y, w = f.w, h = math.floor(f.h * 0.115) }, { developerExtrasEnabled = false })
  v:windowStyle({ "borderless", "nonactivating" })
  v:level(hs.canvas.windowLevels.screenSaver + 1)
  v:behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
  v:url(k.url)
  v:show()
  put(v)
  return v
end
M.keep = keep

local function cover(screen, build)
  local f = screen:fullFrame()
  local c = hs.canvas.new(f)
  c:level(hs.canvas.windowLevels.screenSaver)
  c:behavior({ "canJoinAllSpaces", "stationary" })
  local els = { { type = "rectangle", action = "fill", fillColor = { white = 0 }, trackMouseDown = true } }
  for _, e in ipairs(build(f.w, f.h)) do els[#els + 1] = e end
  c:appendElements(els)
  c:mouseCallback(function(_, msg)
    if msg ~= "mouseDown" then return end
    local now = clock()
    local double = _G.offhoursClick and now - _G.offhoursClick < 0.5
    _G.offhoursClick = now
    if double then
      _G.offhoursClick = nil
      M.say("10 minutes", "double-click")
    end
  end)
  c:show()
  put(c)
  ask(f, f.h * 0.8)
end

-- iMac: the one thing, huge.
local function imac(p)
  return function(w, h)
    local pad, big = math.floor(w * 0.08), math.floor(math.min(w, h) * 0.15)
    local mid, small = math.floor(big * 0.3), math.floor(big * 0.16)
    local y = math.floor(h * 0.24)
    -- just under the line to type into, which ask() puts at 0.8
    local under = math.floor(h * 0.8 + math.min(w, h) * 0.026 * 2.2 + small * 0.6)
    return {
      text(p.practice or "", math.floor(small * 0.8), DIM, FONT, pad, under, w - 2 * pad, small * 1.4),
      text("LAST CALLSCREEN", small, DIM, FONT, pad, y - small * 2.4, w - 2 * pad, small * 1.6),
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
    _G.offhoursKey = hs.hotkey.bind({ "ctrl", "alt", "cmd" }, "o", function() dofile(SELF).off("hotkey") end)
  end
  if _G.offhoursStop then _G.offhoursStop:stop() end
  local t = os.date("*t")
  local secs = (LAST_HOUR - t.hour) * 3600 - t.min * 60 - t.sec
  if secs < 60 then secs = 60 end
  _G.offhoursStop = hs.timer.doAfter(secs, function() dofile(SELF).off("23:00") end)
  beat()
end

-- waited: seconds between when the cover was due and when it came, nil if shown by hand
function M.show(path, waited)
  pending()
  delete()
  failsafes()
  _G.offhoursPath = path
  local p = hs.json.read(path)
  if not p then return "no pick at " .. path end
  local shown = 0
  for _, s in ipairs(hs.screen.allScreens()) do
    local f = s:fullFrame()
    if f.h > f.w then
      cover(s, dell(p))
      keep(f)
    else
      cover(s, imac(p))
    end
    shown = shown + 1
  end
  _G.offhoursShown = clock()
  remember("up", path)
  log("up", { headline = p.headline, waited = waited })
  -- apps opened with `open -g` take a few seconds to make their windows
  hs.timer.doAfter(6, function() M.arrange() end)
  return shown .. " screens: " .. p.headline
end

-- A minute's notice, top right of the iMac. It never takes a click or the keyboard.
local function notice()
  local f = hs.screen.primaryScreen():frame()
  local c = hs.canvas.new({ x = f.x + f.w - 440, y = f.y + 24, w = 416, h = 64 })
  c:level(hs.canvas.windowLevels.floating)
  c:behavior({ "canJoinAllSpaces", "stationary" })
  c:appendElements({ { type = "rectangle", action = "fill", fillColor = { white = 0 } },
    text("Last call. One minute.", 24, { white = 1 }, FONT, 20, 16, 390, 36) })
  c:show()
  put(c)
end

-- Bring the cover up in this many minutes, or as soon after as it's polite.
function M.wait(minutes, path)
  pending()
  delete()
  if tonumber(os.date("%H")) >= LAST_HOUR then return M.off("23:00") end
  failsafes()
  _G.offhoursPath = path
  local due, onAir, why, check = clock() + minutes * 60, nil, "", nil
  remember("waiting", path, due)
  log("waiting", { minutes = math.floor(minutes) })

  local function up()
    local first = _G.offhoursUp ~= os.date("%Y-%m-%d")
    _G.offhoursUp = os.date("%Y-%m-%d")
    M.show(path, math.floor(clock() - due))
    if first then cli({ "up" }) end
  end

  -- fn runs only when nothing is on air; otherwise look again in a minute
  local function ifQuiet(fn)
    cli({ "busy" }, function(out)
      local now = (out or "check failed"):match("^%s*(.-)%s*$")
      if now ~= "" then onAir = clock() end
      if now ~= why then log("on air", { what = now, before = why }) end
      why = now
      if clock() < due or (onAir and clock() - onAir < AFTER_AIR) then
        delete()
        after(60, check)
        return
      end
      fn()
    end)
  end

  local function pause(since)
    local need = PAUSE
    if clock() - since > PATIENCE then need = 2 end
    if hs.host.idleTime() >= need then return ifQuiet(up) end
    after(1, function() pause(since) end)
  end

  check = function()
    ifQuiet(function()
      notice()
      log("notice")
      after(60, function() pause(clock()) end)
    end)
  end

  -- start looking 10 minutes early, to know about a recording that has only just ended
  after(math.max(0.1, minutes * 60 - AFTER_AIR), check)
  return "back in " .. minutes .. " minutes, or when you're done recording"
end

-- After a Hammerspoon reload: carry on with tonight, if there is one.
function M.resume()
  local t = hs.json.read(STATE)
  if not t or t.date ~= os.date("%Y-%m-%d") or tonumber(os.date("%H")) >= LAST_HOUR then return "nothing to resume" end
  _G.offhoursIs = t.is
  log("reload", { cover = t.is })
  if t.is == "off" then
    beat()
  elseif t.is == "up" then
    M.show(t.path)
  else
    M.wait(math.max(0, (t.due - clock()) / 60), t.path)
  end
  return "resumed: " .. t.is
end

return M
