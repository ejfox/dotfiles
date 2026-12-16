-- offhours: full-screen evening cover, drawn from ~/.local/state/offhours/tonight.json.
-- The iMac gets the one thing; the Dell gets Things Today and the robots. Double-click dismisses.
-- Loaded on demand by bin/offhours via `hs -c dofile(...)`; init.lua stays untouched.
local M = {}
local FONT, BOLD = ".AppleSystemUIFont", ".AppleSystemUIFontBold"
local GREY, DIM, FAINT = { white = 0.85 }, { white = 0.45 }, { white = 0.22 }

function M.off()
  for _, c in ipairs(_G.offhoursCov or {}) do c:delete() end
  _G.offhoursCov = nil
  return "off"
end

local function text(t, size, color, font, x, y, w, h)
  return { type = "text", text = t, textSize = size, textColor = color, textFont = font or FONT,
    frame = { x = x, y = y, w = w, h = h } }
end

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
      text("double-click to dismiss", math.floor(small * 0.6), FAINT, FONT, pad, h - pad * 0.6, w, small),
    }
  end
end

-- Dell (portrait): the list, the robots, the midori rule.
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
      local h2 = body * 1.35 * n
      els[#els + 1] = text(t, body, GREY, FONT, pad, y, w - 2 * pad, h2 + body * 4)
      y = y + h2 + body * 2.5
    end
    local things = {}
    for _, t in ipairs(p.things or {}) do things[#things + 1] = "○  " .. t end
    els[#els + 1] = text(os.date("%A, %B ") .. tonumber(os.date("%d")), head, DIM, FONT, pad, y - head * 2.6, w - 2 * pad, head * 1.8)
    section("THINGS, TODAY", things, "Nothing. Good.")
    section("THE ROBOTS HAVE IT", p.robots or {}, "Nothing running. Nothing to check.")
    els[#els + 1] = text("Just one more thing? Write the next step in the midori,\ndraw an arrow, leave it for tomorrow.",
      head * 1.2, DIM, FONT, pad, h - pad - head * 5, w - 2 * pad, head * 4)
    els[#els + 1] = text("double-click to dismiss", math.floor(head * 0.7), FAINT, FONT, pad, h - pad * 0.6, w, head)
    return els
  end
end

function M.show(path)
  M.off()
  _G.offhoursCov = {}
  local p = hs.json.read(path)
  if not p then return "no pick at " .. path end
  local shown = 0
  for _, s in ipairs(hs.screen.allScreens()) do
    local f = s:fullFrame()
    if f.h > f.w then cover(s, dell(p)) else cover(s, imac(p)) end
    shown = shown + 1
  end
  return shown .. " screens: " .. p.headline
end

return M
