--[[
  lymsec.lua  -  Lymanos Security (stripped-down Lymanos for the campus security server)

  Apps:
    Security      full screen when open. Tabs:
                    Dashboard  campus map: zones, doors, turrets and entity
                               detectors, with a list to add / edit them. A door can
                               be linked to a Door Controller + a Mag Card Reader:
                               a valid badge swipe (high enough level) opens it for
                               a few seconds
                    Turrets    every entity detector and energy turret: pick a
                               detector, SCAN, see targets on a radar, click one,
                               AIM or FIRE a turret at it (manual only)
                    Badges     make badges (name + access level), written to a card
                               in the Card Writer; test them on a Mag Reader / RFID Reader
                    Events     coming later
    My Computer   storage, memory, power and hardware details
    Settings      your name, system name, lock screen, desktop color, and the
                  security options (scan radius, aim height, fire confirmation...)

  Hardware (all OpenSecurity blocks are OpenComputers components: connect them
  to this computer with OC cable - a Relay / Switch does NOT pass components):
    os_entdetector    Entity Detector   scanPlayers / scanEntities
    os_energyturret   Energy Turret     powerOn, setArmed, extendShaft, moveTo, fire
    os_cardwriter     Card Writer       write(data, label, locked)
    os_rfidreader     RFID Reader       (optional) badge test scan
    os_magreader      Mag Card Reader   swipe a badge -> magData event (opens linked doors)
    os_door           Door Controller   touching a Security Door: toggle / isOpen
  Turrets run on OC energy from this computer's network (power converter or
  capacitors on the same cable).

  Files written on this computer:
    /home/lymsec_data.dat       zones, doors, turret + detector setup, badges
    /home/lymsec_settings.dat   Settings app

  Needs: tier 3 GPU + tier 3 screen (160x50), mouse + keyboard.
  Every turret / detector / reader counts as a component: a tier 3 CPU allows 16
  in total (GPU, screen, disks included). Use a server rack + component buses for more.
  Exit: Start > Shut Down or Ctrl+C.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  PLAYER_NAME = nil,           -- default name; normally set in the Settings app
  DATA_FILE = "/home/lymsec_data.dat",
  SETTINGS_FILE = "/home/lymsec_settings.dat",
  MOVE_TIMEOUT = 4,            -- seconds to wait for a turret to finish turning before firing anyway
  FIRE_RESCAN = 1.5,           -- rescan the detector this many seconds after firing (0 = don't)
  -- component names (the first one found is used)
  DETECTOR = { "os_entdetector", "os_entitydetector" },
  TURRET = { "os_energyturret" },
  WRITER = { "os_cardwriter", "os_rfidwriter" },
  RFID = { "os_rfidreader" },
  MAGREADER = { "os_magreader" },
  DOORCTRL = { "os_door", "os_doorcontroller" },
  LINK_SECONDS = 30,           -- "Link reader": swipe within this many seconds
}

--------------------------------------------------------------- MODULES
local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local filesystem    = require("filesystem")
local serialization = require("serialization")
local unicode       = require("unicode")
local term          = require("term")

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

-- SCREEN BUFFER: every app draws into a copy of the screen kept in memory, and
-- gpu.flush() (once per main-loop pass) sends only the cells that changed to
-- the real GPU. The screen never shows a half-drawn frame - no flicker.
local rgpu = component.gpu
local gpu
do
  local SW, SH = rgpu.getResolution()
  local P = 16777216                          -- colors packed as fg * P + bg
  local wc, wk, hc, hk = {}, {}, {}, {}       -- wanted / on screen: char, colors
  local lo, hi = {}, {}                       -- per row: columns touched since the last flush
  local cf, cb = 0xFFFFFF, 0x000000           -- colors the program has set
  local rf, rb                                -- colors the real GPU has
  local CH = "[\0-\127\194-\244][\128-\191]*" -- one UTF-8 character
  local function touch(y, a, b)
    if not lo[y] or a < lo[y] then lo[y] = a end
    if not hi[y] or b > hi[y] then hi[y] = b end
  end
  gpu = setmetatable({}, { __index = rgpu })
  function gpu.setForeground(c) local o = cf; cf = c; return o end
  function gpu.setBackground(c) local o = cb; cb = c; return o end
  function gpu.getForeground() return cf end
  function gpu.getBackground() return cb end
  function gpu.set(x, y, s, vertical)
    local k, i = cf * P + cb, 0
    if vertical then
      for ch in s:gmatch(CH) do
        local yy = y + i
        if yy >= 1 and yy <= SH and x >= 1 and x <= SW then
          local idx = (yy - 1) * SW + x
          wc[idx], wk[idx] = ch, k
          touch(yy, x, x)
        end
        i = i + 1
      end
    elseif y >= 1 and y <= SH then
      local base, first = (y - 1) * SW, nil
      for ch in s:gmatch(CH) do
        local xx = x + i
        if xx >= 1 and xx <= SW then wc[base + xx], wk[base + xx] = ch, k; first = first or xx end
        i = i + 1
      end
      if first then touch(y, first, min(SW, x + i - 1)) end
    end
    return true
  end
  function gpu.fill(x, y, w, h, ch)
    local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(1, y), min(SH, y + h - 1)
    if x1 > x2 or y1 > y2 then return true end
    local k = cf * P + cb
    ch = (ch or " "):match(CH) or " "
    for yy = y1, y2 do
      local base = (yy - 1) * SW
      for xx = x1, x2 do wc[base + xx], wk[base + xx] = ch, k end
      touch(yy, x1, x2)
    end
    return true
  end
  function gpu.setResolution(w, h)
    local ok = rgpu.setResolution(w, h)
    SW, SH = w, h
    wc, wk, hc, hk, lo, hi, rf, rb = {}, {}, {}, {}, {}, {}, nil, nil
    return ok
  end
  -- send what changed: runs of cells with the same colors become one gpu.set,
  -- grouped by color so each color pair is set once per flush
  local rx, ry, rs, rbg, rfg, ord = {}, {}, {}, {}, {}, {}
  local function byColor(a, b)
    if rbg[a] ~= rbg[b] then return rbg[a] < rbg[b] end
    return rfg[a] < rfg[b]
  end
  function gpu.flush()
    local n = 0
    for y = 1, SH do
      local a = lo[y]
      if a then
        local b = hi[y]
        lo[y], hi[y] = nil, nil
        local base, x = (y - 1) * SW, a
        while x <= b do
          local i = base + x
          local c, k = wc[i], wk[i]
          local hk0 = hk[i]
          if c ~= nil and (c ~= hc[i] or (k ~= hk0 and not (c == " " and hk0 and k % P == hk0 % P))) then
            local bgc = k % P
            local fgc = c ~= " " and (k - bgc) / P or nil
            local parts = { c }
            hc[i], hk[i] = c, k
            local x2 = x + 1
            while x2 <= b do
              local j = base + x2
              local cj, kj = wc[j], wk[j]
              if cj == nil or kj % P ~= bgc then break end
              if cj ~= " " then
                local fj = (kj - bgc) / P
                if fgc and fj ~= fgc then break end
                fgc = fj
              end
              parts[#parts + 1] = cj
              hc[j], hk[j] = cj, kj
              x2 = x2 + 1
            end
            n = n + 1
            rx[n], ry[n], rs[n], rbg[n], rfg[n] = x, y, table.concat(parts), bgc, fgc or -1
            ord[n] = n
            x = x2
          else
            x = x + 1
          end
        end
      end
    end
    if n == 0 then return end
    for i = n + 1, #ord do ord[i] = nil end
    if n > 1 then table.sort(ord, byColor) end
    for k = 1, n do
      local i = ord[k]
      local bgc, fgc = rbg[i], rfg[i]
      if bgc ~= rb then rgpu.setBackground(bgc); rb = bgc end
      if fgc >= 0 and fgc ~= rf then rgpu.setForeground(fgc); rf = fgc end
      rgpu.set(rx[i], ry[i], rs[i])
      rs[i] = nil
    end
  end
end

---------------------------------------------------------------- SETTINGS
-- Values changed in the Settings app, saved as a small text table.
local SETTINGS = {
  userName = nil,       -- your name (shown on the lock screen)
  systemName = "Lymanos Security",
  lockMins = 30,        -- auto-lock after this many idle minutes (0 = never)
  lockStyle = 1,        -- lock screen color theme
  clock24 = false,      -- 24-hour clock on the taskbar and lock screen
  desk = 5,             -- desktop color
  -- security
  radius = 16,          -- default scan radius (blocks, 1-64)
  aimHeight = 1.0,      -- aim this far above an entity's feet (blocks)
  confirmFire = 2,      -- ask before firing: 1 never, 2 at players, 3 always
  safeLine = true,      -- warn when another player is near the line of fire
  mapLabels = true,     -- names next to markers on the Dashboard map
  lockCards = true,     -- lock badge cards after writing (nobody can rewrite them)
  aimStep = 2,          -- degrees per click of the manual aim buttons
}
local DESK_COLORS = {
  { "Teal", 0x008080 }, { "Navy", 0x10306A }, { "Forest", 0x2F5F3F },
  { "Plum", 0x5A2D5A }, { "Slate", 0x3A4A5A }, { "Black", 0x101010 },
}
do
  local f = io.open(CONFIG.SETTINGS_FILE, "r")
  if f then
    local raw = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, raw)
    if ok and type(t) == "table" then
      for k, v in pairs(t) do if k ~= "_" then SETTINGS[k] = v end end
    end
  end
end
local function saveSettings()
  local f = io.open(CONFIG.SETTINGS_FILE, "w")
  if f then f:write(serialization.serialize(SETTINGS)); f:close() end
end

--------------------------------------------------------- 98 PALETTE
local K = {
  desk   = (DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1])[2],
  face   = 0xC0C0C0,
  hi     = 0xFFFFFF,
  sh     = 0x808080,
  black  = 0x000000,
  white  = 0xFFFFFF,
  navy   = 0x000080,
  title2 = 0x1084D0,
  track  = 0xE0E0E0,
  grid   = 0xC8C8C8,
  green  = 0x008000,
  red    = 0xC00000,
}
local PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or "Security"

------------------------------------------------------- REAL-WORLD TIME
local TIME_PATHS = { "/tmp/.lymanos_clock", "/home/.lymanos_clock" }
local clockOK = false

local function now()
  for _, p in ipairs(TIME_PATHS) do
    local f = io.open(p, "w")
    if f then
      f:write("t"); f:close()
      local v = filesystem.lastModified(p)
      if v and v > 1e9 then
        clockOK = true
        return v > 1e11 and v / 1000 or v
      end
    end
  end
  clockOK = false
  return computer.uptime()
end

local function civilFromDays(z)
  z = z + 719468
  local era = floor(z / 146097)
  local doe = z - era * 146097
  local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
  local mp = floor((5 * doy + 2) / 153)
  local d = doy - floor((153 * mp + 2) / 5) + 1
  local m = mp < 10 and mp + 3 or mp - 9
  if m <= 2 then y = y + 1 end
  return y, m, d
end

local function daysFromCivil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = floor(y / 400)
  local yoe = y - era * 400
  local mp = m > 2 and m - 3 or m + 9
  local doy = floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

local function nthSunday(y, m, n)
  local first = daysFromCivil(y, m, 1)
  return first + (7 - (first + 4) % 7) % 7 + (n - 1) * 7
end

local function toEastern(utc)
  local y = civilFromDays(floor(utc / 86400))
  local dst = utc >= nthSunday(y, 3, 2) * 86400 + 7 * 3600
          and utc <  nthSunday(y, 11, 1) * 86400 + 6 * 3600
  local loc = floor(utc) + (dst and -4 or -5) * 3600
  local days = floor(loc / 86400)
  local secs = loc - days * 86400
  local yy, mm, dd = civilFromDays(days)
  return { year = yy, month = mm, day = dd, hour = floor(secs / 3600),
           min = floor(secs % 3600 / 60), sec = secs % 60, tz = dst and "EDT" or "EST",
           wday = ({ [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" })[(days + 4) % 7] }
end

------------------------------------------------------------ FORMATTING
local function commas(n)
  local s = string.format("%d", floor(n + 0.5))
  local k
  repeat s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2") until k == 0
  return s
end

local function fmtDur(s)
  s = max(0, floor(s + 0.5))
  return string.format("%02d:%02d:%02d", floor(s / 3600), floor(s % 3600 / 60), s % 60)
end

local function fmtDurLong(s)
  s = max(0, floor(s + 0.5))
  local h, m, sec = floor(s / 3600), floor(s % 3600 / 60), s % 60
  if h > 0 then return string.format("%dh %02dm %02ds", h, m, sec) end
  if m > 0 then return string.format("%dm %02ds", m, sec) end
  return string.format("%ds", sec)
end

local function h12(e)
  local h = e.hour % 12
  return h == 0 and 12 or h, e.hour < 12 and "AM" or "PM"
end

local function fmtStamp(t)
  if not t or t < 1e9 then return "--" end
  local e = toEastern(t)
  if SETTINGS.clock24 then return string.format("%02d/%02d %02d:%02d:%02d", e.month, e.day, e.hour, e.min, e.sec) end
  local h, ap = h12(e)
  return string.format("%02d/%02d %2d:%02d:%02d %s", e.month, e.day, h, e.min, e.sec, ap)
end

local function fmtTray(t)
  if not clockOK then return "--:--" end
  local e = toEastern(t)
  if SETTINGS.clock24 then return string.format("%02d:%02d", e.hour, e.min) end
  local h, ap = h12(e)
  return string.format("%d:%02d %s", h, e.min, ap)
end

----------------------------------------------------------------- FILES
local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local function writeFile(path, s)
  local f = io.open(path, "w")
  if f then f:write(s); f:close() end
end

------------------------------------------------------------- GPU HELPERS
local W, H = 160, 50
local curFG, curBG
local function fg(c) if c ~= curFG then gpu.setForeground(c); curFG = c end end
local function bg(c) if c ~= curBG then gpu.setBackground(c); curBG = c end end

local function text(x, y, s, f, b)
  if b then bg(b) end
  if f then fg(f) end
  gpu.set(x, y, s)
end

local function vtext(x, y, s, f, b)
  bg(b); fg(f)
  gpu.set(x, y, s, true)
end

local function fill(x, y, w, h, c, ch)
  if w <= 0 or h <= 0 then return end
  bg(c)
  gpu.fill(x, y, w, h, ch or " ")
end

local function fit(s, w, align)
  s = tostring(s)
  if w <= 0 then return "" end
  local len = unicode.len(s)
  if len > w then return unicode.sub(s, 1, w) end
  if align == "right" then return string.rep(" ", w - len) .. s end
  if align == "center" then
    local l = floor((w - len) / 2)
    return string.rep(" ", l) .. s .. string.rep(" ", w - len - l)
  end
  return s .. string.rep(" ", w - len)
end

local function textW(x, y, w, s, f, b, align) if w > 0 then text(x, y, fit(s, w, align), f, b) end end

local function lerp(c1, c2, f)
  local function ch(c, sh) return floor(c / sh) % 256 end
  local r = floor(ch(c1, 65536) + (ch(c2, 65536) - ch(c1, 65536)) * f)
  local g = floor(ch(c1, 256) + (ch(c2, 256) - ch(c1, 256)) * f)
  local b = floor(ch(c1, 1) + (ch(c2, 1) - ch(c1, 1)) * f)
  return r * 65536 + g * 256 + b
end

-- 3D bevel box. kind = "raised" | "sunken"
local function bevel(x, y, w, h, kind, edge, inner)
  local tl, br = K.hi, K.sh
  if kind == "sunken" then tl, br = K.sh, K.hi end
  fill(x + 1, y + 1, w - 2, h - 2, inner)
  text(x, y, "┌" .. string.rep("─", w - 2), tl, edge)
  text(x + w - 1, y, "┐", br, edge)
  if h > 2 then
    vtext(x, y + 1, string.rep("│", h - 2), tl, edge)
    vtext(x + w - 1, y + 1, string.rep("│", h - 2), br, edge)
  end
  text(x, y + h - 1, "└", tl, edge)
  text(x + 1, y + h - 1, string.rep("─", w - 2) .. "┘", br, edge)
end

local function groupBox(x, y, w, h, label)
  fill(x, y, w, h, K.face)
  text(x, y, "┌" .. string.rep("─", w - 2) .. "┐", K.sh, K.face)
  vtext(x, y + 1, string.rep("│", h - 2), K.sh, K.face)
  vtext(x + w - 1, y + 1, string.rep("│", h - 2), K.sh, K.face)
  text(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘", K.sh, K.face)
  text(x + 2, y, " " .. label .. " ", K.black, K.face)
end

local function titleBar(x, y, w, title, active)
  local c1 = active and K.navy or K.sh
  local c2 = active and K.title2 or 0xB8B8B8
  local s = fit(" " .. title, w)
  local seg = 8
  fg(K.white)
  for i = 0, w - 1, seg do
    local n = min(seg, w - i)
    bg(lerp(c1, c2, i / max(1, w - 1)))
    gpu.set(x + i, y, unicode.sub(s, i + 1, i + n))
  end
end

------------------------------------------------------------- HIT REGIONS
local regions = {}            -- normal UI
local taskRegions = {}        -- taskbar (rebuilt by drawTaskbar)
local overlay = nil           -- open menu, dialog or form: { regions = {...}, modal = bool, key = fn }

local function region(list, x, y, w, h, fn)
  list[#list + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

local function hit(list, x, y)
  for i = #list, 1, -1 do
    local r = list[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then
      r.fn(x, y)
      return true
    end
  end
  return false
end

local function button(list, x, y, w, label, fn, pressed)
  bevel(x, y, w, 3, pressed and "sunken" or "raised", K.face, K.face)
  textW(x + 1, y + 1, w - 2, label, K.black, K.face, "center")
  if list then region(list, x, y, w, 3, fn) end
end

--------------------------------------------------- HALF-BLOCK CANVAS
local HALF = unicode.char(0x2580)

-- All drawings share ONE reusable buffer (a flat list of colors).
local SCRATCH = { w = 0, h = 0, g = {} }
local function newCanvas(w, h, c)
  local g = SCRATCH.g
  for i = 1, w * h do g[i] = c end
  SCRATCH.w, SCRATCH.h = w, h
  return SCRATCH
end

local function cset(cv, x, y, c)
  if x >= 1 and x <= cv.w and y >= 1 and y <= cv.h then cv.g[(y - 1) * cv.w + x] = c end
end

local function cline(cv, x0, y0, x1, y1, c)
  local dx, dy = math.abs(x1 - x0), -math.abs(y1 - y0)
  local sx, sy = x0 < x1 and 1 or -1, y0 < y1 and 1 or -1
  local err = dx + dy
  while true do
    cset(cv, x0, y0, c)
    if x0 == x1 and y0 == y1 then break end
    local e2 = 2 * err
    if e2 >= dy then err = err + dy; x0 = x0 + sx end
    if e2 <= dx then err = err + dx; y0 = y0 + sy end
  end
end

local function crender(cv, sx, sy)
  local g, w = cv.g, cv.w
  for r = 1, ceil(cv.h / 2) do
    local ti = (r * 2 - 2) * w
    local bi = (r * 2 <= cv.h) and (r * 2 - 1) * w or ti
    local x = 1
    while x <= w do
      local t, b = g[ti + x], g[bi + x]
      local x2 = x + 1
      while x2 <= w and g[ti + x2] == t and g[bi + x2] == b do x2 = x2 + 1 end
      if t == b then
        bg(t); gpu.set(sx + x - 1, sy + r - 1, string.rep(" ", x2 - x))
      else
        bg(b); fg(t); gpu.set(sx + x - 1, sy + r - 1, string.rep(HALF, x2 - x))
      end
      x = x2
    end
  end
end

------------------------------------------------------------------ STATE
local running = true
local activeApp = "sec"       -- window in front: "sec" | "sys" | "settings" | nil (desktop)
local lockedFlag = false      -- lock screen up (set by LOCK)

-- Window geometry (My Computer, Settings). Security is full screen.
local WX, WY, WW, WH = 14, 2, 144, 44

--------------------------------------------------------------- DESKTOP
local function drawIcon(x, y, kind, label)
  if kind == "pc" then
    fill(x + 1, y, 6, 2, K.face)
    fill(x + 2, y, 4, 1, K.navy)
    fill(x + 2, y + 1, 4, 1, K.navy)
    fill(x + 2, y + 2, 4, 1, K.face)
  elseif kind == "bin" then
    text(x + 2, y, "▄▄▄▄", K.sh, K.desk)
    fill(x + 2, y + 1, 4, 2, K.face)
    text(x + 2, y + 1, "║║║║", K.sh, K.face)
  end
  textW(x - 2, y + 3, 12, label, K.white, K.desk, "center")
end

local drawAll                                            -- forward
local openSysApp, closeSysApp, sysAppOpen                -- forward (My Computer)
local openSettings, closeSettings, settingsOpen          -- forward (Settings)
local LOCK, SET, SEC                                     -- lock screen, Settings, Security (below)

local function drawDesktop()
  fill(1, 1, W, 46, K.desk)
  drawIcon(3, 2, "pc", "My Computer")
  region(regions, 1, 2, 12, 5, function() openSysApp(); drawAll() end)
  -- Security icon: a little shield
  text(4, 8, " ▐████▌ ", 0x3FB950, K.desk)
  text(4, 9, " ▐█◆◆█▌ ", 0x3FB950, K.desk)
  text(4, 10, "  ▀██▀  ", 0x3FB950, K.desk)
  textW(1, 12, 12, "Security", K.white, K.desk, "center")
  region(regions, 1, 8, 12, 5, function() SEC.open(); drawAll() end)
  -- Settings icon
  fill(4, 14, 8, 3, K.face)
  text(4, 14, "─●──────", K.navy, K.face)
  text(4, 15, "────●───", K.navy, K.face)
  text(4, 16, "──────●─", K.navy, K.face)
  textW(1, 17, 12, "Settings", K.white, K.desk, "center")
  region(regions, 1, 14, 12, 4, function() openSettings(); drawAll() end)
  drawIcon(3, 43, "bin", "Recycle Bin")
end

----------------------------------------------------------------- TASKBAR
local function drawTray(t)
  bevel(144, 48, 16, 3, "sunken", K.face, K.face)
  local st = SEC and SEC.stats()
  local col = K.sh
  if st and st.powered > 0 then col = K.red elseif st and st.turOn > 0 then col = K.green end
  text(146, 49, "◈", col, K.face)
  textW(148, 49, 11, fmtTray(t), K.black, K.face, "right")
end

local openStartMenu  -- forward

local function taskButton(x, w, label, app)
  local active = (activeApp == app)
  local face = active and 0xD8D8D8 or K.face
  bevel(x, 48, w, 3, active and "sunken" or "raised", K.face, face)
  textW(x + 1, 49, w - 2, label, K.black, face)
  region(taskRegions, x, 48, w, 3, function()
    if activeApp == app then activeApp = nil else activeApp = app end
    drawAll()
  end)
end

local function drawTaskbar(t)
  taskRegions = {}
  fill(1, 47, W, 4, K.face)
  text(1, 47, string.rep("▔", W), K.hi, K.face)
  button(taskRegions, 1, 48, 9, "◆ Start", function() openStartMenu() end, overlay and overlay.start)
  local list = {}
  if SEC.isOpen() then list[#list + 1] = { " ◈ Security", "sec" } end
  if sysAppOpen and sysAppOpen() then list[#list + 1] = { " ▣ My Computer", "sys" } end
  if settingsOpen and settingsOpen() then list[#list + 1] = { " ▣ Settings", "settings" } end
  local bw = min(25, floor(132 / max(1, #list)) - 1)
  for i, it in ipairs(list) do taskButton(11 + (i - 1) * (bw + 1), bw, it[1], it[2]) end
  drawTray(t)
end

-------------------------------------------------------- MENUS & DIALOGS
local dialogQueue = {}

local function nextDialogOrRedraw()
  if #dialogQueue > 0 then table.remove(dialogQueue, 1)()
  elseif running then drawAll() end
end

local function closeOverlay()
  overlay = nil
  nextDialogOrRedraw()
end

local function popupMenu(x, y, items, opts)
  opts = opts or {}
  local w = 4
  for _, it in ipairs(items) do w = max(w, unicode.len(it[1]) + 6) end
  local banner = opts.banner and 3 or 0
  local h = #items + 2
  if opts.above then y = y - h end
  overlay = { regions = {}, start = opts.start }
  drawAll(true)
  bevel(x, y, w + banner, h, "raised", K.face, K.face)
  if banner > 0 then
    for i = 1, h - 2 do
      bg(lerp(K.navy, K.title2, (i - 1) / max(1, h - 3)))
      fg(K.white)
      gpu.set(x + 1, y + i, "  ")
    end
    local word = tostring(SETTINGS.systemName or "Lymanos"):sub(1, h - 2)
    for i = 1, #word do
      local yy = y + h - 1 - #word + i - 1
      bg(lerp(K.navy, K.title2, (yy - y - 1) / max(1, h - 3)))
      gpu.set(x + 1, yy, word:sub(i, i) .. " ")
    end
  end
  for i, it in ipairs(items) do
    local iy = y + i
    if it[1] == "-" then
      text(x + 1 + banner, iy, string.rep("─", w - 2), K.sh, K.face)
    else
      textW(x + 1 + banner, iy, w - 2, "  " .. it[1], K.black, K.face)
      region(overlay.regions, x + 1 + banner, iy, w - 2, 1, function()
        overlay = { regions = {}, busy = true }
        it[2]()
        if overlay and overlay.busy then overlay = nil; nextDialogOrRedraw() end
      end)
    end
  end
end

local function dialog(title, lines, buttons)
  if lockedFlag then      -- the lock screen is up: show it after unlocking
    dialogQueue[#dialogQueue + 1] = function() dialog(title, lines, buttons) end
    return
  end
  local w = max(50, #buttons * 14 + 6)
  for _, l in ipairs(lines) do w = max(w, unicode.len(l) + 10) end
  local h = #lines + 8
  local x, y = floor((W - w) / 2), floor((46 - h) / 2)
  overlay = { regions = {}, modal = true, reshow = function() dialog(title, lines, buttons) end }
  drawAll(true)
  bevel(x, y, w, h, "raised", K.desk, K.face)
  titleBar(x + 1, y + 1, w - 2, title, true)
  text(x + w - 4, y + 1, " X ", K.black, K.face)
  region(overlay.regions, x + w - 4, y + 1, 3, 1, closeOverlay)
  text(x + 3, y + 3, "(i)", K.white, K.navy)
  for i, l in ipairs(lines) do text(x + 8, y + 2 + i, l, K.black, K.face) end
  local bw = 14
  local total = #buttons * bw + (#buttons - 1) * 2
  local bx = x + floor((w - total) / 2)
  for _, b in ipairs(buttons) do
    button(overlay.regions, bx, y + h - 4, bw, b[1], function()
      overlay = { regions = {}, modal = true, busy = true }
      if b[2] then b[2]() end
      if overlay and overlay.busy then overlay = nil; nextDialogOrRedraw() end
    end)
    bx = bx + bw + 2
  end
end

-- A modal form: a few labelled fields, OK / Cancel.
--   fields: { k = key, label = "X:", value = v, kind = "text" | "num" | "choice",
--             choices = {...} (choice), opt = true (may be left empty), max = length }
--   onOK(values) -> nil to close the form, or an error text to keep it open
local function form(title, fields, onOK, note)
  if lockedFlag then
    dialogQueue[#dialogQueue + 1] = function() form(title, fields, onOK, note) end
    return
  end
  for _, f in ipairs(fields) do
    if f.input == nil then f.input = f.value == nil and "" or tostring(f.value) end
  end
  local F = { focus = 1, err = nil }
  for i, f in ipairs(fields) do if f.kind ~= "choice" then F.focus = i; break end end
  local w = 72
  local h = #fields * 2 + 9
  local x, y = floor((W - w) / 2), max(1, floor((46 - h) / 2))
  local drawF, submit

  local function stepChoice(f, d)
    local cur = 1
    for i, c in ipairs(f.choices) do if c == f.input then cur = i end end
    f.input = f.choices[(cur - 1 + d) % #f.choices + 1]
  end

  submit = function()
    local vals = {}
    for _, f in ipairs(fields) do
      local s = tostring(f.input or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if f.kind == "num" then
        if s == "" then
          if not f.opt then F.err = f.label:gsub(":$", "") .. " needs a number."; return drawF() end
        else
          local n = tonumber(s)
          if not n then F.err = f.label:gsub(":$", "") .. " must be a number (like 120 or -45)."; return drawF() end
          vals[f.k] = n
        end
      else
        vals[f.k] = s
      end
    end
    overlay = { regions = {}, modal = true, busy = true }
    local err = onOK(vals)
    if err then
      F.err = err
      overlay = { regions = {}, modal = true }
      drawAll(true)
      return drawF()
    end
    if overlay and overlay.busy then overlay = nil; nextDialogOrRedraw() end
  end

  drawF = function()
    overlay.regions = {}
    overlay.key = function(ch, code)
      local f = fields[F.focus]
      if code == 28 or code == 156 then                       -- Enter: next field, OK on the last
        local nxt
        for i = F.focus + 1, #fields do if fields[i].kind ~= "choice" then nxt = i; break end end
        if nxt then F.focus = nxt; drawF() else submit() end
      elseif code == 15 or code == 208 then F.focus = F.focus % #fields + 1; drawF()       -- Tab / Down
      elseif code == 200 then F.focus = (F.focus - 2) % #fields + 1; drawF()               -- Up
      elseif f and f.kind == "choice" then
        if code == 203 then stepChoice(f, -1); drawF()
        elseif code == 205 or code == 57 then stepChoice(f, 1); drawF() end
      elseif f and code == 14 then f.input = unicode.sub(f.input, 1, -2); drawF()          -- Backspace
      elseif f and ch and ch >= 32 and ch < 127 then
        local c = string.char(ch)
        local okc
        if f.kind == "num" then okc = c:match("[%d%.%-]") and #f.input < 12
        else okc = c:match("[%w %-_%.'!%?,:&#%(%)/%+]") and unicode.len(f.input) < (f.max or 28) end
        if okc then f.input = f.input .. c; drawF() end
      end
    end
    bevel(x, y, w, h, "raised", K.desk, K.face)
    titleBar(x + 1, y + 1, w - 2, title, true)
    text(x + w - 4, y + 1, " X ", K.black, K.face)
    region(overlay.regions, x + w - 4, y + 1, 3, 1, closeOverlay)
    local fx, fw = x + 27, w - 31
    for i, f in ipairs(fields) do
      local fy = y + 1 + i * 2
      local foc = F.focus == i
      textW(x + 3, fy, 23, f.label, foc and K.navy or K.black, K.face)
      if f.kind == "choice" then
        text(fx, fy, " ◄ ", K.black, 0xD4D0C8)
        textW(fx + 3, fy, fw - 6, f.input, K.navy, foc and 0xFFFFC0 or K.white, "center")
        text(fx + fw - 3, fy, " ► ", K.black, 0xD4D0C8)
        region(overlay.regions, fx, fy, 3, 1, function() F.focus = i; stepChoice(f, -1); drawF() end)
        region(overlay.regions, fx + 3, fy, fw - 3, 1, function() F.focus = i; stepChoice(f, 1); drawF() end)
      else
        local s = f.input .. (foc and "_" or "")
        if unicode.len(s) > fw - 2 then s = unicode.sub(s, -(fw - 2)) end
        textW(fx, fy, fw, " " .. s, K.black, foc and 0xFFFFC0 or K.white)
        region(overlay.regions, fx, fy, fw, 1, function() F.focus = i; drawF() end)
      end
    end
    local ny = y + 2 + #fields * 2
    textW(x + 3, ny, w - 6, F.err or note or "Click a box and type. Enter = next box, Tab = next field.",
      F.err and K.red or K.sh, K.face)
    local bw = 14
    local bx = x + floor((w - bw * 2 - 2) / 2)
    button(overlay.regions, bx, y + h - 4, bw, "OK", submit)
    button(overlay.regions, bx + bw + 2, y + h - 4, bw, "Cancel", closeOverlay)
  end

  overlay = { regions = {}, modal = true, reshow = function() form(title, fields, onOK, note) end }
  drawAll(true)
  drawF()
end

local function about()
  local st = SEC.stats()
  dialog("About " .. tostring(SETTINGS.systemName or "Lymanos Security"), {
    "lymsec (Lymanos Security 1.0)  -  campus security console",
    "Map of zones, doors, turrets and detectors; manual turret control; badges.",
    "",
    st.turrets .. " turret(s) (" .. st.turOn .. " connected), " .. st.dets .. " detector(s) (" .. st.detOn ..
      " connected), " .. st.badges .. " badge(s)",
  }, { { "OK" } })
end

local function confirmExit()
  dialog("Shut Down", { "Are you sure you want to close Lymanos Security?",
    "Turrets stay in whatever state they are in (power them off first if you like)." },
    { { "Yes", function() running = false end }, { "No" } })
end

openStartMenu = function()
  popupMenu(1, 47, {
    { "Security", function() SEC.open() end },
    { "My Computer", function() openSysApp() end },
    { "Settings", function() openSettings() end },
    { "-" },
    { "Lock", function() LOCK.lock() end },
    { "About...", about },
    { "-" },
    { "Shut Down...", confirmExit },
  }, { banner = true, above = true, start = true })
end


------------------------------------------------------------ MY COMPUTER
-- Storage, memory, power and component details for this computer.
local SYS = (function()
local tab = "storage"          -- "storage" | "memory" | "components"
local sysRegions = {}
local memHist, powHist = {}, {}   -- last 120 samples (one per second)
local compList, compSel, compScroll = {}, 1, 0
local devInfo = {}
local lastSlow = 0

local PX0, PY0, PW, PH = 16, 7, 140, 36    -- tab panel
local BAR_FG, BAR_BG = K.navy, K.white

local function human(n)
  if not n then return "--" end
  if n == math.huge or n ~= n then return "unlimited" end
  if n >= 1048576 then return string.format("%.2f MB", n / 1048576) end
  if n >= 1024 then return string.format("%.1f KB", n / 1024) end
  return string.format("%d B", floor(n))
end

local function bar(x, y, w, frac, col)
  frac = max(0, min(1, frac or 0))
  local n = floor(frac * w + 0.5)
  fill(x, y, w, 1, BAR_BG)
  if n > 0 then fill(x, y, n, 1, col or BAR_FG) end
end

local function safe(fn, ...)
  local ok, a, b, c = pcall(fn, ...)
  if ok then return a, b, c end
end

local function drives()
  local byAddr, list = {}, {}
  for proxy, path in filesystem.mounts() do
    local a = proxy.address
    local d = byAddr[a]
    if not d then
      d = { address = a, proxy = proxy, paths = {} }
      byAddr[a] = d
      list[#list + 1] = d
    end
    d.paths[#d.paths + 1] = path
  end
  for _, d in ipairs(list) do
    table.sort(d.paths)
    d.used = safe(d.proxy.spaceUsed) or 0
    d.total = safe(d.proxy.spaceTotal)
    d.label = safe(d.proxy.getLabel)
    d.ro = safe(d.proxy.isReadOnly)
    local info = devInfo[d.address]
    d.kind = (d.paths[1] == "/tmp" or (d.label == "tmpfs")) and "RAM disk (tmpfs)"
      or (info and info.description) or "Disk"
  end
  table.sort(list, function(a, b) return a.paths[1] < b.paths[1] end)
  return list
end

local function homeFiles()
  local out = {}
  local ok, iter = pcall(filesystem.list, "/home")
  if not ok or not iter then return out end
  for name in iter do
    local path = "/home/" .. name
    if not filesystem.isDirectory(path) then
      out[#out + 1] = { name = name, size = filesystem.size(path) or 0,
                        time = (filesystem.lastModified(path) or 0) / 1000 }
    end
  end
  table.sort(out, function(a, b) return a.size > b.size end)
  return out
end

local function refreshComponents()
  devInfo = (computer.getDeviceInfo and safe(computer.getDeviceInfo)) or {}
  compList = {}
  for addr, ctype in component.list() do
    compList[#compList + 1] = { address = addr, type = ctype, info = devInfo[addr] or {} }
  end
  table.sort(compList, function(a, b)
    if a.type ~= b.type then return a.type < b.type end
    return a.address < b.address
  end)
  compSel = max(1, min(compSel, #compList))
end

local SIDES = { [0] = "bottom", "top", "north", "south", "west", "east" }
local function liveStats(c)
  local out = {}
  local p = safe(component.proxy, c.address)
  if not p then return out end
  local function add(k, v) if v ~= nil then out[#out + 1] = { k, tostring(v) } end end
  if c.type == "gpu" then
    local w, h = safe(p.getResolution); local mw, mh = safe(p.maxResolution)
    if w then add("Resolution", w .. " x " .. h) end
    if mw then add("Max resolution", mw .. " x " .. mh) end
    add("Color depth", (safe(p.getDepth) or "?") .. " bit (max " .. (safe(p.maxDepth) or "?") .. ")")
  elseif c.type == "screen" then
    add("Powered on", safe(p.isOn))
    local aw, ah = safe(p.getAspectRatio); if aw then add("Size (blocks)", aw .. " x " .. ah) end
  elseif c.type == "modem" then
    add("Wireless", safe(p.isWireless))
    add("Max packet size", safe(p.maxPacketSize))
  elseif c.type == "filesystem" then
    add("Label", safe(p.getLabel) or "(none)")
    add("Used", human(safe(p.spaceUsed))); add("Capacity", human(safe(p.spaceTotal)))
    add("Read-only", safe(p.isReadOnly))
  elseif c.type == "eeprom" then
    add("Label", safe(p.getLabel)); add("Code size", human(safe(p.getSize)))
  elseif c.type == "redstone" then
    local outs = {}
    for sd = 0, 5 do outs[#outs + 1] = SIDES[sd] .. "=" .. tostring(safe(p.getOutput, sd) or "?") end
    add("Outputs", table.concat(outs, " "))
  elseif c.type == "os_energyturret" then
    add("Powered", safe(p.isPowered)); add("Ready", safe(p.isReady)); add("Shaft length", safe(p.getShaftLength))
  end
  local methods = safe(component.methods, c.address)
  if methods then
    local names = {}
    for m in pairs(methods) do names[#names + 1] = m end
    table.sort(names)
    add("API methods", #names .. ": " .. table.concat(names, " "))
  end
  return out
end

local function sample()
  local total, free = computer.totalMemory(), computer.freeMemory()
  memHist[#memHist + 1] = (total - free) / total
  local e, me = computer.energy(), computer.maxEnergy()
  powHist[#powHist + 1] = (me > 0) and e / me or 0
  while #memHist > 120 do table.remove(memHist, 1) end
  while #powHist > 120 do table.remove(powHist, 1) end
end

local function history(x, y, w, rows, data, col)
  local cv = newCanvas(w, rows * 2, K.white)
  for k = 0, 3 do
    local yy = 1 + floor(k * (rows * 2 - 1) / 3)
    for xx = 1, w, 2 do cset(cv, xx, yy, K.grid) end
  end
  local n = #data
  local lx, ly
  for i = 1, n do
    local xx = w - (n - i)
    if xx >= 1 then
      local yy = rows * 2 - floor(data[i] * (rows * 2 - 1) + 0.5)
      if lx then cline(cv, lx, ly, xx, yy, col) else cset(cv, xx, yy, col) end
      lx, ly = xx, yy
    end
  end
  crender(cv, x, y)
end

local TABS = { { "storage", "Storage" }, { "memory", "Memory & Power" }, { "components", "Components" } }

local function drawTabs()
  fill(WX + 1, 5, WW - 2, 2, K.face)
  local x = PX0
  for _, t in ipairs(TABS) do
    local w = unicode.len(t[2]) + 4
    text(x, 5, "┌" .. string.rep("─", w - 2) .. "┐", K.hi, K.face)
    text(x, 6, "│", K.hi, K.face)
    textW(x + 1, 6, w - 2, t[2], K.black, K.face, "center")
    text(x + w - 1, 6, "│", K.sh, K.face)
    region(sysRegions, x, 5, w, 2, function() tab = t[1]; drawAll() end)
    t.x, t.w = x, w
    x = x + w
  end
end

local function drawPanelFrame()
  bevel(PX0, PY0, PW, PH, "raised", K.face, K.face)
  for _, t in ipairs(TABS) do
    if tab == t[1] and t.x then text(t.x + 1, PY0, string.rep(" ", t.w - 2), K.black, K.face) end
  end
end

local function drawStorage(full)
  local x, y = PX0 + 2, PY0 + 1
  if full then groupBox(x, y, PW - 4, 19, "Drives") end
  local list = drives()
  for i, d in ipairs(list) do
    if i > 5 then
      textW(x + 2, y + 17, PW - 8, "+ " .. (#list - 5) .. " more drive(s) - see the Components tab", K.sh, K.face)
      break
    end
    local yy = y + 1 + (i - 1) * 3
    local name = (d.label and d.label ~= "" and d.label or "Unlabeled") .. "  (" .. d.address:sub(1, 8) .. ")"
    textW(x + 2, yy, 48, "▣ " .. name, K.black, K.face)
    textW(x + 50, yy, 40, "Mounted at " .. table.concat(d.paths, ", "), K.sh, K.face)
    textW(x + 90, yy, PW - 96, d.kind .. (d.ro and "  [read-only]" or ""), K.sh, K.face)
    local frac = (d.total and d.total > 0 and d.total ~= math.huge) and d.used / d.total or 0
    bar(x + 4, yy + 1, 60, frac, frac > 0.9 and K.red or K.navy)
    textW(x + 66, yy + 1, PW - 72, human(d.used) .. " used of " .. human(d.total)
      .. ((d.total and d.total ~= math.huge) and string.format("   (%d%% full, %s free)", floor(frac * 100 + 0.5), human(d.total - d.used)) or ""),
      K.black, K.face)
  end

  local y2 = y + 20
  if full then groupBox(x, y2, PW - 4, PH - 22, "Program Files in /home") end
  local files = homeFiles()
  textW(x + 2, y2 + 1, 40, "Name", K.sh, K.face)
  textW(x + 44, y2 + 1, 14, "Size", K.sh, K.face, "right")
  textW(x + 62, y2 + 1, 30, "Last changed", K.sh, K.face)
  for i = 1, PH - 25 do
    local f = files[i]
    local yy = y2 + 1 + i
    if f then
      local what = f.name:match("%.lua$") and "program" or (f.name:match("%.dat$") and "data" or "")
      textW(x + 2, yy, 40, f.name, K.black, K.face)
      textW(x + 44, yy, 14, human(f.size), K.black, K.face, "right")
      textW(x + 62, yy, 30, f.time > 1e9 and fmtStamp(f.time) or "--", K.black, K.face)
      textW(x + 94, yy, PW - 100, what, K.sh, K.face)
    else
      textW(x + 2, yy, PW - 8, "", K.black, K.face)
    end
  end
end

local function drawMemory(full)
  local x, y = PX0 + 2, PY0 + 1
  local total, free = computer.totalMemory(), computer.freeMemory()
  local e, me = computer.energy(), computer.maxEnergy()
  if full then
    groupBox(x, y, PW - 4, 13, "Memory (RAM)")
    groupBox(x, y + 14, PW - 4, 13, "Power")
    groupBox(x, y + 28, PW - 4, 6, "System")
  end
  bar(x + 2, y + 2, 60, (total - free) / total, (free / total < 0.1) and K.red or K.navy)
  textW(x + 64, y + 2, PW - 70, human(total - free) .. " used of " .. human(total)
    .. string.format("   (%d%%)   %s free", floor((total - free) / total * 100 + 0.5), human(free)), K.black, K.face)
  textW(x + 2, y + 3, PW - 8, "Last 2 minutes. A sawtooth is normal: Lua frees unused memory in batches, before it runs out.",
    K.sh, K.face)
  history(x + 2, y + 4, PW - 8, 8, memHist, K.navy)

  local pf = me > 0 and e / me or 0
  bar(x + 2, y + 16, 60, pf, pf < 0.2 and K.red or K.green)
  textW(x + 64, y + 16, PW - 70, string.format("%s / %s energy stored   (%d%%)", commas(e), commas(me), floor(pf * 100 + 0.5)),
    K.black, K.face)
  textW(x + 2, y + 17, PW - 8, "Stored energy over the last 2 minutes (turrets draw from this network when they fire):", K.sh, K.face)
  history(x + 2, y + 18, PW - 8, 8, powHist, K.green)

  local up = computer.uptime()
  textW(x + 2, y + 29, 66, "Uptime: " .. fmtDurLong(up) .. "    Architecture: " ..
    tostring((computer.getArchitecture and safe(computer.getArchitecture)) or "?"), K.black, K.face)
  textW(x + 70, y + 29, PW - 76, "OS: " .. tostring(_OSVERSION or "OpenOS"), K.black, K.face)
  textW(x + 2, y + 30, 66, "Computer address: " .. tostring(computer.address()), K.black, K.face)
  textW(x + 70, y + 30, PW - 76, "Components connected: " .. #compList, K.black, K.face)
  textW(x + 2, y + 31, PW - 8, "This program (Lymanos) is using about " ..
    human(total - free) .. " of RAM including OpenOS.", K.sh, K.face)
end

local CCOLS = { { "Type", 16 }, { "Address", 9 }, { "Description", 26 }, { "Product", 30 }, { "Vendor", 24 }, { "Capacity / Speed", 19 } }
local LROWS = 16
local function capText(info)
  local parts = {}
  if info.capacity then parts[#parts + 1] = "cap " .. info.capacity end
  if info.width then parts[#parts + 1] = "width " .. info.width end
  if info.clock then parts[#parts + 1] = "clock " .. info.clock end
  if info.size then parts[#parts + 1] = "size " .. info.size end
  return table.concat(parts, ", ")
end

local function drawCompRows()
  local x, y, w = PX0 + 2, PY0 + 1, PW - 4
  local maxScroll = max(0, #compList - LROWS)
  compScroll = max(0, min(compScroll, maxScroll))
  for r = 1, LROWS do
    local i = compScroll + r
    local c = compList[i]
    local yy = y + 1 + r
    local sel = (i == compSel)
    local b, f = sel and K.navy or K.white, sel and K.white or K.black
    if c then
      local cells = { c.type, c.address:sub(1, 8), c.info.description or "", c.info.product or "",
                      c.info.vendor or "", capText(c.info) }
      local cx = x + 1
      for k, col in ipairs(CCOLS) do
        textW(cx, yy, col[2] + 1, " " .. cells[k], f, b)
        cx = cx + col[2] + 1
      end
      fill(cx, yy, x + w - 2 - cx, 1, b)
    else
      fill(x + 1, yy, w - 3, 1, K.white)
    end
  end
  local sx = x + w - 2
  text(sx, y + 1, "▲", K.black, K.face)
  text(sx, y + LROWS + 1, "▼", K.black, K.face)
  vtext(sx, y + 2, string.rep("░", LROWS - 1), K.face, K.track)
  if maxScroll > 0 then
    text(sx, y + 2 + floor((LROWS - 2) * compScroll / maxScroll + 0.5), "█", K.face, K.track)
  end
end

local function drawCompDetail()
  local x, y = PX0 + 2, PY0 + 21
  groupBox(x, y, PW - 4, PH - 22, "Details")
  local c = compList[compSel]
  if not c then return end
  local rows = { { "Type", c.type }, { "Address", c.address } }
  for k, v in pairs(c.info) do rows[#rows + 1] = { k:sub(1, 1):upper() .. k:sub(2), tostring(v) } end
  for _, kv in ipairs(liveStats(c)) do rows[#rows + 1] = kv end
  local perCol = PH - 24
  for i, kv in ipairs(rows) do
    if i > perCol * 2 then break end
    local col = (i <= perCol) and 0 or 1
    local yy = y + i - col * perCol
    textW(x + 2 + col * 68, yy, 18, kv[1] .. ":", K.sh, K.face)
    textW(x + 20 + col * 68, yy, 48, kv[2], K.black, K.face)
  end
end

local function drawComponents(full)
  local x, y, w = PX0 + 2, PY0 + 1, PW - 4
  if full then
    bevel(x, y, w, LROWS + 3, "sunken", K.face, K.white)
    local cx = x + 1
    for _, col in ipairs(CCOLS) do
      textW(cx, y + 1, col[2], " " .. col[1], K.black, K.face)
      text(cx + col[2], y + 1, "│", K.sh, K.face)
      cx = cx + col[2] + 1
    end
    fill(cx, y + 1, x + w - 2 - cx, 1, K.face)
    for r = 1, LROWS do
      region(sysRegions, x + 1, y + 1 + r, w - 3, 1, function()
        if compList[compScroll + r] then compSel = compScroll + r; drawCompRows(); drawCompDetail() end
      end)
    end
    region(sysRegions, x + w - 2, y + 1, 1, 1, function() compScroll = compScroll - 1; drawCompRows() end)
    region(sysRegions, x + w - 2, y + LROWS + 1, 1, 1, function() compScroll = compScroll + 1; drawCompRows() end)
  end
  drawCompRows()
  drawCompDetail()
end

local function drawStatus()
  local yy = WY + WH - 2
  fill(WX + 1, yy, WW - 2, 1, K.face)
  local total, free = computer.totalMemory(), computer.freeMemory()
  textW(WX + 2, yy, 46, "Memory: " .. human(total - free) .. " / " .. human(total), K.black, K.face)
  text(WX + 49, yy, "│", K.sh, K.face)
  textW(WX + 50, yy, 40, string.format("Energy: %d%%", floor(computer.energy() / max(1, computer.maxEnergy()) * 100 + 0.5)), K.black, K.face)
  text(WX + 91, yy, "│", K.sh, K.face)
  textW(WX + 92, yy, 50, #compList .. " components   Uptime " .. fmtDur(computer.uptime()), K.black, K.face)
end

local function drawBody(full)
  if tab == "storage" then drawStorage(full)
  elseif tab == "memory" then drawMemory(full)
  else drawComponents(full) end
end

local function drawWindow()
  sysRegions = {}
  refreshComponents()
  bevel(WX, WY, WW, WH, "raised", K.desk, K.face)
  titleBar(WX + 1, WY + 1, WW - 2, "▣ My Computer - System Properties", true)
  local bx = WX + WW - 12
  text(bx, WY + 1, " _ ", K.black, K.face)
  text(bx + 3, WY + 1, " □ ", K.black, K.face)
  text(bx + 7, WY + 1, " X ", K.black, K.face)
  region(sysRegions, bx, WY + 1, 3, 1, function() activeApp = nil; drawAll() end)
  region(sysRegions, bx + 7, WY + 1, 3, 1, function() closeSysApp() end)
  fill(WX + 1, WY + 2, WW - 2, 1, K.face)
  text(WX + 2, WY + 2, " Refresh ", K.black, K.face)
  region(sysRegions, WX + 2, WY + 2, 9, 1, function() drawAll() end)
  drawTabs()
  drawPanelFrame()
  drawBody(true)
  drawStatus()
  lastSlow = computer.uptime()
end

local function tick(visible)
  pcall(sample)
  if not visible then return end
  if tab == "memory" then drawMemory(false) end
  if computer.uptime() - lastSlow >= 5 then
    lastSlow = computer.uptime()
    if tab == "storage" then drawStorage(false)
    elseif tab == "components" then refreshComponents(); drawCompRows() end
  end
  drawStatus()
end

local function scroll(x, y, dir)
  if tab == "components" and y >= PY0 + 2 and y <= PY0 + 1 + LROWS then
    compScroll = compScroll - dir
    drawCompRows()
    return true
  end
end

return {
  drawWindow = drawWindow, tick = tick, scroll = scroll,
  regions = function() return sysRegions end,
  resetRegions = function() sysRegions = {} end,
}
end)()
local sysOpen = false
openSysApp = function() sysOpen = true; activeApp = "sys" end
closeSysApp = function() sysOpen = false; activeApp = nil; drawAll() end
sysAppOpen = function() return sysOpen end


--------------------------------------------------------------- SECURITY
-- Full-screen app. Tabs: Dashboard, Turrets, Badges, Events.
-- Functions live in the table T (keeps the local-variable count low).
SEC = (function()
local C = {
  bg = 0x0D1117, panel = 0x161B22, panel2 = 0x21262D, line = 0x30363D, text = 0xE6EDF3, dim = 0x8B949E,
  accent = 0x39C5CF, green = 0x3FB950, red = 0xF85149, amber = 0xD29922, yellow = 0xFFD33D, sel = 0x1F3A5F,
  field = 0x0B2A33, white = 0xFFFFFF, black = 0x000000, grid = 0x1A2230, btn = 0x2B5797, gold = 0xB08F26,
  radar = 0x03140A, ring = 0x1F7A3F, ring2 = 0x0E3A1E, offT = 0x7A3A3A, offD = 0x2A6A6A,
}
local X0, Y0, X1, Y1 = 2, 4, 159, 44       -- content area (status bar on row 45)
local LEVELS = { "Guest", "Resident", "Engineer", "Admin" }
local ZCOL = { { "Blue", 0x2F6FB5 }, { "Green", 0x2E8B57 }, { "Purple", 0x7A4FB0 }, { "Orange", 0xC0702A },
               { "Teal", 0x1F8A8A }, { "Red", 0xB03A3A }, { "Gold", 0xB08F26 }, { "Gray", 0x5A6470 } }
local RADII = { 8, 16, 24, 32, 48, 64 }
local FILTERS = { "All", "Players", "Mobs & items" }
local KCOL = { player = 0xFFD33D, mob = 0x4ADE80, item = 0x9CA3AF, entity = 0x4ADE80 }
local TABS = { { "dash", "◈ Dashboard" }, { "turrets", "◎ Turrets" }, { "badges", "▤ Badges" }, { "events", "≡ Events" } }
local atan2 = math.atan2 or math.atan

-- saved data
local D = { v = 1, seq = 0, zones = {}, doors = {}, turrets = {}, dets = {}, badges = {}, names = {}, secret = nil }
-- what is on screen
local V = {
  open = true, tab = "dash", reg = {}, msg = nil, msgCol = nil, loadErr = nil, redraw = false, lastDraw = 0,
  online = {}, detList = {}, turList = {}, writer = nil, rfid = nil,
  dk = "zones", dsel = nil, dscroll = 0, mapHits = {}, mapB = nil, gridStep = 1,          -- dashboard
  det = nil, tur = nil, radius = nil, filter = 1, raw = {}, ents = {}, tsel = nil, tscroll = 0, -- turrets
  scanAt = nil, scanDet = nil, scanR = nil, scanMode = nil, evScan = nil, job = nil,
  cmd = {}, armed = {}, tstat = {}, statAt = 0, rescanAt = nil,
  bsel = nil, bscroll = 0, lastRead = nil, rfidRes = nil, cardIn = nil,                    -- badges
  ctrlList = {}, magList = {}, doorOpen = {}, linkDoor = nil, linkUntil = 0,                 -- doors
}
local T = {}
local drawWindow   -- forward

---------------------------------------------------------------- helpers
local function say(m, col) V.msg, V.msgCol = m, col end
local function visible() return activeApp == "sec" and not overlay and not LOCK.isLocked() end
local function trim(s) return (tostring(s or ""):gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function fmtN(v)
  if v == nil then return "?" end
  if v == floor(v) then return tostring(floor(v)) end
  return string.format("%.1f", v)
end
local function xyz(r) if not (r and r.x) then return "position not set" end return fmtN(r.x) .. " " .. fmtN(r.y) .. " " .. fmtN(r.z) end
local function idxOf(list, v) for i, x in ipairs(list) do if x == v then return i end end return 1 end
local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- call a component method safely: returns its results, or nil + error text
local function call(addr, method, ...)
  if not addr then return nil, "no component" end
  local okp, p = pcall(component.proxy, addr)
  if not okp or not p then return nil, "not connected" end
  if not p[method] then return nil, "no method " .. method end
  local r = table.pack(pcall(p[method], ...))
  if not r[1] then return nil, tostring(r[2]) end
  return table.unpack(r, 2, r.n)
end

-- like call, but for commands: fails only when the component or method is missing or
-- raises an error. (Whatever the method returns is NOT an error - setOutput, for one,
-- returns the old value and, in some versions, more.)
local function invoke(addr, method, ...)
  if not addr then return false, "no component" end
  local okp, p = pcall(component.proxy, addr)
  if not okp or not p then return false, "not connected" end
  if not p[method] then return false, "no method " .. method end
  local ok, e = pcall(p[method], ...)
  if not ok then return false, tostring(e) end
  return true
end

local function comps(names)
  local out, seen = {}, {}
  for _, n in ipairs(names) do
    for a in component.list(n, true) do if not seen[a] then seen[a] = true; out[#out + 1] = a end end
  end
  table.sort(out)
  return out
end

-- names you give devices that otherwise only show a long address
-- (Door Controllers, Mag Card Readers, Card Writers, RFID Readers): D.names[address] = { n = name, k = kind }
local DEVKIND = { ctrl = { "Door Controller", "▯" }, mag = { "Mag Card Reader", "▤" },
                  writer = { "Card Writer", "✎" }, rfid = { "RFID Reader", "◎" } }
local DEVORDER = { "ctrl", "mag", "writer", "rfid" }
local function devName(a)
  if not a then return "none" end
  local r = D.names[a]
  return (r and r.n) or tostring(a):sub(1, 8)
end

-- drawing kit
local function panel(x, y, w, h, title, right)
  fill(x, y, w, h, C.panel)
  fill(x, y, w, 1, C.panel2)
  text(x + 1, y, title, C.accent, C.panel2)
  if right then
    local rw = min(unicode.len(right), w - unicode.len(title) - 4)
    textW(x + w - rw - 1, y, rw, right, C.dim, C.panel2, "right")
  end
end
local function btn(x, y, s, fn, col, fgc)
  text(x, y, s, fgc or C.white, col or C.btn)
  region(V.reg, x, y, unicode.len(s), 1, fn)
  return x + unicode.len(s) + 1
end
local function bigBtn(x, y, w, s, col, fn, fgc)
  fill(x, y, w, 3, col)
  textW(x, y + 1, w, s, fgc or C.white, col, "center")
  region(V.reg, x, y, w, 3, fn)
end
local function cyc(x, y, w, s, fn)
  text(x, y, "◄", C.accent, C.panel)
  textW(x + 1, y, w - 2, s, C.text, C.field, "center")
  text(x + w - 1, y, "►", C.accent, C.panel)
  region(V.reg, x, y, 1, 1, function() fn(-1) end)
  region(V.reg, x + w - 1, y, 1, 1, function() fn(1) end)
  region(V.reg, x + 1, y, w - 2, 1, function() fn(1) end)
end
local function label(x, y, w, s, col) textW(x, y, w, s, col or C.dim, C.panel) end

---------------------------------------------------------------- save / load
-- written to a .tmp file first, then swapped in: a crash mid-save never loses the data
function T.save()
  local ok, raw = pcall(serialization.serialize, D)
  if not ok then say("Could not save: " .. tostring(raw), C.red); return end
  local tmp = CONFIG.DATA_FILE .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then say("Could not save " .. CONFIG.DATA_FILE .. " - is the disk full?", C.red); return end
  local wok = f:write(raw)
  f:close()
  if not wok or (filesystem.size(tmp) or 0) < #raw then
    say("Could not save " .. CONFIG.DATA_FILE .. " - is the disk full?", C.red)
    return
  end
  if filesystem.exists(CONFIG.DATA_FILE) then filesystem.remove(CONFIG.DATA_FILE) end
  filesystem.rename(tmp, CONFIG.DATA_FILE)
end

function T.load()
  local path = CONFIG.DATA_FILE
  if not filesystem.exists(path) and filesystem.exists(path .. ".tmp") then path = path .. ".tmp" end
  local raw = readFile(path)
  if raw then
    local ok, t = pcall(serialization.unserialize, raw)
    if not ok or type(t) ~= "table" then
      writeFile(CONFIG.DATA_FILE .. ".bad", raw)
      V.loadErr = "The data file could not be read - a copy was kept as " .. CONFIG.DATA_FILE .. ".bad"
    else
      for _, k in ipairs({ "zones", "doors", "turrets", "dets", "badges", "names" }) do
        if type(t[k]) == "table" then D[k] = t[k] end
      end
      D.seq = tonumber(t.seq) or 0
      D.secret = type(t.secret) == "string" and t.secret or nil
    end
  end
  if not D.secret then      -- random secret mixed into every badge signature
    local s = {}
    for i = 1, 16 do s[i] = string.format("%02x", math.random(0, 255)) end
    D.secret = table.concat(s)
    T.save()
  end
end

---------------------------------------------------------------- hardware
function T.detRec(a)
  local r = D.dets[a]
  if not r then r = { name = "Detector " .. (count(D.dets) + 1), mode = "auto" }; D.dets[a] = r end
  return r
end
function T.turRec(a)
  local r = D.turrets[a]
  if not r then r = { name = "Turret " .. (count(D.turrets) + 1), off = 0, dir = 1, pinv = false, barrel = 1 }; D.turrets[a] = r end
  return r
end

local function byName(list, recs)
  table.sort(list, function(a, b)
    local na, nb = tostring(recs[a.addr].name):lower(), tostring(recs[b.addr].name):lower()
    if na ~= nb then return na < nb end
    return a.addr < b.addr
  end)
end

-- find connected detectors / turrets / writer / reader; new ones get a record
function T.discover()
  local changed = false
  V.online = {}
  for _, a in ipairs(comps(CONFIG.DETECTOR)) do
    V.online[a] = true
    if not D.dets[a] then T.detRec(a); changed = true end
  end
  for _, a in ipairs(comps(CONFIG.TURRET)) do
    V.online[a] = true
    if not D.turrets[a] then T.turRec(a); changed = true end
  end
  V.detList, V.turList = {}, {}
  for a in pairs(D.dets) do V.detList[#V.detList + 1] = { addr = a, online = V.online[a] or false } end
  for a in pairs(D.turrets) do V.turList[#V.turList + 1] = { addr = a, online = V.online[a] or false } end
  byName(V.detList, D.dets)
  byName(V.turList, D.turrets)
  V.writerList, V.rfidList = comps(CONFIG.WRITER), comps(CONFIG.RFID)
  V.writer = V.writerList[1]
  V.rfid = V.rfidList[1]
  V.ctrlList = comps(CONFIG.DOORCTRL)
  V.magList = comps(CONFIG.MAGREADER)
  if changed then T.save() end
  if not (V.det and D.dets[V.det]) then V.det = V.detList[1] and V.detList[1].addr end
  if not (V.tur and D.turrets[V.tur]) then V.tur = V.turList[1] and V.turList[1].addr end
end

-- power / ready / shaft of every connected turret (once a second while visible)
function T.poll()
  for _, t in ipairs(V.turList) do
    if t.online then
      local st = V.tstat[t.addr] or {}
      st.pow = call(t.addr, "isPowered") == true
      st.ready = call(t.addr, "isReady") == true
      st.shaft = tonumber((call(t.addr, "getShaftLength")))
      V.tstat[t.addr] = st
    else
      V.tstat[t.addr] = nil
    end
  end
end

function T.stats()
  local s = { turrets = 0, turOn = 0, powered = 0, dets = 0, detOn = 0, badges = #D.badges, zones = #D.zones, doors = #D.doors }
  for a in pairs(D.turrets) do
    s.turrets = s.turrets + 1
    if V.online[a] then s.turOn = s.turOn + 1 end
    if V.tstat[a] and V.tstat[a].pow then s.powered = s.powered + 1 end
  end
  for a in pairs(D.dets) do
    s.dets = s.dets + 1
    if V.online[a] then s.detOn = s.detOn + 1 end
  end
  return s
end

---------------------------------------------------------------- forms
function T.zoneForm(i)
  local z = i and D.zones[i]
  local names = {}
  for _, c in ipairs(ZCOL) do names[#names + 1] = c[1] end
  form(z and "Edit Zone" or "New Zone", {
    { k = "name", label = "Zone name:", value = z and z.name or "", max = 20 },
    { k = "x1", label = "Corner 1   X:", value = z and z.x1, kind = "num" },
    { k = "z1", label = "Corner 1   Z:", value = z and z.z1, kind = "num" },
    { k = "x2", label = "Corner 2   X:", value = z and z.x2, kind = "num" },
    { k = "z2", label = "Corner 2   Z:", value = z and z.z2, kind = "num" },
    { k = "c", label = "Color:", value = names[z and z.c or (#D.zones % #ZCOL + 1)], kind = "choice", choices = names },
  }, function(v)
    if v.name == "" then return "Give the zone a name." end
    local rec = z or {}
    rec.name, rec.x1, rec.z1, rec.x2, rec.z2, rec.c = v.name, v.x1, v.z1, v.x2, v.z2, idxOf(names, v.c)
    if not z then D.zones[#D.zones + 1] = rec; V.dk, V.dsel = "zones", #D.zones end
    T.save()
    say("Zone \"" .. rec.name .. "\" saved.", C.green)
  end, "F3 coordinates (X and Z) of two opposite corners. The height doesn't matter.")
end

function T.doorForm(i)
  local d = i and D.doors[i]
  local full = {}                                  -- short id shown -> full address
  local function opts(list, cur)
    local o, seen = { "none" }, {}
    local function add(a, suffix)
      local sh = devName(a) .. suffix
      if full[sh] then sh = devName(a) .. " " .. a:sub(1, 4) .. suffix end     -- two with the same name
      o[#o + 1] = sh; full[sh] = a; seen[a] = true
    end
    for _, a in ipairs(list) do add(a, "") end
    if cur and not seen[cur] then add(cur, " (offline)") end
    return o
  end
  local function pick(o, a)
    if a then for _, sh in ipairs(o) do if full[sh] == a then return sh end end end
    return "none"
  end
  local ctrlO, magO = opts(V.ctrlList, d and d.ctrl), opts(V.magList, d and d.reader)
  form(d and "Edit Door" or "Add a Door", {
    { k = "name", label = "Door name:", value = d and d.name or "", max = 20 },
    { k = "x", label = "X:", value = d and d.x, kind = "num" },
    { k = "y", label = "Y:", value = d and d.y, kind = "num" },
    { k = "z", label = "Z:", value = d and d.z, kind = "num" },
    { k = "kind", label = "Type (optional):", value = d and d.kind or "", max = 24 },
    { k = "ctrl", label = "Door Controller:", value = pick(ctrlO, d and d.ctrl), kind = "choice", choices = ctrlO },
    { k = "pw", label = "Door password (opt.):", value = d and d.pw or "", max = 24 },
    { k = "reader", label = "Mag Card Reader:", value = pick(magO, d and d.reader), kind = "choice", choices = magO },
    { k = "level", label = "Lowest access level:", value = d and d.level or "Resident", kind = "choice", choices = LEVELS },
    { k = "secs", label = "Stay open (seconds):", value = d and d.secs or 3, kind = "num" },
  }, function(v)
    if v.name == "" then return "Give the door a name." end
    local rec = d or {}
    if d and V.doorOpen[d] then T.closeDoor(d) end
    rec.name, rec.x, rec.y, rec.z, rec.kind = v.name, v.x, v.y, v.z, v.kind
    rec.ctrl, rec.reader = full[v.ctrl], full[v.reader]
    rec.pw = v.pw ~= "" and v.pw or nil
    rec.rs, rec.side = nil, nil                    -- (old Redstone I/O setup, no longer used)
    rec.level, rec.secs = v.level, max(1, min(60, v.secs))
    if not d then D.doors[#D.doors + 1] = rec; V.dk, V.dsel = "doors", #D.doors end
    T.save()
    if rec.ctrl then T.closeDoor(rec) end
    say("Door \"" .. rec.name .. "\" saved" .. (rec.ctrl and (rec.reader and " - swipes open it." or " - pick its Mag Card Reader (or use Link reader).")
      or " (marker only: no Door Controller set)."), C.green)
  end, "Unsure which reader? Save, then press Link reader and swipe it.")
end

---------------------------------------------------------------- doors
-- Security Doors are worked by an OpenSecurity Door Controller (os_door) touching the door.
-- toggle() flips the door (and is the only call that looks for the door); isOpen() tells its state.
local function ctrlState(d)                     -- true / false, or nil if the controller can't tell yet
  local o = call(d.ctrl, "isOpen")
  if o == true or o == false then return o end
end
local function ctrlToggle(d)                    -- nil when it worked, else the reason
  local r1, r2 = call(d.ctrl, "toggle", d.pw or "")
  if r1 == nil and r2 then return tostring(r2) end                  -- not connected / component error
  if r1 == false and type(r2) == "string" then return r2 end        -- "Not enough power..." / "Password Incorrect"
end
function T.openDoor(d, secs)
  if not d.ctrl then return false, "no Door Controller set" end
  if ctrlState(d) ~= true then
    local e = ctrlToggle(d)
    if e then return false, e end
    if ctrlState(d) == false then               -- it was open after all and that toggle shut it
      e = ctrlToggle(d)
      if e then return false, e end
    end
  end
  V.doorOpen[d] = computer.uptime() + (secs or d.secs or 3)
  return true
end
function T.closeDoor(d)                         -- nil when shut (or nothing to do), else the reason
  V.doorOpen[d] = nil
  if d.ctrl and ctrlState(d) == true then return ctrlToggle(d) end
end
function T.closeAll() for _, d in ipairs(D.doors) do if d.ctrl then T.closeDoor(d) end end end
-- safety net (once a second): a linked door lymsec hasn't opened gets shut
function T.doorWatch()
  local held = {}                                 -- controllers something is holding open right now
  for d in pairs(V.doorOpen) do if d.ctrl then held[d.ctrl] = true end end
  for _, d in ipairs(D.doors) do
    if d.ctrl and not held[d.ctrl] and ctrlState(d) == true then ctrlToggle(d) end
  end
end

-- magData from a Mag Card Reader: (reader address, player, card data, card uuid, locked, side)
function T.onSwipe(reader, user, data, uuid)
  if type(uuid) ~= "string" or not uuid:match("^%x+%-%x+") then uuid = nil end
  if V.linkDoor and computer.uptime() <= V.linkUntil then          -- "Link reader" waiting for a swipe
    local d = V.linkDoor
    V.linkDoor = nil
    d.reader = reader
    T.save()
    say("Linked Mag Card Reader \"" .. devName(reader) .. "\" to door \"" .. d.name .. "\".", C.green)
    V.redraw = true
    return
  end
  local res = T.verify(data, uuid)
  res.src, res.at = "Mag swipe", now()
  res.player = (type(user) == "string" and user ~= "player" and user ~= "") and user or nil
  local parts, n = {}, 0
  for _, d in ipairs(D.doors) do
    if d.reader == reader then
      n = n + 1
      if res.ok and idxOf(LEVELS, res.badge.level) >= idxOf(LEVELS, d.level or "Guest") then
        local ok, e = T.openDoor(d)
        parts[#parts + 1] = d.name .. (ok and ": OPENED" or (": can't open (" .. tostring(e) .. ")"))
        if ok then res.opened = true end
      else
        parts[#parts + 1] = d.name .. ": DENIED" .. (res.ok and (" (needs " .. (d.level or "Guest") .. ")") or "")
      end
    end
  end
  res.door = n > 0 and table.concat(parts, ", ") or nil
  V.lastRead = res
  local who = (res.badge and res.badge.name or "unknown card") .. " - " .. res.why
  say((res.door or ("Reader \"" .. devName(reader) .. "\" (no door linked)")) .. "  ·  " .. who,
    (res.opened or (n == 0 and res.ok)) and C.green or C.red)
  V.redraw = true
end

-- X / Y / Z either all filled in or all empty (= position not set)
local function readPos(v, rec)
  local n = (v.x and 1 or 0) + (v.y and 1 or 0) + (v.z and 1 or 0)
  if n ~= 0 and n ~= 3 then return "Fill in all of X, Y and Z (or leave all three empty)." end
  rec.x, rec.y, rec.z = v.x, v.y, v.z
end

function T.turForm(a)
  if not a then say("No turret selected.", C.red); return end
  local r = T.turRec(a)
  local DIRS, PITCH = { "clockwise", "counter-clockwise" }, { "up is positive", "up is negative" }
  form("Turret - " .. a:sub(1, 8), {
    { k = "name", label = "Name:", value = r.name, max = 20 },
    { k = "x", label = "Block X:", value = r.x, kind = "num", opt = true },
    { k = "y", label = "Block Y:", value = r.y, kind = "num", opt = true },
    { k = "z", label = "Block Z:", value = r.z, kind = "num", opt = true },
    { k = "barrel", label = "Barrel height:", value = r.barrel or 1, kind = "num" },
    { k = "off", label = "Yaw offset (deg):", value = r.off or 0, kind = "num" },
    { k = "dir", label = "Yaw turns:", value = DIRS[(r.dir or 1) == 1 and 1 or 2], kind = "choice", choices = DIRS },
    { k = "pinv", label = "Pitch:", value = PITCH[r.pinv and 2 or 1], kind = "choice", choices = PITCH },
  }, function(v)
    if v.name == "" then return "Give the turret a name." end
    local e = readPos(v, r)
    if e then return e end
    r.name, r.barrel, r.off = v.name, v.barrel, v.off % 360
    r.dir = v.dir == DIRS[1] and 1 or -1
    r.pinv = v.pinv == PITCH[2]
    T.save()
    say("Turret \"" .. r.name .. "\" saved.", C.green)
  end, "Position = F3 coords of the turret block. Barrel height = blocks above the block's bottom.")
end

function T.detForm(a)
  if not a then say("No detector selected.", C.red); return end
  local r = T.detRec(a)
  local MODES = { "Auto", "Absolute", "Relative" }
  local mi = ({ auto = 1, abs = 2, rel = 3 })[r.mode or "auto"] or 1
  form("Entity Detector - " .. a:sub(1, 8), {
    { k = "name", label = "Name:", value = r.name, max = 20 },
    { k = "x", label = "Block X:", value = r.x, kind = "num", opt = true },
    { k = "y", label = "Block Y:", value = r.y, kind = "num", opt = true },
    { k = "z", label = "Block Z:", value = r.z, kind = "num", opt = true },
    { k = "mode", label = "Scan coordinates:", value = MODES[mi], kind = "choice", choices = MODES },
  }, function(v)
    if v.name == "" then return "Give the detector a name." end
    local e = readPos(v, r)
    if e then return e end
    r.name = v.name
    r.mode = ({ Auto = "auto", Absolute = "abs", Relative = "rel" })[v.mode] or "auto"
    T.save()
    if V.raw and V.scanDet == a then T.setEnts(V.raw) end
    say("Detector \"" .. r.name .. "\" saved.", C.green)
  end, "Position = F3 coords of the detector block. Auto works out how the scan reports positions.")
end

---------------------------------------------------------------- dashboard
local MX, MY, MW, MH = 3, 6, 102, 37            -- map: 102 x 37 cells = 102 x 74 pixels

function T.bounds()
  local x0, x1, z0, z1
  local function add(x, z)
    if not (x and z) then return end
    x0 = x0 and min(x0, x) or x; x1 = x1 and max(x1, x) or x
    z0 = z0 and min(z0, z) or z; z1 = z1 and max(z1, z) or z
  end
  for _, zn in ipairs(D.zones) do add(zn.x1, zn.z1); add(zn.x2, zn.z2) end
  for _, d in ipairs(D.doors) do add(d.x, d.z) end
  for _, t in pairs(D.turrets) do add(t.x, t.z) end
  for _, t in pairs(D.dets) do add(t.x, t.z) end
  if not x0 then return nil end
  x0, x1, z0, z1 = x0 - 4, x1 + 5, z0 - 4, z1 + 5
  local pw, ph = MW, MH * 2
  local s = max((x1 - x0) / pw, (z1 - z0) / ph, 0.25)       -- blocks per pixel
  local cx, cz = (x0 + x1) / 2, (z0 + z1) / 2
  return { s = s, ox = cx - pw * s / 2, oz = cz - ph * s / 2 }
end
local function toPx(b, x, z) return floor((x - b.ox) / b.s) + 1, floor((z - b.oz) / b.s) + 1 end

function T.drawMap()
  local b = T.bounds()
  V.mapB, V.mapHits = b, {}
  fill(MX, MY, MW, MH, C.bg)
  if not b then
    local tips = {
      "Nothing on the map yet.",
      "",
      "Use the list on the right:",
      "  Zones      + Add  - name a building or area by two corners",
      "  Doors      + Add  - mark where your doors are",
      "  Turrets    Edit   - set where each connected turret is",
      "  Detectors  Edit   - set where each entity detector is",
      "",
      "Everything uses the F3 coordinates you see in game.",
    }
    for i, s in ipairs(tips) do textW(MX + 4, MY + 2 + i, MW - 8, s, i == 1 and C.text or C.dim, C.bg) end
    return
  end
  local pw, ph = MW, MH * 2
  local cv = newCanvas(pw, ph, C.bg)
  -- grid: a round number of blocks, at least 8 pixels apart
  local step = 1
  for _, s in ipairs({ 1, 2, 5, 10, 16, 25, 32, 50, 64, 100, 128, 250, 500, 1000, 2000, 5000 }) do
    step = s
    if s / b.s >= 8 then break end
  end
  V.gridStep = step
  local gx = ceil(b.ox / step) * step
  while gx <= b.ox + pw * b.s do
    local px = toPx(b, gx, b.oz)
    for py = 1, ph, 2 do cset(cv, px, py, C.grid) end
    gx = gx + step
  end
  local gz = ceil(b.oz / step) * step
  while gz <= b.oz + ph * b.s do
    local _, py = toPx(b, b.ox, gz)
    for px = 1, pw, 2 do cset(cv, px, py, C.grid) end
    gz = gz + step
  end
  -- zones
  for i, zn in ipairs(D.zones) do
    local col = (ZCOL[zn.c or 1] or ZCOL[1])[2]
    local ax, ay = toPx(b, min(zn.x1, zn.x2), min(zn.z1, zn.z2))
    local bx, by = toPx(b, max(zn.x1, zn.x2) + 1, max(zn.z1, zn.z2) + 1)
    bx, by = max(ax, bx - 1), max(ay, by - 1)
    local inner = lerp(col, C.bg, 0.6)
    local edge = (V.dk == "zones" and V.dsel == i) and C.white or col
    for py = ay, by do
      for px = ax, bx do
        cset(cv, px, py, (py == ay or py == by or px == ax or px == bx) and edge or inner)
      end
    end
  end
  crender(cv, MX, MY)
  -- text on the map takes the color of the pixel under it
  local function put(col, row, s, f)
    for i = 1, unicode.len(s) do
      local c = col + i - 1
      if c >= MX and c < MX + MW and row >= MY and row < MY + MH then
        local px, py = c - MX + 1, (row - MY) * 2 + 1
        text(c, row, unicode.sub(s, i, i), f, cv.g[(py - 1) * pw + px])
      end
    end
  end
  for _, zn in ipairs(D.zones) do
    local ax, ay = toPx(b, min(zn.x1, zn.x2), min(zn.z1, zn.z2))
    put(MX + ax, MY + floor((ay - 1) / 2) + 1, unicode.sub(zn.name, 1, 16), C.white)
  end
  local function mark(kind, key, x, z, ch, colr, name)
    if x == nil or z == nil then return end
    local px, py = toPx(b, x + 0.5, z + 0.5)
    local col, row = MX + px - 1, MY + floor((py - 1) / 2)
    local sel = V.dk == kind and V.dsel == key
    put(col, row, ch, sel and C.white or colr)
    if SETTINGS.mapLabels ~= false and name then put(col + 1, row, " " .. unicode.sub(name, 1, 12), sel and C.white or C.dim) end
    V.mapHits[#V.mapHits + 1] = { col = col, row = row, kind = kind, key = key }
  end
  for i, d in ipairs(D.doors) do mark("doors", i, d.x, d.z, "▣", V.doorOpen[d] and C.green or C.amber, d.name) end
  for a, t in pairs(D.dets) do mark("dets", a, t.x, t.z, "◉", V.online[a] and C.accent or C.offD, t.name) end
  for a, t in pairs(D.turrets) do mark("turrets", a, t.x, t.z, "▲", V.online[a] and C.red or C.offT, t.name) end
  region(V.reg, MX, MY, MW, MH, function(cx, cy) T.mapClick(cx, cy) end)
end

function T.mapClick(cx, cy)
  local best, bd
  for _, h in ipairs(V.mapHits) do
    local d = math.abs(h.col - cx) + 2 * math.abs(h.row - cy)
    if d <= 3 and (not bd or d < bd) then best, bd = h, d end
  end
  if best then
    V.dk, V.dsel = best.kind, best.key
  elseif V.mapB then
    local b = V.mapB
    local wx = b.ox + (cx - MX + 0.5) * b.s
    local wz = b.oz + ((cy - MY) * 2 + 1) * b.s
    V.dsel = nil
    for i = #D.zones, 1, -1 do
      local zn = D.zones[i]
      if wx >= min(zn.x1, zn.x2) and wx <= max(zn.x1, zn.x2) + 1 and wz >= min(zn.z1, zn.z2) and wz <= max(zn.z1, zn.z2) + 1 then
        V.dk, V.dsel = "zones", i
        break
      end
    end
  end
  drawWindow()
end

local function zoneOf(x, z)
  if not (x and z) then return nil end
  for _, zn in ipairs(D.zones) do
    if x >= min(zn.x1, zn.x2) and x <= max(zn.x1, zn.x2) and z >= min(zn.z1, zn.z2) and z <= max(zn.z1, zn.z2) then return zn end
  end
end

-- rows of the dashboard list: { key, mark, markColor, name, sub }
function T.dashItems()
  local out = {}
  if V.dk == "zones" then
    for i, zn in ipairs(D.zones) do
      out[#out + 1] = { i, "■", (ZCOL[zn.c or 1] or ZCOL[1])[2], zn.name,
        string.format("%s,%s → %s,%s", fmtN(zn.x1), fmtN(zn.z1), fmtN(zn.x2), fmtN(zn.z2)) }
    end
  elseif V.dk == "doors" then
    for i, d in ipairs(D.doors) do
      out[#out + 1] = { i, "▣", V.doorOpen[d] and C.green or C.amber, d.name,
        (d.ctrl and (V.doorOpen[d] and "OPEN  " or (d.reader and "LINKED  " or "NO READER  ")) or "") .. xyz(d) }
    end
  elseif V.dk == "turrets" then
    for _, t in ipairs(V.turList) do
      local r, st = D.turrets[t.addr], V.tstat[t.addr]
      out[#out + 1] = { t.addr, "▲", t.online and C.red or C.offT, r.name,
        (t.online and (st and st.pow and "PWR  " or "") or "offline  ") .. xyz(r) }
    end
  elseif V.dk == "dets" then
    for _, t in ipairs(V.detList) do
      local r = D.dets[t.addr]
      out[#out + 1] = { t.addr, "◉", t.online and C.accent or C.offD, r.name, (t.online and "" or "offline  ") .. xyz(r) }
    end
  else
    for _, dv in ipairs(T.devices()) do
      local kd = DEVKIND[dv.k]
      out[#out + 1] = { dv.addr, kd[2], dv.online and C.text or C.dim, devName(dv.addr),
        (dv.online and "" or "offline  ") .. kd[1] .. "  " .. dv.addr:sub(1, 8) }
    end
  end
  return out
end

-- every Door Controller / reader / writer: the connected ones and the named ones that aren't connected
function T.devices()
  local out, seen = {}, {}
  local lists = { ctrl = V.ctrlList, mag = V.magList, writer = V.writerList, rfid = V.rfidList }
  for _, k in ipairs(DEVORDER) do
    local group = {}
    for _, a in ipairs(lists[k] or {}) do group[#group + 1] = { addr = a, k = k, online = true }; seen[a] = true end
    for a, r in pairs(D.names) do if r.k == k and not seen[a] then group[#group + 1] = { addr = a, k = k, online = false } end end
    table.sort(group, function(p, q) return devName(p.addr):lower() < devName(q.addr):lower() end)
    for _, g in ipairs(group) do out[#out + 1] = g end
  end
  return out
end
function T.devKind(a) for _, dv in ipairs(T.devices()) do if dv.addr == a then return dv.k end end end

function T.devForm(a)
  local k = T.devKind(a)
  if not k then return end
  local r = D.names[a]
  form(DEVKIND[k][1] .. " - " .. a:sub(1, 8), {
    { k = "name", label = "Name:", value = r and r.n or "", max = 20 },
  }, function(v)
    if v.name == "" then D.names[a] = nil else D.names[a] = { n = v.name, k = k } end
    T.save()
    say(v.name == "" and (DEVKIND[k][1] .. " " .. a:sub(1, 8) .. " has no name now.")
      or (DEVKIND[k][1] .. " " .. a:sub(1, 8) .. " is now \"" .. v.name .. "\"."), C.green)
  end, "Leave it empty to show the address again. Full address: " .. a)
end

function T.dashDelete()
  local k, sel = V.dk, V.dsel
  if sel == nil then say("Select something in the list first.", C.red); return drawWindow() end
  if k == "devs" then
    if not D.names[sel] then say("That one has no name to forget.", C.dim); return drawWindow() end
    D.names[sel] = nil
    T.save()
    say("Name forgotten - it shows its address again.", C.dim)
    return drawWindow()
  end
  local nameOf = (k == "zones" and D.zones[sel]) or (k == "doors" and D.doors[sel]) or
                 (k == "turrets" and D.turrets[sel]) or (k == "dets" and D.dets[sel])
  if not nameOf then return end
  local extra = (k == "turrets" or k == "dets") and V.online[sel] and
    "It is still connected, so it comes back (with a default name) right away." or ""
  dialog("Delete", { "Delete \"" .. tostring(nameOf.name) .. "\"?", extra }, {
    { "Delete", function()
        if k == "zones" then table.remove(D.zones, sel)
        elseif k == "doors" then T.closeDoor(D.doors[sel]); table.remove(D.doors, sel)
        elseif k == "turrets" then D.turrets[sel] = nil
        else D.dets[sel] = nil end
        V.dsel = nil
        T.save()
        say("Deleted \"" .. tostring(nameOf.name) .. "\".", C.dim)
      end }, { "Cancel" } })
end

function T.drawDash()
  panel(2, 4, 105, 41, "CAMPUS MAP", "north is up ")
  T.drawMap()
  if V.mapB then
    textW(3, 43, 103, string.format(" Grid every %d blocks   ·   1 cell = %s blocks wide", V.gridStep, fmtN(V.mapB.s)),
      C.dim, C.panel)
  end
  local lx = 3
  for _, l in ipairs({ { "▣ door", C.amber }, { "▲ turret", C.red }, { "◉ detector", C.accent }, { "■ zone", 0x2F6FB5 },
                       { "   dim = not connected   ·   click a marker or zone to select it", C.dim } }) do
    text(lx, 44, " " .. l[1], l[2], C.panel)
    lx = lx + unicode.len(l[1]) + 2
  end

  local x, w = 108, 52
  panel(x, 4, w, 41, "OVERVIEW")
  local st = T.stats()
  label(x + 2, 6, w - 4, string.format("Zones %d     Doors %d     Badges %d", st.zones, st.doors, st.badges), C.text)
  label(x + 2, 7, w - 4, string.format("Turrets %d   (%d connected, %d powered)", st.turrets, st.turOn, st.powered), C.text)
  label(x + 2, 8, w - 4, string.format("Detectors %d   (%d connected)", st.dets, st.detOn), C.text)
  -- list kinds
  local kx = x + 1
  for _, kd in ipairs({ { "zones", "Zones" }, { "doors", "Doors" }, { "turrets", "Turrets" }, { "dets", "Detectors" }, { "devs", "Devices" } }) do
    local s = " " .. kd[2] .. " "
    local act = V.dk == kd[1]
    text(kx, 10, s, act and C.black or C.text, act and C.accent or C.panel2)
    region(V.reg, kx, 10, unicode.len(s), 1, function() V.dk, V.dsel, V.dscroll = kd[1], nil, 0; drawWindow() end)
    kx = kx + unicode.len(s) + 1
  end
  -- the list
  local items = T.dashItems()
  local ROWS = 25
  V.dscroll = max(0, min(V.dscroll, #items - ROWS))
  for r = 1, ROWS do
    local yy = 11 + r
    local it = items[r + V.dscroll]
    if it then
      local sel = it[1] == V.dsel
      local b = sel and C.sel or C.panel
      text(x + 1, yy, " " .. it[2] .. " ", it[3], b)
      textW(x + 4, yy, 18, it[4], sel and C.white or C.text, b)
      textW(x + 22, yy, w - 23, it[5], C.dim, b, "right")
      region(V.reg, x + 1, yy, w - 2, 1, function() V.dsel = (V.dsel == it[1]) and nil or it[1]; drawWindow() end)
    else
      textW(x + 1, yy, w - 2, (r == 1 and #items == 0) and
        ((V.dk == "zones" or V.dk == "doors") and "  None yet - press + Add." or "  None connected yet.") or "", C.dim, C.panel)
    end
  end
  -- buttons
  local bx = x + 2
  if V.dk == "zones" or V.dk == "doors" then
    bx = btn(bx, 38, " + Add ", function()
      if V.dk == "zones" then T.zoneForm() else T.doorForm() end
    end, C.green, C.black)
  end
  bx = btn(bx, 38, " Edit ", function()
    if V.dsel == nil then say("Select something in the list first.", C.red); return drawWindow() end
    if V.dk == "zones" then T.zoneForm(V.dsel) elseif V.dk == "doors" then T.doorForm(V.dsel)
    elseif V.dk == "turrets" then T.turForm(V.dsel) elseif V.dk == "dets" then T.detForm(V.dsel) else T.devForm(V.dsel) end
  end)
  bx = btn(bx, 38, V.dk == "devs" and " Forget name " or " Delete ", T.dashDelete, C.red)
  if V.dk == "devs" and V.dsel and T.devKind(V.dsel) == "ctrl" then
    btn(bx, 38, " Test (open 3 s) ", function()
      local ok, e = T.openDoor({ ctrl = V.dsel, name = devName(V.dsel) }, 3)
      say(ok and ("\"" .. devName(V.dsel) .. "\": its door opens for 3 seconds - go see which one.")
        or ("Can't open it: " .. tostring(e)), ok and C.green or C.red)
      drawWindow()
    end, C.green, C.black)
  end
  local dsel = V.dk == "doors" and D.doors[V.dsel]
  if dsel then
    bx = btn(bx, 38, " Open now ", function()
      local ok, e = T.openDoor(dsel)
      say(ok and (dsel.name .. " opened for " .. (dsel.secs or 3) .. " s.") or ("Can't open " .. dsel.name .. ": " .. tostring(e) .. " (Edit to set one)."),
        ok and C.green or C.red)
      drawWindow()
    end, C.green, C.black)
    btn(bx, 38, " Link reader ", function()
      V.linkDoor, V.linkUntil = dsel, computer.uptime() + (CONFIG.LINK_SECONDS or 30)
      say("Swipe any card on the Mag Card Reader at \"" .. dsel.name .. "\" within " .. (CONFIG.LINK_SECONDS or 30) .. " seconds to link it.", C.amber)
      drawWindow()
    end)
  end
  if V.dk == "turrets" or V.dk == "dets" then
    btn(bx, 38, " Open in Turrets tab ", function()
      if V.dsel then if V.dk == "turrets" then V.tur = V.dsel else V.det = V.dsel end end
      V.tab = "turrets"; drawWindow()
    end)
  end
  -- details of the selected item
  local L = {}
  local sel = V.dsel
  if V.dk == "zones" and D.zones[sel] then
    local zn = D.zones[sel]
    local zw, zl = math.abs(zn.x2 - zn.x1) + 1, math.abs(zn.z2 - zn.z1) + 1
    local nd, nt = 0, 0
    for _, d in ipairs(D.doors) do if zoneOf(d.x, d.z) == zn then nd = nd + 1 end end
    for _, t in pairs(D.turrets) do if zoneOf(t.x, t.z) == zn then nt = nt + 1 end end
    L = { zn.name .. ":  " .. fmtN(zw) .. " x " .. fmtN(zl) .. " blocks", nd .. " door(s) and " .. nt .. " turret(s) inside" }
  elseif V.dk == "doors" and D.doors[sel] then
    local d = D.doors[sel]
    local zn = zoneOf(d.x, d.z)
    L = { d.name .. (d.kind ~= "" and d.kind and ("  (" .. d.kind .. ")") or "") .. (zn and ("  ·  in " .. zn.name) or ""),
          d.ctrl and string.format("%s%s · reader %s · %s+ · %ss", devName(d.ctrl), d.pw and " (pw)" or "",
            devName(d.reader), d.level or "Guest", fmtN(d.secs or 3))
          or "Marker only: Edit it to set a Door Controller + reader." }
  elseif V.dk == "turrets" and D.turrets[sel] then
    local r, s = D.turrets[sel], V.tstat[sel]
    L = { sel:sub(1, 8) .. "  ·  " .. (V.online[sel] and ("connected, " .. (s and s.pow and "powered" or "off") ..
          (s and s.ready and ", ready" or "")) or "not connected"),
          string.format("Yaw offset %s°, %s, barrel %s", fmtN(r.off or 0), (r.dir or 1) == 1 and "clockwise" or "counter-cw", fmtN(r.barrel or 1)) }
  elseif V.dk == "dets" and D.dets[sel] then
    local r = D.dets[sel]
    L = { sel:sub(1, 8) .. "  ·  " .. (V.online[sel] and "connected" or "not connected"),
          "Scan coordinates: " .. ({ auto = "auto", abs = "absolute", rel = "relative" })[r.mode or "auto"] }
  elseif V.dk == "devs" and V.dsel and T.devKind(V.dsel) then
    local a, k = V.dsel, T.devKind(V.dsel)
    local used = {}
    for _, d in ipairs(D.doors) do if d.ctrl == a or d.reader == a then used[#used + 1] = d.name end end
    L = { DEVKIND[k][1] .. "  ·  " .. a:sub(1, 23) .. "...",
          (k == "ctrl" or k == "mag") and (#used > 0 and ("Used by door: " .. table.concat(used, ", ")) or "Not used by a door yet.")
            or (V.online[a] ~= nil and "" or "Edit gives it a name.") }
  else
    L = { V.dk == "devs" and "Select a device, then Edit to name it." or "Select a row (or click the map) for details.",
          V.dk == "devs" and "Swipe a card on a reader: the status bar says which." or "" }
  end
  label(x + 2, 41, w - 4, L[1], C.text)
  label(x + 2, 42, w - 4, L[2], C.dim)
end

---------------------------------------------------------------- scanning
function T.scan()
  local a = V.det
  if not a then say("No entity detector selected.", C.red); return end
  if not V.online[a] then say("That detector is not connected.", C.red); return end
  local R = V.radius or SETTINGS.radius or 16
  local list, errs, pnames = {}, {}, {}
  -- The detector caps the radius at the server's OpenSecurity config and then HALVES it,
  -- so ask for twice the radius. false = absolute (world) coordinates.
  -- scanEntities also returns players: they are matched by name to scanPlayers' list.
  local function take(res, kind, err)
    if res == false or res == nil then
      errs[#errs + 1] = tostring(err or "scan failed (not enough power in the OC network?)")
      return
    end
    if type(res) ~= "table" then return end
    for _, e in pairs(res) do
      if type(e) == "table" and tonumber(e.x) and tonumber(e.z) then
        local nm = tostring(e.name or "?")
        local k = kind
        if kind == "player" then pnames[nm] = true
        elseif pnames[nm] then k = nil                  -- a player we already have
        elseif nm:match("^item%.") or nm:match("^[Ii]tem") then k = "item" end
        if k and not (V.filter == 3 and k == "player") then
          list[#list + 1] = { name = nm, x = tonumber(e.x), y = tonumber(e.y) or 0, z = tonumber(e.z), range = tonumber(e.range), kind = k }
        end
      end
    end
  end
  local r, e = call(a, "scanPlayers", R * 2, false); take(r, "player", e)
  if V.filter ~= 2 then r, e = call(a, "scanEntities", R * 2, false); take(r, "mob", e) end
  if V.filter == 3 then for i = #list, 1, -1 do if list[i].kind == "player" then table.remove(list, i) end end end
  V.scanAt, V.scanDet, V.scanR = now(), a, R
  -- some versions only send entityDetect events: listen for a moment
  V.evScan = (#list == 0) and { det = a, untilT = computer.uptime() + 1.2, kind = V.filter == 2 and "player" or "entity" } or nil
  T.setEnts(list)
  if #errs > 0 then say("Scan problem: " .. errs[1], C.red)
  else say("Scan: " .. #list .. " found within " .. R .. " blocks of " .. D.dets[a].name .. ".", C.green) end
end

-- entityDetect event (fallback when scan returns nothing)
function T.onEntity(addr, name, range, x, y, z)
  local s = V.evScan
  if not s or s.det ~= addr or computer.uptime() > s.untilT or not tonumber(x) then return end
  local list = V.raw or {}
  list[#list + 1] = { name = tostring(name or "?"), range = tonumber(range), x = tonumber(x), y = tonumber(y) or 0,
                      z = tonumber(z) or 0, kind = s.kind }
  T.setEnts(list)
  say("Scan: " .. #list .. " found (from detector events).", C.green)
  V.redraw = true
end

-- raw scan results -> positions relative to the detector (dx, dy, dz) and in the world (wx, wy, wz)
function T.setEnts(list)
  V.raw = list
  local det = D.dets[V.scanDet] or {}
  local R = V.scanR or 16
  local hasPos = det.x ~= nil
  local mode = det.mode or "auto"
  if mode == "auto" then
    if hasPos then
      local near = 0
      for _, e in ipairs(list) do
        local dx, dz = e.x - (det.x + 0.5), e.z - (det.z + 0.5)
        if dx * dx + dz * dz <= (R + 3) ^ 2 then near = near + 1 end
      end
      mode = (#list == 0 or near * 2 >= #list) and "abs" or "rel"
    else
      mode = "rel"
      for _, e in ipairs(list) do if math.abs(e.x) > R + 3 or math.abs(e.z) > R + 3 then mode = "abs" end end
    end
  end
  V.scanMode = mode
  local ents = {}
  for _, e in ipairs(list) do
    local n = { name = e.name, kind = e.kind, range = e.range }
    if mode == "abs" then
      n.wx, n.wy, n.wz = e.x, e.y, e.z
      if hasPos then n.dx, n.dy, n.dz = e.x - (det.x + 0.5), e.y - (det.y + 0.5), e.z - (det.z + 0.5) end
    else
      n.dx, n.dy, n.dz = e.x - 0.5, e.y - 0.5, e.z - 0.5
      if hasPos then n.wx, n.wy, n.wz = det.x + e.x, det.y + e.y, det.z + e.z end
    end
    n.dist = n.dx and math.sqrt(n.dx ^ 2 + n.dy ^ 2 + n.dz ^ 2) or (e.range or 0)
    ents[#ents + 1] = n
  end
  table.sort(ents, function(p, q) return p.dist < q.dist end)
  local keep = V.tsel and V.ents[V.tsel] and V.ents[V.tsel].name
  V.ents, V.tsel = ents, nil
  if keep then for i, e in ipairs(ents) do if e.name == keep then V.tsel = i; break end end end
end

---------------------------------------------------------------- aiming
-- yaw / pitch (degrees) for turret record tr to hit entity e
function T.aim(tr, e)
  if not tr or tr.x == nil then return nil, nil, nil, "set this turret's position first (Set name / position)" end
  if not e then return nil, nil, nil, "pick a target" end
  if e.wx == nil then return nil, nil, nil, "set the detector's position first (Set name / position)" end
  local ox, oy, oz = tr.x + 0.5, tr.y + (tr.barrel or 1), tr.z + 0.5
  local dx, dy, dz = e.wx - ox, e.wy + (SETTINGS.aimHeight or 1) - oy, e.wz - oz
  local hz = math.sqrt(dx * dx + dz * dz)
  local bearing = math.deg(atan2(dx, -dz)) % 360          -- 0 = north (-Z), 90 = east (+X)
  local yaw = ((tr.dir or 1) * bearing + (tr.off or 0)) % 360
  local pitch = math.deg(atan2(dy, hz))
  if tr.pinv then pitch = -pitch end
  return yaw, pitch, math.sqrt(hz * hz + dy * dy), nil, bearing
end

-- another player close to the line of fire (in front of the turret)?
function T.lineRisk(tr, tgt)
  if SETTINGS.safeLine == false or not (tr and tr.x and tgt and tgt.wx) then return nil end
  local ox, oy, oz = tr.x + 0.5, tr.y + (tr.barrel or 1), tr.z + 0.5
  local vx, vy, vz = tgt.wx - ox, tgt.wy + (SETTINGS.aimHeight or 1) - oy, tgt.wz - oz
  local L2 = vx * vx + vy * vy + vz * vz
  if L2 <= 0 then return nil end
  for _, e in ipairs(V.ents) do
    if e ~= tgt and e.kind == "player" and e.wx then
      local px, py, pz = e.wx - ox, e.wy + 1 - oy, e.wz - oz
      local t = (px * vx + py * vy + pz * vz) / L2
      if t > 0 then
        local cx, cy, cz = px - t * vx, py - t * vy, pz - t * vz
        if cx * cx + cy * cy + cz * cz <= 2.25 then return e.name end
      end
    end
  end
end

function T.move(a, yaw, pitch)
  local ok, e = invoke(a, "moveTo", yaw, pitch)
  if not ok then ok, e = invoke(a, "moveTo", floor(yaw + 0.5), floor(pitch + 0.5)) end   -- some versions want whole degrees
  return (not ok) and e or nil
end

-- AIM (fire = false) or FIRE (fire = true) the selected turret at the selected target
function T.engage(fire)
  local a = V.tur
  local tr = a and D.turrets[a]
  local tgt = V.tsel and V.ents[V.tsel]
  if not a or not V.online[a] then say("Select a connected turret first.", C.red); return drawWindow() end
  if not tgt then say("Pick a target: click a dot on the radar or a row in the target list.", C.red); return drawWindow() end
  local yaw, pitch, _, err = T.aim(tr, tgt)
  if not yaw then say("Can't aim: " .. err .. ".", C.red); return drawWindow() end
  if pitch < -45 or pitch > 90 then
    say(string.format("Out of reach: needs pitch %.0f°, the turret can do -45° to 90°.", pitch), C.red)
    return drawWindow()
  end
  local function go()
    call(a, "powerOn")
    if fire then call(a, "setArmed", true); V.armed[a] = true end
    local sh = tonumber((call(a, "getShaftLength"))) or 0
    if sh < 1 then call(a, "extendShaft", 2) end              -- the shaft has to be out to fire
    local e = T.move(a, yaw, pitch)
    if e then say("moveTo failed: " .. e, C.red); return end
    V.cmd[a] = { yaw = yaw, pitch = pitch }
    V.job = { addr = a, fire = fire, t0 = computer.uptime(), name = tgt.name }
    say(string.format("%s %s - turning to yaw %.1f°, pitch %.1f°...", fire and "Firing at" or "Aiming at", tgt.name, yaw, pitch), C.amber)
  end
  if not fire then go(); return drawWindow() end
  local risk = T.lineRisk(tr, tgt)
  local cf = SETTINGS.confirmFire or 2
  if risk or cf == 3 or (cf == 2 and tgt.kind == "player") then
    local lines = { "Fire " .. tr.name .. " at " .. tgt.name .. (tgt.kind == "player" and " (a PLAYER)" or "") .. "?",
                    string.format("Distance %.1f blocks   ·   yaw %.1f°   pitch %.1f°", tgt.dist or 0, yaw, pitch) }
    if risk then
      lines[#lines + 1] = ""
      lines[#lines + 1] = "WARNING: " .. risk .. " is close to the line of fire!"
    end
    dialog("Confirm Fire", lines, { { "FIRE", go }, { "Cancel" } })
  else
    go()
    drawWindow()
  end
end

-- called every loop pass while a turret is turning
function T.jobTick()
  local j = V.job
  if not j then return end
  local up = computer.uptime()
  local on = call(j.addr, "isOnTarget")
  if on == nil then on = call(j.addr, "isOnPoint") end
  if on ~= true and up - j.t0 < (CONFIG.MOVE_TIMEOUT or 4) then return end
  V.job = nil
  V.redraw = true
  if not j.fire then
    say("Aimed at " .. j.name .. (on == true and "." or " (stopped waiting for the turret to finish turning)."), C.green)
    return
  end
  local ok, err = call(j.addr, "fire")
  if ok then
    say("FIRED at " .. j.name .. ".", C.green)
    if (CONFIG.FIRE_RESCAN or 0) > 0 then V.rescanAt = up + CONFIG.FIRE_RESCAN end
  else
    say("Did not fire: " .. tostring(err or "turret not ready (cooling down, unarmed, shaft in, or low energy)"), C.red)
  end
end

-- manual aiming (calibration)
function T.nudge(dyaw, dpitch)
  local a = V.tur
  if not a or not V.online[a] then say("Select a connected turret first.", C.red); return drawWindow() end
  local c = V.cmd[a] or { yaw = 0, pitch = 0 }
  c.yaw = (c.yaw + dyaw) % 360
  c.pitch = max(-45, min(90, c.pitch + dpitch))
  V.cmd[a] = c
  call(a, "powerOn")
  local e = T.move(a, c.yaw, c.pitch)
  say(e and ("moveTo failed: " .. e) or string.format("Turret moved to yaw %.1f°, pitch %.1f°.", c.yaw, c.pitch), e and C.red or C.text)
  drawWindow()
end

function T.calibrate()
  local a = V.tur
  local tr, tgt, c = a and D.turrets[a], V.tsel and V.ents[V.tsel], a and V.cmd[a]
  if not (tr and tgt and c) then say("Pick a turret and a target, aim with the arrows until it points at the target, then save.", C.red); return drawWindow() end
  local _, _, _, err, bearing = T.aim(tr, tgt)
  if not bearing then say("Can't calibrate: " .. err .. ".", C.red); return drawWindow() end
  tr.off = (c.yaw - (tr.dir or 1) * bearing) % 360
  T.save()
  say(string.format("Calibration saved: yaw offset %.1f° for %s.", tr.off, tr.name), C.green)
  drawWindow()
end

---------------------------------------------------------------- turrets tab
local RCX, RCY, RCW, RCH = 45, 6, 76, 38        -- radar: 76 x 38 cells = 76 x 76 pixels

function T.drawRadar()
  local pw, ph = RCW, RCH * 2
  local cv = newCanvas(pw, ph, C.radar)
  local cx, cy, R = 38, 38, 36
  local rad = V.scanR or V.radius or SETTINGS.radius or 16
  local k = R / rad
  for ring = 1, 4 do
    local r = R * ring / 4
    for ang = 0, 359, ring == 4 and 1 or 3 do
      local t = math.rad(ang)
      cset(cv, floor(cx + r * math.cos(t) + 0.5), floor(cy + r * math.sin(t) + 0.5), ring == 4 and C.ring or C.ring2)
    end
  end
  for i = 1, pw, 2 do cset(cv, i, cy, C.ring2) end
  for i = 1, ph, 2 do cset(cv, cx, i, C.ring2) end
  local function dot(px, py, c) cset(cv, px, py, c); cset(cv, px + 1, py, c); cset(cv, px, py + 1, c); cset(cv, px + 1, py + 1, c) end
  -- turrets, placed relative to the detector
  local det = D.dets[V.scanDet or V.det or ""]
  local tpx, tpy
  if det and det.x then
    for a, t in pairs(D.turrets) do
      if t.x then
        local px = floor(cx + (t.x - det.x) * k + 0.5)
        local py = floor(cy + (t.z - det.z) * k + 0.5)
        if px >= 1 and px < pw and py >= 1 and py < ph then
          dot(px, py, a == V.tur and C.red or C.offT)
          if a == V.tur then tpx, tpy = px, py end
        end
      end
    end
  end
  -- line of fire to the selected target
  local tgt = V.tsel and V.ents[V.tsel]
  if tgt and tgt.dx and tpx then
    cline(cv, tpx, tpy, floor(cx + tgt.dx * k + 0.5), floor(cy + tgt.dz * k + 0.5), 0x6A1A1A)
  end
  -- entities
  local unplaced = 0
  for i, e in ipairs(V.ents) do
    if e.dx then
      local px = max(1, min(pw - 1, floor(cx + e.dx * k + 0.5)))
      local py = max(1, min(ph - 1, floor(cy + e.dz * k + 0.5)))
      e.px, e.py = px, py
      dot(px, py, i == V.tsel and C.white or (KCOL[e.kind] or C.green))
    else
      e.px = nil
      unplaced = unplaced + 1
    end
  end
  -- the detector at the center
  cset(cv, cx, cy, C.accent); cset(cv, cx - 1, cy, C.accent); cset(cv, cx + 1, cy, C.accent)
  cset(cv, cx, cy - 1, C.accent); cset(cv, cx, cy + 1, C.accent)
  -- brackets around the selected target
  if tgt and tgt.px then
    local px, py = tgt.px, tgt.py
    for _, o in ipairs({ { -2, -2 }, { -1, -2 }, { -2, -1 }, { 3, -2 }, { 2, -2 }, { 3, -1 },
                         { -2, 3 }, { -1, 3 }, { -2, 2 }, { 3, 3 }, { 2, 3 }, { 3, 2 } }) do
      cset(cv, px + o[1], py + o[2], C.white)
    end
  end
  crender(cv, RCX, RCY)
  if #V.ents == 0 then
    textW(RCX + 22, RCY + 18, 32, V.scanAt and "nothing in range" or "press SCAN", C.ring, C.radar, "center")
  elseif unplaced > 0 then
    textW(RCX + 8, RCY + 1, 60, unplaced .. " target(s) can't be placed: set this detector's position", C.amber, C.radar, "center")
  end
  region(V.reg, RCX, RCY, RCW, RCH, function(x, y) T.radarClick(x, y) end)
end

function T.radarClick(x, y)
  local px, py = x - RCX + 1, (y - RCY) * 2 + 1.5
  local best, bd
  for i, e in ipairs(V.ents) do
    if e.px then
      local d = (e.px + 0.5 - px) ^ 2 + (e.py + 0.5 - py) ^ 2
      if d <= 20 and (not bd or d < bd) then best, bd = i, d end
    end
  end
  if best then V.tsel = best else V.tsel = nil end
  drawWindow()
end

local function onOff(b) return b and "ON" or "off" end

function T.drawTurrets()
  -- left: detectors, turrets, scan
  local x, w = 2, 42
  panel(x, 4, w, 41, "DETECTORS & TURRETS")
  label(x + 1, 5, w - 2, "Entity detectors", C.text)
  for r = 1, 6 do
    local it = V.detList[r]
    local yy = 5 + r
    if it then
      local rec, sel = D.dets[it.addr], it.addr == V.det
      local b = sel and C.sel or C.panel
      text(x + 1, yy, " ◉ ", it.online and C.accent or C.offD, b)
      textW(x + 4, yy, 18, rec.name, sel and C.white or C.text, b)
      textW(x + 22, yy, w - 23, it.online and (rec.x and xyz(rec) or "no position") or "offline", C.dim, b, "right")
      region(V.reg, x + 1, yy, w - 2, 1, function() V.det = it.addr; drawWindow() end)
    else
      textW(x + 1, yy, w - 2, (r == 1) and "  none connected - see the setup notes" or "", C.dim, C.panel)
    end
  end
  btn(x + 2, 12, " Set name / position ", function() T.detForm(V.det) end)

  label(x + 1, 14, w - 2, "Energy turrets", C.text)
  for r = 1, 6 do
    local it = V.turList[r]
    local yy = 14 + r
    if it then
      local rec, sel, st = D.turrets[it.addr], it.addr == V.tur, V.tstat[it.addr]
      local b = sel and C.sel or C.panel
      text(x + 1, yy, " ▲ ", it.online and C.red or C.offT, b)
      textW(x + 4, yy, 18, rec.name, sel and C.white or C.text, b)
      textW(x + 22, yy, w - 23, it.online and ((st and st.pow and "PWR " or "") .. (st and st.ready and "READY" or "")) or "offline",
        C.dim, b, "right")
      region(V.reg, x + 1, yy, w - 2, 1, function() V.tur = it.addr; drawWindow() end)
    else
      textW(x + 1, yy, w - 2, (r == 1) and "  none connected - see the setup notes" or "", C.dim, C.panel)
    end
  end
  btn(x + 2, 21, " Set name / position ", function() T.turForm(V.tur) end)

  -- selected turret controls
  local a = V.tur
  local st = a and V.tstat[a]
  label(x + 1, 23, w - 2, "Selected turret" .. (a and (": " .. D.turrets[a].name) or ""), C.text)
  if a and V.online[a] then
    label(x + 2, 24, 14, "Power:  " .. onOff(st and st.pow), st and st.pow and C.green or C.dim)
    btn(x + 17, 24, st and st.pow and " Power off " or " Power on ", function()
      call(a, st and st.pow and "powerOff" or "powerOn"); T.poll(); drawWindow()
    end)
    label(x + 2, 25, 14, "Armed:  " .. onOff(V.armed[a]), V.armed[a] and C.red or C.dim)
    btn(x + 17, 25, V.armed[a] and " Disarm " or " Arm ", function()
      local want = not V.armed[a]
      local ok, e = invoke(a, "setArmed", want)
      if not ok then say("setArmed failed: " .. e, C.red) else V.armed[a] = want end
      drawWindow()
    end, V.armed[a] and C.btn or C.red)
    label(x + 2, 26, 14, "Shaft:  " .. (st and st.shaft and tostring(st.shaft) or "?") .. "/2", C.dim)
    local sx = btn(x + 17, 26, " Extend ", function() call(a, "extendShaft", 2); T.poll(); drawWindow() end)
    btn(sx, 26, " Retract ", function() call(a, "extendShaft", 0); T.poll(); drawWindow() end)
    label(x + 2, 27, w - 4, "Ready:  " .. (st and st.ready and "yes" or "no  (needs power, armed, shaft out, cooled)"),
      st and st.ready and C.green or C.dim)
    local c = V.cmd[a]
    label(x + 2, 28, w - 4, c and string.format("Pointing: yaw %.1f°  pitch %.1f°", c.yaw, c.pitch) or "Pointing: unknown (not moved yet)", C.dim)
  else
    label(x + 2, 24, w - 4, a and "This turret is not connected." or "No turret.", C.dim)
  end

  -- scan
  label(x + 1, 30, w - 2, "Scan", C.text)
  label(x + 2, 31, 10, "Radius:")
  V.radius = V.radius or SETTINGS.radius or 16
  cyc(x + 12, 31, 16, V.radius .. " blocks", function(d)
    V.radius = RADII[(idxOf(RADII, V.radius) - 1 + d) % #RADII + 1]; drawWindow()
  end)
  label(x + 2, 32, 10, "Show:")
  cyc(x + 12, 32, 16, FILTERS[V.filter], function(d) V.filter = (V.filter - 1 + d) % #FILTERS + 1; drawWindow() end)
  bigBtn(x + 2, 34, w - 4, "SCAN", C.green, function() T.scan(); drawWindow() end, C.black)
  if V.scanAt then
    local dn = D.dets[V.scanDet] and D.dets[V.scanDet].name or "?"
    label(x + 2, 38, w - 4, "Last scan " .. (V.scanAt > 1e9 and fmtStamp(V.scanAt):sub(7) or "") .. " · " .. #V.ents .. " found · " .. dn, C.dim)
    label(x + 2, 39, w - 4, "Scan coordinates: " .. (V.scanMode == "abs" and "absolute (world)" or "relative to detector"), C.dim)
  end
  label(x + 2, 41, w - 4, "Nothing here fires by itself: every shot", C.dim)
  label(x + 2, 42, w - 4, "is a button you press.", C.dim)

  -- center: radar
  local dname = V.det and D.dets[V.det] and D.dets[V.det].name or "no detector"
  panel(44, 4, 78, 41, "RADAR", dname .. " ")
  text(44 + 38, 5, "N", C.accent, C.panel)
  T.drawRadar()
  local lx = 45
  for _, l in ipairs({ { "● player", KCOL.player }, { "● mob", KCOL.mob }, { "● item", KCOL.item }, { "▲ turret", C.red },
                       { "+ detector", C.accent }, { "ring = " .. fmtN((V.scanR or V.radius or 16) / 4) .. " blocks", C.dim } }) do
    text(lx, 44, l[1], l[2], C.panel)
    lx = lx + unicode.len(l[1]) + 2
  end

  -- right: targets + fire control
  x, w = 123, 37
  panel(x, 4, w, 41, "TARGETS", #V.ents .. " ")
  label(x + 1, 5, w - 2, "   NAME              DIST    ΔY")
  local ROWS = 13
  V.tscroll = max(0, min(V.tscroll, #V.ents - ROWS))
  for r = 1, ROWS do
    local i = r + V.tscroll
    local e = V.ents[i]
    local yy = 5 + r
    if e then
      local sel = i == V.tsel
      local b = sel and C.sel or C.panel
      text(x + 1, yy, " ● ", KCOL[e.kind] or C.green, b)
      textW(x + 4, yy, 17, e.name, sel and C.white or C.text, b)
      textW(x + 21, yy, 7, string.format("%.1f", e.dist or 0), C.dim, b, "right")
      textW(x + 28, yy, w - 29, e.dy and string.format("%+.0f", e.dy) or "?", C.dim, b, "right")
      region(V.reg, x + 1, yy, w - 2, 1, function() V.tsel = (V.tsel == i) and nil or i; drawWindow() end)
    else
      textW(x + 1, yy, w - 2, "", C.dim, C.panel)
    end
  end
  fill(x, 20, w, 1, C.panel2)
  text(x + 1, 20, "FIRE CONTROL", C.accent, C.panel2)
  local tgt = V.tsel and V.ents[V.tsel]
  local tr = V.tur and D.turrets[V.tur]
  if tgt then
    label(x + 2, 21, w - 4, "Target:  " .. tgt.name .. "  (" .. tgt.kind .. ")", C.text)
    label(x + 2, 22, w - 4, "At:      " .. (tgt.wx and string.format("%.1f %.1f %.1f", tgt.wx, tgt.wy, tgt.wz) or "unknown"))
    label(x + 2, 23, w - 4, string.format("Distance %.1f blocks from the detector", tgt.dist or 0))
  else
    label(x + 2, 21, w - 4, "Target:  none - click a dot or a row", C.text)
  end
  label(x + 2, 24, w - 4, "Turret:  " .. (tr and tr.name or "none"), C.text)
  local yaw, pitch, dist, err = T.aim(tr, tgt)
  if yaw then
    label(x + 2, 25, w - 4, string.format("Aim:     yaw %.1f°  pitch %.1f°", yaw, pitch), C.green)
    local risk = T.lineRisk(tr, tgt)
    if pitch < -45 or pitch > 90 then label(x + 2, 26, w - 4, "Out of reach (pitch -45° to 90°)", C.red)
    elseif risk then label(x + 2, 26, w - 4, "! " .. risk .. " near the line of fire", C.red)
    else label(x + 2, 26, w - 4, string.format("%.1f blocks from the turret", dist), C.dim) end
  elseif tgt or tr then
    label(x + 2, 25, w - 4, "Aim:     " .. tostring(err), C.amber)
  end
  bigBtn(x + 1, 28, 11, "AIM", C.btn, function() T.engage(false) end)
  bigBtn(x + 13, 28, w - 14, V.job and (V.job.fire and "FIRING..." or "TURNING...") or "FIRE", C.red, function() T.engage(true) end)

  label(x + 1, 32, w - 2, "Manual aim / calibration", C.text)
  local step = SETTINGS.aimStep or 2
  local mx = btn(x + 2, 33, " ◄ yaw ", function() T.nudge(-step, 0) end)
  mx = btn(mx, 33, " yaw ► ", function() T.nudge(step, 0) end)
  mx = btn(mx, 33, " ▲ ", function() T.nudge(0, step) end)
  btn(mx, 33, " ▼ ", function() T.nudge(0, -step) end)
  label(x + 2, 34, 8, "Step:")
  cyc(x + 9, 34, 12, step .. "°", function(d)
    local S = { 0.5, 1, 2, 5, 10, 30 }
    SETTINGS.aimStep = S[(idxOf(S, step) - 1 + d) % #S + 1]; saveSettings(); drawWindow()
  end)
  btn(x + 2, 36, " Save as calibration ", T.calibrate, C.gold, C.black)
  label(x + 2, 38, w - 4, "If AIM misses: point the turret at the", C.dim)
  label(x + 2, 39, w - 4, "target with the arrows, then press", C.dim)
  label(x + 2, 40, w - 4, "Save as calibration (fixes the yaw).", C.dim)
  label(x + 2, 41, w - 4, "Wrong way round or up/down flipped?", C.dim)
  label(x + 2, 42, w - 4, "Change it in Set name / position.", C.dim)
end

---------------------------------------------------------------- badges
-- short signature (pure Lua, so it never changes when hardware changes)
function T.sig(id, name)
  local s = (D.secret or "") .. "|" .. id .. "|" .. name
  local h1, h2 = 5381, 52711
  for i = 1, #s do
    local b = s:byte(i)
    h1 = (h1 * 33 + b) % 4294967291
    h2 = (h2 * 31 + b * 7 + i) % 16777213
  end
  return string.format("%08x%04x", h1, h2 % 65536)
end
function T.badgeData(b) return "LYS1:" .. b.id .. ":" .. T.sig(b.id, b.name) end
function T.badge(id) for _, b in ipairs(D.badges) do if b.id == id then return b end end end

function T.writeBadge(b)
  if not V.writer then
    say("Badge #" .. b.id .. " for " .. b.name .. " saved. No Card Writer connected, so no card was written.", C.amber)
    return
  end
  local ok, err = call(V.writer, "write", T.badgeData(b), unicode.sub(b.label, 1, 32), SETTINGS.lockCards ~= false)
  if ok == false or err then
    say("Card not written: " .. tostring(err or "is there a blank card in the Card Writer?"), C.red)
    return
  end
  b.written, b.uuid = floor(now()), nil
  T.save()
  say("Badge #" .. b.id .. " written for " .. b.name .. ". Take the card out of the Card Writer.", C.green)
end

function T.newBadge()
  form("New Badge", {
    { k = "name", label = "Person's name:", value = "", max = 24 },
    { k = "level", label = "Access level:", value = "Resident", kind = "choice", choices = LEVELS },
    { k = "label", label = "Card label (optional):", value = "", max = 28 },
  }, function(v)
    if v.name == "" then return "A badge needs a person's name." end
    D.seq = D.seq + 1
    local b = { id = string.format("%05d", D.seq), name = v.name, level = v.level,
                label = v.label ~= "" and v.label or (v.name .. " - Lymanos"), at = floor(now()), st = "active" }
    table.insert(D.badges, 1, b)
    V.bsel, V.bscroll = b.id, 0
    T.save()
    T.writeBadge(b)
  end, V.writer and "Put a blank RFID card or magnetic card in the Card Writer first."
    or "No Card Writer connected: the badge is saved and can be written later.")
end

-- what a card read means: { ok, why, badge }
function T.verify(data, uuid)
  if type(data) ~= "string" or not data:match("^LYS1:") then return { ok = false, why = "not a Lymanos badge" } end
  local id, s = data:match("^LYS1:(%d+):(%x+)$")
  local b = id and T.badge(id)
  if not b then return { ok = false, why = "unknown badge #" .. tostring(id) .. " (deleted?)" } end
  if s ~= T.sig(b.id, b.name) then return { ok = false, why = "signature doesn't match - forged or damaged", badge = b } end
  if b.st ~= "active" then return { ok = false, why = "badge is REVOKED", badge = b } end
  if uuid then
    if not b.uuid then b.uuid = uuid; T.save()                 -- first read: remember this card
    elseif b.uuid ~= uuid then return { ok = false, why = "a copy (card id differs from the original)", badge = b } end
  end
  return { ok = true, why = b.level .. " access", badge = b }
end

function T.rfidTest()
  if not V.rfid then say("No RFID Reader connected.", C.red); return drawWindow() end
  local res, err = call(V.rfid, "scan", 8)
  V.rfidRes = {}
  if type(res) ~= "table" then say("RFID scan failed: " .. tostring(err or "no result"), C.red); return drawWindow() end
  for _, e in pairs(res) do
    if type(e) == "table" then
      local r = T.verify(e.data, e.uuid)
      r.player = e.name
      V.rfidRes[#V.rfidRes + 1] = r
    end
  end
  say("RFID scan: " .. #V.rfidRes .. " card(s) within 8 blocks.", C.green)
  drawWindow()
end

function T.drawBadges()
  local x, w = 2, 100
  panel(x, 4, w, 41, "BADGES", #D.badges .. " badge(s) ")
  local cols = { { "#", 7 }, { "NAME", 22 }, { "LEVEL", 10 }, { "CARD LABEL", 24 }, { "CREATED", 16 }, { "WRITTEN", 9 }, { "STATUS", 9 } }
  local cx = x + 2
  for _, c in ipairs(cols) do textW(cx, 6, c[2], c[1], C.dim, C.panel); cx = cx + c[2] end
  local ROWS = 34
  V.bscroll = max(0, min(V.bscroll, #D.badges - ROWS))
  for r = 1, ROWS do
    local b = D.badges[r + V.bscroll]
    local yy = 6 + r
    if b then
      local sel = b.id == V.bsel
      local bgc = sel and C.sel or C.panel
      local cells = { b.id, b.name, b.level, b.label, fmtStamp(b.at), b.written and "yes" or "no",
                      b.st == "active" and "active" or "REVOKED" }
      cx = x + 2
      fill(x + 1, yy, w - 2, 1, bgc)
      for i, c in ipairs(cols) do
        local col = (i == 7 and b.st ~= "active") and C.red or ((i == 6 and not b.written) and C.amber or (sel and C.white or C.text))
        textW(cx, yy, c[2] - 1, cells[i], col, bgc)
        cx = cx + c[2]
      end
      region(V.reg, x + 1, yy, w - 2, 1, function() V.bsel = (V.bsel == b.id) and nil or b.id; drawWindow() end)
    else
      textW(x + 1, yy, w - 2, (r == 2 and #D.badges == 0) and "   No badges yet - press + NEW BADGE." or "", C.dim, C.panel)
    end
  end
  label(x + 2, 42, w - 4, #D.badges > ROWS and "Scroll for more · click a badge to select it" or "Click a badge to select it.")

  -- right side
  x, w = 103, 57
  panel(x, 4, w, 41, "ISSUE A BADGE")
  label(x + 2, 6, w - 4, "Card Writer:  " .. (V.writer and ("\"" .. devName(V.writer) .. "\" connected") or "not connected"),
    V.writer and C.green or C.amber)
  label(x + 2, 7, w - 4, "Card in writer:  " .. (V.cardIn == nil and "unknown (insert one)" or (V.cardIn and "yes" or "no")), C.dim)
  bigBtn(x + 2, 9, 24, "+ NEW BADGE", C.gold, T.newBadge, C.black)
  label(x + 28, 9, w - 30, "1. Put a blank card in", C.dim)
  label(x + 28, 10, w - 30, "   the Card Writer", C.dim)
  label(x + 28, 11, w - 30, "2. Name + access level", C.dim)
  label(x + 2, 13, w - 4, "Cards are " .. (SETTINGS.lockCards ~= false and "locked after writing (Settings)." or "NOT locked after writing (Settings)."), C.dim)

  fill(x, 15, w, 1, C.panel2)
  text(x + 1, 15, "SELECTED BADGE", C.accent, C.panel2)
  local b = V.bsel and T.badge(V.bsel)
  if b then
    label(x + 2, 16, w - 4, "#" .. b.id .. "   " .. b.name .. "   ·   " .. b.level, C.text)
    label(x + 2, 17, w - 4, "Card label: " .. b.label)
    label(x + 2, 18, w - 4, "Created " .. fmtStamp(b.at) .. "   ·   written " .. (b.written and fmtStamp(b.written) or "never"))
    label(x + 2, 19, w - 4, "Card id: " .. (b.uuid or "learned the first time the card is read"))
    label(x + 2, 20, w - 4, "Status: " .. (b.st == "active" and "active" or "REVOKED"), b.st == "active" and C.green or C.red)
    local bx = btn(x + 2, 22, b.written and " Write to a new card " or " Write card ", function() T.writeBadge(b); drawWindow() end)
    bx = btn(bx, 22, " Level ► ", function()
      b.level = LEVELS[idxOf(LEVELS, b.level) % #LEVELS + 1]; T.save(); drawWindow()
    end)
    bx = btn(bx, 22, b.st == "active" and " Revoke " or " Reactivate ", function()
      b.st = b.st == "active" and "revoked" or "active"; T.save()
      say("Badge #" .. b.id .. " is now " .. b.st .. ".", C.dim); drawWindow()
    end, b.st == "active" and C.amber or C.green, C.black)
    btn(bx, 22, " Delete ", function()
      dialog("Delete Badge", { "Delete badge #" .. b.id .. " (" .. b.name .. ")?", "Its card stops being valid." }, {
        { "Delete", function()
            for i, x2 in ipairs(D.badges) do if x2 == b then table.remove(D.badges, i); break end end
            V.bsel = nil; T.save(); say("Badge #" .. b.id .. " deleted.", C.dim)
          end }, { "Cancel" } })
    end, C.red)
  else
    label(x + 2, 17, w - 4, "Click a badge in the list.")
  end

  fill(x, 25, w, 1, C.panel2)
  text(x + 1, 25, "READER TEST", C.accent, C.panel2)
  label(x + 2, 26, w - 4, "Swipe a badge on any Mag Card Reader (readers linked to a", C.dim)
  label(x + 2, 27, w - 4, "door open it too), or scan with an RFID Reader:", C.dim)
  local rx = btn(x + 2, 29, " Scan RFID (8 blocks) ", T.rfidTest, V.rfid and C.btn or C.line)
  label(rx, 29, w - (rx - x) - 1, V.rfid and "" or "no RFID Reader connected")
  local yy = 31
  local function show(res)
    if yy > 43 then return end
    local who = res.badge and ("#" .. res.badge.id .. " " .. res.badge.name) or "card"
    label(x + 2, yy, w - 4, (res.ok and "✓ " or "✕ ") .. who .. (res.player and ("  (held by " .. res.player .. ")") or ""),
      res.ok and C.green or C.red)
    label(x + 4, yy + 1, w - 6, res.why .. (res.door and ("  ·  " .. res.door) or "") .. (res.src and ("  ·  " .. res.src .. " " .. fmtStamp(res.at):sub(7)) or ""))
    yy = yy + 2
  end
  if V.lastRead then show(V.lastRead) end
  for _, r in ipairs(V.rfidRes or {}) do show(r) end
  if not V.lastRead and not (V.rfidRes and #V.rfidRes > 0) then label(x + 2, yy, w - 4, "Nothing read yet.") end
end

---------------------------------------------------------------- events tab
function T.drawEvents()
  panel(2, 4, 158, 41, "EVENTS")
  label(4, 7, 150, "No events yet.", C.text)
  label(4, 9, 150, "Event logging will be added in a later update.")
end

---------------------------------------------------------------- window
local TABNAME = { dash = "Dashboard", turrets = "Turrets", badges = "Badges", events = "Events" }

function T.drawStatus()
  fill(2, 45, W - 2, 1, K.face)
  local msg = V.msg or V.loadErr or "Ready."
  textW(3, 45, 110, msg, V.msgCol == C.red and K.red or K.black, K.face)
  text(114, 45, "│", K.sh, K.face)
  local st = T.stats()
  textW(115, 45, 44, string.format("%d/%d turrets · %d/%d detectors · %d badges", st.turOn, st.turrets, st.detOn, st.dets, st.badges),
    K.black, K.face)
end

drawWindow = function()
  V.reg = {}
  T.discover()
  bevel(1, 1, W, 46, "raised", K.desk, K.face)
  titleBar(2, 2, W - 2, "◈ Lymanos Security - " .. TABNAME[V.tab], true)
  local bx = W - 11
  text(bx, 2, " _ ", K.black, K.face)
  text(bx + 3, 2, " □ ", K.black, K.face)
  text(bx + 7, 2, " X ", K.black, K.face)
  region(V.reg, bx, 2, 3, 1, function() activeApp = nil; drawAll() end)
  region(V.reg, bx + 7, 2, 3, 1, function() V.open = false; activeApp = nil; drawAll() end)
  fill(2, 3, W - 2, 1, C.panel2)
  local tx = 3
  for _, t in ipairs(TABS) do
    local s = "  " .. t[2] .. "  "
    local act = V.tab == t[1]
    text(tx, 3, s, act and C.black or C.text, act and C.accent or C.panel2)
    region(V.reg, tx, 3, unicode.len(s), 1, function() V.tab = t[1]; drawWindow() end)
    tx = tx + unicode.len(s) + 1
  end
  fill(X0, Y0, X1 - X0 + 1, Y1 - Y0 + 1, C.bg)
  if V.tab == "dash" then T.drawDash()
  elseif V.tab == "turrets" then T.drawTurrets()
  elseif V.tab == "badges" then T.drawBadges()
  else T.drawEvents() end
  T.drawStatus()
  V.redraw, V.lastDraw = false, computer.uptime()
end

-- once a second
function T.tick()
  T.doorWatch()
  local vis = visible()
  if vis and (V.tab == "dash" or V.tab == "turrets") then T.poll() end
  if vis and (V.redraw or ((V.tab == "dash" or V.tab == "turrets") and computer.uptime() - V.lastDraw >= 2)) then drawWindow() end
end

-- every loop pass (fast while a turret is turning)
function T.fast()
  if V.job then T.jobTick() end
  local up = computer.uptime()
  for d, t in pairs(V.doorOpen) do
    if up >= t then
      local e = T.closeDoor(d)
      if e then say("Couldn't shut " .. d.name .. ": " .. e .. " (trying again every second)", C.red) end
      V.redraw = true
    end
  end
  if V.linkDoor and up > V.linkUntil then
    V.linkDoor = nil
    say("No swipe within " .. (CONFIG.LINK_SECONDS or 30) .. " seconds - reader not linked.", C.red)
    V.redraw = true
  end
  if V.rescanAt and computer.uptime() >= V.rescanAt then
    V.rescanAt = nil
    if V.scanDet then
      local keep, msg, col = V.det, V.msg, V.msgCol
      V.det = V.scanDet
      T.scan()
      V.det = keep
      V.msg, V.msgCol = (msg or "Fired") .. "  (rescanned: " .. #V.ents .. " left)", col
      V.redraw = true
    end
  end
  if V.redraw and visible() then drawWindow() end
end

return {
  drawWindow = function() drawWindow() end,
  regions = function() return V.reg end,
  isOpen = function() return V.open end,
  open = function() V.open = true; activeApp = "sec" end,
  stats = T.stats, tick = T.tick, fast = T.fast,
  busy = function() return V.job ~= nil or V.rescanAt ~= nil or (V.evScan ~= nil and computer.uptime() < V.evScan.untilT) end,
  load = T.load, save = T.save,
  onEntity = T.onEntity, onSwipe = T.onSwipe, closeAll = T.closeAll,
  onCard = function(inserted) V.cardIn = inserted; V.redraw = true end,
  hw = function() V.redraw = true end,
  scroll = function(x, y, dir)
    if V.tab == "dash" and x >= 108 and y >= 12 and y <= 36 then V.dscroll = max(0, V.dscroll - dir)
    elseif V.tab == "turrets" and x >= 123 and y >= 6 and y <= 18 then V.tscroll = max(0, V.tscroll - dir)
    elseif V.tab == "badges" and x <= 101 and y >= 7 and y <= 40 then V.bscroll = max(0, V.bscroll - dir * 3)
    else return end
    drawWindow()
  end,
}
end)()


------------------------------------------------------------ LOCK SCREEN
-- Start > Lock, or automatically after SETTINGS.lockMins idle minutes.
LOCK = (function()
-- 6x12 bold font, ASCII 32-126, 12 rows of 2 hex digits per glyph (from X11 koi6x13b)
local F1 =
  "000000000000000000000000000c0c0c0c0c0c0c000c000000363636000000000000000000001e1e3f1e3f1e1e0000000000" ..
  "0c1e3c1e0f1e0c000000001b3f1e060c181e3f360000000000183c3c183f361f0000000c0c0c0000000000000000060c0c18" ..
  "181818180c0c0600180c0c06060606060c0c1800000000331e3f1e33000000000000000c0c3f0c0c00000000000000000000" ..
  "00000e0c180000000000003f00000000000000000000000000000c1e0c0000030306060c181830300000000c1e3333333333" ..
  "1e0c0000000c1c3c0c0c0c0c0c3f0000001e333303060c18303f0000003f03060c1e0303331e00000006060e1e16363f0606" ..
  "0000003f30303e3b0303331e0000000e1830303e3b33331e0000003f0306060c0c1818180000001e3333331e3333331e0000" ..
  "001e3333371f0303061c000000000c1e0c00000c1e0c00000000000c1e0c00000e0c18000003060c1830180c060300000000" ..
  "00003f00003f000000000030180c0603060c18300000001e333303060c0c000c0000001e3333373f3f3e301f0000000c1e33" ..
  "33333f3333330000003e1b1b1b1e1b1b1b3e0000001e333030303030331e0000003e1b1b1b1b1b1b1b3e0000003f3030303e" ..
  "3030303f0000003f3030303e303030300000001e333030303733331e000000333333333f333333330000001e0c0c0c0c0c0c" ..
  "0c1e0000000f030303030303331e0000003333363c383c36333300000030303030303030303f00000021333b353131313100" ..
  "000000333b3b3f3f373733330000001e333333333333331e0000003e3333333e303030300000001e3333333333333f1e0300" ..
  "003e3333333e3c3633330000001e3330301e0303331e0000003f0c0c0c0c0c0c0c0c00000033333333333333331e00000033" ..
  "3333331e1e1e0c0c000000333333333f3f3f3f3300000033331e1e0c1e1e333300000033331e1e0c0c0c0c0c0000003f0306" ..
  "060c1818303f00001e1818181818181818181e0000303018180c0606030300001e0606060606060606061e00000c1e330000" ..
  "000000000000000000000000000000003f00180c00000000000000000000000000001e031f33371b000000303030363b3333" ..
  "3b360000000000001e333030331e0000000303031b373333371b0000000000001e333f30301e0000000e1b18183e18181818" ..
  "0000000000001f36361c301e331e00303030363b333333330000000c0c001c0c0c0c0c1e0000000606000e0606060636361c" ..
  "00303030363c383c36330000001c0c0c0c0c0c0c0c1e0000000000003c3635353535000000000000363b3333333300000000" ..
  "00001e333333331e000000000000363b333b36303030000000001b3733371b03030300000000363b30303030000000000000" ..
  "1e331c06331e0000000018183e1818181b0e00000000000033333333371b0000000000003333331e1e0c0000000000003333" ..
  "3f3f3f12000000000000331e0c0c1e33000000000000333333371b03331e000000003f060c18303f00000e1818180c380c18" ..
  "18180e00000c0c0c0c0c0c0c0c0c0000380c0c0c180e180c0c0c3800001a3e240000000000000000"
-- 12x20 bold digits "0123456789:", 20 rows of 3 hex digits per glyph (X11 koi12x24b)
local F2 =
  "0f01f839c30c70e606e07e07e07e07e07e07e07e0760670e30c39c1f80f00700f01f07f00700700700700700700700700700" ..
  "700700700700700703fe0f039c70e607c0700700700e00e01c0380300600c0180303603607ffffff3f073cc1c00e00e00e00" ..
  "c0181f03fc01e00f00700700700700e01c078fc001c01c03c03c07c07c0dc0dc19c19c31c31c61c61cfff01c01c01c01c07f" ..
  "7ff7fe6006006006006007f879c70e60700700700700700700e00e03c7e003c0e0180380700700e00e00ef8f8ee07e07e07e" ..
  "07e07e0770e70e39c0f0ffffffe03c06c0c00c0180180300300700700600e00e00e00e00e00e00e00f039c30c70e70e70e70" ..
  "e38c3d81f01f833e60ee07e07e07e0760670e1f80f039c70e70ee07e07e07e07e0760771f1f700700700e00e01c0180703c0" ..
  "0000000000000000000000f00f00f00000000000000000000000f00f00f0"
local F1W, F1H, F2W, F2H = 6, 12, 12, 20
local F2CH = "0123456789:"
local STYLES = {      -- name, top color, bottom color, accent
  { "Midnight", 0x070B1E, 0x3B1E66, 0xA9B8FF },
  { "Aurora",   0x03161A, 0x0E5A55, 0x7CF5D0 },
  { "Sunset",   0x1E0B33, 0x9A4A3A, 0xFFC98A },
  { "Slate",    0x14171B, 0x46505E, 0xD0D8E2 },
  { "Ember",    0x120606, 0x5A1E0A, 0xFFB07A },
}
local locked, lastKey, lastDay = false, nil, nil
local lastActivity = computer.uptime()

local function style() return STYLES[SETTINGS.lockStyle] or STYLES[1] end
local function grad(py) local s = style(); return lerp(s[2], s[3], max(0, min(1, (py - 1) / 99))) end
local function rowBg(r) return grad(r * 2) end

local function bigText(font, fw, fh, hexw, chars, s, x0, row0, color, gap)
  gap = gap or 0
  local n = #s
  local w = n * (fw + gap) - gap
  if w <= 0 then return end
  local cv = newCanvas(w, fh, 0)
  local g = cv.g
  for py = 1, fh do
    local c = grad(row0 * 2 - 2 + py)
    for x = 1, w do g[(py - 1) * w + x] = c end
  end
  for i = 1, n do
    local ch = s:sub(i, i)
    local idx = chars and chars:find(ch, 1, true) or (ch:byte() - 31)
    if idx and idx >= 1 and idx <= #font / (fh * hexw) then
      local base = (idx - 1) * fh * hexw
      for py = 1, fh do
        local bits = tonumber(font:sub(base + (py - 1) * hexw + 1, base + py * hexw), 16) or 0
        for px = 1, fw do
          if floor(bits / 2 ^ (fw - px)) % 2 == 1 then g[(py - 1) * w + (i - 1) * (fw + gap) + px] = color end
        end
      end
    end
  end
  crender(cv, x0, row0)
end
local function small(s, x, row, color) bigText(F1, F1W, F1H, 2, nil, s, x, row, color, 1) end
local function centerSmall(s, row, color) small(s, floor((W - #s * (F1W + 1) + 1) / 2) + 1, row, color) end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
                 "August", "September", "October", "November", "December" }
local DAYS = { Sun = "Sunday", Mon = "Monday", Tue = "Tuesday", Wed = "Wednesday",
               Thu = "Thursday", Fri = "Friday", Sat = "Saturday" }

local function greeting(e)
  local g = (e.hour >= 5 and e.hour < 12) and "Good morning"
    or (e.hour >= 12 and e.hour < 17) and "Good afternoon" or "Good evening"
  local name = tostring(PLAYER_NAME):gsub("[^\32-\126]", "")
  local room = 22 - #g - 3
  if #name > room then name = name:sub(1, max(1, room)) end
  return g .. ", " .. name .. "."
end

local function drawTime(e)
  local ts, ap
  if SETTINGS.clock24 then ts = string.format("%02d:%02d", e.hour, e.min)
  else local h; h, ap = h12(e); ts = string.format("%d:%02d", h, e.min) end
  local tw = #ts * F2W
  local total = tw + (ap and (3 + 2 * F1W + 1) or 0)
  local x0 = floor((W - total) / 2) + 1
  for r = 6, 17 do bg(rowBg(r)); fg(grad(r * 2 - 1)); gpu.fill(1, r, W, 1, "▀") end
  bigText(F2, F2W, F2H, 3, F2CH, ts, x0, 7, 0xFFFFFF)
  if ap then small(ap, x0 + tw + 3, 7, style()[4]) end
end

local function statusLine(t)
  local parts = {}
  local st = SEC.stats()
  parts[#parts + 1] = st.turOn .. " turret" .. (st.turOn == 1 and "" or "s") .. " connected"
  if st.powered > 0 then parts[#parts + 1] = st.powered .. " powered" end
  parts[#parts + 1] = st.badges .. " badge" .. (st.badges == 1 and "" or "s")
  parts[#parts + 1] = string.format("RAM %dK free", floor(computer.freeMemory() / 1024))
  textW(W - 61, 49, 60, table.concat(parts, "   ·   "), style()[4], rowBg(49), "right")
end

local function unlock()
  locked = false
  lockedFlag = false
  lastActivity = computer.uptime()
  overlay = nil
  nextDialogOrRedraw()
end

local function draw()
  if not (overlay and overlay.lock) then
    if overlay and overlay.reshow then table.insert(dialogQueue, 1, overlay.reshow) end
    overlay = { regions = {}, modal = true, lock = true }
  end
  overlay.regions = {}
  local t = now()
  local e = toEastern(t)
  lastKey, lastDay = e.hour * 60 + e.min, e.day
  local acc = style()[4]
  for r = 1, H do bg(rowBg(r)); fg(grad(r * 2 - 1)); gpu.fill(1, r, W, 1, "▀") end
  text(3, 2, "◆ " .. tostring(SETTINGS.systemName or "Lymanos"), acc, rowBg(2))
  text(W - 12, 2, "■ LOCKED", acc, rowBg(2))
  drawTime(e)
  local date = (DAYS[e.wday] or e.wday) .. ", " .. MONTHS[e.month] .. " " .. e.day
  if #date > 22 then date = (DAYS[e.wday] or e.wday) .. ", " .. MONTHS[e.month]:sub(1, 3) .. " " .. e.day end
  centerSmall(date, 19, acc)
  local cw, ch = 14, 14
  local cv = newCanvas(cw, ch, 0)
  local ax, ar = floor((W - cw) / 2) + 1, 27
  for py = 1, ch do
    for px = 1, cw do
      local dx, dy = px - 7.5, py - 7.5
      cv.g[(py - 1) * cw + px] = (dx * dx + dy * dy <= 42) and lerp(acc, 0x000000, 0.35) or grad(ar * 2 - 2 + py)
    end
  end
  crender(cv, ax, ar)
  local initial = tostring(PLAYER_NAME):sub(1, 1):upper()
  local lc = newCanvas(F1W, F1H, lerp(acc, 0x000000, 0.35))
  local idx = (initial:byte() or 63) - 31
  if idx >= 1 and idx <= 95 then
    for py = 1, F1H do
      local bits = tonumber(F1:sub((idx - 1) * 24 + (py - 1) * 2 + 1, (idx - 1) * 24 + py * 2), 16) or 0
      for px = 1, F1W do if floor(bits / 2 ^ (F1W - px)) % 2 == 1 then lc.g[(py - 1) * F1W + px] = 0xFFFFFF end end
    end
  end
  crender(lc, ax + 4, ar + 1)
  centerSmall(greeting(e), 35, 0xFFFFFF)
  local bw = 24
  local bx = floor((W - bw) / 2) + 1
  for r = 43, 45 do fill(bx, r, bw, 1, lerp(rowBg(r), 0xFFFFFF, r == 44 and 0.22 or 0.12)) end
  textW(bx, 44, bw, "Unlock  ▸", 0xFFFFFF, lerp(rowBg(44), 0xFFFFFF, 0.22), "center")
  region(overlay.regions, bx, 43, bw, 3, unlock)
  text(3, 49, "Press Enter or click Unlock", lerp(acc, rowBg(49), 0.35), rowBg(49))
  statusLine(t)
end

local function lock()
  if locked then return end
  locked = true
  lockedFlag = true
  draw()
end

local function tick(t)
  local e = toEastern(t)
  local key = e.hour * 60 + e.min
  if key ~= lastKey then
    if e.day ~= lastDay or floor(key / 60) ~= floor((lastKey or 0) / 60) then draw()
    else lastKey = key; drawTime(e) end
  end
  statusLine(t)
end

local function preview(x, y, w, h, i)
  local s = STYLES[i] or STYLES[1]
  for r = 0, h - 1 do
    bg(lerp(s[2], s[3], (r * 2 + 1) / (h * 2 - 1))); fg(lerp(s[2], s[3], (r * 2) / (h * 2 - 1)))
    gpu.fill(x, y + r, w, 1, "▀")
  end
  textW(x, y + floor(h / 2), w, "12:00", 0xFFFFFF, lerp(s[2], s[3], 0.5), "center")
end

return {
  lock = lock, unlock = unlock, draw = draw, tick = tick, preview = preview,
  isLocked = function() return locked end,
  key = function(code) if code == 28 or code == 156 or code == 57 then unlock() end end,
  poke = function() lastActivity = computer.uptime() end,
  idle = function() return computer.uptime() - lastActivity end,
  styleCount = #STYLES, styleName = function(i) return (STYLES[i] or STYLES[1])[1] end,
}
end)()

---------------------------------------------------------------- SETTINGS
SET = (function()
local focus, input = nil, ""
local LOCK_MINS = { 0, 5, 10, 15, 30, 60, 120 }
local RADII = { 8, 16, 24, 32, 48, 64 }
local AIMH = { 0.5, 0.8, 1.0, 1.2, 1.5 }
local CONFIRM = { "Never", "At players", "Always" }
local saved = nil       -- "Saved" flash text
local FX = 36           -- field / control column

local function idxOf(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
  return 1
end
local function step(list, v, d) return list[(idxOf(list, v) - 1 + d) % #list + 1] end

local function changed(msg) saveSettings(); saved = msg or "Saved"; drawAll() end

local function setUser(n)
  n = n:gsub("^%s+", ""):gsub("%s+$", "")
  SETTINGS.userName = (n ~= "") and n or nil
  PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or "Security"
  changed("Name saved")
end

local function field(id, x, y, w, value)
  if focus == id then textW(x, y, w, " " .. input .. "_", K.black, 0xFFFFC0)
  else textW(x, y, w, " " .. value, K.navy, K.white) end
  region(regions, x, y, w, 1, function()
    focus, input = id, ""
    drawAll()
  end)
end

local function cycler(x, y, w, value, onStep)
  text(x, y, " ◄ ", K.black, 0xD4D0C8)
  textW(x + 3, y, w, value, K.navy, K.white, "center")
  text(x + 3 + w, y, " ► ", K.black, 0xD4D0C8)
  region(regions, x, y, 3, 1, function() onStep(-1) end)
  region(regions, x + 3 + w, y, 3, 1, function() onStep(1) end)
end

local function label(x, y, s) textW(x, y, FX - 18, s, K.black, K.face) end
local function note(x, y, w, s) textW(x, y, w, s, K.sh, K.face) end
local function yesNo(b) return b ~= false and "On" or "Off" end

local function drawFields()
  local L = 18
  field("user", L + FX - 18, 7, 28, PLAYER_NAME)
  field("system", L + FX - 18, 9, 28, SETTINGS.systemName or "Lymanos Security")
end

local function drawWindow()
  bevel(WX, WY, WW, WH, "raised", K.desk, K.face)
  titleBar(WX + 1, WY + 1, WW - 2, "▣ Settings - " .. tostring(SETTINGS.systemName or "Lymanos Security"), true)
  local bx = WX + WW - 12
  text(bx, WY + 1, " _ ", K.black, K.face)
  text(bx + 3, WY + 1, " □ ", K.black, K.face)
  text(bx + 7, WY + 1, " X ", K.black, K.face)
  region(regions, bx, WY + 1, 3, 1, function() activeApp = nil; drawAll() end)
  region(regions, bx + 7, WY + 1, 3, 1, function() closeSettings() end)
  local L, R = 18, 88
  local LWd, RWd = 66, 66

  -- your name & system
  groupBox(L - 2, 5, LWd + 2, 9, "Name")
  label(L, 7, "Your name:")
  label(L, 9, "System name:")
  drawFields()
  note(L, 11, LWd - 2, "Your name is shown on the lock screen.")
  note(L, 12, LWd - 2, "Click a box, type, press Enter.")

  -- desktop & clock
  groupBox(L - 2, 15, LWd + 2, 8, "Desktop & Clock")
  label(L, 17, "Desktop color:")
  local dc = DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1]
  cycler(L + FX - 18, 17, 14, dc[1], function(d)
    SETTINGS.desk = ((SETTINGS.desk or 1) - 1 + d) % #DESK_COLORS + 1
    K.desk = DESK_COLORS[SETTINGS.desk][2]
    changed()
  end)
  fill(L + FX + 2, 17, 6, 1, dc[2])
  label(L, 19, "Clock:")
  cycler(L + FX - 18, 19, 14, SETTINGS.clock24 and "24-hour" or "12-hour", function()
    SETTINGS.clock24 = not SETTINGS.clock24; changed()
  end)
  note(L, 21, LWd - 2, "Used on the taskbar, lock screen and in Security.")

  -- lock screen
  groupBox(L - 2, 24, LWd + 2, 19, "Lock Screen")
  label(L, 26, "Lock after:")
  local m = SETTINGS.lockMins or 0
  cycler(L + FX - 18, 26, 22, m == 0 and "Never" or (m .. " min idle"), function(d)
    SETTINGS.lockMins = step(LOCK_MINS, m, d); LOCK.poke(); changed()
  end)
  label(L, 28, "Style:")
  cycler(L + FX - 18, 28, 22, LOCK.styleName(SETTINGS.lockStyle), function(d)
    SETTINGS.lockStyle = ((SETTINGS.lockStyle or 1) - 1 + d) % LOCK.styleCount + 1; changed()
  end)
  LOCK.preview(L + FX - 15, 30, 22, 5, SETTINGS.lockStyle)
  note(L, 36, LWd - 2, "Turrets keep whatever state they are in while locked.")
  button(regions, L, 38, 20, "Lock Now", function() LOCK.lock() end)
  button(regions, L + 22, 38, 24, "Reset to defaults", function()
    dialog("Reset Settings", { "Put every setting back to its default?",
      "(Zones, doors, turrets and badges are not touched.)" }, {
      { "Yes", function()
          SETTINGS.userName, SETTINGS.systemName, SETTINGS.lockMins, SETTINGS.lockStyle = nil, "Lymanos Security", 30, 1
          SETTINGS.clock24, SETTINGS.desk = false, 5
          SETTINGS.radius, SETTINGS.aimHeight, SETTINGS.confirmFire, SETTINGS.safeLine = 16, 1.0, 2, true
          SETTINGS.mapLabels, SETTINGS.lockCards, SETTINGS.aimStep = true, true, 2
          K.desk = DESK_COLORS[5][2]
          PLAYER_NAME = CONFIG.PLAYER_NAME or "Security"
          saveSettings(); saved = "Settings reset"
        end },
      { "No" } })
  end)

  -- security
  groupBox(R - 2, 5, RWd + 2, 26, "Security")
  label(R, 7, "Scan radius:")
  cycler(R + FX - 18, 7, 22, (SETTINGS.radius or 16) .. " blocks", function(d)
    SETTINGS.radius = step(RADII, SETTINGS.radius or 16, d); changed()
  end)
  note(R, 8, RWd - 2, "Starting radius on the Turrets tab (bigger = more lag).")
  label(R, 10, "Aim height:")
  cycler(R + FX - 18, 10, 22, string.format("%.1f blocks", SETTINGS.aimHeight or 1), function(d)
    SETTINGS.aimHeight = step(AIMH, SETTINGS.aimHeight or 1, d); changed()
  end)
  note(R, 11, RWd - 2, "How far above a target's feet the turret aims.")
  label(R, 13, "Confirm firing:")
  cycler(R + FX - 18, 13, 22, CONFIRM[SETTINGS.confirmFire or 2] or CONFIRM[2], function(d)
    SETTINGS.confirmFire = ((SETTINGS.confirmFire or 2) - 1 + d) % #CONFIRM + 1; changed()
  end)
  note(R, 14, RWd - 2, "Ask \"are you sure\" before FIRE.")
  label(R, 16, "Line-of-fire check:")
  cycler(R + FX - 18, 16, 22, yesNo(SETTINGS.safeLine), function()
    SETTINGS.safeLine = SETTINGS.safeLine == false; changed()
  end)
  note(R, 17, RWd - 2, "Warn when another player stands near the shot.")
  label(R, 19, "Map labels:")
  cycler(R + FX - 18, 19, 22, yesNo(SETTINGS.mapLabels), function()
    SETTINGS.mapLabels = SETTINGS.mapLabels == false; changed()
  end)
  note(R, 20, RWd - 2, "Names next to doors, turrets and detectors on the map.")
  label(R, 22, "Lock badge cards:")
  cycler(R + FX - 18, 22, 22, yesNo(SETTINGS.lockCards), function()
    SETTINGS.lockCards = SETTINGS.lockCards == false; changed()
  end)
  note(R, 23, RWd - 2, "Locked cards can't be rewritten by anyone's Card Writer.")
  button(regions, R, 26, 24, "Open Security", function() SEC.open(); drawAll() end)

  -- about
  groupBox(R - 2, 32, RWd + 2, 11, "About This Computer")
  local total, free = computer.totalMemory(), computer.freeMemory()
  local st = SEC.stats()
  local rows = {
    { "System:", tostring(SETTINGS.systemName or "Lymanos Security") .. "  (lymsec 1.0)" },
    { "Memory:", string.format("%d K used of %d K", floor((total - free) / 1024), floor(total / 1024)) },
    { "Hardware:", st.turOn .. " turret(s), " .. st.detOn .. " detector(s) connected" },
    { "Data file:", CONFIG.DATA_FILE },
    { "Settings file:", CONFIG.SETTINGS_FILE },
  }
  for i, r in ipairs(rows) do
    label(R, 33 + i, r[1])
    textW(R + FX - 18, 33 + i, RWd - FX + 16, r[2], K.black, K.face)
  end
  note(R, 40, RWd - 2, "Settings save automatically. CONFIG at the top of")
  note(R, 41, RWd - 2, "lymsec.lua holds the advanced options.")

  -- status bar
  local yy = WY + WH - 2
  fill(WX + 1, yy, WW - 2, 1, K.face)
  textW(WX + 2, yy, WW - 4, saved or "Changes are saved automatically.", saved and K.navy or K.black, K.face)
  saved = nil
end

local function key(ch, code)
  if code == 28 or code == 156 then
    local v = input
    local id = focus
    focus, input = nil, ""
    if id == "user" then setUser(v)
    elseif id == "system" then
      v = v:gsub("^%s+", ""):gsub("%s+$", "")
      SETTINGS.systemName = (v ~= "") and v or "Lymanos Security"
      changed("System name saved")
    end
  elseif code == 14 then input = input:sub(1, -2); drawFields()
  elseif ch and ch >= 32 and ch < 127 then
    local c = string.char(ch)
    if c:match("[%w %-_%.']") and #input < 20 then input = input .. c; drawFields() end
  end
end

return {
  drawWindow = drawWindow, key = key, drawFields = drawFields,
  focus = function(v) if v == false then focus, input = nil, "" end return focus ~= nil end,
}
end)()

local settingsOpenFlag = false
openSettings = function() settingsOpenFlag = true; activeApp = "settings" end
closeSettings = function() settingsOpenFlag = false; SET.focus(false); activeApp = nil; drawAll() end
settingsOpen = function() return settingsOpenFlag end

drawAll = function(keepOverlay)
  if LOCK.isLocked() then LOCK.draw(); return end
  local t = now()
  regions = {}
  SYS.resetRegions()
  if not keepOverlay then overlay = nil end
  drawDesktop()
  if activeApp == "sec" then
    SEC.drawWindow()
  elseif activeApp == "sys" then
    SYS.drawWindow()
  elseif activeApp == "settings" then
    SET.drawWindow()
  end
  drawTaskbar(t)
end

------------------------------------------------------------- MAIN LOOP
local oldW, oldH = gpu.getResolution()

local function main()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H then error("Lymanos Security needs a tier 3 GPU and screen (160x50).", 0) end
  gpu.setResolution(W, H)
  math.randomseed(floor(computer.uptime() * 1000) + floor(now()))
  SEC.load()
  pcall(SEC.closeAll)                  -- every linked door starts closed
  drawAll()

  local lastTick = 0
  while running do
    gpu.flush()                        -- show this pass's drawing in one go
    local ev = table.pack(event.pull(SEC.busy() and 0.1 or 0.5))
    local name = ev[1]
    if name == "touch" or name == "drag" or name == "scroll" or name == "key_down" then LOCK.poke() end
    if name == "interrupted" then
      running = false
    elseif name == "key_down" and LOCK.isLocked() then
      LOCK.key(ev[4])
    elseif name == "key_down" and overlay and overlay.key then
      overlay.key(ev[3], ev[4])
    elseif name == "touch" then
      local x, y = ev[3], ev[4]
      if overlay then
        if not hit(overlay.regions, x, y) and not overlay.modal then closeOverlay() end
      elseif hit(taskRegions, x, y) then
        -- taskbar
      elseif activeApp == "settings" then
        local wasFocus = SET.focus()
        SET.focus(false)
        hit(regions, x, y)
        if wasFocus and not SET.focus() and activeApp == "settings" and not overlay then SET.drawFields() end
      elseif activeApp == "sys" then
        if not hit(SYS.regions(), x, y) then hit(regions, x, y) end
      elseif activeApp == "sec" then
        hit(SEC.regions(), x, y)
      else
        hit(regions, x, y)
      end
    elseif name == "scroll" and not overlay and activeApp == "sys" then
      SYS.scroll(ev[3], ev[4], ev[5])
    elseif name == "scroll" and not overlay and activeApp == "sec" then
      SEC.scroll(ev[3], ev[4], ev[5])
    elseif name == "key_down" and activeApp == "settings" and SET.focus() and not overlay then
      SET.key(ev[3], ev[4])
    elseif name == "entityDetect" then
      pcall(SEC.onEntity, ev[2], ev[3], ev[4], ev[5], ev[6], ev[7])
    elseif name == "magData" then
      pcall(SEC.onSwipe, ev[2], ev[3], ev[4], ev[5])
    elseif name == "cardInsert" or name == "cardRemove" then
      SEC.onCard(name == "cardInsert")
    elseif name == "component_added" or name == "component_removed" then
      SEC.hw()
    end

    if running then
      pcall(SEC.fast)
    end
    local up = computer.uptime()
    if running and up - lastTick >= 1 then
      lastTick = up
      local t = now()
      if LOCK.isLocked() then
        LOCK.tick(t)
      elseif not overlay then
        drawTray(t)
      end
      SYS.tick(activeApp == "sys" and not overlay)
      pcall(SEC.tick)
      local mins = SETTINGS.lockMins or 0
      if mins > 0 and not LOCK.isLocked() and LOCK.idle() >= mins * 60 then LOCK.lock() end
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
pcall(SEC.closeAll)                    -- don't leave a door open
gpu.setResolution(oldW, oldH)
rgpu.setBackground(0x000000)
rgpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then
  io.stderr:write(tostring(err) .. "\n")
end
