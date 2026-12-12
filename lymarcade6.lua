--[[
  lymarcade.lua  -  Lymanos Arcade (stripped-down Lymanos for the game room)

  Apps:
    Arcade        the game room. Pick a game and play it full screen.
                  Game 1: 8-Ball Pool - 2 players on the same screen or you
                  vs the CPU (Easy / Medium / Hard), WPA-style rules, ball in
                  hand, called 8, spin and power.
                  Game 2: Pac-Man - the arcade original: same maze, ghost
                  personalities, scatter/chase waves, energizers, fruit, the
                  10,000-point bonus life and the arcade's speed tables.
                  Arrow keys or WASD, P pauses, M for the menu. Top-5 scores.
                  Game 3: Chess - you vs the Lymanos engine (6 levels). The
                  game is lymchess.lua (the same file the chess servers run),
                  loaded only while you play; the engine's thinking goes to
                  every Lymanos Chess thinking server in network range (port
                  4060). Each account keeps a Chess Profile: an estimated
                  rating, wins / losses / draws per level, the last games.
    Accounts      "Register" (top right of the Arcade): an arcade name + the player's
                  Lymanos email. The Arcade emails a 6-digit code to confirm it
                  (Settings > Arcade can turn that off). Each account keeps its
                  tickets, pool wins / losses (vs people and each CPU level) and
                  Pac-Man best. Tickets: beat the pool CPU - Easy 10, Medium 500,
                  Hard 5,000 (Settings > Arcade). Pick accounts under PLAYERS.
    Email         the Lymanos Email app (lymemail.lua, copied from a Lymanos to
                  /home/lymemail.lua). This computer is arcade@lymanos.com.
                  Needs a network card (wireless tier 2) for email and codes.
    My Computer   storage, memory, power and hardware details
    Settings      your name, system name, lock screen, desktop color,
                  player names, pool options and opponent (2nd player / CPU),
                  lock screen styles incl. three full-screen pool tables.
                  Saved to /home/lymarcade_settings.dat

  8-Ball Pool controls:
    Aim           click or drag anywhere on the table (the cue points at the mouse)
    Fine aim      the  < >  buttons, Left / Right arrow keys (Shift = 2 deg,
                  Ctrl = 0.05 deg steps) or the mouse wheel
    Power         click / drag the power bar, or Up / Down
    Spin          click a spot on the cue ball face (top = follow, bottom = draw,
                  sides = english off the cushions)
    Shoot         the SHOOT button, Space or Enter
    Ball in hand  drag the cue ball (the ring around it shows you may move it)
    Call the 8    click the pocket (only when you are on the 8)
    Guide         G toggles the aim guide (Full / Short / Off)
    Menu          M (resume, restart rack, options, rules, quit) - not Esc,
                  which closes the screen in Minecraft

  Vs CPU: you are player 1. The CPU finds every makeable pot (ghost-ball
  geometry, clear paths, the ball's line into the pocket checked against the
  jaws), tries the best few in a silent copy of the physics, scores what goes
  in / fouls / the leave, and misses a little by level. It thinks for about a
  second, then turns the cue, sets power and spin, and shoots. M pauses.

  The game runs only while it is open. It uses the screen in "precise" mode
  (sub-cell mouse aiming) and borrows the GPU's 16 palette colors for the cloth,
  wood and ball shading; both are put back when you leave the game.

  Files written on this computer:
    /home/lymarcade_settings.dat   Settings app + pool options
    /home/lymarcade_stats.dat      racks played and wins per player name
    /home/lymarcade_storage.dat    My Computer > Storage Report growth log

  Chess also needs /home/lymchess.lua. Saved chess games: /home/lymarcade_chess_<player>.dat

  Needs: tier 3 GPU + tier 3 screen (160x50), mouse + keyboard. A network card
  (wireless tier 2) for Email and sign-up codes; the games work without one. Exit: Start > Shut Down or Ctrl+C.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  PLAYER_NAME = nil,           -- default name; normally set in the Settings app
  SETTINGS_FILE = "/home/lymarcade_settings.dat",
  STATS_FILE = "/home/lymarcade_stats.dat",
  ACCOUNTS_FILE = "/home/lymarcade_accounts.dat",   -- arcade accounts: tickets, wins, high scores
  -- Email (the same mail system as Lymanos; the window is lymemail.lua, loaded only while open)
  EMAIL_FILE = "/home/lymemail.lua",
  MAIL_USER = "arcade",            -- this computer's address: arcade@lymanos.com
  MAIL_NAME = "Lymanos Arcade",    -- the name people see on its emails
  MAIL_PORT = 4048,                -- the same on every Lymanos
  MAIL_DOMAIN = "lymanos.com",
  MAIL_DIR = "/home/mail",
  MAIL_BOOK = "/home/lymarcade_maildir.dat",
  MAIL_HELLO = 60,                 -- seconds between "I'm here" announcements
  MAIL_MAX_KB = 16,
  MAIL_ATTACH_KB = 64,
  CODE_HOURS = 24,                 -- how long a sign-up code stays good
  -- Chess: the game is lymchess.lua, loaded only while you play
  CHESS_FILE = "/home/lymchess.lua",
  CHESS_PORT = 4060,               -- the chess thinking servers' port (the same in lymchess.lua)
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
-- the real GPU. The screen never shows a half-drawn frame - no flicker - and
-- redrawing a whole window only costs the cells that actually changed.
-- (~0.5 MB: two copies of the 160x50 screen.)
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
  -- one cell with explicit colors (the games draw thousands of these a frame:
  -- no pattern matching, no color state)
  function gpu.cell(x, y, ch, f, b)
    if x < 1 or x > SW or y < 1 or y > SH then return end
    local idx = (y - 1) * SW + x
    wc[idx], wk[idx] = ch, f * P + b
    if not lo[y] or x < lo[y] then lo[y] = x end
    if not hi[y] or x > hi[y] then hi[y] = x end
  end
  -- forget what is on the screen (after the palette changed): the next flush
  -- sends every cell again
  function gpu.invalidate()
    hc, hk = {}, {}
    for y = 1, SH do lo[y], hi[y] = 1, SW end
    rf, rb = nil, nil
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
  -- move a block of the screen (scrolling): the real GPU moves it in one call,
  -- and both copies of the screen move with it, so only new rows cost anything
  function gpu.copy(x, y, w, h, tx, ty)
    gpu.flush()                                -- the screen shows exactly what's wanted
    local ok = rgpu.copy(x, y, w, h, tx, ty)
    local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(1, y), min(SH, y + h - 1)
    if x1 > x2 or y1 > y2 then return ok end
    local ys, ye, sy = y1, y2, 1
    if ty > 0 then ys, ye, sy = y2, y1, -1 end
    local xs, xe, sx = x1, x2, 1
    if tx > 0 then xs, xe, sx = x2, x1, -1 end
    for yy = ys, ye, sy do
      local dy = yy + ty
      if dy >= 1 and dy <= SH then
        local sb, db = (yy - 1) * SW, (dy - 1) * SW
        for xx = xs, xe, sx do
          local dx = xx + tx
          if dx >= 1 and dx <= SW then
            local a, b = sb + xx, db + dx
            wc[b], wk[b], hc[b], hk[b] = wc[a], wk[a], hc[a], hk[a]
          end
        end
      end
    end
    return ok
  end
  function gpu.setResolution(w, h)
    local ok = rgpu.setResolution(w, h)
    SW, SH = w, h
    wc, wk, hc, hk, lo, hi, rf, rb = {}, {}, {}, {}, {}, {}, nil, nil
    return ok
  end
  -- send what changed: runs of cells with the same colors become one gpu.set
  -- changed runs are collected first, then sent grouped by color: the GPU's
  -- setBackground / setForeground calls cost more than set, so each color
  -- pair is set once per flush instead of once per run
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
-- Values changed in the Settings app. They override CONFIG and are saved
-- as a small text table. nil = use the CONFIG default.
local SETTINGS = {
  userName = nil,       -- your name (shown on the lock screen)
  systemName = "Lymanos Arcade",
  lockMins = 30,        -- auto-lock after this many idle minutes (0 = never; never while a game is open)
  lockStyle = 1,        -- lock screen color theme
  clock24 = false,      -- 24-hour clock on the taskbar and lock screen
  desk = 4,             -- desktop color
  p1 = nil,             -- the two players in the game room: an account's email, nil = guest
  p2 = nil,
  tixEasy = 10,         -- tickets for beating the pool CPU, per level
  tixMedium = 500,
  tixHard = 5000,
  confirmEmail = true,  -- new accounts must type a code the Arcade emails them
  poolGuide = 1,        -- aim guide: 1 full, 2 short, 3 off
  poolCloth = 1,        -- cloth color (see CLOTHS in the pool game)
  poolBreak = 1,        -- next rack: 1 alternate the break, 2 winner breaks
  poolMode = 1,         -- 1 two players on this screen, 2 you vs the CPU
  poolCPU = 2,          -- CPU level: 1 Easy, 2 Medium, 3 Hard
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
  desk   = (DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1])[2],   -- desktop color (Settings)
  face   = 0xC0C0C0,   -- window / button gray
  hi     = 0xFFFFFF,   -- bevel highlight
  sh     = 0x808080,   -- bevel shadow
  black  = 0x000000,
  white  = 0xFFFFFF,
  navy   = 0x000080,
  title2 = 0x1084D0,   -- title gradient end
  track  = 0xE0E0E0,   -- scrollbar track
  grid   = 0xC8C8C8,
  green  = 0x008000,
  red    = 0xC00000,
}
local PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or "Player"

----------------------------------------------------------------- WIRELESS
-- needed for Email (and so for confirming accounts); everything else works without
local wlan
for addr in component.list("modem") do
  local m = component.proxy(addr)
  if m.isWireless() then wlan = m; break end
end
if not wlan then
  local a = component.list("modem")()
  if a then wlan = component.proxy(a) end
end
if wlan then pcall(wlan.open, CONFIG.MAIL_PORT) end

local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end
local function writeFile(path, s)
  local f = io.open(path, "w")
  if not f then return false end
  f:write(s)
  f:close()
  return true
end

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
  if not t then return "--" end
  if not clockOK then return "uptime " .. fmtDur(t) end
  local e = toEastern(t)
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
  local len = unicode.len(s)
  if len > w then return unicode.sub(s, 1, w) end
  if align == "right" then return string.rep(" ", w - len) .. s end
  if align == "center" then
    local l = floor((w - len) / 2)
    return string.rep(" ", l) .. s .. string.rep(" ", w - len - l)
  end
  return s .. string.rep(" ", w - len)
end

local function textW(x, y, w, s, f, b, align) text(x, y, fit(s, w, align), f, b) end

local function lerp(c1, c2, f)
  local function ch(c, sh) return floor(c / sh) % 256 end
  local r = floor(ch(c1, 65536) + (ch(c2, 65536) - ch(c1, 65536)) * f)
  local g = floor(ch(c1, 256) + (ch(c2, 256) - ch(c1, 256)) * f)
  local b = floor(ch(c1, 1) + (ch(c2, 1) - ch(c1, 1)) * f)
  return r * 65536 + g * 256 + b
end

-- 3D bevel box. kind = "raised" | "sunken"; edge = color behind the
-- border characters; inner = fill color inside.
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
local overlay = nil           -- open menu or dialog: { regions = {...}, modal = bool }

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

-- All drawings share ONE reusable buffer (a flat list of colors) instead of
-- building new tables on every redraw, which made lots of garbage.
-- Only one canvas is ever in use at a time: draw it, crender it, done.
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
    local ti = (r * 2 - 2) * w                         -- offset of the top pixel row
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

------------------------------------------------------------ PIXEL FONTS
-- 6x12 bold font, ASCII 32-126, 12 rows of 2 hex digits per glyph (from X11 koi6x13b)
-- 12x20 bold digits "0123456789:", 20 rows of 3 hex digits per glyph (X11 koi12x24b)
local FONT = {
F1 =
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
  "18180e00000c0c0c0c0c0c0c0c0c0000380c0c0c180e180c0c0c3800001a3e240000000000000000",
F2 =
  "0f01f839c30c70e606e07e07e07e07e07e07e07e0760670e30c39c1f80f00700f01f07f00700700700700700700700700700" ..
  "700700700700700703fe0f039c70e607c0700700700e00e01c0380300600c0180303603607ffffff3f073cc1c00e00e00e00" ..
  "c0181f03fc01e00f00700700700700e01c078fc001c01c03c03c07c07c0dc0dc19c19c31c31c61c61cfff01c01c01c01c07f" ..
  "7ff7fe6006006006006007f879c70e60700700700700700700e00e03c7e003c0e0180380700700e00e00ef8f8ee07e07e07e" ..
  "07e07e0770e70e39c0f0ffffffe03c06c0c00c0180180300300700700600e00e00e00e00e00e00e00f039c30c70e70e70e70" ..
  "e38c3d81f01f833e60ee07e07e07e0760670e1f80f039c70e70ee07e07e07e07e0760771f1f700700700e00e01c0180703c0" ..
  "0000000000000000000000f00f00f00000000000000000000000f00f00f0",
}
local FONTS = { { "F1", 6, 12, 2, nil }, { "F2", 12, 20, 3, "0123456789:" } }

function FONT.width(kind, s, gap)
  local f = FONTS[kind]
  gap = gap or 0
  return #s * (f[2] + gap) - gap
end

-- s in font `kind` (1 = 6x12 text, 2 = 12x20 digits) at screen column x0,
-- screen row row0. bgFn(pixelRow) gives the background behind each pixel row.
-- shadow = color of a 1-pixel drop shadow (or nil).
function FONT.draw(kind, s, x0, row0, color, bgFn, gap, shadow)
  local f = FONTS[kind]
  local font, fw, fh, hexw, chars = FONT[f[1]], f[2], f[3], f[4], f[5]
  gap = gap or 0
  local w = FONT.width(kind, s, gap) + (shadow and 1 or 0)
  if w <= 0 then return end
  local h = fh + (shadow and 1 or 0)
  h = h + h % 2
  local cv = newCanvas(w, h, 0)
  local g = cv.g
  for py = 1, h do
    local c = bgFn(row0 * 2 - 2 + py)
    for x = 1, w do g[(py - 1) * w + x] = c end
  end
  local glyphs = #font / (fh * hexw)
  for pass = shadow and 1 or 2, 2 do
    local o = pass == 1 and 1 or 0
    local col = pass == 1 and shadow or color
    for i = 1, #s do
      local ch = s:sub(i, i)
      local idx = chars and chars:find(ch, 1, true) or (ch:byte() - 31)
      if idx and idx >= 1 and idx <= glyphs then
        local base = (idx - 1) * fh * hexw
        for py = 1, fh do
          local bits = tonumber(font:sub(base + (py - 1) * hexw + 1, base + py * hexw), 16) or 0
          for px = 1, fw do
            if floor(bits / 2 ^ (fw - px)) % 2 == 1 then g[(py - 1 + o) * w + (i - 1) * (fw + gap) + px + o] = col end
          end
        end
      end
    end
  end
  crender(cv, x0, row0)
end

------------------------------------------------------------------ STATE
local running = true
local activeApp = "arcade"    -- window in front: "arcade" | "sys" | "settings" | nil (desktop)
local lockedFlag = false      -- lock screen up (set by LOCK)

-- Window geometry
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
local LOCK, SET, ARC, POOL, PAC, CHESS                   -- lock screen, Settings, Arcade, 8-Ball Pool, Pac-Man, Chess (below)
local MAIL, EMAIL, ACCT                                  -- email delivery, Email window, arcade accounts (below)

-- unread count on the Email icon (left of every window, so it can be redrawn alone)
local function mailBadge()
  fill(8, 20, 6, 1, K.desk)
  local unread = MAIL and MAIL.unread() or 0
  if unread > 0 then
    local s = " " .. (unread > 99 and "99+" or tostring(unread)) .. " "
    text(14 - #s, 20, s, K.white, 0xCC2400)
  end
end

local function drawDesktop()
  fill(1, 1, W, 46, K.desk)
  drawIcon(3, 2, "pc", "My Computer")
  region(regions, 1, 2, 12, 5, function() openSysApp(); drawAll() end)
  -- Arcade icon: a joystick with two buttons
  text(4, 8, "  ●     ", 0xFF3B3B, K.desk)
  text(4, 9, "  ┃  ", 0xD8D8D8, K.desk)
  text(8, 9, "●", 0x22D3FF, K.desk)
  text(10, 9, "●", 0xFFC83D, K.desk)
  text(4, 10, "▐██████▌", 0x3A2A5A, K.desk)
  text(5, 10, "▀▀▀▀▀▀", 0xFF3EDB, 0x3A2A5A)
  textW(1, 11, 12, "Arcade", K.white, K.desk, "center")
  region(regions, 1, 8, 12, 4, function() ARC.open(); drawAll() end)
  -- Settings icon: a little control panel with sliders
  fill(4, 14, 8, 3, K.face)
  text(4, 14, "─●──────", K.navy, K.face)
  text(4, 15, "────●───", K.navy, K.face)
  text(4, 16, "──────●─", K.navy, K.face)
  textW(1, 17, 12, "Settings", K.white, K.desk, "center")
  region(regions, 1, 14, 12, 4, function() openSettings(); drawAll() end)
  -- Email icon: an envelope, with the number of unread emails
  text(4, 21, "▀▄    ▄▀", 0xCC2400, K.white)
  text(4, 22, "  ▀▄▄▀  ", 0xCC2400, K.white)
  text(4, 23, "        ", 0xCC2400, K.white)
  mailBadge()
  textW(1, 24, 12, "Email", K.white, K.desk, "center")
  region(regions, 1, 20, 12, 5, function() EMAIL.open(); drawAll() end)
  drawIcon(3, 43, "bin", "Recycle Bin")
end

----------------------------------------------------------------- TASKBAR
local function drawTray(t)
  bevel(144, 48, 16, 3, "sunken", K.face, K.face)
  text(146, 49, "◆", 0xFF3EDB, K.face)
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
  if ARC.isOpen() then list[#list + 1] = { " ◆ Arcade", "arcade" } end
  if EMAIL and EMAIL.isOpen() then
    local u = MAIL.unread()
    list[#list + 1] = { " @ Email" .. (u > 0 and (" (" .. u .. ")") or ""), "email" }
  end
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
  drawAll(true)       -- redraw underneath, then the menu on top
  bevel(x, y, w + banner, h, "raised", K.face, K.face)
  if banner > 0 then
    -- vertical gradient banner like the classic Start menu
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
  local bw = 12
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

local function about()
  local st = ARC.stats()
  dialog("About " .. tostring(SETTINGS.systemName or "Lymanos Arcade"), {
    "Lymanos Arcade  -  lymarcade (Lymanos Arcade 1.0)",
    "The game room: games run full screen, only while they are open.",
    "Games: 8-Ball Pool, Pac-Man and Chess.",
    "",
    commas(st.racks) .. " pool rack(s) played on this computer.",
  }, { { "OK" } })
end

local function confirmExit()
  dialog("Shut Down", { "Are you sure you want to close Lymanos Arcade?" },
    { { "Yes", function() running = false end }, { "No" } })
end

openStartMenu = function()
  popupMenu(1, 47, {
    { "Arcade", function() ARC.open() end },
    { "Email", function() EMAIL.open() end },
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
-- Own function = own local-variable budget.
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
  bg(K.sh); fg(K.white)
  fill(x, y, w, 1, BAR_BG)
  if n > 0 then fill(x, y, n, 1, col or BAR_FG) end
end

local function safe(fn, ...)
  local ok, a, b, c = pcall(fn, ...)
  if ok then return a, b, c end
end

-- data -------------------------------------------------------------------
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

-- extra live readings for well-known component types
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
    local scr = safe(p.getScreen); add("Bound screen", scr and scr:sub(1, 8))
  elseif c.type == "screen" then
    add("Powered on", safe(p.isOn))
    local aw, ah = safe(p.getAspectRatio); if aw then add("Size (blocks)", aw .. " x " .. ah) end
    local kb = safe(p.getKeyboards); add("Keyboards", kb and #kb)
    add("Precise mouse", safe(p.isPrecise))
  elseif c.type == "modem" then
    add("Wireless", safe(p.isWireless))
    if safe(p.isWireless) then add("Signal strength", safe(p.getStrength)) end
    add("Max packet size", safe(p.maxPacketSize))
  elseif c.type == "internet" then
    add("HTTP enabled", safe(p.isHttpEnabled)); add("TCP enabled", safe(p.isTcpEnabled))
  elseif c.type == "filesystem" then
    add("Label", safe(p.getLabel) or "(none)")
    add("Used", human(safe(p.spaceUsed))); add("Capacity", human(safe(p.spaceTotal)))
    add("Read-only", safe(p.isReadOnly))
  elseif c.type == "eeprom" then
    add("Label", safe(p.getLabel)); add("Code size", human(safe(p.getSize)))
    add("Data size", human(safe(p.getDataSize)))
  elseif c.type == "redstone" then
    local outs = {}
    for sd = 0, 5 do outs[#outs + 1] = SIDES[sd] .. "=" .. tostring(safe(p.getOutput, sd) or "?") end
    add("Outputs", table.concat(outs, " "))
  elseif c.type == "computer" then
    add("Running", safe(p.isRunning))
  end
  local methods = safe(component.methods, c.address)
  if methods then
    local n = 0
    for _ in pairs(methods) do n = n + 1 end
    add("API methods", n)
  end
  return out
end

-- sampling (called once per second from the main loop) -------------------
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

-- tabs ---------------------------------------------------------------------
local TABS = { { "storage", "Storage" }, { "report", "Storage Report" }, { "memory", "Memory & Power" }, { "components", "Components" } }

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
  for _, t in ipairs(TABS) do      -- open the border under the active tab
    if tab == t[1] and t.x then text(t.x + 1, PY0, string.rep(" ", t.w - 2), K.black, K.face) end
  end
end

-- Storage tab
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

-- Storage Report tab: what Lymanos keeps on disk, how fast it grows, when the
-- drive would be full. Same layout as the archive server's Storage Report.
local SREP = { rp = nil, hist = nil, at = 0 }
local GROW_FILE = "/home/lymarcade_storage.dat"   -- one line per day: day number, bytes in /home
-- every data file Lymanos writes, and how much of it is kept
local KINDS = {
  { "Arcade", "racks played + wins", "^lymarcade_stats%.dat$", "one line per player name" },
  { "System", "settings", "^lymarcade_settings%.dat$", "fixed size" },
  { "", "this report's growth log", "^lymarcade_storage%.dat$", "60 days" },
  { "Programs", "Lua programs", "%.lua$", "until you delete them" },
}
local function homeBytes()
  local tot = 0
  local ok, iter = pcall(filesystem.list, "/home")
  if ok and iter then
    for name in iter do
      local p = "/home/" .. name
      if not filesystem.isDirectory(p) then tot = tot + (filesystem.size(p) or 0) end
    end
  end
  return tot
end
local function readGrow()
  if SREP.hist then return SREP.hist end
  SREP.hist = {}
  local f = io.open(GROW_FILE, "r")
  if f then
    for line in f:lines() do
      local d, b = line:match("^(%d+)%s+(%d+)")
      if d then SREP.hist[#SREP.hist + 1] = { tonumber(d), tonumber(b) } end
    end
    f:close()
  end
  return SREP.hist
end
-- every 10 minutes: today's size of /home (one line per day, the last 60 days)
function SREP.grow()
  local up = computer.uptime()
  if up - SREP.at < 600 and SREP.at > 0 then return end
  SREP.at = up
  local t = now()
  if t < 1e9 then return end
  local e = toEastern(t)
  local day = daysFromCivil(e.year, e.month, e.day)
  local h = readGrow()
  local b = homeBytes()
  if h[#h] and h[#h][1] == day then h[#h][2] = b else h[#h + 1] = { day, b } end
  while #h > 60 do table.remove(h, 1) end
  local f = io.open(GROW_FILE, "w")
  if f then
    for _, r in ipairs(h) do f:write(r[1], " ", r[2], "\n") end
    f:close()
  end
end
local function countLines(path, size)
  if size > 400000 then return nil end          -- too big to read for a count
  local f = io.open(path, "r")
  if not f then return nil end
  local n = 0
  while true do
    local chunk = f:read(8192)
    if not chunk then break end
    local _, c = chunk:gsub("\n", "")
    n = n + c
  end
  f:close()
  return n
end
-- everything the report shows
function SREP.compute()
  SREP.grow()
  local rows = {}
  local files = {}
  local ok, iter = pcall(filesystem.list, "/home")
  if ok and iter then
    for name in iter do
      local p = "/home/" .. name
      if not filesystem.isDirectory(p) then
        files[#files + 1] = { name = name, size = filesystem.size(p) or 0, time = (filesystem.lastModified(p) or 0) / 1000, path = p }
      end
    end
  end
  local used = {}
  local total, biggest = 0, nil
  for _, k in ipairs(KINDS) do
    local r = { folder = k[1], label = k[2], kept = k[4], files = 0, bytes = 0, lines = 0, exact = true }
    for i, f in ipairs(files) do
      if not used[i] and f.name:match(k[3]) then
        used[i] = true
        r.files, r.bytes = r.files + 1, r.bytes + f.size
        local n = countLines(f.path, f.size)
        if n then r.lines = r.lines + n else r.exact = false end
        if f.time > 1e9 and (not r.newest or f.time > r.newest) then r.newest = f.time end
        if f.time > 1e9 and (not r.oldest or f.time < r.oldest) then r.oldest = f.time end
      end
    end
    rows[#rows + 1] = r
  end
  local other = { folder = "Other", label = "anything else in /home", kept = "--", files = 0, bytes = 0, lines = 0, exact = true }
  for i, f in ipairs(files) do
    total = total + f.size
    if not biggest or f.size > biggest.size then biggest = f end
    if not used[i] then
      other.files, other.bytes = other.files + 1, other.bytes + f.size
      if f.time > 1e9 and (not other.newest or f.time > other.newest) then other.newest = f.time end
      if f.time > 1e9 and (not other.oldest or f.time < other.oldest) then other.oldest = f.time end
      other.exact = false
    end
  end
  if other.files > 0 then rows[#rows + 1] = other end
  -- growth per day from the daily log
  local h = readGrow()
  local perDay, span
  if #h >= 2 then
    local a, b = h[1], h[#h]
    span = b[1] - a[1]
    if span >= 1 then perDay = (b[2] - a[2]) / span end
  end
  -- the drive /home lives on
  local hp = filesystem.get and select(1, pcall(filesystem.get, "/home")) and filesystem.get("/home")
  local hfree, htotal
  if hp then
    local okT, tt = pcall(hp.spaceTotal)
    local okU, uu = pcall(hp.spaceUsed)
    if okT and okU and tt and tt ~= math.huge then htotal, hfree = tt, tt - uu end
  end
  SREP.rp = { at = now(), rows = rows, total = total, biggest = biggest, perDay = perDay, span = span,
              days = #h, hfree = hfree, htotal = htotal }
end

-- dark report panels (same look as the archive's File Explorer)
local RG = { bg = 0x0B0B0B, panel = 0x161616, dark = 0x000000, text = 0xE6E6E6, dim = 0x8C8C8C, accent = 0x00C8FF,
             good = 0x3FE06A, warn = 0xFFB000, bad = 0xFF4D4D, grid = 0x333333, track = 0x2A2A2A, nb = 0xB07CFF }
local function rpanel(x, y, w, h, title, color, right)
  fill(x, y, w, h, RG.panel)
  fill(x, y, w, 1, color)
  text(x, y, " " .. title .. " ", RG.dark, color)
  if right then textW(x + w - unicode.len(right) - 1, y, unicode.len(right), right, RG.dark, color) end
end
local function rsegs(x, y, w, list)
  textW(x, y, w, "", RG.text, RG.panel)
  local cx = x
  for _, s in ipairs(list) do
    local room = x + w - cx
    if room <= 0 then break end
    local str = s[1]
    if unicode.len(str) > room then str = unicode.sub(str, 1, room) end
    text(cx, y, str, s[2], RG.panel)
    cx = cx + unicode.len(str)
  end
end
local function rbar(x, y, w, frac, col)
  local n = max(0, min(w, floor(w * frac + 0.5)))
  text(x, y, string.rep("█", n), col, RG.track)
  if w - n > 0 then text(x + n, y, string.rep("░", w - n), RG.grid, RG.track) end
end
local function dateOnly(t)
  local e = toEastern(t)
  return string.format("%02d/%02d/%04d", e.month, e.day, e.year)
end

function SREP.draw(full)
  if full or not SREP.rp then SREP.compute() end
  local rp = SREP.rp
  local X, W = PX0 + 1, PW - 2
  local Y, YB = PY0 + 1, PY0 + PH - 2
  fill(X, Y, W, YB - Y + 1, RG.bg)
  fill(X, Y, W, 1, 0x0E2A38)
  text(X + 1, Y, "≡ STORAGE REPORT", RG.accent, 0x0E2A38)
  textW(X + W - 41, Y, 40, "computed " .. fmtStamp(rp.at) .. "   ", RG.dim, 0x0E2A38, "right")
  -- drives
  local list = drives()
  local nd = min(#list, 5)
  local dh = nd + 3
  rpanel(X, Y + 1, W, dh, "DRIVES", RG.accent, #list .. " drive(s) ")
  for i, d in ipairs(list) do
    if i > 5 then break end
    local y = Y + 2 + i
    local total = d.total and d.total ~= math.huge and d.total or nil
    local frac = total and total > 0 and d.used / total or 0
    textW(X + 2, y, 14, table.concat(d.paths, " "), RG.text, RG.panel)
    rbar(X + 17, y, 50, frac, frac > 0.9 and RG.bad or (frac > 0.75 and RG.warn or RG.good))
    textW(X + 69, y, W - 71, total and string.format("%s used of %s   (%s free, %d%% full)%s", human(d.used), human(total),
      human(total - d.used), floor(frac * 100 + 0.5), d.kind == "RAM disk (tmpfs)" and "  RAM disk" or "") or (human(d.used) .. " used"),
      RG.text, RG.panel)
  end
  -- what is stored
  local ty = Y + 1 + dh + 1
  local rows = rp.rows
  local th = #rows + 4
  rpanel(X, ty, W, th, "WHAT IS STORED", RG.nb, "everything Lymanos keeps in /home ")
  local cols = { { "DATA", 10 }, { "DETAIL", 30 }, { "FILES", 5 }, { "LINES", 8 }, { "OLDEST", 10 }, { "NEWEST", 10 }, { "SIZE", 10 }, { "KEPT", 37 } }
  local function rowCells(y, cells, colr)
    local cx = X + 2
    for i, c in ipairs(cols) do
      textW(cx, y, c[2], cells[i], colr and colr(i) or RG.dim, RG.panel, (i >= 3 and i <= 4 or i == 7) and "right" or nil)
      cx = cx + c[2] + 1
    end
  end
  local head = {}
  for i, c in ipairs(cols) do head[i] = c[1] end
  rowCells(ty + 1, head)
  for r, row in ipairs(rows) do
    rowCells(ty + 1 + r, { row.folder, row.label, tostring(row.files), row.files > 0 and ((row.exact and "" or "~") .. commas(row.lines)) or "--",
      row.oldest and dateOnly(row.oldest) or "--", row.newest and dateOnly(row.newest) or "--",
      row.files > 0 and human(row.bytes) or "--", row.kept },
      function(i) return i == 1 and RG.accent or (i == 4 and RG.nb or (row.files > 0 and RG.text or RG.dim)) end)
  end
  rsegs(X + 2, ty + 2 + #rows, W - 4, { { "OLDEST / NEWEST = when the oldest and newest of those files were last written.   ", RG.dim },
    { "~ = some files not counted", RG.dim } })
  -- will it fill up?
  local fy = ty + th + 1
  local fh = YB - fy + 1
  rpanel(X, fy, W, fh, "WILL IT FILL UP?", RG.good)
  local L = {}
  L[#L + 1] = { { "Lymanos data in /home:  ", RG.dim }, { human(rp.total), RG.text },
    { rp.biggest and ("   (biggest file: " .. rp.biggest.name .. ", " .. human(rp.biggest.size) .. ")") or "", RG.dim } }
  if rp.perDay then
    L[#L + 1] = { { "Growth per day:  ", RG.dim }, { (rp.perDay >= 0 and "+" or "") .. human(math.abs(rp.perDay)) .. (rp.perDay < 0 and " smaller" or ""), RG.text },
      { "   measured over the last " .. rp.span .. " day(s)", RG.dim } }
  else
    L[#L + 1] = { { "Not enough data yet to measure the daily growth - Lymanos logs the size once a day; check back tomorrow.", RG.dim } }
  end
  if rp.hfree then
    local seg = { { "Free on the drive with /home:  ", RG.dim }, { human(rp.hfree), rp.hfree < 102400 and RG.bad or RG.text },
                  { "  of " .. human(rp.htotal), RG.dim } }
    if rp.perDay and rp.perDay > 1 then
      local days = rp.hfree / rp.perDay
      seg[#seg + 1] = { "   → full in about ", RG.dim }
      seg[#seg + 1] = { commas(floor(days + 0.5)) .. " days", days < 30 and RG.warn or RG.good }
      seg[#seg + 1] = { " (" .. dateOnly(now() + days * 86400) .. ")", RG.dim }
    elseif rp.perDay then
      seg[#seg + 1] = { "   → not growing: it won't fill up", RG.good }
    end
    L[#L + 1] = seg
  end
  L[#L + 1] = { { "The Arcade only keeps settings and a small win table, so /home barely grows.", RG.text } }
  L[#L + 1] = { { "Only new player names and programs you add make /home bigger.", RG.dim } }
  L[#L + 1] = { { "Keep at least 100 KB free: if the drive fills up, saves fail and the newest changes are lost.", RG.dim } }
  for i, segs in ipairs(L) do
    if i > fh - 1 then break end
    rsegs(X + 2, fy + i, W - 4, segs)
  end
end

-- Memory & Power tab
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
  textW(x + 2, y + 17, PW - 8, "Stored energy over the last 2 minutes (a falling line means the power supply can't keep up):", K.sh, K.face)
  history(x + 2, y + 18, PW - 8, 8, powHist, K.green)

  local up = computer.uptime()
  textW(x + 2, y + 29, 66, "Uptime: " .. fmtDurLong(up) .. "    Architecture: " ..
    tostring((computer.getArchitecture and safe(computer.getArchitecture)) or "?"), K.black, K.face)
  textW(x + 70, y + 29, PW - 76, "OS: " .. tostring(_OSVERSION or "OpenOS"), K.black, K.face)
  textW(x + 2, y + 30, 66, "Computer address: " .. tostring(computer.address()), K.black, K.face)
  textW(x + 70, y + 30, PW - 76, "Components connected: " .. #compList, K.black, K.face)
  textW(x + 2, y + 31, PW - 8, "This program (Lymanos) is using about " ..
    human(total - free) .. " of RAM including OpenOS. A pool game adds about 200 KB while it is open.", K.sh, K.face)
end

-- Components tab
local CCOLS = { { "Type", 13 }, { "Address", 9 }, { "Description", 26 }, { "Product", 30 }, { "Vendor", 24 }, { "Capacity / Speed", 22 } }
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
  local rows = {
    { "Type", c.type }, { "Address", c.address },
  }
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
  elseif tab == "report" then SREP.draw(full)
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

-- once per second while visible: live values only (overwrite, no flicker)
local function tick(visible)
  pcall(sample)
  pcall(SREP.grow)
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


------------------------------------------------------------ 8-BALL POOL
-- Full-screen game. The table is drawn with half-block "pixels" (160 x 100):
--   * the still picture (cloth, cushions, wood, pockets, HUD) is worked out once
--     into 100 strings of color numbers (16 KB) when the game opens;
--   * every frame only the moving things (balls, shadows, cue, aim guide) are
--     drawn into a small table of pixels, and only the screen cells under what
--     moved this frame or last frame are sent to the screen buffer.
-- Physics: fixed small sub-steps (never more than ~1.4 px per step) with ball-ball
-- collisions, cushion segments with angled pocket jaws, rolling friction,
-- follow / draw and side english on the cue ball, and 3D ball rotation (the
-- stripes and number spots turn as the balls roll).
POOL = (function()
local sqrt, abs, sin, cos, exp = math.sqrt, math.abs, math.sin, math.cos, math.exp
local atan2 = math.atan2 or math.atan
local byte, char, rand = string.byte, string.char, math.random
local PI = math.pi
local keyboard = (function() local ok, k = pcall(require, "keyboard"); return ok and k or nil end)()

-- table geometry in pixels (x = screen column, y = 2 * screen row)
local FL, FR, FT, FB = 6.5, 142.5, 16.5, 84.5            -- the cloth inside the cushions (136 x 68)
local CX, CY = 74.5, 50.5
local HEADX, FOOTX = FL + 34, FR - 34                     -- head string / foot spot
local R = 3.4                                             -- ball radius
local D2 = 4 * R * R
local PH = {                                              -- physics
  maxv = 340,        -- px/s at full power
  decel = 50,        -- rolling resistance, px/s²
  drag = 0.30,       -- extra slow-down per px/s of speed (cloth + air)
  eBall = 0.95,      -- ball-ball restitution
  eRail = 0.76,      -- cushion restitution
  sink = 0.28,       -- seconds a pocketed ball takes to drop
}
local POCKETS = {
  { x = 5,    y = 15,   cap = 7.5, draw = 7.0, name = "top-left corner" },
  { x = 74.5, y = 13.5, cap = 5.6, draw = 5.8, name = "top side" },
  { x = 144,  y = 15,   cap = 7.5, draw = 7.0, name = "top-right corner" },
  { x = 5,    y = 86,   cap = 7.5, draw = 7.0, name = "bottom-left corner" },
  { x = 74.5, y = 87.5, cap = 5.6, draw = 5.8, name = "bottom side" },
  { x = 144,  y = 86,   cap = 7.5, draw = 7.0, name = "bottom-right corner" },
}
for _, p in ipairs(POCKETS) do p.cap2 = p.cap * p.cap end
-- cushions: straight segments between the pockets plus angled jaws into each pocket.
-- Openings are real-table sized: corners ~1.8 balls wide, sides ~2 balls.
local JC, JS = 10, 7                                      -- corner jaw distance from the corner, side half-opening
local WALLS = {}
local function wall(ax, ay, bx, by)
  WALLS[#WALLS + 1] = { ax = ax, ay = ay, dx = bx - ax, dy = by - ay, l2 = (bx - ax) ^ 2 + (by - ay) ^ 2 }
end
for _, y in ipairs({ FT, FB }) do
  local o = y == FT and -4.5 or 4.5
  wall(5 + JC, y, CX - JS, y); wall(CX + JS, y, 144 - JC, y)
  wall(5 + JC, y, 5 + JC - 3.5, y + o); wall(CX - JS, y, CX - JS + 1.5, y + o)
  wall(CX + JS, y, CX + JS - 1.5, y + o); wall(144 - JC, y, 144 - JC + 3.5, y + o)
end
for _, x in ipairs({ FL, FR }) do
  local o = x == FL and -4.5 or 4.5
  wall(x, 15 + JC, x, 86 - JC); wall(x, 15 + JC, x + o, 15 + JC - 3.5); wall(x, 86 - JC, x + o, 86 - JC + 3.5)
end

-- colors
local CLOTHS = {   -- name, cloth light / mid / dark, cushion, cushion nose, ball shadow
  { "Green",    0x1E9150, 0x17803F, 0x0F6430, 0x0C5428, 0x26A85A, 0x0A4220 },
  { "Blue",     0x2B73C4, 0x2262AC, 0x1A4C8A, 0x153F75, 0x3584D8, 0x10305A },
  { "Wine",     0xA02838, 0x8A2230, 0x701A26, 0x5E1520, 0xB83244, 0x45101A },
  { "Purple",   0x6E3CA0, 0x5E338A, 0x4C2972, 0x40225F, 0x7E48B4, 0x2E1A45 },
  { "Charcoal", 0x4A4E54, 0x3E4248, 0x32363B, 0x2A2D31, 0x5A5F66, 0x202226 },
}
local C = {
  woodD = 0x3B1E0C, woodM = 0x5E3216, woodL = 0x83491F, leather = 0x1C0F07,
  white = 0xF4F0E2, whiteS = 0xCFC9B6, whiteD = 0x948F7E, hud = 0x14121C, hud2 = 0x221E30, pearl = 0xE9DDBE,
  hole = 0x000000, spec = 0xFFFFFF, gold = 0xFFC83D, cyan = 0x22D3FF, pink = 0xFF4FD8, red = 0xFF3B3B,
  green = 0x3FE06A, text = 0xEDE7FF, dim = 0x8A82A0, act1 = 0x0E3550, act2 = 0x45163F, chalk = 0x2C6FB5,
  maple = 0xDDBA80, butt = 0x6B1F0F, socket = 0x2E2840, btn = 0x2C2444, shoot = 0xD0204A, box = 0x1A1428,
}
local F = {}                                              -- the cloth in use
local isFelt = {}
local BASE = { 0xF2C200, 0x1C4FD0, 0xE02424, 0x6A2AA8, 0xFF7A10, 0x0E8C3A, 0x8A1C1C }
local SETS = {}                                           -- per ball: dark, mid, lit
for i, c in ipairs(BASE) do SETS[i] = { lerp(c, 0, 0.55), lerp(c, 0, 0.25), c } end
SETS[8] = { 0x000000, C.hud, C.hud2 }
for i = 9, 15 do SETS[i] = SETS[i - 8] end
local WHITE = { C.whiteD, C.whiteS, C.white }
local REDDOT = { 0x7A1010, 0xB81818, 0xE02020 }
local ICON = {}                                           -- HUD balls: fixed pose, number facing up
for n = 1, 15 do ICON[n] = n > 8 and { n = n, ox = 0, oy = 0.968, oz = 0.25, icon = true } or { n = n, ox = 0, oy = 0, oz = 1, icon = true } end

-- state
local G                                                   -- the match (nil = not playing)
local M                                                   -- open in-game window (menu, rules, game over...)
local BG, BGPAL                                           -- the still picture: rows of color numbers + their colors
local OV, CUR, PREV, HOV = {}, {}, {}, {}                 -- moving pixels, cells used now / last frame, HUD pixels
local plot                                                -- where drawBall writes its pixels
local drag                                                -- what a mouse drag moves: "aim" | "cue" | "power" | "spin"
local lastT = 0
local savedPal, scr, wasPrecise, precise = nil, nil, nil, false

local function wipe(t) for k in pairs(t) do t[k] = nil end end
local function clamp(v, a, b) return v < a and a or (v > b and b or v) end
local function nameOf(p) return G.names[p] end

---------------------------------------------------------------- rules helpers
local function groupOf(n) return n == 8 and "eight" or (n < 8 and "solid" or "stripe") end
local function groupWord(g) return g == "solid" and "SOLIDS" or (g == "stripe" and "STRIPES" or "OPEN") end
local function remaining(g)
  local n = 0
  local a, b = 1, 7
  if g == "stripe" then a, b = 9, 15 end
  for i = a, b do if G.balls[i].on then n = n + 1 end end
  return n
end
local function onEight(p)
  local g = G.groups[p]
  return g ~= nil and remaining(g) == 0
end
local function needCall() return G and G.state == "aim" and not G.winner and onEight(G.turn) end
local function legalTarget(n)
  if G.isBreak then return true end
  local g = G.groups[G.turn]
  if not g then return n ~= 8 end
  if remaining(g) == 0 then return n == 8 end
  return groupOf(n) == g
end
local function msg(s, col) G.msg, G.msgCol = s, col or C.text end

---------------------------------------------------------------- the still picture
local function neon(x) return lerp(C.cyan, C.pink, floor((x - 1) / 16) / 9) end
-- one table painter for any size: the game's table (rails, HUD around it) and
-- the full-screen lock screen table use the same wood, cushions, cloth and pockets
local function makeGeo(x1, x2, y1, y2, rail, pockets, edgeLeather, round)
  local g = { x1 = x1, x2 = x2, y1 = y1, y2 = y2, rail = rail, pockets = pockets, edgeLeather = edgeLeather, round = round }
  g.FL, g.FR, g.FT, g.FB = x1 + rail + 1.5, x2 - rail - 1.5, y1 + rail + 1.5, y2 - rail - 1.5
  g.cx, g.cy = (g.FL + g.FR) / 2, (g.FT + g.FB) / 2
  g.vx, g.vy = (g.FR - g.FL) / 2 + 2, (g.FB - g.FT) / 2 + 2
  g.diaX, g.diaY = {}, {}
  for k = 1, 7 do if k ~= 4 then g.diaX[floor(g.FL + k * (g.FR - g.FL) / 8 + 0.5)] = true end end
  for k = 1, 3 do g.diaY[floor(g.FT + k * (g.FB - g.FT) / 4 + 0.5)] = true end
  g.rowT, g.rowB, g.colL, g.colR = y1 + 2, y2 - 2, x1 + 2, x2 - 2
  return g
end
local GEO = makeGeo(1, 148, 11, 90, 4, POCKETS, true, true)       -- the game (rows 6-45)

local function tablePixel(g, x, y)
  local r = g.rail
  if g.round and (x < g.x1 + 5 or x > g.x2 - 5) and (y < g.y1 + 5 or y > g.y2 - 5) then
    local ccx, ccy = x < g.cx and g.x1 + 5 or g.x2 - 5, y < g.cy and g.y1 + 5 or g.y2 - 5
    if (x - ccx) ^ 2 + (y - ccy) ^ 2 > 30.25 then return C.hud end      -- rounded outer corners
  end
  local best = 1e9
  for _, pk in ipairs(g.pockets) do
    local d = sqrt((x - pk.x) ^ 2 + (y - pk.y) ^ 2) - pk.draw
    if d < best then best = d end
  end
  if best < 0 then
    if g.edgeLeather and (x == g.x1 or x == g.x2 or y == g.y1 or y == g.y2) then return C.leather end
    return C.hole
  end
  if x > g.FL and x < g.FR and y > g.FT and y < g.FB then
    -- cloth: a soft pool of light in the middle, shadow under the top and left cushions
    if x == g.FL + 0.5 or y == g.FT + 0.5 then return F.D end
    local dx, dy = (x - g.cx) / g.vx, (y - g.cy) / g.vy
    local v = dx * dx + dy * dy
    return v < 0.30 and F.L or (v < 0.78 and F.M or F.D)
  end
  if best < 1.3 then return C.leather end                  -- pocket liners
  if x >= g.x1 + r and x <= g.x2 - r and y >= g.y1 + r and y <= g.y2 - r then   -- cushions: dark rubber, lit nose
    if best < 3 then return C.leather end                   -- the cushion is cut away into the pocket's throat
    if x == g.x1 + r + 1 or x == g.x2 - r - 1 or y == g.y1 + r + 1 or y == g.y2 - r - 1 then return F.nose end
    return F.cush
  end
  -- wood rails with grain; diamonds (sights) in pearl
  if (y == g.rowT or y == g.rowB) and g.diaX[x] then return C.pearl end
  if (x == g.colL or x == g.colR) and g.diaY[y] then return C.pearl end
  local depth = min(x - g.x1, g.x2 - x, y - g.y1, g.y2 - y)
  local along = (y < g.y1 + r or y > g.y2 - r) and x or y
  local shade = depth == 0 and 1 or (depth >= r - 1 and 3 or 2)
  local gr = sin(along * 0.23 + sin(along * 0.071 + depth * 0.8) * 2.2)
  if gr > 0.78 and shade > 1 then shade = shade - 1 end
  return shade == 1 and C.woodD or (shade == 2 and C.woodM or C.woodL)
end

local function computeBg(x, y)
  if y <= 9 or y >= 92 then return C.hud2 end
  if y == 10 or y == 91 then return neon(x) end
  if x >= 149 then return C.hud end
  return tablePixel(GEO, x, y)
end
local function buildBG()
  BG, BGPAL = {}, {}
  local idx, row = {}, {}
  for y = 1, 100 do
    for x = 1, 160 do
      local c = computeBg(x, y)
      local i = idx[c]
      if not i then i = #BGPAL + 1; BGPAL[i] = c; idx[c] = i end
      row[x] = char(i)
    end
    BG[y] = table.concat(row)
  end
end
local function bgAt(x, y) return BGPAL[byte(BG[y], x)] end

-- the GPU's 16 palette colors become the cloth, wood and ivory shades so they
-- show exactly (everything else uses the fixed 240-color cube)
local function savePalette()
  if savedPal then return end
  savedPal = {}
  for i = 0, 15 do
    local ok, c = pcall(rgpu.getPaletteColor, i)
    savedPal[i] = ok and c or nil
  end
end
local function restorePalette()
  if not savedPal then return end
  for i = 0, 15 do if savedPal[i] then pcall(rgpu.setPaletteColor, i, savedPal[i]) end end
  savedPal = nil
end
local function usePalette()
  local cl = CLOTHS[SETTINGS.poolCloth or 1] or CLOTHS[1]
  F = { L = cl[2], M = cl[3], D = cl[4], cush = cl[5], nose = cl[6], shadow = cl[7] }
  isFelt = { [F.L] = true, [F.M] = true, [F.D] = true }
  local pal = { F.L, F.M, F.D, F.cush, F.nose, F.shadow, C.woodD, C.woodM, C.woodL, C.leather,
                C.white, C.whiteS, C.whiteD, C.hud, C.hud2, C.pearl }
  for i = 0, 15 do pcall(rgpu.setPaletteColor, i, pal[i + 1]) end
  gpu.invalidate()
end
local function setCloth()
  usePalette()
  buildBG()
end

---------------------------------------------------------------- pixels
local function put(x, y, c)
  if x < 1 or x > 148 or y < 11 or y > 90 then return end
  OV[(y - 1) * 160 + x] = c
  CUR[(floor((y + 1) / 2) - 1) * 160 + x] = true
end
local function drawCell(ci)
  local x = (ci - 1) % 160 + 1
  local row = floor((ci - 1) / 160) + 1
  local ty = row * 2 - 1
  local t = OV[(ty - 1) * 160 + x] or BGPAL[byte(BG[ty], x)]
  local b = OV[ty * 160 + x] or BGPAL[byte(BG[ty + 1], x)]
  if t == b then gpu.cell(x, row, " ", t, t) else gpu.cell(x, row, HALF, t, b) end
end
-- cells x1..x2, rows r1..r2 from fn(px, py) (nil = the still picture)
local function pix(x1, x2, r1, r2, fn)
  for row = r1, r2 do
    local ty = row * 2 - 1
    for x = x1, x2 do
      local t = fn(x, ty) or BGPAL[byte(BG[ty], x)]
      local b = fn(x, ty + 1) or BGPAL[byte(BG[ty + 1], x)]
      if t == b then gpu.cell(x, row, " ", t, t) else gpu.cell(x, row, HALF, t, b) end
    end
  end
end
local function nothing() return nil end

-- a shaded 3D ball: light from the top left, a specular glint, and the ball's
-- own markings (number spot / stripe band / cue ball dot) turned by its pose
local function drawBall(b, x, y, r)
  local n = b.n
  local set = SETS[n]
  local ox, oy, oz = b.ox, b.oy, b.oz
  local rr = r * r * 1.04
  local y0, y1 = floor(y - r + 0.5), floor(y + r + 0.5)
  local x0, x1 = floor(x - r + 0.5), floor(x + r + 0.5)
  for py = y0, y1 do
    local dy = py - y
    for px = x0, x1 do
      local dx = px - x
      if dx * dx + dy * dy <= rr then
        local nx, ny = dx / r, dy / r
        local nz = 1 - nx * nx - ny * ny
        nz = nz > 0 and sqrt(nz) or 0
        local lam = -0.5 * nx - 0.55 * ny + 0.67 * nz
        local c
        if lam > 0.9 then
          c = C.spec
        else
          local dot = abs(nx * ox + ny * oy + nz * oz)
          local s
          if n == 0 then s = dot > 0.94 and REDDOT or WHITE
          elseif n <= 8 then s = dot > 0.88 and WHITE or set
          else s = dot < 0.45 and set or WHITE end
          if dot > 0.955 and n > 0 and not b.icon then c = C.hud         -- the printed number
          else c = lam > 0.5 and s[3] or (lam > 0.12 and s[2] or s[1]) end
        end
        plot(px, py, c)
      end
    end
  end
end

local function disc(x, y, r, c, onlyFelt)
  local rr = r * r
  for py = floor(y - r + 0.5), floor(y + r + 0.5) do
    for px = floor(x - r + 0.5), floor(x + r + 0.5) do
      if (px - x) ^ 2 + (py - y) ^ 2 <= rr then
        if not onlyFelt or (px >= 1 and px <= 148 and py >= 11 and py <= 90 and isFelt[bgAt(px, py)]) then plot(px, py, c) end
      end
    end
  end
end
local function ring(x, y, r, c, w)
  w = w or 0.55
  for py = floor(y - r - 1), ceil(y + r + 1) do
    for px = floor(x - r - 1), ceil(x + r + 1) do
      local d = sqrt((px - x) ^ 2 + (py - y) ^ 2)
      if abs(d - r) < w then plot(px, py, c) end
    end
  end
end
local function dotted(x0, y0, dx, dy, len, c, step)
  local s = 0
  while s <= len do
    plot(floor(x0 + dx * s + 0.5), floor(y0 + dy * s + 0.5), c)
    s = s + (step or 2.5)
  end
end

-- the cue: chalked tip, ivory ferrule, maple shaft, steel joint, wrap and a
-- rosewood butt, thicker toward the back, with its shadow on the cloth
local function cueStick(pull, shadowOnly)
  local cb = G.balls[0]
  local dx, dy = cos(G.aim), sin(G.aim)
  local qx, qy = -dy, dx
  local start = R + 1.2 + pull
  local s = 0
  while s <= 84 do
    local px, py = cb.x - dx * (start + s), cb.y - dy * (start + s)
    local w = s > 34 and 2 or 1
    if shadowOnly then
      for k = 0, w - 1 do
        local ex, ey = floor(px + 1.6 + qx * k * 0.9 + 0.5), floor(py + 2.4 + qy * k * 0.9 + 0.5)
        if ex >= 1 and ex <= 148 and ey >= 11 and ey <= 90 and isFelt[bgAt(ex, ey)] then put(ex, ey, F.shadow) end
      end
    else
      local c = s < 1.3 and C.chalk or (s < 3.5 and C.pearl or (s < 48 and C.maple or (s < 50 and C.whiteS
        or (s < 61 and C.hud or (s < 81 and C.butt or C.hud)))))
      for k = 0, w - 1 do
        put(floor(px + qx * k * 0.9 + 0.5), floor(py + qy * k * 0.9 + 0.5), k == 1 and lerp(c, 0, 0.35) or c)
      end
    end
    s = s + 0.6
  end
end

-- where the aim line meets the first ball or cushion
local function trace()
  local cb = G.balls[0]
  local dx, dy = cos(G.aim), sin(G.aim)
  local best, hitB = 1e9, nil
  for i = 1, 15 do
    local b = G.balls[i]
    if b.on then
      local ox, oy = b.x - cb.x, b.y - cb.y
      local proj = ox * dx + oy * dy
      if proj > 0 then
        local perp2 = ox * ox + oy * oy - proj * proj
        if perp2 < D2 then
          local t = proj - sqrt(D2 - perp2)
          if t < best then best, hitB = t, b end
        end
      end
    end
  end
  local tx, ty = 1e9, 1e9
  if dx > 1e-6 then tx = (FR - R - cb.x) / dx elseif dx < -1e-6 then tx = (FL + R - cb.x) / dx end
  if dy > 1e-6 then ty = (FB - R - cb.y) / dy elseif dy < -1e-6 then ty = (FT + R - cb.y) / dy end
  return dx, dy, best, hitB, min(tx, ty), tx <= ty
end

local function guide()
  local mode = SETTINGS.poolGuide or 1
  if mode == 3 then return end
  local cb = G.balls[0]
  local dx, dy, tb, b, tw, xwall = trace()
  local L = min(tb, tw)
  dotted(cb.x + dx * (R + 2), cb.y + dy * (R + 2), dx, dy, max(0, L - 2 * R - 1), C.pearl, 2.5)
  if b and tb <= tw then
    local gx, gy = cb.x + dx * tb, cb.y + dy * tb
    local ok = legalTarget(b.n)
    ring(gx, gy, R, ok and C.white or C.red)
    if mode == 1 then
      local nx, ny = (b.x - gx) / (2 * R), (b.y - gy) / (2 * R)
      local dn = dx * nx + dy * ny
      dotted(b.x + nx * (R + 1.5), b.y + ny * (R + 1.5), nx, ny, 6 + 26 * dn, ok and C.white or C.red, 2)
      local tx, ty = dx - dn * nx, dy - dn * ny
      local tl = sqrt(tx * tx + ty * ty)
      if tl > 0.08 then dotted(gx + tx / tl * (R + 1), gy + ty / tl * (R + 1), tx / tl, ty / tl, 4 + 12 * tl, C.whiteD, 2) end
    end
  elseif mode == 1 then
    local hx, hy = cb.x + dx * tw, cb.y + dy * tw
    local rx, ry = dx, dy
    if xwall then rx = -rx else ry = -ry end
    ring(hx, hy, R, C.whiteS)
    dotted(hx + rx * (R + 1), hy + ry * (R + 1), rx, ry, 18, C.whiteD, 2.5)
  end
end

-- everything that moves, drawn back to front
local function buildOverlay()
  plot = put
  local balls = G.balls
  local cb = balls[0]
  local aiming = (G.state == "aim" or G.state == "strike") and cb.on and not G.winner
  if G.state == "aim" and G.inHand == "kitchen" then
    for y = 18, 84, 3 do put(41, y, C.whiteD) end
  end
  for i = 0, 15 do
    local b = balls[i]
    if b.on then disc(b.x + 1.3, b.y + 1.6, R, F.shadow, true) end
  end
  if aiming then cueStick(G.pull or 0, true) end
  if G.state == "aim" and aiming and not G.grab then guide() end
  for i = 0, 15 do
    local b = balls[i]
    if b.on then
      drawBall(b, b.x, b.y, R)
    elseif b.sink then
      local f = min(1, b.sink.t / PH.sink)
      local pk = POCKETS[b.sink.pk]
      drawBall(b, b.sink.x + (pk.x - b.sink.x) * f, b.sink.y + (pk.y - b.sink.y) * f, R * (1 - 0.6 * f))
    end
  end
  if G.state == "aim" and G.inHand and cb.on then ring(cb.x, cb.y, R + 1.7, G.grab and C.gold or C.whiteD, 0.5) end
  if G.called then
    local pk = POCKETS[G.called]
    ring(pk.x, pk.y, pk.draw + 1.1, C.gold, 0.6)
  elseif needCall() then
    for _, pk in ipairs(POCKETS) do ring(pk.x, pk.y, pk.draw + 1.1, C.whiteD, 0.45) end
  end
  if aiming then cueStick(G.pull or 0) end
end

local function renderTable(full)
  PREV, CUR = CUR, PREV
  wipe(CUR); wipe(OV)
  buildOverlay()
  if full then
    for row = 6, 45 do for x = 1, 148 do drawCell((row - 1) * 160 + x) end end
  else
    for ci in pairs(PREV) do if not CUR[ci] then drawCell(ci) end end
    for ci in pairs(CUR) do drawCell(ci) end
  end
end

---------------------------------------------------------------- HUD and panels
local function hudPlot(x, y, c) if x >= 1 and x <= 160 and y >= 1 and y <= 8 then HOV[(y - 1) * 160 + x] = c end end
local function hudPix(x, y) return HOV[(y - 1) * 160 + x] end

local function drawHUD()
  wipe(HOV)
  plot = hudPlot
  local cols = {}
  for p = 1, 2 do
    local x1 = p == 1 and 2 or 105
    local col = (G.turn == p and not G.winner) and (p == 1 and C.act1 or C.act2) or C.hud2
    if G.winner == p then col = 0x4A3A08 end
    cols[p] = col
    for y = 1, 8 do for x = x1, x1 + 53 do HOV[(y - 1) * 160 + x] = col end end
    local g = G.groups[p]
    if g then
      local a = g == "solid" and 1 or 9
      for i = 0, 6 do
        local bx = x1 + 4 + i * 6.5
        if G.balls[a + i].on then drawBall(ICON[a + i], bx, 4.5, 2.3) else disc(bx, 4.5, 2.3, C.socket) end
      end
      local e = G.balls[8]
      if remaining(g) == 0 and e.on then drawBall({ n = 8, ox = 0, oy = 0, oz = 1, icon = true }, x1 + 4 + 7 * 6.5, 4.5, 2.3) end
    end
  end
  pix(1, 160, 1, 5, hudPix)
  -- text
  for p = 1, 2 do
    local x1 = p == 1 and 2 or 105
    local col = cols[p]
    local acc = p == 1 and C.cyan or C.pink
    local turn = G.turn == p and not G.winner
    textW(x1 + 1, 1, 30, (turn and "▶ " or "  ") .. nameOf(p), turn and acc or C.text, col)
    local g = G.groups[p]
    textW(x1 + 31, 1, 22, g and (groupWord(g) .. (g == "solid" and " 1-7" or " 9-15")) or (G.isBreak and "" or "OPEN TABLE"),
      g and C.gold or C.dim, col, "right")
    if not g then
      textW(x1 + 1, 2, 52, G.isBreak and (G.breaker == p and "breaks this rack" or "") or "pocket any ball but the 8 to pick a group",
        C.dim, col)
      textW(x1 + 1, 3, 52, "", C.dim, col)
    end
    local st = ""
    if G.winner == p then st = "★ WINS THE RACK ★"
    elseif G.winner then st = ""
    elseif turn and G.inHand then st = "ball in hand"
    elseif g and onEight(p) then st = "on the 8-ball"
    elseif g then st = remaining(g) .. " left" end
    textW(x1 + 1, 4, 52, st, G.winner == p and C.gold or (turn and C.text or C.dim), col)
  end
  textW(58, 1, 46, "8 · B A L L   P O O L", C.gold, C.hud2, "center")
  textW(58, 2, 46, "RACK " .. G.rackNo, C.dim, C.hud2, "center")
  textW(58, 3, 46, G.score[1] .. "   :   " .. G.score[2], C.text, C.hud2, "center")
  textW(58, 4, 46, "break: " .. nameOf(G.breaker), C.dim, C.hud2, "center")
end

local SPX, SPY, SPR = 155, 19.5, 4.8
local function spinPix(x, y)
  local dx, dy = x - SPX, y - SPY
  if dx * dx + dy * dy > SPR * SPR then return nil end
  local mx, my = SPX + G.spinX * 3.5, SPY - G.spinY * 3.5
  if (x - mx) ^ 2 + (y - my) ^ 2 <= 1.2 then return C.red end
  if dx == 0 or abs(dy) < 0.5 then return C.whiteD end
  local nx, ny = dx / SPR, dy / SPR
  local lam = -0.5 * nx - 0.55 * ny + 0.67 * sqrt(max(0, 1 - nx * nx - ny * ny))
  return lam > 0.45 and C.white or (lam > 0.05 and C.whiteS or C.whiteD)
end
local function spinWord()
  local x, y = G.spinX, G.spinY
  local v = y > 0.25 and "Follow" or (y < -0.25 and "Draw" or "")
  local h = x > 0.25 and "Right" or (x < -0.25 and "Left" or "")
  if v == "" and h == "" then return "Center" end
  if v == "" then return h end
  if h == "" then return v end
  return v .. "+" .. h:sub(1, 1)
end
local function drawSpin()
  pix(149, 160, 8, 12, spinPix)
  textW(149, 13, 12, spinWord(), C.text, C.hud, "center")
end
local function powerColor(l)
  l = floor(l * 8 + 0.5) / 8
  if l < 0.5 then return lerp(0x2EE05A, 0xFFD000, l / 0.5) end
  return lerp(0xFFD000, 0xFF3020, (l - 0.5) / 0.5)
end
local function powerPix(x, y)
  if x < 152 or x > 158 then return nil end
  if x == 152 or x == 158 or y == 31 or y == 76 then return C.whiteD end
  local lvl = (76 - y) / 44
  if lvl <= G.power + 1e-9 then return powerColor(lvl) end
  return 0x0A0A12
end
local function drawPower()
  pix(149, 160, 16, 38, powerPix)
  textW(149, 39, 12, floor(G.power * 100 + 0.5) .. "%", C.text, C.hud, "center")
end
local function drawShoot()
  local ok = G.state == "aim" and not G.winner
  fill(149, 43, 12, 3, ok and C.shoot or C.btn)
  textW(149, 44, 12, ok and "SHOOT" or "· · ·", ok and C.spec or C.dim, ok and C.shoot or C.btn, "center")
end
local function drawSide()
  fill(149, 6, 12, 40, C.hud)
  textW(149, 7, 12, "SPIN", C.dim, C.hud, "center")
  drawSpin()
  textW(149, 15, 12, "POWER", C.dim, C.hud, "center")
  drawPower()
  text(149, 41, " ◄ ", C.text, C.btn)
  textW(152, 41, 6, "AIM", C.dim, C.hud, "center")
  text(158, 41, " ► ", C.text, C.btn)
  drawShoot()
end

local function hint()
  if not G or G.winner then return "" end
  if G.state ~= "aim" then return "Balls rolling..." end
  if G.cpu and G.cpu == G.turn then return "The CPU is playing its shot. (M pauses.)" end
  if G.grab then return "Drag to place the cue ball, release (or click the table) to aim." end
  if needCall() and not G.called then return "You're on the 8: click the pocket you're calling, then aim and shoot." end
  if G.inHand == "kitchen" then return "Ball in hand behind the head string: drag the cue ball, click the table to aim." end
  if G.inHand then return "Ball in hand: drag the cue ball anywhere, click the table to aim." end
  return "Click / drag the table to aim  ·  < > or arrow keys fine-tune  ·  Space shoots"
end
local function info()
  local deg = (G.aim * 180 / PI) % 360
  local s = string.format("Aim %6.2f°   Power %3d%%   Spin %s", deg, floor(G.power * 100 + 0.5), spinWord())
  if G.called then s = s .. "   ·   8 called: " .. POCKETS[G.called].name end
  return s
end
local function drawInfo()
  textW(3, 48, 107, hint(), C.dim, C.hud2)
  textW(3, 49, 107, info(), C.dim, C.hud2)
end
local GUIDES = { "FULL", "SHORT", "OFF" }
local function drawBottom()
  pix(1, 160, 46, 46, nothing)
  fill(1, 47, 160, 4, C.hud2)
  textW(3, 47, 107, G.msg or "", G.msgCol or C.text, C.hud2)
  drawInfo()
  fill(112, 47, 20, 3, C.btn)
  textW(112, 48, 20, "◎ GUIDE: " .. GUIDES[SETTINGS.poolGuide or 1], C.cyan, C.btn, "center")
  fill(134, 47, 25, 3, C.act2)
  textW(134, 48, 25, "≡  MENU  (M)", C.text, C.act2, "center")
end

---------------------------------------------------------------- in-game windows
local drawFull   -- forward
local function modal(title, lines, buttons, banner)
  M = nil
  drawFull()                       -- a clean table underneath (colors may have changed)
  local m = { reg = {} }
  M = m
  m.draw = function()
    m.reg = {}
    local w = 56
    for _, l in ipairs(lines) do w = max(w, unicode.len(l) + 8) end
    local bw = {}
    local total = 0
    for i, b in ipairs(buttons) do bw[i] = max(14, unicode.len(b[1]) + 4); total = total + bw[i] + 2 end
    w = max(w, total + 4)
    if banner then w = max(w, FONT.width(1, banner, 1) + 8) end
    w = min(w, 146)
    local h = #lines + 8 + (banner and 7 or 0)
    local x = floor((148 - w) / 2) + 1
    local y = 6 + floor((40 - h) / 2)
    fill(x, y, w, h, C.box)
    text(x, y, "╔" .. string.rep("═", w - 2) .. "╗", C.pink, C.box)
    for r = y + 1, y + h - 2 do text(x, r, "║", C.pink, C.box); text(x + w - 1, r, "║", C.pink, C.box) end
    text(x, y + h - 1, "╚" .. string.rep("═", w - 2) .. "╝", C.pink, C.box)
    textW(x + 2, y, w - 4, " " .. title .. " ", C.gold, C.box, "center")
    local ly = y + 2
    if banner then
      local fw = FONT.width(1, banner, 1)
      FONT.draw(1, banner, x + floor((w - fw) / 2), y + 2, C.gold, function() return C.box end, 1, 0x7A2A10)
      ly = ly + 7
    end
    for i, l in ipairs(lines) do textW(x + 3, ly + i - 1, w - 6, l, i == 1 and C.text or C.dim, C.box, m.left and nil or "center") end
    local bx = x + floor((w - total + 2) / 2)
    for i, b in ipairs(buttons) do
      local col = b[3] or C.btn
      fill(bx, y + h - 4, bw[i], 3, col)
      textW(bx, y + h - 3, bw[i], b[1], C.spec, col, "center")
      region(m.reg, bx, y + h - 4, bw[i], 3, function()
        M = nil
        if b[2] then b[2]() end
        if G and not M then drawFull() end
      end)
      bx = bx + bw[i] + 2
    end
  end
  m.draw()
  return m
end

local newRack, menu, quit   -- forward

local function rules()
  local m = modal("HOW TO PLAY  ·  8-BALL", {
    "Break: ball in hand behind the head string (dotted line). A legal break pockets a ball or drives",
    "4 balls to a cushion; otherwise the other player may play on or re-rack. The table is open after it.",
    "Open table: pocket any ball but the 8 - the first one you pocket picks your group (solids / stripes).",
    "Your turn goes on while you pocket your own balls. Hitting the 8 first on an open table is a foul.",
    "Fouls (opponent gets ball in hand anywhere): scratch, no ball hit, the wrong group hit first,",
    "or no ball reaching a cushion after contact. Scratch on the break: ball in hand behind the line.",
    "8-ball pocketed on the break is re-spotted. Cleared your group? Call a pocket for the 8 and sink it.",
    "You lose by pocketing the 8 early, in the wrong pocket, or fouling on the shot that sinks it.",
    "",
    "Aim: click / drag the table. Fine aim: < > buttons, arrow keys (Shift = 2°, Ctrl = 0.05°), wheel.",
    "Power: power bar or Up / Down. Spin: click the cue ball face. Shoot: SHOOT, Space or Enter.",
    "Guide: G.  Menu: M.  The guide line turns red when the ball you'd hit first is not a legal target.",
    "Vs CPU (Arcade or Settings): you are player 1; the CPU thinks, lines up and shoots by itself.",
  }, { { "Back", function() menu() end, C.act1 } })
  m.left = true
  m.draw()
  m.esc = function() M = nil; menu() end
end

local function options()
  local cl = CLOTHS[SETTINGS.poolCloth or 1] or CLOTHS[1]
  local m = modal("OPTIONS", {
    "Click a button to change it. Options are saved with your Settings.",
    "Guide: the aim line, ghost ball and where the balls go.  Breaks: who breaks the next rack.",
  }, {
    { "Guide: " .. GUIDES[SETTINGS.poolGuide or 1], function()
        SETTINGS.poolGuide = (SETTINGS.poolGuide or 1) % 3 + 1; saveSettings(); options() end },
    { "Cloth: " .. cl[1], function()
        SETTINGS.poolCloth = (SETTINGS.poolCloth or 1) % #CLOTHS + 1; saveSettings(); setCloth(); options() end },
    { "Breaks: " .. ((SETTINGS.poolBreak or 1) == 1 and "Alternate" or "Winner"), function()
        SETTINGS.poolBreak = (SETTINGS.poolBreak or 1) == 1 and 2 or 1; saveSettings(); options() end },
    { "Back", function() menu() end, C.act1 },
  })
  m.esc = function() M = nil; menu() end
end

menu = function()
  if not G or G.state ~= "aim" then return end
  local m = modal("PAUSED", {
    nameOf(1) .. "  " .. G.score[1] .. " : " .. G.score[2] .. "  " .. nameOf(2) .. "      Rack " .. G.rackNo,
    "",
  }, {
    { "Resume", nil, 0x1E7A3A },
    { "Restart rack", function()
        modal("RESTART RACK", { "Re-rack and break again? This rack won't count.", "" }, {
          { "Restart", function() newRack(G.breaker, true) end, C.shoot }, { "Cancel", function() menu() end } })
      end },
    { "Options", function() options() end },
    { "Rules", function() rules() end },
    { "Quit", function()
        modal("QUIT TO ARCADE", { "Leave the table? The rack in progress is lost (the score so far is kept",
          "in the win table only for finished racks).", "" }, {
          { "Quit", function() quit() end, C.shoot }, { "Cancel", function() menu() end } })
      end, C.shoot },
  })
  m.esc = function() M = nil; drawFull() end
end

drawFull = function()
  if not G then return end
  drawHUD(); drawSide(); drawBottom()
  renderTable(true)
  if M and M.draw then M.draw() end
end

---------------------------------------------------------------- setting up a rack
local function randomPose(b)
  local z = rand() * 2 - 1
  local t = rand() * 2 * PI
  local s = sqrt(1 - z * z)
  b.ox, b.oy, b.oz = s * cos(t), s * sin(t), z
end
local function freeAt(x, y, skip)
  for i = 0, 15 do
    local b = G.balls[i]
    if b ~= skip and b.on and (b.x - x) ^ 2 + (b.y - y) ^ 2 < D2 * 1.02 then return false end
  end
  return true
end
local function placeCue(x, y)
  local cb = G.balls[0]
  cb.on, cb.sink, cb.vx, cb.vy = true, nil, 0, 0
  local maxX = G.inHand == "kitchen" and HEADX or FR - R
  for d = 0, 60, 2 do                                  -- the nearest free spot
    for _, dy in ipairs({ 0, d, -d }) do
      for _, dx in ipairs({ 0, -d, d }) do
        local px, py = clamp(x + dx, FL + R, maxX), clamp(y + dy, FT + R, FB - R)
        if freeAt(px, py, cb) then cb.x, cb.y = px, py; return end
      end
    end
  end
  cb.x, cb.y = x, y
end

newRack = function(breaker, again)
  if not again then G.rackNo = G.rackNo + 1 end
  G.breaker = breaker or G.breaker
  G.turn = G.breaker
  G.groups, G.open, G.isBreak, G.winner = {}, true, true, nil
  G.inHand, G.called, G.state, G.grab, G.shot, G.ai = "kitchen", nil, "aim", false, nil, nil
  G.aim, G.spinX, G.spinY, G.pull = 0, 0, 0, nil
  G.power = G.power or 0.85
  G.balls = {}
  for n = 0, 15 do
    local b = { n = n, x = 0, y = 0, vx = 0, vy = 0, on = true, sx = 0, sy = 0 }
    randomPose(b)
    G.balls[n] = b
  end
  -- the rack: 8 in the middle, a solid and a stripe in the back corners, the rest random
  local solids, stripes = { 1, 2, 3, 4, 5, 6, 7 }, { 9, 10, 11, 12, 13, 14, 15 }
  local function take(list) return table.remove(list, rand(#list)) end
  local slot = {}
  slot[5] = 8
  if rand(2) == 1 then slot[11], slot[15] = take(solids), take(stripes) else slot[11], slot[15] = take(stripes), take(solids) end
  local rest = {}
  for _, n in ipairs(solids) do rest[#rest + 1] = n end
  for _, n in ipairs(stripes) do rest[#rest + 1] = n end
  local k = 0
  local dx = R * sqrt(3) * 1.004
  for row = 0, 4 do
    for j = 0, row do
      k = k + 1
      local n = slot[k] or take(rest)
      local b = G.balls[n]
      b.x = FOOTX + row * dx
      b.y = CY + (j - row / 2) * 2 * R * 1.004 + (rand() - 0.5) * 0.04
    end
  end
  placeCue(HEADX - 4, CY)
  msg(nameOf(G.breaker) .. " breaks. Ball in hand behind the head string - drag the cue ball to move it.", C.gold)
  drawFull()
end

---------------------------------------------------------------- physics
local function pocketBall(b, k)
  b.on, b.vx, b.vy = false, 0, 0
  b.sink = { t = 0, x = b.x, y = b.y, pk = k }
  local s = G.shot
  if b.n == 0 then s.cue = true else s.pots[#s.pots + 1] = b.n; s.potIn[b.n] = k end
end

-- rolling turns the ball's pose about the axis across its path (Rodrigues)
local function roll(b, dist, sp)
  local ax, ay = -b.vy / sp, b.vx / sp
  local th = dist / R
  local c, s = cos(th), sin(th)
  local px, py, pz = b.ox, b.oy, b.oz
  local cx, cy, cz = ay * pz, -ax * pz, ax * py - ay * px
  local d = (ax * px + ay * py) * (1 - c)
  px, py, pz = px * c + cx * s + ax * d, py * c + cy * s + ay * d, pz * c + cz * s
  local l = sqrt(px * px + py * py + pz * pz)
  b.ox, b.oy, b.oz = px / l, py / l, pz / l
end

local function collide(a, b, h)
  local dx, dy = b.x - a.x, b.y - a.y
  local d2 = dx * dx + dy * dy
  if d2 >= D2 or d2 < 1e-9 then return end
  -- the balls overlap a little by the time the step finds them: wind both back
  -- to the exact moment they touched, so the contact angle (and every cut shot)
  -- is exact, then bounce and carry on for the time that was wound back
  local wx, wy = b.vx - a.vx, b.vy - a.vy
  local back = 0
  local A = wx * wx + wy * wy
  if A > 1e-9 and dx * wx + dy * wy < 0 then
    local B = -2 * (dx * wx + dy * wy)
    local disc = B * B - 4 * A * (d2 - D2)
    if disc >= 0 then back = min((-B + sqrt(disc)) / (2 * A), (h or 0) * 1.5) end
    a.x, a.y, b.x, b.y = a.x - a.vx * back, a.y - a.vy * back, b.x - b.vx * back, b.y - b.vy * back
    dx, dy = b.x - a.x, b.y - a.y
    d2 = dx * dx + dy * dy
  end
  local d = sqrt(d2)
  local nx, ny = dx / d, dy / d
  local push = max(0, (2 * R - d) / 2)
  a.x, a.y = a.x - nx * push, a.y - ny * push
  b.x, b.y = b.x + nx * push, b.y + ny * push
  local rel = (a.vx - b.vx) * nx + (a.vy - b.vy) * ny
  if rel <= 0 then
    a.x, a.y, b.x, b.y = a.x + a.vx * back, a.y + a.vy * back, b.x + b.vx * back, b.y + b.vy * back
    return
  end
  local cue = a.n == 0 and a or (b.n == 0 and b or nil)
  local sp, ux, uy
  if cue then
    sp = sqrt(cue.vx * cue.vx + cue.vy * cue.vy)
    if sp > 0 then ux, uy = cue.vx / sp, cue.vy / sp end
  end
  local p = (1 + PH.eBall) / 2 * rel
  a.vx, a.vy = a.vx - p * nx, a.vy - p * ny
  b.vx, b.vy = b.vx + p * nx, b.vy + p * ny
  if cue then
    local s = G.shot
    if not s.first then s.first = (cue == a and b or a).n end
    if not cue.spun and ux then                -- follow / draw takes hold at the first hit
      cue.spun = true
      local k = cue.sy * 0.58 * sp
      cue.vx, cue.vy = cue.vx + ux * k, cue.vy + uy * k
    end
  end
  a.x, a.y, b.x, b.y = a.x + a.vx * back, a.y + a.vy * back, b.x + b.vx * back, b.y + b.vy * back
end

local function edges(b)
  local x, y = b.x, b.y
  if x > FL + R and x < FR - R and y > FT + R and y < FB - R then return end
  for k, pk in ipairs(POCKETS) do
    local dx, dy = x - pk.x, y - pk.y
    if dx * dx + dy * dy < pk.cap2 then pocketBall(b, k); return end
  end
  for _, w in ipairs(WALLS) do
    local t = ((x - w.ax) * w.dx + (y - w.ay) * w.dy) / w.l2
    t = t < 0 and 0 or (t > 1 and 1 or t)
    local qx, qy = w.ax + w.dx * t, w.ay + w.dy * t
    local ex, ey = x - qx, y - qy
    local d2 = ex * ex + ey * ey
    if d2 < R * R and d2 > 1e-12 then
      local d = sqrt(d2)
      local nx, ny = ex / d, ey / d
      x, y = qx + nx * R, qy + ny * R
      b.x, b.y = x, y
      local vn = b.vx * nx + b.vy * ny
      if vn < 0 then
        local sp0 = sqrt(b.vx * b.vx + b.vy * b.vy)
        local ux, uy = b.vx / sp0, b.vy / sp0
        local tx, ty = b.vx - vn * nx, b.vy - vn * ny
        b.vx, b.vy = tx * 0.96 - PH.eRail * vn * nx, ty * 0.96 - PH.eRail * vn * ny
        if b.n == 0 and abs(b.sx) > 0.02 then      -- english: the rebound bends to that side
          local k = b.sx * 0.3 * sp0
          b.vx, b.vy = b.vx - uy * k, b.vy + ux * k
          b.sx = b.sx * 0.5
        end
        local s = G.shot
        if s.first then s.rail = true end
        if s.brk and b.n ~= 0 then s.railBalls[b.n] = true end
      end
    end
  end
  if x < FL - 5 or x > FR + 5 or y < FT - 5 or y > FB + 5 then   -- jumped the jaws: it's in
    local bk, bd = 1, 1e9
    for k, pk in ipairs(POCKETS) do
      local d = (x - pk.x) ^ 2 + (y - pk.y) ^ 2
      if d < bd then bk, bd = k, d end
    end
    pocketBall(b, bk)
  end
end

local SIM = false                                         -- true while the CPU tries shots in its head
local function physics(dt)
  local balls = G.balls
  local vmax = 0
  for i = 0, 15 do
    local b = balls[i]
    if b.on then
      local v2 = b.vx * b.vx + b.vy * b.vy
      if v2 > vmax then vmax = v2 end
    end
  end
  vmax = sqrt(vmax)
  local n = max(1, min(80, ceil(vmax * dt / (R * 0.4))))
  local h = dt / n
  local slow = 1 - exp(-h * 1.4)
  for _ = 1, n do
    for i = 0, 15 do
      local b = balls[i]
      if b.on and (b.vx ~= 0 or b.vy ~= 0) then
        local sp = sqrt(b.vx * b.vx + b.vy * b.vy)
        b.x, b.y = b.x + b.vx * h, b.y + b.vy * h
        if not SIM then roll(b, sp * h, sp) end
      end
    end
    for i = 0, 14 do
      local a = balls[i]
      if a.on then
        local am = a.vx ~= 0 or a.vy ~= 0
        for j = i + 1, 15 do
          local c = balls[j]
          if c.on and (am or c.vx ~= 0 or c.vy ~= 0) then collide(a, c, h) end
        end
      end
    end
    for i = 0, 15 do
      local b = balls[i]
      if b.on then
        edges(b)
        local sp = sqrt(b.vx * b.vx + b.vy * b.vy)
        if sp > 0 then
          local ns = sp - (PH.decel + PH.drag * sp) * h
          if ns <= 0.5 then b.vx, b.vy = 0, 0 else b.vx, b.vy = b.vx * ns / sp, b.vy * ns / sp end
        end
        if b.n == 0 and not b.spun then b.sy = b.sy + (0.5 - b.sy) * slow end   -- sliding turns into natural roll
      end
    end
  end
end

---------------------------------------------------------------- after the balls stop
local function finish(winner, why)
  G.winner, G.state = winner, "over"
  G.score[winner] = G.score[winner] + 1
  pcall(ARC.recordWin, nameOf(winner), nameOf(3 - winner))
  local okT, earned, acct = pcall(ACCT.poolResult, G.acct[1], G.acct[2], winner, G.cpu and G.levelIdx or nil)
  local tixLine = ""
  if okT and earned and earned > 0 and acct then
    tixLine = "+" .. commas(earned) .. " tickets for " .. acct.n .. "!   (" .. commas(acct.tix) .. " in all)"
  elseif G.cpu and not G.acct[1] and winner == 1 then
    tixLine = "Playing as a guest - register in the Arcade to earn tickets for wins like this."
  end
  local nextB = (SETTINGS.poolBreak or 1) == 2 and winner or 3 - G.breaker
  msg(why, C.gold)
  drawHUD(); drawSide(); drawBottom(); renderTable()
  local banner = nameOf(winner):upper():sub(1, 9) .. " WINS"
  local m = modal("RACK " .. G.rackNo .. " OVER", {
    why,
    nameOf(1) .. "  " .. G.score[1] .. " : " .. G.score[2] .. "  " .. nameOf(2) .. "      next break: " .. nameOf(nextB),
    tixLine,
    "",
  }, {
    { "Next rack", function() newRack(nextB) end, 0x1E7A3A },
    { "Quit to Arcade", function() quit() end, C.act2 },
  }, banner)
  m.enter = function() M = nil; newRack(nextB) end
end

local function spot8()
  local b = G.balls[8]
  b.sink, b.vx, b.vy = nil, 0, 0
  local x = FOOTX
  while x < FR - R and not freeAt(x, CY, b) do x = x + 0.5 end
  if not freeAt(x, CY, b) then
    x = FOOTX
    while x > FL + R and not freeAt(x, CY, b) do x = x - 0.5 end
  end
  b.x, b.y, b.on = x, CY, true
end

local function listBalls(t)
  if #t == 0 then return "" end
  local s = {}
  for i, n in ipairs(t) do s[i] = tostring(n) end
  if #s == 1 then return "the " .. s[1] end
  return "the " .. table.concat(s, ", ", 1, #s - 1) .. " and " .. s[#s]
end

local function illegalBreak()
  local me, opp = G.turn, 3 - G.turn
  if G.cpu == opp then                                      -- the CPU always plays on
    G.turn, G.state, G.inHand = opp, "aim", nil
    msg("Illegal break - " .. nameOf(opp) .. " plays on. The table is open.", C.text)
    drawHUD(); drawSide(); drawBottom(); renderTable()
    return
  end
  G.state = "decide"
  msg("Illegal break: no ball pocketed and fewer than 4 balls reached a cushion.", C.red)
  drawHUD(); drawSide(); drawBottom(); renderTable()
  modal("ILLEGAL BREAK", {
    nameOf(opp) .. ", it's your call:",
    "play the table as it lies, re-rack and break yourself, or make " .. nameOf(me) .. " break again.",
    "",
  }, {
    { "Play on", function()
        G.turn, G.state, G.inHand = opp, "aim", nil
        msg(nameOf(opp) .. " plays on. The table is open.", C.text)
      end, 0x1E7A3A },
    { "Re-rack, I break", function() newRack(opp, true) end },
    { "Re-rack, " .. nameOf(me):sub(1, 10) .. " breaks", function() newRack(me, true) end },
  }).enter = function()
    M = nil
    G.turn, G.state, G.inHand = opp, "aim", nil
    msg(nameOf(opp) .. " plays on. The table is open.", C.text)
    drawFull()
  end
end

local function resolve()
  local s, me = G.shot, G.turn
  local opp = 3 - me
  local nm, on = nameOf(me), nameOf(opp)
  local pots = s.pots
  local foul
  if s.cue then foul = "scratch - the cue ball was pocketed"
  elseif not s.first then foul = "no ball was hit"
  elseif not s.brk then
    if s.open then
      if s.first == 8 then foul = "the 8-ball can't be hit first on an open table" end
    elseif s.onEight then
      if s.first ~= 8 then foul = "the 8-ball had to be hit first" end
    elseif groupOf(s.first) ~= s.group then
      foul = "the first ball hit (the " .. s.first .. ") isn't one of " .. nm .. "'s"
    end
  end
  if not foul and not s.brk and #pots == 0 and not s.rail then foul = "no ball reached a cushion after contact" end

  local note = ""
  if s.brk and s.potIn[8] then                               -- 8 on the break: spot it, play on
    spot8()
    for i = #pots, 1, -1 do if pots[i] == 8 then table.remove(pots, i) end end
    s.potIn[8] = nil
    note = "8 on the break - re-spotted. "
  end
  if s.potIn[8] then                                        -- the game ends on the 8
    if not s.onEight then return finish(opp, nm .. " pocketed the 8-ball early - " .. on .. " wins.")
    elseif foul then return finish(opp, nm .. " sank the 8 but fouled (" .. foul .. ") - " .. on .. " wins.")
    elseif s.potIn[8] ~= G.called then return finish(opp, nm .. " sank the 8 in the wrong pocket - " .. on .. " wins.")
    else return finish(me, nm .. " sank the 8-ball in the " .. POCKETS[G.called].name .. " pocket!") end
  end
  if s.brk then
    G.isBreak = false
    local nr = 0
    for _ in pairs(s.railBalls) do nr = nr + 1 end
    if not foul and #pots == 0 and nr < 4 then
      G.shot = nil
      return illegalBreak()
    end
  end
  local picked
  if not foul and not s.brk and G.open and #pots > 0 then    -- the first ball pocketed picks the groups
    local g = groupOf(pots[1])
    G.groups[me], G.groups[opp] = g, g == "solid" and "stripe" or "solid"
    G.open = false
    picked = g
  end
  local again = false
  if not foul and #pots > 0 then
    if s.brk then again = true
    else for _, n in ipairs(pots) do if groupOf(n) == G.groups[me] then again = true end end end
  end
  local potTxt = #pots > 0 and (nm .. " pocketed " .. listBalls(pots) .. ". ") or ""
  if foul then
    G.turn = opp
    G.inHand = s.brk and "kitchen" or "anywhere"
    msg(note .. "FOUL: " .. foul .. ". " .. on .. " has ball in hand" .. (s.brk and " behind the head string." or "."), C.red)
  else
    G.inHand = nil
    if picked then
      msg(note .. potTxt .. nm .. " takes " .. groupWord(picked) .. ", " .. on .. " has " .. groupWord(G.groups[opp]) .. ".", C.gold)
    elseif again then
      msg(note .. potTxt .. nm .. " shoots again" .. (onEight(me) and " - on the 8: call a pocket!" or "."), C.green)
    else
      G.turn = opp
      msg(note .. potTxt .. (s.brk and "The table is open. " or "") .. on .. "'s turn" ..
        (onEight(opp) and " - on the 8." or "."), C.text)
    end
  end
  if not G.balls[0].on then placeCue(HEADX - 4, CY) end
  G.called, G.spinX, G.spinY, G.state, G.shot, G.pull = nil, 0, 0, "aim", nil, nil
  drawHUD(); drawSide(); drawBottom(); renderTable()
end

---------------------------------------------------------------- the shot
local function shoot()
  if not G or G.state ~= "aim" or G.winner or not G.balls[0].on then return end
  if needCall() and not G.called then
    msg("Call your pocket first: click the pocket you'll sink the 8 in.", C.gold)
    drawBottom(); renderTable()
    return
  end
  if G.power < 0.02 then msg("Give it some power first (power bar or Up arrow).", C.gold); drawBottom(); return end
  local g = G.groups[G.turn]
  G.shot = { pots = {}, potIn = {}, railBalls = {}, rail = false, cue = false, brk = G.isBreak, open = G.open,
             group = g, onEight = onEight(G.turn) }
  G.state, G.grab, drag = "strike", false, nil
  G.strikeT, G.pull0 = 0, G.pull or 2
  lastT = computer.uptime()
  drawShoot(); drawInfo()
end

local function launch()
  local cb = G.balls[0]
  local v = PH.maxv * (0.05 + 0.95 * G.power)
  cb.vx, cb.vy = cos(G.aim) * v, sin(G.aim) * v
  cb.sy, cb.sx, cb.spun = G.spinY, G.spinX, false
  G.state, G.pull = "roll", nil
  G.inHand = nil
end

---------------------------------------------------------------- the CPU opponent
-- Picks shots the way a player does: every legal ball into every pocket by
-- ghost-ball geometry (clear paths, a cut that isn't too thin), power worked out
-- from the friction model. The best few are tried in a silent copy of the
-- physics and scored on what goes in, fouls, and how easy the next shot is (or,
-- for a miss, how little it leaves the other player). Then it misses a little,
-- by difficulty. Thinking is spread over several ticks (2 trial shots a tick),
-- so the screen stays live and OpenComputers never times out.
local AI = {
  LEVELS = {
    { name = "Easy",   aim = 2.2, pow = 0.12, top = 3, powers = { 1 },             spins = false, pos = false, safe = 2, sloppy = 0.35 },
    { name = "Medium", aim = 0.9, pow = 0.06, top = 6, powers = { 1, 1.2 },        spins = false, pos = true,  safe = 4, sloppy = 0.05 },
    { name = "Hard",   aim = 0.3, pow = 0.03, top = 9, powers = { 1, 1.25, 0.85 }, spins = true,  pos = true,  safe = 6, sloppy = 0 },
  },
}
-- where to send a ball into each pocket: the middle of the opening between its
-- two jaw points, and the jaw points it has to clear (by a ball's radius)
AI.MOUTH = {
  { 5 + JC, FT, FL, 15 + JC }, { CX - JS, FT, CX + JS, FT }, { 144 - JC, FT, FR, 15 + JC },
  { 5 + JC, FB, FL, 86 - JC }, { CX - JS, FB, CX + JS, FB }, { 144 - JC, FB, FR, 86 - JC },
}
for _, m in ipairs(AI.MOUTH) do local mx, my = (m[1] + m[3]) / 2, (m[2] + m[4]) / 2; table.insert(m, 1, my); table.insert(m, 1, mx) end
-- aim points per pocket: its centre, the middle of the opening, and for corners
-- a little toward each jaw (a ball running along a rail goes in off-centre)
AI.AIMS = {}
for k, m in ipairs(AI.MOUTH) do
  local list = { { POCKETS[k].x, POCKETS[k].y }, { m[1], m[2] } }
  if k ~= 2 and k ~= 5 then
    local jx, jy = m[5] - m[3], m[6] - m[4]
    local l = sqrt(jx * jx + jy * jy)
    jx, jy = jx / l * 1.6, jy / l * 1.6
    list[3], list[4] = { m[1] + jx, m[2] + jy }, { m[1] - jx, m[2] - jy }
  end
  AI.AIMS[k] = list
end
local function segPoint(ax, ay, dx, dy, l2, px, py)        -- distance² from point p to segment a + t*d
  local t = l2 > 0 and clamp(((px - ax) * dx + (py - ay) * dy) / l2, 0, 1) or 0
  return (ax + dx * t - px) ^ 2 + (ay + dy * t - py) ^ 2
end
-- a ball rolling from b toward (tx, ty) drops into pocket k without touching a cushion
function AI.mouthOK(k, bx, by, tx, ty)
  local pk = POCKETS[k]
  local dx, dy = tx - bx, ty - by
  local l = sqrt(dx * dx + dy * dy)
  if l < 1e-6 then return false end
  local ux, uy = dx / l, dy / l
  -- where the path first comes within the capture circle
  local cap = pk.cap - 0.3
  local fx, fy = bx - pk.x, by - pk.y
  local bq = fx * ux + fy * uy
  local disc = bq * bq - (fx * fx + fy * fy - cap * cap)
  if disc < 0 then return false end                         -- never reaches the pocket
  local tEnd = -bq - sqrt(disc)
  if tEnd < 0 then tEnd = 0 end
  dx, dy = ux * tEnd, uy * tEnd
  local l2 = tEnd * tEnd
  local r2 = (R + 0.15) ^ 2
  for _, w in ipairs(WALLS) do
    -- segment-segment distance: endpoints against the other segment, plus a crossing test
    if segPoint(bx, by, dx, dy, l2, w.ax, w.ay) < r2 or segPoint(bx, by, dx, dy, l2, w.ax + w.dx, w.ay + w.dy) < r2
       or segPoint(w.ax, w.ay, w.dx, w.dy, w.l2, bx, by) < r2 or segPoint(w.ax, w.ay, w.dx, w.dy, w.l2, bx + dx, by + dy) < r2 then
      return false
    end
    local den = dx * w.dy - dy * w.dx
    if abs(den) > 1e-9 then
      local t = ((w.ax - bx) * w.dy - (w.ay - by) * w.dx) / den
      local u = ((w.ax - bx) * dy - (w.ay - by) * dx) / den
      if t >= 0 and t <= 1 and u >= 0 and u <= 1 then return false end
    end
  end
  return true
end
local function gauss() return sqrt(-2 * math.log(max(1e-9, rand()))) * cos(2 * PI * rand()) end
local function angDiff(a, b) return (a - b + PI) % (2 * PI) - PI end

-- balls the player may aim at (g = their group, nil = open table)
function AI.targets(balls, g)
  local out = {}
  if not g then
    for n = 1, 15 do if n ~= 8 and balls[n].on then out[#out + 1] = balls[n] end end
  else
    local a = g == "solid" and 1 or 9
    for n = a, a + 6 do if balls[n].on then out[#out + 1] = balls[n] end end
  end
  if #out == 0 and balls[8].on then out[1] = balls[8] end
  return out
end
-- nothing (but s1, s2) within a ball's width of the line a -> b
function AI.clear(balls, ax, ay, bx, by, s1, s2)
  local dx, dy = bx - ax, by - ay
  local l2 = dx * dx + dy * dy
  if l2 < 1e-6 then return true end
  for n = 0, 15 do
    local o = balls[n]
    if o.on and o ~= s1 and o ~= s2 then
      local t = clamp(((o.x - ax) * dx + (o.y - ay) * dy) / l2, 0, 1)
      if (ax + dx * t - o.x) ^ 2 + (ay + dy * t - o.y) ^ 2 < D2 * 0.97 then return false end
    end
  end
  return true
end
-- how far a ball rolls from speed v (same friction as the physics)
function AI.stop(v)
  local a, k = PH.decel, PH.drag
  return v / k - a / (k * k) * math.log(1 + k * v / a)
end
function AI.speedFor(dist)
  local lo, hi = 0, 3000
  for _ = 1, 28 do
    local m = (lo + hi) / 2
    if AI.stop(m) < dist then lo = m else hi = m end
  end
  return hi
end
function AI.powerFor(d1, d2, cosc)
  local vobj = AI.speedFor(d2 * 1.25 + 12)                 -- the object ball reaches the pocket with a little to spare
  local varr = vobj / max(0.25, cosc * 0.975)              -- cue speed needed at contact
  local v0 = AI.speedFor(d1 + AI.stop(varr))
  return clamp((v0 / PH.maxv - 0.05) / 0.95, 0.08, 1)
end
-- every makeable shot from where the cue ball is, easiest first
function AI.shots(balls, g)
  local cb = balls[0]
  local list = {}
  if not cb.on then return list end
  for _, b in ipairs(AI.targets(balls, g)) do
    for k in ipairs(POCKETS) do
      local pk
      for _, a in ipairs(AI.AIMS[k]) do
        if AI.mouthOK(k, b.x, b.y, a[1], a[2]) then pk = { x = a[1], y = a[2] }; break end
      end
      local ux, uy, d2 = 0, 0, 1
      if pk then
        ux, uy = pk.x - b.x, pk.y - b.y
        d2 = sqrt(ux * ux + uy * uy)
        ux, uy = ux / d2, uy / d2
      end
      if pk and ((k ~= 2 and k ~= 5) or abs(uy) > 0.55) then   -- side pockets: fairly straight in
        local gx, gy = b.x - ux * 2 * R, b.y - uy * 2 * R
        if gx > FL + R - 0.5 and gx < FR - R + 0.5 and gy > FT + R - 0.5 and gy < FB - R + 0.5 then
          local vx, vy = gx - cb.x, gy - cb.y
          local d1 = sqrt(vx * vx + vy * vy)
          if d1 > 0.5 then
            vx, vy = vx / d1, vy / d1
            local cosc = vx * ux + vy * uy
            if cosc > 0.17 and AI.clear(balls, cb.x, cb.y, gx, gy, cb, b) and AI.clear(balls, b.x, b.y, pk.x, pk.y, b) then
              list[#list + 1] = { aim = atan2(vy, vx), ease = cosc * cosc / (1 + (d1 + d2) / 120), b = b.n, pk = k,
                                  d1 = d1, d2 = d2, cos = cosc }
            end
          end
        end
      end
    end
  end
  table.sort(list, function(x, y) return x.ease > y.ease end)
  return list
end
function AI.ease(balls, g)
  local l = AI.shots(balls, g)
  return l[1] and l[1].ease or 0
end
-- play a shot in a copy of the table, without drawing anything
function AI.simulate(aim, power, sx, sy)
  local real, realShot = G.balls, G.shot
  local copy = {}
  for n = 0, 15 do
    local b = real[n]
    copy[n] = { n = n, x = b.x, y = b.y, vx = 0, vy = 0, on = b.on, sx = 0, sy = 0 }
  end
  local s = { pots = {}, potIn = {}, railBalls = {}, rail = false, cue = false, brk = G.isBreak }
  G.balls, G.shot = copy, s
  local cb = copy[0]
  local v = PH.maxv * (0.05 + 0.95 * power)
  cb.vx, cb.vy, cb.sx, cb.sy, cb.spun = cos(aim) * v, sin(aim) * v, sx, sy, false
  SIM = true
  pcall(function()
    for _ = 1, 120 do                                        -- up to 12 s of rolling
      physics(0.1)
      local moving = false
      for n = 0, 15 do
        local b = copy[n]
        if b.on and (b.vx ~= 0 or b.vy ~= 0) then moving = true; break end
      end
      if not moving then break end
    end
  end)
  SIM = false
  G.balls, G.shot = real, realShot
  return copy, s
end
-- how good a trial shot turned out, for player p
function AI.judge(copy, s, p, called, L)
  local g = G.groups[p]
  local onE = g ~= nil and remaining(g) == 0
  local foul = s.cue or not s.first
  if not foul and not G.isBreak then
    if G.open then foul = s.first == 8
    elseif onE then foul = s.first ~= 8
    else foul = groupOf(s.first) ~= g end
  end
  if not foul and #s.pots == 0 and not s.rail then foul = true end
  if s.potIn[8] then return (onE and not foul and s.potIn[8] == called) and 5000 or -5000 end
  local own, other, first = 0, 0, nil
  for _, n in ipairs(s.pots) do
    local gg = groupOf(n)
    if not g then first = first or gg end
    if gg == (g or first) then own = own + 1 else other = other + 1 end
  end
  local score = own * 100 - other * 20 - (foul and 250 or 0)
  if L.pos then
    if own > 0 and not foul then
      score = score + 70 * AI.ease(copy, g or first)         -- a good leave for the next shot
    elseif not foul then
      local og = g and (g == "solid" and "stripe" or "solid") or nil
      score = score - 60 * AI.ease(copy, og)                   -- a miss: leave the other player little
    end
  end
  return score + rand() * L.sloppy * 300
end
-- ball in hand: put the cue ball straight behind the easiest pot
function AI.place()
  local cb = G.balls[0]
  local kitchen = G.inHand == "kitchen"
  local best, bx, by = -1, nil, nil
  for _, b in ipairs(AI.targets(G.balls, G.groups[G.turn])) do
    for k in ipairs(POCKETS) do
      local pk
      for _, a in ipairs(AI.AIMS[k]) do
        if AI.mouthOK(k, b.x, b.y, a[1], a[2]) then pk = { x = a[1], y = a[2] }; break end
      end
      local ux, uy, d2 = 0, 0, 1
      if pk then
        ux, uy = pk.x - b.x, pk.y - b.y
        d2 = sqrt(ux * ux + uy * uy)
        ux, uy = ux / d2, uy / d2
      end
      if pk and ((k ~= 2 and k ~= 5) or abs(uy) > 0.55) and AI.clear(G.balls, b.x, b.y, pk.x, pk.y, b, cb) then
        for _, dist in ipairs({ 14, 22, 34 }) do
          local x, y = b.x - ux * (2 * R + dist), b.y - uy * (2 * R + dist)
          if x > FL + R + 0.5 and x < (kitchen and HEADX or FR - R - 0.5) and y > FT + R + 0.5 and y < FB - R - 0.5
             and freeAt(x, y, cb) and AI.clear(G.balls, x, y, b.x - ux * 2 * R, b.y - uy * 2 * R, cb, b) then
            local sc = 1 / (1 + (dist + d2) / 120)
            if sc > best then best, bx, by = sc, x, y end
          end
        end
      end
    end
  end
  if bx then cb.x, cb.y = bx, by elseif kitchen then placeCue(HEADX - 4, CY) end
end
function AI.plan()
  local L = G.level
  local cb = G.balls[0]
  local A = { t = 0, queue = {}, bestScore = -1e18, i = 0 }
  G.ai = A
  if G.isBreak then
    placeCue(HEADX - 4, CY + (rand() - 0.5) * 16)
    A.final = { aim = atan2(CY - cb.y, FOOTX - cb.x) + gauss() * 0.4 * PI / 180, power = 1 - rand() * 0.05, sx = 0, sy = 0 }
    A.from, A.fromP, A.say = G.aim, G.power, nameOf(G.turn) .. " breaks."
    return
  end
  if G.inHand then AI.place() end
  local g = G.groups[G.turn]
  local e = G.balls[8]
  local near, nd = 1, 1e9
  for k, pk in ipairs(POCKETS) do
    local d = (pk.x - e.x) ^ 2 + (pk.y - e.y) ^ 2
    if d < nd then near, nd = k, d end
  end
  A.called8 = near
  local shots = AI.shots(G.balls, g)
  for i = 1, min(L.top, #shots) do
    local sh = shots[i]
    local pw = AI.powerFor(sh.d1, sh.d2, sh.cos)
    local called = sh.b == 8 and sh.pk or nil
    for _, f in ipairs(L.powers) do
      A.queue[#A.queue + 1] = { aim = sh.aim, power = clamp(pw * f, 0.08, 1), sx = 0, sy = 0, called = called, sh = sh }
    end
    if L.spins and i <= 3 then
      A.queue[#A.queue + 1] = { aim = sh.aim, power = clamp(pw * 1.15, 0.08, 1), sx = 0, sy = -0.7, called = called, sh = sh }
      A.queue[#A.queue + 1] = { aim = sh.aim, power = clamp(pw * 1.05, 0.08, 1), sx = 0, sy = 0.6, called = called, sh = sh }
    end
  end
  -- safeties: soft full hits and thin hits on the nearest legal balls
  local tg = AI.targets(G.balls, g)
  table.sort(tg, function(a, b) return (a.x - cb.x) ^ 2 + (a.y - cb.y) ^ 2 < (b.x - cb.x) ^ 2 + (b.y - cb.y) ^ 2 end)
  for i = 1, min(ceil(L.safe / 2), #tg) do
    local b = tg[i]
    local d = sqrt((b.x - cb.x) ^ 2 + (b.y - cb.y) ^ 2)
    local a = atan2(b.y - cb.y, b.x - cb.x)
    local thin = math.asin(min(1, 2 * R * 0.8 / max(d, 2 * R))) * (i % 2 == 0 and 1 or -1)
    A.queue[#A.queue + 1] = { aim = a, power = clamp(0.2 + d / 400, 0.15, 0.7), sx = 0, sy = 0 }
    A.queue[#A.queue + 1] = { aim = a + thin, power = clamp(0.3 + d / 350, 0.2, 0.8), sx = 0, sy = 0 }
  end
  if #A.queue == 0 then A.queue[1] = { aim = G.aim, power = 0.5, sx = 0, sy = 0 } end
end
-- one step of the CPU's turn (called every tick while it's the CPU's shot)
function AI.step(dt)
  local L = G.level
  local A = G.ai
  if not A then
    AI.plan()
    msg(nameOf(G.turn) .. " is thinking...", C.dim)
    drawBottom(); renderTable()
    return
  end
  A.t = A.t + dt
  if not A.final then
    for _ = 1, 2 do                                          -- two trial shots a tick
      A.i = A.i + 1
      local c = A.queue[A.i]
      if not c then break end
      local copy, s = AI.simulate(c.aim, c.power, c.sx, c.sy)
      local sc = AI.judge(copy, s, G.turn, c.called or A.called8, L)
      if sc > A.bestScore then A.bestScore, A.best = sc, c end
      G.aim = c.aim                                          -- the cue "looks around" as it thinks
    end
    msg(nameOf(G.turn) .. " is thinking" .. string.rep(".", floor(A.t * 4) % 4), C.dim)
    drawBottom(); renderTable()
    if A.i >= #A.queue and A.t >= 0.8 then
      local c = A.best or A.queue[1]
      A.final = { aim = c.aim + gauss() * L.aim * PI / 180, power = clamp(c.power * (1 + gauss() * L.pow), 0.05, 1),
                  sx = c.sx, sy = c.sy }
      if onEight(G.turn) then G.called = c.called or A.called8 end
      A.from, A.fromP, A.t = G.aim, G.power, 0
      if c.sh then
        A.say = nameOf(G.turn) .. " goes for the " .. c.sh.b .. " in the " .. POCKETS[c.sh.pk].name .. " pocket."
      else
        A.say = nameOf(G.turn) .. " plays safe."
      end
    end
    return
  end
  if A.say then msg(A.say, C.gold); drawBottom(); A.say = nil end
  -- line up: turn the cue, set power and spin, a short pause, shoot
  local f = min(1, A.t / 0.6)
  local e = f * f * (3 - 2 * f)
  G.aim = A.from + angDiff(A.final.aim, A.from) * e
  G.power = A.fromP + (A.final.power - A.fromP) * e
  G.spinX, G.spinY = A.final.sx * e, A.final.sy * e
  drawPower(); drawSpin(); drawInfo(); renderTable()
  if A.t >= 0.95 then
    G.aim, G.power, G.spinX, G.spinY = A.final.aim, A.final.power, A.final.sx, A.final.sy
    G.ai = nil
    shoot()
  end
end
local function cpuTurn() return G and G.cpu ~= nil and G.cpu == G.turn and G.state == "aim" and not G.winner end

local function update()
  if not G then return end
  local t = computer.uptime()
  local dt = clamp(t - lastT, 0, 0.1)
  lastT = t
  if M then return end
  if G.state == "aim" then
    if cpuTurn() then AI.step(dt) end
    if G.state ~= "aim" then return end
    local want = 2 + G.power * 16
    if G.pull ~= want then G.pull = want; renderTable() end
  elseif G.state == "strike" then
    G.strikeT = G.strikeT + dt
    local f = min(1, G.strikeT / 0.12)
    G.pull = G.pull0 + (-1 - G.pull0) * f * f
    if G.strikeT >= 0.12 then launch() end
    renderTable()
  elseif G.state == "roll" then
    if dt > 0 then physics(dt) end
    local busy, hud = false, false
    for i = 0, 15 do
      local b = G.balls[i]
      if b.sink then
        b.sink.t = b.sink.t + dt
        if b.sink.t >= PH.sink then b.sink = nil; hud = true else busy = true end
      elseif b.on and (b.vx ~= 0 or b.vy ~= 0) then
        busy = true
      end
    end
    renderTable()
    if hud then drawHUD() end
    if not busy then resolve() end
  end
end

---------------------------------------------------------------- input
local function tablePoint(x, y)
  if precise then return x - 0.5, 2 * y - 1.5 end
  return x, 2 * y - 0.5
end
local function moveCue(px, py)
  local cb = G.balls[0]
  local maxX = G.inHand == "kitchen" and HEADX or FR - R
  px, py = clamp(px, FL + R, maxX), clamp(py, FT + R, FB - R)
  if freeAt(px, py, cb) then cb.x, cb.y = px, py end
end
local function onTable(px, py, dragging)
  if G.state ~= "aim" or G.winner then return end
  local cb = G.balls[0]
  if not dragging then
    if G.inHand and (px - cb.x) ^ 2 + (py - cb.y) ^ 2 <= (R * 2.6) ^ 2 then
      G.grab, drag = true, "cue"
      drawInfo(); renderTable()
      return
    end
    if needCall() then
      for k, pk in ipairs(POCKETS) do
        if (px - pk.x) ^ 2 + (py - pk.y) ^ 2 <= (pk.draw + 2.5) ^ 2 then
          G.called = k
          msg(nameOf(G.turn) .. " calls the 8 in the " .. pk.name .. " pocket.", C.gold)
          drawBottom(); renderTable()
          return
        end
      end
    end
    G.grab, drag = false, "aim"
  end
  if drag == "cue" then moveCue(px, py)
  elseif drag == "aim" and (px - cb.x) ^ 2 + (py - cb.y) ^ 2 > 0.5 then G.aim = atan2(py - cb.y, px - cb.x) end
  renderTable(); drawInfo()
end
local function setPower(y)
  local py = precise and 2 * y - 1.5 or 2 * floor(y) - 0.5
  G.power = floor(clamp((76 - py) / 44, 0, 1) * 100 + 0.5) / 100
  drawPower(); drawInfo()
end
local function setSpin(x, y)
  local px = precise and x - 0.5 or x
  local py = precise and 2 * y - 1.5 or 2 * floor(y) - 0.5
  local sx, sy = (px - SPX) / 3.5, -(py - SPY) / 3.5
  local l = sqrt(sx * sx + sy * sy)
  if l > 1 then sx, sy = sx / l, sy / l end
  if l < 0.18 then sx, sy = 0, 0 end
  G.spinX, G.spinY = sx, sy
  drawSpin(); drawInfo()
end
local function fineAim(dir)
  if G.state ~= "aim" or dir == 0 then return end
  local step = 0.25
  if keyboard and keyboard.isShiftDown() then step = 2 elseif keyboard and keyboard.isControlDown() then step = 0.05 end
  G.aim = G.aim + dir * step * PI / 180
  renderTable(); drawInfo()
end
local function cycleGuide()
  SETTINGS.poolGuide = (SETTINGS.poolGuide or 1) % 3 + 1
  saveSettings()
  drawBottom(); renderTable()
end

local function keyInput(ch, code)
  if M then
    if code == 50 and M.esc then M.esc()
    elseif (code == 28 or code == 156) and M.enter then M.enter() end
    return
  end
  if code == 50 then menu()
  elseif code == 34 then cycleGuide()
  elseif cpuTurn() then return                              -- hands off while the CPU plays
  elseif code == 203 then fineAim(-1)
  elseif code == 205 then fineAim(1)
  elseif code == 200 or code == 208 then
    G.power = clamp(G.power + (code == 200 and 0.02 or -0.02), 0, 1)
    drawPower(); drawInfo()
  elseif code == 57 or code == 28 or code == 156 then shoot()
  elseif code == 34 then cycleGuide() end
end

local function input(name, x, y, z)
  if not G then return end
  if name == "key_down" then return keyInput(x, y) end
  if name == "scroll" then
    if not M and G.state == "aim" and not cpuTurn() then G.aim = G.aim - (z or 0) * 0.1 * PI / 180; renderTable(); drawInfo() end
    return
  end
  if name == "drop" then
    drag = nil
    if G.grab then G.grab = false; drawInfo(); renderTable() end
    return
  end
  local cx, cy = floor(x), floor(y)
  if M then
    if name == "touch" then hit(M.reg, cx, cy) end
    return
  end
  if name == "drag" then
    if drag == "aim" or drag == "cue" then local px, py = tablePoint(x, y); onTable(px, py, true); return end
    if drag == "power" then setPower(y) elseif drag == "spin" then setSpin(x, y) end
    return
  end
  drag = nil
  if cpuTurn() and not (cy >= 47 and cy <= 49 and cx >= 112) then return end
  if cx <= 148 and cy >= 6 and cy <= 45 then local px, py = tablePoint(x, y); onTable(px, py, false)
  elseif cx >= 149 and cy >= 8 and cy <= 12 then drag = "spin"; setSpin(x, y)
  elseif cx >= 149 and cy >= 15 and cy <= 39 then drag = "power"; setPower(y)
  elseif cy == 41 and cx >= 149 then fineAim(cx <= 151 and -1 or (cx >= 158 and 1 or 0))
  elseif cy >= 43 and cy <= 45 and cx >= 149 then shoot()
  elseif cy >= 47 and cy <= 49 and cx >= 112 and cx <= 131 then cycleGuide()
  elseif cy >= 47 and cy <= 49 and cx >= 134 and cx <= 158 then menu() end
end

---------------------------------------------------------------- lock screen art
-- The whole screen is the table: rails at the screen edges, corner pockets cut
-- into the screen corners, side pockets into the top and bottom edges.
local LPK = {
  { x = 5, y = 5, draw = 6.8 }, { x = 80.5, y = 4.5, draw = 5.8 }, { x = 156, y = 5, draw = 6.8 },
  { x = 5, y = 96, draw = 6.8 }, { x = 80.5, y = 96.5, draw = 5.8 }, { x = 156, y = 96, draw = 6.8 },
}
local LGEO = makeGeo(1, 160, 1, 100, 5, LPK, false, false)

-- a lying cue: tip at (x, y), butt toward angle a
local function lyingCue(x, y, a, lplot, felt)
  local dx, dy = cos(a), sin(a)
  local qx, qy = -dy, dx
  local s = 0
  while s <= 84 do
    local px, py = x + dx * s, y + dy * s
    local w = s > 34 and 2 or 1
    for k = 0, w - 1 do
      local ex, ey = floor(px + 1.6 + qx * k * 0.9 + 0.5), floor(py + 2.4 + qy * k * 0.9 + 0.5)
      if felt(ex, ey) then lplot(ex, ey, F.shadow) end
    end
    s = s + 0.6
  end
  s = 0
  while s <= 84 do
    local px, py = x + dx * s, y + dy * s
    local w = s > 34 and 2 or 1
    local c = s < 1.3 and C.chalk or (s < 3.5 and C.pearl or (s < 48 and C.maple or (s < 50 and C.whiteS
      or (s < 61 and C.hud or (s < 81 and C.butt or C.hud)))))
    for k = 0, w - 1 do
      lplot(floor(px + qx * k * 0.9 + 0.5), floor(py + qy * k * 0.9 + 0.5), k == 1 and lerp(c, 0, 0.35) or c)
    end
    s = s + 0.6
  end
end

local LOCKED = false
local function lockArt(kind, seed)
  savePalette()
  usePalette()
  local g = LGEO
  local ov = {}
  local rs = (seed or 1) % 2147483647 + 1
  local function rnd() rs = (rs * 16807) % 2147483647; return rs / 2147483647 end
  local function lplot(x, y, c) if x >= 1 and x <= 160 and y >= 1 and y <= 100 then ov[(y - 1) * 160 + x] = c end end
  local function felt(x, y) return x >= 1 and x <= 160 and y >= 1 and y <= 100 and isFelt[tablePixel(g, x, y)] end
  local balls = {}
  local function newBall(n, x, y)
    local z, t = rnd() * 2 - 1, rnd() * 2 * PI
    local q = sqrt(1 - z * z)
    balls[#balls + 1] = { n = n, x = x, y = y, ox = q * cos(t), oy = q * sin(t), oz = z }
  end
  local headX, footX = g.FL + (g.FR - g.FL) / 4, g.FR - (g.FR - g.FL) / 4
  if kind == "racked" then
    local order = { 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15 }
    for i = #order, 2, -1 do local j = floor(rnd() * i) + 1; order[i], order[j] = order[j], order[i] end
    local k, oi = 0, 0
    local dx = R * sqrt(3) * 1.004
    for row = 0, 4 do
      for j = 0, row do
        k = k + 1
        local n
        if k == 5 then n = 8 else oi = oi + 1; n = order[oi] end
        newBall(n, footX + row * dx, g.cy + (j - row / 2) * 2 * R * 1.004)
      end
    end
    newBall(0, headX, g.cy)
    lyingCue(g.FL + 8, g.FB - 6, -0.06, lplot, felt)              -- the cue resting along the bottom cushion
  elseif kind == "mess" then
    local ca = (rnd() - 0.5) * 0.9 + (rnd() < 0.5 and 0 or PI)
    local cx0, cy0 = g.cx - 40 + rnd() * 30, g.cy - 20 + rnd() * 40
    if ca > PI / 2 then cx0 = cx0 + 60 end                 -- pointing left: start further right
    local cdx, cdy = cos(ca), sin(ca)
    local function nearCue(x, y)
      local t = clamp((x - cx0) * cdx + (y - cy0) * cdy, 0, 84)
      return (cx0 + cdx * t - x) ^ 2 + (cy0 + cdy * t - y) ^ 2 < (R + 3) ^ 2
    end
    local pool = { 0, 8 }
    for n = 1, 15 do if n ~= 8 and rnd() < 0.55 then pool[#pool + 1] = n end end
    for _, n in ipairs(pool) do
      for _ = 1, 200 do
        local x = g.FL + R + 2 + rnd() * (g.FR - g.FL - 2 * R - 4)
        local y = g.FT + R + 2 + rnd() * (g.FB - g.FT - 2 * R - 4)
        local ok = true
        for _, b in ipairs(balls) do if (b.x - x) ^ 2 + (b.y - y) ^ 2 < (2 * R + 1.5) ^ 2 then ok = false end end
        for _, pk in ipairs(LPK) do if (pk.x - x) ^ 2 + (pk.y - y) ^ 2 < (pk.draw + R + 4) ^ 2 then ok = false end end
        if nearCue(x, y) then ok = false end
        if ok then newBall(n, x, y); break end
      end
    end
    -- the cue left lying across the cloth, a chalk cube on the rail
    lyingCue(cx0, cy0, ca, lplot, felt)
    local cx, cy = floor(g.x1 + 20 + rnd() * 110), rnd() < 0.5 and 2 or 97
    for yy = cy, cy + 2 do for xx = cx, cx + 2 do lplot(xx, yy, yy == cy and 0x4F8FD5 or C.chalk) end end
  end
  -- shadows, then the balls (the shadows go under the cue too)
  plot = lplot
  for _, b in ipairs(balls) do
    local rr = R * R
    for py = floor(b.y + 1.6 - R + 0.5), floor(b.y + 1.6 + R + 0.5) do
      for px = floor(b.x + 1.3 - R + 0.5), floor(b.x + 1.3 + R + 0.5) do
        if (px - b.x - 1.3) ^ 2 + (py - b.y - 1.6) ^ 2 <= rr and felt(px, py) and not ov[(py - 1) * 160 + px] then
          lplot(px, py, F.shadow)
        end
      end
    end
  end
  for _, b in ipairs(balls) do drawBall(b, b.x, b.y, R) end
  for row = 1, 50 do
    local ty = row * 2 - 1
    for x = 1, 160 do
      local t = ov[(ty - 1) * 160 + x] or tablePixel(g, x, ty)
      local b = ov[ty * 160 + x] or tablePixel(g, x, ty + 1)
      if t == b then gpu.cell(x, row, " ", t, t) else gpu.cell(x, row, HALF, t, b) end
    end
  end
  LOCKED = true
end
local function lockEnd()
  if not LOCKED then return end
  LOCKED = false
  restorePalette()
  gpu.invalidate()
end
-- a tiny picture for Settings (normal colors, no palette tricks)
local function lockPreview(x, row, w, h, kind)
  local cl = CLOTHS[SETTINGS.poolCloth or 1] or CLOTHS[1]
  local ph = h * 2
  local cv = newCanvas(w, ph, 0x5E3216)
  for py = 2, ph - 1 do for px = 2, w - 1 do cset(cv, px, py, cl[3]) end end
  local mid = floor((w + 1) / 2)
  for _, p in ipairs({ { 1, 1 }, { w, 1 }, { 1, ph }, { w, ph }, { mid, 1 }, { mid, ph } }) do cset(cv, p[1], p[2], 0x000000) end
  local cols = { 0xF2C200, 0x1C4FD0, 0xE02424, 0x6A2AA8, 0xFF7A10, 0x0E8C3A, 0x8A1C1C }
  if kind == "racked" then
    local k = 0
    for r = 0, 2 do for j = 0, r do k = k + 1; cset(cv, w - 6 + r, floor(ph / 2) + 1 + j * 2 - r, k == 5 and 0 or cols[k]) end end
    cset(cv, 5, floor(ph / 2) + 1, 0xF4F0E2)
  elseif kind == "mess" then
    for i, p in ipairs({ { 4, 3 }, { 9, 7 }, { 14, 4 }, { 17, 8 }, { 7, 8 }, { 12, 6 } }) do
      if p[1] < w and p[2] < ph then cset(cv, p[1], p[2], i == 1 and 0xF4F0E2 or (i == 4 and 0 or cols[i])) end
    end
    cline(cv, 3, ph - 2, floor(w * 0.6), 3, 0xDDBA80)
  end
  crender(cv, x, row)
end

---------------------------------------------------------------- open / close
local function cleanup()
  restorePalette()
  LOCKED = false
  if scr and wasPrecise ~= nil then pcall(scr.setPrecise, wasPrecise) end
  scr, wasPrecise, precise = nil, nil, false
  G, M, BG, BGPAL, drag = nil, nil, nil, nil, nil
  wipe(OV); wipe(CUR); wipe(PREV); wipe(HOV)
  gpu.invalidate()
end

local function start()
  savePalette()
  local ok, addr = pcall(rgpu.getScreen)
  scr = ok and addr and component.proxy(addr) or nil
  if scr and scr.setPrecise then
    local okP, was = pcall(scr.isPrecise)
    wasPrecise = okP and was or false
    precise = pcall(scr.setPrecise, true) and select(2, pcall(scr.isPrecise)) == true
  end
  G = { score = { 0, 0 }, rackNo = 0, breaker = 1, power = 0.85,
        names = { ACCT.slotName(1), ACCT.slotName(2) }, acct = { ACCT.slot(1), ACCT.slot(2) } }
  if G.names[1] == "" then G.names[1] = "Player 1" end
  if G.names[2] == "" then G.names[2] = "Player 2" end
  if (SETTINGS.poolMode or 1) == 2 then                    -- vs the CPU: you are player 1
    G.level = AI.LEVELS[SETTINGS.poolCPU or 2] or AI.LEVELS[2]
    G.cpu, G.names[2], G.acct[2], G.levelIdx = 2, "CPU (" .. G.level.name .. ")", nil, SETTINGS.poolCPU or 2
  end
  if G.names[1] == G.names[2] then G.names[2] = G.names[2] .. " 2" end
  setCloth()
  lastT = computer.uptime()
  newRack(1)
end

quit = function()
  cleanup()
  drawAll()
end

return {
  start = start, quit = quit, cleanup = cleanup, update = update, input = input,
  lockArt = lockArt, lockEnd = lockEnd, lockPreview = lockPreview,
  active = function() return G ~= nil end,
  busy = function() return G ~= nil and M == nil and (G.state == "roll" or G.state == "strike" or cpuTurn()) end,
  levels = { "Easy", "Medium", "Hard" },
  drawFull = function() if G then drawFull() end end,
  cloths = function() return CLOTHS end,
  guides = GUIDES,
  -- for testing outside OpenComputers
  _G = function() return G end, _AI = AI, _physics = physics, _resolve = resolve, _shoot = shoot, _launch = launch,
}
end)()



--------------------------------------------------------------- PAC-MAN
-- The arcade game, full screen. The maze is the original 28 x 31 tiles, each
-- tile 3 x 3 half-block pixels (84 x 93), with sprites twice a tile wide like
-- the machine. Ghosts use the arcade's own targeting: Blinky chases, Pinky
-- ambushes 4 tiles ahead (with the "up" bug), Inky flanks off Blinky, Clyde
-- shies away when close; scatter / chase waves, frightened mode, the red zones
-- above the house and below it, Elroy speed-ups, tunnel slow-down, house
-- release counters, fruit, the 10,000 bonus life and per-level speed tables.
-- Only the sprites, dots and panels are redrawn each tick; the maze is worked
-- out once (16 KB). The 16 palette colors become the maze blues and ghost
-- shades (put back on exit), which also makes the level-clear flash free.
PAC = (function()
local sqrt, abs, rand = math.sqrt, math.abs, math.random
local byte, char = string.byte, string.char
local SRC = {
  "############################",
  "#............##............#",
  "#.####.#####.##.#####.####.#",
  "#o####.#####.##.#####.####o#",
  "#.####.#####.##.#####.####.#",
  "#..........................#",
  "#.####.##.########.##.####.#",
  "#.####.##.########.##.####.#",
  "#......##....##....##......#",
  "######.##### ## #####.######",
  "_____#.##### ## #####.#_____",
  "_____#.##          ##.#_____",
  "_____#.## ###--### ##.#_____",
  "######.## #HHHHHH# ##.######",
  "      .   #HHHHHH#   .      ",
  "######.## #HHHHHH# ##.######",
  "_____#.## ######## ##.#_____",
  "_____#.##          ##.#_____",
  "_____#.## ######## ##.#_____",
  "######.## ######## ##.######",
  "#............##............#",
  "#.####.#####.##.#####.####.#",
  "#.####.#####.##.#####.####.#",
  "#o..##.......  .......##..o#",
  "###.##.##.########.##.##.###",
  "###.##.##.########.##.##.###",
  "#......##....##....##......#",
  "#.##########.##.##########.#",
  "#.##########.##.##########.#",
  "#..........................#",
  "############################",
}
local MW, MH, TS = 28, 31, 3
local X0, Y0 = 39, 4                                      -- top-left pixel of the maze
local BASE = 75.75757625 / 8                              -- 100% speed, tiles per second
local C = {
  wall = 0x2121DE, wall2 = 0x9A9AFF, door = 0xFFB8FF, dot = 0xFFB8AE, black = 0x000000, pac = 0xFFFF00,
  white = 0xFFFFFF, red = 0xFF0000, pink = 0xFFB8FF, cyan = 0x00FFFF, orange = 0xFFB852, fright = 0x2121FF,
  face = 0xFFB8AE, eye = 0xDEDEFF, pupil = 0x2121FF, dim = 0x7070A0, box = 0x10103A, stem = 0xDE9751,
  green = 0x22B14C, lgreen = 0x8CFF6A, orng = 0xFFB847, brown = 0x9C5A1C, line = 0x3A3A6A, box2 = 0x181830,
}
local PAL = { C.wall, C.wall2, C.dot, C.pink, C.orange, C.fright, C.eye, C.dim, C.box, C.stem,
              C.green, C.lgreen, C.orng, C.brown, C.line, C.box2 }

-- the maze -------------------------------------------------------------------
local T = {}
for r = 0, MH - 1 do
  T[r] = {}
  for c = 0, MW - 1 do T[r][c] = SRC[r + 1]:sub(c + 1, c + 1) end
end
local function tile(c, r)
  if r < 0 or r >= MH then return "_" end
  if c < 0 or c >= MW then return r == 14 and " " or "_" end
  return T[r][c]
end
local function open(c, r)                                 -- corridors (Pac-Man and ghosts in the maze)
  local t = tile(c, r)
  return t == "." or t == "o" or t == " "
end
local function pathish(t) return t == "." or t == "o" or t == " " or t == "H" end
local function inTunnel(c, r) return r == 14 and (c <= 5 or c >= 22) end
local function redZone(c, r) return (r == 11 or r == 23) and (c == 12 or c == 15) end
local DIRS = { { 0, -1 }, { -1, 0 }, { 0, 1 }, { 1, 0 } }   -- arcade tie order: up, left, down, right

-- sprites (7 x 7, centred) ----------------------------------------------------
local GHOST = {
  { "..###..", ".#####.", "#######", "#######", "#######", "#######", "##.#.##" },
  { "..###..", ".#####.", "#######", "#######", "#######", "#######", "#.#.#.#" },
}
local FRUITS = {   -- name, points, rows (r red, w white, g green, G light green, s stem, o orange, b brown, y yellow, c cyan, B blue)
  { "Cherry", 100,      { "....ss.", "..ss.s.", ".s...s.", "rrr.rrr", "rwr.rwr", "rrr.rrr", ".r...r." } },
  { "Strawberry", 300,  { "..g.g..", ".ggggg.", "rrwrrwr", "rrrrrrr", ".rwrrr.", "..rrw..", "...r..." } },
  { "Orange", 500,      { "...gg..", ".ooooo.", "oowoooo", "ooooooo", "ooooooo", ".ooooo.", "..ooo.." } },
  { "Apple", 700,       { "...b...", ".rrbrr.", "rrrrrrr", "rwrrrrr", "rrrrrrr", "rrrrrrr", ".rr.rr." } },
  { "Melon", 1000,      { "...b...", "..ggg..", ".gGgGg.", "gGgGgGg", "gGgGgGg", ".gGgGg.", "..ggg.." } },
  { "Galaxian", 2000,   { "...r...", "..yyy..", "ByyyyyB", "BB.y.BB", "B..y..B", "...y...", "......." } },
  { "Bell", 3000,       { "...y...", "..yyy..", ".ywyyy.", ".yyyyy.", ".yyyyy.", "yyyyyyy", "...c..." } },
  { "Key", 5000,        { "..ccc..", ".c...c.", ".c...c.", "..ccc..", "...w...", "...ww..", "...w..." } },
}
local FCOL = { r = C.red, w = C.white, g = C.green, G = C.lgreen, s = C.stem, o = C.orng, b = C.brown,
               y = C.pac, c = C.cyan, B = C.fright }
-- 3 x 5 pixel font for the maze messages and the points
local TINY = {
  ["0"] = "111101101101111", ["1"] = "010110010010111", ["2"] = "111001111100111", ["3"] = "111001111001111",
  ["4"] = "101101111001001", ["5"] = "111100111001111", ["6"] = "111100111101111", ["7"] = "111001001001001",
  ["8"] = "111101111101111", ["9"] = "111101111001111", A = "010101111101101", D = "110101101101110",
  E = "111100110100111", G = "011100101101011", L = "100100100100111", M = "101111111101101",
  N = "110101101101101", O = "010101101101010", P = "110101110100100", R = "110101110101101",
  S = "011100010001110", U = "101101101101111", V = "101101101101010", Y = "101101010010010",
  ["!"] = "010010010000010", [" "] = "000000000000000", I = "111010010010111", W = "101101111111101",
  ["-"] = "000000111000000",
}

-- state ------------------------------------------------------------------------
local G                                                   -- the game (nil = not playing)
local M                                                   -- open window (menu / game over)
local BG, BGPAL
local OV, CUR, PREV = {}, {}, {}
local savedPal
local lastT = 0
local plot

local function wipe(t) for k in pairs(t) do t[k] = nil end end
local function clamp(v, a, b) return v < a and a or (v > b and b or v) end

-- the still picture: maze walls as blue tubes with a light core ------------------
local function computeBg(px, py)
  local mx, my = px - X0, py - Y0
  if mx < 0 or my < 0 or mx >= MW * TS or my >= MH * TS then return C.black end
  local c, r = floor(mx / TS), floor(my / TS)
  local t = T[r][c]
  if pathish(t) then return C.black end
  if t == "-" then return (my % TS == 2) and C.door or C.black end
  -- distance to the nearest corridor pixel
  local best = 99
  for dy = -3, 3 do
    for dx = -3, 3 do
      local qx, qy = mx + dx, my + dy
      if qx >= 0 and qy >= 0 and qx < MW * TS and qy < MH * TS then
        if pathish(T[floor(qy / TS)][floor(qx / TS)]) then
          local d = sqrt(dx * dx + dy * dy)
          if d < best then best = d end
        end
      end
    end
  end
  if t == "_" then return C.black end
  local border = false
  for dr = -1, 1 do for dc = -1, 1 do
    if tile(c + dc, r + dr) == "_" or (c + dc < 0 or c + dc >= MW or r + dr < 0 or r + dr >= MH) then border = true end
  end end
  if r == 14 then border = false end
  if best < 1.2 then return C.wall end
  if best < 2.3 then return C.wall2 end
  if border and best < 3.3 then return C.wall end
  return C.black
end
local function buildBG()
  BG, BGPAL = {}, {}
  local idx, row = {}, {}
  for y = 1, 100 do
    for x = 1, 160 do
      local c = computeBg(x, y)
      local i = idx[c]
      if not i then i = #BGPAL + 1; BGPAL[i] = c; idx[c] = i end
      row[x] = char(i)
    end
    BG[y] = table.concat(row)
  end
end

-- dots: drawn from the live dot table, energizers blink
local function dotAt(px, py)
  local mx, my = px - X0, py - Y0
  if mx < 0 or my < 0 or mx >= MW * TS or my >= MH * TS then return nil end
  local c, r = floor(mx / TS), floor(my / TS)
  local d = G.dots[r * MW + c]
  if not d then return nil end
  local lx, ly = mx - c * TS, my - r * TS
  if d == "." then return (lx == 1 and ly == 1) and C.dot or nil end
  if G.blinkOff then return nil end
  return (lx == 1 or ly == 1) and C.dot or nil              -- energizer: a round 3 x 3 blob
end

local function put(x, y, c)                               -- sprite pixel, clipped to the maze (the tunnel hides them)
  if x < X0 or x >= X0 + MW * TS or y < Y0 or y >= Y0 + MH * TS then return end
  OV[(y - 1) * 160 + x] = c
  CUR[(floor((y + 1) / 2) - 1) * 160 + x] = true
end
local function drawCell(ci)
  local x = (ci - 1) % 160 + 1
  local row = floor((ci - 1) / 160) + 1
  local ty = row * 2 - 1
  local t = OV[(ty - 1) * 160 + x] or dotAt(x, ty) or BGPAL[byte(BG[ty], x)]
  local b = OV[ty * 160 + x] or dotAt(x, ty + 1) or BGPAL[byte(BG[ty + 1], x)]
  if t == b then gpu.cell(x, row, " ", t, t) else gpu.cell(x, row, HALF, t, b) end
end
local function markTile(c, r)                             -- a dot was eaten / blinked: redraw its cells
  local px, py = X0 + c * TS, Y0 + r * TS
  for y = py, py + TS - 1 do for x = px, px + TS - 1 do CUR[(floor((y + 1) / 2) - 1) * 160 + x] = true end end
end
local function pix(x1, x2, r1, r2, fn)
  for row = r1, r2 do
    local ty = row * 2 - 1
    for x = x1, x2 do
      local t = fn(x, ty) or BGPAL[byte(BG[ty], x)]
      local b = fn(x, ty + 1) or BGPAL[byte(BG[ty + 1], x)]
      if t == b then gpu.cell(x, row, " ", t, t) else gpu.cell(x, row, HALF, t, b) end
    end
  end
end

-- where an entity (tile coordinates, centre of tile c = c + 0.5) is on screen
local function spx(e) return floor(X0 + TS * e.x - 0.5 + 0.5), floor(Y0 + TS * e.y - 0.5 + 0.5) end

local function drawPac(cx, cy, fx, fy, half, color)
  local ca = math.cos(half)
  for dy = -3, 3 do
    for dx = -3, 3 do
      local d2 = dx * dx + dy * dy
      if d2 <= 11.2 then
        local l = sqrt(d2)
        if half <= 0.01 or l < 0.6 or (dx * fx + dy * fy) / l < ca then plot(cx + dx, cy + dy, color or C.pac) end
      end
    end
  end
end
local function drawSprite(rows, cx, cy, map)
  for j = 1, 7 do
    local s = rows[j]
    for i = 1, 7 do
      local c = map[s:sub(i, i)]
      if c then plot(cx + i - 4, cy + j - 4, c) end
    end
  end
end
local function drawGhost(g, cx, cy)
  local frame = GHOST[(floor(G.clock * 8) % 2) + 1]
  if g.state == "eyes" then
    -- eyes only, heading home
  elseif g.fright then
    local left = G.frightT
    local flash = left < G.spec.flashes * 0.4 and floor(left / 0.2) % 2 == 0
    local body, face = flash and C.white or C.fright, flash and C.red or C.face
    drawSprite(frame, cx, cy, { ["#"] = body })
    plot(cx - 1, cy - 1, face); plot(cx + 1, cy - 1, face)
    plot(cx - 2, cy + 1, face); plot(cx, cy + 1, face); plot(cx + 2, cy + 1, face)
    plot(cx - 3, cy + 2, face); plot(cx - 1, cy + 2, face); plot(cx + 1, cy + 2, face); plot(cx + 3, cy + 2, face)
    return
  else
    drawSprite(frame, cx, cy, { ["#"] = g.color })
  end
  -- eyes look where the ghost is going
  local dx, dy = g.dx, g.dy
  for _, ex in ipairs({ -2, 1 }) do
    plot(cx + ex, cy - 2, C.eye); plot(cx + ex + 1, cy - 2, C.eye)
    plot(cx + ex, cy - 1, C.eye); plot(cx + ex + 1, cy - 1, C.eye)
    local pxo = dx > 0 and 1 or 0
    local pyo = dy < 0 and -2 or -1
    if dx == 0 and dy == 0 then pxo, pyo = 0, -1 end
    plot(cx + ex + pxo, cy + pyo, C.pupil)
  end
end
local function tinyText(s, cx, cy, color)                 -- centred at (cx, cy)
  cx, cy = floor(cx + 0.5), floor(cy + 0.5)
  local w = #s * 4 - 1
  local x0 = cx - floor(w / 2)
  for i = 1, #s do
    local g = TINY[s:sub(i, i)] or TINY[" "]
    for j = 0, 4 do
      for k = 0, 2 do
        if g:sub(j * 3 + k + 1, j * 3 + k + 1) == "1" then plot(x0 + (i - 1) * 4 + k, cy - 2 + j, color) end
      end
    end
  end
end

-- level tables (from the arcade) ------------------------------------------------
local FRIGHT = { 6, 5, 4, 3, 2, 5, 2, 2, 1, 5, 2, 1, 1, 3, 1, 1, 0, 1 }
local function levelSpec(l)
  local s = {}
  if l == 1 then s.pac, s.pacF, s.ghost, s.ghostF, s.tunnel = 0.80, 0.90, 0.75, 0.50, 0.40
  elseif l <= 4 then s.pac, s.pacF, s.ghost, s.ghostF, s.tunnel = 0.90, 0.95, 0.85, 0.55, 0.45
  elseif l <= 20 then s.pac, s.pacF, s.ghost, s.ghostF, s.tunnel = 1.00, 1.00, 0.95, 0.60, 0.50
  else s.pac, s.pacF, s.ghost, s.ghostF, s.tunnel = 0.90, 0.90, 0.95, 0.60, 0.50 end
  s.frightT = FRIGHT[l] or 0
  s.flashes = (s.frightT <= 1) and 3 or 5
  local el = l == 1 and 20 or (l == 2 and 30 or (l <= 5 and 40 or (l <= 8 and 50 or (l <= 11 and 60 or (l <= 14 and 80 or (l <= 18 and 100 or 120))))))
  s.elroy1, s.elroy2 = el, el / 2
  s.elroyS = l == 1 and 0.80 or (l <= 4 and 0.90 or 1.00)
  s.fruit = l == 1 and 1 or (l == 2 and 2 or (l <= 4 and 3 or (l <= 6 and 4 or (l <= 8 and 5 or (l <= 10 and 6 or (l <= 12 and 7 or 8))))))
  if l == 1 then s.waves = { 7, 20, 7, 20, 5, 20, 5, 1e9 }
  elseif l <= 4 then s.waves = { 7, 20, 7, 20, 5, 1033, 1 / 60, 1e9 }
  else s.waves = { 5, 20, 5, 20, 5, 1037, 1 / 60, 1e9 } end
  s.inky = l == 1 and 30 or 0
  s.clyde = l == 1 and 60 or (l == 2 and 50 or 0)
  s.idle = l <= 4 and 4 or 3
  return s
end

-- setting up --------------------------------------------------------------------
local GHOSTS = {
  { name = "Blinky", color = C.red,    home = 14.0, sx = 25, sy = -3 },
  { name = "Pinky",  color = C.pink,   home = 14.0, sx = 2,  sy = -3 },
  { name = "Inky",   color = C.cyan,   home = 12.0, sx = 27, sy = 31 },
  { name = "Clyde",  color = C.orange, home = 16.0, sx = 0,  sy = 31 },
}
local function resetActors()
  G.pac = { x = 14.0, y = 23.5, dx = -1, dy = 0, want = nil, travel = 0, lx = -1, ly = 0, stall = 0 }
  G.ghosts = {}
  for i, d in ipairs(GHOSTS) do
    local g = { i = i, name = d.name, color = d.color, home = d.home, sx = d.sx, sy = d.sy, count = 0, fright = false }
    if i == 1 then g.x, g.y, g.dx, g.dy, g.state = 14.0, 11.5, -1, 0, "maze"
    else g.x, g.y, g.dx, g.dy, g.state = d.home, 14.0, 0, (i == 2) and 1 or -1, "house" end
    G.ghosts[i] = g
  end
  G.frightT, G.combo, G.wave, G.waveT, G.idleT = 0, 0, 1, 0, 0
  G.fruit, G.points = nil, nil
end
local function newLevel()
  G.spec = levelSpec(G.level)
  G.dots, G.left = {}, 0
  for r = 0, MH - 1 do
    for c = 0, MW - 1 do
      local t = T[r][c]
      if t == "." or t == "o" then G.dots[r * MW + c] = t; G.left = G.left + 1 end
    end
  end
  G.eaten, G.fruitsShown = 0, 0
  G.global = nil                                          -- the after-death release counter
  G.elroyOK, G.elroy = true, nil
  G.fruitRow[#G.fruitRow + 1] = G.spec.fruit
  while #G.fruitRow > 7 do table.remove(G.fruitRow, 1) end
  resetActors()
end

---------------------------------------------------------------- panels
local function bigNum(s, right, row, color)                -- right-aligned at column `right`
  local gap = (#s * 7 - 1 <= 36) and 1 or 0
  local w = #s * (6 + gap) - gap
  FONT.draw(1, s, right - w + 1, row, color, function() return C.black end, gap)
end
local function drawScores()
  fill(1, 3, 38, 6, C.black)
  local s = tostring(G.score)
  bigNum(s, 37, 3, C.white)
  if G.score >= G.high or not G.hsDrawn then
    G.hsDrawn = true
    fill(1, 12, 38, 6, C.black)
    local hs = tostring(max(G.high, G.score))
    bigNum(hs, 37, 12, C.white)
    local who = G.score > G.high and G.name or G.highWho
    textW(4, 19, 32, who and ("by " .. who) or "", C.dim, C.black)
  end
end
local function panelLeft()
  fill(1, 1, 38, 50, C.black)
  local blink = (floor(G.clock * 3.7) % 2 == 0) or G.state ~= "play"
  textW(4, 2, 10, blink and "1UP" or "", C.white, C.black)
  textW(4, 11, 32, "HIGH SCORE", C.white, C.black)
  G.hsDrawn = false
  drawScores()
  local help = { "CONTROLS", "", "← ↑ → ↓  or  W A S D", "   steer Pac-Man", "", "P        pause", "M        menu" }
  for i, l in ipairs(help) do textW(4, 38 + i, 33, l, i == 1 and C.white or C.dim, C.black) end
end
local function panelRight()
  fill(123, 1, 38, 50, C.black)
  textW(127, 2, 30, "LEVEL", C.white, C.black)
  local l = tostring(G.level)
  bigNum(l, 158, 3, C.pac)
  textW(127, 11, 30, "LIVES", C.white, C.black)
  textW(127, 18, 30, "BONUS FRUIT", C.white, C.black)
  plot = function(x, y, c) OV[(y - 1) * 160 + x] = c end
  wipe(OV)
  for i = 1, min(G.lives, 4) do drawPac(127 + (i - 1) * 9 + 3, 26, -1, 0, 0.6) end
  for i, f in ipairs(G.fruitRow) do
    local k = #G.fruitRow - i
    drawSprite(FRUITS[f][3], 127 + (k % 4) * 9 + 3, 40 + floor(k / 4) * 9, FCOL)
  end
  -- the marquee: PAC-MAN and the four ghosts
  local ghosts = { C.red, C.pink, C.cyan, C.orange }
  for i, col in ipairs(ghosts) do drawSprite(GHOST[1], 127 + (i - 1) * 9 + 3, 89, { ["#"] = col }) end
  for i = 1, 4 do
    local cx = 127 + (i - 1) * 9 + 3
    for _, ex in ipairs({ -2, 1 }) do
      plot(cx + ex, 87, C.eye); plot(cx + ex + 1, 87, C.eye); plot(cx + ex, 88, C.eye); plot(cx + ex + 1, 88, C.eye)
      plot(cx + ex, 88, C.pupil)
    end
  end
  pix(123, 160, 12, 46, function(x, y) return OV[(y - 1) * 160 + x] end)
  wipe(OV)
  FONT.draw(1, "PAC", 131, 29, C.pac, function() return C.black end, 2, 0xB05000)
  FONT.draw(1, "MAN", 131, 36, C.pac, function() return C.black end, 2, 0xB05000)
  textW(127, 48, 30, "  ©1980 arcade rules", C.dim, C.black)
  textW(127, 11, 30, "LIVES", C.white, C.black)
  textW(127, 18, 30, "BONUS FRUIT", C.white, C.black)
end

---------------------------------------------------------------- the maze picture each tick
local function buildOverlay()
  plot = put
  local st = G.state
  local pac = G.pac
  local px, py = spx(pac)
  -- fruit and points
  if G.fruit and st ~= "dying" and st ~= "clear" and st ~= "gameover" and st ~= "over" then drawSprite(FRUITS[G.spec.fruit][3], X0 + 42, Y0 + 52, FCOL) end
  if G.points then tinyText(G.points.s, X0 + TS * G.points.x - 0.5, Y0 + TS * G.points.y - 0.5, G.points.col) end
  -- ghosts
  local intro = st == "ready" and G.first and G.t < 2
  local showGhosts = not intro and not (st == "dying" and G.t > 1.0) and st ~= "clear" and st ~= "gameover" and st ~= "over"
  if showGhosts then
    for i = 4, 1, -1 do
      local g = G.ghosts[i]
      if not (st == "eatpause" and g == G.eatenGhost) then
        local gx, gy = spx(g)
        drawGhost(g, gx, gy)
      end
    end
  end
  -- Pac-Man
  if st == "dying" then
    if G.t > 1.0 then
      local f = (G.t - 1.0) / 1.4
      if f < 1 then drawPac(px, py, 0, -1, 0.15 + f * math.pi)
      elseif f < 1.25 then
        for _, d in ipairs({ { 0, -3 }, { 0, 3 }, { -3, 0 }, { 3, 0 }, { -2, -2 }, { 2, -2 }, { -2, 2 }, { 2, 2 } }) do plot(px + d[1], py + d[2], C.pac) end
      end
    else
      drawPac(px, py, pac.lx, pac.ly, 0.5)
    end
  elseif st ~= "eatpause" and st ~= "gameover" and st ~= "over" and not intro then
    local ph = floor(pac.travel * 5) % 4
    local half = (st == "ready" and G.first) and 0 or ({ 0.05, 0.45, 0.85, 0.45 })[ph + 1]
    drawPac(px, py, pac.lx, pac.ly, half)
  end
  -- messages in the corridor under the house
  if st == "ready" then
    if intro then tinyText("PLAYER ONE", X0 + 42, Y0 + 34, C.cyan) end
    tinyText("READY!", X0 + 42, Y0 + 52, C.pac)
  elseif st == "gameover" or st == "over" then
    tinyText("GAME  OVER", X0 + 42, Y0 + 52, C.red)
  elseif G.paused then
    tinyText("PAUSED", X0 + 42, Y0 + 52, C.pac)
  end
end
local function renderMaze(full)
  PREV, CUR = CUR, PREV
  wipe(CUR); wipe(OV)
  buildOverlay()
  if full then
    for row = 1, 50 do for x = X0, X0 + MW * TS - 1 do drawCell((row - 1) * 160 + x) end end
  else
    for ci in pairs(PREV) do if not CUR[ci] then drawCell(ci) end end
    for ci in pairs(CUR) do drawCell(ci) end
  end
end

---------------------------------------------------------------- menus
local drawFull
local function modal(title, lines, buttons)
  M = { reg = {} }
  drawFull()
  local w = 52
  for _, l in ipairs(lines) do w = max(w, unicode.len(l) + 6) end
  local h = #lines + 7
  local x, y = 81 - floor(w / 2), 25 - floor(h / 2)
  fill(x, y, w, h, C.box)
  text(x, y, "╔" .. string.rep("═", w - 2) .. "╗", C.wall2, C.box)
  for r = y + 1, y + h - 2 do text(x, r, "║", C.wall2, C.box); text(x + w - 1, r, "║", C.wall2, C.box) end
  text(x, y + h - 1, "╚" .. string.rep("═", w - 2) .. "╝", C.wall2, C.box)
  textW(x + 2, y, w - 4, " " .. title .. " ", C.pac, C.box, "center")
  for i, l in ipairs(lines) do textW(x + 2, y + 1 + i, w - 4, l, i == 1 and C.white or C.dim, C.box, "center") end
  local bw = 16
  local bx = x + floor((w - (#buttons * (bw + 2) - 2)) / 2)
  for _, b in ipairs(buttons) do
    local col = b[3] or C.line
    fill(bx, y + h - 4, bw, 3, col)
    textW(bx, y + h - 3, bw, b[1], C.white, col, "center")
    region(M.reg, bx, y + h - 4, bw, 3, function()
      M = nil
      if b[2] then b[2]() end
      if G and not M then drawFull() end
    end)
    bx = bx + bw + 2
  end
end

local newGame, quit
local function menu()
  if not G or G.state == "gameover" or G.state == "over" then return end
  G.paused = true
  modal("PAUSED", { "Score " .. commas(G.score) .. "   ·   Level " .. G.level .. "   ·   " .. (G.lives + 1) .. " lives", "" }, {
    { "Resume", function() G.paused = false end, 0x1E7A3A },
    { "Restart", function() newGame() end },
    { "Quit", function() quit() end, 0x8A1C1C },
  })
  M.esc = function() M = nil; G.paused = false; drawFull() end
end

drawFull = function()
  if not G then return end
  panelLeft(); panelRight()
  renderMaze(true)
end

---------------------------------------------------------------- movement
-- move e by dist tiles along its direction; at every tile centre decide()
-- may turn it (or stop it). Tunnel wraps at the sides.
local function advance(e, dist, decide)
  local guard = 0
  while dist > 1e-6 and guard < 6 do
    guard = guard + 1
    if e.dx == 0 and e.dy == 0 then
      decide(e)
      if e.dx == 0 and e.dy == 0 then return end
    end
    local toC
    if e.dx ~= 0 then toC = (0.5 - (e.x - floor(e.x))) * e.dx else toC = (0.5 - (e.y - floor(e.y))) * e.dy end
    if toC <= 1e-6 then toC = toC + 1 end
    if dist < toC then
      e.x, e.y = e.x + e.dx * dist, e.y + e.dy * dist
      dist = 0
    else
      e.x, e.y = e.x + e.dx * toC, e.y + e.dy * toC
      dist = dist - toC
      e.x, e.y = floor(e.x) + 0.5, floor(e.y) + 0.5
      if e.x < -1 then e.x = e.x + 30 elseif e.x > 29 then e.x = e.x - 30 end
      decide(e)
    end
    if e.x < -1 then e.x = e.x + 30 elseif e.x > 29 then e.x = e.x - 30 end
  end
end

local function pacDecide(p)
  local c, r = floor(p.x), floor(p.y)
  if p.want and open(c + p.want[1], r + p.want[2]) then
    p.dx, p.dy = p.want[1], p.want[2]
  elseif not open(c + p.dx, r + p.dy) then
    p.dx, p.dy = 0, 0
  end
  if p.dx ~= 0 or p.dy ~= 0 then p.lx, p.ly = p.dx, p.dy end
end

local function target(g)
  local p = G.pac
  local pc, pr = floor(p.x), floor(p.y)
  local fx, fy = p.lx, p.ly
  local scatter = G.wave % 2 == 1
  if g.i == 1 and G.elroy and G.elroyOK then scatter = false end   -- Cruise Elroy keeps chasing
  if scatter then return g.sx, g.sy end
  if g.i == 1 then return pc, pr end
  if g.i == 2 then
    if fy == -1 then return pc - 4, pr - 4 end              -- the arcade's "up" overflow bug
    return pc + 4 * fx, pr + 4 * fy
  end
  if g.i == 3 then
    local ax, ay = pc + 2 * fx, pr + 2 * fy
    if fy == -1 then ax, ay = pc - 2, pr - 2 end
    local b = G.ghosts[1]
    return 2 * ax - floor(b.x), 2 * ay - floor(b.y)
  end
  local d2 = (floor(g.x) - pc) ^ 2 + (floor(g.y) - pr) ^ 2
  if d2 >= 64 then return pc, pr end
  return g.sx, g.sy
end

local function ghostDecide(g)
  local c, r = floor(g.x), floor(g.y)
  if g.rev then                                           -- a reversal waits for the next tile, like the arcade
    g.rev = false
    if g.state == "maze" and open(c - g.dx, r - g.dy) then g.dx, g.dy = -g.dx, -g.dy; return end
  end
  if g.state == "eyes" and r == 11 and (c == 13 or c == 14) then
    g.state, g.dx, g.dy = "enter", 0, 0
    return
  end
  local tx, ty
  if g.state == "eyes" then tx, ty = 13, 11 else tx, ty = target(g) end
  local opts = {}
  local best, bd
  for _, d in ipairs(DIRS) do
    if not (d[1] == -g.dx and d[2] == -g.dy) and open(c + d[1], r + d[2])
       and not (d[2] == -1 and redZone(c, r) and not g.fright and g.state ~= "eyes") then
      opts[#opts + 1] = d
      local dd = (c + d[1] - tx) ^ 2 + (r + d[2] - ty) ^ 2
      if not bd or dd < bd then best, bd = d, dd end
    end
  end
  if #opts == 0 then g.dx, g.dy = -g.dx, -g.dy; return end
  if g.fright and g.state == "maze" then best = opts[rand(#opts)] end
  g.dx, g.dy = best[1], best[2]
end

local function ghostSpeed(g)
  local s = G.spec
  if g.state == "eyes" then return 1.7 end
  if g.state ~= "maze" then return 0.5 end
  if inTunnel(floor(g.x), floor(g.y)) then return s.tunnel end
  if g.fright then return s.ghostF end
  if g.i == 1 and G.elroy and G.elroyOK then return s.elroyS + (G.elroy == 2 and 0.05 or 0) end
  return s.ghost
end

local function moveToward(v, goal, d)
  if v < goal then return min(goal, v + d), d - min(d, goal - v) end
  return max(goal, v - d), d - min(d, v - goal)
end

local function moveGhost(g, dt)
  local d = ghostSpeed(g) * BASE * dt
  if g.state == "house" then                              -- bob up and down
    g.y = g.y + g.dy * d
    if g.y < 13.6 then g.y, g.dy = 13.6, 1 elseif g.y > 14.4 then g.y, g.dy = 14.4, -1 end
  elseif g.state == "leave" then
    if abs(g.x - 14.0) > 1e-6 then
      g.dx, g.dy = g.x < 14 and 1 or -1, 0
      g.x, d = moveToward(g.x, 14.0, d)
    end
    if d > 0 and abs(g.x - 14.0) <= 1e-6 then
      g.dx, g.dy = 0, -1
      g.y = moveToward(g.y, 11.5, d)
      if g.y <= 11.5 + 1e-6 then g.y, g.state, g.dx, g.dy = 11.5, "maze", -1, 0 end
    end
  elseif g.state == "enter" then                          -- eyes drop into the house, then come back out
    if abs(g.x - 14.0) > 1e-6 then g.x, d = moveToward(g.x, 14.0, d) end
    if d > 0 then
      g.dx, g.dy = 0, 1
      g.y = moveToward(g.y, 14.0, d)
      if g.y >= 14.0 - 1e-6 then g.state, g.fright = "leave", false end
    end
  else
    advance(g, d, ghostDecide)
  end
end

---------------------------------------------------------------- house release
local function releaseNext(force)
  for i = 2, 4 do
    local g = G.ghosts[i]
    if g.state == "house" then
      local limit = i == 2 and 0 or (i == 3 and G.spec.inky or G.spec.clyde)
      if G.global then limit = i == 2 and 7 or (i == 3 and 17 or 32) end
      local have = G.global and G.global.n or g.count
      if force or have >= limit then g.state = "leave"; G.idleT = 0 end
      return
    end
  end
end
local function dotEatenRelease()
  if G.global then
    G.global.n = G.global.n + 1
    if G.global.n >= 32 and G.ghosts[4].state == "house" then G.global = nil end
  else
    for i = 2, 4 do
      local g = G.ghosts[i]
      if g.state == "house" then g.count = g.count + 1; break end
    end
  end
end

---------------------------------------------------------------- scoring
local function addScore(n)
  local before = G.score
  G.score = G.score + n
  if before < 10000 and G.score >= 10000 then G.lives = G.lives + 1; panelRight() end
  drawScores()
end

local function frighten()
  G.combo = 0
  for _, g in ipairs(G.ghosts) do
    if g.state ~= "eyes" and g.state ~= "enter" then
      if g.state == "maze" then g.rev = true end
      if G.spec.frightT > 0 then g.fright = true end
    end
  end
  G.frightT = G.spec.frightT
end

local function eatAt(c, r)
  local k = r * MW + c
  local d = G.dots[k]
  if not d then return end
  G.dots[k] = nil
  G.left, G.eaten = G.left - 1, G.eaten + 1
  G.idleT = 0
  markTile(c, r)
  dotEatenRelease()
  if d == "o" then
    addScore(50); G.pac.stall = G.pac.stall + 3 / 60
    frighten()
  else
    addScore(10); G.pac.stall = G.pac.stall + 1 / 60
  end
  if G.eaten == 70 or G.eaten == 170 then G.fruit = 9 + rand() end
  G.elroy = G.left <= G.spec.elroy2 and 2 or (G.left <= G.spec.elroy1 and 1 or nil)
  if G.left == 0 then G.state, G.t = "clear", 0 end
end

---------------------------------------------------------------- the game loop
local function lifeLost()
  if G.lives <= 0 then
    G.state, G.t = "gameover", 0
    local newHigh = G.score > G.high
    pcall(ARC.recordPac, G.score, G.name, G.level)
    local okB, best = pcall(ACCT.pacResult, G.acct, G.score, G.level)
    G.personalBest = okB and best and G.acct ~= nil
    G.newHigh = newHigh
    return
  end
  G.lives = G.lives - 1
  resetActors()
  G.global = { n = 0 }
  G.elroyOK = G.ghosts[4].state ~= "house" and true or false
  G.state, G.t, G.first = "ready", 0, false
  panelRight()
end

local function play(dt)
  local s = G.spec
  -- scatter / chase waves (they pause while the ghosts are blue)
  if G.frightT > 0 then
    G.frightT = G.frightT - dt
    if G.frightT <= 0 then
      G.frightT = 0
      for _, g in ipairs(G.ghosts) do g.fright = false end
    end
  else
    G.waveT = G.waveT + dt
    if G.waveT >= s.waves[G.wave] then
      G.waveT, G.wave = 0, G.wave + 1
      for _, g in ipairs(G.ghosts) do if g.state == "maze" then g.rev = true end end
    end
  end
  -- Pac-Man
  local p = G.pac
  local speed = (G.frightT > 0 and s.pacF or s.pac) * BASE
  local tm = dt
  if p.stall > 0 then local u = min(p.stall, tm); p.stall, tm = p.stall - u, tm - u end
  if p.want and p.want[1] == -p.dx and p.want[2] == -p.dy and (p.dx ~= 0 or p.dy ~= 0) then
    local c, r = floor(p.x), floor(p.y)                     -- reversing is allowed anywhere between tiles
    local atC = abs(p.x - c - 0.5) < 1e-6 and abs(p.y - r - 0.5) < 1e-6
    if not atC or open(c + p.want[1], r + p.want[2]) then
      p.dx, p.dy = p.want[1], p.want[2]
      p.lx, p.ly = p.dx, p.dy
    end
  end
  local ox, oy = p.x, p.y
  advance(p, speed * tm, pacDecide)
  p.travel = p.travel + abs(p.x - ox) + abs(p.y - oy)
  eatAt(floor(p.x), floor(p.y))
  if G.state ~= "play" then return end
  -- ghosts
  G.idleT = G.idleT + dt
  if G.idleT >= s.idle then releaseNext(true) else releaseNext(false) end
  if G.ghosts[4].state ~= "house" then G.elroyOK = true end
  for _, g in ipairs(G.ghosts) do moveGhost(g, dt) end
  -- fruit
  if G.fruit then
    G.fruit = G.fruit - dt
    if G.fruit <= 0 then G.fruit = nil
    elseif abs(p.x - 14.0) < 0.8 and abs(p.y - 17.5) < 0.6 then
      local f = FRUITS[s.fruit]
      addScore(f[2]); G.fruit = nil
      G.points = { s = tostring(f[2]), x = 14.0, y = 17.5, col = C.pink, t = 2 }
    end
  end
  if G.points then G.points.t = G.points.t - dt; if G.points.t <= 0 then G.points = nil end end
  -- collisions
  for _, g in ipairs(G.ghosts) do
    if (g.state == "maze" or g.state == "leave") and abs(g.x - p.x) < 0.7 and abs(g.y - p.y) < 0.7 then
      if g.fright then
        G.combo = G.combo + 1
        local pts = ({ 200, 400, 800, 1600 })[min(G.combo, 4)]
        addScore(pts)
        g.fright, g.state = false, "eyes"
        if g.dx == 0 and g.dy == 0 then g.dx = -1 end
        G.points = { s = tostring(pts), x = g.x, y = g.y, col = C.cyan, t = 1.0 }
        G.state, G.t, G.eatenGhost = "eatpause", 0, g
        return
      else
        G.state, G.t = "dying", 0
        return
      end
    end
  end
end

local function update()
  if not G then return end
  local now_ = computer.uptime()
  local dt = clamp(now_ - lastT, 0, 0.1)
  lastT = now_
  if M or G.paused then return end
  G.clock = G.clock + dt
  G.t = (G.t or 0) + dt
  -- energizers blink
  local bo = floor(G.clock * 5) % 2 == 1
  if bo ~= G.blinkOff and G.state ~= "ready" then
    G.blinkOff = bo
    for k, d in pairs(G.dots) do if d == "o" then markTile(k % MW, floor(k / MW)) end end
  end
  local st = G.state
  if st == "ready" then
    if G.t >= (G.first and 4 or 2) then G.state, G.t, G.first = "play", 0, false end
  elseif st == "play" then
    play(dt)
  elseif st == "eatpause" then
    if G.t >= 1.0 then G.state, G.t, G.eatenGhost, G.points = "play", 0, nil, nil end
  elseif st == "dying" then
    if G.t >= 3.2 then lifeLost() end
  elseif st == "clear" then
    -- the maze flashes white (palette change: no redraw needed)
    local ph = G.t >= 1.0 and floor((G.t - 1.0) / 0.22) or -1
    if ph >= 0 and ph < 8 then
      local white = ph % 2 == 0
      pcall(rgpu.setPaletteColor, 0, white and C.white or C.wall)
      pcall(rgpu.setPaletteColor, 1, white and C.white or C.wall2)
    end
    if G.t >= 1.0 + 8 * 0.22 + 0.4 then
      pcall(rgpu.setPaletteColor, 0, C.wall); pcall(rgpu.setPaletteColor, 1, C.wall2)
      G.level = G.level + 1
      newLevel()
      G.state, G.t = "ready", 0
      drawFull()
      return
    end
  elseif st == "gameover" then
    if G.t >= 2.5 then
      G.state = "over"
      local lines = { "Score  " .. commas(G.score) .. "      Level " .. G.level,
        G.newHigh and "★ NEW HIGH SCORE ★" or ("High score  " .. commas(max(G.high, G.score)) .. (G.highWho and ("  (" .. G.highWho .. ")") or "")),
        G.personalBest and ("New personal best for " .. G.name .. "!") or (G.acct and "" or "Playing as a guest - register in the Arcade to keep your best score."),
        "" }
      modal("GAME OVER", lines, {
        { "Play again", function() newGame() end, 0x1E7A3A },
        { "Arcade", function() quit() end, C.line },
      })
      M.enter = function() M = nil; newGame() end
      return
    end
  end
  renderMaze()
  if floor(G.clock * 3.7) ~= floor((G.clock - dt) * 3.7) then textW(4, 2, 10, ((floor(G.clock * 3.7) % 2 == 0) or G.state ~= "play") and "1UP" or "", C.white, C.black) end
end

---------------------------------------------------------------- input
local KEYDIR = { [200] = { 0, -1 }, [208] = { 0, 1 }, [203] = { -1, 0 }, [205] = { 1, 0 },
                 [17] = { 0, -1 }, [31] = { 0, 1 }, [30] = { -1, 0 }, [32] = { 1, 0 } }
local function input(name, a, b)
  if not G then return end
  if name == "touch" then
    if M then hit(M.reg, floor(a), floor(b)) end
    return
  end
  if name ~= "key_down" then return end
  local code = b
  if M then
    if code == 50 and M.esc then M.esc()
    elseif (code == 28 or code == 156) and M.enter then M.enter() end
    return
  end
  if code == 50 then return menu() end
  if code == 25 then                                      -- P: pause
    if G.state == "play" or G.state == "ready" or G.paused then
      G.paused = not G.paused
      renderMaze(true)
    end
    return
  end
  local d = KEYDIR[code]
  if d then G.pac.want = d end
end

---------------------------------------------------------------- open / close
local function setPalette()
  if not savedPal then
    savedPal = {}
    for i = 0, 15 do
      local ok, c = pcall(rgpu.getPaletteColor, i)
      savedPal[i] = ok and c or nil
    end
  end
  for i = 0, 15 do pcall(rgpu.setPaletteColor, i, PAL[i + 1]) end
  gpu.invalidate()
end
local function cleanup()
  if savedPal then
    for i = 0, 15 do if savedPal[i] then pcall(rgpu.setPaletteColor, i, savedPal[i]) end end
    savedPal = nil
  end
  G, M, BG, BGPAL = nil, nil, nil, nil
  wipe(OV); wipe(CUR); wipe(PREV)
  gpu.invalidate()
end

newGame = function()
  local high, who = ARC.pacHigh()
  G = { score = 0, high = high or 0, highWho = who, lives = 2, level = 1, clock = 0, t = 0, state = "ready", first = true,
        name = ACCT.slotName(1), acct = ACCT.slot(1), fruitRow = {} }
  if G.name == "" then G.name = "Player 1" end
  newLevel()
  M = nil
  drawFull()
end

local function start()
  setPalette()
  buildBG()
  lastT = computer.uptime()
  newGame()
end

quit = function()
  cleanup()
  drawAll()
end

return {
  start = start, quit = quit, cleanup = cleanup, update = update, input = input,
  active = function() return G ~= nil end,
  busy = function() return G ~= nil and M == nil and not G.paused end,
  drawFull = function() if G then drawFull() end end,
  _G = function() return G end,
}
end)()


--------------------------------------------------------------------- CHESS
-- The chess game lives in lymchess.lua - the same file the chess head server
-- and the thinking servers run. It is loaded only while you play and freed
-- when you quit (like the Email window), so it costs no memory otherwise.
-- The engine's thinking goes out to every Lymanos Chess thinking server in
-- network range (CONFIG.CHESS_PORT); with none online this computer thinks
-- alone (slower, so weaker on the high levels).
CHESS = (function()
local mod                                   -- the game while it is open
local heard = {}                            -- thinking servers heard from: address -> { last, via }
local cards = {}
local PORT = CONFIG.CHESS_PORT or 4060
local lastPing = -1e9

local function openCards()
  cards = {}
  for addr in component.list("modem") do
    local m = component.proxy(addr)
    if m then cards[#cards + 1] = m; pcall(m.open, PORT) end
  end
end
local function ping()
  lastPing = computer.uptime()
  for _, m in ipairs(cards) do pcall(m.broadcast, PORT, "LCHESS", "PING") end
end
local function servers()
  local n = 0
  for _, w in pairs(heard) do if not w.dead and computer.uptime() - (w.last or -1e9) < 25 then n = n + 1 end end
  return n
end
local function closed()
  mod = nil
  collectgarbage()
  gpu.invalidate()
  drawAll()
end
local function stop(err)
  if mod then pcall(mod.cleanup) end
  closed()
  dialog("Chess", { "Chess stopped because of an error:", tostring(err):sub(1, 100), "The game so far was saved." }, { { "OK" } })
end
local function call(name, ...)
  if not mod then return end
  local ok, a = pcall(mod[name], ...)
  if not ok then stop(a); return end
  return a
end

local function start()
  if mod then return end
  if not filesystem.exists(CONFIG.CHESS_FILE) then
    dialog("Chess", { "Chess isn't installed: " .. CONFIG.CHESS_FILE .. " is missing.",
      "Copy lymchess.lua there - the same file the chess servers run." }, { { "OK" } })
    return
  end
  if computer.freeMemory() < 350000 then
    dialog("Chess", { "Not enough free memory to open Chess.", "Close Email or other windows and try again." }, { { "OK" } })
    return
  end
  local fn, err = loadfile(CONFIG.CHESS_FILE)
  local ok, mk
  if fn then ok, mk = pcall(fn, "module") end
  if not (fn and ok and type(mk) == "function") then
    dialog("Chess", { "Couldn't load " .. CONFIG.CHESS_FILE .. ":", tostring(err or mk):sub(1, 100),
      "(The Arcade needs the new lymchess.lua - the one with the Arcade module.)" }, { { "OK" } })
    return
  end
  if #cards == 0 then openCards() end
  local a = ACCT.slot(1)
  local email = a and a.e
  local key = email and (email:gsub("[^%w]", "_")) or "guest"
  local okM, m = pcall(mk, {
    gpu = gpu, rgpu = rgpu, modems = cards, workers = heard, arcade = true, ttShare = 0.08,
    saveFile = "/home/lymarcade_chess_" .. key .. ".dat",
    player = a and a.n or "Guest",
    onResult = function(info) return ACCT.chessResult(email, info) end,
    profile = function() return ACCT.chessProfile(email) end,
    onQuit = function() closed() end,
  })
  if not okM then
    dialog("Chess", { "Couldn't start Chess:", tostring(m):sub(1, 100) }, { { "OK" } })
    return
  end
  mod = m
  overlay = nil
  call("start")
end

return {
  init = function() openCards(); ping() end,
  start = start,
  active = function() return mod ~= nil end,
  busy = function() return mod ~= nil and call("busy") == true end,
  update = function() call("update") end,
  input = function(name, a, b, c) call("input", name, a, b, c) end,
  net = function(ev)
    if mod then call("net", ev); return end
    if ev[7] == "HELLO" then
      local before = servers()
      local w = heard[ev[3]] or {}
      heard[ev[3]] = w
      w.last, w.via, w.dead, w.busy = computer.uptime(), ev[2], false, nil
      -- a server just came online: the Chess card shows the new count
      if servers() ~= before and activeApp == "arcade" and ARC.isOpen() and not overlay and not LOCK.isLocked()
         and not POOL.active() and not PAC.active() then ARC.drawWindow() end
    end
  end,
  tick = function()
    if not mod and computer.uptime() - lastPing > (servers() == 0 and 10 or 30) then ping() end
  end,
  drawFull = function() call("drawFull") end,
  cleanup = function() if mod then pcall(mod.cleanup) end; mod = nil end,
  servers = servers,
  profile = function()
    local a = ACCT.slot(1)
    dialog("Chess Profile" .. (a and (" - " .. a.n) or ""), ACCT.chessProfile(a and a.e), { { "OK" } })
  end,
}
end)()


---------------------------------------------------------------- EMAIL: DELIVERY
-- The same mail system as Lymanos: this computer is arcade@lymanos.com. Every
-- Lymanos announces its address on MAIL_PORT, so the contact list fills
-- itself. An email goes straight to the other computer, which answers "got
-- it"; until it does, it waits in the outbox and is sent again (right away
-- when that computer comes back on). The Email window is lymemail.lua.
MAIL = (function()
local DOMAIN = "@" .. (CONFIG.MAIL_DOMAIN or "lymanos.com")
local PORT = CONFIG.MAIL_PORT
local CHUNK = 7000                  -- bytes of email per wireless packet (packets max out at 8 KB)
local dir = {}                      -- address -> { n = name, c = network card, s = last heard (real time) }
local dirDirty = false
local pending = {}                  -- { mid, to, key, n = tries, next = uptime }
local parts = {}                    -- emails arriving in pieces: mid -> { n, got, count, t }
local unread = 0
local lastHello, lastSave = -1e9, 0

local function net(fn, ...) if wlan then pcall(wlan[fn], ...) end end
local function addrOf(name)
  local s = tostring(name or ""):lower():gsub("[^%w%._%-]", "")
  if s == "" then s = "user" end
  return s .. DOMAIN
end
local function me() return addrOf(CONFIG.MAIL_USER or "arcade") end
local function myName() return CONFIG.MAIL_NAME or "Lymanos Arcade" end
local function box() return (CONFIG.MAIL_DIR or "/home/mail") .. "/" .. me():gsub("@.*$", "") .. "/" end
local function ensure()
  local d = box()
  if not filesystem.exists(d) then filesystem.makeDirectory(d) end
  return d
end
local function keyOf(mid) return (tostring(mid):gsub("[^%w%-%._]", "_"):sub(1, 64)) end
local function clean(s, n)
  s = tostring(s or ""):gsub("%c", " ")
  if n and unicode.len(s) > n then s = unicode.sub(s, 1, n) end
  return s
end
local function header(m, folder, key, rd)
  local list, files = {}, {}
  for _, a in ipairs(type(m.to) == "table" and m.to or {}) do list[#list + 1] = tostring(a) end
  for _, a in ipairs(type(m.att) == "table" and m.att or {}) do
    if type(a) == "table" then files[#files + 1] = clean(a.name, 40) end
  end
  return { k = key, mid = m.mid, f = folder, from = clean(m.from, 60), fn = clean(m.fromName, 40),
    to = clean(table.concat(list, ", "), 300), subj = clean(m.subj, 150),
    snip = clean((tostring(m.body or ""):gsub("%s+", " ")), 100), t = m.t, th = clean(m.th or m.mid, 64), rd = rd or nil,
    att = #files > 0 and clean(table.concat(files, ", "), 120) or nil }
end
local function writeMsg(key, m)
  return pcall(function()
    local f = assert(io.open(ensure() .. key .. ".msg", "w"))
    f:write(serialization.serialize(m))
    f:close()
  end)
end
local function readMsg(key)
  local s = readFile(box() .. key .. ".msg")
  if not s then return nil end
  local ok, m = pcall(serialization.unserialize, s)
  if ok and type(m) == "table" then return m end
end
local function addIndex(h)
  local f = io.open(ensure() .. "index.dat", "a")
  if not f then return false end
  f:write(serialization.serialize(h) .. "\n")
  f:close()
  return true
end
local function savePending() writeFile(ensure() .. "outbox.dat", serialization.serialize(pending)) end
local function saveDir()
  writeFile(CONFIG.MAIL_BOOK, serialization.serialize(dir))
  dirDirty = false
end

-- tell the Email window (if open) and update the taskbar / desktop badge
local function notify(what, h)
  if EMAIL and EMAIL.loaded() then EMAIL.call("onMail", what, h) end
  if running and not overlay and not LOCK.isLocked() and not POOL.active() and not PAC.active() and not CHESS.active() then
    if activeApp == nil or activeApp == "email" then drawAll() else drawTaskbar(now()); mailBadge() end
  end
end

local function load()
  unread, pending, parts = 0, {}, {}
  local f = io.open(box() .. "index.dat", "r")
  if f then
    for line in f:lines() do
      local ok, h = pcall(serialization.unserialize, line)
      if ok and type(h) == "table" and h.f == "inbox" and not h.rd then unread = unread + 1 end
    end
    f:close()
  end
  local ok, t = pcall(serialization.unserialize, readFile(box() .. "outbox.dat") or "")
  if ok and type(t) == "table" then pending = t end
  for _, p in ipairs(pending) do p.next = 0 end
end

local function hello(to)
  if to then net("send", to, PORT, "MAIL", "HI", me(), myName())
  else net("broadcast", PORT, "MAIL", "HI", me(), myName()) end
end

local function learn(addr, name, card)
  if type(addr) ~= "string" or not addr:find("@") or addr == me() then return false end
  local d = dir[addr]
  local new = not d or d.c ~= card or (name and d.n ~= clean(name, 40))
  if not d then d = {}; dir[addr] = d end
  if name then d.n = clean(name, 40) end
  d.c, d.s = card, now()
  if new then dirDirty = true end
  return new
end

local function transmit(p)
  local m = readMsg(p.key)
  if not m then return false end
  local data = serialization.serialize(m)
  local d = dir[p.to]
  local n = max(1, ceil(#data / CHUNK))
  for i = 1, n do
    local piece = data:sub((i - 1) * CHUNK + 1, i * CHUNK)
    if d and d.c then net("send", d.c, PORT, "MAIL", "MSG", p.to, m.mid, i, n, piece)
    else net("broadcast", PORT, "MAIL", "MSG", p.to, m.mid, i, n, piece) end
  end
  p.n = (p.n or 0) + 1
  p.next = computer.uptime() + min(600, 15 * 2 ^ min(p.n, 6))
  return true
end

-- an email for the Arcade: into its Inbox
local function deliver(m, card)
  local key = keyOf(m.mid)
  if filesystem.exists(box() .. key .. ".msg") then return true end      -- already here (a resend)
  m.body = tostring(m.body or ""):sub(1, (CONFIG.MAIL_MAX_KB or 16) * 1024 + 1024)
  if type(m.to) ~= "table" then m.to = {} end
  local att, room = {}, (CONFIG.MAIL_ATTACH_KB or 64) * 1024 + 1024
  for _, a in ipairs(type(m.att) == "table" and m.att or {}) do
    if type(a) == "table" and type(a.name) == "string" and type(a.data) == "string" and #a.data <= room then
      local name = a.name:gsub("[/\\:%*%?\"<>|%c]", "_"):sub(1, 60)
      if name == "" or name == "." or name == ".." then name = "attachment.txt" end
      att[#att + 1] = { name = name, data = a.data }
      room = room - #a.data
    end
  end
  m.att = #att > 0 and att or nil
  if not writeMsg(key, m) then return false end
  local h = header(m, "inbox", key, false)
  if not addIndex(h) then return false end
  unread = unread + 1
  if card then learn(m.from, m.fromName, card) end
  notify("new", h)
  return true
end

local function send(m)
  m.mid = keyOf(me():gsub("@.*$", "") .. "-" .. floor(now()) .. "-" .. math.random(4096, 65535))
  m.from, m.fromName, m.t = me(), myName(), now()
  m.th = m.th or m.mid
  local key = "s" .. m.mid
  if not writeMsg(key, m) then return nil, "Couldn't save the email - is the drive full?" end
  local h = header(m, "sent", key, true)
  if not addIndex(h) then return nil, "Couldn't save the email - is the drive full?" end
  notify("sent", h)
  local seen = {}
  for _, a in ipairs(m.to) do
    if not seen[a] then
      seen[a] = true
      if a == me() then deliver(m)
      else
        local p = { mid = m.mid, to = a, key = key, n = 0, next = 0 }
        pending[#pending + 1] = p
        transmit(p)
      end
    end
  end
  savePending()
  return h
end

local function pendingFor(mid)
  local out = {}
  for _, p in ipairs(pending) do if p.mid == mid then out[#out + 1] = p.to end end
  return out
end

local function onMessage(from, kind, a, b, c, d, e)
  if kind == "HI" then
    if learn(a, b, from) then hello(from) end                -- someone new: say hi back
    for _, p in ipairs(pending) do if p.to == a then p.next = 0 end end
  elseif kind == "MSG" then
    if a ~= me() or type(b) ~= "string" or type(c) ~= "number" or type(d) ~= "number" or type(e) ~= "string" then return end
    if d < 1 or d > 64 or c < 1 or c > d then return end
    if filesystem.exists(box() .. keyOf(b) .. ".msg") then
      net("send", from, PORT, "MAIL", "ACK", me(), b)        -- we have it: say so again
      return
    end
    local buf = parts[b] or { n = d, got = {}, count = 0, t = computer.uptime() }
    parts[b] = buf
    if not buf.got[c] then buf.got[c] = e; buf.count = buf.count + 1 end
    if buf.count >= buf.n then
      parts[b] = nil
      local ok, m = pcall(serialization.unserialize, table.concat(buf.got, "", 1, buf.n))
      if ok and type(m) == "table" and m.mid == b and deliver(m, from) then
        net("send", from, PORT, "MAIL", "ACK", me(), b)
      end
    end
  elseif kind == "ACK" then
    local hit = false
    for i = #pending, 1, -1 do
      local p = pending[i]
      if p.mid == b and p.to == a then table.remove(pending, i); hit = true end
    end
    if hit then
      savePending()
      local dd = dir[a]
      if dd then dd.c, dd.s = from, now() end
      notify("ack")
    end
  end
end

local function tick()
  local up = computer.uptime()
  if up - lastHello >= (CONFIG.MAIL_HELLO or 60) then lastHello = up; hello() end
  local gone = false
  for i = #pending, 1, -1 do
    local p = pending[i]
    if up >= (p.next or 0) and not transmit(p) then table.remove(pending, i); gone = true end
  end
  if gone then savePending() end
  for mid, buf in pairs(parts) do if up - buf.t > 120 then parts[mid] = nil end end
  if dirDirty and up - lastSave > 30 then lastSave = up; saveDir() end
end

return {
  me = me, addrOf = addrOf, box = box, keyOf = keyOf, header = header,
  readMsg = readMsg, writeMsg = writeMsg, send = send,
  directory = function() return dir end,
  unread = function() return unread end, setUnread = function(n) unread = n end,
  pendingFor = pendingFor, pendingCount = function() return #pending end,
  onMessage = onMessage, tick = tick,
  online = function() return wlan ~= nil end,
  start = function()
    local ok, t = pcall(serialization.unserialize, readFile(CONFIG.MAIL_BOOK) or "")
    if ok and type(t) == "table" then dir = t end
    load()
    lastHello = computer.uptime()
    hello()
  end,
  save = function() if dirDirty then saveDir() end end,
}
end)()

-- an app kept in its own file, loaded only while its window is open (as in Lymanos)
local function lazyApp(def)
  local mod, isOpen = nil, false
  local api
  local function unload()
    mod, isOpen = nil, false
    if activeApp == def.key then activeApp = nil end
  end
  local function failed(e)
    if mod and mod.emergency then pcall(mod.emergency) end
    unload()
    dialog(def.name, { def.name .. " stopped because of an error:", tostring(e):sub(1, 100), def.lost }, { { "OK" } })
  end
  local function call(name, ...)
    if not mod or not mod[name] then return end
    local ok, a = pcall(mod[name], ...)
    if not ok then failed(a); return end
    return a
  end
  local function load()
    if mod then return true end
    if not filesystem.exists(def.file) then
      dialog(def.name, { def.name .. " isn't installed: " .. def.file .. " is missing.",
        "Copy " .. def.fileName .. " there (or change the file name in CONFIG)." }, { { "OK" } })
      return false
    end
    if computer.freeMemory() < 160000 then
      dialog(def.name, { "Not enough free memory to open " .. def.name .. "." }, { { "OK" } })
      return false
    end
    local fn, err = loadfile(def.file)
    local ok, m
    if fn then ok, m = pcall(fn) end
    if ok and type(m) == "function" then ok, m = pcall(m, api) end
    if not (fn and ok and type(m) == "table") then
      dialog(def.name, { "Couldn't load " .. def.name .. ":", tostring(err or m):sub(1, 100) }, { { "OK" } })
      return false
    end
    mod = m
    return true
  end
  api = {
    K = K, W = W, H = H, WX = WX, WY = WY, WW = WW, WH = WH,
    text = text, fill = fill, textW = textW, fit = fit, bevel = bevel, titleBar = titleBar,
    groupBox = groupBox, button = button, dialog = dialog, popupMenu = popupMenu,
    minimize = function() activeApp = nil; drawAll() end,
    close = function() unload(); drawAll() end,
    now = now, clockOK = function() return clockOK end, toEastern = toEastern, h12 = h12,
    playerName = function() return CONFIG.MAIL_NAME or "Lymanos Arcade" end,
    unicode = unicode, filesystem = filesystem, computer = computer, component = component,
    serialization = serialization,
  }
  for k, v in pairs(def.api or {}) do api[k] = v end
  return {
    open = function()
      if load() then isOpen = true; activeApp = def.key; call("opened") end
    end,
    isOpen = function() return isOpen end,
    loaded = function() return mod ~= nil end,
    unload = function() if mod and mod.emergency then pcall(mod.emergency) end; unload() end,
    call = call,
    drawWindow = function() call("draw") end,
    touch = function(x, y, b) return call("touch", x, y, b) end,
    scroll = function(x, y, d) call("scroll", x, y, d) end,
    key = function(ch, code) call("key", ch, code) end,
    clipboard = function(s) call("clipboard", s) end,
    emergency = function() if mod and mod.emergency then pcall(mod.emergency) end end,
  }
end

EMAIL = lazyApp({
  key = "email", name = "Email", file = CONFIG.EMAIL_FILE, fileName = "lymemail.lua",
  lost = "The email you were writing (if any) was saved in Drafts.",
  api = { mail = MAIL, config = { maxKB = CONFIG.MAIL_MAX_KB, attachKB = CONFIG.MAIL_ATTACH_KB },
          openInNotepad = function() dialog("Email", { "The Arcade has no Notepad: the file was saved, open it",
            "on a Lymanos computer." }, { { "OK" } }) end },
})


---------------------------------------------------------------- ARCADE ACCOUNTS
-- One account per person: an arcade name (shown in games) and their Lymanos
-- email. It keeps their tickets, pool wins / losses (against people and each
-- CPU level), and Pac-Man high score. New accounts confirm their email with a
-- 6-digit code the Arcade sends them (Settings > Arcade can turn that off).
ACCT = (function()
local D = { acc = {}, pend = {} }    -- acc[email] = account; pend[email] = { n = name, c = code, t = sent, tries }
local LEVELS = { "Easy", "Medium", "Hard" }
local RESERVED = { guest = true, cpu = true, ["player 1"] = true, ["player 2"] = true, arcade = true }

do
  local ok, t = pcall(serialization.unserialize, readFile(CONFIG.ACCOUNTS_FILE) or "")
  if ok and type(t) == "table" then
    if type(t.acc) == "table" then D.acc = t.acc end
    if type(t.pend) == "table" then D.pend = t.pend end
  end
end
-- written to a .tmp file first, then swapped in: a crash mid-save never loses tickets
local function save()
  local tmp = CONFIG.ACCOUNTS_FILE .. ".tmp"
  if not writeFile(tmp, serialization.serialize(D)) then return false end
  if filesystem.exists(CONFIG.ACCOUNTS_FILE) then filesystem.remove(CONFIG.ACCOUNTS_FILE) end
  filesystem.rename(tmp, CONFIG.ACCOUNTS_FILE)
  return true
end
local function fresh(a)                                    -- fill in anything an older account file lacks
  a.tix, a.earned = a.tix or 0, a.earned or 0
  a.pw, a.pl = a.pw or 0, a.pl or 0
  a.cw, a.cl = a.cw or { 0, 0, 0 }, a.cl or { 0, 0, 0 }
  a.ph, a.pg, a.plv = a.ph or 0, a.pg or 0, a.plv or 0
  local c = a.ch or {}                                     -- chess: per level won / lost / drawn, rating, last games
  a.ch = c
  c.w, c.l, c.d = c.w or { 0, 0, 0, 0, 0, 0 }, c.l or { 0, 0, 0, 0, 0, 0 }, c.d or { 0, 0, 0, 0, 0, 0 }
  c.asW, c.asB = c.asW or { 0, 0, 0 }, c.asB or { 0, 0, 0 }
  c.r, c.g, c.streak, c.best, c.last = c.r or 1000, c.g or 0, c.streak or 0, c.best or 0, c.last or {}
  c.peak = c.peak or c.r
  return a
end
for _, a in pairs(D.acc) do fresh(a) end

local function list(sortBy)
  local out = {}
  for _, a in pairs(D.acc) do out[#out + 1] = a end
  if sortBy == "tix" then
    table.sort(out, function(a, b) if a.tix ~= b.tix then return a.tix > b.tix end return a.n:lower() < b.n:lower() end)
  else
    table.sort(out, function(a, b) return a.n:lower() < b.n:lower() end)
  end
  return out
end
local function get(email) return email and D.acc[email] or nil end
local function byName(n)
  n = tostring(n or ""):lower()
  for _, a in pairs(D.acc) do if a.n:lower() == n then return a end end
end

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function checkName(n)
  n = trim(n)
  if n == "" then return nil, "Type the name you want to play as." end
  if #n > 14 then return nil, "Names can be at most 14 letters." end
  if not n:match("^[%w %-_%.']+$") then return nil, "Use letters, numbers, spaces and - _ . ' only." end
  if RESERVED[n:lower()] or n:lower():find("^cpu") then return nil, "\"" .. n .. "\" is reserved - pick another name." end
  if byName(n) then return nil, "Someone already plays as " .. n .. "." end
  return n
end
local function checkEmail(e)
  e = trim(e):lower()
  local dom = "@" .. (CONFIG.MAIL_DOMAIN or "lymanos.com")
  if e == "" then return nil, "Type your Lymanos email (name" .. dom .. ")." end
  if not e:find("@") then e = e .. dom end
  if not e:match("^[%w%._%-]+@[%w%.%-]+$") or e:sub(-#dom) ~= dom then return nil, "That isn't a Lymanos email (name" .. dom .. ")." end
  if e == MAIL.me() then return nil, "That's the Arcade's own address." end
  if D.acc[e] then return nil, e .. " already has an account (" .. D.acc[e].n .. ")." end
  return e
end

local function rewardFor(level) return tonumber(SETTINGS[({ "tixEasy", "tixMedium", "tixHard" })[level] or ""]) or 0 end

local function welcome(a)
  MAIL.send({ to = { a.e }, subj = "Welcome to the Lymanos Arcade, " .. a.n .. "!", body = table.concat({
    "Hi " .. a.n .. ",",
    "",
    "Your arcade account is ready. Pick \"" .. a.n .. "\" under PLAYERS in the Arcade and",
    "everything you play is kept on your account: wins and losses, high scores and tickets.",
    "",
    "Tickets right now:",
    "  Beat the pool CPU on Easy     " .. commas(rewardFor(1)) .. " tickets",
    "  Beat the pool CPU on Medium   " .. commas(rewardFor(2)) .. " tickets",
    "  Beat the pool CPU on Hard     " .. commas(rewardFor(3)) .. " tickets",
    "",
    "See you in the game room!",
    "- " .. (CONFIG.MAIL_NAME or "Lymanos Arcade") .. " (" .. MAIL.me() .. ")",
  }, "\n") })
end

local function create(name, email)
  local a = fresh({ n = name, e = email, t = now() })
  D.acc[email] = a
  D.pend[email] = nil
  save()
  pcall(welcome, a)
  return a
end

-- step 1 of signing up: checks, then either a code by email or the account at once
local function start(name, email)
  local n, err = checkName(name)
  if not n then return nil, err, "name" end
  local e, err2 = checkEmail(email)
  if not e then return nil, err2, "email" end
  for k, p in pairs(D.pend) do                             -- the name is being held for someone else's code
    if k ~= e and p.n:lower() == n:lower() and now() - (p.t or 0) < (CONFIG.CODE_HOURS or 24) * 3600 then
      return nil, n .. " is waiting for a code at another address - pick another name.", "name"
    end
  end
  if not SETTINGS.confirmEmail or not MAIL.online() then
    return "done", create(n, e)
  end
  local p = D.pend[e]
  if p and p.n == n and now() - (p.t or 0) < (CONFIG.CODE_HOURS or 24) * 3600 then
    return "code", e, "again"                               -- a code is already on its way
  end
  local code = string.format("%06d", math.random(0, 999999))
  D.pend[e] = { n = n, c = code, t = now(), tries = 0 }
  save()
  local h, serr = MAIL.send({ to = { e }, subj = "Your Lymanos Arcade code: " .. code, body = table.concat({
    "Hi " .. n .. ",",
    "",
    "Someone (hopefully you) is signing up for the Lymanos Arcade with this address.",
    "",
    "    Your code:  " .. code,
    "",
    "Type it in the Arcade's sign-up window. It's good for " .. (CONFIG.CODE_HOURS or 24) .. " hours.",
    "If this wasn't you, just ignore this email - no account is made without the code.",
    "",
    "- " .. (CONFIG.MAIL_NAME or "Lymanos Arcade") .. " (" .. MAIL.me() .. ")",
  }, "\n") })
  if not h then return nil, serr or "Couldn't send the code.", "email" end
  return "code", e
end
local function resend(email)
  local p = D.pend[email]
  if not p then return nil, "Start again: no sign-up is waiting for " .. tostring(email) .. "." end
  D.pend[email] = nil
  return start(p.n, email)
end
-- step 2: the code from the email
local function confirm(email, code)
  local p = D.pend[email]
  if not p then return nil, "That sign-up has expired - start again." end
  if now() - (p.t or 0) > (CONFIG.CODE_HOURS or 24) * 3600 then D.pend[email] = nil; save(); return nil, "That code has expired - press Resend." end
  if (p.tries or 0) >= 5 then return nil, "Too many wrong codes - press Resend for a new one." end
  if trim(code) ~= p.c then
    p.tries = (p.tries or 0) + 1
    save()
    return nil, "That's not the code (" .. (5 - p.tries) .. " tries left)."
  end
  if D.acc[email] then return nil, email .. " already has an account." end
  if byName(p.n) then return nil, "Someone took the name " .. p.n .. " meanwhile - start again." end
  return create(p.n, email)
end
local function pendingName(email) local p = D.pend[email]; return p and p.n end

-- the players picked in the Arcade (SETTINGS.p1 / p2 hold an account's email)
local function slot(i)
  local e = SETTINGS["p" .. i]
  return type(e) == "string" and D.acc[e] or nil
end
local function slotName(i)
  local a = slot(i)
  return a and a.n or ("Player " .. i)
end
local function setSlot(i, email)
  local other = i == 1 and 2 or 1
  if email and SETTINGS["p" .. other] == email then SETTINGS["p" .. other] = SETTINGS["p" .. i] end
  SETTINGS["p" .. i] = email
  saveSettings()
end

-- a finished pool rack. a1 / a2 = the accounts playing (nil = guest or the CPU),
-- winner = 1 or 2, level = the CPU's level (nil: two people).
-- Returns the tickets the winner earned and their account.
local function poolResult(a1, a2, winner, level)
  local acc = { a1 and D.acc[a1.e], a2 and D.acc[a2.e] }
  local w, l = acc[winner], acc[3 - winner]
  local earned = 0
  if level then
    local person = acc[1]                                  -- vs the CPU the person is always player 1
    if person then
      if winner == 1 then
        person.cw[level] = person.cw[level] + 1
        earned = rewardFor(level)
        person.tix, person.earned = person.tix + earned, person.earned + earned
      else
        person.cl[level] = person.cl[level] + 1
      end
    end
  else
    if w then w.pw = w.pw + 1 end
    if l then l.pl = l.pl + 1 end
  end
  save()
  return earned, w
end
local function pacResult(a, score, level)
  a = a and D.acc[a.e]
  if not a then return false end
  a.pg = a.pg + 1
  local best = score > a.ph
  if best then a.ph, a.plv = score, level end
  save()
  return best
end

-- CHESS ------------------------------------------------------------------------
-- The rating is an estimate: each engine level counts as a fixed rating and the
-- player's number moves by the usual chess (Elo) formula after every game.
local CH_LEVELS = { "Beginner", "Easy", "Medium", "Hard", "Expert", "Maximum" }
local CH_ELO = { 600, 900, 1200, 1450, 1650, 1800 }
local CH_WHY = { mate = "checkmate", stalemate = "stalemate", fifty = "50-move rule", repetition = "repetition",
                 material = "too few pieces", forfeit = "forfeit", abandoned = "abandoned" }
local function chessTotals(c)
  local w, l, d = 0, 0, 0
  for i = 1, 6 do w, l, d = w + c.w[i], l + c.l[i], d + c.d[i] end
  return w, l, d
end
-- a finished chess game; returns the line the game-over window shows
local function chessResult(email, info)
  local a = email and D.acc[email]
  if not a then return "Playing as a guest - pick your account under PLAYERS to keep a Chess Profile." end
  local c = fresh(a).ch
  local lv = max(1, min(6, tonumber(info.level) or 1))
  local res = info.result
  local k = res == "win" and 1 or (res == "loss" and 2 or 3)
  if k == 1 then c.w[lv] = c.w[lv] + 1; c.streak = c.streak + 1; if lv > c.best then c.best = lv end
  elseif k == 2 then c.l[lv] = c.l[lv] + 1; c.streak = 0
  else c.d[lv] = c.d[lv] + 1; c.streak = 0 end
  local side = info.color == 1 and c.asB or c.asW
  side[k] = side[k] + 1
  c.g = c.g + 1
  local old = c.r
  local expect = 1 / (1 + 10 ^ ((CH_ELO[lv] - c.r) / 400))
  local score = k == 1 and 1 or (k == 3 and 0.5 or 0)
  c.r = floor(c.r + (c.g <= 10 and 40 or 24) * (score - expect) + 0.5)
  if c.r > c.peak then c.peak = c.r end
  table.insert(c.last, 1, { t = now(), res = k, lv = lv, col = info.color, mv = info.moves, why = info.reason })
  while #c.last > 6 do table.remove(c.last) end
  save()
  local w, l, d = chessTotals(c)
  local diff = c.r - old
  return a.n .. "'s rating: " .. commas(c.r) .. " (" .. (diff >= 0 and "+" or "") .. diff .. ")   ·   record "
    .. w .. "-" .. l .. "-" .. d .. (c.streak >= 2 and ("   ·   " .. c.streak .. " wins in a row!") or "")
end
local function chessLine(a)                                -- one line for the cards and the stats window
  local c = fresh(a).ch
  if c.g == 0 then return "no games yet" end
  local w, l, d = chessTotals(c)
  return "rating " .. commas(c.r) .. "  ·  " .. w .. "-" .. l .. "-" .. d
end
-- the lines of the Chess Profile window
local function chessProfile(email)
  local a = email and D.acc[email]
  if not a then
    return { "No Chess Profile: you're playing as a guest.", "",
      "Pick your account as Player 1 under PLAYERS in the Arcade (or Register),",
      "and every game you finish is kept on your profile.", "" }
  end
  local c = fresh(a).ch
  local w, l, d = chessTotals(c)
  local out = { a.n .. "   <" .. a.e .. ">", "" }
  if c.g == 0 then
    out[#out + 1] = "No chess games yet - press PLAY on the Chess card."
    out[#out + 1] = ""
    out[#out + 1] = "Rating (estimate): " .. commas(c.r) .. " to start with."
    out[#out + 1] = ""
    return out
  end
  local pct = floor((w + d / 2) / c.g * 100 + 0.5)
  out[#out + 1] = "Rating (estimate):  " .. commas(c.r) .. "        best " .. commas(c.peak)
  out[#out + 1] = "Games: " .. c.g .. "      Won " .. w .. "  ·  Lost " .. l .. "  ·  Drawn " .. d .. "      (" .. pct .. "% score)"
  out[#out + 1] = string.format("As White: %d-%d-%d      As Black: %d-%d-%d      (won-lost-drawn)",
    c.asW[1], c.asW[2], c.asW[3], c.asB[1], c.asB[2], c.asB[3])
  out[#out + 1] = "Win streak: " .. c.streak .. "      Hardest level beaten: " .. (c.best > 0 and CH_LEVELS[c.best] or "none yet")
  out[#out + 1] = ""
  out[#out + 1] = string.format("%-12s %5s %5s %6s", "LEVEL", "WON", "LOST", "DRAWN")
  for i = 1, 6 do
    if c.w[i] + c.l[i] + c.d[i] > 0 then
      out[#out + 1] = string.format("%-12s %5d %5d %6d", CH_LEVELS[i], c.w[i], c.l[i], c.d[i])
    end
  end
  out[#out + 1] = ""
  out[#out + 1] = "LAST GAMES"
  for _, g in ipairs(c.last) do
    local when = ""
    if g.t and g.t > 1e9 then local e = toEastern(g.t); when = string.format("%02d/%02d  ", e.month, e.day) end
    out[#out + 1] = when .. ({ "Won  ", "Lost ", "Drawn" })[g.res] .. "  vs " .. (CH_LEVELS[g.lv] or "?") .. " as "
      .. (g.col == 1 and "Black" or "White") .. "  ·  " .. (g.mv or 0) .. " moves  ·  " .. (CH_WHY[g.why] or tostring(g.why or ""))
  end
  out[#out + 1] = ""
  out[#out + 1] = "The rating is an estimate: each engine level counts as a fixed rating."
  return out
end

local function setTickets(email, n)
  local a = D.acc[email]
  if not a then return end
  a.tix = max(0, floor(n))
  save()
end
local function remove(email)
  D.acc[email] = nil
  if SETTINGS.p1 == email then SETTINGS.p1 = nil end
  if SETTINGS.p2 == email then SETTINGS.p2 = nil end
  saveSettings(); save()
end
local function record(a)                                   -- one line about an account
  local cw, cl = 0, 0
  for i = 1, 3 do cw, cl = cw + a.cw[i], cl + a.cl[i] end
  return a.pw + cw, a.pl + cl
end

return {
  list = list, get = get, byName = byName, start = start, resend = resend, confirm = confirm,
  pendingName = pendingName, slot = slot, slotName = slotName, setSlot = setSlot,
  poolResult = poolResult, pacResult = pacResult, setTickets = setTickets, remove = remove,
  record = record, rewardFor = rewardFor, levels = LEVELS,
  chessResult = chessResult, chessProfile = chessProfile, chessLine = chessLine,
  count = function() local n = 0; for _ in pairs(D.acc) do n = n + 1 end; return n end,
}
end)()


----------------------------------------------------------------- ARCADE
-- The game room window: game cards (8-Ball Pool + coming soon), player names
-- and the win table. Games themselves run full screen (POOL above).
ARC = (function()
local C = { bg = 0x140A26, neon = 0xFF3EDB, cyan = 0x22D3FF, gold = 0xFFC83D, dim = 0x8A7FA8, text = 0xEDE7FF,
            card = 0x24163F, lock = 0x1A1230, green = 0x1E9C4A, field = 0x0E0820, btn = 0x3A2A5A, fieldOn = 0x2A1E00 }
local V = { open = true, reg = {}, focus = nil, input = "", msg = nil, phase = 0 }
local STATS = { racks = 0, wins = {}, last = nil, pac = { games = 0, top = {} } }
local X0, X1 = WX + 1, WX + WW - 2
local BW = X1 - X0 + 1

do
  local f = io.open(CONFIG.STATS_FILE, "r")
  if f then
    local raw = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, raw)
    if ok and type(t) == "table" and type(t.pool) == "table" then
      STATS.racks = tonumber(t.pool.racks) or 0
      if type(t.pool.wins) == "table" then STATS.wins = t.pool.wins end
      STATS.last = t.pool.last
    end
    if ok and type(t) == "table" and type(t.pac) == "table" then
      STATS.pac.games = tonumber(t.pac.games) or 0
      if type(t.pac.top) == "table" then STATS.pac.top = t.pac.top end
    end
  end
end
local function saveStats()
  local f = io.open(CONFIG.STATS_FILE, "w")
  if f then f:write(serialization.serialize({ pool = { racks = STATS.racks, wins = STATS.wins, last = STATS.last },
                                              pac = STATS.pac })); f:close() end
end
-- Pac-Man: games played and the top 5 scores (name, score, level)
local function recordPac(score, name, level)
  local P = STATS.pac
  P.games = P.games + 1
  if score > 0 then
    P.top[#P.top + 1] = { n = name, s = score, l = level }
    table.sort(P.top, function(a, b) return a.s > b.s end)
    while #P.top > 5 do table.remove(P.top) end
  end
  saveStats()
end
local function pacHigh()
  local t = STATS.pac.top[1]
  if t then return t.s, t.n end
  return 0, nil
end
local function recordWin(winner, loser)
  STATS.racks = STATS.racks + 1
  STATS.wins[winner] = (STATS.wins[winner] or 0) + 1
  STATS.last = winner .. " beat " .. tostring(loser)
  saveStats()
end
local function leaders(n)
  local list = {}
  for name, w in pairs(STATS.wins) do list[#list + 1] = { name, w } end
  table.sort(list, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
  local out = {}
  for i = 1, min(n, #list) do out[i] = list[i] end
  return out
end

local function visible() return activeApp == "arcade" and not overlay and not LOCK.isLocked() and not POOL.active() and not PAC.active() and not CHESS.active() end

-- chasing marquee lights along the top and bottom of the room
local function marquee(row)
  for x = X0, X1 do
    local k = (x + V.phase) % 6
    text(x, row, k == 0 and "●" or (k == 3 and "•" or " "), k == 0 and C.gold or C.neon, C.bg)
  end
end

local function poolArt(x, row)
  local cv = newCanvas(40, 20, C.card)
  local wood, felt, pk = 0x6B3A1A, 0x1E9150, 0x000000
  for py = 1, 20 do
    for px = 1, 40 do
      local edge = px <= 3 or px >= 38 or py <= 3 or py >= 18
      cset(cv, px, py, edge and (((px + py) % 7 == 0) and 0x5A2E12 or wood) or felt)
    end
  end
  for _, c in ipairs({ { 1, 1 }, { 40, 1 }, { 1, 20 }, { 40, 20 } }) do cset(cv, c[1], c[2], C.card) end
  for _, p in ipairs({ { 3, 3 }, { 37, 3 }, { 3, 17 }, { 37, 17 }, { 20, 2 }, { 20, 18 } }) do
    cset(cv, p[1], p[2], pk); cset(cv, p[1] + 1, p[2], pk); cset(cv, p[1], p[2] + 1, pk); cset(cv, p[1] + 1, p[2] + 1, pk)
  end
  for _, d in ipairs({ 9, 14, 26, 31 }) do cset(cv, d, 2, 0xE9DDBE); cset(cv, d, 19, 0xE9DDBE) end
  local cols = { 0xF2C200, 0x1C4FD0, 0xE02424, 0x6A2AA8, 0xFF7A10, 0x0E8C3A, 0x8A1C1C }
  local k = 0
  for r = 0, 4 do
    for j = 0, r do
      k = k + 1
      local c = (r == 2 and j == 1) and 0x000000 or cols[(k - 1) % 7 + 1]
      cset(cv, 25 + r * 2, 11 + (j - r / 2) * 2, c)
    end
  end
  cset(cv, 11, 11, 0xF4F0E2); cset(cv, 12, 11, 0xF4F0E2)
  cline(cv, 2, 16, 9, 12, 0xDDBA80)
  cset(cv, 10, 12, 0x2C6FB5)
  for xx = 13, 22, 2 do cset(cv, xx, 11, 0x9A9A9A) end
  crender(cv, x, row)
end

local function pacArt(x, row)
  local cv = newCanvas(40, 20, 0x000000)
  local blue, light = 0x2121DE, 0x9A9AFF
  for px = 1, 40 do cset(cv, px, 1, blue); cset(cv, px, 20, blue); cset(cv, px, 2, light); cset(cv, px, 19, light) end
  for py = 1, 20 do cset(cv, 1, py, blue); cset(cv, 40, py, blue); cset(cv, 2, py, light); cset(cv, 39, py, light) end
  for _, b in ipairs({ { 6, 5, 10, 7 }, { 14, 5, 26, 7 }, { 30, 5, 34, 7 }, { 6, 13, 16, 15 }, { 24, 13, 34, 15 } }) do
    for px = b[1], b[3] do cset(cv, px, b[2], blue); cset(cv, px, b[4], blue) end
    for py = b[2], b[4] do cset(cv, b[1], py, blue); cset(cv, b[3], py, blue) end
  end
  for px = 5, 36, 3 do cset(cv, px, 10, 0xFFB8AE) end
  for px = 5, 36, 6 do cset(cv, px, 3, 0xFFB8AE); cset(cv, px, 17, 0xFFB8AE) end
  cset(cv, 4, 17, 0xFFB8AE); cset(cv, 5, 16, 0xFFB8AE); cset(cv, 5, 18, 0xFFB8AE); cset(cv, 6, 17, 0xFFB8AE)
  -- Pac-Man chasing the dots, four ghosts behind
  for py = -2, 2 do for px = -2, 2 do
    if px * px + py * py <= 5 and not (px > 0 and math.abs(py) <= px - 0) then cset(cv, 12 + px, 10 + py, 0xFFFF00) end
  end end
  for i, c in ipairs({ 0xFF0000, 0xFFB8FF, 0x00FFFF, 0xFFB852 }) do
    local gx = 20 + i * 4
    for py = 8, 12 do for px = gx - 1, gx + 1 do if not (py == 8 and px ~= gx) and not (py == 12 and px == gx) then cset(cv, px, py, c) end end end
    cset(cv, gx - 1, 9, 0xFFFFFF); cset(cv, gx + 1, 9, 0xFFFFFF)
  end
  crender(cv, x, row)
end

-- a little chess board and a big king for the Chess card
local KING_ART = { ".....oo.....", "....oooo....", ".....oo.....", "..oooooooo..", ".oxxxooxxxo.", ".oxxxxxxxxo.",
                   "..oxxxxxxo..", "...oooooo...", "....oxxo....", "...oxxxxo...", "..oxxxxxxo..", "..oooooooo.." }
local function chessArt(x, row)
  local cv = newCanvas(40, 20, C.card)
  for py = 3, 18 do for px = 3, 18 do                       -- an 8 x 8 board, 2 x 2 pixels a square
    cset(cv, px, py, (floor((px - 3) / 2) + floor((py - 3) / 2)) % 2 == 0 and 0xEAE9D2 or 0x4B7399)
  end end
  for _, p in ipairs({ { 5, 3, 0x1C1C1C }, { 11, 5, 0x1C1C1C }, { 13, 9, 0x1C1C1C }, { 7, 11, 0xFAFAFA }, { 9, 15, 0xFAFAFA }, { 15, 17, 0xFAFAFA } }) do
    cset(cv, p[1], p[2], p[3]); cset(cv, p[1] + 1, p[2], p[3]); cset(cv, p[1], p[2] + 1, p[3]); cset(cv, p[1] + 1, p[2] + 1, p[3])
  end
  for py = 3, 18 do for px = 22, 37 do cset(cv, px, py, 0x4B7399) end end   -- a big white king on a blue square
  for yy = 1, 12 do
    for xx = 1, 12 do
      local c = KING_ART[yy]:sub(xx, xx)
      if c == "o" then cset(cv, 23 + xx, 4 + yy, 0x333333)
      elseif c == "x" then cset(cv, 23 + xx, 4 + yy, KING_ART[yy]:sub(xx + 1, xx + 1) == "o" and 0xC9CED4 or 0xFAFAFA) end
    end
  end
  crender(cv, x, row)
end

local function lockedArt(x, row)
  local cv = newCanvas(40, 20, C.lock)
  for py = 2, 19 do for px = 2, 39 do if (px + py) % 4 == 0 then cset(cv, px, py, 0x221838) end end end
  crender(cv, x, row)
  FONT.draw(1, "?", x + 17, row + 3, C.dim, function() return C.lock end, 0, 0x0E0820)
end

-- the sign-up window ---------------------------------------------------------
-- V.su = { step = "form" | "code" | "done", name, email, code, focus, err, info, acct }
local function openSignup()
  V.su = { step = "form", name = "", email = "", code = "", focus = "name" }
  activeApp, V.open = "arcade", true
end
local function suField(id, x, y, w, value, hint)
  local su = V.su
  local on = su.focus == id
  local s = value
  if on then s = s .. "_" end
  if unicode.len(s) > w - 2 then s = unicode.sub(s, -(w - 2)) end
  if value == "" and not on then textW(x, y, w, " " .. (hint or ""), C.dim, C.field)
  else textW(x, y, w, " " .. s, on and C.gold or C.text, on and C.fieldOn or C.field) end
  region(V.reg, x, y, w, 1, function() su.focus = id; ARC.drawWindow() end)
end
local function suButton(x, y, w, label, col, fn)
  fill(x, y, w, 3, col)
  textW(x, y + 1, w, label, col == C.btn and C.text or 0xFFFFFF, col, "center")
  region(V.reg, x, y, w, 3, fn)
end
local function suSubmit()
  local su = V.su
  su.err, su.info = nil, nil
  local ok, r, a, b = pcall(ACCT.start, su.name, su.email)
  if not ok then su.err = "Something went wrong: " .. tostring(r):sub(1, 60); return end
  if not r then su.err, su.focus = a, b or su.focus
  elseif r == "done" then su.step, su.acct = "done", a
  else
    su.step, su.email, su.code, su.focus = "code", a, "", "code"
    su.info = b == "again" and "A code was already sent to this address - check Email (or press Resend)." or nil
  end
end
local function suConfirm()
  local su = V.su
  su.err, su.info = nil, nil
  local ok, a, err = pcall(ACCT.confirm, su.email, su.code)
  if not ok then a, err = nil, "Something went wrong: " .. tostring(a):sub(1, 60) end
  if a then su.step, su.acct = "done", a else su.err = err; su.code = "" end
end
local function drawSignup()
  local su = V.su
  if not su then return end
  region(V.reg, WX, WY + 3, WW, WH - 4, function() end)      -- clicks outside the window do nothing
  local w, h = 84, 25
  local x, y = X0 + floor((BW - w) / 2), WY + 8
  fill(x, y, w, h, C.card)
  text(x, y, "╔" .. string.rep("═", w - 2) .. "╗", C.neon, C.card)
  for r = y + 1, y + h - 2 do text(x, r, "║", C.neon, C.card); text(x + w - 1, r, "║", C.neon, C.card) end
  text(x, y + h - 1, "╚" .. string.rep("═", w - 2) .. "╝", C.neon, C.card)
  textW(x + 2, y, w - 4, " ✚  J O I N   T H E   A R C A D E ", C.gold, C.card, "center")
  local L, cw = x + 4, w - 8
  if su.step == "form" then
    textW(L, y + 2, cw, "One account per player: your wins, high scores and tickets are kept on it.", C.text, C.card)
    textW(L, y + 4, 30, "ARCADE NAME", C.cyan, C.card)
    suField("name", L, y + 5, 36, su.name, "the name you play as")
    textW(L + 38, y + 5, cw - 38, "shown in games, up to 14 letters", C.dim, C.card)
    textW(L, y + 7, 30, "LYMANOS EMAIL", C.cyan, C.card)
    suField("email", L, y + 8, 36, su.email, "you@" .. (CONFIG.MAIL_DOMAIN or "lymanos.com"))
    local codes = SETTINGS.confirmEmail and MAIL.online()
    textW(L + 38, y + 8, cw - 38, codes and "we'll email you a code" or "your Lymanos email address", C.dim, C.card)
    if not MAIL.online() and SETTINGS.confirmEmail then
      textW(L, y + 10, cw, "This Arcade has no network card, so the email can't be checked: the account is made at once.", C.dim, C.card)
    end
    textW(L, y + 12, cw, su.err or su.info or "", su.err and 0xFF5050 or C.gold, C.card)
    suButton(L, y + 15, 24, codes and "SEND MY CODE" or "CREATE ACCOUNT", C.green, function() suSubmit(); ARC.drawWindow() end)
    suButton(L + 26, y + 15, 16, "CANCEL", C.btn, function() V.su = nil; ARC.drawWindow() end)
    textW(L, y + 20, cw, "Already a member? Close this and pick your name under PLAYERS.", C.dim, C.card)
    textW(L, y + 21, cw, "Tab / Enter move between the boxes.", C.dim, C.card)
  elseif su.step == "code" then
    textW(L, y + 2, cw, "We emailed a 6-digit code to " .. su.email .. ".", C.text, C.card)
    textW(L, y + 3, cw, "Open Email on your Lymanos computer and type the code here.", C.text, C.card)
    local waiting = false
    for _ in pairs(MAIL.directory()) do end
    if not MAIL.directory()[su.email] then waiting = true end
    textW(L, y + 4, cw, waiting and "(Your Lymanos hasn't been seen yet - the email waits in the Arcade's outbox until it's on.)"
      or "(It usually arrives within a few seconds.)", C.dim, C.card)
    textW(L, y + 6, 30, "CODE", C.cyan, C.card)
    suField("code", L, y + 7, 14, su.code, "______")
    textW(L + 16, y + 7, cw - 16, "for " .. (ACCT.pendingName(su.email) or "?") .. "  (good for " .. (CONFIG.CODE_HOURS or 24) .. " hours)", C.dim, C.card)
    textW(L, y + 10, cw, su.err or su.info or "", su.err and 0xFF5050 or C.gold, C.card)
    suButton(L, y + 15, 20, "CONFIRM", C.green, function() suConfirm(); ARC.drawWindow() end)
    suButton(L + 22, y + 15, 20, "RESEND CODE", C.btn, function()
      local ok, r, a = pcall(ACCT.resend, su.email)
      if not ok then r, a = nil, "Something went wrong: " .. tostring(r):sub(1, 60) end
      if r == "code" then su.info, su.err = "A new code is on its way.", nil
      elseif r == "done" then su.step, su.acct = "done", a
      else su.err = a end
      ARC.drawWindow()
    end)
    suButton(L + 44, y + 15, 16, "CANCEL", C.btn, function() V.su = nil; ARC.drawWindow() end)
    textW(L, y + 20, cw, "Closed this by mistake? Register again with the same name and email.", C.dim, C.card)
  else
    local a = su.acct
    local ww = FONT.width(1, "WELCOME!", 1)
    FONT.draw(1, "WELCOME!", x + floor((w - ww) / 2), y + 2, C.neon, function() return C.card end, 1, 0x5A1050)
    textW(L, y + 9, cw, a.n .. ", you're in the arcade!  (" .. a.e .. ")", C.gold, C.card, "center")
    textW(L, y + 11, cw, "Pick yourself as a player and everything you play is kept on your account.", C.text, C.card, "center")
    textW(L, y + 12, cw, "Beat the pool CPU for tickets: Easy " .. commas(ACCT.rewardFor(1)) .. ", Medium " .. commas(ACCT.rewardFor(2))
      .. ", Hard " .. commas(ACCT.rewardFor(3)) .. ".", C.dim, C.card, "center")
    textW(L, y + 13, cw, "A welcome email is on its way to you.", C.dim, C.card, "center")
    local e = a.e
    suButton(L + 2, y + 16, 24, "PLAY AS PLAYER 1", C.green, function() ACCT.setSlot(1, e); V.su = nil; ARC.drawWindow() end)
    suButton(L + 28, y + 16, 24, "PLAY AS PLAYER 2", C.green, function() ACCT.setSlot(2, e); V.su = nil; ARC.drawWindow() end)
    suButton(L + 54, y + 16, 18, "CLOSE", C.btn, function() V.su = nil; ARC.drawWindow() end)
  end
end

local function statsDialog(a)
  if not a then return end
  local cpu = {}
  for i = 1, 3 do cpu[i] = ACCT.levels[i] .. " " .. a.cw[i] .. "-" .. a.cl[i] end
  local joined = ""
  if a.t and a.t > 1e9 then local e = toEastern(a.t); joined = string.format("%d/%d/%d", e.month, e.day, e.year) end
  dialog("Arcade Account - " .. a.n, {
    a.n .. "   <" .. a.e .. ">" .. (joined ~= "" and ("   member since " .. joined) or ""),
    "",
    "Tickets:        " .. commas(a.tix) .. "   (" .. commas(a.earned) .. " won in all)",
    "Pool vs people: " .. a.pw .. " wins, " .. a.pl .. " losses",
    "Pool vs CPU:    " .. table.concat(cpu, "   ") .. "   (wins-losses)",
    "Pac-Man:        best " .. commas(a.ph) .. (a.plv > 0 and (" (level " .. a.plv .. ")") or "") .. ",  " .. a.pg .. " games",
    "Chess:          " .. ACCT.chessLine(a) .. "  (won-lost-drawn)",
  }, { { "OK" } })
end

-- a player box: click to pick an account (or Guest)
local function playerChip(i, x, y)
  local a = ACCT.slot(i)
  local col = i == 1 and C.cyan or C.neon
  textW(x, y, 22, " " .. (a and a.n or "Guest") .. " ", a and C.text or C.dim, C.field)
  text(x + 20, y, "▾ ", col, C.field)
  textW(x + 23, y, 18, a and (commas(a.tix) .. " tickets") or "no tickets", a and C.gold or C.dim, C.bg)
  region(V.reg, x, y, 22, 1, function()
    local items = {}
    for _, acc in ipairs(ACCT.list()) do
      local e = acc.e
      items[#items + 1] = { acc.n .. string.rep(" ", max(1, 16 - #acc.n)) .. commas(acc.tix) .. " tickets",
        function() ACCT.setSlot(i, e) end }
    end
    items[#items + 1] = { "Guest (no account)", function() ACCT.setSlot(i, nil) end }
    items[#items + 1] = { "-" }
    if a then items[#items + 1] = { "Stats for " .. a.n .. "...", function() statsDialog(a) end } end
    items[#items + 1] = { "Register a new account...", function() openSignup() end }
    popupMenu(x, y + 1, items)
  end)
end

local function drawWindow()
  V.reg = {}
  bevel(WX, WY, WW, WH, "raised", K.desk, K.face)
  titleBar(WX + 1, WY + 1, WW - 2, "◆ Arcade - Game Room", true)
  local bx = WX + WW - 12
  text(bx, WY + 1, " _ ", K.black, K.face)
  text(bx + 3, WY + 1, " □ ", K.black, K.face)
  text(bx + 7, WY + 1, " X ", K.black, K.face)
  region(V.reg, bx, WY + 1, 3, 1, function() activeApp = nil; drawAll() end)
  region(V.reg, bx + 7, WY + 1, 3, 1, function() V.open, V.focus = false, nil; activeApp = nil; drawAll() end)
  fill(WX + 1, WY + 2, WW - 2, 1, K.face)
  text(WX + 2, WY + 2, " Game ", K.black, K.face)
  text(WX + 8, WY + 2, " Help ", K.black, K.face)
  region(V.reg, WX + 2, WY + 2, 6, 1, function()
    popupMenu(WX + 2, WY + 3, {
      { "Play 8-Ball Pool", function() POOL.start() end },
      { "Play Pac-Man", function() PAC.start() end },
      { "Play Chess", function() CHESS.start() end },
      { "Chess profile...", function() CHESS.profile() end },
      { "Swap players", function() SETTINGS.p1, SETTINGS.p2 = SETTINGS.p2, SETTINGS.p1; saveSettings() end },
      { "Register an account...", function() openSignup() end },
      { "Reset win table...", function()
          dialog("Reset Win Table", { "Forget every rack played and every player's wins?" }, {
            { "Reset", function() STATS.racks, STATS.wins, STATS.last = 0, {}, nil; saveStats() end }, { "Cancel" } })
        end },
      { "-" },
      { "Close Arcade", function() V.open = false; activeApp = nil end },
    })
  end)
  region(V.reg, WX + 8, WY + 2, 6, 1, function()
    popupMenu(WX + 8, WY + 3, { { "About the Arcade...", function()
      dialog("About the Arcade", {
        "Games run full screen and only while they're open (nothing runs in the background).",
        "8-Ball Pool: 2 players on this screen, WPA-style rules, ball in hand, called 8,",
        "follow / draw / english, 3D rolling balls. M in a game opens its menu.",
        "Chess: you vs the Lymanos engine; it thinks on the chess servers (port " .. CONFIG.CHESS_PORT .. ").",
        "Accounts: Register (top right) with an arcade name and your Lymanos email. Tickets,",
        "wins / losses and high scores are kept per account. The Arcade's email is " .. MAIL.me() .. ".",
      }, { { "OK" } })
    end } })
  end)

  local top, bot = WY + 3, WY + WH - 3
  fill(X0, top, BW, bot - top + 1, C.bg)
  marquee(top)
  marquee(bot)
  -- title
  local tw = FONT.width(1, "ARCADE", 2)
  FONT.draw(1, "ARCADE", X0 + floor((BW - tw) / 2), top + 1, C.neon, function() return C.bg end, 2, 0x5A1050)
  textW(X0, top + 8, BW, "★   G A M E   R O O M   ★", C.cyan, C.bg, "center")
  -- top right: sign up; top left: who has the most tickets
  fill(X1 - 25, top + 2, 22, 3, C.neon)
  textW(X1 - 25, top + 3, 22, "✚  R E G I S T E R", C.field, C.neon, "center")
  region(V.reg, X1 - 25, top + 2, 22, 3, function() openSignup(); ARC.drawWindow() end)
  local nAcc = ACCT.count()
  textW(X1 - 25, top + 5, 22, nAcc .. (nAcc == 1 and " member" or " members"), C.dim, C.bg, "center")
  textW(X0 + 3, top + 2, 34, "TICKET LEADERS", C.cyan, C.bg)
  local lead = ACCT.list("tix")
  for k = 1, 3 do
    local e = lead[k]
    textW(X0 + 3, top + 2 + k, 34, e and string.format("%d. %-14s %11s", k, e.n, commas(e.tix)) or (k == 1 and "   no members yet" or ""),
      k == 1 and C.gold or C.dim, C.bg)
  end

  -- game cards
  local cw, gap = 44, 3
  local cx0 = X0 + floor((BW - (3 * cw + 2 * gap)) / 2)
  local cy = top + 10
  for i = 1, 3 do
    local x = cx0 + (i - 1) * (cw + gap)
    local live = true
    local col = live and C.card or C.lock
    fill(x, cy, cw, 24, col)
    text(x, cy, string.rep("▀", cw), live and C.neon or C.btn, col)
    if i == 2 then
      pacArt(x + 2, cy + 1)
      textW(x, cy + 11, cw, "P A C - M A N", C.gold, col, "center")
      textW(x + 2, cy + 13, cw - 4, "The arcade classic: 4 ghosts with their", C.text, col)
      textW(x + 2, cy + 14, cw - 4, "own personalities, energizers, fruit,", C.dim, col)
      textW(x + 2, cy + 15, cw - 4, "and faster levels.  Arrows / WASD.", C.dim, col)
      local top = STATS.pac.top
      textW(x + 2, cy + 16, cw - 4, "HIGH SCORES", C.cyan, col)
      for k = 1, 3 do
        local e = top[k]
        textW(x + 2, cy + 16 + k, cw - 4, e and string.format("%d. %-14s %9s  L%d", k, e.n, commas(e.s), e.l or 1)
          or (k == 1 and "   no scores yet" or ""), k == 1 and C.gold or C.dim, col)
      end
      fill(x + 6, cy + 20, cw - 12, 3, C.green)
      textW(x + 6, cy + 21, cw - 12, "▶   P L A Y", 0xFFFFFF, C.green, "center")
      region(V.reg, x + 6, cy + 20, cw - 12, 3, function() PAC.start() end)
      region(V.reg, x, cy + 1, cw, 10, function() PAC.start() end)
    elseif i == 3 then
      chessArt(x + 2, cy + 1)
      textW(x, cy + 11, cw, "C H E S S", C.gold, col, "center")
      textW(x + 2, cy + 13, cw - 4, "You vs the Lymanos engine, 6 levels from", C.text, col)
      textW(x + 2, cy + 14, cw - 4, "Beginner to Maximum. It thinks on the", C.dim, col)
      textW(x + 2, cy + 15, cw - 4, "chess servers over the network.", C.dim, col)
      local n = CHESS.servers()
      textW(x + 2, cy + 16, cw - 4, n > 0 and ("● " .. n .. " thinking server" .. (n == 1 and "" or "s") .. " online")
        or "● no thinking servers - it thinks alone", n > 0 and 0x3FE06A or C.dim, col)
      local a = ACCT.slot(1)
      textW(x + 2, cy + 17, cw - 4, a and (a.n .. ": " .. ACCT.chessLine(a)) or "Guest - pick Player 1 to keep a profile", C.cyan, col)
      fill(x + 2, cy + 20, 19, 3, C.green)
      textW(x + 2, cy + 21, 19, "▶  P L A Y", 0xFFFFFF, C.green, "center")
      region(V.reg, x + 2, cy + 20, 19, 3, function() CHESS.start() end)
      fill(x + 22, cy + 20, cw - 24, 3, C.btn)
      textW(x + 22, cy + 21, cw - 24, "CHESS PROFILE", C.text, C.btn, "center")
      region(V.reg, x + 22, cy + 20, cw - 24, 3, function() CHESS.profile() end)
      region(V.reg, x, cy + 1, cw, 10, function() CHESS.start() end)
    elseif live then
      poolArt(x + 2, cy + 1)
      textW(x, cy + 11, cw, "8 - B A L L   P O O L", C.gold, col, "center")
      textW(x + 2, cy + 13, cw - 4, "Classic 8-ball with WPA-style rules.", C.text, col)
      textW(x + 2, cy + 14, cw - 4, "2 players or vs the CPU · called 8", C.dim, col)
      textW(x + 2, cy + 15, cw - 4, "Spin, power and a ghost-ball guide.", C.dim, col)
      -- mode: 2 players / vs CPU, and the CPU's level
      local vs = (SETTINGS.poolMode or 1) == 2
      textW(x + 2, cy + 16, 20, "2 PLAYERS", vs and C.dim or C.field, vs and C.btn or C.neon, "center")
      textW(x + 22, cy + 16, 20, "VS CPU", vs and C.field or C.dim, vs and C.neon or C.btn, "center")
      region(V.reg, x + 2, cy + 16, 20, 1, function() SETTINGS.poolMode = 1; saveSettings(); ARC.drawWindow() end)
      region(V.reg, x + 22, cy + 16, 20, 1, function() SETTINGS.poolMode = 2; saveSettings(); ARC.drawWindow() end)
      local lv = POOL.levels[SETTINGS.poolCPU or 2] or "Medium"
      textW(x + 2, cy + 17, 12, "CPU level:", vs and C.text or C.dim, col)
      text(x + 14, cy + 17, " ◄ ", vs and C.text or C.dim, C.btn)
      textW(x + 17, cy + 17, 10, lv, vs and C.gold or C.dim, col, "center")
      text(x + 27, cy + 17, " ► ", vs and C.text or C.dim, C.btn)
      local function lvStep(d)
        SETTINGS.poolCPU = ((SETTINGS.poolCPU or 2) - 1 + d) % 3 + 1
        SETTINGS.poolMode = 2
        saveSettings(); ARC.drawWindow()
      end
      region(V.reg, x + 14, cy + 17, 3, 1, function() lvStep(-1) end)
      region(V.reg, x + 27, cy + 17, 3, 1, function() lvStep(1) end)
      local top3 = leaders(2)
      local parts = {}
      for k, l in ipairs(top3) do parts[k] = l[1] .. " " .. l[2] end
      textW(x + 2, cy + 18, cw - 4, commas(STATS.racks) .. " racks" .. (#parts > 0 and ("  ·  " .. table.concat(parts, " · ")) or "  ·  no winners yet"),
        C.dim, col)
      fill(x + 6, cy + 20, cw - 12, 3, C.green)
      textW(x + 6, cy + 21, cw - 12, "▶   P L A Y", 0xFFFFFF, C.green, "center")
      region(V.reg, x + 6, cy + 20, cw - 12, 3, function() POOL.start() end)
      region(V.reg, x, cy + 1, cw, 10, function() POOL.start() end)
    else
      lockedArt(x + 2, cy + 1)
      textW(x, cy + 11, cw, "C O M I N G   S O O N", C.dim, col, "center")
      textW(x + 2, cy + 13, cw - 4, "More games are on their way to", C.dim, col, "center")
      textW(x + 2, cy + 14, cw - 4, "the game room.", C.dim, col, "center")
      fill(x + 6, cy + 20, cw - 12, 3, C.btn)
      textW(x + 6, cy + 21, cw - 12, "LOCKED", C.dim, C.btn, "center")
    end
  end

  -- players
  local py = cy + 25
  textW(X0 + 4, py, 10, "PLAYERS", C.cyan, C.bg)
  textW(X0 + 14, py, 3, "P1", C.cyan, C.bg)
  playerChip(1, X0 + 17, py)
  textW(X0 + 59, py, 4, "vs", C.dim, C.bg, "center")
  textW(X0 + 64, py, 3, "P2", C.neon, C.bg)
  if (SETTINGS.poolMode or 1) == 2 then
    textW(X0 + 67, py, 22, " CPU (" .. (POOL.levels[SETTINGS.poolCPU or 2] or "Medium") .. ")  pool", C.neon, C.field)
    textW(X0 + 90, py, 18, "Pac-Man, Chess: P1", C.dim, C.bg)
  else
    playerChip(2, X0 + 67, py)
  end
  text(X0 + 110, py, " ⇄ Swap ", C.text, C.btn)
  region(V.reg, X0 + 110, py, 8, 1, function()
    SETTINGS.p1, SETTINGS.p2 = SETTINGS.p2, SETTINGS.p1; saveSettings(); ARC.drawWindow()
  end)
  textW(X0 + 4, py + 1, BW - 8, "Click a player to pick an account (or Guest). Guests don't earn tickets; Pac-Man and Chess are played by Player 1.",
    C.dim, C.bg)

  -- status bar
  local sy = WY + WH - 2
  fill(WX + 1, sy, WW - 2, 1, K.face)
  textW(WX + 2, sy, 96, V.msg or "Games run full screen. M in a game opens its menu; Quit brings you back here.", K.black, K.face)
  text(WX + 99, sy, "│", K.sh, K.face)
  textW(WX + 100, sy, 42, commas(STATS.racks) .. " racks played", K.black, K.face)
  V.msg = nil
  drawSignup()
end

-- typing in the sign-up window
local SU_ORDER = { name = "email", email = "name" }
local SU_PAT = { name = "[%w %-_%.']", email = "[%w%._%-@]", code = "%d" }
local SU_MAX = { name = 14, email = 40, code = 6 }
local function key(ch, code)
  local su = V.su
  if not su or not su.focus then return end
  local id = su.focus
  if code == 28 or code == 156 then
    if su.step == "code" then suConfirm()
    elseif id == "name" then su.focus = "email"
    else suSubmit() end
  elseif code == 15 then
    if su.step == "form" then su.focus = SU_ORDER[id] or "name" end
  elseif code == 14 then su[id] = unicode.sub(su[id], 1, -2)
  elseif ch and ch >= 32 and ch < 127 then
    local c = string.char(ch)
    if c:match(SU_PAT[id]) and #su[id] < SU_MAX[id] then su[id] = su[id] .. c end
  else return end
  drawWindow()
end

local lastTick = 0
local function tick()
  if not visible() then return end
  V.phase = (V.phase + 1) % 6
  marquee(WY + 3)
  marquee(WY + WH - 3)
end

return {
  drawWindow = function() drawWindow() end, key = key, tick = tick, recordWin = recordWin,
  regions = function() return V.reg end,
  isOpen = function() return V.open end,
  open = function() V.open = true; activeApp = "arcade" end,
  focus = function() return V.su ~= nil and V.su.focus ~= nil end,
  blur = function() return false end,
  openSignup = function() openSignup() end,
  stats = function() return { racks = STATS.racks, leaders = leaders(3), pacGames = STATS.pac.games } end,
  recordPac = recordPac, pacHigh = pacHigh,
}
end)()


------------------------------------------------------------ LOCK SCREEN
-- Start > Lock, or automatically after SETTINGS.lockMins idle minutes
-- (never while a game is open). Uses the overlay so apps keep running.
LOCK = (function()
local F1, F2 = FONT.F1, FONT.F2
local F1W, F1H, F2W, F2H = 6, 12, 12, 20
local F2CH = "0123456789:"
local STYLES = {      -- name, top color, bottom color, accent
  { "Midnight", 0x070B1E, 0x3B1E66, 0xA9B8FF },
  { "Aurora",   0x03161A, 0x0E5A55, 0x7CF5D0 },
  { "Sunset",   0x1E0B33, 0x9A4A3A, 0xFFC98A },
  { "Slate",    0x14171B, 0x46505E, 0xD0D8E2 },
  { "Ember",    0x120606, 0x5A1E0A, 0xFFB07A },
  { "Pool: Empty",    0x0F6430, 0x1E9150, 0xE9DDBE, pool = "empty" },
  { "Pool: Racked",   0x0F6430, 0x1E9150, 0xE9DDBE, pool = "racked" },
  { "Pool: Mid-game", 0x0F6430, 0x1E9150, 0xE9DDBE, pool = "mess" },
}
local poolSeed, poolShown = 1, false
local locked, lastKey, lastDay = false, nil, nil
local lastActivity = computer.uptime()

local function style() return STYLES[SETTINGS.lockStyle] or STYLES[1] end
local function grad(py) local s = style(); return lerp(s[2], s[3], max(0, min(1, (py - 1) / 99))) end
local function rowBg(r) return grad(r * 2) end

-- draws text in one of the bitmap fonts; x0 = screen column, row0 = screen row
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
  -- clear the clock band first (width changes, e.g. 9:59 -> 10:00)
  for r = 6, 17 do bg(rowBg(r)); fg(grad(r * 2 - 1)); gpu.fill(1, r, W, 1, "▀") end
  bigText(F2, F2W, F2H, 3, F2CH, ts, x0, 7, 0xFFFFFF)
  if ap then small(ap, x0 + tw + 3, 7, style()[4]) end
end

local function statusLine(t)
  local parts = {}
  local st = ARC.stats()
  parts[#parts + 1] = "Arcade: " .. commas(st.racks) .. " racks played"
  if MAIL.unread() > 0 then parts[#parts + 1] = "Email: " .. MAIL.unread() .. " new" end
  if st.leaders[1] then parts[#parts + 1] = "top: " .. st.leaders[1][1] .. " (" .. st.leaders[1][2] .. ")" end
  local free = computer.freeMemory()
  parts[#parts + 1] = string.format("RAM %dK free", floor(free / 1024))
  local s = table.concat(parts, "   ·   ")
  textW(W - 71, 49, 70, s, style()[4], rowBg(49), "right")
end

local function unlock()
  if poolShown then poolShown = false; POOL.lockEnd() end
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
  if style().pool then
    -- the whole screen is a pool table; click anywhere (or Enter) to unlock
    POOL.lockArt(style().pool, poolSeed)
    poolShown = true
    region(overlay.regions, 1, 1, W, H, unlock)
    return
  end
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
  -- round "account" picture with your initial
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
  -- the letter sits on the circle color, so draw it over a canvas of that color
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
  -- Unlock button
  local bw = 24
  local bx = floor((W - bw) / 2) + 1
  for r = 43, 45 do fill(bx, r, bw, 1, lerp(rowBg(r), 0xFFFFFF, r == 44 and 0.22 or 0.12)) end
  textW(bx, 44, bw, "Unlock  ▸", 0xFFFFFF, lerp(rowBg(44), 0xFFFFFF, 0.22), "center")
  region(overlay.regions, bx, 43, bw, 3, unlock)
  text(3, 49, "Press Enter or click Unlock", lerp(acc, rowBg(49), 0.35), rowBg(49))
  statusLine(t)
end

local function lock()
  if locked or POOL.active() or PAC.active() or CHESS.active() then return end
  poolSeed = math.random(1, 2147483646)          -- a new mid-game table each time
  locked = true
  lockedFlag = true
  draw()
end

-- once per second while locked
local function tick(t)
  if style().pool then return end                -- the table needs no clock updates
  local e = toEastern(t)
  local key = e.hour * 60 + e.min
  if key ~= lastKey then
    if e.day ~= lastDay or floor(key / 60) ~= floor((lastKey or 0) / 60) then draw()
    else lastKey = key; drawTime(e) end
  end
  statusLine(t)
end

-- a small preview of a style (Settings)
local function preview(x, y, w, h, i)
  local s = STYLES[i] or STYLES[1]
  if s.pool then return POOL.lockPreview(x, y, w, h, s.pool) end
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
local saved = nil       -- "Saved" flash text
local FX = 36           -- field / control column
local tab = "general"   -- "general" | "arcade"
local accSel, accScroll = nil, 0
local NUMERIC = { tixEasy = true, tixMedium = true, tixHard = true, acctTix = true }

local function idxOf(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
  return 1
end
local function step(list, v, d) return list[(idxOf(list, v) - 1 + d) % #list + 1] end

local function changed(msg) saveSettings(); saved = msg or "Saved"; drawAll() end

local function setUser(n)
  n = n:gsub("^%s+", ""):gsub("%s+$", "")
  SETTINGS.userName = (n ~= "") and n or nil
  PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or "Player"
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

local L, R = 18, 88
local ALIST_Y, ALIST_ROWS = 8, 16
local function drawFields()
  if tab == "general" then
    field("user", L + FX - 18, 7, 28, PLAYER_NAME)
    field("system", L + FX - 18, 9, 28, SETTINGS.systemName or "Lymanos Arcade")
  else
    field("tixEasy", L + FX - 18, 7, 14, commas(SETTINGS.tixEasy or 0))
    field("tixMedium", L + FX - 18, 8, 14, commas(SETTINGS.tixMedium or 0))
    field("tixHard", L + FX - 18, 9, 14, commas(SETTINGS.tixHard or 0))
    local a = accSel and ACCT.get(accSel)
    if a then field("acctTix", R + 16, 37, 14, commas(a.tix)) end
  end
end

local function drawTabs()
  fill(WX + 1, WY + 2, WW - 2, 1, K.face)
  local x = WX + 2
  for _, t in ipairs({ { "general", "General" }, { "arcade", "Arcade" } }) do
    local on = tab == t[1]
    local s = " " .. t[2] .. " "
    text(x, WY + 2, s, on and K.white or K.black, on and K.navy or K.face)
    region(regions, x, WY + 2, #s, 1, function() tab, focus, input = t[1], nil, ""; drawAll() end)
    x = x + #s + 1
  end
end

local function drawGeneral()
  local LWd, RWd = 66, 66
  -- your name & system
  groupBox(L - 2, 5, LWd + 2, 9, "Name")
  label(L, 7, "Your name:")
  label(L, 9, "System name:")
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
  note(L, 21, LWd - 2, "Used on the taskbar and the lock screen.")

  -- about
  groupBox(L - 2, 24, LWd + 2, 19, "About This Computer")
  local total, free = computer.totalMemory(), computer.freeMemory()
  local st = ARC.stats()
  local rows = {
    { "System:", tostring(SETTINGS.systemName or "Lymanos Arcade") .. "  (Lymanos Arcade 1.0)" },
    { "User:", tostring(PLAYER_NAME) },
    { "Memory:", string.format("%d K used of %d K", floor((total - free) / 1024), floor(total / 1024)) },
    { "Games:", "8-Ball Pool, Pac-Man, Chess" },
    { "Members:", ACCT.count() .. " arcade accounts,  " .. commas(st.racks) .. " pool racks" },
    { "Settings file:", CONFIG.SETTINGS_FILE },
    { "Accounts:", CONFIG.ACCOUNTS_FILE },
  }
  for i, r in ipairs(rows) do
    label(L, 25 + i, r[1])
    textW(L + FX - 18, 25 + i, LWd - FX + 16, r[2], K.black, K.face)
  end
  note(L, 33, LWd - 2, "Settings save automatically. CONFIG at the top of")
  note(L, 34, LWd - 2, "lymarcade.lua holds the file names and email setup.")
  button(regions, L, 38, 24, "Reset to defaults", function()
    dialog("Reset Settings", { "Put every setting back to its default?",
      "(Accounts, tickets and the win table are not touched.)" }, {
      { "Yes", function()
          SETTINGS.userName, SETTINGS.systemName, SETTINGS.lockMins, SETTINGS.lockStyle = nil, "Lymanos Arcade", 30, 1
          SETTINGS.clock24, SETTINGS.desk = false, 4
          SETTINGS.poolGuide, SETTINGS.poolCloth, SETTINGS.poolBreak, SETTINGS.poolMode, SETTINGS.poolCPU = 1, 1, 1, 1, 2
          SETTINGS.tixEasy, SETTINGS.tixMedium, SETTINGS.tixHard, SETTINGS.confirmEmail = 10, 500, 5000, true
          K.desk = DESK_COLORS[4][2]
          PLAYER_NAME = CONFIG.PLAYER_NAME or "Player"
          saveSettings(); saved = "Settings reset"
        end },
      { "No" } })
  end)

  -- lock screen
  groupBox(R - 2, 5, RWd + 2, 17, "Lock Screen")
  label(R, 7, "Lock after:")
  local m = SETTINGS.lockMins or 0
  cycler(R + FX - 18, 7, 22, m == 0 and "Never" or (m .. " min idle"), function(d)
    SETTINGS.lockMins = step(LOCK_MINS, m, d); LOCK.poke(); changed()
  end)
  label(R, 9, "Style:")
  cycler(R + FX - 18, 9, 22, LOCK.styleName(SETTINGS.lockStyle), function(d)
    SETTINGS.lockStyle = ((SETTINGS.lockStyle or 1) - 1 + d) % LOCK.styleCount + 1; changed()
  end)
  LOCK.preview(R + FX - 15, 11, 22, 5, SETTINGS.lockStyle)
  note(R, 17, RWd - 2, (LOCK.styleName(SETTINGS.lockStyle):sub(1, 4) == "Pool") and "Click anywhere to unlock. Never locks during a game."
    or "It never locks while a game is open.")
  button(regions, R, 18, 20, "Lock Now", function() LOCK.lock() end)

  -- email
  groupBox(R - 2, 23, RWd + 2, 20, "Email")
  local erows = {
    { "Address:", MAIL.me() },
    { "Shown as:", CONFIG.MAIL_NAME or "Lymanos Arcade" },
    { "Network:", MAIL.online() and ("network card " .. wlan.address:sub(1, 8) .. (wlan.isWireless() and " (wireless)" or " (wired)"))
                  or "no network card - email can't be sent" },
    { "Port:", tostring(CONFIG.MAIL_PORT) },
    { "Unread:", tostring(MAIL.unread()) },
    { "Outbox:", MAIL.pendingCount() .. " waiting to send" },
    { "Window:", CONFIG.EMAIL_FILE .. (filesystem.exists(CONFIG.EMAIL_FILE) and "" or "  (missing!)") },
  }
  for i, r in ipairs(erows) do
    label(R, 24 + i, r[1])
    textW(R + FX - 18, 24 + i, RWd - FX + 16, r[2], K.black, K.face)
  end
  note(R, 33, RWd - 2, "Sign-up codes and welcome emails are sent from here.")
  note(R, 34, RWd - 2, "Copy lymemail.lua from a Lymanos to " .. CONFIG.EMAIL_FILE .. ".")
  button(regions, R, 38, 20, "Open Email", function() EMAIL.open(); drawAll() end)
end

local function drawArcade()
  local LWd, RWd = 66, 66
  -- tickets
  groupBox(L - 2, 5, LWd + 2, 10, "Ticket Rewards")
  label(L, 7, "Beat Easy CPU:")
  label(L, 8, "Beat Medium CPU:")
  label(L, 9, "Beat Hard CPU:")
  textW(L + FX - 2, 7, 30, "tickets  (8-Ball Pool)", K.sh, K.face)
  textW(L + FX - 2, 8, 30, "tickets", K.sh, K.face)
  textW(L + FX - 2, 9, 30, "tickets", K.sh, K.face)
  note(L, 11, LWd - 2, "Click a number, type a new one, press Enter.")
  note(L, 12, LWd - 2, "Only a registered player 1 earns them. Pac-Man: coming.")
  note(L, 13, LWd - 2, "Changes count from the next game won.")

  -- sign-ups
  groupBox(L - 2, 16, LWd + 2, 7, "Sign-ups")
  label(L, 18, "Email code:")
  cycler(L + FX - 18, 18, 22, SETTINGS.confirmEmail and "On (recommended)" or "Off", function()
    SETTINGS.confirmEmail = not SETTINGS.confirmEmail; changed()
  end)
  note(L, 20, LWd - 2, "On: new members type a code emailed to their Lymanos,")
  note(L, 21, LWd - 2, "so nobody signs up with someone else's address.")

  -- pool
  groupBox(L - 2, 24, LWd + 2, 19, "8-Ball Pool")
  label(L, 26, "Aim guide:")
  cycler(L + FX - 18, 26, 19, POOL.guides[SETTINGS.poolGuide or 1], function(d)
    SETTINGS.poolGuide = ((SETTINGS.poolGuide or 1) - 1 + d) % 3 + 1; changed()
  end)
  label(L, 27, "Pool cloth:")
  local cl = POOL.cloths()
  cycler(L + FX - 18, 27, 19, (cl[SETTINGS.poolCloth or 1] or cl[1])[1], function(d)
    SETTINGS.poolCloth = ((SETTINGS.poolCloth or 1) - 1 + d) % #cl + 1; changed()
  end)
  fill(L + FX + 7, 27, 4, 1, (cl[SETTINGS.poolCloth or 1] or cl[1])[3])
  label(L, 28, "Next break:")
  cycler(L + FX - 18, 28, 19, (SETTINGS.poolBreak or 1) == 1 and "Alternate" or "Winner breaks", function()
    SETTINGS.poolBreak = (SETTINGS.poolBreak or 1) == 1 and 2 or 1; changed()
  end)
  label(L, 30, "Opponent:")
  cycler(L + FX - 18, 30, 19, (SETTINGS.poolMode or 1) == 2 and "CPU" or "2nd player", function()
    SETTINGS.poolMode = (SETTINGS.poolMode or 1) == 2 and 1 or 2; changed()
  end)
  label(L, 31, "CPU level:")
  cycler(L + FX - 18, 31, 19, POOL.levels[SETTINGS.poolCPU or 2] or "Medium", function(d)
    SETTINGS.poolCPU = ((SETTINGS.poolCPU or 2) - 1 + d) % 3 + 1; changed()
  end)
  note(L, 33, LWd - 2, "Vs CPU, player 1 plays. The same choices are on the")
  note(L, 34, LWd - 2, "Arcade's pool card.")
  button(regions, L, 38, 24, "Open Arcade", function() ARC.open(); drawAll() end)

  -- accounts
  groupBox(R - 2, 5, RWd + 2, 38, "Accounts")
  local list = ACCT.list()
  textW(R, 6, RWd - 2, string.format("%-16s %11s  %9s  %9s", "NAME", "TICKETS", "POOL W-L", "PAC BEST"), K.sh, K.face)
  accScroll = max(0, min(accScroll, #list - ALIST_ROWS))
  for i = 1, ALIST_ROWS do
    local a = list[accScroll + i]
    local y = ALIST_Y + i - 1
    if a then
      local w, l = ACCT.record(a)
      local on = a.e == accSel
      textW(R, y, RWd - 2, string.format(" %-15s %11s  %9s  %9s", a.n, commas(a.tix), w .. "-" .. l, commas(a.ph)),
        on and K.white or K.black, on and K.navy or K.white)
      local e = a.e
      region(regions, R, y, RWd - 2, 1, function() accSel = (accSel == e) and nil or e; focus = nil; drawAll() end)
    else
      textW(R, y, RWd - 2, i == 1 and #list == 0 and " No accounts yet - players register in the Arcade." or "", K.sh, K.white)
    end
  end
  if #list > ALIST_ROWS then
    note(R, ALIST_Y + ALIST_ROWS, RWd - 2, (accScroll + 1) .. "-" .. min(#list, accScroll + ALIST_ROWS) .. " of " .. #list .. "  (scroll)")
  end
  local a = accSel and ACCT.get(accSel)
  local y = 26
  if not a then
    note(R, y, RWd - 2, "Click an account to see it, change its tickets or remove it.")
  else
    local cpu = {}
    for i = 1, 3 do cpu[i] = ACCT.levels[i]:sub(1, 1) .. " " .. a.cw[i] .. "-" .. a.cl[i] end
    local rows = {
      { "Name:", a.n },
      { "Email:", a.e },
      { "Tickets won:", commas(a.earned) .. " in all" },
      { "Pool vs people:", a.pw .. " wins, " .. a.pl .. " losses" },
      { "Pool vs CPU:", table.concat(cpu, "   ") },
      { "Pac-Man:", "best " .. commas(a.ph) .. (a.plv > 0 and (" (level " .. a.plv .. ")") or "") .. ", " .. a.pg .. " games" },
      { "Chess:", ACCT.chessLine(a) .. "  (won-lost-drawn)" },
    }
    for i, r in ipairs(rows) do
      textW(R, y + i - 1, 16, r[1], K.black, K.face)
      textW(R + 16, y + i - 1, RWd - 18, r[2], K.black, K.face)
    end
    textW(R, 37, 16, "Tickets now:", K.black, K.face)
    note(R + 32, 37, RWd - 34, "click, type, Enter")
    local e, n = a.e, a.n
    button(regions, R, 39, 22, "Remove account", function()
      dialog("Remove Account", { "Remove " .. n .. " (" .. e .. ")?",
        "Their tickets, wins and scores are deleted. They can register again later." }, {
        { "Remove", function() ACCT.remove(e); accSel = nil; saved = n .. " was removed." end }, { "Cancel" } })
    end)
    button(regions, R + 24, 39, 22, "Email them", function()
      EMAIL.open()
      if EMAIL.loaded() then EMAIL.call("compose", e) end
      drawAll()
    end)
  end
end

local function drawWindow()
  bevel(WX, WY, WW, WH, "raised", K.desk, K.face)
  titleBar(WX + 1, WY + 1, WW - 2, "▣ Settings - " .. tostring(SETTINGS.systemName or "Lymanos Arcade"), true)
  local bx = WX + WW - 12
  text(bx, WY + 1, " _ ", K.black, K.face)
  text(bx + 3, WY + 1, " □ ", K.black, K.face)
  text(bx + 7, WY + 1, " X ", K.black, K.face)
  region(regions, bx, WY + 1, 3, 1, function() activeApp = nil; drawAll() end)
  region(regions, bx + 7, WY + 1, 3, 1, function() closeSettings() end)
  drawTabs()
  if tab == "general" then drawGeneral() else drawArcade() end
  drawFields()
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
      SETTINGS.systemName = (v ~= "") and v or "Lymanos Arcade"
      changed("System name saved")
    elseif NUMERIC[id] then
      local n = tonumber((v:gsub("[,%s]", "")))
      if not n then drawAll(); return end
      n = max(0, min(999999999, floor(n)))
      if id == "acctTix" then
        local a = accSel and ACCT.get(accSel)
        if a then ACCT.setTickets(a.e, n); changed(a.n .. " now has " .. commas(n) .. " tickets.") end
      else
        SETTINGS[id] = n
        changed("Reward saved: " .. commas(n) .. " tickets.")
      end
    end
  elseif code == 1 then focus, input = nil, ""; drawFields()
  elseif code == 14 then input = input:sub(1, -2); drawFields()
  elseif ch and ch >= 32 and ch < 127 then
    local c = string.char(ch)
    if NUMERIC[focus] then
      if c:match("%d") and #input < 9 then input = input .. c; drawFields() end
    elseif c:match("[%w %-_%.']") and #input < 16 then input = input .. c; drawFields() end
  end
end

local function scroll(x, y, dir)
  if tab == "arcade" and x >= R and y >= ALIST_Y and y < ALIST_Y + ALIST_ROWS then
    accScroll = max(0, accScroll - dir)
    drawAll()
  end
end

return {
  drawWindow = drawWindow, key = key, drawFields = drawFields, scroll = scroll,
  focus = function(v) if v == false then focus, input = nil, "" end return focus ~= nil end,
}
end)()

local settingsOpenFlag = false
openSettings = function() settingsOpenFlag = true; activeApp = "settings" end
closeSettings = function() settingsOpenFlag = false; SET.focus(false); activeApp = nil; drawAll() end
settingsOpen = function() return settingsOpenFlag end

drawAll = function(keepOverlay)
  if POOL.active() then POOL.drawFull(); return end
  if PAC.active() then PAC.drawFull(); return end
  if CHESS.active() then CHESS.drawFull(); return end
  if LOCK.isLocked() then LOCK.draw(); return end
  local t = now()
  regions = {}
  SYS.resetRegions()
  if not keepOverlay then overlay = nil end
  drawDesktop()
  if activeApp == "arcade" and ARC.isOpen() then
    ARC.drawWindow()
  elseif activeApp == "sys" then
    SYS.drawWindow()
  elseif activeApp == "settings" then
    SET.drawWindow()
  elseif activeApp == "email" then
    EMAIL.drawWindow()
  end
  drawTaskbar(t)
end

------------------------------------------------------------- MAIN LOOP
local oldW, oldH = gpu.getResolution()

local function main()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H then error("Lymanos Arcade needs a tier 3 GPU and screen (160x50).", 0) end
  gpu.setResolution(W, H)
  math.randomseed(floor(computer.uptime() * 1000) + floor((now() % 100000) * 1000))
  pcall(MAIL.start)
  pcall(CHESS.init)
  drawAll()

  local lastTick = 0
  while running do
    if POOL.active() then POOL.update() end
    if PAC.active() then PAC.update() end
    if CHESS.active() then CHESS.update() end
    gpu.flush()                        -- show this pass's drawing in one go
    local ev = { event.pull((POOL.busy() or PAC.busy() or CHESS.busy()) and 0 or 0.5) }
    local name = ev[1]
    if name == "touch" or name == "drag" or name == "scroll" or name == "key_down" or name == "clipboard" then LOCK.poke() end
    if name == "interrupted" then
      -- Ctrl+C is Copy while Email is in front (Shut Down from the Start menu instead)
      if not (activeApp == "email" and not LOCK.isLocked() and not POOL.active() and not PAC.active() and not CHESS.active()) then running = false end
    elseif name == "modem_message" and ev[4] == CONFIG.MAIL_PORT and ev[6] == "MAIL" then
      pcall(MAIL.onMessage, ev[3], ev[7], ev[8], ev[9], ev[10], ev[11], ev[12])
    elseif name == "modem_message" and ev[4] == CONFIG.CHESS_PORT and ev[6] == "LCHESS" then
      CHESS.net(ev)
    elseif CHESS.active() and (name == "touch" or name == "scroll" or name == "key_down") then
      CHESS.input(name, ev[3], ev[4], ev[5])
    elseif POOL.active() and (name == "touch" or name == "drag" or name == "drop" or name == "scroll" or name == "key_down") then
      POOL.input(name, ev[3], ev[4], ev[5])
    elseif PAC.active() and (name == "touch" or name == "key_down") then
      PAC.input(name, ev[3], ev[4])
    elseif name == "key_down" and LOCK.isLocked() then
      LOCK.key(ev[4])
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
        if wasFocus and not SET.focus() and activeApp == "settings" and not overlay and not POOL.active() and not PAC.active() and not CHESS.active() then SET.drawFields() end
      elseif activeApp == "sys" then
        if not hit(SYS.regions(), x, y) then hit(regions, x, y) end
      elseif activeApp == "email" then
        local u0 = MAIL.unread()
        if not EMAIL.touch(x, y, ev[5]) then hit(regions, x, y) end
        if MAIL.unread() ~= u0 and not overlay then drawAll() end      -- desktop badge + taskbar
      elseif activeApp == "arcade" and ARC.isOpen() then
        local wasFocus = ARC.blur()
        if not hit(ARC.regions(), x, y) then hit(regions, x, y) end
        if wasFocus and not ARC.focus() and activeApp == "arcade" and not overlay and not POOL.active() and not PAC.active() and not CHESS.active() then ARC.drawWindow() end
      else
        hit(regions, x, y)
      end
    elseif name == "scroll" and not overlay and activeApp == "sys" then
      SYS.scroll(ev[3], ev[4], ev[5])
    elseif name == "scroll" and not overlay and activeApp == "settings" then
      SET.scroll(ev[3], ev[4], ev[5])
    elseif name == "scroll" and not overlay and activeApp == "email" then
      EMAIL.scroll(ev[3], ev[4], ev[5])
    elseif name == "key_down" and not overlay and activeApp == "email" and not LOCK.isLocked() then
      local u0 = MAIL.unread()
      EMAIL.key(ev[3], ev[4])
      if MAIL.unread() ~= u0 and not overlay then drawAll() end
    elseif name == "clipboard" and not overlay and activeApp == "email" and not LOCK.isLocked() then
      EMAIL.clipboard(ev[3])
    elseif name == "key_down" and activeApp == "arcade" and ARC.focus() and not overlay then
      ARC.key(ev[3], ev[4])
    elseif name == "key_down" and activeApp == "settings" and SET.focus() and not overlay then
      SET.key(ev[3], ev[4])
    end

    local up = computer.uptime()
    if running and up - lastTick >= 1 then
      lastTick = up
      local t = now()
      if LOCK.isLocked() then
        LOCK.tick(t)
      elseif not overlay and not POOL.active() and not PAC.active() and not CHESS.active() then
        drawTray(t)
        ARC.tick()
      end
      SYS.tick(activeApp == "sys" and not overlay and not POOL.active() and not PAC.active() and not CHESS.active())
      pcall(MAIL.tick)                 -- email keeps flowing, even during a game
      pcall(CHESS.tick)                -- chess: who's online (for the Chess card)
      -- lock after the idle time set in Settings (0 = never; never during a game)
      local mins = SETTINGS.lockMins or 0
      if mins > 0 and not LOCK.isLocked() and not POOL.active() and not PAC.active() and not CHESS.active() and LOCK.idle() >= mins * 60 then LOCK.lock() end
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
pcall(EMAIL.emergency)             -- Email: the email being written -> Drafts
pcall(MAIL.save)                   -- Email: contacts
pcall(POOL.cleanup)                -- palette and mouse mode back to normal
pcall(PAC.cleanup)
pcall(CHESS.cleanup)               -- the chess game is saved; palette back to normal
gpu.setResolution(oldW, oldH)
rgpu.setBackground(0x000000)
rgpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then
  io.stderr:write(tostring(err) .. "\n")
end
