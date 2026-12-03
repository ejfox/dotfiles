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

-- greenroom: the guest queue (callers, voicemails, ride-alongs), ~/code/stream-overlays/greenroom.
-- Control page http://127.0.0.1:7789/. It takes every guest off the air when it starts and stops.
local GREENROOM = os.getenv("HOME") .. "/code/stream-overlays/greenroom/greenroom.py"
local function startGreenroom()
  if M.greenroom and M.greenroom:isRunning() then return end
  M.greenroom = hs.task.new("/usr/local/bin/python3", function(code, _, err)
    if code ~= 0 then print("greenroom exited " .. code .. ": " .. (err or "")) end
    -- Crashed or killed while OBS is up (0 = OBS gone, 1 = setup never run): restart it, and the
    -- restart takes whoever was on air off.
    if code ~= 0 and code ~= 1 and hs.application.get(OBS) then hs.timer.doAfter(3, startGreenroom) end
  end, { GREENROOM, "serve" })
  M.greenroom:start()
end

-- greenroom-discord: Discord is greenroom's remote (Stage speakers, ▶ on voicemails and links).
local GREENROOM_DISCORD = os.getenv("HOME") .. "/code/stream-overlays/greenroom/greenroom-discord.js"
local NODE = os.getenv("HOME") .. "/.nvm/versions/node/v22.23.5/bin/node"   -- pinned, see memory zshrc-pinned-node-path
local function startGreenroomDiscord()
  if M.greenroomDiscord and M.greenroomDiscord:isRunning() then return end
  M.greenroomDiscord = hs.task.new(NODE, function(code, _, err)
    if code ~= 0 then print("greenroom-discord exited " .. code .. ": " .. (err or "")) end
  end, { GREENROOM_DISCORD })
  M.greenroomDiscord:start()
end

-- discord-follow: points the StreamKit guest labels at whatever voice channel EJ is in (blank when
-- he's in none). ~/code/stream-overlays/streamkit. Exits by itself when OBS closes.
local DISCORD_FOLLOW = os.getenv("HOME") .. "/code/stream-overlays/streamkit/discord-follow.js"
local function startDiscordFollow()
  if M.discordFollow and M.discordFollow:isRunning() then return end
  M.discordFollow = hs.task.new(NODE, function(code, _, err)
    if code ~= 0 then print("discord-follow exited " .. code .. ": " .. (err or "")) end
  end, { DISCORD_FOLLOW })
  M.discordFollow:start()
end

M.watcher = hs.application.watcher.new(function(_, event, app)
  if not app or app:bundleID() ~= OBS then return end
  if event == hs.application.watcher.launched then
    run("onair"); startAutomute(); startAudiowatch(); startDiscordFollow()
    -- greenroom + its Discord remote: PARKED 2026-12-03 (EJ: "feels a bit over-engineered"); re-add
    -- startGreenroom(); startGreenroomDiscord() here and below to bring them back.
  elseif event == hs.application.watcher.terminated then
    run("restore")
    if M.automute and M.automute:isRunning() then M.automute:terminate() end
    if M.audiowatch and M.audiowatch:isRunning() then M.audiowatch:terminate() end
    if M.discordFollow and M.discordFollow:isRunning() then M.discordFollow:terminate() end
    if M.greenroom and M.greenroom:isRunning() then M.greenroom:terminate() end
    if M.greenroomDiscord and M.greenroomDiscord:isRunning() then M.greenroomDiscord:terminate() end
  end
end):start()

-- OBS already open when Hammerspoon (re)loads: make sure the helpers are running
if hs.application.get(OBS) then startAutomute(); startAudiowatch(); startDiscordFollow() end

return M
