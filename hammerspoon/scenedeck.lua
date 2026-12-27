-- scenedeck.lua : scene switcher for OBS, a virtual stream deck: a slim strip docked along the
-- bottom of the Dell with the CLIP button (vclip.lua) at its right end, only the scenes used for
-- streaming (not the part scenes), color coded, with little diagrams. After the tiles,
-- NEXT (the show's next cue, clicker.lua) and the show clock. Under them, one control row (record, what
-- OBS is set for, overlay toggles with presets, Office lights) so the OBS window can stay buried.
-- One tile per main-canvas scene (no "Part ·", no vertical "V "), in OBS's own order. Color =
-- lane (the word before the "·"). The diagram is that scene's real layout, drawn from the scene
-- JSON: solid = camera, outlined = everything else. The filled tile is on air.
-- Click a tile -> SetCurrentProgramScene over obs-websocket. The window never takes keyboard
-- focus, so clicking it mid-stream leaves the terminal alone. Shown while OBS runs; a normal
-- window (it doesn't float over others). It docks itself every time it shows and when the screens
-- change. Windows it would cover are moved up, and go back when OBS quits; snaps, bin/show and
-- bin/dell-mcp keep clear of it through M.inset. Drag it off the bottom and that room is free again.
-- Console: scenedeck.show() / scenedeck.hide()
local M = {}
local OBS_DIR = os.getenv("HOME") .. "/Library/Application Support/obs-studio/"
local WSCFG = OBS_DIR .. "plugin_config/obs-websocket/config.json"
local SCENES = OBS_DIR .. "basic/scenes/EJ_Live_2026.json"
local DOCK_H, CLIP_W = 172, 200   -- the strip's height, and the CLIP button's share of its width
-- the same apps bin/dell-mcp never moves
local HANDS_OFF = { ["OBS"] = true, ["OBS Studio"] = true, ["1Password"] = true, ["Deskflow"] = true, ["Hammerspoon"] = true }
local CW, CH = 1920, 1080
local view, ws, retry
local names, live   -- names = OBS's scene list once the websocket answers; until then the JSON's
local ctl = { rec = false, profile = "", items = {} }  -- the control row, as OBS last reported it
local BUS = "Part · Overlay Bus"   -- its browser sources are the overlay toggles
local LIGHTS = os.getenv("HOME") .. "/.dotfiles/bin/office-lights"
-- a profile sets picture size, frame rate, bitrate, tracks and stream key in one go. Record is 4K at 30:
-- measured 2026-12-18, a 4K canvas at 60 renders 14 ms/frame here and drops to 43 fps
local PROFILE = { record = "Coding · YouTube", youtube = "Live · YouTube", twitch = "Gaming · Twitch" }
-- Every scene change is EJ's Move, except around the stingers: OBS cuts into them (each one's own
-- transition override), and leaving one from here is a cut too.
local STINGER = { ["Show · Title"] = true, ["Show · Bumper"] = true }
local SIGNATURE = "Move"
-- overlay presets: the Overlay Bus sources left on
local PRESET = {
  full = { ["Overlay"] = true, ["Overlay · Bottom Bar"] = true, ["Chat"] = true },
  chat = { ["Chat"] = true },
  clean = {},
}

-- every color here encodes the lane. Cam/Screen are vulpes pink/teal, Desk is vulpes fg,
-- Show (not content: starting soon, BRB) is gray.
local LANE = {
  Show = "#8c8c8c", Cam = "#ff277d", Screen = "#6eedf7",
  Desk = "#f2cfdf", Game = "#a78bfa", Phone = "#c4f542",
}

-- native pixel size of raw sources (the scene JSON doesn't store it); anything else is 1920x1080
local DIMS = { ["Screen"] = { 5120, 2880 }, ["Dell Screen"] = { 2160, 3840 }, ["Phone · AirPlay"] = { 1179, 2556 } }
local PICTURE = { scene = true, screen_capture = true, ["teleport-source"] = true,
  ["macos-avcapture"] = true, ["ios-camera-source"] = true, browser_source = true }

-- what a source is in the diagram: "cam", "blur" (the blurred camera plate), a label, or nil = not drawn
local function kind(name, id)
  if id == "image_source" then return "PHOTO" end   -- the desk photo plate; its corner-pinned screens aren't drawn
  if not PICTURE[id] or name:find("Overlay Bus") or name:find("Pin ") then return nil end
  if id == "browser_source" then
    local page = name:match("^(.+) Type$")   -- the Starting Soon / BRB pages
    if page then return page:upper() end
    return nil
  end
  if name:find("Blur") then return "blur" end
  if name:find("Camera") or name:find("iPhone") or name:find("FaceTime") then return "cam" end
  if name:find("Action") or name:find("Osmo") then return "ACTION" end
  if name:find("Guest") then return "GUEST" end
  if name:find("computah") then return "PC" end
  if name:find("Dell") then return "DELL" end
  if name:find("AirPlay") then return "PHONE" end
  return "IMAC"
end

-- the on-canvas rectangle of one scene item (OBS bounds types: 0 none, 2 fit inside, others fill the box)
local function rect(it, src)
  local sw, sh = CW, CH
  if DIMS[it.name] then sw, sh = DIMS[it.name][1], DIMS[it.name][2] end
  if src.settings and src.settings.custom_size then sw, sh = src.settings.cx, src.settings.cy end
  sw = sw - (it.crop_left or 0) - (it.crop_right or 0)
  sh = sh - (it.crop_top or 0) - (it.crop_bottom or 0)
  local x, y, w, h = it.pos.x, it.pos.y, it.bounds.x, it.bounds.y
  if it.bounds_type == 0 then
    w, h = sw * it.scale.x, sh * it.scale.y
  elseif it.bounds_type == 2 then
    local s = math.min(w / sw, h / sh)
    x, y = x + (w - sw * s) / 2, y + (h - sh * s) / 2
    w, h = sw * s, sh * s
  end
  local x1, y1 = math.max(x, 0), math.max(y, 0)
  local x2, y2 = math.min(x + w, CW), math.min(y + h, CH)
  if x2 - x1 < 8 or y2 - y1 < 8 then return nil end   -- parked off canvas
  return x1, y1, x2 - x1, y2 - y1
end

local function diagram(scene, byName)
  local out, camRight = {}, 0
  for _, it in ipairs(scene.settings.items or {}) do
    local src = byName[it.name]
    local k = nil
    if src and it.visible ~= false then k = kind(it.name, src.id) end
    local x, y, w, h
    if k then x, y, w, h = rect(it, src) end
    if x then
      if k == "cam" or k == "blur" then
        camRight = math.max(camRight, x + w)
        out[#out + 1] = string.format('<rect class="%s" x="%.0f" y="%.0f" width="%.0f" height="%.0f"/>', k, x, y, w, h)
      else
        -- a full-canvas guest page sits beside the camera, not over it
        if k == "GUEST" and w >= CW and camRight < CW then x, w = camRight, CW - camRight end
        out[#out + 1] = string.format('<rect class="box" x="%.0f" y="%.0f" width="%.0f" height="%.0f"/>', x, y, w, h)
        local fs = math.min(h * 0.45, w / #k * 1.25, 230)
        if fs >= 90 then
          out[#out + 1] = string.format('<text x="%.0f" y="%.0f" font-size="%.0f">%s</text>', x + w / 2, y + h / 2, fs, k)
        end
      end
    end
  end
  return '<svg viewBox="0 0 1920 1080" preserveAspectRatio="xMidYMid meet">' .. table.concat(out)
    .. '<rect class="frame" x="0" y="0" width="1920" height="1080"/></svg>'
end

-- tiles for these scene names (nil = the scene list saved in the JSON), ready for the page
function M.tiles(list)
  local d = hs.json.read(SCENES) or { sources = {}, scene_order = {} }
  local byName = {}
  for _, s in ipairs(d.sources) do byName[s.name] = s end
  if not list then
    list = {}
    for _, s in ipairs(d.scene_order) do list[#list + 1] = s.name end
  end
  local tiles = {}
  for _, name in ipairs(list) do
    local lane, sub = name:match("^(.-) · (.+)$")
    local stream = lane and lane ~= "Part" and not name:find("^V ")
    if stream then
      local t = { name = name, lane = lane, sub = sub, color = LANE[lane] or "#f2cfdf", svg = "", key = "" }
      local scene = byName[name]
      if scene then
        t.svg = diagram(scene, byName)
        local hk = (scene.hotkeys or {})["OBSBasic.SelectScene"]
        if hk and hk[1] and hk[1].key then t.key = "⌃⌥" .. hk[1].key:gsub("OBS_KEY_", "") end
      end
      tiles[#tiles + 1] = t
    end
  end
  return tiles
end

M.HTML = [[
<!doctype html><html><head><meta charset="utf-8"><style>
  html,body{margin:0;height:100%;background:#000;overflow:hidden;-webkit-user-select:none;cursor:default;
    font-family:ui-monospace,"SF Mono",Menlo,monospace;}
  body{display:flex;flex-direction:column;}
  #deck{display:grid;flex:1;min-height:0;}
  /* the control row: every button is one hairline box; filled = that thing is on right now */
  #ctl{display:flex;flex-wrap:wrap;align-items:center;gap:6px 22px;padding:7px 10px;color:#f2f2f2;
    border-top:.5px solid rgba(255,255,255,.16);font-size:clamp(10px,1.05vw,14px);}
  .g{display:flex;flex-wrap:wrap;align-items:center;gap:5px;}
  .g > span{opacity:.5;letter-spacing:.14em;font-size:.8em;margin-right:3px;}
  .c{all:unset;padding:.4em .75em;letter-spacing:.06em;text-transform:uppercase;white-space:nowrap;
    box-shadow:inset 0 0 0 .5px rgba(255,255,255,.4);}
  .c:hover{background:#1c1c1c;}
  .c.on{background:#f2f2f2;color:#000;}
  .c.rec.on{background:#ff277d;}   /* pink = recording right now */
  .gap{width:8px;}
  .g > b{font-weight:400;opacity:.8;}
  body.off #ctl{opacity:.3;}
  .t{all:unset;box-sizing:border-box;min-width:0;min-height:0;display:flex;flex-direction:column;gap:4%;
    padding:5% 6%;--bg:#000;background:var(--bg);color:var(--c);container-type:size;box-shadow:0 0 0 .5px rgba(255,255,255,.16);}
  .t:hover{--bg:#141414;}
  .t.on{--bg:var(--c);color:#000;}
  body.off .t{opacity:.3;}
  svg{flex:1;min-height:0;width:100%;overflow:visible;}
  .frame{fill:none;stroke:currentColor;stroke-opacity:.35;}
  .box{fill:var(--bg);stroke:currentColor;}
  .frame,.box{stroke-width:1px;vector-effect:non-scaling-stroke;}
  .cam{fill:currentColor;} .blur{fill:currentColor;fill-opacity:.3;}
  text{fill:currentColor;text-anchor:middle;dominant-baseline:central;letter-spacing:.04em;}
  .cap{display:flex;align-items:baseline;gap:.5em;line-height:1.1;white-space:nowrap;font-size:min(9cqw,13cqh);}
  .sub{font-weight:700;overflow:hidden;text-overflow:ellipsis;flex:1;}
  .lane,.key{font-size:.7em;letter-spacing:.12em;text-transform:uppercase;opacity:.6;}
  /* the docked strip: diagram on the left, name on the right, one line of controls */
  .slim .t{flex-direction:row;align-items:center;gap:9px;padding:6px 9px;container-type:normal;}
  .slim svg{flex:none;width:64px;height:36px;}
  .slim svg text{display:none;}
  .slim .cap{display:grid;grid-template-columns:1fr auto;flex:1;min-width:0;gap:2px 6px;font-size:13px;}
  .slim .sub{grid-area:2/1/3/3;}
  .slim .lane,.slim .key{font-size:9px;}
  .slim #ctl{flex-wrap:nowrap;justify-content:space-between;gap:8px;padding:5px 9px;font-size:10px;}
  .slim .g{flex-wrap:nowrap;gap:3px;}
  .slim .c{padding:.4em .65em;}
  .slim .tip{display:none;}
  /* the last two cells: the next cue (press = play it) and the show clock */
  .t.next{--c:#f2f2f2;}
  /* pinned inside its own cell: WebKit gives an iframe that is itself a grid item the wrong height (2026-12-27) */
  #clock{position:relative;min-width:0;min-height:0;box-shadow:0 0 0 .5px rgba(255,255,255,.16);}
  #clock iframe{position:absolute;inset:0;width:100%;height:100%;border:0;pointer-events:none;}
</style></head><body class="off"><div id="deck"></div><div id="ctl"></div>
<script>
  const deck = document.getElementById("deck");
  let live = "";
  // pick the column count that makes the tiles biggest for this window shape
  function fit(){
    const n = deck.children.length;
    const slim = innerHeight < 260;
    document.body.classList.toggle("slim", slim);
    let shape = 1.3;   // a tile's width over its height
    if (slim) shape = 4;
    let best = 1, size = 0;
    for (let c = 1; c <= n; c++) {
      const s = Math.min(deck.clientWidth / c, deck.clientHeight / Math.ceil(n / c) * shape);
      if (s > size) { size = s; best = c; }
    }
    deck.style.gridTemplateColumns = "repeat(" + best + ",1fr)";
    deck.style.gridAutoRows = "minmax(0,1fr)";
  }
  function mark(){
    for (const b of deck.children) b.classList.toggle("on", b.dataset.n === live);
  }
  function setScenes(tiles){
    for (const b of deck.querySelectorAll("[data-n]")) b.remove();   // the clock stays: moving an iframe reloads it
    for (const t of tiles) {
      const b = document.createElement("button");
      b.className = "t"; b.dataset.n = t.name; b.style.setProperty("--c", t.color);
      b.innerHTML = t.svg + '<span class="cap"><span class="lane"></span><span class="sub"></span><span class="key"></span></span>';
      b.querySelector(".lane").textContent = t.lane;
      b.querySelector(".sub").textContent = t.sub;
      b.querySelector(".key").textContent = t.key;
      b.title = t.name;
      // fire on press, and light the tile now: OBS confirms (or corrects) a moment later
      b.addEventListener("pointerdown", () => { post({ scene: t.name }); live = t.name; mark(); });
      deck.insertBefore(b, nextTile);
    }
    fit(); mark();
  }
  // the next cue in the show's rundown. clicker.lua keeps the place and sends the name
  const nextTile = document.createElement("button");
  nextTile.className = "t next";
  nextTile.innerHTML = '<span class="cap"><span class="lane">next ▸</span><span class="sub"></span></span>';
  nextTile.addEventListener("pointerdown", () => post({ next: true }));
  function setNext(name){ nextTile.querySelector(".sub").textContent = name; }
  const cell = document.createElement("div"), clock = document.createElement("iframe");
  cell.id = "clock";
  cell.append(clock);
  deck.append(nextTile, cell);
  function loadClock(){   // wait for the overlay server: a failed iframe never retries
    const url = "http://localhost:7788/show/clock.html";
    fetch(url, { mode: "no-cors" }).then(() => { clock.src = url; }, () => setTimeout(loadClock, 5000));
  }
  loadClock();
  function setLive(name){ live = name; document.body.classList.remove("off"); mark(); }
  function setOff(){ document.body.classList.add("off"); }
  function post(m){ if (window.webkit) webkit.messageHandlers.scenedeck.postMessage(m); }
  // the control row. c = { rec, profile, items: [{ id, name, on }] } as OBS reports it
  const ctl = document.getElementById("ctl");
  function group(label){
    const g = document.createElement("div");
    g.className = "g";
    const s = document.createElement("span");
    s.textContent = label;
    g.appendChild(s); ctl.appendChild(g);
    return g;
  }
  // press = send msg to Lua; a toggle also flips its own look at once, OBS confirms a moment later
  function button(g, label, on, msg, toggle){
    const b = document.createElement("button");
    b.className = "c"; b.textContent = label;
    b.classList.toggle("on", on);
    b.addEventListener("pointerdown", () => { if (toggle) b.classList.toggle("on"); post(msg); });
    g.appendChild(b);
    return b;
  }
  function setCtl(c){
    ctl.textContent = "";
    let items = [];
    if (Array.isArray(c.items)) items = c.items;
    const rec = group("REC");
    button(rec, "● rec", c.rec, { rec: true }, true).classList.add("rec");
    const set = group("FOR");
    for (const p of ["record", "youtube", "twitch"]) button(set, p, c.profile === p, { profile: p }, false);
    const ov = group("OVERLAY");
    for (const p of ["full", "chat", "clean"]) button(ov, p, false, { preset: p }, false);
    const gap = document.createElement("span");
    gap.className = "gap"; ov.appendChild(gap);
    for (const it of items) button(ov, it.name, it.on, { item: it.id, on: !it.on }, true);
    const li = group("LIGHTS");
    for (const l of ["onair", "night", "restore", "spotlight"]) button(li, l, false, { light: l }, false);
    // a reminder, not a control
    const tip = group("CHAT");
    tip.classList.add("tip");
    const how = document.createElement("b");
    how.textContent = "!goal … changes the title";
    tip.appendChild(how);
    fit();
  }
  addEventListener("resize", fit);
  post({ ready: true });   // page is up: ask Lua for the tiles
</script></body></html>]]

-- run JS in the deck (also for testing a press without the mouse: scenedeck.js(...))
local function js(s, cb)
  if not view then return end
  if cb then view:evaluateJavaScript(s, cb) else view:evaluateJavaScript(s) end
end
M.js = js
function M.state()
  return names and #names, live, ws and ws:status()
end

local function pushLive()
  if live and type(_G.clicker) == "table" then _G.clicker.sceneChanged(live) end
  if live then js("setLive(" .. hs.json.encode({ live }):sub(2, -2) .. ")") end
end

-- the tiles are rebuilt only when the scene list changes; a scene switch just moves the highlight
local function push()
  js("setScenes(" .. hs.json.encode(M.tiles(names)) .. ")")
  pushLive()
end

local function pushCtl()
  js("setCtl(" .. hs.json.encode(ctl) .. ")")
end

local function request(kind, data)
  if not ws then return end
  ws:send(hs.json.encode({ op = 6, d = { requestType = kind, requestId = kind, requestData = data } }), false)
end

-- leave a stinger: cut, wait for the cut to be over, put the Move back. In order, and the Move
-- comes back even if OBS refuses the scene
local function cutTo(scene)
  if not ws then return end
  ws:send(hs.json.encode({ op = 8, d = { requestId = "cutTo", haltOnFailure = false, executionType = 0, requests = {
    { requestType = "SetCurrentSceneTransition", requestData = { transitionName = "Cut" } },
    { requestType = "SetCurrentProgramScene", requestData = { sceneName = scene } },
    { requestType = "Sleep", requestData = { sleepMillis = 200 } },
    { requestType = "SetCurrentSceneTransition", requestData = { transitionName = SIGNATURE } },
  } } }), false)
  request("GetCurrentProgramScene")
end

-- a message from the page: one press
local function onPage(b)
  if b.ready then
    push()
    pushCtl()
  elseif b.scene and STINGER[live] and b.scene ~= live then
    cutTo(b.scene)
  elseif b.scene then
    request("SetCurrentProgramScene", { sceneName = b.scene })
  elseif b.item then
    request("SetSceneItemEnabled", { sceneName = BUS, sceneItemId = math.tointeger(b.item), sceneItemEnabled = b.on })
  elseif b.preset then
    for _, it in ipairs(ctl.items) do
      local on = PRESET[b.preset][it.source] == true
      request("SetSceneItemEnabled", { sceneName = BUS, sceneItemId = it.id, sceneItemEnabled = on })
    end
  elseif b.light then
    hs.task.new(LIGHTS, nil, { b.light }):start()
  elseif b.rec then
    request("ToggleRecord")
  elseif b.next then
    if type(_G.clicker) == "table" then _G.clicker.press("next") end
  elseif b.profile then
    -- OBS refuses while recording or streaming: either way, read back which one it is on
    request("SetCurrentProfile", { profileName = PROFILE[b.profile] })
    hs.timer.doAfter(1, function() request("GetProfileList") end)
  end
end

-- save the last 60 seconds (the Flipper's hold OK). The CLIP button says how it went
local function clipSays(kind, text)
  if type(_G.vclip) == "table" then _G.vclip.js("done('" .. kind .. "','" .. text .. "')") end
end
function M.clip() request("GetReplayBufferStatus") end

-- what OBS answered, by request type
local onResponse, onRefused = {}, {}
function onResponse.GetSceneList(r)
  table.sort(r.scenes, function(a, b) return a.sceneIndex > b.sceneIndex end)   -- OBS lists bottom-up
  names = {}
  for _, s in ipairs(r.scenes) do names[#names + 1] = s.sceneName end
  live = r.currentProgramSceneName
  push()
end
function onResponse.GetCurrentProgramScene(r)
  live = r.currentProgramSceneName or r.sceneName
  pushLive()
end
function onResponse.GetSceneItemList(r)
  ctl.items = {}
  for _, it in ipairs(r.sceneItems) do
    if it.inputKind == "browser_source" then
      local label = it.sourceName:gsub("^Overlay · ", ""):gsub("[^%w ·]", ""):gsub("^%s+", "")
      ctl.items[#ctl.items + 1] = { id = it.sceneItemId, source = it.sourceName, name = label, on = it.sceneItemEnabled }
    end
  end
  pushCtl()
end
function onResponse.GetProfileList(r)
  ctl.profile = ""
  for short, name in pairs(PROFILE) do
    if name == r.currentProfileName then ctl.profile = short end
  end
  pushCtl()
end
function onResponse.GetReplayBufferStatus(r)
  if r.outputActive then request("SaveReplayBuffer") else clipSays("ERR", "replay buffer is off") end
end
function onRefused.GetReplayBufferStatus() clipSays("ERR", "replay buffer is off") end
function onRefused.SetCurrentProgramScene() request("GetCurrentProgramScene") end
function onResponse.GetRecordStatus(r)
  ctl.rec = r.outputActive
  pushCtl()
end

local function readScene() request("GetCurrentProgramScene") end
local function readList() request("GetSceneList") end
-- the Move transition sends only TransitionStarted/Ended, never CurrentProgramSceneChanged, so
-- re-read the program scene on any of them (Midi Fighter and hotkeys land here too)
local onEvent = {
  CurrentProgramSceneChanged = readScene, SceneTransitionStarted = readScene, SceneTransitionEnded = readScene,
  SceneListChanged = readList, SceneNameChanged = readList, SceneCreated = readList, SceneRemoved = readList,
  SceneItemEnableStateChanged = function() request("GetSceneItemList", { sceneName = BUS }) end,
  RecordStateChanged = function() request("GetRecordStatus") end,
  CurrentProfileChanged = function() request("GetProfileList") end,
  ReplayBufferSaved = function() clipSays("OK", "last 60 s saved") end,
}

local function obsRunning()
  return hs.application.get("com.obsproject.obs-studio") ~= nil
end

local connect

local function dropped()
  ws = nil
  js("setOff()")
  if retry then retry:stop() end
  if obsRunning() then retry = hs.timer.doAfter(3, function() connect() end) end
end

local function onMessage(raw)
  local m = hs.json.decode(raw)
  if not m then return end
  local d = m.d or {}
  if m.op == 0 then   -- Hello: answer the password challenge; events = config, scenes, transitions, outputs, scene items
    local id = { rpcVersion = 1, eventSubscriptions = 2 + 4 + 16 + 64 + 128 }
    if d.authentication then
      local cfg = hs.json.read(WSCFG)
      local secret = hs.base64.encode(hs.hash.bSHA256(cfg.server_password .. d.authentication.salt))
      id.authentication = hs.base64.encode(hs.hash.bSHA256(secret .. d.authentication.challenge))
    end
    ws:send(hs.json.encode({ op = 1, d = id }), false)
  elseif m.op == 2 then
    request("GetSceneList")
    request("GetSceneItemList", { sceneName = BUS })
    request("GetProfileList")
    request("GetRecordStatus")
  elseif m.op == 7 and d.responseData and onResponse[d.requestType] then
    onResponse[d.requestType](d.responseData)
  elseif m.op == 7 and d.requestStatus and not d.requestStatus.result and onRefused[d.requestType] then
    onRefused[d.requestType]()
  elseif m.op == 5 and onEvent[d.eventType] then
    onEvent[d.eventType]()
  end
end

connect = function()
  if ws or not obsRunning() then return end
  local cfg = hs.json.read(WSCFG)
  if not cfg then return end
  ws = hs.websocket.new("ws://127.0.0.1:" .. cfg.server_port, function(status, msg)
    if status == "received" then onMessage(msg) end
    if status == "closed" or status == "fail" then dropped() end
  end)
end

local function dell()
  for _, s in ipairs(hs.screen.allScreens()) do
    if (s:name() or ""):find("DELL") then return s end
  end
end

-- the strip: the bottom of the Dell, or of the main screen when the Dell is away
local function strip()
  local f = (dell() or hs.screen.primaryScreen()):frame()
  return hs.geometry.rect(f.x, f.y + f.h - DOCK_H, f.w, DOCK_H)
end

-- Usable area for window snaps: f minus the strip, while the deck is docked there.
function M.inset(screen, f)
  local s = dell()
  if not (view and view:isVisible() and s and screen and screen:id() == s:id()) then return f end
  local top = strip().y
  if math.abs(view:frame().y - top) > 2 then return f end   -- dragged somewhere else
  return hs.geometry.rect(f.x, f.y, f.w, top - f.y)
end

local pushed = {}   -- window id -> { from, to }: what makeRoom moved

local function same(a, b)
  return math.abs(a.x - b.x) <= 2 and math.abs(a.y - b.y) <= 2 and math.abs(a.w - b.w) <= 2 and math.abs(a.h - b.h) <= 2
end

-- A window reaching into the strip gets a shorter bottom; one that would lose too much height
-- moves up whole instead.
local function makeRoom()
  local s = dell()
  if not (s and view and view:isVisible()) then return end
  local top = strip().y
  for _, w in ipairs(hs.window.orderedWindows()) do
    local ws, app, name = w:screen(), w:application(), ""
    if app then name = app:name() or "" end
    if ws and ws:id() == s:id() and w:isStandard() and not w:isFullScreen() and not HANDS_OFF[name] then
      local f = w:frame()
      if f.y + f.h > top + 1 then
        local to = hs.geometry.rect(f.x, f.y, f.w, top - f.y)
        if to.h < math.max(300, f.h * 0.6) then
          to.y = math.max(s:frame().y, top - f.h)
          to.h = math.min(f.h, top - to.y)
        end
        w:setFrame(to, 0)
        pushed[w:id()] = { from = f, to = w:frame() }
      end
    end
  end
end

-- a window nobody has moved since goes back to where it was
local function giveBack()
  for id, p in pairs(pushed) do
    local w = hs.window.get(id)
    if w and same(w:frame(), p.to) then w:setFrame(p.from, 0) end
  end
  pushed = {}
end

-- put the deck and the CLIP button side by side on the strip
function M.dock()
  local r = strip()
  if view then view:frame(hs.geometry.rect(r.x, r.y, r.w - CLIP_W, r.h)) end
  if type(_G.vclip) == "table" and _G.vclip.place then
    _G.vclip.place(hs.geometry.rect(r.x + r.w - CLIP_W, r.y, CLIP_W, r.h))
  end
end

local function build()
  local uc = hs.webview.usercontent.new("scenedeck")
  uc:setCallback(function(msg) onPage(msg.body) end)
  view = hs.webview.new(strip(), { developerExtrasEnabled = false }, uc)
    :windowStyle({ "titled", "resizable", "nonactivating" })   -- a normal window, not always-on-top
    :windowTitle("SCENES")
    :deleteOnClose(false)
    :closeOnEscape(false)
    :html(M.HTML)
end

function M.show()
  if not view then build() end
  view:show()
  M.dock()
  M.roomTimer = hs.timer.doAfter(0.5, makeRoom)   -- never during a config load
  connect()
end

function M.hide()
  if view then view:hide() end
  giveBack()
end

-- visible while OBS runs; no focus is taken on show
M.watcher = hs.application.watcher.new(function(name, ev)
  if name ~= "OBS" and name ~= "OBS Studio" then return end
  if ev == hs.application.watcher.launched then hs.timer.doAfter(3, M.show) end
  if ev == hs.application.watcher.terminated then M.hide() end
end):start()
M.screens = hs.screen.watcher.new(function()
  M.screenTimer = hs.timer.doAfter(1, function() M.dock() makeRoom() end)
end):start()
if obsRunning() then M.show() end

_G.scenedeck = M
return M
