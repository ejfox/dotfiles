-- hue-key: every keypress → spatial color burst in the house lights
-- Sends UDP JSON to the hue-stream daemon on localhost:9999.

require("hs.ipc")  -- enables `hs -c "..."` CLI for debugging
_G.computah_audio = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/computah-audio.lua"))  -- menu bar PC-audio control (guarded)
_G.studio_lock = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/studio.lua"))  -- `studio` recording window keeps its size (guarded)
_G.obs_lights = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/obs-lights.lua"))  -- OBS launch/quit -> Office on-air lights (guarded)
_G.vclip = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/vclip.lua"))  -- floating CLIP button: vertical backtrack save (guarded)
_G.scenedeck = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/scenedeck.lua"))  -- floating OBS scene switcher (guarded)
_G.clicker = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/clicker.lua"))  -- Flipper show clicker (guarded)
_G.tp7_unpublish = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/tp7-unpublish.lua"))  -- ✕ remove links for jams on music.tools (guarded)
_G.trainbar = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/trainbar.lua"))  -- Metro-North strip atop the Dell (guarded)
_G.mxwheel = select(2, pcall(dofile, os.getenv("HOME") .. "/.dotfiles/hammerspoon/mxwheel.lua"))  -- MX Master thumb wheel flips tmux windows in Ghostty, stepped (guarded)
pcall(function() dofile(os.getenv("HOME") .. "/.dotfiles/hammerspoon/offhours.lua").resume() end)  -- pick tonight's 5 pm cover back up after a reload (guarded)

-- ── Config ──────────────────────────────────────────────────────────────
local STREAK_GAP = 0.8       -- seconds of silence that resets streak
local STREAK_SPAN = 2400     -- keys to traverse hue journey start → end
local PULSE_DURATION = 0.65  -- per-key fade time (longer release)
local PULSE_RADIUS = 0.5     -- spatial falloff — smaller = less light-bleed into adjacent rooms
local CONFIG_FILE = os.getenv("HOME") .. "/.config/hue-key/config.json"

-- HCL journey: Lab/LCH is perceptually uniform, so equal streak steps feel equal.
-- Fixed L (luminance) and C (chroma) keep saturation/brightness constant;
-- only hue rotates, avoiding the RGB "muddy midpoint" problem.
local HCL_L = 28             -- luminance (0-100). Lower = darker / more saturated feel
local HCL_C = 95             -- chroma (0-~100). Higher = more vivid (clamps to gamut edge)
local HCL_H_START = 15       -- starting hue in degrees (deep red)
local HCL_H_END = 285        -- ending hue in degrees (deep indigo)

local udp = hs.socket.udp.new()

-- ── Physical keyboard layout ────────────────────────────────────────────
local rows = {
  { 53, 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 51 },
  { 50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24 },
  { 48, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42 },
  { 57, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 36 },
  { 56, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 60 },
  { 59, 58, 55, 49, 54, 61, 63, 123, 125, 126, 124 },
}

local keyPos = {}
for r = 1, #rows do
  local row = rows[r]
  local y = 1 - (r - 1) * (2 / (#rows - 1))
  for c = 1, #row do
    local x = (#row > 1) and ((c - 1) / (#row - 1) * 2 - 1) or 0
    keyPos[row[c]] = { x, y }
  end
end

-- ── HCL (Lab polar) → sRGB ──────────────────────────────────────────────
-- Perceptually uniform color space — equal hue steps look equal to the eye.
local function hcl2rgb(h_deg, c, l)
  local hrad = h_deg * math.pi / 180
  local a = c * math.cos(hrad)
  local b_star = c * math.sin(hrad)
  -- LCH → Lab (already done via a, b_star above) → XYZ (D65 illuminant)
  local function f_inv(t)
    return t > 6/29 and t^3 or 3 * (6/29)^2 * (t - 4/29)
  end
  local fy = (l + 16) / 116
  local X = 0.95047 * f_inv(fy + a / 500)
  local Y = f_inv(fy)
  local Z = 1.08883 * f_inv(fy - b_star / 200)
  -- XYZ → linear sRGB
  local r =  3.2406 * X - 1.5372 * Y - 0.4986 * Z
  local g = -0.9689 * X + 1.8758 * Y + 0.0415 * Z
  local bl = 0.0557 * X - 0.2040 * Y + 1.0570 * Z
  -- Gamma correct (linear → sRGB) and clamp
  local function gamma(v)
    if v <= 0 then return 0 end
    if v <= 0.0031308 then return 12.92 * v end
    return 1.055 * v^(1/2.4) - 0.055
  end
  local function clamp(v) return math.max(0, math.min(1, v)) end
  return clamp(gamma(r)), clamp(gamma(g)), clamp(gamma(bl))
end

-- ── Config watcher (informational — daemon owns routing/echo logic) ────
-- Edit ~/.config/hue-key/config.json to change mode, targets, and echo layers.
if hueConfigWatcher then hueConfigWatcher:stop() end
hueConfigWatcher = hs.pathwatcher.new(CONFIG_FILE, function()
  local f = io.open(CONFIG_FILE, "r")
  if not f then return end
  local ok, cfg = pcall(hs.json.decode, f:read("*a"))
  f:close()
  if ok and cfg then
    local mode = cfg.mode or "uniform"
    local echo = cfg.echo and cfg.echo.enabled
    hs.alert.show("hue-key: " .. mode .. (echo and " + echo" or ""), 1.5)
  end
end):start()

local function sendPulse(x, y, r, g, b, dur, radius)
  local msg = string.format(
    '{"type":"pulse","position":[%.3f,%.3f,0],"color":[%.3f,%.3f,%.3f],"duration":%.2f,"radius":%.2f}',
    x, y, r, g, b, dur, radius
  )
  udp:send(msg, "127.0.0.1", 9999)
end

-- ── Streak state ────────────────────────────────────────────────────────
local lastKeyTime = 0
local streak = 0

-- ── Event tap ───────────────────────────────────────────────────────────
-- Explicitly kill any previous tap from an earlier reload before making a new one.
if hueKeyTap then
  pcall(function() hueKeyTap:stop() end)
  hueKeyTap = nil
end
hueKeyTap = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, function(event)
  local kc = event:getKeyCode()
  local pos = keyPos[kc]
  if not pos then return false end

  local now = hs.timer.secondsSinceEpoch()
  if now - lastKeyTime < STREAK_GAP then
    streak = streak + 1
  else
    streak = 1
  end
  lastKeyTime = now

  -- Streak progresses through perceptually-uniform hue space (HCL).
  local frac = math.min(streak - 1, STREAK_SPAN) / STREAK_SPAN
  local h = HCL_H_START + frac * (HCL_H_END - HCL_H_START)
  local r, g, b = hcl2rgb(h, HCL_C, HCL_L)
  sendPulse(pos[1], pos[2], r, g, b, PULSE_DURATION, PULSE_RADIUS)
  return false
end)

-- An active event tap holds EVERY keystroke until Hammerspoon's main thread answers,
-- so a busy or blocked Hammerspoon makes typing stall ("Karabiner hangs", 2026-10-17).
-- Run the tap only while hue-key is on: `hue-keys off` creates the disabled file,
-- and this watcher stops the tap instead of checking the disk on every keypress.
local HUE_DISABLED = os.getenv("HOME") .. "/.config/hue-key/disabled"
local function syncHueKeyTap()
  local off = hs.fs.attributes(HUE_DISABLED) ~= nil
  if off and hueKeyTap:isEnabled() then hueKeyTap:stop()
  elseif not off and not hueKeyTap:isEnabled() then hueKeyTap:start() end
end
if hueDisabledWatcher then hueDisabledWatcher:stop() end
hueDisabledWatcher = hs.pathwatcher.new(os.getenv("HOME") .. "/.config/hue-key/", syncHueKeyTap):start()
syncHueKeyTap()

local count = 0
for _ in pairs(keyPos) do count = count + 1 end
hs.alert.show("hue-key loaded: " .. count .. " keys live", 3)

-- ── Window management ───────────────────────────────────────────────────────
-- Moved OUT of Hammerspoon (2026-06-27). The old hs.eventtap window-mode was
-- silently starved by macOS Secure Event Input (Safari password fields, etc.),
-- so Ctrl+Space went dead with no error and the watchdog couldn't see it.
-- Window snapping now lives in two secure-input-immune layers:
--   • Rectangle Pro  — does the actual snap   (Carbon RegisterEventHotKey)
--   • Karabiner      — Ctrl+Space leader → fires Rectangle's ⌃⌥ h/j/k/l/m, o/u
-- See ~/.dotfiles/hammerspoon/RETROSPECTIVE-window-mode.md for the full story.

-- ── Robustness: keep the hue-key eventtap alive ─────────────────────────────
-- macOS silently disables eventtaps after sleep/wake (hammerspoon #1502/#1859).
-- Re-arm on wake + a periodic health check. Only hueKeyTap uses a tap now —
-- window-mode no longer does, so it can never be starved by secure input.
local function rearmTaps()
  if hueKeyTap and not hs.fs.attributes(HUE_DISABLED) then pcall(function() hueKeyTap:stop(); hueKeyTap:start() end) end
end
if caffeineWatcher then caffeineWatcher:stop() end
caffeineWatcher = hs.caffeinate.watcher.new(function(ev)
  local W = hs.caffeinate.watcher
  if ev == W.systemDidWake or ev == W.screensDidWake or ev == W.sessionDidBecomeActive then
    rearmTaps()
  end
end):start()
if tapHealthTimer then tapHealthTimer:stop() end
-- ── Presence log (revived 2026-11-24) ────────────────────────────────────────
-- One sample a minute: {"ts","idle_s"} into ~/.local/share/usage-logs/presence/<date>.jsonl,
-- the same file + format the retired muse loop wrote (stopped 2026-11-14). Readers: the
-- NET-RUNNER wall ("since you sat down" watermark) and its embers night mode, both over the
-- PC's existing ssh to this Mac. HID idle only; no keys, no content.
local PRESENCE_DIR = os.getenv("HOME") .. "/.local/share/usage-logs/presence"
local function presenceSample()
  local idle = math.floor(hs.host.idleTime() or 0)
  os.execute(string.format("mkdir -p '%s'", PRESENCE_DIR))
  local f = io.open(string.format("%s/%s.jsonl", PRESENCE_DIR, os.date("%Y-%m-%d")), "a")
  if f then f:write(string.format('{"ts":"%s","idle_s":%d}\n', os.date("!%Y-%m-%dT%H:%M:%SZ"), idle)); f:close() end
end
presenceTimer = hs.timer.doEvery(60, function() pcall(presenceSample) end)
pcall(presenceSample)

-- embers night mode (desk-event embers asleep|morning calls these via `hs -c`): dim the
-- iMac's built-in display to the JSON's imac_brightness and put it back exactly afterwards.
-- The Dell has no DDC tool installed, so it is left alone. State: ~/.local/state/embers-imac
local EMBERS_STATE = os.getenv("HOME") .. "/.local/state/embers-imac"
function embersDim()
  local cur = hs.brightness.get()
  if cur == nil or cur < 0 then return "no built-in brightness control" end
  local target = 0
  local f = io.open(os.getenv("HOME") .. "/.dotfiles/lib/desk-flash-patterns.json")
  if f then local ok, j = pcall(hs.json.decode, f:read("*a")); f:close(); if ok and j and j.embers and j.embers.imac_brightness then target = math.floor(j.embers.imac_brightness * 100) end end
  os.execute(string.format("mkdir -p '%s'", os.getenv("HOME") .. "/.local/state"))
  local s = io.open(EMBERS_STATE, "w"); if s then s:write(tostring(cur)); s:close() end
  hs.brightness.set(target)
  return string.format("dimmed %d -> %d", cur, target)
end
function embersRestore()
  local s = io.open(EMBERS_STATE, "r"); if not s then return "no saved brightness" end
  local prev = tonumber(s:read("*a")); s:close(); os.remove(EMBERS_STATE)
  if prev then hs.brightness.set(prev) end
  return "restored " .. tostring(prev)
end

tapHealthTimer = hs.timer.doEvery(30, function()
  -- macOS can silently disable a tap; re-arm it, but only while hue-key is on
  if hueKeyTap and not hueKeyTap:isEnabled() and not hs.fs.attributes(HUE_DISABLED) then
    pcall(function() hueKeyTap:start() end)
  end
end)

-- (The stuck-⌘ modifier logger lived here: an active flagsChanged tap writing a file
-- on every modifier change. Removed 2026-10-17: the bug was Karabiner 16.1.0, fixed
-- in 16.3.0, and the tap made typing wait on Hammerspoon. Logs kept in
-- ~/.local/share/usage-logs/modifiers/.)
if modLogTap then modLogTap:stop(); modLogTap = nil end

-- ── Auto-reload config on save ──────────────────────────────────────────────
-- init.lua is symlinked from the dotfiles; watch that dir and reload on save.
if configReloader then configReloader:stop() end
configReloader = hs.pathwatcher.new(os.getenv("HOME") .. "/.dotfiles/hammerspoon/", function(paths)
  for _, p in ipairs(paths) do
    if p:sub(-4) == ".lua" then
      hs.timer.doAfter(0.25, hs.reload)  -- small debounce so the save fully lands
      return
    end
  end
end):start()

-- ── Window arrangement logging ───────────────────────────────────────────────
-- Snapshots all standard windows every 5 min (+ after every ⌥Space snap) to
-- ~/.local/share/usage-logs/windows/YYYY-MM-DD.jsonl — same convention as the
-- shell/nvim/tmux usage logs. Positions are screen FRACTIONS (0-1) so they map
-- directly onto SNAP_UNITS. Purpose: mine a week of real arranging behavior to
-- design layout presets from actual usage, not guesses.
local WINLOG_DIR = os.getenv("HOME") .. "/.local/share/usage-logs/windows/"
-- extra: optional raw JSON fields appended to the record, e.g.
-- ',"created":{"app":"Safari","id":123}' (window-habits --train uses ids to
-- follow a new window until it settles)
local function logWindowSnapshot(trigger, extra)
  local focused = hs.window.focusedWindow()
  local wins = {}
  for _, w in ipairs(hs.window.orderedWindows()) do
    local app = w:application()
    if w:isStandard() and app then
      local f, sf = w:frame(), w:screen():frame()
      wins[#wins + 1] = string.format(
        '{"app":%q,"id":%d,"x":%.3f,"y":%.3f,"w":%.3f,"h":%.3f,"screen":%q,"focused":%s}',
        app:name() or "?", w:id() or 0, (f.x - sf.x) / sf.w, (f.y - sf.y) / sf.h,
        f.w / sf.w, f.h / sf.h, w:screen():name() or "?", tostring(w == focused))
    end
  end
  local out = io.open(WINLOG_DIR .. os.date("%Y-%m-%d") .. ".jsonl", "a")
  if out then
    out:write(string.format('{"ts":"%s","trigger":%q,"windows":[%s]%s}\n',
      os.date("!%Y-%m-%dT%H:%M:%SZ"), trigger, table.concat(wins, ","), extra or ""))
    out:close()
  end
end
if winlogTimer then winlogTimer:stop() end
winlogTimer = hs.timer.doEvery(300, function() pcall(logWindowSnapshot, "periodic") end)

-- ── Window snapping (called by the Karabiner ⌥Space leader via `hs -c`) ──────
-- Karabiner captures ⌥Space + direction and shells out to:
--     /usr/local/bin/hs -c "windowSnap('top')"
-- Snaps the focused window to a half/full of its CURRENT display. If the window
-- is ALREADY sitting at that exact rect, it's thrown to the same slot on the
-- NEXT display (cycles) — so pressing top→top→top walks it across your screens.
-- Uses the Accessibility API (window moves), NOT an eventtap, so macOS Secure
-- Event Input can't starve it — that only ever affected key capture (Karabiner's job).
local SNAP_UNITS = {
  left   = { x = 0,   y = 0,   w = 0.5, h = 1   },
  right  = { x = 0.5, y = 0,   w = 0.5, h = 1   },
  top    = { x = 0,   y = 0,   w = 1,   h = 0.5 },
  bottom = { x = 0,   y = 0.5, w = 1,   h = 0.5 },
  full   = { x = 0,   y = 0,   w = 1,   h = 1   },
  -- Shift layer: quarters
  topLeft     = { x = 0,   y = 0,   w = 0.5, h = 0.5 },
  bottomLeft  = { x = 0,   y = 0.5, w = 0.5, h = 0.5 },
  topRight    = { x = 0.5, y = 0,   w = 0.5, h = 0.5 },
  bottomRight = { x = 0.5, y = 0.5, w = 0.5, h = 0.5 },
  -- Portrait thirds (gated by desk-try winmode-thirds)
  topThird        = { x = 0, y = 0,     w = 1, h = 1/3 },
  topTwoThirds    = { x = 0, y = 0,     w = 1, h = 2/3 },
  bottomThird     = { x = 0, y = 2/3,   w = 1, h = 1/3 },
  bottomTwoThirds = { x = 0, y = 1/3,   w = 1, h = 2/3 },
}

-- ⇧Space: centered float at 1/φ of the screen; again = 1/φ² (golden all the way down)
local PHI = (1 + math.sqrt(5)) / 2
for name, s in pairs({ golden = 1 / PHI, goldenSmall = 1 / (PHI * PHI) }) do
  SNAP_UNITS[name] = { x = (1 - s) / 2, y = (1 - s) / 2, w = s, h = s }
end

-- Shift+direction = quarter on that side; pressing again toggles to the other
-- quarter on the same side (⇧H: top-left ⇄ bottom-left, ⇧K: top-left ⇄ top-right).
local CYCLES = {
  leftQuarters   = { "topLeft", "bottomLeft" },
  rightQuarters  = { "topRight", "bottomRight" },
  topQuarters    = { "topLeft", "topRight" },
  bottomQuarters = { "bottomLeft", "bottomRight" },
  goldenCenter   = { "golden", "goldenSmall" },
  topThirds      = { "topThird", "topTwoThirds" },
  bottomThirds   = { "bottomThird", "bottomTwoThirds" },
}

local function snapRectFor(screen, u)
  local f = screen:frame()   -- usable area: excludes menu bar + dock
  -- minus the trainbar strip on the Dell (hammerspoon/trainbar.lua), when it's up
  if type(_G.trainbar) == "table" and _G.trainbar.inset then f = _G.trainbar.inset(screen, f) end
  return hs.geometry.rect(f.x + u.x * f.w, f.y + u.y * f.h, u.w * f.w, u.h * f.h)
end

local function snapSameRect(a, b)
  local tol = 12  -- px slop so near-misses still count as "already there"
  return math.abs(a.x - b.x) < tol and math.abs(a.y - b.y) < tol
     and math.abs(a.w - b.w) < tol and math.abs(a.h - b.h) < tol
end

local lastSnap = nil  -- single-depth undo: frame before the most recent snap

local function cyclePosition(win, screen, cycle)
  for i, name in ipairs(cycle) do
    if snapSameRect(win:frame(), snapRectFor(screen, SNAP_UNITS[name])) then return i end
  end
end

-- The floating cheatsheet panel (see Cheatsheet section below) belongs to
-- Hammerspoon itself, so hs.window.focusedWindow() won't return it. When the
-- panel is visible and Hammerspoon is frontmost (i.e. you clicked the panel),
-- treat it as the snap target so ⌥Space keys move/resize/throw it like any
-- other window. cheatsheetView is a global defined further down — resolved at
-- call time, so the forward reference is fine.
local function snapTarget()
  if cheatsheetView and cheatsheetView:isVisible()
      and hs.application.frontmostApplication():bundleID() == "org.hammerspoon.Hammerspoon" then
    local w = cheatsheetView:hswindow()
    if w then return w end
  end
  return hs.window.focusedWindow()
end

function windowSnap(dir)  -- global on purpose: reachable via `hs -c`
  local cycle = CYCLES[dir]
  local u = SNAP_UNITS[dir]
  if not cycle and not u then return end
  local win = snapTarget()
  if not win then return end
  local screen = win:screen()
  local target
  if cycle then
    local i = cyclePosition(win, screen, cycle)
    local nextName = i and cycle[i % #cycle + 1] or cycle[1]
    target = snapRectFor(screen, SNAP_UNITS[nextName])
  else
    target = snapRectFor(screen, u)
    if snapSameRect(win:frame(), target) then
      local nxt = screen:next()                     -- cycles; == screen if only one display
      if nxt and nxt:id() ~= screen:id() then
        target = snapRectFor(nxt, u)                -- escalate: same slot, next display
      end
    end
  end
  lastSnap = { id = win:id(), frame = win:frame() }
  win:setFrame(target, 0)                           -- 0 = no animation, instant snap
  hs.timer.doAfter(0.3, function() pcall(logWindowSnapshot, "snap") end)
end

function windowSnapUndo()  -- global: reachable via `hs -c`; ⌥Space u
  local win = snapTarget()
  if win and lastSnap and lastSnap.id == win:id() then
    win:setFrame(lastSnap.frame, 0)
    lastSnap = nil
  end
end

local DESK_TRY_DIR = os.getenv("HOME") .. "/.config/desk-try"
local function deskTryOn(slug)
  return hs.fs.attributes(DESK_TRY_DIR .. "/" .. slug) ~= nil
end

local function windowThrowOtherScreen()
  local win = snapTarget()
  if not win then return end
  local screen = win:screen()
  local nxt = screen:next()
  if not nxt or nxt:id() == screen:id() then return end
  local f, sf = win:frame(), screen:frame()
  local u = {
    x = (f.x - sf.x) / sf.w,
    y = (f.y - sf.y) / sf.h,
    w = f.w / sf.w,
    h = f.h / sf.h,
  }
  lastSnap = { id = win:id(), frame = f }
  win:setFrame(snapRectFor(nxt, u), 0)
  hs.timer.doAfter(0.3, function() pcall(logWindowSnapshot, "snap") end)
end

-- Rectangle Pro owns edge stashing (hover-reveal tabs); we only trigger it by URL
local STASH_ACTIONS = { stashRight = "stash-right", toggleStashed = "toggle-stashed" }

-- Stash toward the edge with no neighbouring screen. The Dell sits east of the
-- iMac, so a plain stash-right from the iMac just parks the window on the Dell.
-- Karabiner still sends "stashRight"; it means "stash to the outer edge".
local function stashActionFor(dir)
  if dir ~= "stashRight" then return STASH_ACTIONS[dir] end
  local win = snapTarget()
  local s = (win and win:screen()) or hs.screen.mainScreen()
  if not s:toEast() then return "stash-right" end
  if not s:toWest() then return "stash-left" end
  return "stash-down"
end

function windowSnapTry(slug, dir)  -- global: called by Karabiner opt-in winmode keys
  if not deskTryOn(slug) then
    hs.alert.show("desk-try: " .. slug .. " is off", 1)
    return
  end
  if STASH_ACTIONS[dir] then
    hs.task.new("/usr/bin/open",
      nil, { "-g", "rectangle-pro://execute-action?name=" .. stashActionFor(dir) }):start()
  elseif dir == "otherScreen" then
    windowThrowOtherScreen()
  else
    windowSnap(dir)
  end
end

-- ── Autoplace: newborn windows snap to their data-proven home slot ───────────
-- Added 2026-07-15. Mined from a week of window logs (~/.local/share/usage-logs/
-- windows/): a few apps get manually snapped to the same slot nearly every time
-- a window appears — Safari→left-half was the single most common manual snap.
-- This catches NEWLY CREATED windows of whitelisted apps and snaps them there.
--
-- What it will NEVER do: move an existing window, touch float-class apps
-- (Messages, 1Password — deliberately absent
-- from the table), or move a window already sitting at its home slot (so
-- macOS frame-restoration wins when it's already right).
--
-- ★★ TO DISABLE (if you forgot this exists: yes, Claude added it 2026-07-15) ★★
--   1. Instant, survives reloads:   touch ~/.config/autoplace-disabled
--      (re-enable:                  rm ~/.config/autoplace-disabled)
--   2. This session only:           /usr/local/bin/hs -c "autoplaceFilter:pause()"
--   3. Forever: delete this whole section (down to the next ── rule).
--
-- UNDO a bad placement: ⌥Space u — autoplace sets lastSnap like a manual snap.
-- AUDIT: each placement logs trigger:"autoplace" to the windows JSONL and
-- flashes a 1s alert. To grade it later: autoplace entries followed by a
-- hand-move within ~1 min were wrong guesses → prune that app from the table.
local AUTOPLACE_DISABLE_FILE = os.getenv("HOME") .. "/.config/autoplace-disabled"
local AUTOPLACE_MIN_W, AUTOPLACE_MIN_H = 500, 300 -- px; skips dialog/panel-sized windows

local AUTOPLACE_HOMES = {
  -- app              screen (name substring)  slot (SNAP_UNITS)  evidence, Jul 2026 logs
  -- Safari fills slots in order (2026-11-05): 1st window iMac left, 2nd
  -- iMac right, 3rd Dell top, 4th Dell bottom. Each new window takes the first
  -- slot no other (non-full-screen) window covers; past that, macOS placement stands.
  ["Safari"]        = { sequence = {
                          { screen = "Retina", slot = "left",   label = "iMac left" },   -- #1 manual snap
                          { screen = "Retina", slot = "right",  label = "iMac right" },
                          { screen = "DELL",   slot = "top",    label = "Dell top" },
                          { screen = "DELL",   slot = "bottom", label = "Dell bottom" },
                        } },
  ["Mail"]          = { screen = "Retina", slot = "right", label = "right-half" },     -- 93% of observations
  ["Spotify"]       = { screen = "DELL",   slot = "top",   label = "Dell top-half" },  -- 100% of observations
  -- 2026-11-05, mined from 1,052 manual snaps (Jul-Nov): "fill the free half"
  -- explains 68% of half-snaps. Ghostty (full vs right is a real choice) and
  -- Obsidian (the booth script places it) are left out on purpose.
  ["Google Chrome"] = { sequence = {                                              -- top-only was 8% wrong
                          { screen = "DELL", slot = "top",    label = "Dell top" },
                          { screen = "DELL", slot = "bottom", label = "Dell bottom" },
                        } },
  ["Discord"]       = { sequence = {
                          { screen = "DELL", slot = "top",    label = "Dell top" },
                          { screen = "DELL", slot = "bottom", label = "Dell bottom" },
                        } },
  -- Fantastical | Things share a Dell half as two quarters, top row if free
  -- else bottom (2026-11-05: 25/25 split, top or bottom)
  ["Fantastical"]   = { sequence = {
                          { screen = "DELL", slot = "topLeft",    label = "Dell top-left quarter" },
                          { screen = "DELL", slot = "bottomLeft", label = "Dell bottom-left quarter" },
                        } },
  ["Things"]        = { sequence = {
                          { screen = "DELL", slot = "topRight",    label = "Dell top-right quarter" },
                          { screen = "DELL", slot = "bottomRight", label = "Dell bottom-right quarter" },
                        } },
  ["Claude"]        = { sequence = {                                              -- 6/6 half-snaps
                          { screen = "Retina", slot = "left",  label = "iMac left" },
                          { screen = "Retina", slot = "right", label = "iMac right" },
                        } },
}

local function autoplaceScreen(pattern)
  for _, s in ipairs(hs.screen.allScreens()) do
    if (s:name() or ""):find(pattern, 1, true) then return s end
  end
end

-- Fraction of rect b covered by rect a
local function coverage(a, b)
  local w = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
  local h = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
  if w <= 0 or h <= 0 then return 0 end
  return (w * h) / (b.w * b.h)
end

-- First slot in a sequence that no other visible window (any app) covers by
-- half or more. Full-screen windows don't count as occupying anything: EJ
-- often snaps Safari over a full-screen Ghostty. Unplugged screens are
-- skipped. nil = all taken.
-- Front-to-back occlusion check: a window buried behind an opaque frontmost
-- window (e.g., Mail/Obsidian behind a full-screen Ghostty) does not occupy a slot.
local function nextFreeSlot(win, sequence)
  local frontByScreen = {}
  local others = {}
  for _, w in ipairs(hs.window.orderedWindows()) do
    if w:id() ~= win:id() and w:isStandard() then
      local f, s = w:frame(), w:screen()
      if s then
        local sid = s:id()
        local front = frontByScreen[sid]
        if not front then
          front = {}
          frontByScreen[sid] = front
        end
        local occluded = false
        for _, ff in ipairs(front) do
          if coverage(ff, f) >= 0.9 then
            occluded = true
            break
          end
        end
        if not occluded then
          table.insert(front, f)
          if coverage(f, s:frame()) < 0.9 then
            table.insert(others, f)
          end
        end
      end
    end
  end
  for _, slot in ipairs(sequence) do
    local screen = autoplaceScreen(slot.screen)
    if screen then
      local target = snapRectFor(screen, SNAP_UNITS[slot.slot])
      local taken = false
      for _, f in ipairs(others) do
        if coverage(f, target) >= 0.5 then taken = true end
      end
      if not taken then return slot end
    end
  end
end

-- Opt-in experiment (desk-try on autoplace-homes-v2): wins over learnedRules()
-- for listed apps so nightly retrains do not muddy a 7-day A/B test.
local AUTOPLACE_HOMES_V2 = {
  ["Discord"]     = { disabled = true },
  ["Fantastical"] = { sequence = {
                      { screen = "DELL", slot = "bottom", label = "Dell bottom (v2)" },
                    } },
  ["Things"]      = { sequence = {
                      { screen = "DELL", slot = "topLeft",  label = "Dell top-left quarter (v2)" },
                      { screen = "DELL", slot = "topRight", label = "Dell top-right quarter (v2)" },
                    } },
}

-- Nightly-learned rules (window-habits --train → this file) override the
-- table above: {"apps": {"Discord": {"sequence": [...]}, "Mail": {"disabled": true}}}.
-- Re-read only when the file's mtime changes.
local LEARNED_FILE = os.getenv("HOME") .. "/.config/autoplace-learned.json"
local learnedCache, learnedMtime = {}, nil
local function learnedRules()
  local attr = hs.fs.attributes(LEARNED_FILE)
  if not attr then return {} end
  if attr.modification ~= learnedMtime then
    learnedCache = hs.json.read(LEARNED_FILE) or {}
    learnedMtime = attr.modification
  end
  return learnedCache.apps or {}
end

-- Read-only check: where would a NEW window of this app land right now?
--   hs -c 'return autoplacePreview("Safari")'
function autoplacePreview(appName)
  local home = AUTOPLACE_HOMES[appName]
  local learned = learnedRules()[appName]
  if deskTryOn("autoplace-homes-v2") and AUTOPLACE_HOMES_V2[appName] then
    home = AUTOPLACE_HOMES_V2[appName]
    if home.disabled then return "disabled by desk-try autoplace-homes-v2" end
  else
    if learned and learned.disabled then return "disabled by trainer" end
    if learned and learned.sequence then home = { sequence = learned.sequence } end
  end
  if not home or not home.sequence then return "n/a" end
  local ghost = { id = function() return -1 end }
  local slot = nextFreeSlot(ghost, home.sequence)
  if not slot then return "all slots taken (macOS placement)" end
  return slot.label
end

local function autoplace(win, appName)
  local home = AUTOPLACE_HOMES[appName]
  local learned = learnedRules()[appName]
  local tag = ""
  if deskTryOn("autoplace-homes-v2") and AUTOPLACE_HOMES_V2[appName] then
    local v2 = AUTOPLACE_HOMES_V2[appName]
    if v2.disabled then return end
    home = v2
    tag = " (v2)"
  else
    if learned and learned.disabled then return end
    if learned and learned.sequence then
      home = { sequence = learned.sequence }
      tag = " (learned)"
    end
  end
  if not home then return end
  if home.sequence then
    home = nextFreeSlot(win, home.sequence)
    if not home then return end -- every slot already has a window
  end
  if hs.fs.attributes(AUTOPLACE_DISABLE_FILE) then return end
  if not win:isStandard() then return end
  -- Mail compose windows are new windows too, but they belong floating
  if appName == "Mail" and (win:title() or ""):find("New Message") then return end
  local f = win:frame()
  if f.w < AUTOPLACE_MIN_W or f.h < AUTOPLACE_MIN_H then return end
  local screen = autoplaceScreen(home.screen)
  if not screen then return end -- target display unplugged → do nothing
  local target = snapRectFor(screen, SNAP_UNITS[home.slot])
  if snapSameRect(f, target) then return end -- already home
  lastSnap = { id = win:id(), frame = f } -- ⌥Space u restores
  win:setFrame(target, 0)
  hs.alert.show("⌂ " .. appName .. " → " .. home.label .. tag .. "   (⌥Space u undoes)", 1)
  -- "placed" lets the trainer judge each rule only by its own placements
  local placed = string.format(',"placed":{"app":%q,"id":%d,"rule":%q}',
    appName, win:id() or 0, home.label .. tag)
  hs.timer.doAfter(0.3, function() pcall(logWindowSnapshot, "autoplace", placed) end)
end

-- Watched apps = everything with a rule plus EJ's most-snapped apps, so the
-- nightly trainer sees their new windows (trigger "created") and can learn
-- rules for them. Kept to a short list: every watched app costs AX work.
local AUTOPLACE_WATCH = { "Safari", "Mail", "Google Chrome", "Spotify", "Discord", "Claude",
  "Fantastical", "Things", "Ghostty", "Obsidian", "OBS Studio", "TV", "Slack", "Preview", "Messages" }
if autoplaceFilter then autoplaceFilter:unsubscribeAll() end
autoplaceFilter = hs.window.filter.new(AUTOPLACE_WATCH)
autoplaceFilter:subscribe(hs.window.filter.windowCreated, function(win, appName)
  -- brief delay so the app finishes its own frame-restore before we judge
  hs.timer.doAfter(0.25, function() pcall(autoplace, win, appName) end)
  -- after autoplace has had its turn, record the birth for the trainer
  hs.timer.doAfter(1.0, function()
    pcall(logWindowSnapshot, "created",
      string.format(',"created":{"app":%q,"id":%d}', appName or "?", win:id() or 0))
  end)
end)

-- ── Desk layouts: ⌥Space 1-4 (desk-try winmode-layouts) or `desk-layout <name>` ──
-- Added 2026-12-01, slots mined from 85k window samples (Retina + DELL).
-- Only moves apps that are ALREADY running (never launches), one window per
-- app (main window first), and skips slots whose screen is unplugged.
-- `when` / `unless` name an app placed earlier in the same layout;
-- `notRunning` names an app that must not be running at all.
local LOG_TOP_THIRD        = { x = 0, y = 0,    w = 1, h = 0.34 }  -- exact log fractions,
local LOG_BOTTOM_THIRD     = { x = 0, y = 0.66, w = 1, h = 0.34 }  -- not SNAP_UNITS' 1/3
local LOG_BOTTOM_TWOTHIRDS = { x = 0, y = 0.32, w = 1, h = 0.68 }

local DESK_LAYOUTS = {
  coding = {
    { app = "Safari",        screen = "Retina", unit = SNAP_UNITS.left },
    { app = "Ghostty",       screen = "Retina", unit = SNAP_UNITS.right, when = "Safari" },
    { app = "Ghostty",       screen = "Retina", unit = SNAP_UNITS.full,  unless = "Safari" },
    { app = "Google Chrome", screen = "DELL",   unit = SNAP_UNITS.top },
    { app = "Obsidian",      screen = "DELL",   unit = SNAP_UNITS.bottomTwoThirds },
    { app = "Things",        screen = "DELL",   unit = SNAP_UNITS.topRight },
  },
  music = {
    { app = "Obsidian",   screen = "Retina", unit = SNAP_UNITS.left },
    { app = "Logic Pro",  screen = "Retina", unit = SNAP_UNITS.right },
    { app = "Things",     screen = "DELL",   unit = SNAP_UNITS.topRight },
    { app = "MiniMeters", screen = "DELL",   unit = LOG_BOTTOM_THIRD },
  },
  record = {
    { app = "Final Cut Pro", screen = "Retina", unit = SNAP_UNITS.full },
    { app = "Safari",        screen = "Retina", unit = SNAP_UNITS.left,  notRunning = "Final Cut Pro" },
    { app = "Ghostty",       screen = "Retina", unit = SNAP_UNITS.right, notRunning = "Final Cut Pro" },
    { app = "OBS Studio",    screen = "DELL",   unit = LOG_TOP_THIRD },
    { app = "Obsidian",      screen = "DELL",   unit = LOG_BOTTOM_TWOTHIRDS },
  },
  comms = {
    { app = "Ghostty",       screen = "Retina", unit = SNAP_UNITS.left },
    { app = "Mail",          screen = "Retina", unit = SNAP_UNITS.right },
    { app = "Google Chrome", screen = "DELL",   unit = SNAP_UNITS.top },
    { app = "Fantastical",   screen = "DELL",   unit = SNAP_UNITS.bottom },
    { app = "Things",        screen = "DELL",   unit = SNAP_UNITS.topRight },
  },
}

-- Main (else first) standard, unminimized, non-dialog-sized window of a running app
local function layoutWindow(appName)
  local app = hs.application.get(appName)
  if not app then return nil end
  local minH = 300
  if appName == "MiniMeters" then minH = 120 end  -- a meter strip is short by design
  local function fits(w)
    if not w or not w:isStandard() or w:isMinimized() then return false end
    if w:isFullScreen() then return false end  -- setFrame can't move a native-fullscreen window
    local f = w:frame()
    return f.w >= 500 and f.h >= minH
  end
  local main = app:mainWindow()
  if fits(main) then return main end
  for _, w in ipairs(app:allWindows()) do
    if fits(w) then return w end
  end
end

function deskLayout(name)  -- global: `hs -c`, bin/desk-layout, deskLayoutTry
  local layout = DESK_LAYOUTS[name]
  if not layout then
    hs.alert.show("◫ Layout: unknown '" .. tostring(name) .. "'", 1.5)
    return "unknown layout: " .. tostring(name)
  end
  local placed, moved = {}, 0
  for _, slot in ipairs(layout) do
    local ok = true
    if slot.when and not placed[slot.when] then ok = false end
    if slot.unless and placed[slot.unless] then ok = false end
    if slot.notRunning and hs.application.get(slot.notRunning) then ok = false end
    local screen = autoplaceScreen(slot.screen)
    local win
    if ok and screen then win = layoutWindow(slot.app) end
    if win then
      local target = snapRectFor(screen, slot.unit)
      if not snapSameRect(win:frame(), target) then win:setFrame(target, 0) end
      placed[slot.app] = true
      moved = moved + 1
    end
  end
  local msg = "◫ Layout: " .. name .. " (" .. moved .. " windows)"
  if moved == 0 then msg = "◫ Layout: " .. name .. " (no matching windows)" end
  hs.alert.show(msg, 1.5)
  hs.timer.doAfter(0.3, function() pcall(logWindowSnapshot, "layout") end)
  return msg
end

function deskLayoutTry(name)  -- global: Karabiner ⌥Space 1-4
  if not deskTryOn("winmode-layouts") then
    hs.alert.show("desk-try: winmode-layouts is off", 1)
    return
  end
  deskLayout(name)
end

-- ── OBS reveal: a finished recording pops up in Finder on the Dell ──────────
-- Added 2026-10-04. When OBS finishes writing a recording into
-- ~/Movies (record stop, replay-buffer save, Aitum -vertical), Finder reveals
-- it — selected — in the bottom 30% of the portrait DELL.
--
-- "Finished" = an OBS-named video (2026-10-04 10-43-09.mov, Replay …,
-- …-vertical…) whose mtime is ≥4s old: OBS writes continuously while
-- recording, so a quiet file means it's closed. When the main and -vertical
-- files land together, the main one is revealed. obs-synccheck moves its test
-- recording out of ~/Movies first, so it never fires; -synced copies and
-- other tools' files don't match the name.
--
-- TO DISABLE: touch ~/.config/obs-reveal-disabled   (rm to re-enable)
-- BY HAND:    hs -c "obsReveal('/Users/ejfox/Movies/<file>.mov')"
local OBS_REVEAL_DISABLE_FILE = os.getenv("HOME") .. "/.config/obs-reveal-disabled"
local MOVIES = os.getenv("HOME") .. "/Movies/"
local OBS_REVEAL_UNIT = { x = 0, y = 0.7, w = 1, h = 0.3 }  -- bottom 30%
local OBS_QUIET_SECS = 4   -- no writes for this long = OBS closed the file
local OBS_PAIR_SECS = 15   -- main + -vertical finishing this close = one take

local OBS_EXTS = { mov = true, mp4 = true, mkv = true }

local function isObsRecording(name)
  local stem, ext = name:match("^(.+)%.(%w+)$")
  if not stem or not OBS_EXTS[ext] then return false end
  stem = stem:gsub("^Replay ", ""):gsub("%.hybrid$", ""):gsub("%-vertical$", "")
  return stem:match("^%d%d%d%d%-%d%d%-%d%d %d%d%-%d%d%-%d%d$") ~= nil
end

local function isVertical(name) return name:find("-vertical", 1, true) ~= nil end

-- Only files written after this point can trigger a reveal: starts at config
-- load (no surprise reveals of old takes on reload), advances with each reveal.
local obsRevealWatermark = os.time()
local obsRevealTimer = nil

-- The take to reveal: the newest finished OBS file past the watermark,
-- preferring the main file over a -vertical that finished alongside it.
-- busy = some OBS file is still being written.
local function finishedTake()
  local best, bestT, busy = nil, 0, false
  local now = os.time()
  for name in hs.fs.dir(MOVIES) do
    if isObsRecording(name) then
      local a = hs.fs.attributes(MOVIES .. name)
      local t = a and a.modification or 0
      if t > obsRevealWatermark then
        if now - t < OBS_QUIET_SECS then
          busy = true
        else
          if not best or (t > bestT + OBS_PAIR_SECS)
              or (math.abs(t - bestT) <= OBS_PAIR_SECS and isVertical(best) and not isVertical(name)) then
            best, bestT = MOVIES .. name, t
          end
        end
      end
    end
  end
  return best, busy
end

local function placeFinderOnDell(tries)
  local dell = autoplaceScreen("DELL")
  if not dell then return end                          -- Dell unplugged: leave Finder be
  local finder = hs.application.get("com.apple.finder")
  local win = nil  -- by title: focusedWindow() can be the Desktop pseudo-window
  for _, w in ipairs(finder and finder:allWindows() or {}) do
    if w:isStandard() and w:title() == "Movies" then win = w break end
  end
  if not win then  -- reveal not on screen yet
    if tries > 0 then hs.timer.doAfter(0.25, function() placeFinderOnDell(tries - 1) end) end
    return
  end
  win:setFrame(snapRectFor(dell, OBS_REVEAL_UNIT), 0)
  hs.timer.doAfter(0.3, function() pcall(logWindowSnapshot, "obs-reveal") end)
end

function obsReveal(path)  -- global so `hs -c` can reach it
  local a = hs.fs.attributes(path)
  if a then obsRevealWatermark = math.max(obsRevealWatermark, a.modification) end
  hs.task.new("/usr/bin/open", nil, { "-R", path }):start()
  hs.timer.doAfter(0.3, function() placeFinderOnDell(8) end)
end

local obsRevealCheck
local function scheduleObsRevealCheck()
  if obsRevealTimer then obsRevealTimer:stop() end
  obsRevealTimer = hs.timer.doAfter(OBS_QUIET_SECS + 1, obsRevealCheck)
end

obsRevealCheck = function()
  obsRevealTimer = nil
  if hs.fs.attributes(OBS_REVEAL_DISABLE_FILE) then return end
  local path, busy = finishedTake()
  if busy then return scheduleObsRevealCheck() end  -- still recording: look again later
  if path then
    obsReveal(path)
    -- everything finished by now was part of this take (its -vertical twin too)
    obsRevealWatermark = math.max(obsRevealWatermark, os.time() - OBS_QUIET_SECS)
  end
end

if obsRevealWatcher then obsRevealWatcher:stop() end
obsRevealWatcher = hs.pathwatcher.new(MOVIES, function(paths)
  for _, p in ipairs(paths) do
    if isObsRecording(p:match("[^/]+$") or "") then return scheduleObsRevealCheck() end
  end
end):start()

-- ── Cheatsheet: floating translucent panel (⌥Space ?) ────────────────────────
-- Added 2026-07-15. Shows ~/.dotfiles/.config/cheatsheet.html in a floating,
-- translucent webview — no titlebar chrome, draggable by its top edge,
-- resizable from edges, follows you across Spaces. Toggle with ⌥Space ?
-- (a manipulator in the Karabiner winmode rule shells to `hs -c
-- "cheatsheetToggle()"`). Toggle again to hide; frame position/size persist
-- across toggles and reloads (hs.settings "cheatsheet_frame").
-- The translucent background is injected here — the master HTML is untouched,
-- so the Safari `cheatsheets` command still renders opaque as before.
local CHEAT_HTML = os.getenv("HOME") .. "/.dotfiles/.config/cheatsheet.html"

local function cheatsheetFrame()
  local saved = hs.settings.get("cheatsheet_frame")
  if saved then return hs.geometry.rect(saved) end
  local sf = hs.screen.mainScreen():frame()
  local w, h = math.min(1240, sf.w * 0.72), math.min(880, sf.h * 0.85)
  return hs.geometry.rect(sf.x + (sf.w - w) / 2, sf.y + (sf.h - h) / 2, w, h)
end

function cheatsheetToggle() -- global on purpose: reachable via `hs -c`
  if cheatsheetView and cheatsheetView:isVisible() then
    local f = cheatsheetView:frame()
    hs.settings.set("cheatsheet_frame", { x = f.x, y = f.y, w = f.w, h = f.h })
    cheatsheetView:hide()
    return
  end
  -- refresh window.TIPS from docs/tips.txt so the banner + full index are always
  -- current (the panel loads the HTML file directly, which the Safari path used
  -- to be the only thing regenerating). Reused generator = single source of truth.
  -- CHEAT_FRONT = the app you were in when you hit ⌥Space ?; `cheat gen` lifts
  -- that app's card (Final Cut, Logic: `apps = [...]` in cheatsheet.toml) to the top.
  local frontName = ""
  local front = hs.application.frontmostApplication()
  if front then frontName = front:name() or "" end
  local quoted = "'" .. (frontName:gsub("'", "'\\''")) .. "'"
  hs.execute("CHEAT_FRONT=" .. quoted .. " " .. os.getenv("HOME") .. "/.dotfiles/bin/cheatsheets gen")
  local existed = cheatsheetView ~= nil
  if not cheatsheetView then
    local uc = hs.webview.usercontent.new("cheat")
    uc:injectScript({
      source = [[
        var s = document.createElement('style');
        s.textContent = 'html, body { background: rgba(10, 10, 13, 0.80) !important; }';
        document.head.appendChild(s);
      ]],
      injectionTime = "documentEnd",
    })
    cheatsheetView = hs.webview.new(cheatsheetFrame(), { javaScriptEnabled = true }, uc)
      :windowStyle({ "titled", "fullSizeContentView", "resizable" })
      :titleVisibility("hidden")
      :windowTitle("")
      :transparent(true)
      :shadow(true)
      :level(hs.drawing.windowLevels.floating)
      :behavior(hs.drawing.windowBehaviors.canJoinAllSpaces)
      :allowTextEntry(true)
      :allowMagnificationGestures(true) -- pinch-zoom works too, on top of the A−/A+ controls
      :url("file://" .. CHEAT_HTML)
    -- persist frame on EVERY move/resize — hs.settings writes to disk, so the
    -- panel returns to its last spot for life: across toggles, hs.reload, and reboots
    cheatsheetView:windowCallback(function(action, wv)
      if action == "frameChange" then
        local ok, f = pcall(function() return wv:frame() end)
        if ok and f then
          hs.settings.set("cheatsheet_frame", { x = f.x, y = f.y, w = f.w, h = f.h })
        end
      end
    end)
  end
  -- if the panel already existed, reload so edits to the HTML / fresh tips appear
  if existed then pcall(function() cheatsheetView:reload() end) end
  cheatsheetView:show():bringToFront()
end

hs.alert.show("hammerspoon loaded · window snap (⌥Space) + cross-display + autoplace", 2)

-- ============================================================================
-- MIDI window control — Midi Fighter 3D arcade buttons → windowSnap.
-- Additive & fully self-contained; the whole block is pcall-guarded so a MIDI
-- failure can NEVER break the window-snap / Karabiner / autoplace logic above.
-- CoreMIDI is multi-client, so this coexists with obs-midi-mg: one button press
-- snaps the focused window HERE and switches the OBS scene THERE, simultaneously.
-- Buttons are MIDI ch3, notes 36-51 (see ~/code/stream-overlays/midifighter/).
-- ============================================================================
midiWindowDevice = nil  -- global so a reload can replace, not leak, the listener
local okMidi = pcall(function()
  local DEVICE_MATCH = "Fighter"                       -- "Midi Fighter 3D" / "Spectra"
  local NOTE_TO_DIR  = { [42] = "left", [43] = "right" } -- row3 col3/col4 → half-screen snap (real layout)

  local function onMidi(_, _, commandType, _, metadata)
    if commandType ~= "noteOn" or not metadata then return end
    if (metadata.velocity or 0) == 0 then return end   -- press only (note-off arrives as vel 0)
    local dir = NOTE_TO_DIR[metadata.note]
    if dir then pcall(windowSnap, dir) end
  end

  local function attach()
    for _, name in ipairs(hs.midi.devices() or {}) do
      if name:find(DEVICE_MATCH) then
        if midiWindowDevice then midiWindowDevice:callback(nil) end
        midiWindowDevice = hs.midi.new(name)
        if midiWindowDevice then
          midiWindowDevice:callback(onMidi)
          hs.printf("[midi-window] attached to '%s' (42→left, 38→right)", name)
        end
        return
      end
    end
  end

  attach()                                             -- attach now if already plugged in
  hs.midi.deviceCallback(function() pcall(attach) end) -- and re-attach on hot-plug
end)
if not okMidi then hs.printf("[midi-window] init failed (hs.midi unavailable?)") end