-- clicker.lua : the Flipper Zero as a wireless show clicker for the SCENES strip (scenedeck.lua).
--   Up/Down = highlight a scene on the strip · OK = cut to it · hold OK = save the last 60 s
--   Right = next cue · Left = home scene
-- The Flipper app sends six chords nobody types (obs_state.h in ~/lab/2026-12-27-flipper-obs).
-- This file only presses what is already on the strip: every cut is that tile's own press, the clip
-- is scenedeck's function. It never starts or stops a stream, a recording or the replay buffer.
-- The first Up/Down puts a dashed line on the scene that is on air, and OK does nothing yet. The
-- next one moves to a solid line: that is the scene OK cuts to. The line goes away after 5 s.
-- Cues are the "cues" list in rundown.json: each is a cut to its scene, and "hold" = go to the next
-- one after that many seconds if that scene is still on air. The place in the list survives a
-- reload, and starts over on a new day or when Starting Soon comes on air.
-- Console: clicker.press("next")
local M = {}
M.HOME = "Screen · Left"
M.START = "Show · Starting Soon"
M.RUNDOWN = os.getenv("HOME") .. "/code/stream-overlays/show/rundown.json"
M.MODS = { "ctrl", "alt", "cmd", "shift" }
-- not 1-6: Karabiner's window mode uses 1-4, and OBS has ctrl+alt+1, 2, 3 and 5 on scenes
M.KEYS = { up = "-", down = "=", take = ";", next = "'", home = "9", clip = "6" }
-- a second press of the same button within this many seconds is an accident
M.QUIET = { up = 0.08, down = 0.08, take = 0.4, next = 1, home = 0.4, clip = 1 }
local last = {}
local held      -- { scene, seen, timer } while a cue with a hold is up
local onAir     -- the scene sceneChanged last heard about

-- Runs in the strip's page, in its own scope. The outline is the pick, so OK can only take what is lit.
local PAGE = [[
  const t = [...deck.children].filter(b => b.dataset.n);   // the scenes, not NEXT or the clock
  function picked(){
    if (Date.now() > (window.pickUntil || 0)) return -1;
    return t.findIndex(b => b.dataset.pick);
  }
  function unpick(){
    for (const b of t) { delete b.dataset.pick; b.style.outline = ""; }
  }
  function pick(step){
    if (!t.length) return;
    let i = picked(), kind = "take", line = "solid";
    if (i < 0) { i = Math.max(0, t.findIndex(b => b.dataset.n === live)); kind = "look"; line = "dashed"; }
    else i = (i + step + t.length) % t.length;
    unpick();
    t[i].dataset.pick = kind;
    t[i].style.outline = "4px " + line + " #fff";
    t[i].style.outlineOffset = "-4px";
    window.pickUntil = Date.now() + 5000;
    setTimeout(() => { if (picked() < 0) unpick(); }, 5050);
  }
  function press(b){ if (b) b.dispatchEvent(new Event("pointerdown")); }
  function take(){
    const b = t[picked()];
    const ready = b && b.dataset.pick === "take";
    unpick();
    if (ready) press(b);
  }
  function cut(name){
    unpick();
    const b = t.find(b => b.dataset.n === name);
    if (!b) return setNext("no scene " + name);   // say so where EJ is looking
    press(b);
  }
]]

local function log(what) hs.printf("[clicker] %s", what) end

-- the strip, only while its websocket to OBS is open
local function deck()
  local d = _G.scenedeck
  if type(d) ~= "table" then return nil end
  local _, _, status = d.state()
  if status ~= "open" then return nil end
  return d
end

local function page(d, call) d.js("(() => {" .. PAGE .. call .. "})()") end

local function quoted(text) return hs.json.encode({ text }):sub(2, -2) end

local function cut(d, scene) page(d, "cut(" .. quoted(scene) .. ")") end

-- how many of today's cues have gone out
local function place()
  local p = hs.settings.get("showCue")
  if p and p.day == os.date("%F") then return p.n end
  return 0
end

-- the next cue; read fresh, so an edit to the rundown counts at once
local function upcoming()
  local r = hs.json.read(M.RUNDOWN)
  if not r or not r.cues then return nil end
  return r.cues[place() + 1]
end

-- put the next cue's name on the strip's NEXT button
local function label(d)
  local cue, name = upcoming(), "no more cues"
  if not hs.json.read(M.RUNDOWN) then name = "rundown broken" end
  if cue then name = cue.name end
  d.js("if (window.setNext) setNext(" .. quoted(name) .. ")")
end

local function setPlace(d, n)
  hs.settings.set("showCue", { day = os.date("%F"), n = n })
  label(d)
end

local function letGo()
  if held then held.timer:stop() end
  held = nil
end

-- the next cue, for the Flipper, the NEXT button and a hold that ran out
local function nextCue(d)
  local _, live = d.state()
  if held and held.scene == live then return log("next ignored, a cue is playing") end
  letGo()
  local cue = upcoming()
  if not cue then return log("no next cue") end
  if cue.hold then   -- set before the cut, so cutting away is always noticed
    held = { scene = cue.scene }
    local function up()
      local now = deck()
      if not now then held.timer = hs.timer.doAfter(1, up) return end   -- OBS is away: ask again
      held = nil
      local _, scene = now.state()
      if scene == cue.scene then nextCue(now) end
    end
    held.timer = hs.timer.doAfter(cue.hold, up)
  end
  setPlace(d, place() + 1)
  cut(d, cue.scene)
end

-- cue number n right now, for the timed run in show/cold-open.md. The clock ends its holds, so no timer
-- here. With OBS away the cut is dropped, never played late.
function M.cue(n)
  local d, r = deck(), hs.json.read(M.RUNDOWN)
  if not d then return "dropped, OBS isn't connected" end
  if not r or not r.cues or not r.cues[n] then return "no cue " .. n end
  -- this is called through `hs -c`, and page scripts run from inside that have killed Hammerspoon: do it after
  M.soon = hs.timer.doAfter(0.01, function()
    letGo()
    setPlace(d, n)
    cut(d, r.cues[n].scene)
  end)
  return r.cues[n].name
end

-- between the first cue and off air on show day: an OBS restart must not start the list over
local function midShow()
  local r, now = hs.json.read(M.RUNDOWN), os.date("%T")
  return r and r.cues and r.off and os.date("%A") == r.day and now > r.cues[1].at and now < r.off
end

-- scenedeck calls this whenever it hears which scene is on air
function M.sceneChanged(live)
  local arrived = live ~= onAir
  onAir = live
  if held and held.scene == live then held.seen = true end
  if held and held.seen and held.scene ~= live then letGo() end   -- somebody cut away: stay there
  local d = deck()
  if not d then return end
  if live == M.START and arrived and not midShow() then return setPlace(d, 0) end
  label(d)
end

local DO = { next = nextCue }
function DO.up(d) page(d, "pick(-1)") end
function DO.down(d) page(d, "pick(1)") end
function DO.take(d) page(d, "take()") end
function DO.home(d)
  letGo()
  cut(d, M.HOME)
end
function DO.clip(d)
  if not d.clip then return log("scenedeck has no clip() yet") end
  d.clip()
end

function M.press(what)
  local now = hs.timer.secondsSinceEpoch()
  local gap = now - (last[what] or 0)
  last[what] = now
  if gap < M.QUIET[what] then return end
  local d = deck()
  if not d then return log(what .. " ignored, OBS isn't connected") end
  log(what)
  DO[what](d)
end

-- no repeat function: holding a chord down counts as one press
M.hotkeys = {}
for what, key in pairs(M.KEYS) do
  M.hotkeys[what] = hs.hotkey.bind(M.MODS, key, function() M.press(what) end)
end

_G.clicker = M
return M
