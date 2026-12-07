-- OBS on-air lights: OBS launches -> Office goes to the on-air look the iPhone LUT was tuned for
-- (key 5000K, warm practicals); OBS quits -> Office goes back to how it was.
-- All Hue logic (state save/restore, Office-only, never Pamara's room) lives in bin/office-lights.
local M = {}
local BIN = os.getenv("HOME") .. "/.dotfiles/bin/office-lights"
local OBS = "com.obsproject.obs-studio"

local function run(cmd)
  hs.task.new("/usr/bin/env", function(code, out, err)
    if code ~= 0 then print("obs-lights " .. cmd .. " failed: " .. (err or out or "")) end
  end, { "python3", BIN, cmd }):start()
end

-- obs-automute: mutes the SM7dB on Show · BRB / Show · Starting Soon (it waits for obs-websocket
-- itself and exits when OBS closes; terminate() on quit is belt and braces).
local AUTOMUTE = os.getenv("HOME") .. "/.dotfiles/bin/obs-automute"
local function startAutomute()
  if M.automute and M.automute:isRunning() then return end
  M.automute = hs.task.new("/usr/local/bin/python3", function(code, out, err)
    if code ~= 0 then print("obs-automute exited " .. code .. ": " .. (err or "")) end
  end, { AUTOMUTE })
  M.automute:start()
end

-- obs-audiowatch: while streaming/recording, prints "ALERT <text>" when the mic is muted or silent
-- or the computah game audio is muted or missing, and "OK <text>" when it's fixed (EJ 2026-12-03:
-- "big alerts if the sound isn't coming thru"). Shown here on every screen. No sound: system audio
-- is captured by OBS, so a beep would go out on the stream.
local AUDIOWATCH = os.getenv("HOME") .. "/.dotfiles/bin/obs-audiowatch"
local BIG = { textSize = 64, textColor = { hex = "#ffffff" }, fillColor = { hex = "#e60067", alpha = 0.95 },
              strokeColor = { hex = "#ff277d" }, strokeWidth = 6, radius = 12, padding = 40 }
local SMALL = { textSize = 28, textColor = { hex = "#000000" }, fillColor = { hex = "#6eedf7", alpha = 0.9 },
                strokeWidth = 0, radius = 8 }
local function announce(line)
  local kind, text = line:match("^(%u+) (.+)$")
  if not kind then return end
  for _, screen in ipairs(hs.screen.allScreens()) do
    if kind == "ALERT" then hs.alert.show("◆ " .. text, BIG, screen, 8)
    else hs.alert.show(text, SMALL, screen, 3) end
  end
end
local function startAudiowatch()
  if M.audiowatch and M.audiowatch:isRunning() then return end
  local pending = ""
  M.audiowatch = hs.task.new("/usr/local/bin/python3", function(code, _, err)
    if code ~= 0 then print("obs-audiowatch exited " .. code .. ": " .. (err or "")) end
  end, function(_, out)
    pending = pending .. (out or "")
    for line in pending:gmatch("([^\n]*)\n") do announce(line) end
    pending = pending:match("[^\n]*$")
    return true
  end, { AUDIOWATCH })
  M.audiowatch:start()
end

-- node: the pinned version (memory zshrc-pinned-node-path), else the newest nvm one, else brew's.
local function findNode()
  local home = os.getenv("HOME")
  local pinned = home .. "/.nvm/versions/node/v22.23.5/bin/node"
  if hs.fs.attributes(pinned) then return pinned end
  local newest
  for v in hs.fs.dir(home .. "/.nvm/versions/node") or function() end do
    if v:match("^v%d") and hs.fs.attributes(home .. "/.nvm/versions/node/" .. v .. "/bin/node") then
      if not newest or v > newest then newest = v end
    end
  end
  if newest then return home .. "/.nvm/versions/node/" .. newest .. "/bin/node" end
  for _, p in ipairs({ "/usr/local/bin/node", "/opt/homebrew/bin/node" }) do
    if hs.fs.attributes(p) then return p end
  end
end

-- discord-follow: points the StreamKit guest labels at whatever voice channel EJ is in (blank when
-- he's in none). ~/code/stream-overlays/streamkit. Exits 0 when OBS closes; any other exit while OBS
-- is still up (network blip, websocket restart) gets restarted, at most 5 times per OBS session.
local DISCORD_FOLLOW = os.getenv("HOME") .. "/code/stream-overlays/streamkit/discord-follow.js"
local function startDiscordFollow()
  if M.discordFollow and M.discordFollow:isRunning() then return end
  local node = findNode()
  if not node then print("discord-follow: no node found"); return end
  M.discordFollow = hs.task.new(node, function(code, _, err)
    if code == 0 then return end
    print("discord-follow exited " .. code .. ": " .. (err or ""))
    if code ~= 2 and hs.application.get(OBS) and (M.followRestarts or 0) < 5 then   -- 2 = fatal (bad token)
      M.followRestarts = (M.followRestarts or 0) + 1
      hs.timer.doAfter(10 * M.followRestarts, startDiscordFollow)
    end
  end, { DISCORD_FOLLOW })
  M.discordFollow:start()
end

-- computah's OBS follows this one (EJ 2026-12-07): Mac OBS opens -> PC OBS starts with its Teleport output
-- on :9100; Mac OBS quits -> PC OBS stops. `computah obs-auto` does the guarding (PC asleep = skipped,
-- game running = refused, recording/streaming = never stopped, never starts a stream or recording).
-- Async with a hard timeout so Hammerspoon never waits on the PC.
local COMPUTAH = os.getenv("HOME") .. "/.dotfiles/bin/computah"
local function pcObs(mode)
  local task
  task = hs.task.new("/bin/bash", function(code, out, err)
    print("computah obs-auto " .. mode .. " [" .. tostring(code) .. "]: " .. ((out or ""):gsub("%s+$", "")) .. (err and err ~= "" and (" | " .. err) or ""))
  end, { COMPUTAH, "obs-auto", mode })
  task:setEnvironment({ PATH = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", HOME = os.getenv("HOME") })
  task:start()
  hs.timer.doAfter(120, function() if task:isRunning() then task:terminate() end end)
end

M.watcher = hs.application.watcher.new(function(_, event, app)
  if not app or app:bundleID() ~= OBS then return end
  if event == hs.application.watcher.launched then
    M.followRestarts = 0
    run("onair"); startAutomute(); startAudiowatch(); startDiscordFollow(); pcObs("start")
  elseif event == hs.application.watcher.terminated then
    run("restore"); pcObs("stop")
    if M.automute and M.automute:isRunning() then M.automute:terminate() end
    if M.audiowatch and M.audiowatch:isRunning() then M.audiowatch:terminate() end
    if M.discordFollow and M.discordFollow:isRunning() then M.discordFollow:terminate() end
  end
end):start()

-- OBS already open when Hammerspoon (re)loads: make sure the helpers are running
if hs.application.get(OBS) then startAutomute(); startAudiowatch(); startDiscordFollow() end

return M
