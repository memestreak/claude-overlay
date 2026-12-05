-- claude-overlay: a draw-only annotation layer for Hammerspoon.
--
-- What it can do:
--   * Draw arrows, boxes, circles and labels that fade out on their own.
--     Commands arrive as JSON files in run/inbox/. They are parsed as
--     data and validated; nothing in them is ever executed.
--   * Snapshot the on-screen windows of the allowed apps (APPS below)
--     when YOU press the snapshot hotkey. Nothing else can trigger a
--     snapshot.
--
-- What it cannot do: run code or shell commands, capture other apps or
-- the whole desktop, or click/type. The overlay is click-through.
--
-- Hotkeys:
--   F10  clear all annotations (the overlay stays on)
--   F11  turn the overlay on/off (starts OFF). Turning it off clears
--        drawings and deletes snapshots.
--   F12  snapshot the allowed apps' windows, turning the overlay on if
--        it's off

local M = {}

local ROOT = os.getenv("HOME") .. "/repos/claude-overlay"
local RUN = ROOT .. "/run"
local INBOX = RUN .. "/inbox"
local SNAPS = RUN .. "/snapshots"
local STATUS = RUN .. "/status.json"

-- Only windows owned by these apps are ever captured (plus any app whose
-- name contains "playtime" or "helgobox"). Names are the owning
-- process's name as Activity Monitor shows it, matched exactly.
local APPS = {
  REAPER = true, Playtime = true, Helgobox = true,
  -- Autodesk Fusion: its bundle name is "Fusion" and its executable
  -- "Autodesk Fusion"; list both until we see which one macOS reports.
  Fusion = true, ["Autodesk Fusion"] = true,
  Claude = true, -- Claude desktop app
  Live = true,   -- Ableton Live
}
-- Window levels below the Dock (20): normal (0) and floating panels such
-- as Playtime's window. Excludes the Dock, menus and system overlays.
local MAX_WINDOW_LAYER = 19
-- Snapshot pixels per screen point. 1 keeps uploads small; 2 is sharper.
local SNAPSHOT_SCALE = 1

local SNAPSHOT_MAX_AGE = 10 * 60 -- seconds
local DEFAULT_TTL = 20           -- seconds an annotation stays up
local MAX_TTL = 300
local MAX_ANNOTATIONS = 30
local MAX_TEXT = 200
local MAX_FILE_BYTES = 64 * 1024
local MAX_CMDS_PER_FILE = 50
local WRAP_CHARS = 40

local FONT = "Helvetica Neue"
local FONT_SIZE = 17

local COLORS = {
  red = { red = 1, green = 0.25, blue = 0.2, alpha = 1 },
  yellow = { red = 1, green = 0.84, blue = 0.05, alpha = 1 },
  green = { red = 0.2, green = 0.85, blue = 0.35, alpha = 1 },
  blue = { red = 0.3, green = 0.65, blue = 1, alpha = 1 },
}
local OUTLINE = { red = 0, green = 0, blue = 0, alpha = 0.8 }
local LABEL_BG = { red = 0.08, green = 0.08, blue = 0.1, alpha = 0.9 }
local WHITE = { white = 1, alpha = 1 }

local enabled = false
local annotations = {}
local canvases = {}      -- screen id -> hs.canvas
local snapWindows = {}   -- "w1" -> CGWindowNumber, from the last snapshot
local lastSnapshotAt = nil
local watcher, tick, screenWatcher
local hotkeys = {}
local setEnabled -- defined below; used by takeSnapshot

------------------------------------------------------------------------
-- Files

local function ensureDirs()
  for _, d in ipairs({ RUN, INBOX, SNAPS }) do
    if not hs.fs.attributes(d) then hs.fs.mkdir(d) end
  end
end

local function deleteSnapshotFiles()
  for f in hs.fs.dir(SNAPS) do
    if f ~= "." and f ~= ".." then os.remove(SNAPS .. "/" .. f) end
  end
  lastSnapshotAt = nil
end

local function writeStatus(applied, errors)
  hs.json.write({
    enabled = enabled,
    time = os.date("%Y-%m-%d %H:%M:%S"),
    applied = applied,
    errors = errors,
    annotations = #annotations,
    snapshotAgeSeconds = lastSnapshotAt and (os.time() - lastSnapshotAt),
  }, STATUS, true, true)
end

------------------------------------------------------------------------
-- Windows (CGWindowList; needs Screen Recording, not Accessibility)

local function allowedOwner(name)
  if APPS[name] then return true end
  local l = name:lower()
  return l:find("playtime", 1, true) ~= nil or l:find("helgobox", 1, true) ~= nil
end

local function allowedWindows()
  local out = {}
  for _, w in ipairs(hs.window.list() or {}) do
    local b = w.kCGWindowBounds
    local layer = w.kCGWindowLayer or 0
    if allowedOwner(w.kCGWindowOwnerName or "")
        and layer >= 0 and layer <= MAX_WINDOW_LAYER
        and (w.kCGWindowAlpha or 1) > 0
        and b and b.Width > 80 and b.Height > 80 then
      table.insert(out, {
        id = w.kCGWindowNumber,
        app = w.kCGWindowOwnerName,
        title = w.kCGWindowName or "",
        layer = layer,
        frame = { x = b.X, y = b.Y, w = b.Width, h = b.Height },
      })
    end
  end
  return out
end

local function currentFrame(id)
  for _, w in ipairs(hs.window.list() or {}) do
    if w.kCGWindowNumber == id then
      local b = w.kCGWindowBounds
      return { x = b.X, y = b.Y, w = b.Width, h = b.Height }
    end
  end
end

local function takeSnapshot()
  -- Pressing F12 is an explicit "look now", so it also turns the overlay on.
  if not enabled then setEnabled(true) end
  deleteSnapshotFiles()
  snapWindows = {}
  local wins = allowedWindows()
  if #wins == 0 then
    hs.alert.show("No allowed app windows on screen", 1.5)
    return
  end
  local stamp = os.date("%Y%m%d-%H%M%S")
  local manifest = { taken = stamp, scale = SNAPSHOT_SCALE, windows = {} }
  local failed = 0
  for i, w in ipairs(wins) do
    local img = hs.window.snapshotForID(w.id)
    if img then
      img = img:setSize({ w = w.frame.w * SNAPSHOT_SCALE,
                          h = w.frame.h * SNAPSHOT_SCALE }, true) or img
      local sid = "w" .. i
      local name = string.format("%s-%s.png", stamp, sid)
      -- true: write the image at its size() as pixels. Without it, a
      -- Retina capture keeps its 2x backing pixels whatever size we set.
      img:saveToFile(SNAPS .. "/" .. name, true)
      snapWindows[sid] = w.id
      table.insert(manifest.windows, {
        id = sid, app = w.app, title = w.title, layer = w.layer,
        file = name, frame = w.frame,
      })
    else
      failed = failed + 1
    end
  end
  hs.json.write(manifest, SNAPS .. "/latest.json", true, true)
  lastSnapshotAt = os.time()
  if #manifest.windows == 0 then
    hs.alert.show("📷 Capture failed: check Screen Recording permission, "
      .. "then quit and relaunch Hammerspoon", 3)
  else
    hs.alert.show(string.format("📷 Snapshot of %d window(s) for Claude%s",
      #manifest.windows, failed > 0 and (" (" .. failed .. " failed)") or ""), 1.5)
  end
  writeStatus(0, {})
end

------------------------------------------------------------------------
-- Drawing

local function wrap(s)
  local lines, line = {}, ""
  for word in s:gmatch("%S+") do
    if #line == 0 then
      line = word
    elseif #line + 1 + #word <= WRAP_CHARS then
      line = line .. " " .. word
    else
      table.insert(lines, line)
      line = word
    end
  end
  if #line > 0 then table.insert(lines, line) end
  return lines
end

-- Label box. (x, y) is its center when centered, else its top-left.
-- o is the canvas frame, used to keep the label on screen.
local function labelElements(text, x, y, color, centered, o)
  local lines = wrap(text)
  local style = { font = FONT, size = FONT_SIZE }
  local w, lineH = 0, hs.drawing.getTextDrawingSize("Ag", style).h
  for _, l in ipairs(lines) do
    w = math.max(w, hs.drawing.getTextDrawingSize(l, style).w)
  end
  local pad = 8
  local bw, bh = w + 2 * pad + 4, #lines * lineH + 2 * pad
  local bx, by = x, y
  if centered then bx, by = x - bw / 2, y - bh / 2 end
  bx = math.max(4, math.min(bx, o.w - bw - 4))
  by = math.max(4, math.min(by, o.h - bh - 4))
  return {
    { type = "rectangle", action = "strokeAndFill",
      frame = { x = bx, y = by, w = bw, h = bh },
      roundedRectRadii = { xRadius = 6, yRadius = 6 },
      fillColor = LABEL_BG, strokeColor = color, strokeWidth = 2 },
    { type = "text", text = table.concat(lines, "\n"),
      textFont = FONT, textSize = FONT_SIZE, textColor = WHITE,
      frame = { x = bx + pad, y = by + pad, w = bw - 2 * pad + 4,
                h = bh - 2 * pad + 4 } },
  }
end

local function stroked(el, color, width)
  local outline = {}
  for k, v in pairs(el) do outline[k] = v end
  outline.strokeColor, outline.strokeWidth = OUTLINE, width + 4
  local main = {}
  for k, v in pairs(el) do main[k] = v end
  main.strokeColor, main.strokeWidth = color, width
  return outline, main
end

local function elementsFor(a, o)
  local els = {}
  local function add(...) for _, e in ipairs({ ... }) do table.insert(els, e) end end
  local c = a.color
  if a.kind == "arrow" then
    local x1, y1 = a.x1 - o.x, a.y1 - o.y
    local x2, y2 = a.x2 - o.x, a.y2 - o.y
    local ang = math.atan(y2 - y1, x2 - x1)
    local hl, ha = 24, 0.45
    local p1 = { x = x2 - hl * math.cos(ang - ha), y = y2 - hl * math.sin(ang - ha) }
    local p2 = { x = x2 - hl * math.cos(ang + ha), y = y2 - hl * math.sin(ang + ha) }
    local bx, by = x2 - hl * 0.8 * math.cos(ang), y2 - hl * 0.8 * math.sin(ang)
    add(stroked({ type = "segments", action = "stroke", strokeCapStyle = "round",
      coordinates = { { x = x1, y = y1 }, { x = bx, y = by } } }, c, 5))
    add({ type = "segments", action = "strokeAndFill", closed = true,
      coordinates = { { x = x2, y = y2 }, p1, p2 },
      fillColor = c, strokeColor = OUTLINE, strokeWidth = 2 })
    if a.text then add(table.unpack(labelElements(a.text, x1, y1, c, true, o))) end
  elseif a.kind == "box" then
    local f = { x = a.x - o.x, y = a.y - o.y, w = a.w, h = a.h }
    add(stroked({ type = "rectangle", action = "stroke", frame = f,
      roundedRectRadii = { xRadius = 6, yRadius = 6 } }, c, 4))
    if a.text then
      add(table.unpack(labelElements(a.text, f.x, f.y + f.h + 6, c, false, o)))
    end
  elseif a.kind == "circle" then
    local cx, cy = a.x - o.x, a.y - o.y
    add(stroked({ type = "circle", action = "stroke",
      center = { x = cx, y = cy }, radius = a.r }, c, 4))
    if a.text then
      add(table.unpack(labelElements(a.text, cx - a.r, cy + a.r + 6, c, false, o)))
    end
  elseif a.kind == "label" then
    add(table.unpack(labelElements(a.text, a.x - o.x, a.y - o.y, c, false, o)))
  end
  return els
end

local function screenFor(x, y)
  local p = hs.geometry.point(x, y)
  for _, s in ipairs(hs.screen.allScreens()) do
    if p:inside(s:fullFrame()) then return s end
  end
  return hs.screen.primaryScreen()
end

local function canvasFor(s)
  local c = canvases[s:id()]
  if not c then
    c = hs.canvas.new(s:fullFrame())
    c:level(hs.canvas.windowLevels.overlay)
    c:behavior({ "canJoinAllSpaces", "stationary" })
    c:clickActivating(false)
    canvases[s:id()] = c
  end
  return c
end

local function render()
  local perScreen = {}
  local function push(s, els)
    local list = perScreen[s:id()] or { screen = s, els = {} }
    for _, e in ipairs(els) do table.insert(list.els, e) end
    perScreen[s:id()] = list
  end
  if enabled then
    -- Persistent "I'm on" indicator, top-right of the primary screen.
    local ps = hs.screen.primaryScreen()
    local pf = ps:fullFrame()
    push(ps, labelElements("● Claude overlay", pf.w - 190, 32,
      COLORS.green, false, { x = 0, y = 0, w = pf.w, h = pf.h }))
    for _, a in ipairs(annotations) do
      local s = screenFor(a.x or a.x1, a.y or a.y1)
      push(s, elementsFor(a, s:fullFrame()))
    end
  end
  for id, c in pairs(canvases) do
    if not perScreen[id] then c:hide() end
  end
  for _, list in pairs(perScreen) do
    local c = canvasFor(list.screen)
    c:replaceElements(table.unpack(list.els))
    c:show()
  end
end

------------------------------------------------------------------------
-- Commands (JSON data only; strictly validated)

local function fail(msg) error(msg, 0) end
local function isNum(v) return type(v) == "number" and v == v and v > -1e5 and v < 1e5 end
local function isPt(v) return type(v) == "table" and isNum(v[1]) and isNum(v[2]) end

local function optText(v, required)
  if v == nil then
    if required then fail("text is required") end
    return nil
  end
  if type(v) ~= "string" then fail("text must be a string") end
  return v:sub(1, MAX_TEXT)
end

-- Returns a function mapping [x, y] to global screen points. With
-- "win": "w1", coordinates are points relative to that window's
-- top-left, tracked live so the drawing follows if the window moved.
local function resolver(cmd)
  if cmd.win == nil then
    return function(p) return p[1], p[2] end
  end
  if type(cmd.win) ~= "string" then fail('win must be a string like "w1"') end
  local id = snapWindows[cmd.win]
  if not id then fail("unknown window " .. cmd.win .. "; take a new snapshot") end
  local f = currentFrame(id)
  if not f then fail("window " .. cmd.win .. " is no longer on screen") end
  return function(p) return f.x + p[1], f.y + p[2] end
end

local builders = {
  arrow = function(cmd, at)
    if not (isPt(cmd.from) and isPt(cmd.to)) then
      fail("arrow needs from:[x,y] and to:[x,y]")
    end
    local x1, y1 = at(cmd.from)
    local x2, y2 = at(cmd.to)
    return { kind = "arrow", x1 = x1, y1 = y1, x2 = x2, y2 = y2,
      text = optText(cmd.text) }
  end,
  box = function(cmd, at)
    if not (isPt(cmd.at) and isPt(cmd.size)) then
      fail("box needs at:[x,y] and size:[w,h]")
    end
    local x, y = at(cmd.at)
    local w, h = cmd.size[1], cmd.size[2]
    if w < 4 or h < 4 or w > 8000 or h > 8000 then fail("box size out of range") end
    return { kind = "box", x = x, y = y, w = w, h = h, text = optText(cmd.text) }
  end,
  circle = function(cmd, at)
    if not (isPt(cmd.at) and isNum(cmd.radius)) then
      fail("circle needs at:[x,y] and radius")
    end
    if cmd.radius < 4 or cmd.radius > 1000 then fail("radius out of range") end
    local x, y = at(cmd.at)
    return { kind = "circle", x = x, y = y, r = cmd.radius, text = optText(cmd.text) }
  end,
  label = function(cmd, at)
    if not isPt(cmd.at) then fail("label needs at:[x,y]") end
    local x, y = at(cmd.at)
    return { kind = "label", x = x, y = y, text = optText(cmd.text, true) }
  end,
}

local function apply(cmd)
  if type(cmd) ~= "table" or type(cmd.cmd) ~= "string" then
    fail('each command must be an object with a "cmd" string')
  end
  if cmd.cmd == "clear" then
    annotations = {}
    return
  end
  local build = builders[cmd.cmd]
  if not build then fail("unknown cmd: " .. cmd.cmd:sub(1, 20)) end
  local a = build(cmd, resolver(cmd))
  if cmd.color ~= nil and not COLORS[cmd.color] then
    fail("color must be red, yellow, green or blue")
  end
  a.color = COLORS[cmd.color or "red"]
  local ttl = cmd.ttl
  if ttl == nil then ttl = DEFAULT_TTL end
  if not isNum(ttl) or ttl < 1 or ttl > MAX_TTL then
    fail("ttl must be 1.." .. MAX_TTL .. " seconds")
  end
  a.expires = os.time() + ttl
  table.insert(annotations, a)
  while #annotations > MAX_ANNOTATIONS do table.remove(annotations, 1) end
end

local function readInbox()
  local files = {}
  for f in hs.fs.dir(INBOX) do
    if f:match("^[%w_-][%w._-]*%.json$") then table.insert(files, f) end
  end
  if #files == 0 then return end
  table.sort(files)
  local applied, errors = 0, {}
  for _, f in ipairs(files) do
    local path = INBOX .. "/" .. f
    local link = hs.fs.symlinkAttributes(path)
    local data
    if link and link.mode == "file" and link.size <= MAX_FILE_BYTES then
      local fh = io.open(path, "r")
      if fh then
        data = fh:read("a")
        fh:close()
      end
    end
    os.remove(path)
    if not enabled then
      table.insert(errors, f .. ": ignored, overlay is OFF")
    elseif not data then
      table.insert(errors, f .. ": not a regular file or too large")
    else
      local ok, decoded = pcall(hs.json.decode, data)
      if not ok or type(decoded) ~= "table" then
        table.insert(errors, f .. ": invalid JSON")
      else
        local list = decoded.cmd ~= nil and { decoded } or decoded
        for i, cmd in ipairs(list) do
          if i > MAX_CMDS_PER_FILE then break end
          local ok2, err = pcall(apply, cmd)
          if ok2 then
            applied = applied + 1
          else
            table.insert(errors, f .. " #" .. i .. ": " .. tostring(err))
          end
        end
      end
    end
  end
  render()
  writeStatus(applied, errors)
end

------------------------------------------------------------------------
-- Lifecycle

local function onTick()
  local now = os.time()
  local kept = {}
  for _, a in ipairs(annotations) do
    if a.expires > now then table.insert(kept, a) end
  end
  if #kept ~= #annotations then
    annotations = kept
    render()
  end
  if lastSnapshotAt and now - lastSnapshotAt > SNAPSHOT_MAX_AGE then
    deleteSnapshotFiles()
  end
end

function setEnabled(on)
  enabled = on
  if not on then
    annotations = {}
    snapWindows = {}
    deleteSnapshotFiles()
  end
  render()
  hs.alert.show(on and "Claude overlay ON" or "Claude overlay OFF", 1)
  writeStatus(0, {})
end

function M.start()
  ensureDirs()
  deleteSnapshotFiles()
  for f in hs.fs.dir(INBOX) do -- drop anything queued while not running
    if f ~= "." and f ~= ".." then os.remove(INBOX .. "/" .. f) end
  end
  watcher = hs.pathwatcher.new(INBOX, readInbox):start()
  tick = hs.timer.doEvery(1, onTick)
  screenWatcher = hs.screen.watcher.new(function()
    for _, c in pairs(canvases) do c:delete() end
    canvases = {}
    render()
  end):start()
  table.insert(hotkeys, hs.hotkey.bind({}, "f11",
    function() setEnabled(not enabled) end))
  table.insert(hotkeys, hs.hotkey.bind({}, "f12", takeSnapshot))
  table.insert(hotkeys, hs.hotkey.bind({}, "f10", function()
    annotations = {}
    render()
    writeStatus(0, {})
  end))
  writeStatus(0, {})
  return M
end

function M.stop()
  enabled = false
  if watcher then watcher:stop() end
  if tick then tick:stop() end
  if screenWatcher then screenWatcher:stop() end
  for _, h in ipairs(hotkeys) do h:delete() end
  hotkeys = {}
  for _, c in pairs(canvases) do c:delete() end
  canvases = {}
  annotations = {}
  deleteSnapshotFiles()
end

return M
