--[[
  lymanos.lua  -  Lymanos 3.3 (a desktop for OpenComputers)
  Looks like the Macs of around 2009-2011: a menu bar on top, a glass Dock at the
  bottom, round "traffic light" window buttons and painted wallpapers.

  Apps:
    Computer      storage, memory, power and hardware details
    Email         email between Lymanos users (port 4048). Your address is your
                  name + @lymanos.com. The window is its own file (lymemail.lua),
                  only loaded while open; delivery always runs
    Brokerage     watchlist, price graphs and a paper-trading portfolio
                  (needs an Internet Card). The Trade tab is its own file
                  (lymtrade.lua), only loaded while that tab is open
    Bank          your savings account (the money every app spends from and pays
                  into), investments, a daily salary and the size of the economy
                  (port 4045). Salary and bonuses come from the Government
                  server (lymanosgov.lua, port 4047)
    Casino        Blackjack (solo or with a friend, port 4043), Let it Ride (a
                  crash game), Roulette, Horse Racing, Sportsbook and a daily
                  Prize Wheel. Plays with your savings; every bet and result is
                  confirmed by the house server (houseview.lua, port 4044)
    Notepad       plain text documents. New documents go in a Documents folder on
                  the drive (or RAID) you pick. Lives in its own file
                  (lymnotepad.lua) and is only loaded while open
    Settings      your name, wallpaper, lock screen, Brokerage options.
                  Saved to /home/lymanos_settings.dat

  Using it:
    Dock          click an icon to open the app or hide it again (a glow under the
                  icon = open). Drag icons to reorder them
    Desktop       double-click an icon to open it, drag it anywhere, drop it on the
                  Trash to take it off the desktop (click the Trash to put it back)
    Windows       red = close, yellow = hide, green = full screen. Drag the title
                  bar to move a window, double-click it for full screen
    Ctrl+Tab      next open window
    ◆ menu        About, Settings, Lock Screen, Shut Down

  Remote access (Settings > Remote): use this Lymanos from a second computer in
  wireless range with lymremote.lua. Lymanos then runs there, but reads and
  writes every file here. It is never open in both places.

  Files written on this computer:
    /home/lymanos_*.dat         stocks, portfolio, casino, settings, email contacts
    /home/mail/<you>/           your email
    /home/lymanos_portfolio_<name>.dat   bank account (savings + history) and holdings
    /home/lymanos_economy.dat   other players' last known balances + 7-day economy history
    /home/lymnotepad.dat        Notepad's recent list and options
    <drive>/Documents/          Notepad documents (/home/Documents on the main drive)
    (the old Logs app is gone; its files lymanos_archive.dat and lscstats_copy.dat
     are left alone and can be deleted)

  Needs: tier 3 GPU + tier 3 screen (160x50) and a Wireless Network Card (tier 2
  recommended). Mouse + keyboard. Exit: ◆ > Shut Down, or Ctrl+C (in Notepad
  Ctrl+C is Copy). Notepad, Email and Brokerage's Trade tab also need
  lymnotepad.lua, lymemail.lua and lymtrade.lua next to this file.
]]
local LYMANOS
LYMANOS = function(...)

---------------------------------------------------------------- CONFIG
local CONFIG = {
  PLAYER_NAME = nil,           -- default name; normally set in the Settings app

  -- Brokerage (needs an Internet Card)
  STOCK_PROVIDER = "yahoo",    -- "yahoo" (no key needed) or "finnhub" (free key from finnhub.io)
  FINNHUB_KEY = nil,           -- e.g. "abc123..." when STOCK_PROVIDER = "finnhub"
  STOCK_REFRESH = 60,          -- seconds between price refreshes
  STOCK_LOG_EVERY = 300,       -- seconds between saved history points (graph)
  STOCK_LOG_MAX = 1170,        -- 5-minute prices kept per ticker (about 15 trading days, 4 bytes each;
                               -- every +1170 costs about 90 KB of RAM with 12 tickers)
                               -- (each point costs ~32 bytes of RAM per ticker)
  STOCK_MAX_TICKERS = 12,
  STOCK_FILE = "/home/lymanos_stocks.dat",

  -- Paper trading (Brokerage > Trade). Fake money, real prices.
  TRADE_FILE = "/home/lymtrade.lua",   -- the Trade tab: loaded when opened, dropped when you leave it
  PORTFOLIO_FILE = "/home/lymanos_portfolio_%s.dat", -- %s = your name, one account per player
  PORTFOLIO_START_CASH = 100000,   -- cash in a brand-new account
  PORTFOLIO_SET_CASH = nil,        -- set a number (e.g. 250000) to set the cash once; counts as a deposit
  PORTFOLIO_MARKET_HOURS = true,   -- only trade Mon-Fri 9:30-4:00 ET (crypto -USD and forex =X always)
  OPTION_RATE = 0.04,              -- interest rate used in option prices (and the Greeks)
  DIVIDENDS = true,                -- pay stock dividends into savings as "Dividend income"
  DIVIDEND_CHECK = 21600,          -- seconds between dividend checks per stock (Yahoo)
  OPTION_DEFAULT_VOL = 0.35,       -- volatility used until there are enough saved prices
  OPTION_SPREAD = 0.02,            -- formula prices: buy 2% above / sell 2% below
  OPTION_VOL = {},                 -- your own volatility per ticker for the formula,
                                   -- e.g. { AAPL = 0.28, TSLA = 0.55 }
  OPTION_REAL_PRICES = true,       -- use Yahoo's real option bid/ask when it answers
  OPTION_CHAIN_REFRESH = 120,      -- seconds between option-quote refreshes (market open)
  OPTION_FEED_RETRY = 600,         -- after Yahoo refuses, wait this long before trying again

  -- Bank: the savings account every app pays from / into, salary, economy
  BANK_NAME = "Lymanos Bank",
  -- the yearly salary is set on the Government server (lymanosgov.lua); salary / 365 is deposited every day
  PAYDAY_HOUR = 21,                -- 0-23, US Eastern time (21 = 9 PM)
  PAYDAY_MINUTE = 0,
  SALARY_BACKPAY_DAYS = 30,        -- missed paydays (Lymanos was off) paid later, at most this many
  DAILY_SPINS = 1,                 -- free Prize Wheel spins given with each payday
  BANK_PORT = 4045,                -- every Lymanos announces its owner's balances here (Economy tab)
  BANK_HISTORY = 120,              -- transactions kept in the account file
  GOV_PORT = 4047,                 -- must match GOV_PORT in lymanosgov.lua (salary + bonuses)
  GOV_ADDR = nil,                  -- nil = any Government server, or put its card address
  GOV_SYNC = 30,                   -- seconds between check-ins with the Government server
  GOV_STALE = 90,                  -- no answer for this long = Government offline
  ECON_FILE = "/home/lymanos_economy.dat",

  -- Casino (Blackjack + Let it Ride). Money comes from your Bank savings account.
  CASINO_PORT = 4043,              -- blackjack tables between Lymanos computers
  HOUSE_PORT = 4044,               -- must match PORT in houseview.lua (the house server)
  HOUSE_ADDR = nil,                -- nil = use the house that broadcasts, or put its card address
  HOUSE_STALE = 20,                -- seconds without the house's broadcast = house offline
  CASINO_FILE = "/home/lymanos_casino_%s.dat",   -- %s = your name (tables, history)

  REMOTE_PORT = 4050,              -- Settings > Remote: port used with lymremote.lua unless you type another

  SETTINGS_FILE = "/home/lymanos_settings.dat",   -- written by the Settings app

  -- Notepad (its own file, loaded only while Notepad is open)
  NOTEPAD_FILE = "/home/lymnotepad.lua",
  NOTEPAD_DATA = "/home/lymnotepad.dat",   -- recent documents + Word Wrap / Status Bar
  NOTEPAD_MAX_KB = 256,            -- biggest file Notepad opens (about 3x this in RAM while open)
  NOTEPAD_TAB = 4,                 -- the Tab key (and tabs in opened files) = this many spaces
  NOTEPAD_UNDO_KB = 48,            -- most memory kept for Undo

  -- Email (the window is its own file, loaded only while open; delivery always runs)
  EMAIL_FILE = "/home/lymemail.lua",
  MAIL_PORT = 4048,                -- the same on every Lymanos
  MAIL_DOMAIN = "lymanos.com",     -- addresses are <your name>@lymanos.com
  MAIL_DIR = "/home/mail",         -- each user's mail in its own folder here
  MAIL_BOOK = "/home/lymanos_maildir.dat",   -- everyone this computer has heard of
  MAIL_HELLO = 60,                 -- seconds between "I'm here" announcements
  MAIL_MAX_KB = 16,                -- biggest email you can write
  MAIL_ATTACH_KB = 64,             -- attached files, all together, per email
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
  -- Taking text apart with gmatch makes ~0.6 KB of garbage per call, and there are
  -- thousands of calls a second while something is redrawn. So: byte by byte, with
  -- the one-letter strings made once.
  local byte, sub, ONE = string.byte, string.sub, {}
  for i = 0, 127 do ONE[i] = string.char(i) end
  local function touch(y, a, b)
    if not lo[y] or a < lo[y] then lo[y] = a end
    if not hi[y] or b > hi[y] then hi[y] = b end
  end
  local vx, vy, vt, vd, va, vb = 0, 0, 1, 99, 0, 0   -- shift + limits for apps, see gpu.view
  local sink = nil                                   -- a remote computer that gets the picture, see gpu.target
  gpu = setmetatable({}, { __index = rgpu })
  function gpu.setForeground(c) local o = cf; cf = c; return o end
  function gpu.setBackground(c) local o = cb; cb = c; return o end
  function gpu.getForeground() return cf end
  function gpu.getBackground() return cb end
  function gpu.set(x, y, s, vertical)
    local k, i = cf * P + cb, 0
    x, y = x + vx, y + vy
    if vertical then
      local p, len = 1, #s
      while p <= len do
        local c1 = byte(s, p)
        local ch = ONE[c1]
        if ch then p = p + 1
        else
          local e = p + (c1 >= 240 and 3 or c1 >= 224 and 2 or 1)
          ch = sub(s, p, e)
          p = e + 1
        end
        local yy = y + i
        if yy >= vt and yy <= SH and x >= 1 and x <= SW and not (yy >= vd and x >= va and x <= vb) then
          local idx = (yy - 1) * SW + x
          wc[idx], wk[idx] = ch, k
          touch(yy, x, x)
        end
        i = i + 1
      end
    elseif y >= vt and y <= SH then
      local base, first = (y - 1) * SW, nil
      local a, b = 0, -1                       -- columns the Dock covers on this row
      if y >= vd then a, b = va, vb end
      local p, len = 1, #s
      while p <= len do
        local c1 = byte(s, p)
        local ch = ONE[c1]
        if ch then p = p + 1
        else
          local e = p + (c1 >= 240 and 3 or c1 >= 224 and 2 or 1)
          ch = sub(s, p, e)
          p = e + 1
        end
        local xx = x + i
        if xx >= 1 and xx <= SW and (xx < a or xx > b) then wc[base + xx], wk[base + xx] = ch, k; first = first or xx end
        i = i + 1
      end
      if first then touch(y, first, min(SW, x + i - 1)) end
    end
    return true
  end
  function gpu.fill(x, y, w, h, ch)
    x, y = x + vx, y + vy
    local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(vt, y), min(SH, y + h - 1)
    if x1 > x2 or y1 > y2 then return true end
    local k = cf * P + cb
    ch = (ch or " "):match(CH) or " "
    for yy = y1, y2 do
      local base = (yy - 1) * SW
      if yy >= vd and va <= x2 and vb >= x1 then
        for xx = x1, va - 1 do wc[base + xx], wk[base + xx] = ch, k end
        for xx = vb + 1, x2 do wc[base + xx], wk[base + xx] = ch, k end
      else for xx = x1, x2 do wc[base + xx], wk[base + xx] = ch, k end end
      touch(yy, x1, x2)
    end
    return true
  end
  -- WINDOWS CAN BE MOVED: apps always draw at their usual place. gpu.view(dx, dy)
  -- shifts what they draw to where the window is now, and keeps it off the menu
  -- bar (rows above `top`) and the Dock (rows from `drow` on, columns dx1..dx2).
  function gpu.view(x, y, top, drow, a, b) vx, vy, vt, vd, va, vb = x or 0, y or 0, top or 1, drow or 99, a or 0, b or 0 end
  -- the calls below use real screen positions (no shift): the desktop is made of them
  local function pair(idx)                    -- the two pixel colors of a cell: top, bottom
    local c, k = wc[idx], wk[idx] or 0
    local b = k % P
    local f = (k - b) / P
    if c == "▀" then return f, b elseif c == "▄" then return b, f elseif c == "█" then return f, f end
    return b, b
  end
  function gpu.px(x, y) return pair((y - 1) * SW + x) end
  function gpu.put(x, y, t, b)
    if x < 1 or x > SW or y < 1 or y > SH then return end
    local idx = (y - 1) * SW + x
    if t == b then wc[idx], wk[idx] = " ", t * P + t else wc[idx], wk[idx] = "▀", t * P + b end
    touch(y, x, x)
  end
  -- one row of wallpaper: two strings with a color byte per pixel (top row, bottom row)
  function gpu.paint(x1, x2, y, ts, bs, pal)
    if x2 < x1 or not ts then return end
    local base = (y - 1) * SW
    for x = x1, x2 do
      local t, b = ts:byte(x), bs:byte(x)
      if t == b then local c = pal[t]; wc[base + x], wk[base + x] = " ", c * P + c
      else wc[base + x], wk[base + x] = "▀", pal[t] * P + pal[b] end
    end
    touch(y, x1, x2)
  end
  -- darken what is there (window shadows). half = only the upper half of the last row
  function gpu.shade(x, y, w, h, f, half)
    local function dk(c)
      local r, g = floor(c / 65536), floor(c / 256) % 256
      return floor(r * f) * 65536 + floor(g * f) * 256 + floor(c % 256 * f)
    end
    for yy = max(1, y), min(SH, y + h - 1) do
      for xx = max(1, x), min(SW, x + w - 1) do
        local idx = (yy - 1) * SW + xx
        local t, b = pair(idx)
        local c = wc[idx]
        if c == " " or c == "▀" or c == "▄" or c == "█" then
          gpu.put(xx, yy, dk(t), (half and yy == y + h - 1) and b or dk(b))
        else
          local k = wk[idx]
          wk[idx] = dk((k - k % P) / P) * P + dk(k % P)
          touch(yy, xx, xx)
        end
      end
    end
  end
  function gpu.shadeAt(x, y, ...) gpu.shade(x + vx, y + vy, ...) end      -- the same, inside a window
  -- remember a piece of the screen / put it back (things dragged across it)
  function gpu.grab(x, y, w, h)
    local g = { x = x, y = y, w = w, h = h }
    for yy = y, y + h - 1 do for xx = x, x + w - 1 do
      local idx = (yy - 1) * SW + xx
      local on = xx >= 1 and xx <= SW and yy >= 1 and yy <= SH
      g[#g + 1] = on and wc[idx] or false
      g[#g + 1] = on and wk[idx] or false
    end end
    return g
  end
  function gpu.ungrab(g)
    local i = 1
    for yy = g.y, g.y + g.h - 1 do for xx = g.x, g.x + g.w - 1 do
      if g[i] then local idx = (yy - 1) * SW + xx; wc[idx], wk[idx] = g[i], g[i + 1]; touch(yy, xx, xx) end
      i = i + 2
    end end
  end
  -- move a block of the screen (moving windows): the real GPU moves it in one call,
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
  local parts = {}                            -- reused for every run
  local function byColor(a, b)
    if rbg[a] ~= rbg[b] then return rbg[a] < rbg[b] end
    return rfg[a] < rfg[b]
  end
  -- gives back the memory of the copies (Lymanos is about to run on a remote computer)
  function gpu.free() wc, wk, hc, hk = {}, {}, {}, {} end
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
            local np = 1
            parts[1] = c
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
              np = np + 1
              parts[np] = cj
              hc[j], hk[j] = cj, kj
              x2 = x2 + 1
            end
            n = n + 1
            rx[n], ry[n], rs[n], rbg[n], rfg[n] = x, y, np == 1 and c or table.concat(parts, "", 1, np), bgc, fgc or -1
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

-- one-time rename of the old lscview files (lscview_x.dat -> lymanos_x.dat)
pcall(function()
  local old = {}
  for name in filesystem.list("/home/") do
    if name:match("^lscview_.+%.dat$") then old[#old + 1] = name end
  end
  for _, name in ipairs(old) do
    local new = "/home/" .. name:gsub("^lscview_", "lymanos_")
    if not filesystem.exists(new) then filesystem.rename("/home/" .. name, new) end
  end
end)

---------------------------------------------------------------- SETTINGS
-- Values changed in the Settings app. They override CONFIG and are saved
-- as a small text table. nil = use the CONFIG default.
local SETTINGS = {
  userName = nil,       -- your name (Bank account + email address)
  systemName = "Lymanos",
  lockMins = 30,        -- auto-lock after this many idle minutes (0 = never)
  clock24 = false,      -- 24-hour clock on the taskbar and lock screen
  desk = 1,             -- color of the plain "One color" wallpaper
  wall = 1,             -- wallpaper picture
  lockLook = nil,       -- lock screen background (nil = the wallpaper)
  stockRefresh = nil,   -- seconds between Brokerage refreshes
  optReal = nil,        -- Yahoo option prices on/off
  icons = nil,          -- where the desktop icons are: key = { c = column, r = row, off = in the Trash }
  remote = nil,         -- remote access: { on, pin, port }
  dock = nil,           -- order of the Dock's icons
  win = nil,            -- per app: { x, y = how far its window was moved, full = full screen }
}
local DESK_COLORS = {
  { "Teal", 0x008080 }, { "Navy", 0x10306A }, { "Forest", 0x2F5F3F },
  { "Plum", 0x5A2D5A }, { "Slate", 0x3A4A5A }, { "Black", 0x101010 },
}
do
  local f = io.open(CONFIG.SETTINGS_FILE, "r") or io.open(CONFIG.SETTINGS_FILE .. ".tmp", "r")
  if f then
    local raw = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, raw)
    if ok and type(t) == "table" then
      for k, v in pairs(t) do if k ~= "_" then SETTINGS[k] = v end end
    end
  end
end
local function saveSettings()
  -- a new file first, then swapped in: a full drive can't leave half a file
  local tmp = CONFIG.SETTINGS_FILE .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return end
  local ok, done = pcall(function() return f:write(serialization.serialize(SETTINGS)) end)
  local closed = pcall(f.close, f)
  if ok and done and closed and (filesystem.size(tmp) or 0) > 2 then
    filesystem.remove(CONFIG.SETTINGS_FILE)
    filesystem.rename(tmp, CONFIG.SETTINGS_FILE)
  else filesystem.remove(tmp) end
end
if SETTINGS.stockRefresh then CONFIG.STOCK_REFRESH = SETTINGS.stockRefresh end
if SETTINGS.optReal ~= nil then CONFIG.OPTION_REAL_PRICES = SETTINGS.optReal end

-------------------------------------------------------- SYSTEM COLORS
-- (colors a tier 3 screen can show exactly, so grays stay gray)
local K = {
  face   = 0xE1E1E1,   -- windows, toolbars
  edge   = 0xC3C3C3,   -- window border
  line2  = 0xB4B4B4,   -- thin lines, box outlines
  sh     = 0x696969,   -- quiet text
  sh2    = 0x3C3C3C,   -- headings
  hi     = 0xFFFFFF,
  black  = 0x000000,
  white  = 0xFFFFFF,
  navy   = 0x336DBF,   -- selection blue
  title2 = 0x66B6FF,
  track  = 0xF0F0F0,   -- scrollbar track
  grid   = 0xD2D2D2,
  green  = 0x339240,
  red    = 0xCC0000,
  yellow = 0xFFFF80,
  desk   = 0x787878,   -- (only for Notepad / Email files older than this one)
}

----------------------------------------------------------------- WIRELESS
local wlan
for addr in component.list("modem") do
  local m = component.proxy(addr)
  if m.isWireless() then wlan = m; break end
end
if not wlan then
  -- a wired network card still works if both computers share a cable network
  local a = component.list("modem")()
  if a then wlan = component.proxy(a) end
end
if not wlan then
  io.stderr:write("No network card found. Install a Wireless Network Card (tier 2).\n")
  return
end
wlan.open(CONFIG.MAIL_PORT)
wlan.open(CONFIG.CASINO_PORT)
wlan.open(CONFIG.HOUSE_PORT)
wlan.open(CONFIG.BANK_PORT)
wlan.open(CONFIG.GOV_PORT)
local PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or ("Player-" .. wlan.address:sub(1, 4))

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
  local e = toEastern(t)
  local h, ap = h12(e)
  return string.format("%02d/%02d %2d:%02d:%02d %s", e.month, e.day, h, e.min, e.sec, ap)
end

local function fmtTime(t)
  if not clockOK then return "--:--" end
  local e = toEastern(t)
  local h, ap = h12(e)
  return string.format("%d:%02d:%02d %s %s", h, e.min, e.sec, ap, e.tz)
end

local function fmtTray(t)
  if not clockOK then return "--:--" end
  local e = toEastern(t)
  if SETTINGS.clock24 then return string.format("%02d:%02d", e.hour, e.min) end
  local h, ap = h12(e)
  return string.format("%d:%02d %s", h, e.min, ap)
end

----------------------------------------------------------------- STORAGE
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

-- Aqua-style boxes. Lines are half a cell thick (block characters), so they look
-- thin and boxes get round corners.
--   "raised" = a plain panel with a thin outline, "sunken" = a box to type in / a list
local function bevel(x, y, w, h, kind, edge, inner)
  local sunken = kind == "sunken"
  local top, side = sunken and 0xA5A5A5 or 0xD2D2D2, sunken and 0xC3C3C3 or 0xD2D2D2
  text(x, y, " ", nil, edge); text(x + w - 1, y, " ", nil, edge)
  text(x + 1, y, string.rep("▄", w - 2), top, edge)
  if h > 2 then
    fill(x + 1, y + 1, w - 2, h - 2, inner)
    vtext(x, y + 1, string.rep("▐", h - 2), side, edge)
    vtext(x + w - 1, y + 1, string.rep("▌", h - 2), side, edge)
  end
  text(x, y + h - 1, " ", nil, edge); text(x + w - 1, y + h - 1, " ", nil, edge)
  text(x + 1, y + h - 1, string.rep("▀", w - 2), side, edge)
end

local function groupBox(x, y, w, h, label)
  bevel(x, y, w, h, "raised", K.face, K.face)
  text(x + 2, y, " " .. label .. " ", K.sh2, K.face)
end

-- title row of a small window (see sheet)
local function titleBar(x, y, w, title)
  fill(x, y, w, 1, 0xE1E1E1)
  local s = unicode.sub(title, 1, w - 12)
  text(x + floor((w - unicode.len(s)) / 2), y, s, 0x2D2D2D, 0xE1E1E1)
end

------------------------------------------------------------- HIT REGIONS
local regions = {}            -- normal UI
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

-- a round button, 3 rows high; pressed = the blue one (the current choice / default)
local function button(list, x, y, w, label, fn, pressed)
  local a, m, z = 0xFFFFFF, 0xFFFFFF, 0xD2D2D2
  if pressed then a, m, z = 0x3392FF, K.navy, K.navy end
  text(x, y, " " .. string.rep("▄", w - 2) .. " ", a, K.face)
  text(x, y + 1, "▐", m, K.face)
  textW(x + 1, y + 1, w - 2, label, pressed and K.white or K.black, m, "center")
  text(x + w - 1, y + 1, "▌", m, K.face)
  text(x, y + 2, " " .. string.rep("▀", w - 2) .. " ", z, K.face)
  if list then region(list, x, y, w, 3, fn) end
end

-- a small window on top of another one: dialogs, Open / Save, Find...
-- list + close: the red button on the left
local function sheet(x, y, w, h, title, list, close)
  local sx, sy = x, y
  text(x, y, " ", nil, 0xE1E1E1)
  text(x, y, string.rep("▀", w), 0xF0F0F0, 0xE1E1E1)
  titleBar(x, y + 1, w, title)
  text(x, y + 2, string.rep("▀", w), 0xC3C3C3, K.face)
  fill(x, y + 3, w, h - 3, K.face)
  gpu.shadeAt(sx + w, sy + 1, 1, h - 1, 0.5)
  gpu.shadeAt(sx + 1, sy + h, w, 1, 0.5)
  if close then
    text(x + 2, y + 1, "●", 0xFF4940, 0xE1E1E1)
    region(list, x + 1, y, 4, 3, close)
  end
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

------------------------------------------------------------------ STATE
local running = true
local activeApp = nil         -- window in front: "email", "stock", ... | nil (desktop)
local lockedFlag = false      -- lock screen up (set by LOCK)

-- Window geometry (the apps' own coordinates; the window itself can be anywhere, see UI)
local WX, WY, WW, WH = 14, 2, 144, 44

local drawAll, openStockApp, stockAppOpen                -- forward
local openSysApp, closeSysApp, sysAppOpen                -- forward (Computer)
local openSettings, closeSettings, settingsOpen          -- forward (Settings)
local REMOTE                                             -- using Lymanos from a second computer (below)
local LOCK, SET, CAS, BANK                               -- lock screen, Settings, Casino, Bank (below)
local NOTE, MAIL, EMAIL                                  -- Notepad, email delivery, Email window (below)
local popupMenu, dialog, confirmExit                     -- menus and dialogs (below)

------------------------------------------------------------- WALLPAPERS
-- Painted by a formula, not loaded from a file. A picture is 160x100 pixels (two
-- per character cell), kept as one byte per pixel: 16 KB. Its colors are rounded
-- to the 256 a tier 3 screen can show, so big areas have one color and are cheap
-- to draw.
local WALL = (function()
local sin, cos, sqrt, exp, abs = math.sin, math.cos, math.sqrt, math.exp, math.abs
local rowsOf, pal, index = {}, {}, {}      -- pixel rows; byte -> color; color -> byte
local builtFor

-- the color a tier 3 screen really shows for r, g, b (0-255)
local function snap(r, g, b)
  if not g then return r end                -- already one of them
  r, g, b = max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b))
  local r2 = floor(floor(r * 5 / 255 + 0.5) * 51 + 0.5)
  local g2 = floor(floor(g * 7 / 255 + 0.5) * 255 / 7 + 0.5)
  local b2 = floor(floor(b * 4 / 255 + 0.5) * 255 / 4 + 0.5)
  local s = max(1, min(16, floor((0.2126 * r + 0.7152 * g + 0.0722 * b) / 15 + 0.5))) * 15
  local d1 = 0.2126 * (r - r2) ^ 2 + 0.7152 * (g - g2) ^ 2 + 0.0722 * (b - b2) ^ 2
  local d2 = 0.2126 * (r - s) ^ 2 + 0.7152 * (g - s) ^ 2 + 0.0722 * (b - s) ^ 2
  if d2 <= d1 then return s * 65793 end
  return r2 * 65536 + g2 * 256 + b2
end

local function mix(a, b, f) f = max(0, min(1, f)); return a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f, a[3] + (b[3] - a[3]) * f end
-- color along a list of { position, {r, g, b} }
local function ramp(stops, t)
  if t <= stops[1][1] then return mix(stops[1][2], stops[1][2], 0) end
  for i = 2, #stops do
    if t <= stops[i][1] then return mix(stops[i - 1][2], stops[i][2], (t - stops[i - 1][1]) / (stops[i][1] - stops[i - 1][1])) end
  end
  return mix(stops[#stops][2], stops[#stops][2], 0)
end
local function star(x, y, n) return (x * 7919 + y * 104729 + x * y * 31) % n == 0 end

-- hand-picked steps (all of them colors a tier 3 screen has): { brightness it starts at, color }
local AUR = { { 0, 0x330040 }, { 0.17, 0x330080 }, { 0.33, 0x660080 }, { 0.42, 0x6624BF }, { 0.54, 0x9949BF }, { 0.66, 0xCC49BF }, { 0.75, 0xCC6DFF }, { 0.84, 0xFF92FF }, { 0.95, 0xFFDBFF } }
local AQU = { { 0, 0x002480 }, { 0.26, 0x0049BF }, { 0.40, 0x336DBF }, { 0.52, 0x336DFF }, { 0.62, 0x3392FF }, { 0.70, 0x66B6FF }, { 0.80, 0x99DBFF }, { 0.90, 0xCCDBFF }, { 0.98, 0xFFFFFF } }
local GAL = { { 0, 0x000000 }, { 0.13, 0x0F0F0F }, { 0.19, 0x000040 }, { 0.25, 0x332440 }, { 0.32, 0x332480 }, { 0.41, 0x664980 }, { 0.50, 0x996D80 }, { 0.60, 0xCC9280 }, { 0.70, 0xFFB680 }, { 0.82, 0xFFDBBF }, { 0.93, 0xF0F0F0 } }
local function step(list, t)
  local c = list[1][2]
  for i = 2, #list do if t >= list[i][1] then c = list[i][2] end end
  return c
end
local SKY = { { 0, { 40, 30, 90 } }, { 0.25, { 102, 50, 128 } }, { 0.45, { 204, 90, 128 } }, { 0.62, { 255, 146, 100 } }, { 0.78, { 255, 200, 128 } } }
local HILL = { { 153, 73, 128 }, { 102, 45, 110 }, { 60, 25, 85 }, { 25, 8, 50 } }

local PICS = {
  { "Aurora", function(x, y)
      local u, v = x / 159, y / 99
      local t = 0.06 + 0.17 * v
      for i, b in ipairs({ { 0.30, 0.16, 0.0, 0.055, 0.75 }, { 0.47, 0.20, 0.9, 0.09, 0.55 }, { 0.68, 0.13, 2.1, 0.14, 0.42 } }) do
        local c = b[1] + b[2] * sin(u * 4.2 + b[3]) - 0.25 * (u - 0.5)
        local d = v - c
        t = t + b[5] * (0.62 + 0.38 * sin(u * 3.1 + i)) * exp(-(d < 0 and d * d / (b[4] ^ 2 * 0.25) or d / (b[4] * 2.2)))
      end
      if t < 0.33 and star(x, y, 211) then return 200, 190, 255 end
      return step(AUR, t)
    end },
  { "Aqua", function(x, y)
      local u, v = x / 159, y / 99
      local t = 0.62 - 0.42 * v
      for _, b in ipairs({ { 0.72, 0.30, 0.55, 0.30 }, { 0.98, 0.42, 0.20, 0.24 }, { 0.50, 0.24, 1.20, 0.22 } }) do
        local c = b[1] - b[2] * sin(u * 2.6 + b[3])
        if v > c then t = t + b[4] * exp(-(v - c) * 5) end
      end
      return step(AQU, t)
    end },
  { "Galaxy", function(x, y)
      local dx, dy = (x - 84) / 80, (y - 46) / 50
      local a = dx * 0.88 + dy * 0.47
      local b = (-dx * 0.47 + dy * 0.88) * 2.6
      local r = sqrt(a * a + b * b)
      local th = math.atan(b, a)
      local arm = 0.5 + 0.5 * cos(2 * th - 7.5 * r)
      local t = 1.05 * exp(-r * r * 22) + (0.80 * exp(-r * 1.55)) * (0.30 + 0.85 * arm)
      if r > 1.3 then t = t * 0.7 end
      if t < 0.3 and star(x, y, 173) then return 235, 235, 255 end
      if t < 0.4 and star(x + 3, y, 97) then return 105, 105, 140 end
      return step(GAL, t)
    end },
  { "Dusk", function(x, y)
      local u, v = x / 159, y / 99
      for i = 4, 1, -1 do
        local h = 0.50 + 0.12 * i + (0.075 - 0.008 * i) * sin(u * (5 + i * 1.7) + i * 1.9) + 0.03 * sin(u * (17 + i * 5) + i)
        if v > h then return HILL[i][1], HILL[i][2], HILL[i][3] end
      end
      local dx, dy = (x - 112) / 100, (y - 42) / 100
      local d = sqrt(dx * dx + dy * dy)
      if d < 0.085 then return 255, 240, 200 end
      if v < 0.3 and star(x, y, 257) then return 230, 220, 255 end
      return ramp(SKY, v + 0.10 * exp(-d * 6))
    end },
  { "Graphite", function(x, y)
      local u, v = x / 159, y / 99
      local s = 150 - 85 * v
      for _, b in ipairs({ { 0.70, 0.28, 0.6, 60 }, { 0.95, 0.40, 0.1, 45 } }) do
        local c = b[1] - b[2] * sin(u * 2.7 + b[3])
        if v > c then s = s + b[4] * exp(-(v - c) * 5) end
      end
      return floor(max(1, min(16, s / 15 + 0.5))) * 0x0F0F0F
    end },
}

local function byteOf(c)
  local i = index[c]
  if not i then i = #pal + 1; pal[i] = c; index[c] = i end
  return i
end

local function build()
  local id = SETTINGS.wall or 1
  local key = id .. ":" .. (PICS[id] and 0 or SETTINGS.desk)
  if builtFor == key then return end
  builtFor = key
  rowsOf, pal, index = {}, {}, {}
  local char, concat = string.char, table.concat
  if not PICS[id] then                     -- one color
    local c = (DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1])[2]
    local s = char(byteOf(snap(floor(c / 65536), floor(c / 256) % 256, c % 256))):rep(160)
    for y = 1, 100 do rowsOf[y] = s end
    return
  end
  local f, buf = PICS[id][2], {}
  for y = 0, 99 do
    for x = 0, 159 do buf[x + 1] = char(byteOf(snap(f(x, y)))) end
    rowsOf[y + 1] = concat(buf)
  end
end

return {
  build = build,
  names = function() local t = {}; for i, p in ipairs(PICS) do t[i] = p[1] end; t[#t + 1] = "One color"; return t end,
  -- pixel color; x 1..160, y 1..100
  px = function(x, y)
    local r = rowsOf[max(1, min(100, y))]
    return r and pal[r:byte(max(1, min(160, x)))] or 0
  end,
  -- paint cells x1..x2 of screen row y (shade: 0 = as it is .. 1 = black)
  paint = function(y, x1, x2, shade) gpu.paint(x1, x2, y, rowsOf[y * 2 - 1], rowsOf[y * 2], pal, shade) end,
  -- a small preview of picture i
  thumb = function(x, y, w, h, i)
    local cv = newCanvas(w, h * 2, (DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1])[2])
    if PICS[i] then
      for py = 1, h * 2 do for pxx = 1, w do
        cset(cv, pxx, py, snap(PICS[i][2](floor((pxx - 0.5) * 160 / w), floor((py - 0.5) * 50 / h))))
      end end
    end
    crender(cv, x, y)
  end,
}
end)()

------------------------------------------------------------------- ICONS
-- 10 x 10 pixels each; "." = see-through, other letters = colors in IPAL.
-- marks = characters drawn on top: { column, row, text, color, background }
local IPAL = {
  w = 0xFFFFFF, a = 0xF0F0F0, s = 0xC3C3C3, g = 0x969696, h = 0x696969, k = 0x1E1E1E, K = 0x3C3C3C, l = 0xB4B4B4,
  b = 0x0049BF, c = 0x3392FF, d = 0x002480, e = 0x66B6FF, v = 0x6624BF, p = 0xCC6DFF,
  n = 0x004940, G = 0x33DB40, j = 0x006D40, y = 0xFFFF80, Y = 0xFFDB40, o = 0x996D40, O = 0x664900, r = 0xCC0000, R = 0x990000, q = 0x99DBFF,
}
local ICONS = {
  sys = { "aaaaaaaaaa", "akkkkkkkka", "akvpvvbbka", "akvvppvbka", "akdvvvppka", "akkkkkkkka", "aaaaaaaaaa", "....ss....", "..ssssss..", ".........." },
  email = { ".eeeeeeee.", "cccccccccc", "cwwwwwwwwc", "cwgwwwwgwc", "cwwgwwgwwc", "bwwwggwwwb", "bwwwwwwwwb", "bbbbbbbbbb", ".dddddddd.", ".........." },
  stock = { ".KKKKKKKK.", "KkkkkkkkGK", "KkkkkkkGkK", "KkGkkkGkkK", "KGkGkGkkkK", "GkkkGkkkkK", "KkkkkkkkkK", "Kkgkgkgkgk", ".kkkkkkkk.", ".........." },
  bank = { "....aa....", "..aawwaa..", "aawwwwwwaa", ".ssssssss.", ".wnwnnwnw.", ".wnwnnwnw.", ".wnwnnwnw.", ".ssssssss.", "aaaaaaaaaa", ".........." },
  casino = { "rrrrrrr...", "rRrRrRr...", "rrrwwwwwww", "rRrwwwwwww", "rrrwwwwwww", "rRrwwwwwww", "rrrwwwwwww", "...wwwwwww", "...wwwwwww", "..........",
    marks = { { 4, 1, "A", 0xCC0000, 0xFFFFFF }, { 6, 2, "♥", 0xCC0000, 0xFFFFFF }, { 8, 3, "A", 0xCC0000, 0xFFFFFF } } },
  notepad = { ".OOOOOOOO.", "oooooooooo", "yyyyyyyyyy", "yooooooooy", "yyyyyyyyyy", "yoooooyyyy", "yyyyyyyyyy", "yoooooooyy", "YYYYYYYYYY", ".........." },
  settings = { "....ll....", ".lgllllgl.", ".llllllll.", "lllhkkhlll", "gllkaakllg", "ggghkkhggg", ".gggggggg.", ".ghgggghg.", "....gg....", ".........." },
  trash = { "..aaaaaa..", ".wwwwwwww.", ".lalalala.", ".lalalala.", ".lalalala.", "..lalala..", "..lalala..", "..lalala..", "..gggggg..", ".........." },
  trashfull = { ".waw.aww..", ".wwwwwwww.", ".lalalala.", ".lalalala.", ".lalalala.", "..lalala..", "..lalala..", "..lalala..", "..gggggg..", ".........." },
  logo = { "....qq....", "...qeeq...", "..qeecee..", ".qeecccce.", "qeecccccbb", "eccccccbbb", ".cccccbbb.", "..cccbbb..", "...cbbb...", "....bb...." },
}

------------------------------------------------------------- THE DESKTOP
-- Menu bar, Dock, desktop icons, window frames, moving things with the mouse.
local APPS = {}               -- key -> { name, draw, open, isOpen, close, menus, x, y, w, h, grow } (filled in below)
local APPKEYS = { "sys", "email", "stock", "bank", "casino", "notepad", "settings" }

local UI = (function()
local LINE = 0x969696
local depth = 0                -- > 0 while the system itself is drawing (no window shift)
local menuRegs, dockRegs = {}, {}
local dockSig, menuSig = nil, nil
local press = nil              -- what the mouse button is holding: an icon, a window
local lastClick = { t = -9 }
local picked = nil             -- selected desktop icon
local toast, toastSaid = nil, {}
local U = {}

---------------------------------------------------------------- pictures
-- an icon with its top left corner at cell x, y. dim = pressed look
local cover = nil              -- while the desktop is painted: the window's place, icons stay behind it
local function hidden(x, y) return cover and x > cover[1] and x < cover[3] and y > cover[2] and y < cover[4] end
local function icon(x, y, kind, dim, light)
  local art = ICONS[kind]
  for r = 0, 4 do
    local a, b = art[r * 2 + 1], art[r * 2 + 2]
    for c = 0, 9 do
      local xx, yy = x + c, y + r
      if xx >= 1 and xx <= W and yy >= 1 and yy <= H and not hidden(xx, yy) then
        local t, bt = gpu.px(xx, yy)
        local ct, cb2 = IPAL[a:sub(c + 1, c + 1)], IPAL[b:sub(c + 1, c + 1)]
        if ct or cb2 then
          if dim then ct, cb2 = ct and lerp(ct, 0, 0.35), cb2 and lerp(cb2, 0, 0.35) end
          t, bt = ct or t, cb2 or bt
        end
        if light and r == 4 and (c == 4 or c == 5) then bt = 0xCCFFFF end
        gpu.put(xx, yy, t, bt)
      end
    end
  end
  for _, m in ipairs(art.marks or {}) do
    local xx = x + m[1]
    if xx >= 1 and xx <= W and y + m[2] <= H and y + m[2] >= 1 and not hidden(xx, y + m[2]) then text(xx, y + m[2], m[3], dim and lerp(m[4], 0, 0.35) or m[4], dim and lerp(m[5], 0, 0.35) or m[5]) end
  end
end
U.icon = icon

---------------------------------------------------------------- where windows are
local function winState(key)
  if type(SETTINGS.win) ~= "table" then SETTINGS.win = {} end
  local s = SETTINGS.win[key]
  if type(s) ~= "table" then s = {}; SETTINGS.win[key] = s end
  return s
end
function U.isFull(key) return key ~= nil and APPS[key] ~= nil and winState(key).full == true end
-- the window in the app's own coordinates: x, y, w, h
local function geo(key)
  local a = APPS[key]
  if a.grow and U.isFull(key) then return 1, 2, W, H - 1 end
  return a.x, a.y, a.w, a.h
end
U.geo = geo
-- how far it is shifted on the screen
local function offset(key)
  local a, s = APPS[key], winState(key)
  if s.full then
    if a.grow then return 0, 0 end
    return floor((W - a.w) / 2) + 1 - a.x, floor((H - 1 - a.h) / 2) + 2 - a.y
  end
  local ox, oy = tonumber(s.x) or a.ox or 0, tonumber(s.y) or a.oy or 0
  return max(14 - a.x - a.w, min(W - 12 - a.x, ox)), max(2 - a.y, min(44 - a.y, oy))
end
U.offset = offset
local function rect(key)
  local x, y, w, h = geo(key)
  local ox, oy = offset(key)
  return x + ox, y + oy, w, h
end

local function dockKeys()
  local out, seen = {}, {}
  for _, k in ipairs(type(SETTINGS.dock) == "table" and SETTINGS.dock or {}) do
    if APPS[k] and not seen[k] then seen[k] = true; out[#out + 1] = k end
  end
  for _, k in ipairs(APPKEYS) do if not seen[k] then out[#out + 1] = k end end
  return out
end
local DSTEP = 12
local function dockX()
  local w = (#APPKEYS + 1) * DSTEP + 5
  return floor((W - w) / 2) + 1, w
end
local function dockHidden() return U.isFull(activeApp) end

-- apps draw through this: shifted to where the window is
local function enter()
  if depth > 0 then return end
  if activeApp and APPS[activeApp] then
    local ox, oy = offset(activeApp)
    local x, w = dockX()
    if dockHidden() then gpu.view(ox, oy, 2) else gpu.view(ox, oy, 2, 46, x, x + w - 1) end
  else gpu.view(0, 0, 2) end
end
U.enter = enter
function U.reset() depth = 0; enter() end
-- the system draws through this: real screen positions
local function sys(fn, ...)
  depth = depth + 1
  gpu.view()
  local a = fn(...)
  depth = max(0, depth - 1)
  if depth == 0 then enter() end
  return a
end
U.sys = sys
function U.app(fn)                        -- an app drawing in the middle of a system redraw
  local d = depth
  depth = 0
  enter()
  fn()
  depth = d
  if d > 0 then gpu.view() end
end
-- a position inside the front window -> on the screen
function U.toScreen(x, y)
  if depth > 0 or not activeApp or not APPS[activeApp] then return x, y end
  local ox, oy = offset(activeApp)
  return x + ox, y + oy
end

---------------------------------------------------------------- desktop icons
-- They sit on an invisible grid, counted from the top right corner.
local GX, GY, GC, GR = 13, 6, 12, 7
local function slotXY(c, r) return W - 12 - c * GX, 3 + r * GY end
local function deskIcons()
  if type(SETTINGS.icons) ~= "table" then SETTINGS.icons = {} end
  local used = {}
  for i, k in ipairs(APPKEYS) do
    local s = SETTINGS.icons[k]
    if type(s) ~= "table" or not tonumber(s.c) or not tonumber(s.r) then s = { c = 0, r = i - 1 }; SETTINGS.icons[k] = s end
    s.c, s.r = max(0, min(GC - 1, floor(s.c))), max(0, min(GR - 1, floor(s.r)))
    if not s.off then
      local n = 0
      while used[s.c * 10 + s.r] and n < GC * GR do      -- never two on one spot
        s.r = s.r + 1
        if s.r >= GR then s.r, s.c = 0, (s.c + 1) % GC end
        n = n + 1
      end
      used[s.c * 10 + s.r] = k
    end
  end
  return SETTINGS.icons, used
end

local function badge(key)
  if key == "email" then
    local n = MAIL and MAIL.unread() or 0
    if n > 0 then return " " .. (n > 99 and "99+" or tostring(n)) .. " " end
  elseif key == "casino" and CAS and CAS.alert() then return " ! " end
end

local function deskIcon(x, y, key, sel)
  icon(x + 1, y, key, sel)
  local b = badge(key)
  if b and not hidden(x + 13 - #b, y) and not hidden(x + 12, y) then text(x + 13 - #b, y, b, 0xFFFFFF, 0xCC0000) end
  local name = APPS[key].name
  local nx = x + floor((12 - #name) / 2)
  for i = 1, #name do                       -- the label sits on the wallpaper
    local xx = nx + i - 1
    if xx >= 1 and xx <= W and y + 5 <= H and not hidden(xx, y + 5) then
      local t = gpu.px(xx, y + 5)
      text(xx, y + 5, name:sub(i, i), 0xFFFFFF, sel and K.navy or lerp(t, 0, 0.35))
    end
  end
end

local function desktop()
  local x1, y1, w1, h1 = 0, 99, 0, 0
  if activeApp and APPS[activeApp] then
    x1, y1, w1, h1 = rect(activeApp)
    if U.isFull(activeApp) then
      fill(1, 2, W, H - 1, 0x000000)         -- full screen: nothing but the window
      return
    end
  end
  local a, b = max(1, x1 + 1), min(W, x1 + w1 - 2)   -- cells the window covers
  for y = 1, H do
    if y > y1 and y < y1 + h1 - 1 and b >= a then
      WALL.paint(y, 1, a - 1); WALL.paint(y, b + 1, W)
    else WALL.paint(y, 1, W) end
  end
  local list = deskIcons()
  cover = w1 > 0 and { x1, y1, x1 + w1 - 1, y1 + h1 - 1 } or nil
  for _, k in ipairs(APPKEYS) do
    local s = list[k]
    if not s.off then
      local x, y = slotXY(s.c, s.r)
      if not (x >= a and x + 11 <= b and y > y1 and y + 5 < y1 + h1 - 1) then deskIcon(x, y, k, picked == k) end
    end
  end
  cover = nil
  if w1 > 0 then                             -- the window's shadow
    gpu.shade(x1 + w1, y1 + 1, 1, h1, 0.55)
    gpu.shade(x1 + 1, y1 + h1 - 1, w1 - 1, 2, 0.55, true)
  end
end

---------------------------------------------------------------- window frame
local LIGHTS = { { 0xFF4940, 0xCC2440 }, { 0xFFB640, 0xCC9240 }, { 0x33DB40, 0x00B640 } }
-- drawn by the app inside its window (its own coordinates)
function U.title(s)
  local x, y, w = geo(activeApp)
  local ox, oy = offset(activeApp)
  local full = U.isFull(activeApp)
  text(x + 1, y, string.rep("▀", w - 2), 0xF0F0F0, 0xE1E1E1)
  if full then text(x, y, "▀", 0xF0F0F0, 0xE1E1E1); text(x + w - 1, y, "▀", 0xF0F0F0, 0xE1E1E1)
  else                                       -- round corners
    local a, b = gpu.px(max(1, min(W, x + ox)), y + oy), gpu.px(max(1, min(W, x + w - 1 + ox)), y + oy)
    text(x, y, "▗", 0xE1E1E1, a); text(x + w - 1, y, "▖", 0xE1E1E1, b)
  end
  fill(x + 1, y + 1, w - 2, 1, 0xE1E1E1)
  for i, c in ipairs(LIGHTS) do text(x + i * 2, y + 1, "●", c[1], 0xE1E1E1) end
  local room = w - 24
  if unicode.len(s) > room then s = unicode.sub(s, 1, room - 3) .. "..." end
  text(x + floor((w - unicode.len(s)) / 2), y + 1, s, 0x2D2D2D, 0xE1E1E1)
  text(x + 1, y + 2, string.rep("▀", w - 2), 0xD2D2D2, 0xC3C3C3)
  for r = 1, 2 do                            -- the sides, half a cell wide like the rest of the frame
    local c = r == 1 and 0xE1E1E1 or 0xC3C3C3
    if full then text(x, y + r, " ", c, c); text(x + w - 1, y + r, " ", c, c)
    elseif y + r + oy <= H then
      local a, b = gpu.px(max(1, min(W, x + ox)), y + r + oy), gpu.px(max(1, min(W, x + w - 1 + ox)), y + r + oy)
      text(x, y + r, "▐", c, a); text(x + w - 1, y + r, "▌", c, b)
    end
  end
end
-- the whole frame; inner = color of the inside
function U.frame(s, inner)
  local x, y, w, h = geo(activeApp)
  local ox, oy = offset(activeApp)
  local full = U.isFull(activeApp)
  -- edges are half a cell wide; the other half shows what is behind the window
  local back = {}
  for r = 3, h - 2 do
    local yy = y + r + oy
    if yy >= 1 and yy <= H then
      back[r] = { (gpu.px(max(1, min(W, x + ox)), yy)), (gpu.px(max(1, min(W, x + w - 1 + ox)), yy)) }
    end
  end
  local yb = y + h - 1 + oy
  local low = {}
  if yb >= 1 and yb <= H then for c = 0, w - 1 do local _, b = gpu.px(max(1, min(W, x + c + ox)), yb); low[c] = b end end
  U.title(s)
  fill(x + 1, y + 3, w - 2, h - 4, inner or K.face)
  for r = 3, h - 2 do
    local b = back[r]
    if b then
      if full then text(x, y + r, " ", K.face, inner or K.face); text(x + w - 1, y + r, " ", K.face, inner or K.face)
      else text(x, y + r, "▐", K.edge, b[1]); text(x + w - 1, y + r, "▌", K.edge, b[2]) end
    end
  end
  if full then fill(x, y + h - 1, w, 1, K.face)
  else
    for c = 0, w - 1 do
      if low[c] then text(x + c, y + h - 1, (c == 0 or c == w - 1) and " " or "▀", K.face, low[c]) end
    end
  end
end

---------------------------------------------------------------- Dock
local function trashFull()
  for _, k in ipairs(APPKEYS) do if deskIcons()[k].off then return true end end
  return false
end
local function dockSlot(i) local x = dockX(); return x + 2 + (i - 1) * DSTEP + 1 + (i > #APPKEYS and 2 or 0) end
local function dock(force)
  if dockHidden() then dockRegs, dockSig = {}, nil; return end
  local keys = dockKeys()
  local sig = { press and press.dockKey or "", trashFull() and "T" or "" }
  for _, k in ipairs(keys) do sig[#sig + 1] = k .. (APPS[k].isOpen() and "*" or "") .. (badge(k) or "") end
  sig = table.concat(sig, ",")
  if sig == dockSig and not force then return end
  dockSig, dockRegs = sig, {}
  local x, w = dockX()
  for y = 46, 50 do WALL.paint(y, x, x + w - 1) end
  -- a glass shelf: the wallpaper shines through
  for y = 48, 50 do
    local inset = (50 - y) * 2 + 1
    for xx = x + inset, x + w - 1 - inset do
      local t, b = gpu.px(xx, y)
      if y == 48 then b = lerp(b, 0xFFFFFF, 0.70)
      else t, b = lerp(t, 0xFFFFFF, 0.42), lerp(b, 0xFFFFFF, y == 50 and 0.62 or 0.42) end
      gpu.put(xx, y, t, b)
    end
  end
  for i, k in ipairs(keys) do
    local ix = dockSlot(i)
    icon(ix, 46, k, press and press.dockKey == k, APPS[k].isOpen())
    local b = badge(k)
    if b then text(ix + 11 - #b, 46, b, 0xFFFFFF, 0xCC0000) end
    region(dockRegs, ix - 1, 46, DSTEP, 5, k)
  end
  local sx = dockSlot(#keys + 1) - 3          -- the line before the Trash
  for y = 48, 50 do local t, b = gpu.px(sx, y); gpu.put(sx, y, y == 48 and t or lerp(t, 0, 0.35), lerp(b, 0, 0.35)) end
  icon(sx + 3, 46, trashFull() and "trashfull" or "trash")
  region(dockRegs, sx + 2, 46, DSTEP, 5, "trash")
end

---------------------------------------------------------------- menu bar
local function clockText(t)
  if not clockOK then return "--:--" end
  local e = toEastern(t)
  return e.wday .. " " .. fmtTray(t)
end
local function windowMenu()
  local key = activeApp
  return {
    { "Minimize", function() U.hide() end },
    { U.isFull(key) and "Leave Full Screen" or "Full Screen", function() U.toggleFull(key) end },
    { "Put Back in Place", function() local s = winState(key); s.x, s.y = nil, nil; if s.full then U.toggleFull(key) else saveSettings() end end },
    { "-" },
    { "Close Window", function() APPS[key].close() end },
  }
end
local function putBack(k)
  local s = deskIcons()[k]
  s.off = nil
  deskIcons(); saveSettings()
end
local function cleanUp()
  SETTINGS.icons = {}
  deskIcons(); saveSettings()
end
local function deskMenu()
  return {
    { "Clean Up Icons", cleanUp },
    { "Change Wallpaper...", function() openSettings("desktop") end },
  }
end
local function trashMenu()
  local items = {}
  for _, k in ipairs(APPKEYS) do
    if deskIcons()[k].off then items[#items + 1] = { "Put back " .. APPS[k].name, function() putBack(k) end } end
  end
  if #items == 0 then items[1] = { "The Trash is empty", function() end }; items[2] = { "Drag a desktop icon here to remove it", function() end } end
  return items
end
local function goMenu()
  local items = {}
  for _, k in ipairs(APPKEYS) do items[#items + 1] = { (APPS[k].isOpen() and "● " or "  ") .. APPS[k].name, function() APPS[k].open() end } end
  return items
end
local function openMenu(x, items) popupMenu(x, 2, items, { screen = true, bar = x }) end

local function menubar(force)
  local t = now()
  local list = { { "◆", function() return {
      { "About This Computer...", function() openSettings("about") end },
      { "Settings...", function() openSettings() end },
      { "-" },
      { "Lock Screen", function() LOCK.lock() end },
      { REMOTE.active() and "Disconnect Remote..." or "Shut Down...", function() confirmExit() end },
    } end } }
  local app = activeApp and APPS[activeApp]
  if app then
    for _, m in ipairs(app.menus and app.menus() or { { app.name, function() return { { "Close " .. app.name, app.close } } end } }) do list[#list + 1] = m end
    list[#list + 1] = { "Window", windowMenu }
  else
    list[#list + 1] = { tostring(SETTINGS.systemName or "Lymanos"), deskMenu }
  end
  list[#list + 1] = { "Go", goMenu }
  local unread, turn = MAIL and MAIL.unread() or 0, CAS and CAS.alert()
  local pw = floor(computer.energy() / max(1, computer.maxEnergy()) * 100 + 0.5)
  local open = overlay and overlay.bar
  local sig = { clockText(t), unread, tostring(turn), pw, PLAYER_NAME, tostring(open) }
  for _, m in ipairs(list) do sig[#sig + 1] = m[1] end
  sig = table.concat(sig, "|")
  if sig == menuSig and not force then return end
  menuSig, menuRegs = sig, {}
  local B, F = 0xE1E1E1, 0x1E1E1E
  fill(1, 1, W, 1, B)
  local x = 2
  for i, m in ipairs(list) do
    local s = "  " .. m[1] .. "  "
    if i == 1 then s = "  ◆  " end
    local w = unicode.len(s)
    local on = open == x
    text(x, 1, s, on and 0xFFFFFF or (i == 1 and K.navy or F), on and K.navy or B)
    local mx, fn = x, m[2]
    region(menuRegs, x, 1, w, 1, function() openMenu(mx, fn()) end)
    x = x + w
  end
  -- right side, from the edge inwards
  local r = W
  local function right(s, f, b, fn)
    local w = unicode.len(s)
    r = r - w
    text(r, 1, s, f or F, b or B)
    if fn then local rx = r; region(menuRegs, r, 1, w, 1, function() fn(rx) end) end
  end
  right("  " .. tostring(PLAYER_NAME) .. " ", F, B, function() openMenu(W - 28, {
    { "Change Name...", function() openSettings("general") end }, { "Lock Screen", function() LOCK.lock() end } }) end)
  right("  " .. clockText(t), F, B, function()
    local e = toEastern(now())
    openMenu(W - 42, {
      { e.wday .. ", " .. ({ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" })[e.month]
        .. " " .. e.day .. ", " .. e.year, function() end },
      { "-" },
      { SETTINGS.clock24 and "Use a 12-hour clock" or "Use a 24-hour clock", function() SETTINGS.clock24 = not SETTINGS.clock24; saveSettings() end },
    })
  end)
  right(" " .. pw .. "%", F, B, function() APPS.sys.open("memory"); drawAll() end)
  local n = max(0, min(4, floor(pw / 25 + 0.5)))
  right("▌", F, B)
  r = r - 4
  fill(r, 1, 4, 1, 0xB4B4B4)
  if n > 0 then fill(r, 1, n, 1, pw <= 20 and 0xCC0000 or 0x339240) end
  right("  ", F, B)
  if unread > 0 then right(" @ " .. unread .. " new ", 0xFFFFFF, 0xCC0000, function() EMAIL.open(); drawAll() end) end
  if turn then right(" ♠ Your turn! ", 0xFFFFFF, 0x339240, function() CAS.open(); drawAll() end) end
end

---------------------------------------------------------------- pop-up notes
-- a small note under the menu bar for a few seconds
function U.note(title, s, app)
  toast = { title = tostring(title), s = tostring(s):gsub("%c", " "), app = app, till = computer.uptime() + 7 }
end
-- an error in the background: said once a minute, not over and over
function U.oops(title, e)
  local up = computer.uptime()
  if up - (toastSaid[title] or -99) < 60 then return end
  toastSaid[title] = up
  U.note(title, "Error: " .. tostring(e), nil)
end
local NW = 44
local function drawToast()
  if not toast then return end
  if computer.uptime() > toast.till then
    toast = nil
    if not overlay and not LOCK.isLocked() then drawAll() end
    return
  end
  if overlay or LOCK.isLocked() then return end
  local x = W - NW - 1
  fill(x, 2, NW, 4, 0x1E1E1E)
  text(x, 5, string.rep("▄", NW), 0x3C3C3C, 0x1E1E1E)
  textW(x + 2, 3, NW - 4, toast.title, 0xFFFFFF, 0x1E1E1E)
  textW(x + 2, 4, NW - 4, toast.s, 0xC3C3C3, 0x1E1E1E)
end
U.toast = function() if toast then sys(drawToast) end end

---------------------------------------------------------------- windows: hide, full screen, switch
function U.hide()
  activeApp = nil
  drawAll()
end
function U.toggleFull(key)
  local s = winState(key)
  s.full = (not s.full) or nil
  saveSettings()
  if APPS[key].resized then APPS[key].resized() end
  drawAll()
end
-- Ctrl+Tab: the next open window
function U.nextWindow()
  local keys = dockKeys()
  local at = 0
  for i, k in ipairs(keys) do if k == activeApp then at = i end end
  for i = 1, #keys do
    local k = keys[(at + i - 1) % #keys + 1]
    if k ~= activeApp and APPS[k].isOpen() then APPS[k].open(); drawAll(); return end
  end
end

---------------------------------------------------------------- the mouse
local function ghostAt(x, y)
  if press.under then gpu.ungrab(press.under) end
  press.under = gpu.grab(x - 5, y - 2, 10, 5)
  icon(x - 5, y - 2, press.key)
end
local function endGhost() if press and press.under then gpu.ungrab(press.under); press.under = nil end end

local function openFromDock(k)
  if activeApp == k then activeApp = nil else APPS[k].open() end
  drawAll()
end

local function moveWindow(x, y)
  local key = press.key
  local s, a = winState(key), APPS[key]
  local x0, y0, w, h = rect(key)
  s.x, s.y = press.ox + x - press.x, press.oy + y - press.y
  local ox, oy = offset(key)
  s.x, s.y = ox, oy
  local x1, y1 = rect(key)
  if x1 == x0 and y1 == y0 then return end
  -- the graphics card moves the picture in one go; only what appears is painted
  local dx1, dw = dockX()
  local sx, sw = max(1, x0), min(W, x0 + w - 1) - max(1, x0) + 1
  local sh = min(45, y0 + h - 1) - y0 + 1
  local vis = min(sh, 45 - y1 + 1)
  gpu.copy(sx, y0, sw, vis, x1 - x0, y1 - y0)
  local function blank(bx, by, bw, bh)       -- parts that were off the screen: filled in when you let go
    if bw > 0 and bh > 0 then fill(bx, by, bw, bh, K.face) end
  end
  if x1 + (sx - x0) > 1 then blank(max(1, x1 + 1), y1 + 3, x1 + (sx - x0) - max(1, x1 + 1), h - 4) end
  local got = x1 + (sx - x0) + sw
  blank(got, y1 + 3, min(W, x1 + w - 2) - got + 1, h - 4)
  blank(max(1, x1 + 1), y1 + vis, min(W, x1 + w - 2) - max(1, x1 + 1) + 1, y1 + h - 2 - (y1 + vis) + 1)
  desktop(); dock(true); menubar(true)
end

-- a click the system handles itself. true = done with
function U.touch(x, y, btn)
  local up = computer.uptime()
  if toast and y >= 2 and y <= 5 and x >= W - NW - 1 and x < W - 1 then
    local app = toast.app
    toast = nil
    if app and btn ~= 1 then APPS[app].open() end
    drawAll()
    return true
  end
  if y == 1 then hit(menuRegs, x, y); return true end
  if not dockHidden() then
    for _, r in ipairs(dockRegs) do
      if x >= r.x and x < r.x + r.w and y >= r.y then
        if r.fn == "trash" then
          local items = trashMenu()
          popupMenu(x - 10, 46 - #items - 1, items, { screen = true })
          return true
        end
        press = { kind = "dock", key = r.fn, dockKey = r.fn, x = x, y = y, at = up }
        dock()
        return true
      end
    end
    local dx, dw = dockX()
    if y >= 48 and x >= dx and x < dx + dw then return true end
  end
  if activeApp and APPS[activeApp] then
    local x0, y0, w, h = rect(activeApp)
    if x >= x0 and x < x0 + w and y >= y0 and y < y0 + h then
      if y > y0 + 2 then return false end      -- inside: the app's own
      local c = x - x0
      if c <= 7 then
        local key = activeApp
        if c <= 3 then APPS[key].close() elseif c <= 5 then U.hide() else U.toggleFull(key) end
      elseif lastClick.key == activeApp and up - lastClick.t < 0.6 then
        lastClick = { t = -9 }
        U.toggleFull(activeApp)
      else
        lastClick = { t = up, key = activeApp }
        if not U.isFull(activeApp) then
          local ox, oy = offset(activeApp)
          press = { kind = "win", key = activeApp, x = x, y = y, ox = ox, oy = oy, at = up }
        end
      end
      return true
    end
    if U.isFull(activeApp) then return true end
  end
  -- the desktop
  local list = deskIcons()
  local was = picked
  picked = nil
  for _, k in ipairs(APPKEYS) do
    local s = list[k]
    local ix, iy = slotXY(s.c, s.r)
    if not s.off and x >= ix and x < ix + 12 and y >= iy and y < iy + GY then
      if btn == 1 then
        picked = k
        popupMenu(x, y, { { "Open " .. APPS[k].name, function() APPS[k].open() end },
          { "Move to Trash", function() s.off = true; picked = nil; saveSettings() end } }, { screen = true })
        return true
      end
      if lastClick.key == "icon" .. k and up - lastClick.t < 0.7 then
        lastClick = { t = -9 }
        APPS[k].open()
        drawAll()
        return true
      end
      picked = k
      lastClick = { t = up, key = "icon" .. k }
      press = { kind = "icon", key = k, x = x, y = y, at = up }
      drawAll()
      return true
    end
  end
  if btn == 1 then popupMenu(x, y, deskMenu(), { screen = true }); return true end
  if was then drawAll() end
  return true
end

function U.drag(x, y)
  if not press then return false end
  if x < 1 or y < 1 or (x == press.lx and y == press.ly) then return true end
  if not press.lx and x == press.x and y == press.y then return true end
  press.lx, press.ly = x, y
  sys(function()
    if press.kind == "win" then moveWindow(x, y)
    else ghostAt(x, y) end
  end)
  return true
end

function U.drop(x, y)
  local p = press
  if not p then return false end
  if p.lx and (x or 0) < 1 then x, y = p.lx, p.ly end        -- let go outside the screen
  sys(endGhost)
  press = nil
  if p.kind == "win" then
    if p.lx then lastClick = { t = -9 }; saveSettings(); drawAll() end
    return true
  end
  if not p.lx then
    if p.kind == "dock" then openFromDock(p.key) end
    return true
  end
  lastClick = { t = -9 }
  local list, used = deskIcons()
  local dx, dw = dockX()
  local onDock = not dockHidden() and y >= 46 and x >= dx and x < dx + dw
  local trashX = dockSlot(#APPKEYS + 1)
  if onDock and p.kind == "icon" then
    if x >= trashX - 2 then list[p.key].off = true; picked = nil end
  elseif onDock then                         -- a new place in the Dock
    local to = max(1, min(#APPKEYS, floor((x - dx - 2) / DSTEP) + 1))
    local keys = dockKeys()
    for i, k in ipairs(keys) do if k == p.key then table.remove(keys, i); break end end
    table.insert(keys, to, p.key)
    SETTINGS.dock = keys
  elseif y >= 2 then                         -- a new place on the desktop
    local c = max(0, min(GC - 1, floor((W - x) / GX)))
    local r = max(0, min(GR - 1, floor((y - 3) / GY)))
    local s = list[p.key]
    local there = used[c * 10 + r]
    if there and there ~= p.key and not s.off then list[there].c, list[there].r = s.c, s.r end    -- swap places
    s.off, s.c, s.r = nil, c, r
    picked = p.key
  end
  saveSettings()
  drawAll()
  return true
end

function U.pressed() return press ~= nil end
-- a click in the Dock without a "button let go" event (a click on the screen block itself)
function U.tick()
  if press and not press.lx and computer.uptime() - press.at > 0.35 then
    if press.kind == "dock" then U.drop(press.x, press.y) end
  end
end
function U.cancel() press = nil end

function U.drawBack() sys(desktop) end
function U.drawFront(force) sys(function() dock(force); menubar(force) end) end
function U.menuAt(x, y) return y == 1 and hit(menuRegs, x, y) end

---------------------------------------------------------------- start-up picture
function U.boot(step, of)
  sys(function()
    if step == 0 then fill(1, 1, W, H, 0xE1E1E1) end
    local x, y = floor(W / 2) - 9, 14
    if step == 0 then                        -- the logo, twice as big
      local art = ICONS.logo
      for r = 1, 10 do for c = 1, 10 do
        local col = IPAL[art[r]:sub(c, c)]
        if col then fill(x + (c - 1) * 2, y + r - 1, 2, 1, col) end
      end end
      textW(1, y + 12, W, tostring(SETTINGS.systemName or "Lymanos"), 0x5A5A5A, 0xE1E1E1, "center")
    end
    local bw = 30
    local bx = floor((W - bw) / 2) + 1
    fill(bx, y + 15, bw, 1, 0xC3C3C3)
    if step > 0 then fill(bx, y + 15, floor(bw * step / of), 1, 0x878787) end
  end)
  gpu.flush()
end

return U
end)()

-------------------------------------------------------- MENUS & DIALOGS
local dialogQueue = {}

-- show a dialog now, or after the one currently open
local function showOrQueue(fn)
  if overlay and overlay.modal then dialogQueue[#dialogQueue + 1] = fn else fn() end
end

local function nextDialogOrRedraw()
  if #dialogQueue > 0 then table.remove(dialogQueue, 1)()
  elseif running then drawAll() end
end

local function closeOverlay()
  overlay = nil
  nextDialogOrRedraw()
end

-- items = { { label, function }, { "-" }, ... }. x, y are positions inside the
-- front window unless opts.screen is set
popupMenu = function(x, y, items, opts)
  opts = opts or {}
  if not opts.screen then x, y = UI.toScreen(x, y) end
  local w = 12
  for _, it in ipairs(items) do w = max(w, unicode.len(it[1]) + 6) end
  local h = #items + 1
  x, y = max(1, min(W - w, x)), max(2, min(H - h, y))
  UI.sys(function()
    overlay = { regions = {}, bar = opts.bar }
    drawAll(true)       -- redraw underneath, then the menu on top
    local b = 0xF0F0F0
    fill(x, y, w, #items, b)
    for i, it in ipairs(items) do
      local iy = y + i - 1
      if it[1] == "-" then
        text(x + 1, iy, string.rep("─", w - 2), K.line2, b)
      else
        text(x + 2, iy, " " .. it[1], 0x1E1E1E, b)
        region(overlay.regions, x, iy, w, 1, function()
          overlay = { regions = {}, busy = true }
          it[2]()
          if overlay and overlay.busy then overlay = nil; nextDialogOrRedraw() end
        end)
      end
    end
    for c = 0, w - 1 do                       -- round lower corners
      local _, low = gpu.px(x + c, y + h - 1)
      local up = gpu.px(x + c, y + h - 1)
      gpu.put(x + c, y + h - 1, (c > 0 and c < w - 1) and b or up, low)
    end
    gpu.shade(x + w, y + 1, 1, h - 1, 0.55)
    gpu.shade(x + 1, y + h, w, 1, 0.55, true)
  end)
end

-- buttons = { { label, function }, ... }; the first one is the main (blue) one, on the right
dialog = function(title, lines, buttons)
  if lockedFlag then      -- the lock screen is up: show it after unlocking
    dialogQueue[#dialogQueue + 1] = function() dialog(title, lines, buttons) end
    return
  end
  local w = max(56, #buttons * 16 + 20)
  for _, l in ipairs(lines) do w = max(w, unicode.len(l) + 19) end
  w = min(W - 2, w)
  local h = max(12, #lines + 8)
  local x, y = floor((W - w) / 2) + 1, max(2, floor((44 - h) / 2))
  local kind = activeApp or "logo"
  for k, a in pairs(APPS) do if title:find(a.name, 1, true) then kind = k end end
  if title:find("Bonus") or title:find("Salary") then kind = "bank" end
  UI.sys(function()
    overlay = { regions = {}, modal = true, reshow = function() dialog(title, lines, buttons) end, at = computer.uptime() }
    drawAll(true)
    sheet(x, y, w, h, title, overlay.regions, closeOverlay)
    UI.icon(x + 3, y + 3, kind)
    for i, l in ipairs(lines) do text(x + 16, y + 2 + i, unicode.sub(l, 1, w - 18), i == 1 and K.black or 0x3C3C3C, K.face) end
    local bx = x + w - 2
    for i, b in ipairs(buttons) do
      local bw = max(14, unicode.len(b[1]) + 6)
      bx = bx - bw
      local function go()
        overlay = { regions = {}, modal = true, busy = true }
        if b[2] then b[2]() end
        if overlay and overlay.busy then overlay = nil; nextDialogOrRedraw() end
      end
      button(overlay.regions, bx, y + h - 4, bw, b[1], go, i == 1)
      if #buttons == 1 then overlay.enter = go end      -- Enter works when there is only one answer
      bx = bx - 1
    end
  end)
end

confirmExit = function()
  if NOTE and NOTE.unsaved() then
    dialog("Shut Down", { "Notepad has unsaved changes in " .. NOTE.docName() .. ".",
      "Save them before closing Lymanos?" }, {
      { "Save", function() if NOTE.save() then running = false end end },
      { "Don't Save", function() running = false end },
      { "Cancel" } })
    return
  end
  if REMOTE.active() then
    dialog("Disconnect Remote", { "Leave Lymanos on this computer?", "Everything is saved, and it opens on the main computer again." },
      { { "Disconnect", function() running = false end }, { "Cancel" } })
    return
  end
  dialog("Shut Down", { "Are you sure you want to shut down Lymanos?", "Everything is saved first." },
    { { "Shut Down", function() running = false end }, { "Cancel" } })
end

-- the Casino calls this when something changed while it is in the background
local function drawTaskbar() UI.drawFront() end

------------------------------------------------------------- BROKERAGE
-- Watchlist, price graphs and a paper-trading account (formerly "Stock Track").
-- Lives in its own function so it gets its own local-variable budget
-- (Lua allows only 200 locals in the main part of a file).
local ST = (function()
local inet = nil
do
  local a = component.list("internet")()
  if a then inet = component.proxy(a) end
end

-- reading the clock writes a small file, and pricing options asks for the time
-- a lot: inside Brokerage it is read at most twice a second
local now = (function(read)
  local t, at = nil, 0
  return function()
    local up = computer.uptime()
    if not t or up - at >= 0.5 or up < at then t, at = read(), up end
    return t
  end
end)(now)


-- dark "monitor" colors (same family as gtgraphs / the archive's Storage Report)
local G = {
  bg = 0x0B0B0B, panel = 0x161616, alt = 0x1B1B1B, header = 0x0E2A38, text = 0xE6E6E6,
  dim = 0x8C8C8C, dark = 0x000000, accent = 0x00C8FF, good = 0x3FE06A, warn = 0xFFB000,
  bad = 0xFF4D4D, grid = 0x333333, axis = 0x6E6E6E, button = 0x2E4A5A, track = 0x2A2A2A,
  gold = 0xE8C547, violet = 0xB07CFF,
}
local SK = { up = G.good, down = G.bad, flat = G.dim, prevLine = G.axis, grid = G.grid }

local stocks = { tickers = {}, history = {} }   -- saved
local quotes = {}           -- live: sym -> { price, prev, high, low, time, name, currency, err }
local stockSel = nil        -- selected ticker
local stockView = "dashboard"   -- "dashboard" | "details" | "portfolio" | "trade"
local stockInput, stockFocus = "", false
local stockMsg = inet and "Ready." or "No Internet Card found - install one to get prices."
local stockOpen = false
local nextRefresh = 0       -- computer.uptime() of the next refresh
local stockRegions = {}     -- rebuilt by drawStockWindow
local backoff = 0           -- extra delay after errors (rate limiting)
local V = { range = 2, pfRange = 1, hScroll = 0, oScroll = 0, aScroll = 0, dirty = false, savedAt = 0,
            gsel = nil, psel = nil }   -- view state (one table = one local)

-- crypto (-USD) and forex (=X) trade around the clock
local function alwaysOpen(sym) return sym:find("%-USD$") or sym:find("=X$") end
local function perDay(sym) return alwaysOpen(sym) and 288 or 78 end   -- 5-minute bars per day

------------------------------------------------------------ PACKED SERIES
-- Prices are kept 4 bytes each inside one string (7 significant digits)
-- instead of two Lua number lists (32 bytes a point), so ten times the
-- history fits in about the same RAM. Points sit on a fixed time step;
-- runs = { start, count, start, count, ... } - one run per stretch without
-- gaps (a trading session). Works on Lua 5.2 and 5.3.
local SR = {}
local HEX = {}
for i = 0, 255 do HEX[string.char(i)] = string.format("%02x", i) end

function SR.enc(v)
  if type(v) ~= "number" or v ~= v or v <= 0 or v == math.huge then return "\0\0\0\0" end
  local e = floor(math.log(v, 10))
  local m = floor(v / 10 ^ (e - 6) + 0.5)
  if m >= 10000000 then m, e = floor(m / 10 + 0.5), e + 1 end
  if m < 1000000 then m, e = m * 10, e - 1 end
  local x = e + 122                                   -- (e - 6) + 128
  if x < 1 or x > 255 then return "\0\0\0\0" end
  return string.char(x, floor(m / 65536), floor(m / 256) % 256, m % 256)
end

function SR.dec(s, i)
  local a, b, c, d = s:byte(i * 4 - 3, i * 4)
  if not a or a == 0 then return nil end
  return (b * 65536 + c * 256 + d) * 10 ^ (a - 128)
end

function SR.new(step, maxN) return { step = step, max = maxN, runs = {}, data = "" } end
function SR.count(S) return floor(#S.data / 4) end

function SR.lastT(S)
  local r = S.runs
  local k = #r
  if k == 0 then return nil end
  return r[k - 1] + (r[k] - 1) * S.step
end

function SR.trim(S)
  local extra = SR.count(S) - S.max
  if extra <= 0 then return end
  S.data = S.data:sub(extra * 4 + 1)
  local r = S.runs
  while extra > 0 and #r > 0 do
    if r[2] <= extra then
      extra = extra - r[2]
      table.remove(r, 1); table.remove(r, 1)
    else
      r[1], r[2], extra = r[1] + extra * S.step, r[2] - extra, 0
    end
  end
end

-- add a value at time t (same step = replace). buf: collect bytes, SR.commit later
function SR.put(S, t, v, buf)
  if type(t) ~= "number" or type(v) ~= "number" then return false end
  local slot = floor(t / S.step) * S.step
  local last = SR.lastT(S)
  if last and slot < last then return false end
  local e = SR.enc(v)
  if last and slot == last then
    if buf and #buf > 0 then buf[#buf] = e
    else
      if S.data:sub(-4) == e then return false end
      S.data = S.data:sub(1, -5) .. e
    end
    return true
  end
  local r, k = S.runs, #S.runs
  if last and slot == last + S.step then r[k] = r[k] + 1
  else r[k + 1], r[k + 2] = slot, 1 end
  if buf then buf[#buf + 1] = e
  else S.data = S.data .. e; SR.trim(S) end
  return true
end

function SR.commit(S, buf)
  if #buf > 0 then S.data = S.data .. table.concat(buf); SR.trim(S) end
end

-- fn(i, t, v, startsRun) for points from..to
function SR.each(S, fn, from, to)
  local r, i = S.runs, 0
  from, to = from or 1, to or math.huge
  for k = 1, #r, 2 do
    local n = r[k + 1]
    if i + n >= from then
      for j = max(1, from - i), n do
        local idx = i + j
        if idx > to then return end
        fn(idx, r[k] + (j - 1) * S.step, SR.dec(S.data, idx), j == 1)
      end
    end
    i = i + n
  end
end

function SR.time(S, idx)
  local r = S.runs
  for k = 1, #r, 2 do
    if idx <= r[k + 1] then return r[k] + (idx - 1) * S.step end
    idx = idx - r[k + 1]
  end
end

-- index where each Eastern calendar day starts (oldest first), from times only
local function nextMidnight(t)
  local e = toEastern(t)
  return t - (e.hour * 3600 + e.min * 60 + e.sec) + 86400
end
function SR.dayStarts(S)
  local out, r, base = {}, S.runs, 0
  local lastDay
  for k = 1, #r, 2 do
    local t0, n = r[k], r[k + 1]
    local t1 = t0 + (n - 1) * S.step
    local m = nextMidnight(t0)
    local d0 = floor((m - 86400 + 7200) / 86400)
    if d0 ~= lastDay then out[#out + 1] = base + 1; lastDay = d0 end
    while m <= t1 do
      out[#out + 1] = base + 1 + ceil((m - t0) / S.step)
      lastDay = floor((m + 7200) / 86400)
      m = m + 86400
    end
    base = base + n
  end
  return out
end

-- save as "start:count,start:count hexbytes"; written in pieces (no big strings)
function SR.write(f, S)
  local rs = {}
  for k = 1, #S.runs, 2 do rs[#rs + 1] = string.format("%d:%d", S.runs[k], S.runs[k + 1]) end
  f:write(#rs > 0 and table.concat(rs, ",") or "-", " ")
  for i = 1, #S.data, 512 do f:write((S.data:sub(i, i + 511):gsub(".", HEX))) end
end

function SR.read(S, runsTxt, hex)
  S.runs, S.data = {}, ""
  for t0, n in (runsTxt or ""):gmatch("(%d+):(%d+)") do
    S.runs[#S.runs + 1] = tonumber(t0); S.runs[#S.runs + 1] = tonumber(n)
  end
  local parts = {}
  for i = 1, #(hex or ""), 2048 do
    parts[#parts + 1] = hex:sub(i, i + 2047):gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
  end
  S.data = table.concat(parts)
  local want = 0
  for k = 2, #S.runs, 2 do want = want + S.runs[k] end
  if want ~= SR.count(S) then S.runs, S.data = {}, "" end    -- damaged line: start over
  SR.trim(S)
end

-- Price history per ticker (5-minute points). The file is plain text:
--   line 1: LSCSTOCKS 3
--   line 2: T AAPL MSFT ...
--   then  : H AAPL <runs> <hex>    (older version 2 files are converted)
local function histOf(sym)
  local h = stocks.history[sym]
  if not h then h = SR.new(300, CONFIG.STOCK_LOG_MAX); stocks.history[sym] = h end
  return h
end

local function saveStocks()
  local f = io.open(CONFIG.STOCK_FILE, "w")
  if not f then return end
  f:write("LSCSTOCKS 3\nT ", table.concat(stocks.tickers, " "), "\n")
  for _, sym in ipairs(stocks.tickers) do
    local h = stocks.history[sym]
    if h and SR.count(h) > 0 then
      f:write("H ", sym, " ")
      SR.write(f, h)
      f:write("\n")
    end
  end
  f:close()
  V.dirty, V.savedAt = false, computer.uptime()
end

local function loadStocks()
  local f = io.open(CONFIG.STOCK_FILE, "r")
  if not f then return end
  local first = f:read("*l")
  if first == "LSCSTOCKS 3" or first == "LSCSTOCKS 2" then
    local v3 = first == "LSCSTOCKS 3"
    for line in f:lines() do
      local kind, rest = line:match("^(%a) (.*)$")
      if kind == "T" then
        for sym in rest:gmatch("%S+") do stocks.tickers[#stocks.tickers + 1] = sym end
      elseif kind == "H" and v3 then
        local sym, runs, hex = rest:match("^(%S+) (%S+) ?(%x*)")
        if sym then SR.read(histOf(sym), runs, hex) end
      elseif kind == "H" then                               -- version 2: "t:price t:price ..."
        local sym, pts = rest:match("^(%S+)(.*)$")
        local h, buf = histOf(sym), {}
        for t, p in pts:gmatch("(%d+):([%-%d%.eE]+)") do SR.put(h, tonumber(t), tonumber(p), buf) end
        SR.commit(h, buf)
      end
    end
    f:close()
    if not v3 then saveStocks() end
  else
    -- very old (version 1) file: keep the ticker list only
    local raw = (first or "") .. (f:read("*a") or "")
    f:close()
    local list = raw:match("tickers%s*=%s*(%b{})") or raw:match('%["tickers"%]%s*=%s*(%b{})')
    raw = nil
    if list then for sym in list:gmatch('"([^"]+)"') do stocks.tickers[#stocks.tickers + 1] = sym end end
    saveStocks()
  end
  stockSel = stocks.tickers[1]
  if #stocks.tickers > 0 then stockOpen = true end
end

local function fmtPrice(p)
  if not p then return "--" end
  if math.abs(p) < 1 then return string.format("%.4f", p) end
  local whole = floor(math.abs(p))
  local s = commas(whole) .. string.format("%.2f", math.abs(p) - whole):sub(2)
  return (p < 0 and "-" or "") .. s
end

local function changeOf(q)
  if not q or not q.price or not q.prev or q.prev == 0 then return nil end
  local d = q.price - q.prev
  return d, d / q.prev * 100
end

local function fmtChange(q)
  local d, pct = changeOf(q)
  if not d then return "--", "--", SK.flat end
  local sign = d > 0 and "+" or (d < 0 and "-" or "")
  local col = d > 0 and SK.up or (d < 0 and SK.down or SK.flat)
  return sign .. fmtPrice(math.abs(d)), string.format("%s%.2f%%", sign, math.abs(pct)), col
end

local function fmtMarketTime(t)
  if not t then return "--" end
  local e = toEastern(t)
  local h, ap = h12(e)
  return string.format("%02d/%02d %d:%02d %s %s", e.month, e.day, h, e.min, ap, e.tz)
end

-- non-blocking HTTP queue -------------------------------------------------
local httpQueue, httpCur = {}, nil
local function urlEncode(s)
  return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end


-- kind "quote": just today's price (small reply, ~1.5 KB)
-- kind "bars":  5-minute prices for the graph (~12 KB) - only every few minutes.
--               A ticker with less than a day saved gets the last 5 days once.
local function quoteURL(sym, kind)
  if CONFIG.STOCK_PROVIDER == "finnhub" then
    return "https://finnhub.io/api/v1/quote?symbol=" .. urlEncode(sym) .. "&token=" .. tostring(CONFIG.FINNHUB_KEY)
  end
  local range = "1d"
  if kind == "bars" and not alwaysOpen(sym) then
    local h = stocks.history[sym]
    if not h or SR.count(h) < perDay(sym) then range = "5d" end
  end
  return "https://query1.finance.yahoo.com/v8/finance/chart/" .. urlEncode(sym)
    .. (kind == "bars" and ("?interval=5m&range=" .. range) or "?interval=1d&range=1d")
end

local function jnum(body, key) return tonumber(body:match('"' .. key .. '"%s*:%s*([%-%d%.eE+]+)')) end
local function jstr(body, key) return body:match('"' .. key .. '"%s*:%s*"([^"]*)"') end

local function parseQuote(body)
  if CONFIG.STOCK_PROVIDER == "finnhub" then
    local c, t = jnum(body, "c"), jnum(body, "t")
    if not c or (c == 0 and (t or 0) == 0) then
      return nil, jstr(body, "error") or "Unknown ticker"
    end
    return { price = c, prev = jnum(body, "pc"), high = jnum(body, "h"), low = jnum(body, "l"),
             time = t, currency = "USD" }
  end
  local price = jnum(body, "regularMarketPrice")
  if not price then
    return nil, jstr(body, "description") or jstr(body, "code") or "No price in reply"
  end
  -- today's 5-minute closes: "timestamp":[...] and "close":[...] (gaps are null)
  local st, sp = {}, {}
  local ts, cl = body:match('"timestamp"%s*:%s*%[(.-)%]'), body:match('"close"%s*:%s*%[(.-)%]')
  if ts and cl then
    local clist = {}
    for v in cl:gmatch("[^,]+") do clist[#clist + 1] = tonumber(v) or false end
    local i = 0
    for v in ts:gmatch("[^,]+") do
      i = i + 1
      local t, p = tonumber(v), clist[i]
      if t and p then st[#st + 1] = t; sp[#sp + 1] = p end
    end
  end
  return { price = price, prev = jnum(body, "chartPreviousClose") or jnum(body, "previousClose"),
           high = jnum(body, "regularMarketDayHigh"), low = jnum(body, "regularMarketDayLow"),
           time = jnum(body, "regularMarketTime"), currency = jstr(body, "currency"),
           name = jstr(body, "shortName") or jstr(body, "longName"), st = st, sp = sp }
end

local onQuote   -- forward: called when a fetch finishes

-- Yahoo option quotes + trading helpers. Filled in by the portfolio section
-- below; kept in one table to stay under Lua's local-variable limit.
local OF = { cookie = nil, crumb = nil, offUntil = 0, retried = false, status = nil,
             chains = {}, settle = {} }

local lastBars = {}       -- sym -> computer.uptime() of the last 5-minute-bars fetch
local BARS_PER_REFRESH = 3

-- every request has a key; the same key is never queued twice
local function queueItem(item, front)
  item.key = item.key or item.sym
  for _, q in ipairs(httpQueue) do if q.key == item.key then
    if item.kind == "bars" then q.kind = "bars" end
    return false
  end end
  if httpCur and httpCur.key == item.key then return false end
  if front then table.insert(httpQueue, 1, item) else httpQueue[#httpQueue + 1] = item end
  return true
end

local function queueFetch(sym, front, kind)
  queueItem({ sym = sym, kind = kind or "quote" }, front)
end
OF.queue = queueItem

local function refreshAll()
  local up = computer.uptime()
  -- the few tickers whose graph data is most out of date get the bigger "bars" request
  local due = {}
  if CONFIG.STOCK_PROVIDER ~= "finnhub" then
    for _, sym in ipairs(stocks.tickers) do
      if up - (lastBars[sym] or -math.huge) >= CONFIG.STOCK_LOG_EVERY then due[#due + 1] = sym end
    end
    table.sort(due, function(a, b) return (lastBars[a] or -math.huge) < (lastBars[b] or -math.huge) end)
  end
  local bars = {}
  for i = 1, min(BARS_PER_REFRESH, #due) do bars[due[i]] = true end
  for _, sym in ipairs(stocks.tickers) do queueFetch(sym, false, bars[sym] and "bars" or "quote") end
  -- symbols you trade or own that aren't on the watchlist: price only
  if OF.extras then for _, sym in ipairs(OF.extras()) do queueFetch(sym, false, "quote") end end
  nextRefresh = up + CONFIG.STOCK_REFRESH + backoff
end

local function finishHttp(err)
  local cur = httpCur
  httpCur = nil
  pcall(cur.h.close)
  if cur.kind ~= "quote" and cur.kind ~= "bars" then   -- option-data requests
    local ok, e = pcall(OF.done, cur, err)
    if not ok then OF.status = "option data error: " .. tostring(e) end
    return
  end
  if err then
    onQuote(cur.sym, nil, err, cur.kind)
    return
  end
  local body = table.concat(cur.parts)     -- join the pieces once
  cur.parts = nil
  local q, perr = parseQuote(body)
  body = nil
  if q and cur.kind ~= "bars" then q.st, q.sp = nil, nil end   -- daily bar is not graph data
  if q and cur.kind == "bars" then lastBars[cur.sym] = computer.uptime() end
  onQuote(cur.sym, q, perr, cur.kind)
end

-- call often from the main loop; does a little work and returns
local function pumpHttp()
  if not inet then return end
  if not httpCur then
    local item = table.remove(httpQueue, 1)
    if not item then return end
    local sym = item.sym
    local quoteKind = item.kind == "quote" or item.kind == "bars"
    if quoteKind and CONFIG.STOCK_PROVIDER == "finnhub" and not CONFIG.FINNHUB_KEY then
      onQuote(sym, nil, "Set FINNHUB_KEY in the config")
      return
    end
    local url, extra = quoteKind and quoteURL(sym, item.kind), nil
    if not quoteKind then
      url, extra = OF.start(item)
      if not url then return end            -- skipped (or moved to the back of the queue)
    end
    local hdr = { ["User-Agent"] = "Mozilla/5.0 (compatible; OpenComputers Lymanos)",
                  ["Accept"] = quoteKind and "application/json" or "*/*" }
    if extra then for k, v in pairs(extra) do hdr[k] = v end end
    local ok, h = pcall(inet.request, url, nil, hdr)
    if not ok or not h then
      if quoteKind then onQuote(sym, nil, "Request failed: " .. tostring(h))
      else pcall(OF.done, item, "Request failed: " .. tostring(h)) end
      return
    end
    item.h, item.parts, item.size, item.started = h, {}, 0, computer.uptime()
    httpCur = item
  end
  local cur = httpCur
  local ok, done = pcall(cur.h.finishConnect)
  if not ok or (done == nil and cur.kind == "cookie") then
    if cur.kind == "cookie" then   -- the cookie page answers 404 on purpose: headers may still be there
      local okc, _, _, hd = pcall(cur.h.response)
      if okc then cur.headers = hd end
    end
    finishHttp(tostring(done)); return
  end
  if done and cur.kind == "cookie" then   -- only the headers matter, skip the page
    local okc, code, _, hd = pcall(cur.h.response)
    if okc then cur.code, cur.headers = code, hd end
    finishHttp(nil); return
  end
  if done then
    for _ = 1, cur.feed and 48 or 16 do          -- ESPN pages are big: read more of them per pass
      local okr, chunk = pcall(cur.h.read, 8192)
      if not okr then finishHttp(tostring(chunk)); return end
      if chunk == nil then
        local okc, code = pcall(cur.h.response)
        if okc then cur.code = code end
        if okc and code and code ~= 200 and cur.size == 0 then finishHttp("HTTP " .. tostring(code)); return end
        if okc and code == 429 then finishHttp("HTTP 429 (too many requests)"); return end
        finishHttp(nil)
        return
      elseif chunk == "" then
        break
      elseif cur.feed then                           -- the sportsbook reads ESPN piece by piece
        cur.size = cur.size + #chunk
        local okf, fe = pcall(cur.feed, cur, chunk)
        if not okf then finishHttp("read error: " .. tostring(fe)); return end
      elseif cur.kind == "chain" then
        cur.size = cur.size + #chunk
        OF.feed(cur, chunk)                          -- parsed piece by piece, never stored whole
      else
        cur.parts[#cur.parts + 1] = chunk           -- collect pieces; joined once at the end
        cur.size = cur.size + #chunk
      end
    end
  end
  if computer.uptime() - cur.started > (cur.timeout or 15) then finishHttp("Timed out") end
end

local function httpBusy() return inet ~= nil and (httpCur ~= nil or #httpQueue > 0) end

-- history -----------------------------------------------------------------
-- add Yahoo's 5-minute bars (oldest first); the newest bar is still moving
local function mergeSeries(sym, st, sp)
  if not st or #st == 0 then return false end
  local h, buf, changed = histOf(sym), {}, false
  if SR.count(h) < #st and (SR.lastT(h) or 0) > st[1] then
    -- the reply covers more than we have saved (e.g. a live quote arrived before
    -- the first 5-day download): start from the reply, keep anything newer
    local nh = SR.new(300, CONFIG.STOCK_LOG_MAX)
    for i = 1, #st do SR.put(nh, st[i], sp[i], buf) end
    SR.each(h, function(_, t, v) if t > st[#st] then SR.put(nh, t, v, buf) end end)
    SR.commit(nh, buf)
    stocks.history[sym] = nh
    return true
  end
  for i = 1, #st do if SR.put(h, st[i], sp[i], buf) then changed = true end end
  SR.commit(h, buf)
  return changed
end

-- every quote also updates the current 5-minute point (Finnhub has no bars at all)
local function logPrice(sym, q)
  return SR.put(histOf(sym), q.time or now(), q.price)
end

------------------------------------------------------------ DRAWING KIT
local D = {}
local X0, CW = WX + 1, WW - 2                 -- inside the window border
local TOP, BOT = WY + 7, WY + WH - 3          -- content rows (below the header strip)

function D.segs(x, y, w, list, right, b, rcol)
  b = b or G.panel
  right = right or ""
  local rw = unicode.len(right)
  local stop = x + w - rw - (rw > 0 and 1 or 0)
  local cx = x
  for _, sg in ipairs(list) do
    local s = sg[1]
    local room = stop - cx
    if room <= 0 then break end
    if unicode.len(s) > room then s = unicode.sub(s, 1, room) end
    text(cx, y, s, sg[2], b)
    cx = cx + unicode.len(s)
  end
  if x + w - rw - cx > 0 then text(cx, y, string.rep(" ", x + w - rw - cx), nil, b) end
  if rw > 0 then text(x + w - rw, y, right, rcol or G.dim, b) end
end

-- panel with a colored title strip (the Storage Report look)
function D.panel(x, y, w, h, title, color, right)
  fill(x, y, w, h, G.panel)
  fill(x, y, w, 1, color)
  text(x, y, " " .. title .. " ", G.dark, color)
  if right and right ~= "" then
    local rw = unicode.len(right)
    textW(x + w - rw - 1, y, rw, right, G.dark, color)
  end
end

-- clickable tabs drawn on a title strip, right-aligned (click areas only
-- when reg is true, i.e. on a full redraw - live refreshes just repaint)
function D.tabs(xr, y, list, cur, color, fn, reg)
  local x = xr
  for i = #list, 1, -1 do
    local lab = " " .. list[i][1] .. " "
    x = x - unicode.len(lab)
    local on = (i == cur)
    text(x, y, lab, on and G.text or G.dark, on and G.dark or color)
    local idx = i
    if reg then region(stockRegions, x, y, unicode.len(lab), 1, function() fn(idx) end) end
    x = x - 1
  end
end

function D.labelRow(width, items)
  local chars = {}
  for i = 1, width do chars[i] = " " end
  for _, it in ipairs(items) do
    local lab = it[2]
    local len = unicode.len(lab)
    local lx = max(1, min(it[1] - floor(len / 2), width - len + 1))
    for i = 1, len do if lx + i - 1 <= width then chars[lx + i - 1] = unicode.sub(lab, i, i) end end
  end
  return table.concat(chars)
end

function D.shortMoney(n)
  if not n then return "--" end
  local a = math.abs(n)
  local s
  if a >= 1e9 then s = string.format("%.2fB", a / 1e9)
  elseif a >= 1e6 then s = string.format("%.2fM", a / 1e6)
  elseif a >= 1e4 then s = string.format("%.1fK", a / 1e3)
  else s = string.format("%.2f", a) end
  return (n < 0 and "-$" or "$") .. s
end

-- Draws points i0..i1 of series S as a chart: one screen column holds many
-- points, drawn as a low-high band with the closing value as the line, so a
-- month of 5-minute prices still shows every spike. Day starts get a faint
-- divider. opts: color, prev (dashed level), label (value -> text), labelW,
-- bg. Returns info for labels and clicks, or nil when there is too little data.
function D.chart(x, y, w, rows, S, i0, i1, opts)
  local bgc = opts.bg or G.panel
  local lw = opts.labelW or 0
  local gx, cw, ph = x + lw, w - lw, rows * 2
  local n = i1 - i0 + 1
  local cv = newCanvas(cw, ph, bgc)
  if n < 2 then
    crender(cv, gx, y)
    return nil
  end
  -- per-column low / high / last
  local lo, hi, last, ct = {}, {}, {}, {}
  local vmin, vmax = math.huge, -math.huge
  local spread = n < cw
  SR.each(S, function(i, t, v)
    if not v then return end
    local c = spread and (1 + floor((i - i0) * (cw - 1) / (n - 1) + 0.5)) or (floor((i - i0) * cw / n) + 1)
    if not lo[c] or v < lo[c] then lo[c] = v end
    if not hi[c] or v > hi[c] then hi[c] = v end
    last[c], ct[c] = v, t
    if v < vmin then vmin = v end
    if v > vmax then vmax = v end
  end, i0, i1)
  if vmin == math.huge then crender(cv, gx, y); return nil end
  if spread then              -- fewer points than columns: fill the columns in between
    local a
    for c = 1, cw do
      if ct[c] then
        if a and c - a > 1 then
          for k = a + 1, c - 1 do
            local v = last[a] + (last[c] - last[a]) * (k - a) / (c - a)
            lo[k], hi[k], last[k] = v, v, v
          end
        end
        a = c
      end
    end
  end
  local p = opts.prev
  if p and opts.stretch ~= false then vmin, vmax = min(vmin, p), max(vmax, p) end
  if vmax - vmin < 1e-9 then vmax, vmin = vmax + 0.5, vmin - 0.5 end
  local pad = (vmax - vmin) * 0.08
  vmin, vmax = vmin - pad, vmax + pad
  local function py(v) return ph - floor((v - vmin) / (vmax - vmin) * (ph - 1) + 0.5) end
  if not opts.noGrid then
    for k = 1, 3 do
      local yy = 1 + floor(k * (ph - 1) / 4)
      for xx = 2, cw, 3 do cset(cv, xx, yy, G.grid) end
    end
  end
  -- day dividers
  local days = opts.days
  if days then
    for _, di in ipairs(days) do
      if di > i0 and di <= i1 then
        local c = spread and (1 + floor((di - i0) * (cw - 1) / (n - 1) + 0.5)) or (floor((di - i0) * cw / n) + 1)
        for yy = 1, ph, 2 do cset(cv, c, yy, G.track) end
      end
    end
  end
  local col = opts.color
  local band = lerp(col, bgc, 0.62)
  local area = opts.area and lerp(col, bgc, 0.85)
  if opts.sel and lo[opts.sel] then
    for yy = 1, ph do cset(cv, opts.sel, yy, lerp(G.accent, bgc, 0.75)) end
  end
  for c = 1, cw do
    if lo[c] then
      if area then for yy = py(last[c]) + 1, ph do cset(cv, c, yy, area) end end
      for yy = py(hi[c]), py(lo[c]) do cset(cv, c, yy, band) end
    end
  end
  if p and p >= vmin and p <= vmax then        -- dashed level (previous close / deposits)
    local yy = py(p)
    for xx = 1, cw, 3 do cset(cv, xx, yy, SK.prevLine) end
  end
  local lc = lerp(col, 0xFFFFFF, 0.2)
  local px2, py2
  for c = 1, cw do
    if last[c] then
      local yy = py(last[c])
      if px2 then cline(cv, px2, py2, c, yy, lc) else cset(cv, c, yy, lc) end
      px2, py2 = c, yy
    end
  end
  crender(cv, gx, y)
  if lw > 0 then
    local fmt = opts.label or fmtPrice
    for k = 0, 2 do
      local v = vmax - (vmax - vmin) * (k * 2 + 1) / 6
      textW(x, y + floor((py(v) - 1) / 2), lw - 1, fmt(v), G.dim, bgc, "right")
    end
  end
  return { cw = cw, gx = gx, last = last, lo = lo, hi = hi, ct = ct, vmin = vmin, vmax = vmax,
           first = SR.time(S, i0), lastT = SR.time(S, i1), n = n }
end

-- first point index of the last `days` calendar days (0 = everything)
local function rangeStart(S, days)
  local n = SR.count(S)
  if days == 0 or n == 0 then return 1, nil end
  local ds = SR.dayStarts(S)
  return ds[max(1, #ds - days + 1)] or 1, ds
end

local function dateLabels(info, S, i0, i1, ds, width)
  local items = {}
  if not info then return "" end
  local span = (info.lastT or 0) - (info.first or 0)
  local function lab(t)
    local e = toEastern(t)
    if span <= 86400 * 1.2 then local h, ap = h12(e); return string.format("%d:%02d%s", h, e.min, ap:sub(1, 1)) end
    return string.format("%02d/%02d", e.month, e.day)
  end
  if span <= 86400 * 1.2 or not ds then
    for k = 0, 4 do
      local i = i0 + floor((i1 - i0) * k / 4)
      local c = 1 + floor((i - i0) * (width - 1) / max(1, i1 - i0))
      items[#items + 1] = { c, lab(SR.time(S, i)) }
    end
  else
    local shown, every = {}, max(1, ceil(#ds / 8))
    for k, di in ipairs(ds) do
      if di >= i0 and di <= i1 and (k % every == 0 or k == #ds) then
        local c = 1 + floor((di - i0) * (width - 1) / max(1, i1 - i0))
        shown[#shown + 1] = { c, lab(SR.time(S, di)) }
      end
    end
    items = shown
  end
  return D.labelRow(width, items)
end

-- drawing -----------------------------------------------------------------
local SCOLS = {
  { "SYMBOL", 9 }, { "NAME", 22 }, { "PRICE", 12 }, { "CHANGE", 11 }, { "CHANGE %", 9 },
  { "DAY LOW", 11 }, { "DAY HIGH", 11 }, { "PREV CLOSE", 11 }, { "MARKET TIME", 21 },
}
local LIST_Y = TOP                      -- watchlist panel (title, header, 12 rows)
local GRAPH_Y = TOP + 15                -- graph panel
local RANGES = { { "1D", 1 }, { "5D", 5 }, { "ALL", 0 } }

local function drawStockStatus()
  local y = WY + WH - 2
  fill(WX + 1, y, WW - 2, 1, K.face)
  textW(WX + 2, y, 66, stockMsg, K.black, K.face)
  text(WX + 69, y, "│", K.sh, K.face)
  local src = CONFIG.STOCK_PROVIDER == "finnhub" and "Finnhub" or "Yahoo Finance"
  textW(WX + 70, y, 24, "Source: " .. src, K.black, K.face)
  text(WX + 95, y, "│", K.sh, K.face)
  local left = max(0, floor(nextRefresh - computer.uptime() + 0.5))
  textW(WX + 96, y, 46, httpBusy() and "Updating..." or
    (#stocks.tickers > 0 and ("Next refresh in " .. left .. "s") or "No tickers"), K.black, K.face)
end

local function drawInput()
  bevel(25, 5, 18, 3, "sunken", K.face, K.white)
  textW(26, 6, 16, stockInput .. (stockFocus and "_" or ""), stockFocus and K.black or K.sh, K.white)
  if stockInput == "" and not stockFocus then textW(26, 6, 16, "click to type", K.sh, K.white) end
end

local function stockListRow(i)
  local sym = stocks.tickers[i]
  local y = LIST_Y + 1 + i
  local b = (i % 2 == 0) and G.alt or G.panel
  if not sym then fill(X0, y, CW, 1, G.panel); return end
  local q = quotes[sym]
  local sel = (sym == stockSel)
  if sel then b = G.button end
  local chg, pct, col = fmtChange(q)
  local cells = {
    { (sel and "►" or " ") .. sym, G.accent },
    { q and (q.err and ("! " .. q.err) or q.name) or "loading...", (q and q.err) and G.bad or G.dim },
    { q and fmtPrice(q.price) or "--", G.text },
    { chg, col }, { pct, col },
    { q and fmtPrice(q.low) or "--", G.text }, { q and fmtPrice(q.high) or "--", G.text },
    { q and fmtPrice(q.prev) or "--", G.dim }, { q and fmtMarketTime(q.time) or "--", G.dim },
  }
  local cx = X0 + 1
  fill(X0, y, 1, 1, b)
  for c, col2 in ipairs(SCOLS) do
    textW(cx, y, col2[2] + 1, " " .. cells[c][1], cells[c][2], b, (c >= 3 and c <= 8) and "right" or nil)
    cx = cx + col2[2] + 1
  end
  fill(cx, y, X0 + CW - cx, 1, b)
end

local function stockList()
  D.panel(X0, LIST_Y, CW, 15, "WATCHLIST", G.accent,
    #stocks.tickers .. " of " .. CONFIG.STOCK_MAX_TICKERS .. " tickers - click one for its graph")
  local cx = X0 + 1
  for c, col in ipairs(SCOLS) do
    textW(cx, LIST_Y + 1, col[2] + 1, " " .. col[1], G.dim, G.panel, (c >= 3 and c <= 8) and "right" or nil)
    cx = cx + col[2] + 1
  end
  for i = 1, 12 do stockListRow(i) end
  if #stocks.tickers == 0 then
    textW(X0, LIST_Y + 4, CW, "Type a ticker (e.g. AAPL, MSFT, SPY, BTC-USD) and click Add.", G.dim, G.panel, "center")
  end
end

local function stockGraph(reg)
  local y0 = GRAPH_Y
  local h = BOT - y0 + 1
  D.panel(X0, y0, CW, h, stockSel and ("PRICE HISTORY · " .. stockSel) or "PRICE HISTORY", G.gold)
  D.tabs(X0 + CW - 1, y0, RANGES, V.range, G.gold, function(i) V.range, V.gsel = i, nil; stockGraph() end, reg)
  local rows = h - 6
  local gy = y0 + 2
  if not stockSel then
    textW(X0, gy + 5, CW, "Select a ticker to see its graph.", G.dim, G.panel, "center")
    return
  end
  local S = histOf(stockSel)
  local q = quotes[stockSel]
  local n = SR.count(S)
  local i0, ds = rangeStart(S, RANGES[V.range][2])
  local first = i0 <= n and SR.dec(S.data, i0)
  local lastV = n > 0 and SR.dec(S.data, n)
  local up = (lastV or 0) >= (first or 0)
  local info = D.chart(X0 + 1, gy, CW - 3, rows, S, i0, n, {
    color = up and SK.up or SK.down, prev = (V.range == 1) and q and q.prev or nil, labelW = 11,
    days = ds or SR.dayStarts(S), sel = V.gsel, area = true })
  V.ginfo, V.gi0 = info, i0
  if not info then
    textW(X0, gy + 4, CW, "Not enough price data yet for a graph.", G.dim, G.panel, "center")
    textW(X0, gy + 6, CW, CONFIG.STOCK_PROVIDER == "finnhub"
      and "Finnhub has no free intraday history: a point is saved every 5 min while the market is open."
      or "Waiting for price data from Yahoo...", G.dim, G.panel, "center")
  end
  -- stats line
  local lo2, hi2 = math.huge, -math.huge
  SR.each(S, function(_, _, v) if v then lo2, hi2 = min(lo2, v), max(hi2, v) end end, i0, n)
  local chg, pct, ccol = fmtChange(q)
  local rchg = (first and lastV) and (lastV - first) or nil
  D.segs(X0 + 1, y0 + 1, CW - 2, {
    { "LAST ", G.dim }, { (q and fmtPrice(q.price) or "--") .. " " .. ((q and q.currency) or "") .. "   ", G.text },
    { "TODAY ", G.dim }, { chg .. " (" .. pct .. ")   ", ccol },
    { RANGES[V.range][1] .. " ", G.dim },
    { rchg and string.format("%s%s (%+.2f%%)   ", rchg >= 0 and "+" or "-", fmtPrice(math.abs(rchg)), rchg / first * 100) or "--   ",
      rchg and (rchg >= 0 and SK.up or SK.down) or G.dim },
    { "RANGE ", G.dim }, { lo2 < math.huge and (fmtPrice(lo2) .. " - " .. fmtPrice(hi2)) or "--", G.text } },
    commas(n - i0 + 1) .. " of " .. commas(n) .. " points")
  local ly = gy + rows
  text(X0 + 12, ly, dateLabels(info, S, i0, n, ds, CW - 14), G.dim, G.panel)
  -- legend / click readout
  local c = V.gsel
  if info and c and info.ct[c] then
    D.segs(X0 + 1, ly + 1, CW - 2, { { "► ", G.accent }, { fmtStamp(info.ct[c]) .. "   ", G.text },
      { "close ", G.dim }, { fmtPrice(info.last[c]) .. "   ", up and SK.up or SK.down },
      { "low ", G.dim }, { fmtPrice(info.lo[c]) .. "   ", G.text }, { "high ", G.dim }, { fmtPrice(info.hi[c]), G.text } },
      "click again to clear")
  else
    D.segs(X0 + 1, ly + 1, CW - 2, { { "━ ", up and SK.up or SK.down }, { "price   ", G.dim },
      { "█ ", lerp(up and SK.up or SK.down, G.panel, 0.62) }, { "low-high per column   ", G.dim },
      { "┆ ", G.track }, { "new day   ", G.dim },
      { V.range == 1 and "- - " or "", SK.prevLine }, { V.range == 1 and "previous close" or "", G.dim } },
      "click the graph to read a value")
  end
  if reg then region(stockRegions, X0 + 12, gy, CW - 14, rows, function(px)
    if not V.ginfo then return end
    local col = px - V.ginfo.gx + 1
    for d = 0, 6 do
      if V.ginfo.ct[col - d] then col = col - d; break end
      if V.ginfo.ct[col + d] then col = col + d; break end
    end
    V.gsel = (V.gsel ~= col and V.ginfo.ct[col]) and col or nil
    stockGraph()
  end) end
end

-- dashboard tiles
local TW, TH, TCOLS = 34, 11, 4
local function tileXY(i)
  local c, r = (i - 1) % TCOLS, floor((i - 1) / TCOLS)
  return X0 + 1 + c * (TW + 1), TOP + r * (TH + 1)
end

local function stockTile(i)
  local x, y = tileXY(i)
  local sym = stocks.tickers[i]
  if not sym then
    fill(x, y, TW, TH, G.bg)
    if i == #stocks.tickers + 1 then
      fill(x, y, TW, TH, G.panel)
      textW(x, y + 4, TW, "+ add a ticker", G.dim, G.panel, "center")
      textW(x, y + 5, TW, "type it in the box above", G.grid, G.panel, "center")
    end
    return
  end
  local q = quotes[sym]
  local chg, pct, col = fmtChange(q)
  local strip = (q and q.err) and G.bad or (col == SK.flat and G.axis or col)
  local sel = sym == stockSel
  D.panel(x, y, TW, TH, sym, strip, q and (q.err and "error" or unicode.sub(q.name or "", 1, TW - #sym - 4)) or "loading")
  if sel then text(x + TW - 1, y + TH - 1, "◢", G.accent, G.panel) end
  if q and q.err then
    textW(x + 1, y + 2, TW - 2, q.err, G.bad, G.panel)
  else
    D.segs(x + 1, y + 1, TW - 2, { { q and fmtPrice(q.price) or "--", G.text }, { " " .. ((q and q.currency) or ""), G.dim } },
      chg .. " " .. pct, G.panel, col)
  end
  local S = histOf(sym)
  local n = SR.count(S)
  local i0, ds = rangeStart(S, 1)
  local info = D.chart(x + 1, y + 2, TW - 2, 6, S, i0, n, {
    color = (col == SK.down) and SK.down or SK.up, prev = q and q.prev, days = ds, noGrid = true, area = true })
  if not info then textW(x + 1, y + 4, TW - 2, "waiting for price data...", G.dim, G.panel, "center") end
  D.segs(x + 1, y + 8, TW - 2, { { "L ", G.dim }, { q and fmtPrice(q.low) or "--", G.text },
    { "  H ", G.dim }, { q and fmtPrice(q.high) or "--", G.text } }, commas(n) .. " pts")
  textW(x + 1, y + 9, TW - 2, q and fmtMarketTime(q.time) or "", G.dim, G.panel)
end

local function stockDashboard()
  fill(X0, TOP, CW, BOT - TOP + 1, G.bg)
  for i = 1, CONFIG.STOCK_MAX_TICKERS do stockTile(i) end
end

------------------------------------------------------- PAPER PORTFOLIO
-- Fake-money trading account (one per PLAYER_NAME) using Brokerage's real prices.
-- Stocks: market orders at the last price (any ticker can be typed in the ticket).
-- Options: Yahoo's real bid/ask when Yahoo answers, else a Black-Scholes price;
-- settled in cash at expiry. Nothing here talks to any real broker.
local drawStockWindow   -- forward (defined further down)

local pf = nil                         -- the account, loaded by pfLoad()
-- what the Trade tab is set to. Kept here so it survives the tab being unloaded:
-- legs = { { s = 1 buy / -1 sell, t = "C"/"P", q = ratio, k = strike }, ... },
-- marks = the options picked for closing (keys are entries of pf.options)
local tk = { mode = "option", sym = nil, qty = 0, oqty = 1, strat = "single", legs = nil, exp = nil, auto = true,
             buySh = false, marks = {}, cq = nil, msg = nil, focus = false, input = "", flash = nil, hScroll = 0, oScroll = 0 }
local TR = nil                         -- the Trade tab's code (lymtrade.lua) while it is loaded
local pfLastTick = 0
local CONTRACT = 100
-- dividends, short options and Greeks live in one table (Lua's local limit)
local BX = { divAt = {} }

local function pfPath()
  local safe = tostring(PLAYER_NAME):gsub("[^%w%-_]", "_")
  return (CONFIG.PORTFOLIO_FILE or "/home/lymanos_portfolio_%s.dat"):gsub("%%s", safe)
end

local function money(n)
  if not n then return "--" end
  local neg = n < 0
  n = math.abs(n)
  local whole = floor(n)
  local cents = floor((n - whole) * 100 + 0.5)
  if cents >= 100 then whole, cents = whole + 1, cents - 100 end
  return (neg and "-$" or "$") .. commas(whole) .. string.format(".%02d", cents)
end

local function signedMoney(n)
  if not n then return "--" end
  return (n > 0 and "+" or "") .. money(n)
end

-- save / load: readable text, safe to edit while Lymanos is closed ---------
local function pfSave()
  if not pf then return end
  local path = pfPath()
  pf.unsaved = true
  local f = io.open(path .. ".tmp", "w")
  if not f then return end
  local full = false
  local put = f
  f = { write = function(_, ...) if not full and not put:write(...) then full = true end end, close = function() return put:close() end }
  f:write("# LSC paper-trading account for ", pf.owner, "\n",
    "# Edit only while Lymanos is closed. Money you add should also be added to\n",
    "# 'deposits', otherwise it counts as trading profit. Or use PORTFOLIO_SET_CASH\n",
    "# in Lymanos's CONFIG, which does that for you.\n",
    "LSCPORT 1\n",
    "owner ", pf.owner, "\n",
    "cash ", string.format("%.2f", pf.cash), "\n",
    "deposits ", string.format("%.2f", pf.deposits), "\n",
    "setcash ", tostring(pf.setcash or "none"), "\n",
    "lastpay ", tostring(pf.lastPay or "none"), "\n",
    "spins ", tostring(pf.spins or 0), "\n",
    "prizetotal ", string.format("%.2f", pf.prizeTotal or 0), "\n",
    "gids ", table.concat(pf.gids or {}, ","), "\n",
    "divsince ", tostring(pf.divSince or "none"), "\n",
    "divtotal ", string.format("%.2f", pf.divTotal or 0), "\n",
    "govsal ", pf.govSal and string.format("%.2f", pf.govSal) or "none", "\n",
    "bids ", table.concat(pf.bids or {}, ","), "\n")
  if type(pf.tax) == "table" then f:write("tax ", serialization.serialize(pf.tax), "\n") end
  -- dividends: shares held at the start of each day you traded (H), dividends already paid (DP)
  for s, l in pairs(pf.dh or {}) do for _, e in ipairs(l) do f:write("H ", s, " ", e[1], " ", tostring(e[2]), "\n") end end
  for k in pairs(pf.divPaid or {}) do f:write("DP ", k, "\n") end
  -- Prize Wheel prizes not finished yet (waiting for a price / for the house to log them)
  for _, z in ipairs(pf.prz or {}) do f:write("Z ", serialization.serialize(z), "\n") end
  local syms = {}
  for s in pairs(pf.stocks) do syms[#syms + 1] = s end
  table.sort(syms)
  for _, s in ipairs(syms) do
    local h = pf.stocks[s]
    f:write("S ", s, " ", tostring(h.sh), " ", string.format("%.4f", h.avg), "\n")
  end
  for _, o in ipairs(pf.options) do
    f:write("O ", o.sym, " ", o.otype, " ", string.format("%.4f", o.K), " ", string.format("%d", o.exp),
      " ", tostring(o.qty), " ", string.format("%.4f", o.paid), "\n")
  end
  for _, t in ipairs(pf.trades) do f:write("T ", t, "\n") end
  -- the Bank's transaction history, newest first: time, kind, amount, balance after, description
  for _, x in ipairs(pf.bank) do f:write("X ", x, "\n") end
  -- casino bets/results the house hasn't answered yet (see CASINO below)
  for rid, r in pairs(pf.cas or {}) do f:write("C ", serialization.serialize({ id = rid, r = r }), "\n") end
  local okc, r2 = pcall(f.close)
  if full or not okc or r2 == false then filesystem.remove(path .. ".tmp"); return end      -- drive full: the old file stays
  if filesystem.exists(path) then filesystem.remove(path) end
  if filesystem.rename(path .. ".tmp", path) then pf.unsaved = nil end
end

-- THE place savings change: every app's money moves through here, so the
-- Bank's history always adds up to the balance
local function bankTx(amt, kind, desc)
  pf.cash = pf.cash + amt
  table.insert(pf.bank, 1, string.format("%d\t%s\t%.2f\t%.2f\t%s", floor(now()), kind, amt, pf.cash,
    (tostring(desc or ""):gsub("[\t\r\n]", " "))))
  while #pf.bank > (CONFIG.BANK_HISTORY or 120) do table.remove(pf.bank) end
end

local function pfLoad()
  pf = { owner = PLAYER_NAME, cash = CONFIG.PORTFOLIO_START_CASH or 100000,
         deposits = CONFIG.PORTFOLIO_START_CASH or 100000, setcash = nil,
         stocks = {}, options = {}, trades = {}, cas = {}, bank = {}, prz = {}, gids = {}, bids = {}, dh = {}, divPaid = {} }
  local path = pfPath()
  if not filesystem.exists(path) and filesystem.exists(path .. ".tmp") then path = path .. ".tmp" end      -- stopped mid-swap
  local f = io.open(path, "r")
  if f then
    for line in f:lines() do
      local k, rest = line:match("^(%S+)%s*(.*)$")
      if k == "cash" then pf.cash = tonumber(rest) or pf.cash
      elseif k == "deposits" then pf.deposits = tonumber(rest) or pf.deposits
      elseif k == "setcash" then pf.setcash = tonumber(rest)
      elseif k == "lastpay" then pf.lastPay = tonumber(rest)
      elseif k == "spins" then pf.spins = tonumber(rest)
      elseif k == "prizetotal" then pf.prizeTotal = tonumber(rest)
      elseif k == "divsince" then pf.divSince = tonumber(rest)
      elseif k == "divtotal" then pf.divTotal = tonumber(rest)
      elseif k == "DP" then pf.divPaid[rest] = true
      elseif k == "H" then
        local s, d, sh = rest:match("^(%S+)%s+(%S+)%s+(%S+)")
        if s and tonumber(d) and tonumber(sh) then
          pf.dh[s] = pf.dh[s] or {}
          table.insert(pf.dh[s], { tonumber(d), tonumber(sh) })
        end
      elseif k == "gids" then for id in rest:gmatch("[^,]+") do pf.gids[#pf.gids + 1] = id end
      elseif k == "tax" then
        local ok, x = pcall(serialization.unserialize, rest)
        if ok and type(x) == "table" then pf.tax = x end
      elseif k == "govsal" then pf.govSal = tonumber(rest)          -- last salary the Government sent
      elseif k == "bids" then for id in rest:gmatch("[^,]+") do pf.bids[#pf.bids + 1] = id end   -- bonuses already paid
      elseif k == "Z" then
        local ok, z = pcall(serialization.unserialize, rest)
        if ok and type(z) == "table" and z.id then pf.prz[#pf.prz + 1] = z end
      elseif k == "X" then pf.bank[#pf.bank + 1] = rest
      elseif k == "S" then
        local s, sh, avg = rest:match("^(%S+)%s+(%S+)%s+(%S+)")
        if s and tonumber(sh) and tonumber(sh) > 0 then pf.stocks[s] = { sh = tonumber(sh), avg = tonumber(avg) or 0 } end
      elseif k == "O" then
        local s, ot, K2, ex, q, paid = rest:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
        if s and tonumber(q) and tonumber(q) ~= 0 then
          pf.options[#pf.options + 1] = { sym = s, otype = ot, K = tonumber(K2), exp = tonumber(ex),
                                          qty = tonumber(q), paid = tonumber(paid) or 0 }
        end
      elseif k == "T" then pf.trades[#pf.trades + 1] = rest
      elseif k == "C" then
        local ok, c = pcall(serialization.unserialize, rest)
        if ok and type(c) == "table" and c.id and type(c.r) == "table" then pf.cas[c.id] = c.r end
      end
    end
    f:close()
  end
  if not pf.spins then pf.spins = 1 end    -- a welcome spin for the Prize Wheel
  -- dividends are paid from the day this version first ran (no back-pay of old ones)
  if not pf.divSince then local e = toEastern(now()); pf.divSince = daysFromCivil(e.year, e.month, e.day) end
  for _, l in pairs(pf.dh) do table.sort(l, function(a, b) return a[1] < b[1] end) end
  -- a new account (or one from before the Bank): its history starts with the balance it has
  if #pf.bank == 0 then
    pf.bank[1] = string.format("%d\tOPEN\t%.2f\t%.2f\t%s", floor(now()), pf.cash, pf.cash, "Opening balance")
  end
  -- PORTFOLIO_SET_CASH in the config: applied once each time you change it
  local want = CONFIG.PORTFOLIO_SET_CASH
  if type(want) == "number" and want ~= pf.setcash then
    local delta = want - pf.cash
    bankTx(delta, "ADJUST", "Balance set by the server owner")
    pf.deposits, pf.setcash = pf.deposits + delta, want
    table.insert(pf.trades, 1, fmtStamp(now()) .. "  SAVINGS set to " .. money(want) .. " from the config")
  end
  pfSave()
end

-- income for the next tax bill (Bank): "s" salary, "r" trading profit, "c" casino, net. Losses are negative
function BX.tax(k, v)
  local T = pf and pf.tax
  if type(T) ~= "table" or not T.on or not v or v ~= v then return end
  T.a = type(T.a) == "table" and T.a or {}
  T.a[k] = floor(((T.a[k] or 0) + v) * 100 + 0.5) / 100
end

local function logTrade(s)
  table.insert(pf.trades, 1, fmtStamp(now()) .. "  " .. s)
  while #pf.trades > 40 do table.remove(pf.trades) end
end

-- market rules --------------------------------------------------------------


-- NYSE regular hours Mon-Fri 9:30-16:00 Eastern (holidays are not known)
local function marketOpen(sym)
  if alwaysOpen(sym) or not CONFIG.PORTFOLIO_MARKET_HOURS then return true end
  local t = now()
  local e = toEastern(t)
  local off = (e.tz == "EDT") and -4 or -5
  local wd = (floor((floor(t) + off * 3600) / 86400) + 4) % 7
  local mins = e.hour * 60 + e.min
  return wd >= 1 and wd <= 5 and mins >= 570 and mins < 960
end

-- usable price + why not
local function tradePrice(sym)
  local q = quotes[sym]
  if q and q.err then return nil, sym .. ": " .. q.err end
  if not q or not q.price then return nil, "No price for " .. sym .. " yet - still loading." end
  if (now() - (q.at or 0)) > max(180, CONFIG.STOCK_REFRESH * 3) then
    return nil, "The price for " .. sym .. " is out of date. Check the Internet Card, then Refresh."
  end
  if not marketOpen(sym) then return nil, "The market is closed (Mon-Fri 9:30 AM - 4:00 PM ET). Trading is paused." end
  return q.price
end

-- options math ----------------------------------------------------------------
local function ncdf(x)   -- standard normal CDF (Abramowitz & Stegun 26.2.17)
  local t = 1 / (1 + 0.2316419 * math.abs(x))
  local d = 0.3989422804014327 * math.exp(-x * x / 2)
  local p = d * t * (0.319381530 + t * (-0.356563782 + t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))))
  return (x > 0) and (1 - p) or p
end

local function blackScholes(S, K2, T, r, v, isCall)
  if T <= 0 or v <= 0 or S <= 0 then return isCall and max(0, S - K2) or max(0, K2 - S) end
  local sq = v * math.sqrt(T)
  local d1 = (math.log(S / K2) + (r + v * v / 2) * T) / sq
  local d2 = d1 - sq
  if isCall then return S * ncdf(d1) - K2 * math.exp(-r * T) * ncdf(d2) end
  return K2 * math.exp(-r * T) * ncdf(-d2) - S * ncdf(-d1)
end


-- yearly volatility for the formula. Order: your OPTION_VOL setting, then the
-- saved prices (every move, overnight jumps included), then OPTION_DEFAULT_VOL.
local volOf
local volMemo = {}      -- sym -> { vol, source, when }: walking 1170 prices for every leg is slow
local function volatility(sym)
  local m, up = volMemo[sym], computer.uptime()
  if m and up - m[3] < 30 then return m[1], m[2] end
  for k, e in pairs(volMemo) do if up - e[3] >= 30 then volMemo[k] = nil end end
  local v, src = volOf(sym)
  volMemo[sym] = { v, src, up }
  return v, src
end
volOf = function(sym)
  local ov = type(CONFIG.OPTION_VOL) == "table" and CONFIG.OPTION_VOL[sym]
  if type(ov) == "number" and ov > 0 then return ov, "set in config" end
  local h = stocks.history[sym]
  local intra, sum2, pt, pp, t1, t2 = 0, 0, nil, nil, nil, nil
  if h then
    SR.each(h, function(_, t, p)
      if p and p > 0 then
        if pt then
          local dt = t - pt
          -- gaps up to 4 days are overnight/weekend moves; longer ones are missing data
          if dt > 0 and dt <= 4 * 86400 then
            local r = math.log(p / pp)
            sum2 = sum2 + r * r
            if dt <= 600 then intra = intra + 1 end
          end
        end
        pt, pp = t, p
        t1, t2 = t1 or t, t
      end
    end)
  end
  local var
  if alwaysOpen(sym) then                     -- crypto/forex: trades around the clock
    local span = (t1 and t2) and (t2 - t1) or 0
    if span < 12 * 3600 then return CONFIG.OPTION_DEFAULT_VOL or 0.35, "default" end
    var = sum2 / span * 365 * 86400
  else
    if intra < 39 then return CONFIG.OPTION_DEFAULT_VOL or 0.35, "default" end   -- half a day
    var = sum2 / (intra / 77) * 252           -- 77 five-minute moves per trading day
  end
  return max(0.05, min(3.0, math.sqrt(var))), "saved prices"
end


local function askBid(mid)
  local spread = CONFIG.OPTION_SPREAD or 0.02
  return mid * (1 + spread) + 0.01, max(0, mid * (1 - spread) - 0.01)
end

-- Yahoo option quotes ----------------------------------------------------------
-- Yahoo wants a login cookie + "crumb" for option data: get a cookie from
-- fc.yahoo.com, trade it for a crumb, then ask for one expiry's chain. When
-- any step fails the formula is used instead and Yahoo is retried later.
local COOKIE_URLS = { "https://fc.yahoo.com/", "https://finance.yahoo.com/quote/SPY/" }

local function kstr(K2) return string.format("%.2f", K2) end
function OF.dateOf(exp)                 -- Yahoo's expiry id: 00:00 UTC of that Friday
  local e = toEastern(exp)
  return daysFromCivil(e.year, e.month, e.day) * 86400
end

function OF.watched(sym)
  for _, s2 in ipairs(stocks.tickers) do if s2 == sym then return true end end
  return false
end

-- a usable chain (fresh enough) or nil
function OF.chain(sym, exp)
  if not sym or not exp then return nil end
  local e = OF.chains[sym .. "@" .. OF.dateOf(exp)]
  if e and e.ok and now() - e.at < 1800 then return e end
  return nil
end

local function authQueued()
  if httpCur and (httpCur.kind == "cookie" or httpCur.kind == "crumb") then return true end
  for _, q in ipairs(httpQueue) do if q.kind == "cookie" or q.kind == "crumb" then return true end end
  return false
end

local function queueAuth()
  OF.queue({ key = "#crumb", kind = "crumb" }, true)
  if not OF.cookie then OF.queue({ key = "#cookie", kind = "cookie", step = 1 }, true) end
end

function OF.ensure(sym, exp, background)
  if not inet or CONFIG.OPTION_REAL_PRICES == false or not sym or not exp then return end
  local date = OF.dateOf(exp)
  local key = sym .. "@" .. date
  local e = OF.chains[key]
  local every = CONFIG.OPTION_CHAIN_REFRESH or 120
  if not marketOpen(sym) then every = 900 end
  if e and (e.pending or now() - e.at < every) then return end
  if computer.uptime() < OF.offUntil then return end
  -- keep at most 4 chains in memory (about 10 KB each)
  local n, oldK, oldT = 0, nil, math.huge
  for k, c in pairs(OF.chains) do
    n = n + 1
    if not c.pending and c.at < oldT then oldK, oldT = k, c.at end
  end
  if n >= 4 and not OF.chains[key] then
    -- full: the Trade tab always gets its chain; held positions only replace stale ones
    if not oldK or (background and now() - oldT < every * 2) then return end
    OF.chains[oldK] = nil
  end
  e = e or { at = 0 }
  e.pending = true
  OF.chains[key] = e
  OF.queue({ key = "#chain:" .. key, kind = "chain", sym = sym, date = date, ckey = key }, true)
  if not OF.crumb then queueAuth() end
end

-- called by pumpHttp when one of these requests reaches the front of the queue
function OF.start(item)
  local k = item.kind
  if k == "sb" then return item.url, { ["Accept"] = "application/json" } end
  if k == "div" then return BX.divURL(item) end
  if k == "cookie" then return COOKIE_URLS[item.step or 1] end
  if k == "crumb" then
    if not OF.cookie then return nil end
    return "https://query1.finance.yahoo.com/v1/test/getcrumb", { Cookie = OF.cookie }
  end
  if k == "settle" then
    return "https://query1.finance.yahoo.com/v8/finance/chart/" .. urlEncode(item.sym)
      .. string.format("?interval=1d&period1=%d&period2=%d", item.exp - 8 * 86400, item.exp + 86400)
  end
  -- chain
  if not OF.crumb then
    if authQueued() then httpQueue[#httpQueue + 1] = item     -- wait for the login to finish
    else
      local e = OF.chains[item.ckey]
      if e then e.pending, e.at, e.ok, e.err = nil, now(), false, OF.status or "no Yahoo login" end
    end
    return nil
  end
  local q = quotes[item.sym]
  item.S = q and q.price
  item.C, item.P, item.CK, item.PK, item.n = {}, {}, {}, {}, 0
  return "https://query1.finance.yahoo.com/v7/finance/options/" .. urlEncode(item.sym)
    .. "?date=" .. item.date .. "&crumb=" .. urlEncode(OF.crumb), { Cookie = OF.cookie }
end

-- one option contract: {"contractSymbol":"AAPL261113C00180000","strike":180.0,...}
local function takeContract(cur, obj)
  local K2 = jnum(obj, "strike")
  local cs = jstr(obj, "contractSymbol") or ""
  local typ = cs:match("%d%d%d%d%d%d([CP])%d+$")
  if not K2 or not typ then return end
  if cur.S and (K2 < cur.S * 0.75 or K2 > cur.S * 1.25) then return end   -- far strikes: skip (RAM)
  -- at most 80 calls and 80 puts, the ones closest to the price (strikes arrive lowest first)
  local side, ks = typ == "C" and cur.C or cur.P, typ == "C" and cur.CK or cur.PK
  if #ks >= 80 then
    if not cur.S or math.abs(K2 - cur.S) >= math.abs(ks[1] - cur.S) then return end
    side[kstr(table.remove(ks, 1))] = nil
  end
  ks[#ks + 1] = K2
  -- bid, ask, last, volatility: 4 bytes each in one string instead of a table per contract
  side[kstr(K2)] = SR.enc(jnum(obj, "bid")) .. SR.enc(jnum(obj, "ask")) .. SR.enc(jnum(obj, "lastPrice"))
    .. SR.enc(jnum(obj, "impliedVolatility"))
  cur.n = cur.n + 1
end

-- chain replies can be 50+ KB: parse each piece as it arrives
function OF.feed(cur, chunk)
  local s = (cur.buf or "") .. chunk
  if not cur.exp0 then cur.exp0 = tonumber(s:match('"expirationDate"%s*:%s*(%d+)')) end
  if not cur.yerr and s:find('"error"%s*:%s*{') then
    cur.yerr = s:match('"description"%s*:%s*"([^"]*)"') or s:match('"code"%s*:%s*"([^"]*)"') or "error"
  end
  local pos = 1
  while true do
    local a = s:find('{"contractSymbol"', pos, true)
    if not a then pos = max(pos, #s - 64); break end
    local b = s:find("}", a, true)
    if not b then pos = a; break end
    takeContract(cur, s:sub(a, b))
    pos = b + 1
  end
  cur.buf = s:sub(pos)
end

local function cookiesFrom(headers)
  if type(headers) ~= "table" then return nil end
  local out = {}
  for k, v in pairs(headers) do
    if type(k) == "string" and k:lower() == "set-cookie" then
      for _, c in ipairs(type(v) == "table" and v or { v }) do
        local nv = tostring(c):match("^%s*([^;]+)")
        if nv and nv:find("=", 1, true) then out[#out + 1] = nv end
      end
    end
  end
  return #out > 0 and table.concat(out, "; ") or nil
end

local function feedOff(why)
  OF.cookie, OF.crumb = nil, nil
  OF.status = why
  OF.offUntil = computer.uptime() + (CONFIG.OPTION_FEED_RETRY or 600)
  for i = #httpQueue, 1, -1 do        -- drop waiting option requests
    local q = httpQueue[i]
    if q.kind == "chain" or q.kind == "crumb" or q.kind == "cookie" then
      table.remove(httpQueue, i)
      local e = q.ckey and OF.chains[q.ckey]
      if e then e.pending, e.at, e.ok, e.err = nil, now(), false, why end
    end
  end
end

-- called by finishHttp for cookie / crumb / chain / settle requests
function OF.done(cur, err)
  local k = cur.kind
  if k == "sb" then return cur.done(cur, err) end
  if k == "div" then return BX.divDone(cur, err) end
  if k == "cookie" then
    local c = cookiesFrom(cur.headers)
    if c then OF.cookie = c; return end
    local step = (cur.step or 1) + 1
    if COOKIE_URLS[step] then OF.queue({ key = "#cookie", kind = "cookie", step = step }, true)
    else feedOff("no Yahoo login cookie") end
  elseif k == "crumb" then
    local body = table.concat(cur.parts or {}):gsub("^%s+", ""):gsub("%s+$", "")
    if not err and #body > 0 and #body < 64 and not body:find("[%s{<]") then
      OF.crumb = body
    else
      feedOff((tostring(err):find("429") or cur.code == 429) and "Yahoo busy (429)" or "Yahoo login refused")
    end
  elseif k == "settle" then
    local body = table.concat(cur.parts or {})
    local q = (not err) and parseQuote(body)
    local px
    if q and q.st then
      for i = 1, #q.st do if q.st[i] <= cur.exp then px = q.sp[i] end end
    end
    OF.settle[cur.skey] = px or false
  else  -- chain
    local e = OF.chains[cur.ckey] or {}
    OF.chains[cur.ckey] = e
    e.pending, e.at = nil, now()
    local yerr = cur.yerr or ""
    local authBad = cur.code == 401 or cur.code == 403 or yerr:find("Crumb") or yerr:find("Cookie")
      or yerr:find("Unauthorized") or tostring(err):find("401")
    if authBad then
      OF.cookie, OF.crumb = nil, nil
      if not OF.retried then           -- log in again once, then give up for a while
        OF.retried = true
        e.pending = true
        OF.queue({ key = "#chain:" .. cur.ckey, kind = "chain", sym = cur.sym, date = cur.date, ckey = cur.ckey }, true)
        queueAuth()
      else
        e.ok, e.err = false, "Yahoo login refused"
        feedOff(e.err)
      end
    elseif err or (cur.yerr and cur.n == 0) then
      e.ok, e.err = false, "Yahoo: " .. tostring(err or cur.yerr)
      if tostring(err):find("429") then feedOff("Yahoo busy (429)") end
    else
      OF.retried = false
      OF.status = nil
      local list = {}
      for _, k in ipairs(cur.CK) do list[#list + 1] = k end
      for _, k in ipairs(cur.PK) do if not cur.C[kstr(k)] then list[#list + 1] = k end end
      table.sort(list)
      e.C, e.P, e.strikes = cur.C, cur.P, list
      e.ok = #list > 0
      e.err = (not e.ok) and "no Yahoo options that date" or nil
    end
  end
  if OF.redraw then OF.redraw() end
end

-- price of one option: Yahoo's real quote when we have it, else the formula.
-- returns mid, ask, bid, source text, volatility, volatility source
function OF.price(sym, otype, K2, exp, S)
  local e = OF.chain(sym, exp)
  local c = e and (otype == "C" and e.C or e.P)[kstr(K2)]
  local vol, vsrc = volatility(sym)
  if c then
    local bid, ask, last, iv = SR.dec(c, 1) or 0, SR.dec(c, 2) or 0, SR.dec(c, 3) or 0, SR.dec(c, 4) or 0
    if iv >= 0.03 and iv <= 5 then vol, vsrc = iv, "Yahoo implied" end
    if ask > 0 and ask >= bid then return (ask + bid) / 2, ask, bid, "Yahoo bid/ask", vol, vsrc end
    if last > 0 then
      local a, b = askBid(last)
      return last, a, b, "Yahoo last trade", vol, vsrc
    end
  end
  local T = (exp - now()) / (365 * 86400)
  local mid = blackScholes(S, K2, T, CONFIG.OPTION_RATE or 0.04, vol, otype == "C")
  local a, b = askBid(mid)
  return mid, a, b, "formula", vol, vsrc
end

local function optionMid(sym, otype, K2, exp, S)
  return (OF.price(sym, otype, K2, exp, S))
end

-- next Friday expiries at 4:00 PM Eastern
local function expiries()
  local t = now()
  local e = toEastern(t)
  local today = daysFromCivil(e.year, e.month, e.day)
  local firstFri = today + (5 - (today + 4) % 7) % 7
  local list = {}
  local wk = 0
  while #list < 6 do
    local d = firstFri + wk * 7
    local utc = d * 86400 + 21 * 3600                 -- 4 PM EST
    if toEastern(utc).tz == "EDT" then utc = utc - 3600 end
    if utc - t > 3600 then list[#list + 1] = utc end
    wk = wk + ((#list >= 4) and 2 or 1)                -- 4 weekly, then every other week
  end
  return list
end

-- settlement at expiry: covered calls deliver the shares, the rest is paid in cash ---

-- the last known price at or before time t: a saved 5-minute point or the
-- latest quote, whichever was recorded closer to t
local function priceAt(sym, t)
  local bt, bp
  local h = stocks.history[sym]
  if h then
    SR.each(h, function(_, tt, p) if tt <= t and p then bt, bp = tt, p end end)
  end
  local q = quotes[sym]
  if q and q.price and q.time and q.time <= t and (not bt or q.time > bt) then return q.price end
  if bp then return bp end
  return q and q.price
end


-- settlement price at expiry for symbols that aren't on the watchlist (no saved
-- 5-minute prices): the day's closing price from Yahoo's daily chart
function OF.settlePrice(sym, exp)
  local key = sym .. "@" .. exp
  local v = OF.settle[key]
  if v then return v end
  if v == false or not inet or CONFIG.STOCK_PROVIDER == "finnhub" then return priceAt(sym, exp) end
  OF.queue({ key = "#settle:" .. key, kind = "settle", sym = sym, exp = exp, skey = key }, true)
  return nil
end


-- Options on the same symbol and date settle together. A short call that isn't
-- matched by a long call is COVERED when you own 100 shares for it: in the money,
-- those shares are sold at the strike (lowest strikes first - BX.hold counts the
-- same way). Everything else is paid or charged in cash.
local function settleExpired()
  if not pf then return false end
  local t, changed, groups = now(), false, nil
  for _, o in ipairs(pf.options) do
    if o.exp <= t then
      groups = groups or {}
      local key = o.sym .. "@" .. o.exp
      groups[key] = groups[key] or {}
      table.insert(groups[key], o)
    end
  end
  if not groups then return false end
  local order = {}
  for _, g in pairs(groups) do order[#order + 1] = g end
  table.sort(order, function(a, b) return a[1].exp < b[1].exp end)
  for _, g in ipairs(order) do
    local sym, exp = g[1].sym, g[1].exp
    -- wait until Brokerage has fetched a price after the expiry time (unless the
    -- ticker isn't on the watchlist any more, then use the saved prices)
    local q, S = quotes[sym], nil
    if OF.watched(sym) then
      if q and q.at and q.at > exp then S = priceAt(sym, exp) end
    else
      S = OF.settlePrice(sym, exp)    -- that day's close from Yahoo
    end
    if S then
      table.sort(g, function(a, b) return a.K < b.K end)
      local net = 0
      for _, o in ipairs(g) do if o.otype == "C" then net = net + o.qty end end
      local cover = min(max(0, -net), floor((pf.stocks[sym] and pf.stocks[sym].sh or 0) / CONTRACT))
      for _, o in ipairs(g) do
        local n = o.qty                                     -- contracts settled in cash
        if o.otype == "C" and n < 0 and cover > 0 then
          local c = min(cover, -n)
          cover = cover - c
          if S > o.K then
            local h, sh = pf.stocks[sym], c * CONTRACT
            BX.mark(sym)
            bankTx(o.K * sh, "STOCK", string.format("Covered call: sold %s %s @ %s", commas(sh), sym, fmtPrice(o.K)))
            logTrade(string.format("CALLED AWAY %d %s sold @ %s = %s (covered call, P/L %s)", sh, sym, fmtPrice(o.K),
              money(o.K * sh), signedMoney((o.K - h.avg + o.paid) * sh)))
            BX.tax("r", (o.K - h.avg + o.paid) * sh)
            h.sh = h.sh - sh
            if h.sh <= 0 then pf.stocks[sym] = nil end
            n = n + c
          end
        end
        if n ~= 0 then
          local intrinsic = (o.otype == "C") and max(0, S - o.K) or max(0, o.K - S)
          local pay = intrinsic * CONTRACT * n
          BX.tax("r", (intrinsic - o.paid) * CONTRACT * n)
          if pay > 0 then
            bankTx(pay, "OPTION", string.format("Option paid out: %s %s %s", sym, fmtPrice(o.K), o.otype == "C" and "call" or "put"))
          elseif pay < 0 then    -- a short option that ends in the money: you pay its value
            bankTx(pay, "OPTION", string.format("Short %s settled %s %s", o.otype == "C" and "call" or "put", sym, fmtPrice(o.K)))
          end
          logTrade(string.format("EXPIRED %d %s %s %s at %s -> paid %s", n, sym, fmtPrice(o.K),
            o.otype == "C" and "CALL" or "PUT", fmtPrice(S), money(pay)))
        end
        tk.marks[o] = nil
        for i = #pf.options, 1, -1 do if pf.options[i] == o then table.remove(pf.options, i) end end
        changed = true
      end
    end
  end
  if changed then pfSave() end
  return changed
end

------------------------------------------------------- DIVIDENDS
-- Yahoo's daily chart lists each dividend on its ex-dividend date. You get it
-- for every share you held when that day started (shares bought on the
-- ex-date don't count, shares sold on it do). Paid as cash into savings as
-- "Dividend income" - never reinvested. Only shares change the day's count, and
-- the first trade of a day records how many you held before it (H lines).
function BX.day(t) local e = toEastern(t); return daysFromCivil(e.year, e.month, e.day) end

-- call BEFORE the number of shares of sym changes
function BX.mark(sym)
  local d = BX.day(now())
  local l = pf.dh[sym] or {}
  pf.dh[sym] = l
  if l[#l] and l[#l][1] == d then return end
  l[#l + 1] = { d, (pf.stocks[sym] and pf.stocks[sym].sh) or 0 }
  while #l > 1 and l[1][1] < d - 75 do table.remove(l, 1) end
end

-- shares held at the start of day d
function BX.sharesAt(sym, d)
  for _, e in ipairs(pf.dh[sym] or {}) do if e[1] >= d then return e[2] end end
  return (pf.stocks[sym] and pf.stocks[sym].sh) or 0
end

-- symbols that could owe you a dividend: what you own + what you sold lately
function BX.divSyms()
  local out, d = {}, BX.day(now())
  for s in pairs(pf.stocks) do if not alwaysOpen(s) then out[s] = true end end
  for s, l in pairs(pf.dh) do
    if not alwaysOpen(s) and l[#l] and l[#l][1] >= d - 60 and BX.sharesAt(s, d - 60) > 0 then out[s] = true end
  end
  return out
end

function BX.divURL(item)
  local from = max((pf and pf.divSince or 0) * 86400, now() - 60 * 86400) - 2 * 86400
  return "https://query1.finance.yahoo.com/v8/finance/chart/" .. urlEncode(item.sym)
    .. string.format("?interval=1d&period1=%d&period2=%d&events=div", floor(from), floor(now() + 86400))
end

-- {"dividends":{"1731335400":{"amount":0.25,"date":1731335400}, ...}}
function BX.divDone(cur, err)
  local body = table.concat(cur.parts or {})
  if err or not pf then BX.divAt[cur.sym] = computer.uptime() - (CONFIG.DIVIDEND_CHECK or 21600) + 600; return end  -- retry in 10 min
  local block = body:match('"dividends"%s*:%s*(%b{})')
  body = nil
  if not block then return end
  local today, paidAny = BX.day(now()), false
  for obj in block:sub(2, -2):gmatch("%b{}") do
    local amt, t = jnum(obj, "amount"), jnum(obj, "date")
    if amt and t and amt > 0 then
      local d = BX.day(t)
      local key = cur.sym .. ":" .. d
      if d >= (pf.divSince or today) and d <= today and not pf.divPaid[key] then
        pf.divPaid[key] = true
        local sh = BX.sharesAt(cur.sym, d)
        local pay = floor(amt * sh * 100 + 0.5) / 100
        if pay > 0 then
          bankTx(pay, "DIVIDEND", string.format("Dividend income %s x%s", cur.sym, commas(sh)))
          pf.divTotal = (pf.divTotal or 0) + pay
          logTrade(string.format("DIVIDEND %s %s sh x %s = %s", cur.sym, commas(sh), fmtPrice(amt), money(pay)))
        end
        paidAny = true
      end
    end
  end
  if paidAny then
    for k in pairs(pf.divPaid) do
      local d = tonumber(k:match(":(%d+)$"))
      if d and d < today - 75 then pf.divPaid[k] = nil end
    end
    pfSave()
    if OF.redraw then OF.redraw() end
  end
end

-- every few seconds: ask Yahoo about each symbol at most every DIVIDEND_CHECK seconds
function BX.divTick()
  if not inet or CONFIG.DIVIDENDS == false or not pf then return end
  local up = computer.uptime()
  for s in pairs(BX.divSyms()) do
    if up - (BX.divAt[s] or -math.huge) >= (CONFIG.DIVIDEND_CHECK or 21600) then
      BX.divAt[s] = up
      OF.queue({ key = "#div:" .. s, kind = "div", sym = s })
    end
  end
end

------------------------------------------------------- SHORT OPTIONS
-- What backs your short options. Works per symbol and expiry date:
--   covered   a short call with 100 of your shares behind it needs no savings, but
--             those shares can't be sold until it is closed or expires
--   spreads   long options on the same date limit the loss: the worst loss is held
--   puts      cash-secured: strike x 100
--   calls     with neither shares nor a long call: 20% of the share price x 100
-- extra = options to add ({ sym, otype, K, exp, qty }, qty < 0 = sell; also used to
-- take positions away), dsh = { [sym] = shares bought with them }.
-- Returns the savings held and { [sym] = calls covered by shares }.
function BX.hold(extra, dsh)
  local groups, order, avail, cov = {}, {}, {}, {}
  local function add(o, n)
    local key = o.sym .. "@" .. o.exp
    local g = groups[key]
    if not g then g = { sym = o.sym, exp = o.exp, C = {}, P = {} }; groups[key] = g; order[#order + 1] = g end
    local t = o.otype == "C" and g.C or g.P
    t[o.K] = (t[o.K] or 0) + n
  end
  for _, o in ipairs(pf.options) do add(o, o.qty) end
  for _, o in ipairs(extra or {}) do add(o, o.qty) end
  table.sort(order, function(a, b) return a.exp < b.exp end)      -- shares cover the nearest date first
  local need = 0
  for _, g in ipairs(order) do
    local ks, short, net, seen = {}, false, 0, {}
    for K2, n in pairs(g.C) do ks[#ks + 1], seen[K2], net = K2, true, net + n; if n < 0 then short = true end end
    for K2, n in pairs(g.P) do if not seen[K2] then ks[#ks + 1] = K2 end; if n < 0 then short = true end end
    if short then
      table.sort(ks)
      local n = max(0, -net)                     -- short calls without a long call
      if n > 0 then
        local a = avail[g.sym]
        if not a then
          a = floor((((pf.stocks[g.sym] and pf.stocks[g.sym].sh) or 0) + (dsh and dsh[g.sym] or 0)) / CONTRACT)
        end
        local c = min(n, a)
        avail[g.sym], cov[g.sym] = a - c, (cov[g.sym] or 0) + c
        local q = quotes[g.sym]
        need = need + 0.2 * ((q and q.price) or ks[#ks]) * CONTRACT * (n - c)
        for _, K2 in ipairs(ks) do               -- those are dealt with: leave the spreads
          local have = g.C[K2] or 0
          if have < 0 and n > 0 then
            local r = min(n, -have)
            g.C[K2], n = have + r, n - r
          end
        end
      end
      local worst = 0
      for i = 0, #ks do
        local S, v = ks[i] or 0, 0
        for K2, m in pairs(g.C) do v = v + m * max(0, S - K2) end
        for K2, m in pairs(g.P) do v = v + m * max(0, K2 - S) end
        worst = min(worst, v)
      end
      need = need - worst * CONTRACT
    end
  end
  return need, cov
end

-- a new ticker for the Trade tab (prices are fetched even when it isn't on the watchlist)
function BX.setSym(sym)
  tk.sym, tk.qty, tk.oqty, tk.msg, tk.auto, tk.buySh = sym, 0, 1, nil, true, false
  for _, l in ipairs(tk.legs or {}) do l.k = nil end
  local q = quotes[sym]
  if not q or not q.price or q.err or now() - (q.at or 0) > 120 then
    if q and q.err then quotes[sym] = nil end
    queueFetch(sym, true, "quote")
  end
end

local function totals()
  local sv, ov = 0, 0
  for s, h in pairs(pf.stocks) do
    local q = quotes[s]
    sv = sv + h.sh * ((q and q.price) or h.avg)
  end
  for _, o in ipairs(pf.options) do
    local q = quotes[o.sym]
    local mid = (q and q.price) and optionMid(o.sym, o.otype, o.K, o.exp, q.price) or o.paid
    ov = ov + mid * CONTRACT * o.qty
  end
  return sv, ov
end

------------------------------------------------------- PORTFOLIO VALUE
-- Total account value: every 5 minutes for the last week, plus one point per
-- day (the day's last value) for 5 years. About 16 KB of RAM in all.
local PV = { m5 = SR.new(300, 2016), day = SR.new(86400, 1830), im5 = SR.new(300, 2016), iday = SR.new(86400, 1830),
             at = 0, dirty = false, savedAt = 0, owner = nil }   -- i* = investments only (no savings)
local PV_RANGES = { { "1D", "m5", 1 }, { "1W", "m5", 0 }, { "1M", "day", 31 }, { "1Y", "day", 366 }, { "ALL", "day", 0 } }

local function pvPath()
  local safe = tostring(PLAYER_NAME):gsub("[^%w%-_]", "_")
  return "/home/lymanos_pfvalue_" .. safe .. ".dat"
end

local function pvSave()
  local f = io.open(pvPath(), "w")
  if not f then return end
  f:write("LSCPFVALUE 1\nM ")
  SR.write(f, PV.m5)
  f:write("\nD ")
  SR.write(f, PV.day)
  f:write("\nI ")
  SR.write(f, PV.im5)
  f:write("\nJ ")
  SR.write(f, PV.iday)
  f:write("\n")
  f:close()
  PV.dirty, PV.savedAt = false, computer.uptime()
end

local function pvLoad()
  PV.m5, PV.day = SR.new(300, 2016), SR.new(86400, 1830)
  PV.im5, PV.iday = SR.new(300, 2016), SR.new(86400, 1830)
  PV.owner = PLAYER_NAME
  local f = io.open(pvPath(), "r")
  if not f then return end
  if f:read("*l") == "LSCPFVALUE 1" then
    for line in f:lines() do
      local k, runs, hex = line:match("^(%a) (%S+) ?(%x*)")
      if k == "M" then SR.read(PV.m5, runs, hex) elseif k == "D" then SR.read(PV.day, runs, hex)
      elseif k == "I" then SR.read(PV.im5, runs, hex) elseif k == "J" then SR.read(PV.iday, runs, hex) end
    end
  end
  f:close()
end

-- record the account value (only when every holding has a fresh price)
local function pvRecord()
  if not pf then return end
  if PV.owner ~= PLAYER_NAME then pvLoad() end
  for s in pairs(pf.stocks) do
    local q = quotes[s]
    if not q or not q.price or q.err or now() - (q.at or 0) > 900 then return end
  end
  for _, o in ipairs(pf.options) do
    local q = quotes[o.sym]
    if not q or not q.price then return end
  end
  local sv, ov = totals()
  local total = pf.cash + sv + ov
  local t = now()
  local e = toEastern(t)
  if SR.put(PV.m5, t, total) then PV.dirty = true end
  if SR.put(PV.day, daysFromCivil(e.year, e.month, e.day) * 86400, total) then PV.dirty = true end
  if SR.put(PV.im5, t, sv + ov) then PV.dirty = true end
  if SR.put(PV.iday, daysFromCivil(e.year, e.month, e.day) * 86400, sv + ov) then PV.dirty = true end
end

-- drawing ----------------------------------------------------------------------
-- Portfolio layout: value graph, stocks and options on the left, account and
-- recent activity on the right
local PX1, PW1 = X0 + 1, 96            -- left column
local TX = PX1 + PW1 + 1               -- right column
local TW1 = X0 + CW - TX - 1
local PG_H = 14
local PG_Y, HS_Y, OP_Y, AC_Y = TOP, TOP + 14, TOP + 25, TOP + 12
local HROWS, OROWS = 9, 8
local HCOLS = { { "SYMBOL", 9 }, { "SHARES", 9 }, { "AVG COST", 11 }, { "LAST", 11 }, { "TODAY", 8 }, { "VALUE", 14 }, { "P/L", 14 }, { "P/L %", 9 } }
local OCOLS = { { "SYMBOL", 8 }, { "TYPE", 5 }, { "STRIKE", 10 }, { "EXPIRES", 8 }, { "QTY", 5 }, { "OPEN", 9 }, { "NOW", 9 }, { "VALUE", 13 }, { "P/L", 12 }, { "P/L %", 6 } }

local function row(x, y, cols, cells, colors, b)
  local cx = x
  for i, c in ipairs(cols) do
    textW(cx, y, c[2] + 1, tostring(cells[i] or ""), colors[i] or G.text, b, i > 1 and "right" or nil)
    cx = cx + c[2] + 1
  end
  return cx
end

local function plColor(v) return (v or 0) > 0 and SK.up or ((v or 0) < 0 and SK.down or G.text) end

local function drawSummary()
  local sv, ov = totals()
  local total = pf.cash + sv + ov
  local pl = total - pf.deposits
  local need, cov = BX.hold()
  local nc = 0
  for _, n in pairs(cov) do nc = nc + n end
  local x, w = TX, TW1
  D.panel(x, TOP, w, 11, "ACCOUNT · " .. pf.owner, G.accent)
  local function line(r, label, v, vc, note)
    D.segs(x + 1, TOP + r, w - 2, { { fit(label, 11), G.dim }, { note or "", G.dim } }, v, G.panel, vc or G.text)
  end
  line(1, "TOTAL", money(total), G.gold)
  line(2, "PROFIT/LOSS", string.format("%s (%+.2f%%)", signedMoney(pl), pf.deposits > 0 and pl / pf.deposits * 100 or 0), plColor(pl))
  line(3, "DEPOSITED", money(pf.deposits), G.dim)
  line(5, "SAVINGS", money(pf.cash))
  line(6, "STOCKS", money(sv))
  line(7, "OPTIONS", money(ov))
  line(8, "HELD", money(need), need > 0 and G.warn or G.dim, "  for short options")
  line(9, "COVERED", nc > 0 and (nc .. (nc == 1 and " call" or " calls")) or "none", nc > 0 and SK.up or G.dim, "  by your shares")
  local open = marketOpen("SPY")
  D.segs(x + 1, TOP + 10, w - 2, { { open and "● MARKET OPEN" or "○ MARKET CLOSED", open and SK.up or G.dim },
    { open and "" or "  9:30-4:00 ET; -USD/=X trade", G.dim } })
end

local function drawValueGraph(reg)
  local y0 = PG_Y
  local title = V.pfInv and "INVESTMENTS ONLY ▾" or "PORTFOLIO VALUE ▾"
  D.panel(PX1, y0, PW1, PG_H - 1, title, G.gold)
  if reg then region(stockRegions, PX1, y0, unicode.len(title) + 2, 1, function()
    popupMenu(PX1, y0 + 1, {
      { (V.pfInv and "  " or "● ") .. "Portfolio value (savings + investments)", function() V.pfInv, V.psel = false, nil end },
      { (V.pfInv and "● " or "  ") .. "Investments only (stocks, crypto, options)", function() V.pfInv, V.psel = true, nil end },
    })
  end) end
  D.tabs(PX1 + PW1 - 1, y0, PV_RANGES, V.pfRange, G.gold, function(i) V.pfRange, V.psel = i, nil; drawValueGraph() end, reg)
  local R = PV_RANGES[V.pfRange]
  local S = PV[(V.pfInv and "i" or "") .. R[2]]
  local n = SR.count(S)
  local i0 = 1
  local ds
  if R[2] == "m5" then i0, ds = rangeStart(S, R[3])
  elseif R[3] > 0 then i0 = max(1, n - R[3] + 1) end
  local first = n > 0 and SR.dec(S.data, i0)
  local lastV = n > 0 and SR.dec(S.data, n)
  local up = (lastV or 0) >= (first or 0)
  local info = D.chart(PX1 + 1, y0 + 2, PW1 - 2, PG_H - 5, S, i0, n, {
    color = up and SK.up or SK.down, prev = (not V.pfInv) and pf.deposits or nil, stretch = false, labelW = 10, label = D.shortMoney,
    days = ds or (R[2] == "m5" and SR.dayStarts(S)) or nil, sel = V.psel, area = true })
  V.pinfo = info
  local sv, ov = totals()
  local total = (V.pfInv and 0 or pf.cash) + sv + ov
  local ch = first and (total - first) or nil
  D.segs(PX1 + 1, y0 + 1, PW1 - 2, { { "NOW ", G.dim }, { money(total) .. "   ", G.gold },
    { R[1] .. " ", G.dim },
    { ch and string.format("%s (%+.2f%%)", signedMoney(ch), first > 0 and ch / first * 100 or 0) or "--", ch and plColor(ch) or G.dim } },
    commas(n - i0 + 1) .. " points")
  if not info then
    textW(PX1 + 1, y0 + 5, PW1 - 2, (R[2] == "m5") and "The value is saved every 5 minutes while Lymanos runs."
      or "One point per day - this fills in as the days go by.", G.dim, G.panel, "center")
  end
  local c = V.psel
  if info and c and info.ct[c] then
    D.segs(PX1 + 1, y0 + PG_H - 2, PW1 - 2, { { "► ", G.accent }, { fmtStamp(info.ct[c]) .. "   ", G.text },
      { money(info.last[c]), G.gold } }, V.pfInv and "" or ("vs deposits " .. signedMoney(info.last[c] - pf.deposits)), G.panel,
      V.pfInv and G.dim or plColor(info.last[c] - pf.deposits))
  else
    text(PX1 + 11, y0 + PG_H - 3, dateLabels(info, S, i0, n, ds, PW1 - 12), G.dim, G.panel)
    if V.pfInv then
      D.segs(PX1 + 1, y0 + PG_H - 2, PW1 - 2, { { "stocks, crypto and options only - savings not included", G.dim } }, "click to read a value")
    else
      D.segs(PX1 + 1, y0 + PG_H - 2, PW1 - 2, { { "- - ", SK.prevLine }, { "money deposited (break-even)", G.dim } }, "click to read a value")
    end
  end
  if reg then region(stockRegions, PX1 + 11, y0 + 2, PW1 - 12, PG_H - 5, function(px)
    if not V.pinfo then return end
    local col = px - V.pinfo.gx + 1
    for d = 0, 6 do
      if V.pinfo.ct[col - d] then col = col - d; break end
      if V.pinfo.ct[col + d] then col = col + d; break end
    end
    V.psel = (V.psel ~= col and V.pinfo.ct[col]) and col or nil
    drawValueGraph()
  end) end
end

local function holdSyms()
  local l = {}
  for s in pairs(pf.stocks) do l[#l + 1] = s end
  table.sort(l)
  return l
end

local function drawHoldings()
  local syms = holdSyms()
  V.hScroll = max(0, min(V.hScroll, #syms - HROWS))
  for i = 1, HROWS do
    local s = syms[i + V.hScroll]
    local y = HS_Y + 1 + i
    local b = (i % 2 == 0) and G.alt or G.panel
    if s then
      local h, q = pf.stocks[s], quotes[s]
      local last = q and q.price
      local val = h.sh * (last or h.avg)
      local pl = last and (last - h.avg) * h.sh
      local _, pct, pcol = fmtChange(q)
      local cx = row(PX1 + 1, y, HCOLS,
        { " " .. s, commas(h.sh), fmtPrice(h.avg), fmtPrice(last), pct, money(val), signedMoney(pl),
          pl and h.avg > 0 and string.format("%+.2f%%", (last / h.avg - 1) * 100) or "--" },
        { G.accent, G.text, G.dim, G.text, pcol, G.text, plColor(pl), plColor(pl) }, b)
      fill(PX1, y, 1, 1, b)
      fill(cx, y, PX1 + PW1 - cx, 1, b)
    else
      fill(PX1, y, PW1, 1, G.panel)
    end
  end
  if #syms == 0 then textW(PX1, HS_Y + 5, PW1, "No stocks yet. Buy some in the Trade tab.", G.dim, G.panel, "center") end
  textW(PX1 + PW1 - 36, HS_Y, 35, #syms > HROWS and string.format("%d-%d of %d  (scroll)", V.hScroll + 1, min(#syms, V.hScroll + HROWS), #syms)
    or (#syms > 0 and "click one to trade it" or ""), G.dark, G.accent, "right")
end

local function drawOptions()
  V.oScroll = max(0, min(V.oScroll, #pf.options - OROWS))
  for r = 1, OROWS do
    local o = pf.options[r + V.oScroll]
    local y = OP_Y + 1 + r
    local b = (r % 2 == 0) and G.alt or G.panel
    if o then
      local q = quotes[o.sym]
      local mid = (q and q.price) and optionMid(o.sym, o.otype, o.K, o.exp, q.price)
      local val = (mid or o.paid) * CONTRACT * o.qty
      local pl = mid and (mid - o.paid) * CONTRACT * o.qty
      local pct = (pl and o.paid > 0) and pl / (o.paid * CONTRACT * math.abs(o.qty)) * 100
      local e = toEastern(o.exp)
      local cx = row(PX1 + 1, y, OCOLS,
        { " " .. o.sym, o.otype == "C" and "CALL" or "PUT", fmtPrice(o.K), string.format("%02d/%02d", e.month, e.day), o.qty,
          fmtPrice(o.paid), mid and fmtPrice(mid) or "--", money(val), signedMoney(pl),
          pct and string.format("%+.0f%%", pct) or "--" },
        { G.accent, o.otype == "C" and SK.up or SK.down, G.text, G.dim, o.qty < 0 and SK.down or G.text, G.dim, G.text, G.text, plColor(pl), plColor(pl) }, b)
      fill(PX1, y, 1, 1, b)
      fill(cx, y, PX1 + PW1 - cx, 1, b)
    else
      fill(PX1, y, PW1, 1, G.panel)
    end
  end
  if #pf.options == 0 then textW(PX1, OP_Y + 5, PW1, "No options yet. Buy, sell or build a strategy in the Trade tab.", G.dim, G.panel, "center") end
  textW(PX1 + PW1 - 36, OP_Y, 35, #pf.options > OROWS and string.format("%d-%d of %d  (scroll)", V.oScroll + 1, min(#pf.options, V.oScroll + OROWS), #pf.options)
    or (#pf.options > 0 and "click one to close it" or ""), G.dark, G.violet, "right")
end

local function wrapText(s, w, n)
  local out, line = {}, ""
  for word in tostring(s or ""):gmatch("%S+") do
    if unicode.len(line) + unicode.len(word) + 1 > w and line ~= "" then out[#out + 1] = line; line = word
    else line = (line == "") and word or (line .. " " .. word) end
  end
  if line ~= "" then out[#out + 1] = line end
  while #out > n do table.remove(out) end
  return out
end

-- recent activity: the time, then the trade on one or two lines
local function drawTrades()
  local y, w = AC_Y + 1, TW1 - 2
  V.aScroll = max(0, min(V.aScroll, #pf.trades - 5))
  for i = 1 + V.aScroll, #pf.trades do
    local t = pf.trades[i]
    local stamp, rest = t:match("^(%d+/%d+ +%d+:%d+:%d+ %a%a)  (.*)$")
    if not stamp then stamp, rest = "", t end
    local lines = wrapText(rest, w - 2, 3)
    if y + #lines > BOT then break end
    local col = G.dim
    if rest:find("^BUY") then col = SK.up
    elseif rest:find("^SELL") or rest:find("^CALLED") then col = SK.down
    elseif rest:find("^SPREAD") or rest:find("^CLOSE") then col = G.accent
    elseif rest:find("^EXPIRED") then col = G.gold
    elseif rest:find("^DIVIDEND") then col = 0x6FCF7F
    elseif rest:find("^CASINO") then col = G.violet end
    if i > 1 + V.aScroll then col = lerp(col, G.panel, 0.3) end
    textW(TX + 1, y, w, stamp, G.axis, G.panel)
    for k, l in ipairs(lines) do textW(TX + 1, y + k, w, "  " .. l, col, G.panel) end
    y = y + #lines + 1
  end
  if y <= BOT then fill(TX, y, TW1, BOT - y + 1, G.panel) end
end

local function drawPortfolio(full)
  if not pf then pfLoad() end
  if PV.owner ~= PLAYER_NAME then pvLoad() end
  if full then
    fill(X0, TOP, CW, BOT - TOP + 1, G.bg)
    D.panel(PX1, HS_Y, PW1, HROWS + 2, "STOCKS", G.accent)
    local cx = PX1 + 1
    for i, c in ipairs(HCOLS) do textW(cx, HS_Y + 1, c[2] + 1, (i == 1 and " " or "") .. c[1], G.dim, G.panel, i > 1 and "right" or nil); cx = cx + c[2] + 1 end
    D.panel(PX1, OP_Y, PW1, OROWS + 2, "OPTIONS", G.violet)
    cx = PX1 + 1
    for i, c in ipairs(OCOLS) do textW(cx, OP_Y + 1, c[2] + 1, (i == 1 and " " or "") .. c[1], G.dim, G.panel, i > 1 and "right" or nil); cx = cx + c[2] + 1 end
    D.panel(TX, AC_Y, TW1, BOT - AC_Y + 1, "RECENT ACTIVITY", G.axis, #pf.trades > 5 and "scroll" or "")
    -- click a holding: the Trade tab opens with it filled in (the lists can scroll)
    for i = 1, HROWS do
      region(stockRegions, PX1, HS_Y + 1 + i, PW1, 1, function()
        local s = holdSyms()[i + V.hScroll]
        if not s then return end
        BX.setSym(s)
        tk.mode, tk.qty, stockView = "stock", floor(pf.stocks[s].sh), "trade"
        drawStockWindow()
      end)
    end
    for r = 1, OROWS do
      region(stockRegions, PX1, OP_Y + 1 + r, PW1, 1, function()
        local o = pf.options[r + V.oScroll]
        if not o then return end
        if tk.sym ~= o.sym then BX.setSym(o.sym) end
        tk.mode, tk.marks, tk.cq, tk.msg, stockView = "option", { [o] = true }, nil, nil, "trade"
        drawStockWindow()
      end)
    end
    drawValueGraph(true)
  end
  drawSummary()
  drawHoldings()
  drawOptions()
  drawTrades()
end

------------------------------------------------------- TRADE TAB (lymtrade.lua)
-- The tab's code is its own file: read when the tab opens, dropped when you go
-- to another tab, close Brokerage or leave it in the background. What you had
-- typed stays in tk, and everything that must always run (prices, expiry, what
-- backs your short options) is in this file.
function BX.dropTrade()
  if tk.focus and TR then pcall(TR.blur) end
  TR, tk.flash, tk.focus, tk.input = nil, nil, false, ""
end

function BX.loadTrade()
  if TR then return true end
  local file = CONFIG.TRADE_FILE or "/home/lymtrade.lua"
  if not filesystem.exists(file) then return false, file .. " is missing. Copy lymtrade.lua there." end
  -- the tab needs about 200 KB; short pauses let Lua clear out old garbage first
  for _ = 1, 10 do
    if computer.freeMemory() >= 300000 then break end
    os.sleep(0)
  end
  if computer.freeMemory() < 200000 then return false, "Not enough free memory. Close another app (Casino, Email, Notepad) and try again." end
  local fn, err = loadfile(file)
  if not fn then return false, tostring(err) end
  local ok, m = pcall(fn, {
    CONFIG = CONFIG, G = G, SK = SK, D = D, V = V, tk = tk, OF = OF, BX = BX, CONTRACT = CONTRACT,
    X = PX1, W = CW - 2, TOP = TOP, BOT = BOT,
    pf = function() if not pf then pfLoad() end return pf end,
    quotes = quotes, stocks = stocks, inet = inet ~= nil, unicode = unicode, computer = computer,
    region = function(x, y, w, h, fn2) region(stockRegions, x, y, w, h, fn2) end,
    redraw = function() drawStockWindow() end,
    text = text, textW = textW, fill = fill, fit = fit, lerp = lerp, commas = commas, wrapText = wrapText,
    newCanvas = newCanvas, cset = cset, cline = cline, crender = crender,
    now = now, toEastern = toEastern, fmtPrice = fmtPrice, fmtChange = fmtChange, money = money, signedMoney = signedMoney,
    plColor = plColor, holdSyms = holdSyms, histOf = histOf, count = SR.count, rangeStart = rangeStart, dateLabels = dateLabels,
    marketOpen = marketOpen, tradePrice = tradePrice, volatility = volatility, expiries = expiries,
    ncdf = ncdf, blackScholes = blackScholes, logTrade = logTrade, bankTx = bankTx, save = pfSave, tax = BX.tax,
  })
  if not ok or type(m) ~= "table" then return false, tostring(m) end
  if not m.taxes then return false, "This version of Lymanos needs the newer lymtrade.lua. Copy it to " .. file .. "." end
  TR = m
  return true
end

function BX.drawTrade(full)
  if not pf then pfLoad() end
  if not tk.sym then
    local s = stockSel or stocks.tickers[1]
    if s then BX.setSym(s) end
  end
  if not TR and not full then return end
  local ok, err = BX.loadTrade()
  if ok then
    ok, err = pcall(TR.draw, full)
    if not ok then TR, tk.focus, tk.input, tk.flash = nil, false, "", nil end
  end
  if not ok then
    fill(X0, TOP, CW, BOT - TOP + 1, G.bg)
    D.panel(PX1 + 20, TOP + 10, CW - 42, 8, "TRADE", G.bad)
    textW(PX1 + 22, TOP + 12, CW - 46, "The Trade tab couldn't open:", G.text, G.panel)
    for i, l in ipairs(wrapText(err, CW - 46, 3)) do textW(PX1 + 22, TOP + 12 + i, CW - 46, l, G.warn, G.panel) end
  end
end

OF.redraw = function()
  if activeApp ~= "stock" or overlay then return end
  if stockView == "portfolio" then drawPortfolio(false)
  elseif stockView == "trade" then BX.drawTrade(false) end
end

-- symbols you trade or own that aren't on the watchlist (they still need prices)
OF.extras = function()
  local out, seen = {}, {}
  local function add(sym) if sym and not seen[sym] and not OF.watched(sym) then seen[sym] = true; out[#out + 1] = sym end end
  add(tk.sym)
  if pf then
    for _, z in ipairs(pf.prz or {}) do if z.st == "price" then add(z.v) end end   -- a Prize Wheel share needs a price
    for sym in pairs(pf.stocks) do add(sym) end
    for _, o in ipairs(pf.options) do add(o.sym) end
  end
  return out
end

-- once per second from the main loop: expiry settlement, live values,
-- portfolio value, saving
local function pfTick()
  local up = computer.uptime()
  local shown = activeApp == "stock" and (stockView == "portfolio" or stockView == "trade") and not overlay
  local f = tk.flash
  if f and up - f.at >= 0.4 then          -- un-light the last clicked button
    tk.flash = nil
    if shown and TR and stockView == "trade" and f.paint then f.paint(false) end
  end
  if up - pfLastTick < 5 then return end
  pfLastTick = up
  if not pf then pfLoad() end
  if settleExpired() and shown then drawStockWindow() end
  if activeApp ~= "stock" then            -- in the background for a while: free the Trade tab's memory
    V.hiddenAt = V.hiddenAt or up
    if TR and up - V.hiddenAt >= 30 then BX.dropTrade() end
  else V.hiddenAt = nil end
  for k, c in pairs(OF.chains) do         -- option chains too old to be used
    if not c.pending and now() - c.at > 1800 then OF.chains[k] = nil end
  end
  BX.divTick()
  if shown and pf then       -- keep Yahoo option quotes fresh for what's on screen
    for _, o in ipairs(pf.options) do if o.exp > now() then OF.ensure(o.sym, o.exp, true) end end
    if stockView == "trade" and tk.mode == "option" then OF.ensure(tk.sym, tk.exp) end
  end
  if up - PV.at >= 60 then
    PV.at = up
    pvRecord()
    if shown and stockView == "portfolio" then drawValueGraph() end
  end
  if PV.dirty and up - PV.savedAt >= 600 then pvSave() end
  if V.dirty and up - V.savedAt >= 300 then saveStocks() end
end

local function drawStockBody()
  if stockView ~= "trade" and TR then BX.dropTrade() end
  if stockView == "dashboard" then stockDashboard()
  elseif stockView == "portfolio" then drawPortfolio(true)
  elseif stockView == "trade" then BX.drawTrade(true)
  else stockList(); stockGraph(true) end
end

-- redraw the parts that show one symbol (after a quote arrives)
local function refreshStockSym(sym)
  if activeApp ~= "stock" or overlay then return end
  if stockView == "portfolio" or stockView == "trade" then OF.redraw(); drawStockStatus(); return end
  for i, s in ipairs(stocks.tickers) do
    if s == sym then
      if stockView == "dashboard" then stockTile(i) else stockListRow(i) end
    end
  end
  if stockView == "details" and sym == stockSel then stockGraph() end
  drawStockStatus()
end

onQuote = function(sym, q, err)
  local watched = OF.watched(sym)
  if not watched then
    local used = false
    for _, s in ipairs(OF.extras()) do if s == sym then used = true end end
    if not used then return end
  end
  if q then
    local old = quotes[sym]
    q.name = q.name or (old and old.name)
    q.at = now()
    quotes[sym] = q
    backoff = 0
    if watched then
      local merged = mergeSeries(sym, q.st, q.sp)
      if logPrice(sym, q) or merged then V.dirty = true end
    end
    q.st, q.sp = nil, nil
    stockMsg = "Updated " .. sym .. " at " .. fmtTime(now())
  else
    quotes[sym] = quotes[sym] or {}
    quotes[sym].err = err
    if tostring(err):find("429") then backoff = min(600, backoff + 60) end
    stockMsg = sym .. ": " .. tostring(err)
  end
  refreshStockSym(sym)
end

-- actions -----------------------------------------------------------------

local function addTicker()
  local sym = stockInput:upper():gsub("%s", "")
  stockInput, stockFocus = "", false
  if sym == "" then drawInput(); return end
  for _, s in ipairs(stocks.tickers) do
    if s == sym then stockMsg = sym .. " is already on the list."; stockSel = sym; drawStockWindow(); return end
  end
  if #stocks.tickers >= CONFIG.STOCK_MAX_TICKERS then
    stockMsg = "The list is full (" .. CONFIG.STOCK_MAX_TICKERS .. "). Remove one first."
    drawStockWindow(); return
  end
  stocks.tickers[#stocks.tickers + 1] = sym
  histOf(sym)
  stockSel = sym
  saveStocks()
  queueFetch(sym, true, "bars")
  stockMsg = inet and ("Added " .. sym .. " - fetching price...")
             or ("Added " .. sym .. " - no Internet Card, so prices can't load yet.")
  drawStockWindow()
end

local function removeTicker()
  if not stockSel then stockMsg = "Select a ticker first."; drawStockStatus(); return end
  local sym = stockSel
  dialog("Remove Ticker", { "Remove " .. sym .. " and its saved price history?" }, {
    { "Yes", function()
        for i, s in ipairs(stocks.tickers) do if s == sym then table.remove(stocks.tickers, i); break end end
        stocks.history[sym], quotes[sym] = nil, nil
        stockSel = stocks.tickers[1]
        saveStocks()
        stockMsg = "Removed " .. sym .. "."
      end },
    { "No" },
  })
end

local function selectTicker(i)
  local sym = stocks.tickers[i]
  if not sym then return end
  V.gsel = nil
  if stockView == "dashboard" then
    stockSel, stockView = sym, "details"
    drawStockWindow()
  else
    local old = stockSel
    stockSel = sym
    for j, s in ipairs(stocks.tickers) do if s == old or s == sym then stockListRow(j) end end
    stockGraph()
  end
end

local function closeStock()
  if V.dirty then saveStocks() end
  if PV.dirty then pvSave() end
  BX.dropTrade()
  stockOpen = false
  activeApp = nil
  drawAll()
end

local function aboutStock()
  dialog("About Brokerage", {
    "Prices come from " .. (CONFIG.STOCK_PROVIDER == "finnhub" and "Finnhub" or "Yahoo Finance") .. " through the Internet Card.",
    "Refresh every " .. CONFIG.STOCK_REFRESH .. " s. Up to " .. commas(CONFIG.STOCK_LOG_MAX)
      .. " five-minute prices are kept per ticker (4 bytes each).",
    "Portfolio value: every 5 minutes for a week, then one point a day.",
    "Tickers use Yahoo symbols: AAPL, SPY, ^GSPC, BTC-USD, EURUSD=X.",
    "Covered calls: 100 of your shares back each short call. In the money at expiry, they are sold at the strike.",
    "Quotes may be delayed. Paper money only - not for real trading decisions.",
  }, { { "OK" } })
end

local function stockMenus()
  return {
    { "Brokerage", function() return {
        { "About Brokerage...", aboutStock },
        { "-" },
        { "Add Ticker", function() stockFocus = true end },
        { "Remove Selected...", removeTicker },
        { "Refresh Now", function() refreshAll() end },
        { "-" },
        { "Close Brokerage", closeStock },
      } end },
    { "View", function() return {
        { "Dashboard", function() stockView = "dashboard" end },
        { "Details + Graph", function() stockView = "details" end },
        { "Portfolio", function() stockView = "portfolio" end },
        { "Trade", function() stockView = "trade" end },
      } end },
  }
end

drawStockWindow = function()
  stockRegions = {}
  local viewName = (stockView == "dashboard" and "Dashboard") or (stockView == "portfolio" and ("Portfolio (" .. PLAYER_NAME .. ")"))
    or (stockView == "trade" and ("Trade (" .. PLAYER_NAME .. ")")) or "Details"
  UI.frame("Brokerage - " .. viewName)

  -- toolbar
  fill(WX + 1, 5, WW - 2, 3, K.face)
  text(17, 6, "Ticker:", K.black, K.face)
  drawInput()
  region(stockRegions, 25, 5, 18, 3, function() stockFocus = true; drawInput() end)
  button(stockRegions, 44, 5, 9, "Add", addTicker)
  button(stockRegions, 54, 5, 12, "Remove", removeTicker)
  button(stockRegions, 67, 5, 13, "Refresh", function()
    refreshAll(); stockMsg = "Refreshing..."; drawStockStatus()
  end)
  local function viewBtn(x, w, label, key)
    button(stockRegions, x, 5, w, label,
      function() stockView = key; drawStockWindow() end, stockView == key)
  end
  viewBtn(83, 18, "Dashboard", "dashboard")
  viewBtn(102, 16, "Details", "details")
  viewBtn(119, 18, "Portfolio", "portfolio")
  viewBtn(138, 18, "Trade", "trade")
  -- header strip
  fill(X0, WY + 6, CW, 1, G.header)
  text(X0 + 1, WY + 6, "≡ BROKERAGE · " .. viewName:upper(), G.accent, G.header)
  local open = marketOpen("SPY")
  textW(X0 + CW - 52, WY + 6, 51, (open and "● MARKET OPEN" or "○ MARKET CLOSED") .. "   " .. fmtTime(now()),
    open and G.good or G.dim, G.header, "right")

  drawStockBody()
  if stockView == "dashboard" then
    for i = 1, CONFIG.STOCK_MAX_TICKERS do
      local x, y = tileXY(i)
      region(stockRegions, x, y, TW, TH, function() selectTicker(i) end)
    end
  elseif stockView == "details" then
    for i = 1, 12 do
      region(stockRegions, X0, LIST_Y + 1 + i, CW, 1, function() selectTicker(i) end)
    end
  end
  drawStockStatus()
end

local function openStock()
  stockOpen = true
  activeApp = "stock"
end
openStockApp = openStock
stockAppOpen = function() return stockOpen end

-- typing into the ticker box
local function stockKey(ch, code)
  if code == 28 or code == 156 then addTicker()
  elseif code == 1 then stockFocus = false; drawInput()
  elseif code == 14 then stockInput = stockInput:sub(1, -2); drawInput()
  elseif ch and ch > 0 then
    local c = string.char(ch):upper()
    if c:match("[%w%.%-%^=]") and #stockInput < 15 then stockInput = stockInput .. c; drawInput() end
  end
end

-- mouse wheel over the lists
local function stockScroll(x, y, dir)
  if not pf then return end
  if stockView == "trade" and TR then TR.scroll(x, y, dir); return end
  if stockView ~= "portfolio" then return end
  if x >= TX then
    if y >= AC_Y then V.aScroll = V.aScroll - dir; drawTrades() end
  elseif y > HS_Y and y < OP_Y then V.hScroll = V.hScroll - dir; drawHoldings()
  elseif y > OP_Y then V.oScroll = V.oScroll - dir; drawOptions() end
end

return {
  drawWindow = function() drawStockWindow() end,
  menus = stockMenus, close = closeStock,
  drawStatus = drawStockStatus,
  drawInput = function()
    drawInput()
    if activeApp == "stock" and stockView == "trade" and not overlay then BX.drawTrade(false) end
  end,
  load = function() loadStocks(); pfLoad(); pvLoad() end,
  reloadAccount = function()
    tk.marks, tk.cq = {}, nil
    if PV.dirty then pvSave() end
    pfLoad(); pvLoad()
  end,
  tick = function() pfTick() end,
  -- the Casino uses the same account
  acct = function() if not pf then pfLoad() end return pf end,
  saveAcct = function() pfSave() end,
  logTrade = function(s) if pf then logTrade(s) end end,
  bankTx = function(a, k, d) if not pf then pfLoad() end bankTx(a, k, d) end,
  tax = function(k, v) if not pf then pfLoad() end BX.tax(k, v) end,
  free = function() if not pf then pfLoad() end return pf.cash - (BX.hold()) end,      -- savings not held for short options
  -- Prize Wheel: a share added without paying for it (cost basis = price)
  addShares = function(sym, n, price, why)
    if not pf then pfLoad() end
    BX.mark(sym)
    local h = pf.stocks[sym] or { sh = 0, avg = 0 }
    h.avg = (h.sh * h.avg + n * price) / (h.sh + n)
    h.sh = h.sh + n
    pf.stocks[sym] = h
    logTrade(string.format("PRIZE %d %s @ %s (%s)", n, sym, fmtPrice(price), why or "prize"))
  end,
  price = function(sym) local q = quotes[sym]; return q and q.price end,
  fetch = function(sym) if inet then queueFetch(sym, false, "quote") end end,
  -- what you own (stocks, crypto, forex, options) at the latest prices, biggest first
  holdings = function()
    if not pf then pfLoad() end
    local list, tot = {}, 0
    for s, h in pairs(pf.stocks) do
      local q = quotes[s]
      local live = q and q.price
      local v = h.sh * (live or h.avg)
      list[#list + 1] = { label = s, kind = s:find("%-USD$") and "Crypto" or (s:find("=X$") and "Forex" or "Stock"),
                          qty = commas(h.sh), value = v, live = live ~= nil }
      tot = tot + v
    end
    for _, o in ipairs(pf.options) do
      local q = quotes[o.sym]
      local mid = (q and q.price) and optionMid(o.sym, o.otype, o.K, o.exp, q.price) or o.paid
      local v = mid * CONTRACT * o.qty
      list[#list + 1] = { label = o.sym .. " " .. fmtPrice(o.K) .. (o.otype == "C" and "C" or "P") .. (o.qty < 0 and " short" or ""), kind = "Option",
                          qty = o.qty .. " ct", value = v, live = q ~= nil and q.price ~= nil }
      tot = tot + v
    end
    table.sort(list, function(a, b) return a.value > b.value end)
    return list, tot
  end,
  refreshAll = refreshAll,
  busy = httpBusy,
  pump = pumpHttp,
  scroll = stockScroll,
  save = function() if V.dirty then saveStocks() end; if PV.dirty then pvSave() end end,
  key = function(ch, code)
    if not tk.focus then stockKey(ch, code)
    elseif TR then TR.key(ch, code) else tk.focus = false end
  end,
  hasTickers = function()
    return #stocks.tickers > 0 or (tk.sym ~= nil) or (pf ~= nil and (next(pf.stocks) ~= nil or #pf.options > 0))
  end,
  hasInternet = function() return inet ~= nil end,
  fetch = function(item, front) return OF.queue(item, front) end,   -- other apps' downloads (the sportsbook)
  due = function() return computer.uptime() >= nextRefresh end,
  focus = function(v)
    if v ~= nil then
      stockFocus = v
      if not v and tk.focus then            -- clicking somewhere else keeps what was typed
        if TR then TR.blur() end
        tk.focus, tk.input = false, ""
      end
    end
    return stockFocus or tk.focus
  end,
  regions = function() return stockRegions end,
  resetRegions = function() stockRegions = {} end,
}
end)()


------------------------------------------------------------ COMPUTER
-- Storage, memory, power and component details for this computer.
-- Own function = own local-variable budget (see Brokerage).
local SYS = (function()
local tab = "storage"          -- "storage" | "memory" | "components"
local sysRegions = {}
local memHist, powHist = {}, {}   -- last 120 samples (one per second)
local compList, compSel, compScroll = {}, 1, 0
local devInfo = {}
local lastSlow = 0

local PX0, PY0, PW, PH = 16, 9, 140, 34    -- the page under the tabs (bigger in full screen)
local FX0, FW, FY = WX, WW, WY + WH - 2     -- the window: left edge, width, status row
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
  -- a glossy bar: lighter upper half
  col = col or BAR_FG
  if n > 0 then text(x, y, string.rep("▀", n), lerp(col, 0xFFFFFF, 0.4), col) end
  if n < w then text(x + n, y, string.rep("▀", w - n), 0xD2D2D2, 0xF0F0F0) end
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
    for xx = 1, w do cset(cv, xx, yy, 0xF0F0F0) end        -- solid: one draw, not one per dot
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
  local w = 24
  local x = FX0 + floor((FW - #TABS * (w + 1)) / 2)
  for _, t in ipairs(TABS) do
    button(sysRegions, x, PY0 - 4, w, t[2], function() tab = t[1]; drawAll() end, tab == t[1])
    x = x + w + 1
  end
end

local function drawPanelFrame()
  text(FX0 + 1, PY0 - 1, string.rep("─", FW - 2), K.line2, K.face)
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
    textW(x + 2, yy, 48, "■ " .. name, K.black, K.face)
    textW(x + 50, yy, 40, "Mounted at " .. table.concat(d.paths, ", "), K.sh, K.face)
    textW(x + 90, yy, PW - 96, d.kind .. (d.ro and "  [read-only]" or ""), K.sh, K.face)
    local frac = (d.total and d.total > 0 and d.total ~= math.huge) and d.used / d.total or 0
    bar(x + 4, yy + 1, 60, frac, frac > 0.9 and K.red or K.navy)
    textW(x + 66, yy + 1, PW - 72, human(d.used) .. " used of " .. human(d.total)
      .. ((d.total and d.total ~= math.huge) and string.format("   (%d%% full, %s free)", floor(frac * 100 + 0.5), human(d.total - d.used)) or ""),
      K.black, K.face)
  end

  local y2 = y + 20
  if full then groupBox(x, y2, PW - 4, PH - 22, "Files in /home") end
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
local GROW_FILE = "/home/lymanos_storage.dat"   -- one line per day: day number, bytes in /home
-- every data file Lymanos writes, and how much of it is kept
local KINDS = {
  { "Bank", "accounts (savings + portfolio)", "^lymanos_portfolio_.*%.dat$", CONFIG.BANK_HISTORY .. " transactions + 40 trades each" },
  { "", "portfolio value graphs", "^lymanos_pfvalue_.*%.dat$", "1 week of 5-min + 5 years of days" },
  { "Brokerage", "saved stock prices", "^lymanos_stocks%.dat$", commas(CONFIG.STOCK_LOG_MAX) .. " points x " .. CONFIG.STOCK_MAX_TICKERS .. " tickers" },
  { "Economy", "economy size history", "^lymanos_economy%.dat$", "7 days of 15-min points" },
  { "Casino", "tables, rounds, history", "^lymanos_casino_.*%.dat$", "last results per player" },
  { "Old Logs", "from the removed Logs app", "^lymanos_archive%.dat$", "not used any more", true },
  { "", "last lscstats packet", "^lscstats_copy%.dat$", "not used any more", true },
  { "Email", "contacts", "^lymanos_maildir%.dat$", "everyone heard on the network" },
  { "System", "settings + clock", "^lymanos_settings%.dat$", "fixed size" },
  { "", "this report's growth log", "^lymanos_storage%.dat$", "60 days" },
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
    if r.files > 0 or not k[5] then rows[#rows + 1] = r end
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
  L[#L + 1] = { { "Every Lymanos data file has a fixed limit (KEPT), so they level off and stop growing once full.", RG.text } }
  L[#L + 1] = { { "Only new players' accounts and programs you add make /home bigger.", RG.dim } }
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
    human(total - free) .. " of RAM including OpenOS.", K.sh, K.face)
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
  local yy = FY
  fill(FX0 + 1, yy, FW - 2, 1, K.face)
  local total, free = computer.totalMemory(), computer.freeMemory()
  textW(FX0 + 2, yy, 46, "Memory: " .. human(total - free) .. " / " .. human(total), K.sh2, K.face)
  textW(FX0 + 50, yy, 40, string.format("Energy: %d%%", floor(computer.energy() / max(1, computer.maxEnergy()) * 100 + 0.5)), K.sh2, K.face, "center")
  textW(FX0 + FW - 52, yy, 50, #compList .. " components   Uptime " .. fmtDur(computer.uptime()), K.sh2, K.face, "right")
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
  local gx, gy, gw, gh = UI.geo("sys")
  FX0, FW, FY = gx, gw, gy + gh - 2
  PX0, PY0, PW, PH = gx + 2, gy + 7, gw - 4, gh - 10
  local name = ""
  for _, t in ipairs(TABS) do if t[1] == tab then name = t[2] end end
  UI.frame("Computer - " .. name)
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
  tab = function(t) if t then tab = t end end,
  menus = function()
    local view = {}
    for i, t in ipairs(TABS) do view[i] = { (tab == t[1] and "● " or "  ") .. t[2], function() tab = t[1] end } end
    return { { "Computer", function() return { { "About This Computer...", function() openSettings("about") end }, { "Refresh", function() end },
      { "-" }, { "Close Computer", function() closeSysApp() end } } end }, { "View", function() return view end } }
  end,
  regions = function() return sysRegions end,
  resetRegions = function() sysRegions = {} end,
}
end)()
local sysOpen = false
openSysApp = function() sysOpen = true; activeApp = "sys" end
closeSysApp = function() sysOpen = false; activeApp = nil; drawAll() end
sysAppOpen = function() return sysOpen end

------------------------------------------------------------------ CASINO
-- Blackjack (alone, or with a friend at the same table) and Let it Ride (a
-- "crash" game). Casino money IS your Brokerage cash: same account, same file.
--
-- Money flow (nothing is ever paid or lost twice):
--   1. you bet: the money leaves your cash and is written to your account file
--      as an unfinished bet, then sent to the house server (houseview.lua)
--   2. the house confirms (BETOK) and keeps it - or refuses (BETNO) and you get
--      it straight back. The cards are only dealt once the house said yes.
--   3. the hand / ride ends: the result + payout is saved, then sent (RESULT)
--   4. the house pays (PAID): the payout lands in your cash and the bet is done
-- Anything unanswered is re-sent every few seconds (also after a restart) and
-- the house ignores repeats, so a lost wireless packet just means a short wait.
CAS = (function()
local C = {
  bg = 0x07090D, bar = 0x0F141B, bar2 = 0x19212C, line = 0x2A3544,
  felt = 0x0D5C3B, felt2 = 0x0A4A30, shade = 0x08402A,
  gold = 0xF2C14E, gold2 = 0xA8832E, text = 0xEEF1F5, dim = 0x8792A2, dark = 0x000000,
  red = 0xF0505A, green = 0x35D07F, blue = 0x4EA8FF, violet = 0xA77BFF, orange = 0xFF9F43,
  card = 0xFBFBF8, cred = 0xD0222D, cblk = 0x16181C, back = 0x8E1630, back2 = 0xC9506B,
  off = 0x1C232D, offT = 0x56606E,
}
local X0, X1 = WX + 1, WX + WW - 2
local CW = X1 - X0 + 1
local HY, FT, FB, BT, BB, SY = WY + 3, WY + 4, WY + 33, WY + 34, WY + 41, WY + WH - 2

-- M: window + UI state (one table = one local)
local M = { tab = "bj", reg = {}, open = false, msg = "Welcome! Place a bet to start.", focus = false, input = "",
            bet = 25, rbet = 10, auto = 0, mode = "solo", players = {}, hist = {}, crashes = {},
            lastFrame = 0, lastRetry = 0, lastAlive = 0, lastHello = 0, sent = false, inv = nil }
local S          -- blackjack table this computer runs (solo or as host)
local GV = nil   -- when seated at someone else's table: { id, host, hostName, view, heard }
local me = { settled = true }   -- my blackjack round: { rid, settled, waiting, guest }
local RD = { phase = "idle" }   -- Let it Ride round
local GAMENAME = { bj = "Blackjack", ride = "Let it Ride", rl = "Roulette", hr = "Horse Racing", sb = "Sportsbook" }
local function gname(g) return GAMENAME[g] or "Casino" end
local drawWindow, onBet, onPaid   -- forward
local RLT, PW, HRC, SBK           -- Roulette, Prize Wheel, Horse Racing, Sportsbook (below)

---------------------------------------------------------------- helpers
local function cents(v) return floor(v * 100 + 0.5) / 100 end
local function money(n)
  if not n then return "--" end
  local neg = n < 0
  n = math.abs(n)
  local whole = floor(n)
  local c = floor((n - whole) * 100 + 0.5)
  if c >= 100 then whole, c = whole + 1, c - 100 end
  return (neg and "-$" or "$") .. commas(whole) .. string.format(".%02d", c)
end
local function dollars(n)            -- "$1,250" (or "$12.50" with cents)
  if math.abs(n - floor(n)) < 0.005 then return (n < 0 and "-$" or "$") .. commas(math.abs(n)) end
  return money(n)
end
local function shortMoney(n)
  local a = math.abs(n)
  local f
  if a >= 1e9 then f = string.format("%.2fB", a / 1e9)
  elseif a >= 1e6 then f = string.format("%.2fM", a / 1e6)
  elseif a >= 1e4 then f = string.format("%.1fK", a / 1e3)
  else return money(n) end
  return (n < 0 and "-$" or "$") .. f
end
local function signed(n) return (n > 0 and "+" or "") .. money(n) end
local function visible() return activeApp == "casino" and not overlay and not LOCK.isLocked() end
local function redraw()
  if visible() then drawWindow()
  elseif not overlay and not LOCK.isLocked() then drawTaskbar(now()) end
end
local function say(m) M.msg = m end
local function sayDraw(m) M.msg = m; redraw() end

---------------------------------------------------------------- house link
local DEF = { open = true, min = 1, max = 5000, name = "House",
  bj = { on = true, decks = 6, pays = 1.5, h17 = false, dbl = "any", das = true, hands = 4, rsa = false, pen = 0.75 },
  ride = { on = true, edge = 0.03, cap = 100, speed = 0.115 },
  rl = { on = true, wheel = "american", basket = true },
  hr = { on = true, edge = 0.05 },
  sb = nil,                       -- sportsbook rules come from a houseview that has them
  pw = { on = true, slots = { "NVDA", 100, 0, 400, 75, "DPZ", 250, 0, 50, 500, "MU", 150, 0, 350, 125, "XOM", 300, 0, 450, 200 } } }
local HS = { addr = nil, rules = nil, heard = nil, wallet = nil }

local function num(v, d, lo, hi)
  v = tonumber(v)
  if not v or v ~= v then return d end
  return max(lo, min(hi, v))
end
local function fixRules(t)
  local b = type(t.bj) == "table" and t.bj or {}
  local r = type(t.ride) == "table" and t.ride or {}
  return { open = t.open ~= false, min = num(t.min, 1, 0.01, 1e12), max = num(t.max, 5000, 0.01, 1e12),
    name = tostring(t.name or "House"):sub(1, 24),
    bj = { on = b.on ~= false, decks = floor(num(b.decks, 6, 1, 8)), pays = num(b.pays, 1.5, 1, 2), h17 = b.h17 == true,
           dbl = (b.dbl == "9-11" or b.dbl == "10-11") and b.dbl or "any", das = b.das ~= false,
           hands = floor(num(b.hands, 4, 1, 4)), rsa = b.rsa == true, pen = num(b.pen, 0.75, 0.5, 0.9) },
    ride = { on = r.on ~= false, edge = num(r.edge, 0.03, 0, 0.5), cap = num(r.cap, 100, 1.01, 1e6),
             speed = num(r.speed, 0.115, 0.02, 1) },
    rl = { on = not (type(t.rl) == "table" and t.rl.on == false), basket = not (type(t.rl) == "table" and t.rl.basket == false),
           wheel = (type(t.rl) == "table" and t.rl.wheel == "european") and "european" or "american" },
    sb = type(t.sb) == "table" and { on = t.sb.on ~= false, legs = floor(num(t.sb.legs, 8, 2, 12)), cap = num(t.sb.cap, 100, 2, 100000) } or nil,
    hr = { on = not (type(t.hr) == "table" and t.hr.on == false),
           edge = num(type(t.hr) == "table" and t.hr.edge, 0.05, 0, 0.5) },
    pw = { on = not (type(t.pw) == "table" and t.pw.on == false), slots = (function()
      local sl = type(t.pw) == "table" and t.pw.slots
      if type(sl) ~= "table" or #sl ~= 20 then return DEF.pw.slots end
      local out = {}
      for i = 1, 20 do
        local v = sl[i]
        if type(v) == "string" and v:match("^[%w%.%-=%^]+$") then out[i] = v:upper():sub(1, 12)
        else out[i] = max(0, min(1e9, tonumber(v) or 0)) end
      end
      return out
    end)() } }
end
local function R() return HS.rules or DEF end
local function online() return HS.heard ~= nil and computer.uptime() - HS.heard <= (CONFIG.HOUSE_STALE or 20) end
local function hsend(kind, a, b)
  if HS.addr then pcall(wlan.send, HS.addr, CONFIG.HOUSE_PORT, "HOUSE", kind, a, b) end
end

---------------------------------------------------------------- ledger
-- pf.cas[rid] = { g = game, p = player, n = last seq, bets = { {s, a, k, st} }, res = {p, o, d, st, tot}, void }
-- bet st: "w" = waiting for the house, "ok" = the house has it. Saved in the
-- Brokerage account file together with the cash, so both change in one write.
local function ledger()
  local pf = ST.acct()
  pf.cas = pf.cas or {}
  return pf.cas, pf
end
local function newRid(tag)
  return tag .. wlan.address:sub(1, 4) .. string.format("%x%03x", floor(now()), math.random(0, 4095))
end
local function sendBet(rid, r, b)
  hsend("BET", serialization.serialize({ r = rid, s = b.s, a = b.a, g = r.g, k = b.k, p = r.p, x = b.x }))
end
local function sendRes(rid, r)
  hsend("RESULT", serialization.serialize({ r = rid, p = r.res.p, g = r.g, o = r.res.o, d = r.res.d, pl = r.p }))
end
local function accepted(r)
  local tot, wait = 0, false
  for _, b in ipairs(r.bets) do
    if b.st == "ok" then tot = tot + b.a elseif b.st == "w" then wait = true end
  end
  return cents(tot), wait
end
-- money on its way: bets the house hasn't confirmed + bets in play + payouts not received yet
local function inPlay()
  local L = ledger()
  local n, out = 0, 0
  for _, r in pairs(L) do
    for _, b in ipairs(r.bets) do n = n + b.a end
    if r.res then out = out + r.res.p end
  end
  return n, out
end

local function placeBet(rid, game, amt, kind, maxPay)   -- maxPay: most it could win (roulette)
  local L, pf = ledger()
  amt = cents(amt or 0)
  if amt <= 0 then return nil, "Choose a bet first (click the chips)." end
  if not online() then return nil, "The house server is offline - bets can't be placed right now." end
  local rl = R()
  if kind == "main" then
    if not rl.open then return nil, "The casino is closed by the house." end
    if amt < rl.min - 1e-9 or amt > rl.max + 1e-9 then
      return nil, "Table limits are " .. dollars(rl.min) .. " to " .. dollars(rl.max) .. "."
    end
  end
  if amt > pf.cash + 1e-6 then return nil, "Not enough in your savings account: you have " .. money(pf.cash) .. "." end
  local r = L[rid]
  if not r then r = { g = game, p = PLAYER_NAME, n = 0, bets = {} }; L[rid] = r end
  r.n = r.n + 1
  local b = { s = r.n, a = amt, k = kind, st = "w", x = maxPay }
  r.bets[#r.bets + 1] = b
  ST.bankTx(-amt, "CASINO", gname(game) .. (kind == "main" and " bet" or (" " .. kind)))
  pf.deposits = pf.deposits - amt
  ST.saveAcct()
  sendBet(rid, r, b)
  M.askTill, M.lastRetry = computer.uptime() + 15, computer.uptime()
  return b.s
end

-- bet status: "w", "ok" or nil (refused / unknown)
local function betState(rid, seq)
  local r = ledger()[rid]
  if not r then return nil end
  for _, b in ipairs(r.bets) do if b.s == seq then return b.st end end
end

local function betAnswer(rid, seq, ok, why)
  local L, pf = ledger()
  local r = L[rid]
  if not r then return end
  for i, b in ipairs(r.bets) do
    if b.s == seq then
      if b.st ~= "w" then return end              -- repeat answer: already handled
      if ok then
        b.st = "ok"
      else
        table.remove(r.bets, i)
        ST.bankTx(b.a, "CASINO", "Bet returned by the house")   -- refused: straight back
        pf.deposits = pf.deposits + b.a
        if #r.bets == 0 and not r.res then L[rid] = nil end
      end
      ST.saveAcct()
      if onBet then onBet(rid, seq, ok, why, b) end
      return
    end
  end
end

-- the round is over: record what the house owes and send it. payout "void" = all bets back
local function settle(rid, payout, outcome, detail)
  local L = ledger()
  local r = L[rid]
  if not r or r.res then return false end
  local tot, wait = accepted(r)
  if wait then r.void = r.void or outcome; ST.saveAcct(); return false end
  if tot <= 0 then L[rid] = nil; ST.saveAcct(); return false end
  if payout == "void" then payout = tot end
  r.res = { p = cents(max(0, payout)), o = tostring(outcome or ""):sub(1, 60), d = tostring(detail or ""):sub(1, 80), st = "w", tot = tot }
  r.void = nil
  ST.saveAcct()
  sendRes(rid, r)
  return true
end

local function paid(rid, amt)
  local L, pf = ledger()
  local r = L[rid]
  if not r or not r.res or r.res.st ~= "w" then return end   -- unknown or already paid
  amt = cents(tonumber(amt) or 0)
  if amt > 0 then
    ST.bankTx(amt, "CASINO", gname(r.g) .. " " .. tostring(r.res.o):lower():gsub("^%l", string.upper))
  end
  pf.deposits = pf.deposits + amt
  ST.tax("c", amt - (r.res.tot or 0))
  L[rid] = nil
  ST.logTrade(string.format("CASINO %s %s: bet %s, paid %s", gname(r.g),
    r.res.o, money(r.res.tot), money(amt)))
  ST.saveAcct()
  table.insert(M.hist, 1, { t = now(), g = r.g, bet = r.res.tot, pay = amt, o = r.res.o })
  while #M.hist > 14 do table.remove(M.hist) end
  if onPaid then onPaid(rid, amt, r) end
end

-- re-send everything unanswered; finish rounds that were cut short
local function retry()
  if not HS.addr then return end
  local L = ledger()
  for rid, r in pairs(L) do
    local wait = false
    for _, b in ipairs(r.bets) do
      if b.st == "w" then sendBet(rid, r, b); wait = true end
    end
    if r.res and r.res.st == "w" then sendRes(rid, r)
    elseif r.void and not wait and not r.res then settle(rid, "void", "VOID - " .. tostring(r.void), "") end
  end
  if PW then PW.retry() end
end

local function onHouse(from, kind, a, b, c)
  if CONFIG.HOUSE_ADDR and from:sub(1, #CONFIG.HOUSE_ADDR) ~= CONFIG.HOUSE_ADDR then return end
  if kind == "RULES" then
    local ok, t = pcall(serialization.unserialize, a)
    if ok and type(t) == "table" then
      local was = online()
      HS.addr, HS.heard, HS.rules, HS.wallet = from, computer.uptime(), fixRules(t), tonumber(t.wallet)
      if not was then retry(); redraw() end
    end
  elseif HS.addr and from ~= HS.addr then
    return
  elseif kind == "BETOK" then betAnswer(a, tonumber(b), true)
  elseif kind == "BETNO" then betAnswer(a, tonumber(b), false, c)
  elseif kind == "PAID" then paid(a, b); redraw()
  elseif kind == "PRIZEOK" or kind == "GRANTS" then PW.onHouse(kind, a)
  end
end

---------------------------------------------------------------- save / load
local function casPath()
  local safe = tostring(PLAYER_NAME):gsub("[^%w%-_]", "_")
  return (CONFIG.CASINO_FILE or "/home/lymanos_casino_%s.dat"):gsub("%%s", safe)
end
local function saveCas()
  local hostT = S
  writeFile(casPath(), serialization.serialize({ S = hostT, me = me, rd = RD, hist = M.hist, crashes = M.crashes,
    bet = M.bet, rbet = M.rbet, auto = M.auto, rl = RLT and RLT.state(), pw = PW and PW.state(), hr = HRC and HRC.state(), sb = SBK and SBK.state() }))
end

---------------------------------------------------------------- blackjack engine
local SUIT = { S = "♠", H = "♥", D = "♦", C = "♣" }
local RANKS = "A23456789TJQK"
local function rankOf(c) local r = c:sub(1, 1); return r == "T" and "10" or r end
local function cval(c)
  local r = c:sub(1, 1)
  if r == "A" then return 11 end
  if r == "T" or r == "J" or r == "Q" or r == "K" then return 10 end
  return tonumber(r) or 0
end
local function total(cards)
  local t, aces = 0, 0
  for _, c in ipairs(cards) do
    if c ~= "??" then
      local v = cval(c)
      t = t + v
      if v == 11 then aces = aces + 1 end
    end
  end
  while t > 21 and aces > 0 do t, aces = t - 10, aces - 1 end
  return t, aces > 0
end
local function isBJ(h) return #h.c == 2 and not h.split and (total(h.c)) == 21 end
local function newShoe(decks)
  local t = {}
  for _ = 1, decks do
    for s = 1, 4 do for r = 1, 13 do t[#t + 1] = RANKS:sub(r, r) .. ("SHDC"):sub(s, s) end end
  end
  for i = #t, 2, -1 do local j = math.random(1, i); t[i], t[j] = t[j], t[i] end
  return table.concat(t)
end
local function draw(T)
  if T.pos > #T.shoe then T.shoe, T.pos = newShoe(T.rules.decks), 1 end
  local c = T.shoe:sub(T.pos, T.pos + 1)
  T.pos = T.pos + 2
  return c
end
-- result + money back for one hand (bet included)
local function handPay(h, d, rules)
  local t, dt = total(h.c), total(d.c)
  local dbj = #d.c == 2 and dt == 21
  if t > 21 then return "BUST", 0 end
  if isBJ(h) and not dbj then return "BLACKJACK", cents(h.bet * (1 + rules.pays)) end
  if dbj then return isBJ(h) and "PUSH" or "LOSE", isBJ(h) and h.bet or 0 end
  if dt > 21 or t > dt then return "WIN", h.bet * 2 end
  if t == dt then return "PUSH", h.bet end
  return "LOSE", 0
end
local function canDouble(T, h)
  if not h or #h.c ~= 2 or h.done or h.dbl or h.aces then return false end
  if h.split and not T.rules.das then return false end
  local t = total(h.c)
  if T.rules.dbl == "9-11" then return t >= 9 and t <= 11 end
  if T.rules.dbl == "10-11" then return t == 10 or t == 11 end
  return true
end
local function canSplit(T, s, h)
  if not h or #h.c ~= 2 or h.done or h.dbl then return false end
  if cval(h.c[1]) ~= cval(h.c[2]) or #s.hands >= T.rules.hands then return false end
  if h.aces and not T.rules.rsa then return false end
  return true
end
local function snapRules()
  local b = R().bj
  return { decks = b.decks, pays = b.pays, h17 = b.h17, dbl = b.dbl, das = b.das, hands = b.hands, rsa = b.rsa, pen = b.pen }
end
local function newTable()
  local rl = snapRules()
  return { id = nil, phase = "bet", rules = rl, shoe = newShoe(rl.decks), pos = 1, round = 1, q = {}, at = 0,
           seats = { { name = PLAYER_NAME, hands = {}, ready = false, bet = 0 } }, dealer = { c = {}, hole = false } }
end
local function resetRound(T)
  local rl = snapRules()
  if rl.decks ~= T.rules.decks or T.pos > #T.shoe * T.rules.pen then
    T.shoe, T.pos, T.msg = newShoe(rl.decks), 1, "New shoe shuffled."
  else T.msg = nil end
  T.rules = rl
  T.phase, T.dealer, T.turn, T.q, T.waitSince = "bet", { c = {}, hole = false }, nil, {}, nil
  for _, s in ipairs(T.seats) do s.hands, s.ready, s.bet = {}, false, 0 end
  T.seats[1].name = PLAYER_NAME
  T.round = (T.round or 0) + 1
end
local function push(T, st) T.q[#T.q + 1] = st end
local function allHands(T, fn)
  for si, s in ipairs(T.seats) do for hi, h in ipairs(s.hands) do fn(si, hi, s, h) end end
end
local function startDeal(T)
  T.phase, T.q, T.msg = "deal", {}, nil
  local list = {}
  for i, s in ipairs(T.seats) do
    if s.ready then s.hands = { { c = {}, bet = s.bet } }; list[#list + 1] = i else s.hands = {} end
  end
  for _, i in ipairs(list) do push(T, { "c", i, 1 }) end
  push(T, { "d" })
  for _, i in ipairs(list) do push(T, { "c", i, 1 }) end
  push(T, { "h" })
  push(T, { "peek" })
  T.at = 0
end
local function exec(T, st)
  local k = st[1]
  if k == "c" then
    local s = T.seats[st[2]]
    local h = s and s.hands[st[3]]
    if h then
      local card = draw(T)
      h.c[#h.c + 1] = card
      if T.phase == "play" then
        local t = total(h.c)
        if t > 21 then h.done = true
        elseif t == 21 then h.done = true
        elseif h.dbl and #h.c >= 3 then h.done = true
        elseif h.aces and #h.c >= 2 and not (cval(card) == 11 and T.rules.rsa and #s.hands < T.rules.hands) then h.done = true end
      end
    end
  elseif k == "d" then
    T.dealer.c[#T.dealer.c + 1] = draw(T)
  elseif k == "h" then
    T.dealer.c[#T.dealer.c + 1] = draw(T)
    T.dealer.hole = true
  elseif k == "peek" then
    if total(T.dealer.c) == 21 then        -- dealer blackjack (only possible with an A or 10 showing)
      T.dealer.hole = false
      allHands(T, function(_, _, _, h) h.done = true end)
      T.msg = "Dealer has Blackjack."
      push(T, { "fin" })
    else
      allHands(T, function(_, _, _, h) if isBJ(h) then h.done = true end end)
      T.phase = "play"
      push(T, { "next" })
    end
  elseif k == "next" then
    T.turn = nil
    for si, s in ipairs(T.seats) do
      for hi, h in ipairs(s.hands) do
        if not h.done then
          if #h.c < 2 then push(T, { "c", si, hi }); push(T, { "next" }); return end
          T.turn, T.turnAt = { si, hi }, computer.uptime()
          return
        end
      end
    end
    push(T, { "rev" })
  elseif k == "rev" then
    T.dealer.hole, T.phase = false, "dealer"
    local need = false
    allHands(T, function(_, _, _, h) if total(h.c) <= 21 and not isBJ(h) then need = true end end)
    push(T, need and { "dl" } or { "fin" })
  elseif k == "dl" then
    local t, soft = total(T.dealer.c)
    if t < 17 or (t == 17 and soft and T.rules.h17) then
      T.dealer.c[#T.dealer.c + 1] = draw(T)
      push(T, { "dl" })
    else push(T, { "fin" }) end
  elseif k == "fin" then
    T.phase, T.turn = "done", nil
    allHands(T, function(_, _, _, h) h.r, h.pay = handPay(h, T.dealer, T.rules) end)
  end
end
local DELAY = { c = 0.45, d = 0.45, h = 0.45, dl = 0.7, rev = 0.6, peek = 0.15, next = 0.05, fin = 0.05 }

-- a player action on the table this computer runs. false = not allowed now
local function act(T, si, hi, a)
  if T.phase ~= "play" or not T.turn or T.turn[1] ~= si or T.turn[2] ~= hi or #T.q > 0 then return false end
  local s = T.seats[si]
  local h = s and s.hands[hi]
  if not h then return false end
  if a == "hit" then
    push(T, { "c", si, hi })
  elseif a == "stand" then
    h.done = true
  elseif a == "double" then
    if not canDouble(T, h) then return false end
    h.bet, h.dbl = h.bet * 2, true
    push(T, { "c", si, hi })
  elseif a == "split" then
    if not canSplit(T, s, h) then return false end
    local c2 = table.remove(h.c, 2)
    h.split, h.aces = true, cval(h.c[1]) == 11
    table.insert(s.hands, hi + 1, { c = { c2 }, bet = h.bet, split = true, aces = cval(c2) == 11 })
    push(T, { "c", si, hi })
    push(T, { "c", si, hi + 1 })
  else return false end
  T.turn = nil
  push(T, { "next" })
  T.at = 0
  return true
end

-- what one seat gets back: payout, money on its hands, short outcome, cards
local function seatResult(T, si)
  local s = T.seats[si]
  local pay, bets, words, cards = 0, 0, {}, {}
  for _, h in ipairs(s.hands) do
    local r, p = handPay(h, T.dealer, T.rules)
    pay, bets = pay + p, bets + h.bet
    words[#words + 1] = r .. (h.dbl and "(x2)" or "")
    local cs = {}
    for _, c in ipairs(h.c) do cs[#cs + 1] = rankOf(c) end
    cards[#cards + 1] = table.concat(cs, " ") .. "=" .. total(h.c)
  end
  local dc = {}
  for _, c in ipairs(T.dealer.c) do dc[#dc + 1] = rankOf(c) end
  return cents(pay), cents(bets), table.concat(words, ","),
         "You " .. table.concat(cards, " / ") .. "  Dealer " .. table.concat(dc, " ") .. "=" .. total(T.dealer.c)
end

-- the hand is over for me: pay what the table says (checked against what the house accepted)
local function settleMine(T, si)
  if not me.rid or me.settled then return end
  local r = ledger()[me.rid]
  me.settled = true
  if not r then saveCas(); return end
  local pay, bets, o, d = seatResult(T, si)
  local acc = accepted(r)
  if bets > acc + 0.005 then pay, o = "void", "VOID (bet mismatch)"
  elseif acc > bets + 0.005 then pay = pay + (acc - bets) end   -- a bet the table never used: back to you
  settle(me.rid, pay, o, d)
  if pay ~= "void" then
    local net = pay - acc
    M.msg = (net > 0 and ("You win " .. money(net) .. "!")) or (net < 0 and ("You lose " .. money(-net) .. ".")) or "Push - your bet comes back."
  end
  saveCas()
end

---------------------------------------------------------------- table network (port CASINO_PORT, "BJ")
local function tsend(to, kind, a, b, c) pcall(wlan.send, to, CONFIG.CASINO_PORT, "BJ", kind, a, b, c) end
local function tableView(T)
  local v = { id = T.id, phase = T.phase, rules = T.rules, turn = T.turn, msg = T.msg, round = T.round, seats = {},
              dealer = { hole = T.dealer.hole, c = {} } }
  for i, c in ipairs(T.dealer.c) do v.dealer.c[i] = (T.dealer.hole and i == 2) and "??" or c end
  for i, s in ipairs(T.seats) do
    v.seats[i] = { name = s.name, ready = s.ready, bet = s.bet, hands = s.hands }
  end
  return v
end
local function sendState()
  local g = S and S.seats[2]
  if g and g.addr then tsend(g.addr, "STATE", S.id, serialization.serialize(tableView(S))) end
end

-- after every change to the table this computer runs
local function changed()
  if S.phase == "done" and not me.guest then settleMine(S, 1) end
  saveCas()
  sendState()
  redraw()
end

local function maybeDeal(force)
  if S.phase ~= "bet" then return end
  local any, all = false, true
  for _, s in ipairs(S.seats) do if s.ready then any = true else all = false end end
  if any and (all or force) then startDeal(S); S.waitSince = nil
  elseif any then S.waitSince = S.waitSince or computer.uptime() end   -- deals by itself after 45 s
end

local function removeGuest(why)
  local g = S.seats[2]
  if not g then return end
  if S.phase == "bet" or S.phase == "done" or #g.hands == 0 then
    table.remove(S.seats, 2)
    if S.phase == "bet" then maybeDeal() end
  else
    for _, h in ipairs(g.hands) do h.done = true end   -- their hands stand; removed after the round
    g.gone = true
    if S.turn and S.turn[1] == 2 then S.turn = nil; push(S, { "next" }) end
  end
  M.msg = (g.name or "Your friend") .. " " .. (why or "left the table") .. "."
end

-- guest: the host said no to my bet (round already running) -> money back
local function onRdyNo(from, a)
  if GV and GV.id == a and from == GV.host and me.rid and not me.settled then
    me.settled = true
    settle(me.rid, "void", "VOID (not dealt in)", "")
    saveCas()
    sayDraw("The round had already started - your bet goes back to you.")
  end
end

local function onTable(from, dist, kind, a, b, c)
  local up = computer.uptime()
  if kind == "HELLO" then
    M.players[from] = { name = tostring(a or "?"), dist = dist or 0, at = up }
    tsend(from, "HERE", PLAYER_NAME)
    if visible() and M.mode == "multi" then drawWindow() end
  elseif kind == "HERE" then
    M.players[from] = { name = tostring(a or "?"), dist = dist or 0, at = up }
    if visible() then drawWindow() end
  elseif kind == "INVITE" then
    local busy = GV or (me.rid and not me.settled) or (S.seats[2] ~= nil) or S.phase ~= "bet" and S.phase ~= "done"
    if busy then tsend(from, "NOPE", a, "busy"); return end
    local name = tostring(b or "?")
    showOrQueue(function()
      dialog("Blackjack Invite", { name .. " (" .. floor((dist or 0) + 0.5) .. " blocks away) invites you to their",
        "blackjack table. You play against the same dealer; your money", "stays in your own account. Join?" }, {
        { "Join", function()
            if GV or (me.rid and not me.settled) then tsend(from, "NOPE", a, "busy"); return end
            GV = { id = a, host = from, hostName = name, view = nil, heard = computer.uptime() }
            M.mode, M.tab, M.open = "guest", "bj", true
            activeApp = "casino"
            tsend(from, "JOIN", a, PLAYER_NAME)
            M.msg = "Joined " .. name .. "'s table."
          end },
        { "No thanks", function() tsend(from, "NOPE", a, "declined") end },
      })
    end)
  elseif kind == "JOIN" then
    local inv = M.inv
    if inv and inv.id == a and inv.addr == from and not S.seats[2] then
      S.id = a
      S.seats[2] = { name = tostring(b or inv.name), addr = from, hands = {}, ready = false, bet = 0, heard = up }
      M.inv, M.mode = nil, "multi"
      M.msg = S.seats[2].name .. " joined your table."
      changed()
    end
  elseif kind == "NOPE" then
    if M.inv and M.inv.id == a then
      sayDraw((M.inv.name or "They") .. (b == "busy" and " is busy right now." or " declined."))
      M.inv = nil
    end
  elseif kind == "STATE" then
    if GV and GV.id == a and from == GV.host then
      local ok, v = pcall(serialization.unserialize, b)
      if ok and type(v) == "table" then
        GV.view, GV.heard, M.sent = v, up, false
        if v.phase == "done" and me.guest and me.rid and not me.settled and (v.round or 0) >= (me.minRound or 0) then settleMine(v, 2) end
        saveCas()
        redraw()
      end
    end
  elseif kind == "RDYNO" then
    onRdyNo(from, a)
  elseif kind == "LEAVE" then
    if GV and GV.id == a and from == GV.host then
      if me.rid and not me.settled then
        me.settled = true
        settle(me.rid, "void", "VOID (host closed the table)", "")
      end
      GV, M.mode = nil, "solo"
      sayDraw("The host closed the table.")
    elseif S.seats[2] and S.seats[2].addr == from then
      removeGuest("left the table"); changed()
    end
  else
    -- guest -> host messages
    local g = S.seats[2]
    if not g or g.addr ~= from or a ~= S.id then return end
    g.heard = up
    if kind == "READY" then
      if g.ready then return end
      if S.phase == "done" then resetRound(S) end
      local amt = tonumber(b) or 0
      if S.phase ~= "bet" or amt <= 0 then tsend(from, "RDYNO", S.id); return end
      g.ready, g.bet = true, amt
      maybeDeal()
      changed()
    elseif kind == "ACT" then
      if act(S, 2, tonumber(b) or 0, c) then changed() else sendState() end
    end
  end
end

---------------------------------------------------------------- blackjack actions (buttons)
local function myView()        -- the table I'm looking at, and my seat in it
  if GV then return GV.view, 2 end
  return S, 1
end
local function inRound() return me.rid ~= nil and not me.settled end

local function deal()
  local T = myView()
  if inRound() then return sayDraw("Finish this hand first.") end
  if not R().bj.on then return sayDraw("Blackjack is closed by the house right now.") end
  if not GV then
    if S.phase == "done" then resetRound(S) end
    if S.phase ~= "bet" then return sayDraw("Wait for the current hand to finish.") end
  elseif T and T.phase ~= "bet" and T.phase ~= "done" then
    return sayDraw("Wait for the current hand to finish.")
  end
  local rid = newRid("B")
  local seq, why = placeBet(rid, "bj", M.bet, "main")
  if not seq then return sayDraw(why) end
  me = { rid = rid, settled = false, guest = GV and true or nil, waiting = { a = "main", seq = seq, amt = cents(M.bet) } }
  -- at a friend's table: a "done" state of the round before this bet must not settle it
  if GV and T then me.minRound = (T.phase == "done") and ((T.round or 0) + 1) or (T.round or 0) end
  M.msg = "Bet " .. money(M.bet) .. " sent to the house..."
  saveCas()
  redraw()
end

local function myAction(a)
  local T, si = myView()
  if not T or not T.turn or T.turn[1] ~= si or T.phase ~= "play" or M.sent or me.waiting then return end
  local hi = T.turn[2]
  local seat = T.seats[si]
  local h = seat.hands[hi]
  if a == "double" or a == "split" then
    if (a == "double" and not canDouble(T, h)) or (a == "split" and not canSplit(T, seat, h)) then return end
    local seq, why = placeBet(me.rid, "bj", h.bet, a)
    if not seq then return sayDraw(why) end
    me.waiting = { a = a, seq = seq, hand = hi }
    M.msg = (a == "double" and "Doubling" or "Splitting") .. " - extra " .. money(h.bet) .. " sent to the house..."
    saveCas()
    return redraw()
  end
  if GV then
    tsend(GV.host, "ACT", GV.id, hi, a)
    M.sent = true
    redraw()
  elseif act(S, 1, hi, a) then changed() end
end

local function dealNow()
  if GV or S.phase ~= "bet" then return end
  maybeDeal(true)
  changed()
end

local function bjBet(rid, seq, ok, why)
  if me.rid ~= rid or not me.waiting or me.waiting.seq ~= seq then return end
  local w = me.waiting
  me.waiting = nil
  if not ok then
    if w.a == "main" then me = { settled = true } end
    M.msg = "The house refused the bet: " .. tostring(why or "no reason given")
    saveCas()
    return redraw()
  end
  if w.a == "main" then
    M.msg = "Bet accepted - good luck!"
    if GV then tsend(GV.host, "READY", GV.id, w.amt); M.sent = true
    else
      local s = S.seats[1]
      s.ready, s.bet = true, w.amt
      maybeDeal()
    end
  else
    if GV then tsend(GV.host, "ACT", GV.id, w.hand, w.a); M.sent = true
    elseif not act(S, 1, w.hand, w.a) then
      settle(me.rid, "void", "VOID", "")   -- can't happen; never keep a bet the table didn't use
    end
  end
  if GV then saveCas(); redraw() else changed() end
end

local function findPlayers()
  M.players = {}
  pcall(wlan.broadcast, CONFIG.CASINO_PORT, "BJ", "HELLO", PLAYER_NAME)
  sayDraw("Looking for players in range...")
end
local function invite(addr, p)
  if S.seats[2] or GV then return end
  local id = newRid("T")
  M.inv = { id = id, addr = addr, name = p.name }
  tsend(addr, "INVITE", id, PLAYER_NAME)
  sayDraw("Invite sent to " .. p.name .. "...")
end
local function leaveTable()
  if GV then
    if inRound() then
      local alive = computer.uptime() - (GV.heard or 0) < 60
      local v = GV.view
      local dealt = v and v.seats[2] and #v.seats[2].hands > 0 and v.phase ~= "bet"
      me.settled = true
      if alive and dealt and not me.waiting then settle(me.rid, 0, "FORFEIT (left mid-hand)", "")
      else settle(me.rid, "void", "VOID (left before the deal)", "") end
    end
    tsend(GV.host, "LEAVE", GV.id)
    GV, M.mode = nil, "solo"
    M.msg = "You left the table."
  elseif S.seats[2] then
    if S.phase ~= "bet" and S.phase ~= "done" then return sayDraw("Finish the hand before closing the table.") end
    tsend(S.seats[2].addr, "LEAVE", S.id)
    table.remove(S.seats, 2)
    M.mode = "multi"
    M.msg = "Table closed."
  end
  saveCas()
  redraw()
end
local function setMode(m)
  if GV or S.seats[2] then return sayDraw("Leave the table first.") end
  M.mode = m
  if m == "multi" then findPlayers() else M.inv = nil; redraw() end
end

---------------------------------------------------------------- let it ride
local function rideMult(t) return math.exp((RD.speed or 0.115) * max(0, t)) end
local function genCrash(edge, cap)
  local u = math.random()
  local c = floor((1 - edge) / (1 - u) * 100) / 100     -- P(reach x) = (1 - edge) / x
  if c < 1 then c = 1 end            -- 1.00x = instant bust (edge + ~1% of rounds)
  return min(c, cap)
end
local function rideBusy() return RD.phase == "betting" or RD.phase == "count" or RD.phase == "fly" end
local function launch()
  if rideBusy() then return end
  if not R().ride.on then return sayDraw("Let it Ride is closed by the house right now.") end
  local rid = newRid("R")
  local seq, why = placeBet(rid, "ride", M.rbet, "main")
  if not seq then return sayDraw(why) end
  RD = { phase = "betting", rid = rid, seq = seq, bet = cents(M.rbet), auto = (M.auto or 0) > 0 and M.auto or nil }
  M.msg = "Bet " .. money(RD.bet) .. " sent to the house..."
  saveCas()
  redraw()
end
local function rideBet(rid, seq, ok, why)
  if RD.rid ~= rid or RD.phase ~= "betting" then return end
  if not ok then
    RD = { phase = "idle" }
    M.msg = "The house refused the bet: " .. tostring(why or "no reason given")
    saveCas()
    return redraw()
  end
  local rr = R().ride
  RD.edge, RD.cap, RD.speed = rr.edge, rr.cap, rr.speed
  RD.crash = genCrash(rr.edge, rr.cap)
  RD.phase, RD.t0, RD.real0 = "count", computer.uptime() + 3, now() + 3
  M.msg = "Bet accepted - launching!"
  saveCas()
  redraw()
end
local function rideEnd()
  table.insert(M.crashes, 1, RD.crash)
  while #M.crashes > 24 do table.remove(M.crashes) end
end
local function cashOut(target)
  if RD.phase ~= "fly" or RD.out then return end
  local m = target or floor(rideMult(computer.uptime() - RD.t0) * 100) / 100
  if m > RD.crash or (not target and m >= RD.crash) then return end   -- too late
  RD.out, RD.win = m, cents(RD.bet * m)
  settle(RD.rid, RD.win, string.format("CASHED OUT %.2fx", m), string.format("crashed at %.2fx", RD.crash))
  M.msg = string.format("Cashed out at %.2fx: %s (%s)", m, money(RD.win), signed(RD.win - RD.bet))
  saveCas()
end
local function crashNow()
  RD.phase = "crashed"
  if not RD.out then
    settle(RD.rid, 0, string.format("CRASHED %.2fx", RD.crash), "no cash out")
    M.msg = string.format("Crashed at %.2fx - the house keeps %s.", RD.crash, money(RD.bet))
  end
  rideEnd()
  saveCas()
  redraw()
end
local function rideButton()
  if RD.phase == "fly" then if not RD.out then cashOut(); redraw() end
  elseif not rideBusy() then launch() end
end

---------------------------------------------------------------- big digits (5x7, for the multiplier)
local FONT = {
  ["0"] = "01110100011001110101110011000101110", ["1"] = "00100011000010000100001000010001110",
  ["2"] = "01110100010000100010001000100011111", ["3"] = "11110000010000101110000010000111110",
  ["4"] = "00010001100101010010111110001000010", ["5"] = "11111100001111000001000011000101110",
  ["6"] = "00110010001000011110100011000101110", ["7"] = "11111000010001000100010000100001000",
  ["8"] = "01110100011000101110100011000101110", ["9"] = "01110100011000101111000010001001100",
  ["x"] = "00000000001000101010001000101010001", ["."] = "00000000001111",
  ["$"] = "00100011111010001110001011111000100", ["-"] = "00000000000000011111000000000000000",
  -- letters (horse racing signs)
  ["A"] = "01110100011000111111100011000110001", ["B"] = "11110100011000111110100011000111110",
  ["C"] = "01110100011000010000100001000101110", ["D"] = "11110100011000110001100011000111110",
  ["E"] = "11111100001000011110100001000011111", ["F"] = "11111100001000011110100001000010000",
  ["G"] = "01110100011000010111100011000101111", ["H"] = "10001100011000111111100011000110001",
  ["I"] = "01110001000010000100001000010001110", ["J"] = "00111000100001000010000101001001100",
  ["K"] = "10001100101010011000101001001010001", ["L"] = "10000100001000010000100001000011111",
  ["M"] = "10001110111010110101100011000110001", ["N"] = "10001100011100110101100111000110001",
  ["O"] = "01110100011000110001100011000101110", ["P"] = "11110100011000111110100001000010000",
  ["Q"] = "01110100011000110001101011001001101", ["R"] = "11110100011000111110101001001010001",
  ["S"] = "01111100001000001110000010000111110", ["T"] = "11111001000010000100001000010000100",
  ["U"] = "10001100011000110001100011000101110", ["V"] = "10001100011000110001100010101000100",
  ["W"] = "10001100011000110101101011010101010", ["X"] = "10001100010101000100010101000110001",
  ["Y"] = "10001100010101000100001000010000100", ["Z"] = "11111000010001000100010001000011111",
  [":"] = "0110110", ["/"] = "00001000100001000100010000100010000",
}
local function glyphW(ch) local g = FONT[ch]; return g and floor(#g / 7) or 3 end
local function bigWidth(s, sx)
  local w = 0
  for i = 1, #s do w = w + (glyphW(s:sub(i, i)) + 1) * sx end
  return w - sx
end
local function bigDraw(cv, s, x0, y0, sx, sy, col)
  local x = x0
  for i = 1, #s do
    local ch = s:sub(i, i)
    local g, gw = FONT[ch], glyphW(ch)
    if g then
      for r = 0, 6 do
        for c = 1, gw do
          if g:sub(r * gw + c, r * gw + c) == "1" then
            for yy = 0, sy - 1 do for xx = 0, sx - 1 do cset(cv, x + (c - 1) * sx + xx, y0 + r * sy + yy, col) end end
          end
        end
      end
    end
    x = x + (gw + 1) * sx
  end
end

---------------------------------------------------------------- drawing kit
local CHIPS = { { 1, 0xE6E6E6, C.dark, "1" }, { 5, 0xD8323B, C.text, "5" }, { 25, 0x2E9E5B, C.text, "25" },
                { 100, 0x2B2B2B, C.text, "100" }, { 500, 0x7B3FB5, C.text, "500" }, { 1000, 0xD9A520, C.dark, "1K" } }
local AUTO = { 0, 1.1, 1.25, 1.5, 2, 3, 5, 10, 25, 50, 100 }
local MX, MW = X0 + 46, 56               -- middle block of the bottom bar
local RX = X0 + 104                       -- right block
local RW = X1 - RX + 1

local function chipColor(v)
  local col = CHIPS[1][2]
  for _, ch in ipairs(CHIPS) do if v >= ch[1] then col = ch[2] end end
  return col
end
local function centerText(cx, y, s, f, b) text(cx - floor(unicode.len(s) / 2), y, s, f, b) end
local function bigBtn(x, y, w, label, col, fn, dis)
  local b = dis and C.off or col
  fill(x, y, w, 3, b)
  text(x, y, string.rep("▀", w), lerp(b, 0xFFFFFF, dis and 0.04 or 0.25), b)
  textW(x, y + 1, w, label, dis and C.offT or ((col == C.gold or col == C.green) and C.dark or C.text), b, "center")
  text(x, y + 2, string.rep("▄", w), lerp(b, 0x000000, 0.35), b)
  if fn and not dis then region(M.reg, x, y, w, 3, fn) end
end
local function smallBtn(x, y, s, fn, dis)
  text(x, y, s, dis and C.offT or C.text, dis and C.off or C.line)
  if fn and not dis then region(M.reg, x, y, unicode.len(s), 1, fn) end
  return x + unicode.len(s) + 1
end
local function kvRow(x, y, w, k, v, col, b)
  b = b or C.bar
  textW(x, y, w, k, C.dim, b)
  textW(x + 14, y, w - 14, v, col or C.text, b, "right")
end
local function payText(p)
  for _, it in ipairs({ { 1.5, "3 TO 2" }, { 1.2, "6 TO 5" }, { 2, "2 TO 1" }, { 1, "1 TO 1" } }) do
    if math.abs(p - it[1]) < 1e-6 then return it[2] end
  end
  return string.format("%.2f TO 1", p)
end
local function spaced(s) return (s:gsub(".", "%0 "):sub(1, -2)) end
local function betVal() if M.tab == "hr" then return HRC.amt() elseif M.tab == "sb" then return SBK.amt() end return M.tab == "bj" and M.bet or M.rbet end
local function setBet(v)
  v = max(0, floor(v * 100 + 0.5) / 100)
  if M.tab == "hr" then HRC.setAmt(v) elseif M.tab == "sb" then SBK.setAmt(v) elseif M.tab == "bj" then M.bet = v else M.rbet = v end
  saveCas()
end

---------------------------------------------------------------- header + status
local function drawHeader(reg)
  fill(X0, HY, CW, 1, C.bar)
  text(X0 + 1, HY, "♠", C.text, C.bar); text(X0 + 2, HY, "♥", C.red, C.bar)
  text(X0 + 3, HY, "♣", C.text, C.bar); text(X0 + 4, HY, "♦", C.red, C.bar)
  text(X0 + 6, HY, "LYMANOS", C.gold, C.bar)
  local x = X0 + 14
  for _, t in ipairs({ { "bj", " ♠ BLACKJACK " }, { "ride", " ▲ LET IT RIDE " }, { "rl", " ◎ ROULETTE " }, { "hr", " ♞ HORSE RACING " }, { "pw", " ★ PRIZE WHEEL " }, { "sb", " ◉ SPORTSBOOK " } }) do
    local on = M.tab == t[1]
    text(x, HY, t[2], on and C.dark or C.dim, on and C.gold or C.bar2)
    if reg then region(M.reg, x, HY, unicode.len(t[2]), 1, function() M.tab, M.focus = t[1], false; drawWindow() end) end
    x = x + unicode.len(t[2])
  end
  local bal = " " .. money(ST.acct().cash) .. " "
  local bx = X1 - unicode.len(bal) + 1
  text(bx, HY, bal, C.dark, C.gold)
  text(bx - 9, HY, " SAVINGS ", C.gold, C.bar2)
  local hs = online() and (R().open and "● HOUSE OPEN" or "● HOUSE CLOSED") or "○ HOUSE OFFLINE"
  textW(bx - 26, HY, 16, hs, online() and (R().open and C.green or C.orange) or C.red, C.bar, "right")
end

local function drawStatus()
  fill(WX + 1, SY, WW - 2, 1, K.face)
  textW(WX + 2, SY, 76, M.msg or "", K.black, K.face)
  text(WX + 79, SY, "│", K.sh, K.face)
  textW(WX + 80, SY, 26, "Player: " .. tostring(PLAYER_NAME), K.black, K.face)
  text(WX + 107, SY, "│", K.sh, K.face)
  local n, out = inPlay()
  textW(WX + 108, SY, 34, (n > 0 or out > 0) and ("In play " .. money(n) .. (out > 0 and (", due " .. money(out)) or ""))
    or ("Ports " .. CONFIG.CASINO_PORT .. "/" .. CONFIG.HOUSE_PORT), K.black, K.face)
end

---------------------------------------------------------------- blackjack table
local function drawCard(x, y, c, first)
  local F = C.felt
  text(x, y, first and "▗▄▄▄▄▄▖" or "▄▄▄▄▄▄▖", C.card, F)
  if c == "??" then
    for r = 1, 5 do
      text(x, y + r, " ", C.card, C.card)
      text(x + 1, y + r, (r % 2 == 1) and "▚▞▚▞▚" or "▞▚▞▚▞", C.back2, C.back)
      text(x + 6, y + r, " ", C.card, C.card)
    end
  else
    local sc = c:sub(2, 2)
    local col = (sc == "H" or sc == "D") and C.cred or C.cblk
    local rk, su = rankOf(c), SUIT[sc] or "?"
    textW(x, y + 1, 7, rk .. su, col, C.card)
    textW(x, y + 2, 7, "", col, C.card)
    textW(x, y + 3, 7, (rk == "J" or rk == "Q" or rk == "K") and (rk .. su) or su, col, C.card, "center")
    textW(x, y + 4, 7, "", col, C.card)
    textW(x, y + 5, 7, rk .. su, col, C.card, "right")
  end
  text(x, y + 6, first and "▝▀▀▀▀▀▘" or "▀▀▀▀▀▀▘", C.card, F)
end
local function totalText(cards)
  local t, soft = total(cards)
  if soft and t < 21 then return (t - 10) .. "/" .. t end
  return tostring(t)
end
local function handW(h, step) return 7 + step * max(0, #h.c - 1) end
local function seatW(s, step)
  local w = 0
  for i, h in ipairs(s.hands) do w = w + handW(h, step) + (i > 1 and 4 or 0) end
  return w
end

local function drawSeat(T, si, ax, aw, step, mine)
  local s = T.seats[si]
  if #T.seats > 1 then
    textW(ax, FT + 14, aw, ((mine and "YOU · " or "") .. tostring(s.name or "?")):upper(), mine and C.gold or C.text, C.felt, "center")
  end
  if #s.hands == 0 then
    local t = s.ready and ("BET " .. dollars(s.bet) .. " · READY") or (T.phase == "bet" and "NO BET YET" or "SITTING OUT")
    local cx = ax + floor(aw / 2)
    for r = 0, 6 do text(cx - 4, FT + 16 + r, (r == 0 or r == 6) and "┄┄┄┄┄┄┄┄┄" or "┆       ┆", lerp(C.felt, C.text, 0.25), C.felt) end
    centerText(cx, FT + 19, s.ready and dollars(s.bet) or "BET", s.ready and C.gold or lerp(C.felt, C.text, 0.35), C.felt)
    centerText(cx, FT + 24, t, s.ready and C.green or lerp(C.felt, C.text, 0.5), C.felt)
    return
  end
  local x = ax + floor((aw - seatW(s, step)) / 2)
  for hi, h in ipairs(s.hands) do
    local hw = handW(h, step)
    local cx = x + floor(hw / 2)
    local active = T.phase == "play" and T.turn and T.turn[1] == si and T.turn[2] == hi
    local hdr = " " .. dollars(h.bet) .. (h.dbl and " x2" or "") .. "   " .. totalText(h.c)
    local hx = cx - floor((unicode.len(hdr) + 1) / 2)
    text(hx, FT + 15, "●", chipColor(h.bet), C.felt)
    text(hx + 1, FT + 15, hdr, active and C.gold or C.text, C.felt)
    for i, c in ipairs(h.c) do drawCard(x + (i - 1) * step, FT + 16, c, i == 1) end
    local t = total(h.c)
    local pill, pc
    if T.phase == "done" then
      local r, p = handPay(h, T.dealer, T.rules)
      local net = p - h.bet
      pill = " " .. r .. (math.abs(net) > 0.004 and (" " .. signed(net)) or "") .. " "
      pc = (r == "WIN" and C.green) or (r == "BLACKJACK" and C.gold) or (r == "PUSH" and C.dim) or C.red
    elseif t > 21 then pill, pc = " BUST ", C.red
    elseif isBJ(h) then pill, pc = " BLACKJACK! ", C.gold
    elseif h.done and T.phase == "play" then pill, pc = " STAND " .. t .. " ", C.line end
    if pill then centerText(cx, FT + 23, pill, pc == C.line and C.text or C.dark, pc) end
    if active then
      centerText(cx, FT + 24, mine and "▲ YOUR TURN ▲" or ("▲ " .. tostring(s.name):upper() .. " ▲"), C.gold, C.felt)
    end
    x = x + hw + 4
  end
end

local function lobby(by)
  local bx, bw, bh = X0 + 31, 80, 14
  fill(bx, by, bw, bh, C.bg)
  fill(bx, by, bw, 1, C.gold)
  text(bx, by, " ♠ PLAY WITH A FRIEND ", C.dark, C.gold)
  local y = by + 2
  local any = false
  for addr, p in pairs(M.players) do
    if y <= by + 8 then
      any = true
      textW(bx + 2, y, 50, "● " .. p.name .. "   " .. floor(p.dist + 0.5) .. " blocks away", C.text, C.bg)
      smallBtn(bx + bw - 12, y, "  INVITE  ", function() invite(addr, p) end, M.inv ~= nil)
      y = y + 2
    end
  end
  if not any then
    textW(bx + 2, y, bw - 4, "Nobody found yet. Your friend must have Lymanos open with this", C.dim, C.bg)
    textW(bx + 2, y + 1, bw - 4, "Casino version, within wireless range. Then click FIND PLAYERS.", C.dim, C.bg)
  end
  if M.inv then textW(bx + 2, by + bh - 4, bw - 4, "Invite sent to " .. M.inv.name .. " - waiting for an answer...", C.gold, C.bg) end
  textW(bx + 2, by + bh - 3, bw - 4, "Same dealer for both. Each player's money stays in their own account.", C.dim, C.bg)
  smallBtn(bx + 2, by + bh - 1, "  FIND PLAYERS  ", findPlayers)
  smallBtn(bx + 21, by + bh - 1, "  PLAY SOLO  ", function() setMode("solo") end)
end

local function feltPrompt(T, si)
  if me.waiting then return "WAITING FOR THE HOUSE TO CONFIRM YOUR BET...", C.gold end
  if not T then return "WAITING FOR THE TABLE...", C.dim end
  if T.phase == "done" and T.seats[si] and #T.seats[si].hands > 0 then
    local pay, bets = seatResult(T, si)
    local net = pay - bets
    if net > 0.004 then return "YOU WIN " .. money(net), C.green end
    if net < -0.004 then return "YOU LOSE " .. money(-net), C.red end
    return "PUSH - YOUR BET COMES BACK", C.text
  end
  if T.phase == "bet" and T.waitSince and not GV then
    return "DEALING IN " .. max(0, math.ceil(45 - (computer.uptime() - T.waitSince))) .. " S  ·  PLAYERS WITHOUT A BET SIT THIS ONE OUT", C.gold
  end
  if T.phase == "bet" and not inRound() then return "PLACE YOUR BET  ·  CLICK THE CHIPS, THEN DEAL", lerp(C.gold, C.felt, 0.2) end
  if T.msg then return tostring(T.msg):upper(), C.gold end
  return "", C.felt
end

local function drawTable()
  local T, si = myView()
  fill(X0, FT, CW, FB - FT + 1, C.felt)
  fill(X0, FB, CW, 1, C.felt2)
  text(X0, FT, string.rep("▀", CW), C.shade, C.felt)
  if not T then
    centerText(X0 + floor(CW / 2), FT + 12, "Waiting for " .. tostring(GV and GV.hostName or "the host") .. "'s table...", C.text, C.felt)
    if GV and computer.uptime() - (GV.heard or 0) > 30 then
      centerText(X0 + floor(CW / 2), FT + 14, "No signal from the host for a while - use LEAVE TABLE if they're gone.", C.orange, C.felt)
    end
    return
  end
  local rl = T.rules or snapRules()
  -- dealer
  local d = T.dealer
  local dn = #d.c
  local dw = dn > 0 and (7 + 4 * (dn - 1)) or 7
  local dx = X0 + floor((CW - dw) / 2)
  local lbl = "DEALER"
  if dn > 0 then
    local up = (d.c[1] or ""):sub(1, 1) == "A" and "an Ace" or tostring(cval(d.c[1] or "2"))
    lbl = lbl .. "  ·  " .. (d.hole and ("showing " .. up) or totalText(d.c))
  end
  textW(X0, FT + 1, CW, lbl, C.text, C.felt, "center")
  if dn == 0 then
    for r = 0, 6 do text(dx - 1, FT + 2 + r, (r == 0 or r == 6) and "┄┄┄┄┄┄┄┄┄" or "┆       ┆", lerp(C.felt, C.text, 0.2), C.felt) end
  else
    for i, c in ipairs(d.c) do drawCard(dx + (i - 1) * 4, FT + 2, (d.hole and i == 2) and "??" or c, i == 1) end
    if not d.hole and dn >= 2 then
      local t = total(d.c)
      if t > 21 then centerText(X0 + floor(CW / 2), FT + 9, " DEALER BUSTS " .. t .. " ", C.dark, C.green)
      elseif dn == 2 and t == 21 then centerText(X0 + floor(CW / 2), FT + 9, " DEALER BLACKJACK ", C.dark, C.red) end
    end
  end
  -- table print
  local line1 = spaced("BLACKJACK PAYS " .. payText(rl.pays))
  local deco = lerp(C.gold, C.felt, 0.55)
  local l1 = unicode.len(line1)
  local lx = X0 + floor((CW - l1) / 2)
  text(lx - 14, FT + 11, "━━━━━━━━━━  ", deco, C.felt)
  text(lx, FT + 11, line1, C.gold, C.felt)
  text(lx + l1, FT + 11, "  ━━━━━━━━━━", deco, C.felt)
  textW(X0, FT + 12, CW, (rl.h17 and "Dealer hits soft 17" or "Dealer must draw to 16 and stand on all 17s")
    .. "  ·  " .. (rl.dbl == "any" and "Double on any two cards" or ("Double on " .. rl.dbl))
    .. "  ·  Split to " .. rl.hands .. " hands  ·  No insurance", lerp(C.gold, C.felt, 0.35), C.felt, "center")
  -- seats
  if M.mode == "multi" and not GV and not T.seats[2] then
    drawSeat(T, 1, X0 + 1, CW - 2, 4, true)
    lobby(FT + 13)
  else
    local n = #T.seats
    local aw = n > 1 and 69 or (CW - 2)
    local step = 2
    for _, sp in ipairs({ 4, 3, 2 }) do
      local fits = true
      for _, s in ipairs(T.seats) do if seatW(s, sp) > aw then fits = false end end
      if fits then step = sp; break end
    end
    for i = 1, n do
      drawSeat(T, i, X0 + 1 + (i - 1) * 71, aw, step, i == si)
    end
    if n > 1 then for r = FT + 14, FT + 25 do text(X0 + 71, r, "┊", lerp(C.felt, C.text, 0.2), C.felt) end end
  end
  local p, pc = feltPrompt(T, si)
  textW(X0, FT + 27, CW, p, pc, C.felt, "center")
end

---------------------------------------------------------------- let it ride
local GX, GY, GW, GR = X0 + 8, FT + 1, 95, 26     -- graph canvas: x, y, width (cols), rows
local function gridVals(ymax)
  local out = {}
  for _, v in ipairs({ 1, 1.5, 2, 3, 5, 10, 20, 50, 100, 200, 500, 1000, 5000, 10000, 100000 }) do
    if v < ymax * 0.97 then out[#out + 1] = v end
  end
  while #out > 6 do table.remove(out, 2) end
  return out
end
local function multText(v) return v >= 100 and string.format("%dx", floor(v)) or string.format("%.2fx", v) end

local function drawGraph()
  local cw, ph = GW, GR * 2
  local cv = newCanvas(cw, ph, C.bg)
  local up = computer.uptime()
  local st = RD.phase
  local t, m = 0, 1
  if st == "fly" then t = max(0, up - RD.t0); m = min(rideMult(t), RD.crash)
  elseif st == "crashed" and RD.crash then m = RD.crash; t = math.log(RD.crash) / (RD.speed or 0.115) end
  local tmax = max(8, math.ceil(t * 1.2 / 4) * 4)       -- a multiple of 4: whole-second labels
  local ymax = max(2, 1 + (m - 1) * 1.35)
  local function py(v) return ph - floor((v - 1) / (ymax - 1) * (ph - 4) + 0.5) end
  local function px(tt) return 1 + floor(tt / tmax * (cw - 2) + 0.5) end
  local grid = gridVals(ymax)
  for _, v in ipairs(grid) do
    local yy = py(v)
    for xx = 1, cw, 3 do cset(cv, xx, yy, C.line) end
  end
  if st == "fly" or st == "crashed" then
    local col = (st == "crashed" and not RD.out) and C.red or (RD.out and C.green or C.gold)
    local area = lerp(col, C.bg, 0.8)
    local xe = px(t)
    local prev
    for x = 1, xe do
      local tt = (xe > 1) and ((x - 1) / (xe - 1) * t) or 0
      local yy = py(rideMult(tt))
      for y2 = yy + 1, ph do cset(cv, x, y2, area) end
      if prev and prev - yy > 1 then for y2 = yy, prev do cset(cv, x, y2, col) end end
      cset(cv, x, yy, col)
      prev = yy
    end
    if RD.out then
      local xo = px(math.log(RD.out) / (RD.speed or 0.115))
      for y2 = py(RD.out), ph, 2 do cset(cv, xo, y2, C.green) end
    end
    local hy = py(m)
    for dy = -1, 1 do for dx2 = -1, 1 do cset(cv, xe + dx2, hy + dy, st == "crashed" and C.red or 0xFFFFFF) end end
  end
  -- the big number
  local s, col
  if st == "count" then s, col = tostring(max(1, math.ceil(RD.t0 - up))), C.gold
  elseif st == "fly" then s, col = multText(floor(m * 100) / 100), RD.out and C.green or C.text
  elseif st == "crashed" then s, col = multText(RD.crash), C.red
  else s, col = "1.00x", st == "betting" and C.gold or C.line end
  local sx = #s > 6 and 2 or 3
  bigDraw(cv, s, floor((cw - bigWidth(s, sx)) / 2) + 1, 5, sx, 2, col)
  crender(cv, GX, GY)
  fill(X0, GY, 8, GR, C.bg)
  for _, v in ipairs(grid) do
    textW(X0, GY + floor((py(v) - 1) / 2), 7, v >= 10 and string.format("%dx", v) or string.format("%.1fx", v), C.dim, C.bg, "right")
  end
  local lab = {}
  for k = 0, 4 do lab[#lab + 1] = { 1 + floor(k * (cw - 1) / 4), string.format("%ds", floor(tmax * k / 4 + 0.5)) } end
  local chars = {}
  for i = 1, cw do chars[i] = " " end
  for _, it in ipairs(lab) do
    local len = #it[2]
    local lx = max(1, min(it[1] - floor(len / 2), cw - len + 1))
    for i = 1, len do chars[lx + i - 1] = it[2]:sub(i, i) end
  end
  text(GX, GY + GR, table.concat(chars), C.dim, C.bg)
  -- the line under the graph
  local info, ic = "", C.dim
  if st == "betting" then info, ic = "Sending your bet to the house...", C.gold
  elseif st == "count" then info, ic = "Launching in " .. max(1, math.ceil(RD.t0 - up)) .. "...  cash out any time after take-off", C.gold
  elseif st == "fly" and not RD.out then
    info, ic = "Bet " .. money(RD.bet) .. "  ·  worth " .. money(cents(RD.bet * floor(m * 100) / 100)) .. " now  ·  CASH OUT before it crashes!", C.text
  elseif st == "fly" then info, ic = string.format("Cashed out at %.2fx for %s - let's see where it would have crashed...", RD.out, money(RD.win)), C.green
  elseif st == "crashed" then
    if RD.out then info, ic = string.format("You cashed out at %.2fx (%s). It crashed at %.2fx.", RD.out, signed(RD.win - RD.bet), RD.crash), C.green
    else info, ic = string.format("Crashed at %.2fx%s - %s lost.", RD.crash, RD.crash <= 1 and " (instant bust)" or "", money(RD.bet)), C.red end
  else info = "Bet " .. money(M.rbet) .. ((M.auto or 0) > 0 and string.format("  ·  auto cash out at %.2fx", M.auto) or "")
    .. "  ·  press LAUNCH (or Space)" end
  textW(X0 + 1, GY + GR + 1, 101, info, ic, C.bg, "center")
end

local function drawSide()
  local x, w = RX, RW
  local rr = R().ride
  fill(x, FT, w, FB - FT + 1, C.bar)
  local function head(y, s) fill(x, y, w, 1, C.bar2); text(x, y, " " .. s .. " ", C.gold, C.bar2) end
  head(FT, "RECENT CRASHES")
  for i = 1, 24 do
    local v = M.crashes[i]
    local cx, cy = x + 1 + ((i - 1) % 3) * 12, FT + 1 + floor((i - 1) / 3)
    if v then
      local col = v < 1.5 and C.red or (v < 2 and C.orange or (v < 10 and C.green or C.gold))
      textW(cx, cy, 11, multText(v), C.dark, col, "center")
    end
  end
  if #M.crashes == 0 then textW(x + 1, FT + 2, w - 2, "No rounds yet.", C.dim, C.bar) end
  head(FT + 10, "YOUR LAST RIDES")
  local n = 0
  for _, h in ipairs(M.hist) do
    if h.g == "ride" and n < 7 then
      n = n + 1
      local net = h.pay - h.bet
      kvRow(x + 1, FT + 10 + n, w - 2, (h.o or ""):gsub("CASHED OUT ", "OUT "):sub(1, 14), signed(net), net > 0 and C.green or C.red)
    end
  end
  if n == 0 then textW(x + 1, FT + 11, w - 2, "Finished rides show up here.", C.dim, C.bar) end
  head(FT + 19, "HOUSE RULES")
  local sp = rr.speed
  kvRow(x + 1, FT + 20, w - 2, "House edge", string.format("%.1f%%  (RTP %.1f%%)", rr.edge * 100, (1 - rr.edge) * 100))
  kvRow(x + 1, FT + 21, w - 2, "Bust at 1.00x", string.format("%.1f%% of rounds", (1 - (1 - rr.edge) / 1.01) * 100))
  kvRow(x + 1, FT + 22, w - 2, "Max multiplier", multText(rr.cap))
  kvRow(x + 1, FT + 23, w - 2, "Speed", string.format("2x in %.1fs, 10x in %.0fs", math.log(2) / sp, math.log(10) / sp))
  kvRow(x + 1, FT + 24, w - 2, "Bet limits", dollars(R().min) .. " - " .. dollars(R().max))
  local tgt = (M.auto or 0) > 0 and M.auto or 2
  kvRow(x + 1, FT + 26, w - 2, string.format("Reach %.2fx", tgt), string.format("%.1f%% of rounds", min(100, (1 - rr.edge) / tgt * 100)), C.gold)
  textW(x + 1, FT + 28, w - 2, rr.on and "" or "CLOSED BY THE HOUSE", C.red, C.bar)
end

local function drawRide()
  fill(X0, FT, 104, FB - FT + 1, C.bg)
  drawGraph()
  drawSide()
end

---------------------------------------------------------------- bottom bar
local function drawBetBox()
  local x, y = X0 + 2, BT + 1
  text(x, y, "YOUR BET", C.dim, C.bar)
  if M.focus then textW(x + 10, y, 20, " $" .. M.input .. "_", C.dark, 0xFFF3C4); text(x + 32, y, "Enter", C.dim, C.bar)
  else
    textW(x + 10, y, 20, " " .. money(betVal()), C.gold, C.bar2)
    text(x + 25, y, "type ", C.offT, C.bar2)
    text(x + 32, y, "     ", C.dim, C.bar)
  end
end

local function rideLabel()
  local st = RD.phase
  if st == "fly" and not RD.out then
    local m = floor(rideMult(computer.uptime() - RD.t0) * 100) / 100
    return "CASH OUT  " .. money(cents(RD.bet * m)), C.gold, false
  elseif st == "fly" then return "CASHED OUT  " .. signed(RD.win - RD.bet), C.green, true
  elseif st == "count" then return "GET READY...", C.gold, true
  elseif st == "betting" then return "SENDING BET...", C.gold, true end
  return "LAUNCH  ·  " .. dollars(M.rbet), C.green, not online()
end
local function drawRideButton()
  local l, col, dis = rideLabel()
  bigBtn(MX, BT + 1, MW, l, col, nil, dis)
end

local function accountBlock(pf)
  local n, out = inPlay()
  kvRow(RX, BT + 1, RW - 1, "SAVINGS", money(pf.cash), C.text)
  kvRow(RX, BT + 2, RW - 1, "IN PLAY", (n > 0 or out > 0) and money(n) or "--", n > 0 and C.gold or C.dim)
  kvRow(RX, BT + 3, RW - 1, "HOUSE", online() and ("● " .. (HS.wallet and ("bank " .. shortMoney(HS.wallet)) or "online")) or "○ offline",
    online() and C.green or C.red)
  if M.tab == "bj" then
    if GV then
      textW(RX, BT + 5, RW - 1, "AT " .. tostring(GV.hostName):upper() .. "'S TABLE", C.gold, C.bar)
      smallBtn(RX, BT + 6, "  LEAVE TABLE  ", leaveTable)
    elseif S.seats[2] then
      textW(RX, BT + 5, RW - 1, "PLAYING WITH " .. tostring(S.seats[2].name):upper(), C.gold, C.bar)
      smallBtn(RX, BT + 6, "  CLOSE TABLE  ", leaveTable, S.phase ~= "bet" and S.phase ~= "done")
    else
      local busy = inRound()
      text(RX, BT + 5, M.mode == "solo" and " ● SOLO " or "   SOLO ", M.mode == "solo" and C.dark or C.text, M.mode == "solo" and C.gold or C.line)
      if not busy then region(M.reg, RX, BT + 5, 8, 1, function() setMode("solo") end) end
      text(RX + 9, BT + 5, M.mode == "multi" and " ● WITH A FRIEND " or "   WITH A FRIEND ", M.mode == "multi" and C.dark or C.text, M.mode == "multi" and C.gold or C.line)
      if not busy then region(M.reg, RX + 9, BT + 5, 17, 1, function() setMode("multi") end) end
    end
  end
  textW(RX, BT + 7, RW - 1, out > 0 and ("Payout on its way: " .. money(out)) or "", C.gold, C.bar)
end

local function drawBar()
  if M.tab == "hr" or M.tab == "sb" then return end   -- horse racing and the sportsbook use the whole window
  fill(X0, BT, CW, BB - BT + 1, C.bar)
  local pf = ST.acct()
  if M.tab == "rl" or M.tab == "pw" then
    (M.tab == "rl" and RLT or PW).bar()
    return accountBlock(pf)
  end
  -- left: bet
  drawBetBox()
  region(M.reg, X0 + 12, BT + 1, 20, 1, function() M.focus, M.input = true, ""; drawBetBox() end)
  local x = X0 + 2
  for i, ch in ipairs(CHIPS) do
    local cx = x + (i - 1) * 7
    text(cx, BT + 3, "◖", ch[2], C.bar)
    textW(cx + 1, BT + 3, 4, ch[4], ch[3], ch[2], "center")
    text(cx + 5, BT + 3, "◗", ch[2], C.bar)
    region(M.reg, cx, BT + 3, 6, 1, function() setBet(betVal() + ch[1]); drawWindow() end)
  end
  local bx = x
  bx = smallBtn(bx, BT + 5, " ½ ", function() setBet(floor(betVal() / 2)); drawWindow() end)
  bx = smallBtn(bx, BT + 5, " 2x ", function() setBet(betVal() * 2); drawWindow() end)
  bx = smallBtn(bx, BT + 5, " MIN ", function() setBet(R().min); drawWindow() end)
  bx = smallBtn(bx, BT + 5, " MAX ", function() setBet(max(0, min(R().max, floor(pf.cash)))); drawWindow() end)
  smallBtn(bx, BT + 5, " CLEAR ", function() setBet(0); drawWindow() end)
  textW(x, BT + 7, 42, "Limits " .. dollars(R().min) .. " - " .. dollars(R().max) .. "   Savings " .. money(pf.cash), C.dim, C.bar)

  -- middle: actions
  if M.tab == "bj" then
    local T, si = myView()
    local myTurn = T and T.phase == "play" and T.turn and T.turn[1] == si and not M.sent and not me.waiting and (GV or #S.q == 0)
    if myTurn then
      local seat = T.seats[si]
      local h = seat.hands[T.turn[2]]
      local bw = 13
      bigBtn(MX, BT + 1, bw, "HIT", C.blue, function() myAction("hit") end)
      bigBtn(MX + 14, BT + 1, bw, "STAND", C.red, function() myAction("stand") end)
      bigBtn(MX + 28, BT + 1, bw, "DOUBLE", C.gold, function() myAction("double") end, not canDouble(T, h))
      bigBtn(MX + 42, BT + 1, bw, "SPLIT", C.violet, function() myAction("split") end, not canSplit(T, seat, h))
      textW(MX, BT + 5, MW, "Keys: H hit · S stand · D double · P split", C.dim, C.bar, "center")
      textW(MX, BT + 6, MW, "Double / split add another " .. money(h.bet) .. " bet", C.dim, C.bar, "center")
    elseif me.waiting then
      bigBtn(MX, BT + 1, MW, "WAITING FOR THE HOUSE...", C.gold, nil, true)
      if not online() then textW(MX, BT + 5, MW, "House offline - your bet is held and re-sent until it answers.", C.orange, C.bar, "center") end
    elseif inRound() then
      local l = "PLEASE WAIT"
      if T and T.phase == "deal" then l = "DEALING..."
      elseif T and T.phase == "dealer" then l = "DEALER'S TURN"
      elseif T and T.phase == "play" and T.turn then l = (tostring(T.seats[T.turn[1]].name) .. "'S TURN"):upper()
      elseif T and T.phase == "bet" then l = "WAITING FOR OTHER PLAYERS" end
      bigBtn(MX, BT + 1, MW, l, C.gold, nil, true)
      if not GV and S.phase == "bet" and S.seats[2] and S.seats[1].ready and not S.seats[2].ready then
        bigBtn(MX, BT + 5, MW, "DEAL WITHOUT " .. tostring(S.seats[2].name):upper(), C.line, dealNow)
      end
    else
      local again = T and T.phase == "done"
      bigBtn(MX, BT + 1, MW, (again and "NEXT HAND  ·  " or "DEAL  ·  ") .. dollars(M.bet), C.green, deal,
        not online() or (T and T.phase ~= "bet" and T.phase ~= "done"))
      if not GV and S.phase == "bet" and S.seats[2] and S.seats[2].ready then
        bigBtn(MX, BT + 5, MW, "DEAL " .. tostring(S.seats[2].name):upper() .. " IN (YOU SIT OUT)", C.line, dealNow)
      else
        textW(MX, BT + 5, MW, online() and "Space = deal" or "The house server is offline - start houseview.lua", online() and C.dim or C.orange, C.bar, "center")
      end
    end
  else
    drawRideButton()
    region(M.reg, MX, BT + 1, MW, 3, function() rideButton() end)
    local busy = rideBusy()
    local a = M.auto or 0
    text(MX + 6, BT + 5, "AUTO CASH OUT", C.dim, C.bar)
    smallBtn(MX + 21, BT + 5, " ◄ ", function()
      local i = 1
      for k, v in ipairs(AUTO) do if v == a then i = k end end
      M.auto = AUTO[(i - 2) % #AUTO + 1]; saveCas(); drawWindow()
    end, busy)
    textW(MX + 25, BT + 5, 9, a > 0 and string.format("%.2fx", a) or "OFF", a > 0 and C.gold or C.dim, C.bar2, "center")
    smallBtn(MX + 35, BT + 5, " ► ", function()
      local i = 1
      for k, v in ipairs(AUTO) do if v == a then i = k end end
      M.auto = AUTO[i % #AUTO + 1]; saveCas(); drawWindow()
    end, busy)
    textW(MX, BT + 7, MW, a > 0 and ("Wins " .. money(cents(M.rbet * a)) .. " if it reaches " .. string.format("%.2fx", a)) or "Space = launch / cash out",
      C.dim, C.bar, "center")
  end

  accountBlock(pf)
end

---------------------------------------------------------------- roulette
-- American roulette (0 and 00) by default; the house can switch to a single-zero
-- wheel. Chips go on the layout; SPIN sends the total as one bet to the house,
-- the ball's pocket is picked when the house accepts and saved straight away,
-- then the wheel animation plays. Payout = sum of winning spots x (ratio + 1).
RLT = (function()
local AM = { 0, 28, 9, 26, 30, 11, 7, 20, 32, 17, 5, 22, 34, 15, 3, 24, 36, 13, 1, 37, 27, 10, 25, 29, 12, 8, 19, 31, 18, 6, 21, 33, 16, 4, 23, 35, 14, 2 }
local EU = { 0, 32, 15, 19, 4, 21, 2, 25, 17, 34, 6, 27, 13, 36, 11, 30, 8, 23, 10, 5, 24, 16, 33, 1, 20, 14, 31, 9, 22, 18, 29, 7, 28, 12, 35, 3, 26 }
local RED = {}
for _, n in ipairs({ 1, 3, 5, 7, 9, 12, 14, 16, 18, 19, 21, 23, 25, 27, 30, 32, 34, 36 }) do RED[n] = true end
local K2 = { red = 0xC0262D, black = 0x1B1C20, green = 0x0E7A3E, line = 0x5FA582, cloth = 0x0A4A30, win = 0xF2C14E }
local T = { phase = "idle", bets = {}, undo = {}, hist = {}, chip = 5, pos = 1 }   -- saved with the casino file
local gx, gy = X0 + 9, FT + 2              -- top-left corner of the number grid
local PX = X0 + 91                         -- right panel
local PW2 = X1 - PX + 1
local SPIN_TIME = 6

local function american() return R().rl.wheel ~= "european" end
local function wheel() return american() and AM or EU end
local function pname(n) return n == 37 and "00" or tostring(n) end
local function pcol(n) if n == 0 or n == 37 then return K2.green end return RED[n] and K2.red or K2.black end
local function numAt(c, r) return 3 * c - (r - 1) end      -- column 1..12, row 1 (top) .. 3
local function ratio(nums) return floor(36 / #nums) - 1 end   -- 35, 17, 11, 8, 6 (five), 5, 2, 1
local function range(a, b, step)
  local t = {}
  for n = a, b, step or 1 do t[#t + 1] = n end
  return t
end
local function filter(fn)
  local t = {}
  for n = 1, 36 do if fn(n) then t[#t + 1] = n end end
  return t
end
local OUT = {
  LOW = { "1 - 18", range(1, 18) }, HIGH = { "19 - 36", range(19, 36) },
  EVEN = { "EVEN", filter(function(n) return n % 2 == 0 end) }, ODD = { "ODD", filter(function(n) return n % 2 == 1 end) },
  RED = { "RED", filter(function(n) return RED[n] end) }, BLACK = { "BLACK", filter(function(n) return not RED[n] end) },
  D1 = { "1st 12", range(1, 12) }, D2 = { "2nd 12", range(13, 24) }, D3 = { "3rd 12", range(25, 36) },
  C1 = { "2 to 1", range(1, 34, 3) }, C2 = { "2 to 1", range(2, 35, 3) }, C3 = { "2 to 1", range(3, 36, 3) },
}
local function short(n)
  if n >= 1e6 then return string.format("%.1fM", n / 1e6) end
  if n >= 1e4 then return floor(n / 1000) .. "K" end
  if n >= 1000 then return string.format("%.1fK", n / 1000) end
  if n == floor(n) then return tostring(floor(n)) end
  return string.format("%.2f", n)
end
local function betName(b)
  if OUT[b.key] then return OUT[b.key][1] .. (b.key:sub(1, 1) == "C" and (" (col " .. b.key:sub(2) .. ")") or "") end
  local names = {}
  for _, n in ipairs(b.n) do names[#names + 1] = pname(n) end
  local kinds = { [1] = "", [2] = "split ", [3] = "street ", [4] = "corner ", [5] = "basket ", [6] = "line " }
  return (kinds[#b.n] or "") .. table.concat(names, "-")
end
local function total()
  local t = 0
  for _, b in pairs(T.bets) do t = t + b.a end
  return cents(t)
end
-- the most this spread of chips could ever win (the house checks it can pay that)
local function maxWin(bets)
  local best = 0
  local pockets = wheel()
  for _, p in ipairs(pockets) do
    local w = 0
    for _, b in pairs(bets) do
      for _, n in ipairs(b.n) do if n == p then w = w + b.a * (ratio(b.n) + 1); break end end
    end
    if w > best then best = w end
  end
  return cents(best)
end
local function payout(bets, p)
  local w = 0
  for _, b in pairs(bets) do
    for _, n in ipairs(b.n) do if n == p then w = w + b.a * (ratio(b.n) + 1); break end end
  end
  return cents(w)
end
local function busy() return T.phase == "betting" or T.phase == "spin" end

-- which bet a click on the layout means: key, numbers, chip position
local function spotAt(x, y)
  local zero = american() and { 0, 37, 1, 2, 3 } or { 0, 1, 2, 3 }
  if x >= gx - 7 and x <= gx - 1 and y >= gy + 1 and y <= gy + 8 then
    if american() and y >= gy + 5 then return "37", { 37 }, gx - 4, gy + 7 end
    return "0", { 0 }, gx - 4, american() and gy + 3 or gy + 5
  end
  if x >= gx + 73 and x <= gx + 79 and y >= gy + 1 and y <= gy + 8 then
    local r = floor((y - gy) / 3) + 1
    local key = ({ "C3", "C2", "C1" })[r]
    return key, OUT[key][2], gx + 76, gy + (r - 1) * 3 + 2
  end
  if y >= gy + 11 and y <= gy + 12 and x >= gx + 1 and x <= gx + 71 then
    local d = min(3, floor((x - gx - 1) / 24) + 1)
    local key = "D" .. d
    return key, OUT[key][2], gx + (d - 1) * 24 + 12, gy + 12
  end
  if y >= gy + 14 and y <= gy + 15 and x >= gx + 1 and x <= gx + 71 then
    local i = min(6, floor((x - gx - 1) / 12) + 1)
    local key = ({ "LOW", "EVEN", "RED", "BLACK", "ODD", "HIGH" })[i]
    return key, OUT[key][2], gx + (i - 1) * 12 + 6, gy + 15
  end
  if x < gx or x > gx + 72 or y < gy or y > gy + 9 then return nil end
  local dx, dy = x - gx, y - gy
  local c, rx = floor(dx / 6) + 1, dx % 6
  local r, ry = floor(dy / 3) + 1, dy % 3
  local nums
  if rx > 0 and ry > 0 and c <= 12 and r <= 3 then nums = { numAt(c, r) }
  elseif rx == 0 and ry > 0 and c >= 2 and c <= 12 and r <= 3 then nums = { numAt(c - 1, r), numAt(c, r) }
  elseif rx > 0 and ry == 0 and c <= 12 and (r == 2 or r == 3) then nums = { numAt(c, r - 1), numAt(c, r) }
  elseif rx > 0 and ry == 0 and c <= 12 and r == 4 then nums = { numAt(c, 1), numAt(c, 2), numAt(c, 3) }
  elseif rx == 0 and ry == 0 and c >= 2 and c <= 12 and (r == 2 or r == 3) then
    nums = { numAt(c - 1, r - 1), numAt(c, r - 1), numAt(c - 1, r), numAt(c, r) }
  elseif rx == 0 and ry == 0 and c >= 2 and c <= 12 and r == 4 then
    nums = { numAt(c - 1, 1), numAt(c - 1, 2), numAt(c - 1, 3), numAt(c, 1), numAt(c, 2), numAt(c, 3) }
  elseif rx == 0 and ry == 0 and c == 1 and r == 4 then
    if not R().rl.basket then return nil end
    nums = zero
  else return nil end
  table.sort(nums)
  local cx, cy = x, y
  if #nums == 1 then cx, cy = gx + (c - 1) * 6 + 3, gy + (r - 1) * 3 + 2 end
  return table.concat(nums, ","), nums, cx, cy
end

local function place(x, y, remove)
  if busy() then return end
  if T.phase == "done" then T.phase, T.res = "idle", nil end
  local key, nums, cx, cy = spotAt(x, y)
  if not key then return redraw() end
  local b = T.bets[key]
  if remove then
    if b then
      b.a = cents(b.a - min(b.a, T.chip))
      if b.a <= 0 then T.bets[key] = nil end
    end
  else
    if total() + T.chip > R().max + 1e-9 then M.msg = "That would go over the table limit of " .. dollars(R().max) .. "."; return redraw() end
    if not b then b = { key = key, n = nums, a = 0, x = cx, y = cy }; T.bets[key] = b end
    b.a = cents(b.a + T.chip)
    T.undo[#T.undo + 1] = { key, T.chip }
    while #T.undo > 50 do table.remove(T.undo, 1) end
    M.msg = betName(b) .. ": " .. dollars(b.a) .. "  (pays " .. ratio(nums) .. " to 1)"
  end
  saveCas()
  redraw()
end
local function undo()
  local u = table.remove(T.undo)
  if not u or busy() then return end
  local b = T.bets[u[1]]
  if b then b.a = cents(b.a - u[2]); if b.a <= 0 then T.bets[u[1]] = nil end end
  saveCas(); redraw()
end
local function clear() if not busy() then T.bets, T.undo = {}, {}; if T.phase == "done" then T.phase = "idle" end; saveCas(); redraw() end end
local function rebet()
  if busy() or not T.last then return end
  T.bets, T.undo, T.phase = {}, {}, "idle"
  for k, b in pairs(T.last) do T.bets[k] = { key = b.key, n = b.n, a = b.a, x = b.x, y = b.y } end
  saveCas(); redraw()
end
local function double()
  if busy() then return end
  if total() * 2 > R().max + 1e-9 then M.msg = "Doubling would go over the table limit."; return redraw() end
  for _, b in pairs(T.bets) do b.a = cents(b.a * 2) end
  saveCas(); redraw()
end

local function spin()
  if busy() then return end
  if not R().rl.on then return sayDraw("Roulette is closed by the house right now.") end
  local tot = total()
  if tot <= 0 then return sayDraw("Place some chips on the table first.") end
  local rid = newRid("L")
  local seq, why = placeBet(rid, "rl", tot, "main", maxWin(T.bets))
  if not seq then return sayDraw(why) end
  T.phase, T.rid, T.seq, T.res = "betting", rid, seq, nil
  T.last = {}
  for k, b in pairs(T.bets) do T.last[k] = { key = b.key, n = b.n, a = b.a, x = b.x, y = b.y } end
  M.msg = "Bet " .. money(tot) .. " sent to the house..."
  saveCas()
  redraw()
end

local function finish()
  local p = T.res
  local pay = payout(T.bets, p)
  local tot = total()
  local what = pname(p) .. ((p == 0 or p == 37) and " green" or (RED[p] and " red" or " black"))
  settle(T.rid, pay, "SPIN " .. what:upper(), "bets " .. money(tot))
  T.phase, T.pos, T.paid = "done", T.target or T.pos, pay
  table.insert(T.hist, 1, p)
  while #T.hist > 20 do table.remove(T.hist) end
  M.msg = pay > 0 and ("The ball lands on " .. what .. " - you win " .. money(pay) .. "!") or ("The ball lands on " .. what .. ".")
  saveCas()
  redraw()
end

local function onBet(rid, seq, ok, why)
  if T.rid ~= rid or T.phase ~= "betting" then return end
  if not ok then
    T.phase = "idle"
    M.msg = "The house refused the bet: " .. tostring(why or "no reason given")
    saveCas()
    return redraw()
  end
  local wl = wheel()
  T.wheelN = #wl
  local i = math.random(1, #wl)
  T.res = wl[i]
  T.from = T.pos or 1
  T.target = i
  T.phase, T.t0 = "spin", computer.uptime()
  M.msg = "No more bets!"
  saveCas()
  redraw()
end

---------------------------------------------------------------- drawing
local function chipTag(x, y, a, bgc)
  local s = short(a)
  text(x - floor(#s / 2), y, s, chipColor(a) == CHIPS[1][2] and C.dark or C.text, chipColor(a))
end
local function cell(x, y, w, h, label, col, hot)
  local b = hot and K2.win or col
  fill(x, y, w, h, b)
  textW(x, y, w, label, hot and C.dark or C.text, b, "center")
end

local function drawLayout()
  local win = T.phase == "done" and T.res
  fill(gx - 8, gy - 1, 90, 18, C.felt)
  -- the number grid lines
  for r = 0, 3 do
    local y = gy + r * 3
    text(gx, y, r == 0 and "┌" or (r == 3 and "└" or "├"), K2.line, C.felt)
    for c = 1, 12 do
      text(gx + (c - 1) * 6 + 1, y, "─────", K2.line, C.felt)
      local j = c == 12 and (r == 0 and "┐" or (r == 3 and "┘" or "┤")) or (r == 0 and "┬" or (r == 3 and "┴" or "┼"))
      text(gx + c * 6, y, j, K2.line, C.felt)
    end
  end
  for c = 0, 12 do for r = 0, 2 do vtext(gx + c * 6, gy + r * 3 + 1, "││", K2.line, C.felt) end end
  for c = 1, 12 do
    for r = 1, 3 do
      local n = numAt(c, r)
      cell(gx + (c - 1) * 6 + 1, gy + (r - 1) * 3 + 1, 5, 2, tostring(n), pcol(n), win == n)
    end
  end
  -- zeros
  if american() then
    cell(gx - 7, gy + 1, 7, 4, "", K2.green, win == 0)
    centerText(gx - 4, gy + 2, "0", win == 0 and C.dark or C.text, win == 0 and K2.win or K2.green)
    cell(gx - 7, gy + 5, 7, 4, "", K2.green, win == 37)
    centerText(gx - 4, gy + 6, "00", win == 37 and C.dark or C.text, win == 37 and K2.win or K2.green)
  else
    cell(gx - 7, gy + 1, 7, 8, "", K2.green, win == 0)
    centerText(gx - 4, gy + 4, "0", win == 0 and C.dark or C.text, win == 0 and K2.win or K2.green)
  end
  -- 2 to 1, dozens, outside
  for r = 1, 3 do
    local key = ({ "C3", "C2", "C1" })[r]
    local hot = win and win ~= 0 and win ~= 37 and (win % 3) == ({ 0, 2, 1 })[r]
    cell(gx + 73, gy + (r - 1) * 3 + 1, 6, 2, "2:1", K2.cloth, hot)
  end
  for d = 1, 3 do
    local hot = win and win >= (d - 1) * 12 + 1 and win <= d * 12
    cell(gx + (d - 1) * 24 + 1, gy + 11, 23, 2, OUT["D" .. d][1]:upper(), K2.cloth, hot)
  end
  for i, key in ipairs({ "LOW", "EVEN", "RED", "BLACK", "ODD", "HIGH" }) do
    local hot = false
    if win then for _, n in ipairs(OUT[key][2]) do if n == win then hot = true end end end
    local col = key == "RED" and K2.red or (key == "BLACK" and K2.black or K2.cloth)
    cell(gx + (i - 1) * 12 + 1, gy + 14, 11, 2, (key == "RED" or key == "BLACK") and ("◆ " .. OUT[key][1]) or OUT[key][1], col, hot)
  end
  if R().rl.basket then
    text(gx, gy + 9, "◇", C.gold, C.felt)       -- five-number / first-four spot
  end
  -- chips
  for _, b in pairs(T.bets) do
    if #b.n == 1 or OUT[b.key] then chipTag(b.x, b.y, b.a)
    else text(b.x, b.y, "●", chipColor(b.a), C.felt) end
  end
  textW(gx - 8, gy + 17, 90, "Click a number, a line (split), a corner, or the bottom edge (street / six line).", C.dim, C.felt, "center")
end

-- the wheel strip: pockets slide under the marker
local CELLW = 5
local function drawReel(pos)
  local wl = wheel()
  local n = #wl
  local w = PW2 - 2
  local x0 = PX + 1
  local center = floor(w / 2)
  local shift = floor(pos * CELLW + 0.5)
  for row = 0, 2 do
    local runStart, runP, buf = 1, nil, {}
    local function flushRun(endc)
      if runP then
        local col = pcol(runP)
        textW(x0 + runStart - 1, FT + 3 + row, endc - runStart + 1, table.concat(buf), C.text, col)
      end
    end
    for cx = 1, w do
      local g = shift + (cx - 1 - center) + floor(CELLW / 2)
      local idx = floor(g / CELLW) % n + 1
      local p = wl[idx]
      if p ~= runP then flushRun(cx - 1); runStart, runP, buf = cx, p, {} end
      local inner = g % CELLW
      local lab = pname(p)
      local ch = " "
      if row == 1 then
        local off = floor((CELLW - #lab) / 2)
        if inner >= off and inner < off + #lab then ch = lab:sub(inner - off + 1, inner - off + 1) end
      end
      buf[#buf + 1] = ch
    end
    flushRun(w)
  end
  text(x0 + center, FT + 2, "▼", C.gold, C.bg)
  text(x0 + center, FT + 6, "▲", C.gold, C.bg)
end
local function reelPos()
  if T.phase ~= "spin" then return (T.pos or 1) - 1 end
  local n = T.wheelN or #wheel()
  local f = min(1, (computer.uptime() - T.t0) / SPIN_TIME)
  local e = 1 - (1 - f) ^ 3
  local from, to = (T.from or 1) - 1, (T.target or 1) - 1 + 4 * n
  return from + (to - from) * e
end

local function drawPanel()
  fill(PX, FT, PW2, FB - FT + 1, C.bg)
  fill(PX, FT, PW2, 1, C.bar2)
  text(PX, FT, " ◎ THE WHEEL ", C.gold, C.bar2)
  textW(PX + 14, FT, PW2 - 15, american() and "American · 0 and 00" or "European · single 0", C.dim, C.bar2, "right")
  fill(PX, FT + 2, PW2, 5, C.bg)
  drawReel(reelPos())
  -- result
  local res = (T.phase == "done") and T.res
  if res then
    local s = pname(res)
    local cv = newCanvas(24, 14, C.bg)
    bigDraw(cv, s, floor((24 - bigWidth(s, 2)) / 2) + 1, 1, 2, 2, pcol(res) == K2.black and C.text or pcol(res))
    crender(cv, PX + 2, FT + 7)
    local words = (res == 0 or res == 37) and { "GREEN" } or {
      RED[res] and "RED" or "BLACK", res % 2 == 0 and "EVEN" or "ODD", res <= 18 and "1 - 18" or "19 - 36" }
    textW(PX + 27, FT + 9, PW2 - 28, table.concat(words, " · "), pcol(res) == K2.black and C.text or pcol(res), C.bg)
    textW(PX + 27, FT + 10, PW2 - 28, (T.paid or 0) > 0 and ("You won " .. money(T.paid)) or "No win this time", (T.paid or 0) > 0 and C.green or C.dim, C.bg)
  elseif T.phase == "spin" then
    textW(PX + 2, FT + 9, PW2 - 4, "NO MORE BETS", C.gold, C.bg, "center")
  elseif T.phase == "betting" then
    textW(PX + 2, FT + 9, PW2 - 4, "Sending your bet to the house...", C.gold, C.bg, "center")
  else
    textW(PX + 2, FT + 9, PW2 - 4, "PLACE YOUR BETS", C.gold, C.bg, "center")
  end
  -- history
  fill(PX, FT + 15, PW2, 1, C.bar2)
  text(PX, FT + 15, " LAST SPINS ", C.gold, C.bar2)
  for i = 1, 20 do
    local p = T.hist[i]
    local cx, cy = PX + 1 + ((i - 1) % 10) * 5, FT + 16 + floor((i - 1) / 10)
    if p then textW(cx, cy, 4, pname(p), C.text, pcol(p), "center") end
  end
  if #T.hist == 0 then textW(PX + 1, FT + 16, PW2 - 2, "No spins yet.", C.dim, C.bg) end
  -- my bets
  fill(PX, FT + 19, PW2, 1, C.bar2)
  text(PX, FT + 19, " YOUR CHIPS ", C.gold, C.bar2)
  local list = {}
  for _, b in pairs(T.bets) do list[#list + 1] = b end
  table.sort(list, function(a, b) return a.a > b.a end)
  for i = 1, 6 do
    local b = list[i]
    if b then
      local won = T.phase == "done" and payout({ b }, T.res) > 0
      kvRow(PX + 1, FT + 19 + i, PW2 - 2, betName(b):sub(1, 22), dollars(b.a) .. "  " .. ratio(b.n) .. ":1", won and C.green or C.text, C.bg)
    end
  end
  if #list > 6 then textW(PX + 1, FT + 26, PW2 - 2, "+ " .. (#list - 6) .. " more", C.dim, C.bg) end
  if #list == 0 then textW(PX + 1, FT + 20, PW2 - 2, "Click the table to place chips.", C.dim, C.bg) end
  local tot = total()
  kvRow(PX + 1, FT + 27, PW2 - 2, "On the table", money(tot), C.gold, C.bg)
  kvRow(PX + 1, FT + 28, PW2 - 2, "Best possible win", tot > 0 and money(maxWin(T.bets)) or "--", C.text, C.bg)
  textW(PX + 1, FT + 29, PW2 - 2, american() and (R().rl.basket and "House edge 5.26% (basket 0-00-1-2-3: 7.89%)" or "House edge 5.26%")
    or "House edge 2.70%", C.dim, C.bg)
end

local function draw()
  fill(X0, FT, PX - X0, FB - FT + 1, C.felt)
  text(X0, FT, string.rep("▀", PX - X0), C.shade, C.felt)
  drawLayout()
  region(M.reg, gx - 8, gy - 1, 89, 17, function(x, y) place(x, y, M.button == 1) end)
  drawPanel()
end

-- bottom bar: chip picker + spin
local function bar()
  local x = X0 + 2
  text(x, BT + 1, "CHIP", C.dim, C.bar)
  textW(x + 10, BT + 1, 20, " " .. dollars(T.chip) .. " per click", C.gold, C.bar2)
  for i, ch in ipairs(CHIPS) do
    local cx = x + (i - 1) * 7
    local on = T.chip == ch[1]
    text(cx, BT + 3, on and "◖" or " ", ch[2], C.bar)
    textW(cx + 1, BT + 3, 4, ch[4], ch[3], ch[2], "center")
    text(cx + 5, BT + 3, on and "◗" or " ", ch[2], C.bar)
    text(cx, BT + 4, on and " ▀▀▀▀ " or "      ", C.gold, C.bar)
    region(M.reg, cx, BT + 3, 6, 1, function() T.chip = ch[1]; saveCas(); drawWindow() end)
  end
  local bx = x
  local b2 = busy()
  bx = smallBtn(bx, BT + 5, " UNDO ", undo, b2)
  bx = smallBtn(bx, BT + 5, " CLEAR ", clear, b2)
  bx = smallBtn(bx, BT + 5, " REBET ", rebet, b2 or not T.last)
  smallBtn(bx, BT + 5, " 2x ", double, b2)
  textW(x, BT + 7, 42, "Limits " .. dollars(R().min) .. " - " .. dollars(R().max) .. " per spin", C.dim, C.bar)
  local tot = total()
  local l, col, dis = "SPIN  ·  " .. dollars(tot), C.green, not online() or tot <= 0
  if T.phase == "betting" then l, dis = "SENDING BET...", true
  elseif T.phase == "spin" then l, col, dis = "NO MORE BETS", C.gold, true end
  bigBtn(MX, BT + 1, MW, l, col, spin, dis)
  textW(MX, BT + 5, MW, "Left-click adds a chip · right-click removes one", C.dim, C.bar, "center")
  textW(MX, BT + 6, MW, "Space = spin", C.dim, C.bar, "center")
end

local function pump()
  if T.phase ~= "spin" then return false end
  local up = computer.uptime()
  if up - T.t0 >= SPIN_TIME then finish(); return true end
  if up - (T.frame or 0) >= 0.06 then
    T.frame = up
    if visible() and M.tab == "rl" then drawReel(reelPos()) end
  end
  return true
end

return {
  state = function() return T end,
  setState = function(t)
    if type(t) ~= "table" then return end
    T = t
    T.bets, T.undo, T.hist, T.chip = T.bets or {}, {}, T.hist or {}, T.chip or 5
    T.phase = T.phase or "idle"
  end,
  owns = function(rid) return T.rid == rid and T.phase == "betting" end,
  rid = function() return busy() and T.rid or nil end,
  onBet = onBet, draw = draw, bar = bar, pump = pump, spin = spin, busy = busy,
  fast = function() return T.phase == "spin" end,
  -- after a restart: a spin that was decided finishes now, a bet still waiting keeps waiting
  resume = function()
    if T.phase == "spin" and T.res then finish()
    elseif T.phase == "betting" then
      local st = betState(T.rid, T.seq)
      if st ~= "w" then onBet(T.rid, T.seq, st == "ok", "refused") end
    end
  end,
}
end)()

---------------------------------------------------------------- prize wheel
-- One free spin a day (at payday, 9 PM ET) plus any the house grants. Prizes
-- are new money / new shares - they don't come out of the house wallet. The
-- spin, its result and the prize are saved in your account file in one go;
-- the house is told (PRIZE) until it confirms it has logged it (PRIZEOK).
PW = (function()
local W = { phase = "idle", pos = 1, hist = {} }        -- saved with the casino file
local CX, CY, RXE, RYE, TW = X0 + 50, FT + 14, 44, 12, 11  -- the ring of 20 tiles
local SX = X0 + 104                                      -- right panel
local SWD = X1 - SX + 1

local function slots() return R().pw.slots end
local function isStock(v) return type(v) == "string" end
local function label(v)
  if isStock(v) then return v end
  if (tonumber(v) or 0) <= 0 then return "$0" end
  return "$" .. commas(v)
end
local function prizeText(v, px)
  if isStock(v) then return "1 share of " .. v .. (px and px > 0 and (" @ " .. money(px)) or "") end
  if (tonumber(v) or 0) <= 0 then return "no prize" end
  return money(v)
end
local function tileColor(v)
  if isStock(v) then return 0x2E5FA8 end
  if v <= 0 then return 0x2A2F36 end
  return v >= 300 and 0x1F8A4C or 0x166B3A
end
local function tilePos(i)
  local a = -math.pi / 2 + (i - 1) * 2 * math.pi / 20
  return floor(CX + RXE * math.cos(a) - TW / 2 + 0.5), floor(CY + RYE * math.sin(a) - 1 + 0.5)
end
local function drawTile(i, hot)
  local v = slots()[i]
  if v == nil then return end
  local x, y = tilePos(i)
  local b = hot and C.gold or tileColor(v)
  local f = hot and C.dark or ((not isStock(v) and v <= 0) and C.offT or C.text)
  textW(x, y, TW, hot and "▼" or "", f, b, "center")
  textW(x, y + 1, TW, label(v), f, b, "center")
  textW(x, y + 2, TW, isStock(v) and "1 share" or (v > 0 and "cash" or "nothing"), hot and C.dark or lerp(f, b, 0.35), b, "center")
end

local function spinsLeft() return ST.acct().spins or 0 end
local function nextFree()
  local e = toEastern(now())
  local s = ((CONFIG.PAYDAY_HOUR or 21) * 60 + (CONFIG.PAYDAY_MINUTE or 0)) * 60 - (e.hour * 3600 + e.min * 60 + e.sec)
  if s <= 0 then s = s + 86400 end
  return s
end

---------------------------------------------------------------- prizes
local function sendPrize(z)
  hsend("PRIZE", serialization.serialize({ i = z.id, p = z.p, v = z.v, px = z.px, t = z.t }))
end
-- give the prize (only once: z.st moves from "spin"/"price" to "send")
local function award(z)
  local pf = ST.acct()
  local v = z.v
  if isStock(v) then
    local px = ST.price(v)
    if not px and z.waitFrom and computer.uptime() - z.waitFrom > 90 then px = 0 end   -- no price to be had
    if not px then
      z.st, z.waitFrom = "price", z.waitFrom or computer.uptime()
      ST.fetch(v)
      ST.saveAcct()
      return false
    end
    ST.addShares(v, 1, px, "Prize Wheel")
    pf.deposits = pf.deposits + px          -- new value, not trading profit
    z.px = px
  elseif v > 0 then
    ST.bankTx(v, "PRIZE", "Prize Wheel: " .. money(v))
    pf.deposits = pf.deposits + v
    pf.prizeTotal = (pf.prizeTotal or 0) + v
  end
  z.st, z.waitFrom = "send", nil
  ST.saveAcct()
  table.insert(W.hist, 1, { v = v, px = z.px, t = z.t })
  while #W.hist > 8 do table.remove(W.hist) end
  sendPrize(z)
  return true
end
local function pending()
  local pf = ST.acct()
  pf.prz = pf.prz or {}
  return pf.prz
end

local function spin()
  if W.phase == "spin" then return end
  if spinsLeft() < 1 then return sayDraw("No spins left - a free spin comes with every payday (" .. fmtDurLong(nextFree()) .. ").") end
  if not online() then return sayDraw("The house server is offline - the wheel needs its prize list.") end
  if not R().pw.on then return sayDraw("The Prize Wheel is closed by the house right now.") end
  local pf = ST.acct()
  local sl = slots()
  local i = math.random(1, #sl)
  local z = { id = newRid("W"), st = "spin", v = sl[i], slot = i, t = floor(now()), p = PLAYER_NAME }
  pf.spins = pf.spins - 1
  table.insert(pending(), z)
  ST.saveAcct()                               -- the spin is used and its prize decided, in one save
  W.phase, W.id, W.target = "spin", z.id, i
  W.steps, W.k, W.next = 2 * 20 + ((i - W.pos) % 20) + 20, 0, computer.uptime()
  W.result = nil
  M.msg = "Spinning..."
  saveCas()
  redraw()
end

local function finishSpin()
  local z
  for _, p in ipairs(pending()) do if p.id == W.id then z = p end end
  W.phase, W.pos = "done", W.target or W.pos
  if z and z.st == "spin" then award(z) end
  W.result = z and { v = z.v, px = z.px, st = z.st } or nil
  if z then
    M.msg = isStock(z.v) and (z.st == "send" and ("You won " .. prizeText(z.v, z.px) .. " - it's in your Brokerage portfolio!") or
      ("You won a share of " .. z.v .. "! Getting its price...")) or
      ((z.v > 0) and ("You won " .. money(z.v) .. " - deposited into your savings!") or "No prize this time. Try again tomorrow!")
  end
  saveCas()
  redraw()
end

---------------------------------------------------------------- drawing
local function drawHub()
  local hx, hy, hw, hh = CX - 20, CY - 5, 41, 11
  fill(hx, hy, hw, hh, C.bg)
  text(hx, hy, "▗" .. string.rep("▄", hw - 2) .. "▖", C.bg, C.felt)
  text(hx, hy + hh - 1, "▝" .. string.rep("▀", hw - 2) .. "▘", C.bg, C.felt)
  textW(hx + 1, hy + 1, hw - 2, "★  P R I Z E   W H E E L  ★", C.gold, C.bg, "center")
  local r = W.result
  local cv = newCanvas(hw - 4, 8, C.bg)
  local big, sub, col = tostring(spinsLeft()), spinsLeft() == 1 and "SPIN AVAILABLE" or "SPINS AVAILABLE", C.gold
  if W.phase == "spin" then big, sub, col = "", "GOOD LUCK!", C.gold
  elseif W.phase == "done" and r then
    if isStock(r.v) then big, sub, col = "", r.st == "send" and ("1 SHARE OF " .. r.v .. "!") or ("1 SHARE OF " .. r.v .. " - PRICING..."), 0x6FA8FF
    elseif r.v > 0 then big, sub, col = "$" .. commas(r.v), "ADDED TO YOUR SAVINGS", C.green
    else big, sub, col = "0", "NO PRIZE THIS TIME", C.dim end
  end
  if big ~= "" then
    local sx = bigWidth(big, 2) <= hw - 4 and 2 or 1
    bigDraw(cv, big:gsub(",", ""), floor((hw - 4 - bigWidth(big:gsub(",", ""), sx)) / 2) + 1, 1, sx, 1, col)
  end
  crender(cv, hx + 2, hy + 3)
  if big == "" and W.phase == "done" and r and isStock(r.v) then textW(hx + 1, hy + 4, hw - 2, r.v, col, C.bg, "center") end
  textW(hx + 1, hy + 8, hw - 2, sub, col, C.bg, "center")
end

local function drawSidePanel()
  local x, w = SX, SWD
  fill(x, FT, w, FB - FT + 1, C.bar)
  local function head(y, s) fill(x, y, w, 1, C.bar2); text(x, y, " " .. s .. " ", C.gold, C.bar2) end
  head(FT, "YOUR SPINS")
  kvRow(x + 1, FT + 1, w - 2, "Available", tostring(spinsLeft()), C.gold)
  kvRow(x + 1, FT + 2, w - 2, "Next free spin", "in " .. fmtDurLong(nextFree()), C.text)
  textW(x + 1, FT + 3, w - 2, "Free daily at " .. string.format("%d:%02d", ((CONFIG.PAYDAY_HOUR or 21) - 1) % 12 + 1, CONFIG.PAYDAY_MINUTE or 0)
    .. ((CONFIG.PAYDAY_HOUR or 21) >= 12 and " PM" or " AM") .. " ET (payday)", C.dim, C.bar)
  head(FT + 5, "ON THE WHEEL")
  local zeros, cash, stocks, sum, lo, hi = 0, 0, {}, 0, nil, nil
  for _, v in ipairs(slots()) do
    if isStock(v) then stocks[#stocks + 1] = v
    elseif v <= 0 then zeros = zeros + 1
    else cash, sum = cash + 1, sum + v; lo, hi = min(lo or v, v), max(hi or v, v) end
  end
  local n = #slots()
  kvRow(x + 1, FT + 6, w - 2, "Cash prizes", cash .. (lo and ("  " .. dollars(lo) .. "-" .. dollars(hi)) or ""), C.green)
  kvRow(x + 1, FT + 7, w - 2, "Stock prizes", tostring(#stocks), 0x6FA8FF)
  textW(x + 1, FT + 8, w - 2, "  " .. table.concat(stocks, " "), C.dim, C.bar)
  kvRow(x + 1, FT + 9, w - 2, "Nothing", tostring(zeros), C.dim)
  kvRow(x + 1, FT + 10, w - 2, "Average cash", money(n > 0 and sum / n or 0) .. "/spin", C.text)
  textW(x + 1, FT + 11, w - 2, "All " .. n .. " slots are equally likely.", C.dim, C.bar)
  head(FT + 13, "YOUR PRIZES")
  for i = 1, 8 do
    local h = W.hist[i]
    if h then
      local e = h.t and toEastern(h.t)
      kvRow(x + 1, FT + 13 + i, w - 2, e and string.format("%02d/%02d", e.month, e.day) or "", prizeText(h.v, h.px):sub(1, 22),
        isStock(h.v) and 0x6FA8FF or ((h.v or 0) > 0 and C.green or C.dim))
    end
  end
  if #W.hist == 0 then textW(x + 1, FT + 14, w - 2, "Nothing won yet.", C.dim, C.bar) end
  local wait, unsent = 0, 0
  for _, z in ipairs(pending()) do if z.st == "price" then wait = wait + 1 elseif z.st == "send" then unsent = unsent + 1 end end
  textW(x + 1, FT + 23, w - 2, wait > 0 and ("Waiting for a stock price (" .. wait .. ")...") or "", C.gold, C.bar)
  textW(x + 1, FT + 24, w - 2, unsent > 0 and ("Not logged by the house yet: " .. unsent) or "", C.dim, C.bar)
  textW(x + 1, FT + 26, w - 2, "Prizes are new money - they are", C.dim, C.bar)
  textW(x + 1, FT + 27, w - 2, "not taken from the house wallet.", C.dim, C.bar)
end

local function draw()
  fill(X0, FT, SX - X0, FB - FT + 1, C.felt)
  text(X0, FT, string.rep("▀", SX - X0), C.shade, C.felt)
  for i = 1, #slots() do drawTile(i, W.phase ~= "idle" and W.pos == i) end
  drawHub()
  drawSidePanel()
end

local function bar()
  local x = X0 + 2
  text(x, BT + 1, "SPINS", C.dim, C.bar)
  textW(x + 10, BT + 1, 20, " " .. spinsLeft() .. (spinsLeft() == 1 and " spin" or " spins") .. " left", C.gold, C.bar2)
  textW(x, BT + 3, 42, "Free spin every day at payday (9 PM ET).", C.dim, C.bar)
  textW(x, BT + 4, 42, "The house can also give out extra spins.", C.dim, C.bar)
  textW(x, BT + 6, 42, "Cash goes to your Bank savings, shares", C.dim, C.bar)
  textW(x, BT + 7, 42, "to your Brokerage portfolio.", C.dim, C.bar)
  local dis = W.phase == "spin" or spinsLeft() < 1 or not online()
  bigBtn(MX, BT + 1, MW, W.phase == "spin" and "SPINNING..." or (spinsLeft() < 1 and "NO SPINS LEFT" or "SPIN THE WHEEL"), C.gold, spin, dis)
  textW(MX, BT + 5, MW, spinsLeft() < 1 and ("Next free spin in " .. fmtDurLong(nextFree())) or "Space = spin", C.dim, C.bar, "center")
end

local function pump()
  if W.phase ~= "spin" then return false end
  local up = computer.uptime()
  if up < W.next then return true end
  local old = W.pos
  W.pos = W.pos % 20 + 1
  W.k = W.k + 1
  if visible() and M.tab == "pw" then drawTile(old, false); drawTile(W.pos, true) end
  if W.k >= W.steps then finishSpin(); return true end
  local f = W.k / W.steps
  W.next = up + 0.03 + 0.42 * f * f * f
  return true
end

-- every few seconds: prices that came in, prizes the house hasn't logged
local function retry()
  local pf = ST.acct()
  if not pf.prz then return end
  for _, z in ipairs(pf.prz) do
    if z.st == "price" then
      if award(z) then
        if W.result and W.id == z.id then W.result.px, W.result.st = z.px, z.st end
        M.msg = "Your share of " .. z.v .. " is in your portfolio at " .. money(z.px or 0) .. "."
        redraw()
      end
    elseif z.st == "send" then sendPrize(z) end
  end
end

local function onHouse(kind, a)
  if kind == "PRIZEOK" then
    local list = pending()
    for i, z in ipairs(list) do
      if z.id == a and z.st == "send" then table.remove(list, i); ST.saveAcct(); return end
    end
  elseif kind == "GRANTS" then
    local ok, list = pcall(serialization.unserialize, a)
    if not ok or type(list) ~= "table" then return end
    local pf = ST.acct()
    pf.gids = pf.gids or {}
    local got = 0
    for _, g in ipairs(list) do
      if type(g) == "table" and (g.p == PLAYER_NAME or g.p == "*") and tonumber(g.n) then
        local have = false
        for _, id in ipairs(pf.gids) do if id == g.id then have = true end end
        if not have then
          pf.spins = (pf.spins or 0) + floor(tonumber(g.n))
          pf.gids[#pf.gids + 1] = g.id
          while #pf.gids > 60 do table.remove(pf.gids, 1) end
          got = got + floor(tonumber(g.n))
        end
        local acked = false
        for _, nm in ipairs(g.a or {}) do if nm == PLAYER_NAME then acked = true end end
        if not acked then hsend("GRANTOK", g.id, PLAYER_NAME) end
      end
    end
    if got > 0 then
      ST.saveAcct()
      M.msg = "The house gave you " .. got .. " free Prize Wheel spin" .. (got == 1 and "" or "s") .. "!"
      redraw()
    end
  end
end

return {
  state = function() return W end,
  setState = function(t) if type(t) == "table" then W = t; W.hist = W.hist or {}; W.pos = W.pos or 1 end end,
  draw = draw, bar = bar, pump = pump, spin = spin, retry = retry, onHouse = onHouse,
  fast = function() return W.phase == "spin" end,
  busy = function() return W.phase == "spin" end,
  -- after a restart: a spin that was decided gets its prize now
  resume = function()
    for _, z in ipairs(pending()) do
      z.waitFrom = nil
      if z.st == "spin" then award(z) end
    end
    if W.phase == "spin" then W.phase = "done"; W.pos = W.target or W.pos end
  end,
  -- the free spin count shown on other screens
  redrawTiles = function() if visible() and M.tab == "pw" then drawSidePanel() end end,
}
end)()

---------------------------------------------------------------- horse racing
-- "Inside Track": six horses, odds from 2/1 to 31/1. The SINGLE EVENT races
-- as soon as the house accepts your bet; the MAIN EVENT is shared with other
-- Lymanos players in range and starts once at least two of them have a bet on
-- it. A winning bet pays the bet x the odds plus the bet back (28/1 on $100 =
-- $2,900). Chances match the odds: a horse at n/1 wins with a chance
-- proportional to 1/(n+1), and every race card is built so each horse carries
-- the same house edge (houseview Rules). The finishing order is drawn when the
-- bet is accepted and saved before the race is shown, like every other game.
HRC = (function()
local SW, SH = 40, 24
local FR = {
  "...........................EE.....M...............................EEEE....MM.............................JEEEE...MMCC........................JJJJJEESS..MMCCHC....................JJJJJJJKJESSMMCCCCHC....................JJWJJJJKKK.MMMCCCCCCC...................JJWWW.....KKKCCCCCCCCC..........CCCCCCNNNNWWWWB...MKKKSCCCCCDD.........CCCCCCCNNNNNCWBBCCMMCCSSCC..CC......MMMCCCCCCCCNNNNNCBBBCCCCCCCCC.........MMMMCCCCCCCCCNNNNNBBBCCCCCCCCCC.......MMMMMMCCCCCCCCCNNNNNCBCCCCCCCCCCC......MMMMMMMCCCCCCCCCNNNNNCCCCCCCCCCCCC.......M......CCCCCCCCNNNNNCCCCCCCCCCCCC...............CCCCCCCCDDDDDDDDDCCCCCCC....HH..........DDCCCC.............CCCCCDDDDHH..........DCCCC................CCCCC.D.......HHDDDDCCC..................CCCCCCHH.....HHD..CCC........................C.........HHCC....................................HHC.......................................................................................................................................................",
  "...........................EE.....M...............................EEEE....MM.............................JEEEE...MMCC........................JJJJJEESS..MMCCHC....................JJJJJJJKJESSMMCCCCHC....................JJWJJJJKKK.MMMCCCCCCC...................JJWWW.....KKKCCCCCCCCC..........CCCCCCNNNNWWWWB...MKKKSCCCCCDD.........CCCCCCCNNNNNCWBBCCMMCCSSCC..CC........MCCCCCCCCNNNNNCBBBCCCCCCCCC...........MMCCCCCCCCCNNNNNBBBCCCCCCCCCC.........MMMMCCCCCCCCCNNNNNCBCCCCCCCCCCC.........MMMMMCCCCCCCCNNNNNCCCCCCCCCCCCC........MMMM..CCCCCCCCNNNNNCCCCCCCCCCCCC.......MMM.....CCCCCCCCDDDDDDDDDCCCCCCC..................CCCCC............CCCC...................DDCC..............CCD...................DCCC..............CCC...................DCCC..............CCD..................DDCC...............CCD.................DD.CC...............CCD................HD.CC................CCDH...............H..HC................CC.HH.................H..................HH........",
  "...........................EE.....M...............................EEEE....MM.............................JEEEE...MMCC........................JJJJJEESS..MMCCHC....................JJJJJJJKJESSMMCCCCHC....................JJWJJJJKKK.MMMCCCCCCC...................JJWWW.....KKKCCCCCCCCC..........CCCCCCNNNNWWWWB...MKKKSCCCCCDD.........CCCCCCCNNNNNCWBBCCMMCCSSCC..CC..MMMMMMMCCCCCCCCNNNNNCBBBCCCCCCCCC......MMMMMMMCCCCCCCCCNNNNNBBBCCCCCCCCCC.......MMMMMMCCCCCCCCCNNNNNCBCCCCCCCCCCC..............CCCCCCCCNNNNNCCCCCCCCCCCCC..............CCCCCCCCNNNNNCCCCCCCCCCCCC...............CCCCCCCCDDDDDDDDDCCCCCCC...................CCCCC..........DCCC.......................DCCC.........DCCC.......................DCCC........DCCC........................DCC......DDDDCCC.......................DDCC.....HD.CCC.........................DDC......HH.CC..........................DCC........HH...........................HHHH.......HH......................................................",
  "...........................EE.....M...............................EEEE....MM.............................JEEEE...MMCC........................JJJJJEESS..MMCCHC....................JJJJJJJKJESSMMCCCCHC....................JJWJJJJKKK.MMMCCCCCCC...................JJWWW.....KKKCCCCCCCCC..........CCCCCCNNNNWWWWB...MKKKSCCCCCDD.........CCCCCCCNNNNNCWBBCCMMCCSSCC..CC........MCCCCCCCCNNNNNCBBBCCCCCCCCC...........MMCCCCCCCCCNNNNNBBBCCCCCCCCCC.........MMMMCCCCCCCCCNNNNNCBCCCCCCCCCCC.........MMMMMCCCCCCCCNNNNNCCCCCCCCCCCCC........MMMM..CCCCCCCCNNNNNCCCCCCCCCCCCC.......MMM.....CCCCCCCCDDDDDDDDDCCCCCCC...................CCCC..........DCCCC......................CCC.........DDCCC.......................CCC.........DDCCC.......................CCC.........D.CC.........................CD.......DD.CC.........................CCD......HDD.CC.........................CCD......H..HCC..........................CHH........HH...........................HHH........H..............",
}
local CLOTH = { { 16, 7 }, { 16, 7 }, { 16, 7 }, { 16, 7 } }   -- top-left of the number cloth per frame (0-based)

local AY, AH = FT, BB - FT + 1               -- the whole area under the tabs
local CY = AY + 8                            -- race canvas rows CY..BB
local CPH = (BB - CY + 1) * 2                -- its height in pixels
local MID = X0 + floor(CW / 2)
local Q = {
  purple = 0x3C1466, purple2 = 0x6A2BA8, orange = 0xE8471C, orange2 = 0xFF7A1E, black = 0x111114, panel = 0x1B1B20,
  row = 0x26262C, row2 = 0x303038, sel = 0x4A2A86, yellow = 0xF5D21E, red = 0xD8282E, white = 0xF2F2F2, grey = 0x9A9AA2,
  sky = 0xC4CED6, sky2 = 0xDCE2E6, far = 0x7C9C56, water = 0x96BCCE, near = 0x6E9848, hedge = 0x2E5A24, hedge2 = 0x24481C,
  rail = 0xF4F4F4, grass = 0x4F8A2C, grass2 = 0x5A9834, gold = 0xF2C14E, silver = 0xC8CCD2, bronze = 0xD9813B,
  inner = 0xDADADA, navy = 0x14141C,
}
-- one color per saddle number: the silks, the ring around the avatar, the diamond
local NUMC = { 0xEAE0C4, 0x9A4DD6, 0xF07A2A, 0x22C3A0, 0xF2D21E, 0xD2283C }
local SLEEVE = { 0xC9B98E, 0xE8E8F0, 0xF0A0C8, 0x3BD15A, 0x2B2B2B, 0x2F6FD6 }
local HELM = { 0xEAE0C4, 0x9A4DD6, 0xF26A1E, 0x3BD15A, 0xF2D21E, 0x9A1E3A }
local COATS = {     -- coat, shade, mane/tail
  { 0x8C5A2C, 0x5E3A1A, 0x24170D }, { 0xA4552A, 0x6E3A1E, 0x3E2010 }, { 0x9C9CA4, 0x6C6C74, 0x3A3A40 },
  { 0x4A3A32, 0x2C221D, 0x161010 }, { 0xC9A464, 0x8E6E3E, 0xEDE2C6 }, { 0xD6D6DA, 0xA6A6AC, 0xF0F0F0 },
}
local NAMES = { "Redstone Rocket", "Lapotron Lad", "Nitro Benzene", "Oak Log Express", "Steam Turbine",
  "Ender Pearl Jam", "Creeper Kicker", "Iron Furnace", "Greg's Last Hope", "Fluid Regulator", "Diesel Dancer",
  "Coke Oven Carl", "Blast Furnace", "Quantum Tunnel", "Naquadah Nights", "Cupronickel", "Thorium Thunder",
  "Bronze Age", "Wrench Wrangler", "Overclocked", "Steel Magnolia", "Pyrolyse Pete", "Circuit Breaker",
  "Assembly Liner", "Nether Star", "Mister Sulfuric", "Glowstone Gal", "Cetane Booster", "Railcraft Rita",
  "Hot Ingot", "Lucky Lithium", "Combustion Promoter", "Tin Can Tommy", "Big Batteries", "Plasma Arc",
  "Chunk Loader", "Dusty Pulverizer", "Electric Blue", "Cobalt Comet", "Rubber Ducky" }
local DIG3 = { ["0"] = "111101101101111", ["1"] = "010110010010111", ["2"] = "110001010100111", ["3"] = "110001010001110",
  ["4"] = "101101111001001", ["5"] = "111100110001110", ["6"] = "011100111101111", ["7"] = "111001010010010",
  ["8"] = "111101111101111", ["9"] = "111101111001110" }
local AVA = { "..RRRRRR..", ".RooEEEoR.", "RooEEEEEoR", "RooEEESSoR", "RoooESSooR",
              "RoooJJJooR", "RooJJJJJoR", "RoJKJJJKJR", ".RJKJJJKR.", "..RRRRRR.." }
local PLACE = { "FIRST", "SECOND", "THIRD", "FOURTH", "FIFTH", "SIXTH" }
local AMTS = { 1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 2500, 5000, 10000, 25000, 50000,
               100000, 250000, 500000, 1000000 }
local COUNT_MAIN, GATE, AFTER = 15, 3, 2.5   -- main event countdown, start gate, results after the 3rd finishes
local LPX = 2400                             -- race length in pixels

-- H is saved with the casino file
local H = { scr = "intro", ev = "single", pick = 1, amt = 100, phase = "idle", hist = {} }
local MV = nil         -- main event I'm in: { host, id, card, players, phase, left, me, heard, race }
local EVS = {}         -- main events heard about: addr -> { id, n, ready, phase, left, at }
local DR = { frame = 0, full = true }
local enter            -- forward (main event race start)

---------------------------------------------------------------- the race card
local function lcg(seed)
  local s = floor(seed) % 2147483647
  if s <= 0 then s = s + 2147483646 end
  return function() s = (s * 48271) % 2147483647; return (s - 1) / 2147483646 end
end
local function edge() return (R().hr and R().hr.edge) or 0.05 end

-- odds whose chances add up to 1 / (1 - house edge): a fair book plus the edge
local function genOdds(e)
  local target = 1 / (1 - e)
  local o = {}
  for i = 1, 6 do o[i] = 2 + floor(29 * math.random() ^ 0.8) end
  local caps = { [2] = math.random() < 0.2 and 0 or 1, [3] = 1, [4] = 1 }
  local function S() local s = 0; for i = 1, 6 do s = s + 1 / (o[i] + 1) end; return s end
  local function ok(i, v)
    local c = caps[v]
    if not c then return true end
    local n = 0
    for j = 1, 6 do if j ~= i and o[j] == v then n = n + 1 end end
    return n < c
  end
  for _ = 1, 600 do
    local s = S()
    if s < target then                    -- shorten a horse, favourites more likely
      local c, wt = {}, 0
      for i = 1, 6 do if o[i] > 2 and ok(i, o[i] - 1) then c[#c + 1] = i; wt = wt + 1 / o[i] end end
      if #c == 0 then break end
      local r, pick = math.random() * wt, c[#c]
      for _, i in ipairs(c) do r = r - 1 / o[i]; if r <= 0 then pick = i; break end end
      o[pick] = o[pick] - 1
    elseif s > target + 0.02 then         -- too generous to the house: lengthen one
      local c = {}
      for i = 1, 6 do if o[i] < 31 then c[#c + 1] = i end end
      if #c == 0 then break end
      local i = c[math.random(#c)]
      o[i] = o[i] + 1
    else break end
  end
  if S() < target - 1e-9 then return { 2, 3, 4, 5, 9, 14 } end   -- never give the player an edge
  for i = 6, 2, -1 do local j = math.random(i); o[i], o[j] = o[j], o[i] end
  return o
end

local function newCard()
  local c = { odds = genOdds(edge()), names = {}, coats = {}, id = newRid("H") }
  local used = {}
  for i = 1, 6 do
    local n
    repeat n = math.random(#NAMES) until not used[n]
    used[n] = true
    c.names[i], c.coats[i] = NAMES[n], math.random(#COATS)
  end
  return c
end

-- finishing order: winner drawn by chance 1/(odds+1), then 2nd from the rest, ...
local function drawOrder(odds)
  local left, order = { 1, 2, 3, 4, 5, 6 }, {}
  while #left > 0 do
    local tot = 0
    for _, i in ipairs(left) do tot = tot + 1 / (odds[i] + 1) end
    local r, k = math.random() * tot, #left
    for j, i in ipairs(left) do r = r - 1 / (odds[i] + 1); if r <= 0 then k = j; break end end
    order[#order + 1] = table.remove(left, k)
  end
  return order
end

-- every horse's path, worked out from the seed (same on every computer)
local function plan(order, seed)
  local rnd = lcg(seed)
  local P = { T = {}, a = {}, rank = {} }
  local t = 23 + rnd() * 4
  for k, i in ipairs(order) do
    P.rank[i] = k
    if k > 1 then t = t + 0.12 + rnd() ^ 1.6 * 1.1 end
    P.T[i] = t
    P.a[i] = { (rnd() - 0.5) * 0.08, (rnd() - 0.5) * 0.045, (rnd() - 0.5) * 0.03 }
  end
  return P
end
local TAU = 1.4
local function warp(t) return t - TAU * (1 - math.exp(-t / TAU)) end
-- fraction of the race covered by horse i at t seconds after the start (> 1 past the post)
local function frac(P, i, t)
  if t <= 0 then return 0 end
  local T = P.T[i]
  if t >= T then return 1 + (t - T) / T * 0.9 * math.exp(-(t - T) / 4) end
  local u = warp(t) / warp(T)
  local a = P.a[i]
  local pi = math.pi
  return u + a[1] * math.sin(pi * u) + a[2] * math.sin(2 * pi * u) + a[3] * math.sin(3 * pi * u)
end

---------------------------------------------------------------- helpers
local function oddsText(o) return o .. "/1" end
local function rc() return H.race end                       -- the race being shown / played
local function myHorse() return H.bet and H.bet.h end
local function busy() return H.phase == "betting" or H.phase == "wait" or H.phase == "run" end
local function ladder(v, d)
  local lo, hi = R().min, R().max
  local best = v
  if d > 0 then
    for _, a in ipairs(AMTS) do if a > v + 1e-9 then best = a; break end end
  else
    for i = #AMTS, 1, -1 do if AMTS[i] < v - 1e-9 then best = AMTS[i]; break end end
  end
  return max(lo, min(hi, best))
end

---------------------------------------------------------------- drawing kit
local function digit3(cv, s, x, y, col)
  for i = 1, #s do
    local g = DIG3[s:sub(i, i)]
    if g then
      for r = 0, 4 do for c = 0, 2 do
        if g:sub(r * 3 + c + 1, r * 3 + c + 1) == "1" then cset(cv, x + (i - 1) * 4 + c, y + r, col) end
      end end
    end
  end
end
local function palette(n, coat)
  local co = COATS[coat] or COATS[1]
  return { C = co[1], D = co[2], M = co[3], H = 0x1A1A1A, J = NUMC[n], K = SLEEVE[n], E = HELM[n],
           W = 0xEDEDE8, B = 0x141416, N = 0x101012, S = 0xE6B48C, R = NUMC[n], o = Q.inner }
end
local PALC = {}       -- palette letter -> byte
for _, ch in ipairs({ "C", "D", "M", "H", "J", "K", "E", "W", "B", "N", "S", "R", "o" }) do PALC[ch:byte()] = ch end
-- draw sprite frame f (1-4) of horse n with its top-left at (x, y); sc = scale, flip = face left
-- cut = { x0, y0, x1, y1 } part of the sprite to draw (default all); clip = function(px, py) -> bool
local function sprite(cv, f, n, coat, x, y, sc, flip, cut, clip)
  local s = FR[f]
  local pal = palette(n, coat)
  sc = sc or 1
  local x0, y0, x1, y1 = 0, 0, SW - 1, SH - 1
  if cut then x0, y0, x1, y1 = cut[1], cut[2], cut[3], cut[4] end
  local byte = string.byte
  for r = y0, y1 do
    local base = r * SW
    for c = x0, x1 do
      local ch = PALC[byte(s, base + c + 1)]
      if ch then
        local col = pal[ch]
        local cc = flip and (x1 - c) or (c - x0)
        local px, py = x + cc * sc, y + (r - y0) * sc
        for dy = 0, sc - 1 do for dx = 0, sc - 1 do
          if not clip or clip(px + dx, py + dy) then cset(cv, px + dx, py + dy, col) end
        end end
      end
    end
  end
  -- the number on the saddle cloth
  local cl = CLOTH[f]
  if cl[1] >= x0 and cl[1] + 4 <= x1 and cl[2] >= y0 and sc == 1 then
    local g = DIG3[tostring(n)]
    local left = flip and (x1 - cl[1] - 4) or (cl[1] - x0)
    for rr = 0, 4 do for cc = 0, 2 do
      if g:sub(rr * 3 + cc + 1, rr * 3 + cc + 1) == "1" then
        cset(cv, x + left + 1 + cc, y + cl[2] - y0 + 1 + rr, 0xFFFFFF)
      end
    end end
  end
end
-- the round jockey picture (10x10) with a ring in the horse's color
local function avatar(cv, n, coat, x, y)
  local pal = palette(n, coat)
  for r = 1, 10 do
    local row = AVA[r]
    for c = 1, 10 do
      local ch = row:sub(c, c)
      if ch ~= "." then cset(cv, x + c - 1, y + r - 1, pal[ch]) end
    end
  end
end
-- a colored diamond with the saddle number (7 wide, 7 tall)
local function diamond(cv, n, x, y)
  local col = NUMC[n]
  for r = 0, 8 do
    local w = 4 - math.abs(4 - r)
    for c = -w, w do cset(cv, x + 4 + c, y + r, col) end
  end
  local g = DIG3[tostring(n)]
  local dark = (n == 1 or n == 5 or n == 4) and 0x1A1A1A or 0xFFFFFF
  for rr = 0, 4 do for cc = 0, 2 do
    if g:sub(rr * 3 + cc + 1, rr * 3 + cc + 1) == "1" then cset(cv, x + 3 + cc, y + 2 + rr, dark) end
  end end
end
local function vgrad(x, y, w, h, c1, c2)
  for r = 0, h - 1 do fill(x, y + r, w, 1, lerp(c1, c2, h > 1 and r / (h - 1) or 0)) end
end
local function cgrad(cv, x, y, w, h, c1, c2)
  for r = 0, h - 1 do
    local col = lerp(c1, c2, h > 1 and r / (h - 1) or 0)
    for c = 0, w - 1 do cset(cv, x + c, y + r, col) end
  end
end
local function bigText(cv, s, cx, y, col, sx)
  sx = sx or 1
  bigDraw(cv, s, cx - floor(bigWidth(s, sx) / 2), y, sx, 1, col)
end
-- a GTA-style dark button (3 rows)
local function darkBtn(x, y, w, label, fn, hot, dis)
  local b = hot and Q.orange or (dis and 0x2A2A2E or 0x18181C)
  fill(x, y, w, 3, b)
  text(x, y, string.rep("▀", w), lerp(b, 0xFFFFFF, 0.12), b)
  textW(x, y + 1, w, spaced(label), dis and 0x6A6A70 or Q.white, b, "center")
  text(x, y + 2, string.rep("▄", w), lerp(b, 0x000000, 0.4), b)
  if fn and not dis then region(M.reg, x, y, w, 3, fn) end
end
local function balance() end      -- the casino header already shows your savings
local function toast(bgc)
  if H.toast then
    text(X0 + 1, AY, " " .. H.toast .. " ", Q.white, Q.black)
  end
end
-- the INSIDE TRACK sign
local function logo(x, y, w, bgc)
  fill(x, y, w, 3, bgc or Q.black)
  textW(x, y + 1, w, "I N S I D E   T R A C K", Q.yellow, bgc or Q.black, "center")
  textW(x, y + 2, w, "COMPUTERIZED BETTING", Q.red, bgc or Q.black, "center")
end

---------------------------------------------------------------- main event (network)
local function hsendR(to, kind, a, b, c) pcall(wlan.send, to, CONFIG.CASINO_PORT, "HR", kind, a, b, c) end
local function hbroad(kind, a, b, c) pcall(wlan.broadcast, CONFIG.CASINO_PORT, "HR", kind, a, b, c) end
local function readyCount(ps)
  local n = 0
  for _, p in pairs(ps or {}) do if p.r then n = n + 1 end end
  return n
end
local function isHost() return MV and MV.host == wlan.address end
local function mvState()
  local ps = {}
  for addr, p in pairs(MV.players) do ps[#ps + 1] = { a = addr, n = p.n, r = p.r and true or nil, h = p.h } end
  return { id = MV.id, card = MV.card, ps = ps, ph = MV.phase,
           left = MV.startAt and max(0, MV.startAt - computer.uptime()) or nil,
           race = MV.race and { order = MV.race.order, seed = MV.race.seed, ready = MV.race.ready,
                                el = computer.uptime() - MV.race.at } or nil }
end
local function mvSend()
  if not isHost() then return end
  local st = serialization.serialize(mvState())
  for addr in pairs(MV.players) do if addr ~= wlan.address then hsendR(addr, "ST", st) end end
  MV.sentAt = computer.uptime()
end
local function mvAnnounce()
  if isHost() and MV.phase ~= "race" then
    hbroad("EV", MV.id, readyCount(MV.players), MV.phase, MV.startAt and floor(MV.startAt - computer.uptime()) or -1)
    MV.castAt = computer.uptime()
  end
end

---------------------------------------------------------------- money
local function voidMine(why)
  if H.bet and H.rid and (H.phase == "betting" or H.phase == "wait") then
    settle(H.rid, "void", "VOID (" .. why .. ")", "")
  end
  H.bet, H.rid, H.seq = nil, nil, nil
  H.phase = "idle"
end

local function finish()
  local race = H.race
  if not race or not race.order then return end
  local winner = race.order[1]
  local b = H.bet
  local pay = 0
  if b then
    local place = 0
    for k, i in ipairs(race.order) do if i == b.h then place = k end end
    pay = (b.h == winner) and cents(b.a * (b.o + 1)) or 0
    if H.rid and H.phase ~= "done" then
      settle(H.rid, pay, string.format("#%d %s %s", b.h, (place == 1) and "WON" or ("placed " .. place), oddsText(b.o)),
        string.format("%s at %s, winner #%d", race.names[b.h], oddsText(b.o), winner))
    end
    H.toast = "Your horse placed " .. PLACE[place]:lower() .. "!" .. (pay > 0 and (" You win " .. money(pay) .. ".") or "")
    M.msg = pay > 0 and ("#" .. b.h .. " " .. race.names[b.h] .. " wins - you get " .. money(pay) .. "!")
      or ("#" .. winner .. " " .. race.names[winner] .. " wins. Your horse placed " .. PLACE[place]:lower() .. ".")
  else
    H.toast = "#" .. winner .. " " .. race.names[winner] .. " won the race."
  end
  H.res = { order = race.order, odds = race.odds, names = race.names, coats = race.coats, mine = b and b.h, pay = pay, bet = b and b.a }
  table.insert(H.hist, 1, { w = winner, o = race.odds[winner], n = race.names[winner] })
  while #H.hist > 8 do table.remove(H.hist) end
  H.phase, H.scr, H.bet, H.rid, H.seq = "done", "results", nil, nil, nil
  saveCas()
  DR.full = true
  redraw()
end

-- start showing a race whose order is known: t0 = uptime the gates open
local function startRace(order, seed, t0)
  H.race.order, H.race.seed = order, seed
  H.race.t0, H.race.real0 = t0, now() + (t0 - computer.uptime())
  H.phase = "run"
  H.watch = (H.bet == nil) or nil
  H.scr = "race"
  M.msg = H.bet and string.format("They're off! %s on #%d %s at %s.", dollars(H.bet.a), H.bet.h, H.race.names[H.bet.h], oddsText(H.bet.o))
    or "They're off! You're watching this race."
  DR.full, DR.frame = true, 0
  saveCas()
  redraw()
end

-- SINGLE EVENT: PLACE BET
local function placeSingle()
  if busy() then return end
  if not (R().hr and R().hr.on ~= false) then return sayDraw("Horse racing is closed by the house right now.") end
  local c = H.card
  if not c then return end
  local o = c.odds[H.pick]
  local rid = newRid("H")
  local seq, why = placeBet(rid, "hr", H.amt, "main", cents(H.amt * (o + 1)))
  if not seq then return sayDraw(why) end
  H.rid, H.seq, H.phase = rid, seq, "betting"
  H.bet = { h = H.pick, a = cents(H.amt), o = o }
  H.race = { odds = c.odds, names = c.names, coats = c.coats, ev = "single" }
  M.msg = "Bet " .. money(H.amt) .. " on #" .. H.pick .. " " .. c.names[H.pick] .. " sent to the house..."
  saveCas()
  redraw()
end

-- MAIN EVENT: PLACE BET (ready up)
local function placeMain()
  if busy() or not MV or not MV.card then return end
  if MV.phase == "race" then return sayDraw("This race is already running - wait for the next one.") end
  if not (R().hr and R().hr.on ~= false) then return sayDraw("Horse racing is closed by the house right now.") end
  local o = MV.card.odds[H.pick]
  local rid = newRid("H")
  local seq, why = placeBet(rid, "hr", H.amt, "main", cents(H.amt * (o + 1)))
  if not seq then return sayDraw(why) end
  H.rid, H.seq, H.phase = rid, seq, "betting"
  H.bet = { h = H.pick, a = cents(H.amt), o = o, ev = MV.id }
  H.race = { odds = MV.card.odds, names = MV.card.names, coats = MV.card.coats, ev = "main", id = MV.card.id }
  M.msg = "Bet " .. money(H.amt) .. " on #" .. H.pick .. " sent to the house..."
  saveCas()
  redraw()
end

local function onBet(rid, seq, ok, why)
  if H.rid ~= rid or H.phase ~= "betting" then return end
  if not ok then
    H.phase, H.bet, H.rid = "idle", nil, nil
    M.msg = "The house refused the bet: " .. tostring(why or "no reason given")
    saveCas()
    return redraw()
  end
  if H.race.ev == "single" then
    -- the result is decided now and saved before anything is shown
    local order = drawOrder(H.race.odds)
    H.card = nil
    H.phase = "run"
    startRace(order, math.random(1, 2147483646), computer.uptime() + GATE)
    M.msg = "Bet accepted - they're under starters orders!"
  else
    if not MV or MV.id ~= H.bet.ev or MV.phase == "race" then
      voidMine("the main event had already started")
      M.msg = "Too late for this race - your bet goes back to you."
    else
      H.phase = "wait"
      if isHost() then
        MV.players[wlan.address].r, MV.players[wlan.address].h = true, H.bet.h
        mvSend()
      else
        hsendR(MV.host, "RDY", MV.id, H.bet.h)
      end
      M.msg = "Bet accepted - waiting for the main event to start."
    end
  end
  saveCas()
  redraw()
end

---------------------------------------------------------------- main event: lobby control
local function leaveMain(silent)
  if not MV then return end
  if H.phase == "betting" or H.phase == "wait" then voidMine("left the main event") end
  if isHost() then
    for addr in pairs(MV.players) do if addr ~= wlan.address then hsendR(addr, "END", MV.id) end end
  else
    hsendR(MV.host, "LEAVE", MV.id)
  end
  MV = nil
  if not silent then H.scr = "intro"; DR.full = true end
  saveCas()
end

local function hostNew(keep)
  local players = keep or { [wlan.address] = { n = PLAYER_NAME, heard = computer.uptime() } }
  for _, p in pairs(players) do p.r, p.h = nil, nil end
  MV = { host = wlan.address, id = newRid("E"), card = newCard(), players = players, phase = "lobby", heard = computer.uptime() }
  mvAnnounce()
  mvSend()
end

-- JOIN MAIN EVENT on the intro screen
local function joinMain()
  if MV then H.scr, H.ev = "bet", "main"; DR.full = true; return redraw() end
  if busy() then return sayDraw("Finish the current race first.") end
  local best, bestAddr
  local up = computer.uptime()
  for addr, e in pairs(EVS) do
    if up - e.at < 8 and e.phase ~= "race" and (not best or e.n > best.n) then best, bestAddr = e, addr end
  end
  H.ev, H.scr, H.card = "main", "bet", nil
  DR.full = true
  if bestAddr then
    MV = { host = bestAddr, id = best.id, players = {}, phase = "join", heard = up }
    hsendR(bestAddr, "JOIN", best.id, PLAYER_NAME)
    M.msg = "Joining the main event..."
  else
    hostNew()
    M.msg = "You opened the main event - it starts once 2 players have a bet on it."
  end
  redraw()
end

-- host: a new race when the last one is over; the countdown; the start
local function hostTick()
  if not isHost() then return end
  local up = computer.uptime()
  for addr, p in pairs(MV.players) do
    if addr ~= wlan.address and up - (p.heard or up) > 30 then MV.players[addr] = nil; mvSend() end
  end
  if MV.phase == "lobby" or MV.phase == "count" then
    local n = readyCount(MV.players)
    if n >= 2 and MV.phase == "lobby" then MV.phase, MV.startAt = "count", up + COUNT_MAIN; mvSend()
    elseif n < 2 and MV.phase == "count" then MV.phase, MV.startAt = "lobby", nil; mvSend() end
    if MV.phase == "count" and up >= MV.startAt then
      local ready = {}
      for addr, p in pairs(MV.players) do if p.r then ready[#ready + 1] = addr end end
      MV.race = { order = drawOrder(MV.card.odds), seed = math.random(1, 2147483646), ready = ready, at = up + GATE }
      MV.phase, MV.startAt = "race", nil
      mvSend()
      enter({ order = MV.race.order, seed = MV.race.seed, ready = ready, el = -GATE })
    end
    if up - (MV.castAt or 0) >= 3 then mvAnnounce() end
  elseif MV.phase == "race" then
    local P = plan(MV.race.order, MV.race.seed)
    if up - MV.race.at > P.T[MV.race.order[3]] + AFTER + 8 then
      hostNew(MV.players)           -- next race, same players
    end
  end
  if up - (MV.sentAt or 0) >= 4 then mvSend() end
end

-- the main event's race begins (host and guests): only bets the host counted ride
enter = function(race)
  if not MV or not MV.card then return end
  if H.race and H.race.id == MV.card.id and H.race.order then return end    -- already in it
  if H.scr == "results" and H.phase ~= "wait" then return end               -- still looking at the last one
  local mine = false
  for _, a in ipairs(race.ready or {}) do if a == wlan.address then mine = true end end
  if H.phase == "betting" or (H.phase == "wait" and not mine) then
    voidMine("not in the race")
    M.msg = "The race started without your bet - it goes back to you."
  end
  if H.phase ~= "wait" then H.bet, H.rid = nil, nil end
  H.race = { odds = MV.card.odds, names = MV.card.names, coats = MV.card.coats, ev = "main", id = MV.card.id }
  startRace(race.order, race.seed, computer.uptime() - (race.el or 0))
end

-- a guest got the host's state
local function applyState(from, st)
  if not MV or MV.host ~= from or type(st) ~= "table" then return end
  local up = computer.uptime()
  MV.heard = up
  if st.id ~= MV.id then
    -- the host moved on to the next race
    if H.phase == "betting" or H.phase == "wait" then voidMine("missed the start") end
    MV.id = st.id
  end
  MV.card, MV.phase = st.card, st.ph
  MV.players = {}
  for _, p in ipairs(st.ps or {}) do MV.players[p.a] = { n = p.n, r = p.r, h = p.h } end
  MV.startAt = st.left and (up + st.left) or nil
  if st.race and st.ph == "race" then enter(st.race) end
  if H.scr == "bet" or H.scr == "intro" then redraw() end
end

local function onNet(from, dist, kind, a, b, c)
  local up = computer.uptime()
  if kind == "EV" then
    EVS[from] = { id = a, n = tonumber(b) or 0, phase = c, at = up }
    -- two hosts opened at the same moment: the one with the higher address joins the other
    if isHost() and from < wlan.address and MV.phase == "lobby" and readyCount(MV.players) == 0 then
      local alone = true
      for addr in pairs(MV.players) do if addr ~= wlan.address then alone = false end end
      if alone then
        MV = { host = from, id = a, players = {}, phase = "join", heard = up }
        hsendR(from, "JOIN", a, PLAYER_NAME)
      end
    end
    if visible() and M.tab == "hr" and H.scr == "intro" then redraw() end
  elseif kind == "FIND" then
    if isHost() then mvAnnounce() end
  elseif kind == "ST" then
    local ok, st = pcall(serialization.unserialize, a)
    if ok then applyState(from, st) end
  elseif kind == "END" then
    if MV and MV.host == from and not (H.phase == "run") then
      if H.phase == "betting" or H.phase == "wait" then voidMine("the host closed the event") end
      MV = nil
      if H.scr == "bet" and H.ev == "main" then H.scr = "intro" end
      M.msg = "The main event host left - any bet goes back to you."
      DR.full = true
      saveCas()
      redraw()
    end
  elseif isHost() and a == MV.id then
    local p = MV.players[from]
    if kind == "JOIN" then
      if MV.phase == "race" then hsendR(from, "ST", serialization.serialize(mvState())) end
      MV.players[from] = MV.players[from] or { n = tostring(b or "?") }
      MV.players[from].heard = up
      mvSend()
      if visible() and M.tab == "hr" then redraw() end
    elseif p then
      p.heard = up
      if kind == "RDY" then
        if MV.phase == "race" then hsendR(from, "ST", serialization.serialize(mvState()))
        else p.r, p.h = true, tonumber(b); mvSend() end
      elseif kind == "UNRDY" then p.r, p.h = nil, nil; mvSend()
      elseif kind == "LEAVE" then MV.players[from] = nil; mvSend()
      end
      if visible() and M.tab == "hr" then redraw() end
    end
  elseif kind == "ALIVE" and isHost() and MV.players[from] then
    MV.players[from].heard = up
  end
end

-- CANCEL on the main event bet screen while waiting: the bet comes back
local function unready()
  if H.phase ~= "wait" or not MV then return end
  if MV.phase == "race" then return end
  voidMine("cancelled")
  if isHost() then
    local me = MV.players[wlan.address]
    if me then me.r, me.h = nil, nil end
    mvSend()
  else hsendR(MV.host, "UNRDY", MV.id) end
  M.msg = "Bet cancelled - it goes back to your savings."
  saveCas()
  redraw()
end

---------------------------------------------------------------- screens
local SCR = {}

-- INTRO: main event (purple, left) | single event (orange, right)
function SCR.intro()
  local hw = floor(CW / 2)
  vgrad(X0, AY, hw, AH, Q.purple2, Q.purple)
  vgrad(X0 + hw, AY, CW - hw, AH, Q.orange2, Q.orange)
  local cv = newCanvas(CW, CPH, 0)
  local ch = CPH
  -- canvas covers rows AY+3 .. AY+32 (60 px): gradient again so it blends in
  for r = 0, ch - 1 do
    local f = (3 + floor(r / 2)) / (AH - 1)
    local lc, rc2 = lerp(Q.purple2, Q.purple, f), lerp(Q.orange2, Q.orange, f)
    local g, w = cv.g, cv.w
    for c = 1, hw do g[r * w + c] = lc end
    for c = hw + 1, w do g[r * w + c] = rc2 end
  end
  -- the ground both sides: a darker band + rail
  for r = ch - 14, ch - 1 do
    for c = 1, CW do cset(cv, c, r + 1, lerp(c <= hw and Q.purple or Q.orange, 0x000000, 0.25 + (r - ch + 14) * 0.02)) end
  end
  for c = 1, CW do cset(cv, c, ch - 15, c <= hw and lerp(Q.purple2, 0xFFFFFF, 0.25) or lerp(Q.orange2, 0xFFFFFF, 0.3)) end
  bigText(cv, "MAIN EVENT", floor(hw / 2) + 1, 3, Q.white, 1)
  bigText(cv, "SINGLE EVENT", hw + floor((CW - hw) / 2) + 1, 3, Q.white, 1)
  -- two horses each side (main event runs left, single event runs right)
  local fr = 1
  local clipL = function(px) return px <= hw end
  local clipR = function(px) return px > hw end
  sprite(cv, (fr % 4) + 1, 2, 3, floor(hw / 2) - 20, 16, 1, true, nil, clipL)
  sprite(cv, fr, 6, 1, floor(hw / 2) - 34, 24, 1, true, nil, clipL)
  sprite(cv, ((fr + 1) % 4) + 1, 3, 6, hw + floor((CW - hw) / 2) - 18, 16, 1, false, nil, clipR)
  sprite(cv, fr, 2, 2, hw + floor((CW - hw) / 2) - 6, 24, 1, false, nil, clipR)
  crender(cv, X0, AY + 3)
  -- titles under the big words
  local lrow = lerp(Q.purple2, Q.purple, 8 / (AH - 1))
  textW(X0, AY + 8, hw, "PLAY WITH OTHERS", Q.orange2, lrow, "center")
  textW(X0 + hw, AY + 8, CW - hw, "PLAY WITH YOURSELF", Q.yellow, lerp(Q.orange2, Q.orange, 8 / (AH - 1)), "center")
  logo(MID - 14, AY, 28)
  -- main event status box
  local up = computer.uptime()
  local ev, evN
  for _, e in pairs(EVS) do if up - e.at < 8 and e.phase ~= "race" then ev = e end end
  local by = AY + 27
  local bw = 30
  local bx = X0 + floor((hw - bw) / 2)
  fill(bx, by, bw, 4, Q.black)
  if MV and MV.phase == "count" and MV.startAt then
    textW(bx, by, bw, "EVENT STARTS IN", Q.yellow, Q.black, "center")
    local s = math.ceil(MV.startAt - up)
    local digits = string.format("%02d%02d", floor(s / 60), s % 60)
    local dx = bx + 5
    for i = 1, 4 do
      text(dx, by + 2, " " .. digits:sub(i, i) .. " ", Q.white, 0x2A2A30)
      dx = dx + (i == 2 and 6 or 4)
      if i == 2 then text(dx - 2, by + 2, ":", Q.white, Q.black) end
    end
  else
    local n = MV and readyCount(MV.players) or (ev and ev.n) or 0
    textW(bx, by, bw, (MV or ev) and "MAIN EVENT OPEN" or "NO EVENT RUNNING", Q.yellow, Q.black, "center")
    textW(bx, by + 2, bw, n .. " / 2 PLAYERS READY", Q.white, Q.black, "center")
  end
  -- buttons
  darkBtn(X0 + floor((hw - 30) / 2), AY + 32, 30, MV and "VIEW BET" or "JOIN EVENT", joinMain, true)
  darkBtn(MID - 9, AY + 32, 18, "RULES", function() HRC.rules() end)
  darkBtn(X0 + hw + floor((CW - hw - 30) / 2), AY + 32, 30, "PLACE BET", function()
    if busy() then return sayDraw("Finish the current race first.") end
    if MV then leaveMain(true) end
    H.ev, H.scr = "single", "bet"
    H.card = H.card or newCard()
    DR.full = true
    saveCas()
    redraw()
  end)
  toast()
  balance(lerp(Q.orange2, Q.orange, 0))
end

-- BET: the six horses on the left, your ticket on the right
function SCR.bet()
  local main = H.ev == "main"
  local c = main and MV and MV.card or H.card
  vgrad(X0, AY, CW, AH, Q.orange2, Q.orange)
  -- faint track shapes in the background
  for _, r in ipairs({ 30, 31, 33, 34, 36 }) do fill(X0, AY + r, CW, 1, lerp(Q.orange, 0x000000, 0.08 + (r - 30) * 0.01)) end
  local LX, LW = X0 + 3, 74
  local RX2, RW2 = X0 + 80, 59
  fill(LX, AY + 1, LW, 36, Q.panel)
  -- canvas for the list's pictures: logo letters, avatars, diamonds
  local cv = newCanvas(LW, 72, Q.panel)
  bigText(cv, "INSIDE TRACK", floor(LW / 2) + 1, 2, Q.yellow, 1)
  if c then
    for i = 1, 6 do
      local y = 12 + (i - 1) * 10
      local rb = (i == H.pick) and Q.sel or Q.row
      for r = 0, 7 do for x = 2, LW - 1 do cset(cv, x, y + r, rb) end end
      avatar(cv, i, c.coats[i], 3, y - 1)
      diamond(cv, i, LW - 12, y - 1)
    end
  end
  crender(cv, LX, AY + 1)
  textW(LX, AY + 6, LW, "COMPUTERIZED BETTING", Q.red, Q.panel, "center")
  if c then
    for i = 1, 6 do
      local y = AY + 1 + floor((12 + (i - 1) * 10) / 2)
      local rb = (i == H.pick) and Q.sel or Q.row
      textW(LX + 14, y + 1, 36, c.names[i]:upper(), Q.white, rb)
      textW(LX + 14, y + 2, 12, oddsText(c.odds[i]), (i == H.pick) and Q.yellow or Q.grey, rb)
      if i == H.pick then
        for yy = y, y + 3 do text(LX, yy, "▐", Q.yellow, Q.panel); text(LX + LW - 1, yy, "▌", Q.yellow, Q.panel) end
      end
      region(M.reg, LX + 1, y, LW - 2, 4, function()
        if busy() then return end
        H.pick = i; saveCas(); drawWindow()
      end)
    end
  else
    textW(LX, AY + 18, LW, "Waiting for the race card...", Q.grey, Q.panel, "center")
  end
  -- right: the ticket
  fill(RX2, AY + 1, RW2, 22, Q.panel)
  textW(RX2, AY + 2, RW2, spaced(main and "MAIN EVENT" or "SINGLE EVENT"), Q.yellow, Q.panel, "center")
  local sub
  local up = computer.uptime()
  if main then
    if not MV or MV.phase == "join" then sub = "CONNECTING TO THE HOST..."
    elseif MV.phase == "count" and MV.startAt then sub = string.format("EVENT STARTS IN 00:%02d", max(0, math.ceil(MV.startAt - up)))
    elseif MV.phase == "race" then sub = "RACE IN PROGRESS - NEXT RACE SOON"
    else sub = "STARTS WHEN 2 PLAYERS HAVE A BET  ·  " .. readyCount(MV.players) .. " READY" end
  else sub = "STARTS WHEN BET IS PLACED" end
  textW(RX2, AY + 3, RW2, sub, Q.white, Q.panel, "center")
  if c then
    local i = H.pick
    fill(RX2 + 2, AY + 5, RW2 - 4, 5, Q.sel)
    local cv2 = newCanvas(RW2 - 4, 10, Q.sel)
    avatar(cv2, i, c.coats[i], 2, 0)
    diamond(cv2, i, RW2 - 16, 0)
    crender(cv2, RX2 + 2, AY + 5)
    textW(RX2 + 15, AY + 6, 34, c.names[i]:upper(), Q.white, Q.sel)
    textW(RX2 + 15, AY + 8, 12, oddsText(c.odds[i]), Q.yellow, Q.sel)
    local o = c.odds[i]
    fill(RX2 + 2, AY + 11, RW2 - 4, 1, Q.black)
    textW(RX2 + 2, AY + 11, RW2 - 4, "CURRENT BALANCE   " .. money(ST.acct().cash), Q.white, Q.black, "center")
    -- amount selector
    fill(RX2 + 2, AY + 13, RW2 - 4, 3, Q.black)
    local lock = busy()
    text(RX2 + 5, AY + 14, "◄", lock and 0x555555 or Q.white, Q.black)
    text(RX2 + RW2 - 6, AY + 14, "►", lock and 0x555555 or Q.yellow, Q.black)
    local amtS = M.focus and (M.input .. "_") or dollars(H.bet and H.bet.a or H.amt)
    textW(RX2 + 9, AY + 14, RW2 - 18, spaced(amtS), Q.white, Q.black, "center")
    if not lock then
      region(M.reg, RX2 + 3, AY + 13, 6, 3, function() H.amt = ladder(H.amt, -1); saveCas(); drawWindow() end)
      region(M.reg, RX2 + RW2 - 9, AY + 13, 6, 3, function() H.amt = ladder(H.amt, 1); saveCas(); drawWindow() end)
      region(M.reg, RX2 + 12, AY + 13, RW2 - 24, 3, function() M.focus, M.input = true, ""; drawWindow() end)
    end
    textW(RX2 + 2, AY + 16, RW2 - 4, M.focus and "type an amount, Enter to set" or "click the amount to type one", Q.grey, Q.panel, "center")
    local pay = H.bet and cents(H.bet.a * (H.bet.o + 1)) or cents(H.amt * (o + 1))
    fill(RX2 + 2, AY + 18, RW2 - 4, 3, Q.black)
    textW(RX2 + 2, AY + 19, RW2 - 4, spaced("PAYOUT") .. "   " .. dollars(pay), Q.white, Q.black, "center")
  end
  -- buttons
  local placeL, placeFn, placeDis = "PLACE BET", main and placeMain or placeSingle, not online() or not c
  if H.phase == "betting" then placeL, placeDis = "SENDING BET...", true
  elseif H.phase == "wait" then placeL, placeDis = "BET PLACED - READY", true
  elseif main and MV and MV.phase == "race" then placeDis = true end
  darkBtn(RX2, AY + 24, RW2, placeL, placeFn, false, placeDis)
  local cancelL = (H.phase == "wait") and "CANCEL BET" or "BACK"
  darkBtn(RX2, AY + 28, RW2, cancelL, function()
    if H.phase == "wait" then unready()
    elseif H.phase == "betting" then return
    else
      if main then leaveMain(true) end
      H.scr = "intro"; M.focus = false; DR.full = true; saveCas(); redraw()
    end
  end, false, H.phase == "betting")
  -- main event: who's in
  if main and MV then
    fill(RX2, AY + 32, RW2, 5, Q.panel)
    text(RX2 + 2, AY + 32, "PLAYERS IN THIS EVENT", Q.yellow, Q.panel)
    local y = AY + 33
    local list = {}
    for addr, p in pairs(MV.players) do list[#list + 1] = p end
    table.sort(list, function(a, b) return tostring(a.n) < tostring(b.n) end)
    for i = 1, 4 do
      local p = list[i]
      if i == 4 and #list > 4 then p = nil end
      textW(RX2 + 2, y + i - 1, RW2 - 4, p and ((p.r and "✓ " or "· ") .. p.n .. (p.r and "   ready" or "   choosing...")) or "",
        p and (p.r and C.green or Q.grey) or Q.grey, Q.panel)
    end
    if #list > 4 then textW(RX2 + 2, AY + 36, RW2 - 4, "+ " .. (#list - 3) .. " more", Q.grey, Q.panel) end
  end
  toast()
  balance(Q.orange2)
end

-- RACE ---------------------------------------------------------------
local BG                          -- the static part of the race canvas
local function raceBG()
  if BG and BG.w == CW then return BG end
  BG = { w = CW, g = {} }
  local g = BG.g
  for y = 0, CPH - 1 do
    local col
    if y < 2 then col = Q.hedge2
    elseif y < 4 then col = Q.rail
    elseif y < 12 then col = (y % 2 == 0) and Q.hedge or Q.hedge2
    else col = (floor((y - 12) / 6) % 2 == 0) and Q.grass or Q.grass2 end
    for x = 1, CW do g[y * CW + x] = col end
  end
  return BG
end

local function standings(P, t)
  local list = {}
  for i = 1, 6 do list[i] = { i = i, f = frac(P, i, t) } end
  table.sort(list, function(a, b) if a.f ~= b.f then return a.f > b.f end return a.i < b.i end)
  return list
end

local function drawHUD(P, t, st)
  local race = H.race
  -- center: who is where (leader on the right), odds under each, progress bar
  local bx, bw = X0 + 47, 60
  local cv = newCanvas(bw, 12, Q.navy)
  for k = 1, 6 do
    local e = st[7 - k]                      -- 6th place on the left ... leader on the right
    avatar(cv, e.i, race.coats[e.i], 1 + (k - 1) * 10, 2)
  end
  crender(cv, bx, AY + 1)
  for k = 1, 6 do
    local e = st[7 - k]
    textW(bx + (k - 1) * 10, AY + 7, 10, oddsText(race.odds[e.i]), Q.white, Q.navy, "center")
    text(bx + (k - 1) * 10 + 8, AY + 1, e.i == myHorse() and "★" or " ", Q.yellow, Q.navy)
  end
  -- progress (the leader)
  local lead = math.min(1, st[1].f)
  local pw = bw - 4
  local px = floor(lead * (pw - 1) + 0.5)
  text(bx + 2, AY + 8, string.rep("━", pw), Q.red, Q.navy)
  text(bx + 2 + px, AY + 8, "♞", Q.white, Q.navy)
  -- red tag: your horse (or the leader)
  local tagH = myHorse() or st[1].i
  local tag = " #" .. tagH .. " " .. race.names[tagH]:upper() .. " "
  local tw = unicode.len(tag)
  fill(bx, AY, bw, 1, Q.navy)
  text(bx + floor((bw - tw) / 2), AY, tag, Q.white, Q.red)
end

local function drawRaceStatic()
  -- sky, distant field, water, near field (behind the sign boxes)
  vgrad(X0, AY, CW, 3, Q.sky2, Q.sky)
  fill(X0, AY + 3, CW, 2, Q.far)
  fill(X0, AY + 5, CW, 1, Q.water)
  fill(X0, AY + 6, CW, 2, Q.near)
  -- left sign: LYMANOS CASINO
  local lx, lw = X0 + 1, 45
  fill(lx, AY + 1, lw, 7, Q.navy)
  local cv = newCanvas(lw, 10, Q.navy)
  bigText(cv, "LYMANOS", floor(lw / 2) + 1, 2, Q.white, 1)
  crender(cv, lx, AY + 1)
  textW(lx, AY + 6, lw, "C A S I N O   &   R E S O R T", Q.white, Q.navy, "center")
  -- right sign
  logo(X0 + 108, AY + 2, 32, Q.navy)
  fill(X0 + 108, AY + 1, 32, 1, Q.navy); fill(X0 + 108, AY + 5, 32, 3, Q.navy)
  fill(X0 + 47, AY, 60, 9, Q.navy)
end

local function drawRace()
  local race = H.race
  if not race or not race.order then return end
  local up = computer.uptime()
  local t = up - race.t0
  local P = DR.plan
  if not P or DR.planFor ~= race.seed then P = plan(race.order, race.seed); DR.plan, DR.planFor = P, race.seed end
  if DR.full then drawRaceStatic(); DR.full = false end
  local st = standings(P, t)
  -- camera: the leader 70% across the screen
  local lead = st[1].f
  local cam = lead * LPX - CW * 0.70
  local bg = raceBG()
  local cv = newCanvas(1, 1, 0)
  cv.w, cv.h = CW, CPH
  local g, bgg = cv.g, bg.g
  for k = 1, CW * CPH do g[k] = bgg[k] end
  -- rail posts every 32 px, a furlong pole every 400 px, the finish post
  local c0 = floor(cam)
  local first = c0 - (c0 % 32) + 32
  for wx = first, c0 + CW, 32 do
    local x = wx - c0
    for y = 4, 11 do cset(cv, x, y, Q.rail) end
  end
  local fx = LPX - c0
  if fx >= -4 and fx <= CW + 4 then
    for y = 0, CPH - 1 do
      cset(cv, fx, y, (floor(y / 3) % 2 == 0) and 0xFFFFFF or Q.red)
      cset(cv, fx + 1, y, (floor(y / 3) % 2 == 0) and Q.red or 0xFFFFFF)
    end
  end
  -- horses, back lane first
  for i = 1, 6 do
    local f = frac(P, i, t)
    local x = floor(f * LPX - c0 + 0.5) - SW + 6
    local y = 6 + (i - 1) * 6
    local fi = 1
    if t > 0 then fi = 1 + (floor(t * 10 + i * 1.7) % 4) else fi = 2 end
    if x > -SW and x < CW + 1 then sprite(cv, fi, i, race.coats[i], x, y) end
  end
  if t < 0 then          -- the starter's countdown, big, over the track
    local s = tostring(math.ceil(-t))
    bigDraw(cv, s, 31, 20, 3, 3, 0x000000)
    bigDraw(cv, s, 30, 19, 3, 3, Q.white)
  end
  crender(cv, X0, CY)
  drawHUD(P, t, st)
  balance(Q.sky2)
  if H.bet then
    text(X0 + 1, AY, " YOUR BET " .. dollars(H.bet.a) .. " ON #" .. H.bet.h .. " AT " .. oddsText(H.bet.o) .. " ", Q.white, Q.black)
  elseif H.watch then
    text(X0 + 1, AY, " WATCHING - NO BET ON THIS RACE ", Q.white, Q.black)
  end
end

-- RESULTS: 2nd | 1st | 3rd cards
local MEDAL = { Q.gold, Q.silver, Q.bronze }
local function card(cv, ox, k, res, w, big)
  local i = res.order[k]
  local cx = ox + floor(w / 2)
  local cy = 17
  local r = 14
  local metal = MEDAL[k]
  -- wreath: leaves around the circle
  for a = 0, 359, 8 do
    local rad = math.rad(a)
    local lx, ly = cx + math.cos(rad) * (r + 2), cy + math.sin(rad) * (r + 2)
    if a < 70 or a > 110 then
      cset(cv, floor(lx + 0.5), floor(ly + 0.5), metal)
      cset(cv, floor(lx + math.cos(rad + 0.6) * 1.5 + 0.5), floor(ly + math.sin(rad + 0.6) * 1.5 + 0.5), lerp(metal, 0x000000, 0.35))
    end
  end
  -- ring + light inside
  for y = -r - 1, r + 1 do for x = -r - 1, r + 1 do
    local d = math.sqrt(x * x + y * y)
    if d <= r - 1.5 then cset(cv, cx + x, cy + y, lerp(0xFFFFFF, Q.inner, (y + r) / (2 * r)))
    elseif d <= r + 0.5 then cset(cv, cx + x, cy + y, NUMC[i]) end
  end end
  -- the horse and its jockey inside the circle
  local clip = function(px, py) local dx, dy = px - cx, py - cy; return dx * dx + dy * dy <= (r - 1.5) ^ 2 end
  sprite(cv, 1, i, res.coats[i], cx - 27, cy - 10, 1, false, nil, clip)
  diamond(cv, i, cx - 4, cy + r - 4)
end

function SCR.results()
  local res = H.res
  vgrad(X0, AY, CW, AH, Q.orange, Q.orange2)
  if not res then return end
  -- RESULTS sign
  local sx, sw = MID - 23, 46
  fill(sx, AY, sw, 5, Q.black)
  local cvs = newCanvas(sw, 10, Q.black)
  bigText(cvs, "RESULTS", floor(sw / 2) + 1, 2, Q.yellow, 1)
  crender(cvs, sx, AY)
  -- cards: x, width, top, bottom, place
  local cards = { { X0 + 8, 40, AY + 7, AY + 32, 2 }, { MID - 22, 44, AY + 5, AY + 33, 1 }, { X1 - 47, 40, AY + 7, AY + 32, 3 } }
  for _, cd in ipairs(cards) do
    local x, w, top, bot, k = cd[1], cd[2], cd[3], cd[4], cd[5]
    local metal = MEDAL[k]
    fill(x, top, w, bot - top + 1, Q.black)
    text(x, top, "▛" .. string.rep("▀", w - 2) .. "▜", metal, Q.black)
    for y = top + 1, bot - 1 do text(x, y, "▌", metal, Q.black); text(x + w - 1, y, "▐", metal, Q.black) end
    text(x, bot, "▙" .. string.rep("▄", w - 2) .. "▟", metal, Q.black)
    local cv = newCanvas(w - 2, 36, Q.black)
    card(cv, 1, k, res, w - 2, k == 1)
    crender(cv, x + 1, top + 1)
    local i = res.order[k]
    local nm = spaced(res.names[i]:upper())
    if unicode.len(nm) > w - 4 then nm = res.names[i]:upper() end
    textW(x + 1, top + 19, w - 2, nm, Q.white, Q.black, "center")
    local cvp = newCanvas(w - 2, 8, 0x1C1C24)
    bigText(cvp, ({ "1ST", "2ND", "3RD" })[k], floor((w - 2) / 2) + 1, 1, metal, 1)
    crender(cvp, x + 1, top + 20)
    textW(x + 3, bot - 1, 10, oddsText(res.odds[i]), Q.white, Q.black)
    if res.mine == i and res.pay and res.pay > 0 then
      textW(x + 12, bot - 1, w - 15, "+ " .. dollars(res.pay), Q.gold, Q.black, "right")
    elseif res.mine == i then
      textW(x + 12, bot - 1, w - 15, "YOUR HORSE", Q.yellow, Q.black, "right")
    end
  end
  -- your horse (if it isn't on a card)
  if res.mine then
    local place
    for k, i in ipairs(res.order) do if i == res.mine then place = k end end
    if place and place > 3 then
      textW(X0, AY + 34, CW, "Your horse #" .. res.mine .. " " .. res.names[res.mine] .. " (" .. oddsText(res.odds[res.mine])
        .. ") finished " .. PLACE[place]:lower() .. ".", Q.white, Q.orange2, "center")
    end
  end
  darkBtn(MID - 20, AY + 35, 40, "BET AGAIN", function()
    H.scr = "bet"
    if H.ev ~= "main" or not MV then H.ev, H.card = "single", newCard() end
    H.phase = "idle"
    DR.full = true
    saveCas()
    redraw()
  end)
  smallBtn(MID + 24, AY + 36, " MENU ", function() H.scr, H.phase = "intro", "idle"; DR.full = true; saveCas(); redraw() end)
  toast()
  balance(Q.orange)
end

local function draw()
  if H.scr == "race" and H.race and H.race.order then DR.full = true; drawRace()
  elseif H.scr == "results" then SCR.results()
  elseif H.scr == "bet" then SCR.bet()
  else SCR.intro() end
end

---------------------------------------------------------------- clock
local function pump()
  if H.scr == "race" and H.race and H.race.order and (H.phase == "run") then
    local up = computer.uptime()
    local t = up - H.race.t0
    local P = DR.plan
    if not P or DR.planFor ~= H.race.seed then P = plan(H.race.order, H.race.seed); DR.plan, DR.planFor = P, H.race.seed end
    if t > P.T[H.race.order[3]] + AFTER then
      H.watch = nil
      finish()
      return true
    end
    if up - DR.frame >= 0.1 then
      DR.frame = up
      if visible() and M.tab == "hr" then drawRace() end
    end
    return true
  end
  return false
end

local function tick()
  local up = computer.uptime()
  if MV then
    if isHost() then hostTick()
    else
      if up - (MV.aliveAt or 0) >= 5 then MV.aliveAt = up; hsendR(MV.host, "ALIVE", MV.id) end
      if up - (MV.heard or up) > 20 and H.phase ~= "run" then
        if H.phase == "betting" or H.phase == "wait" then voidMine("lost the main event host") end
        MV = nil
        if H.scr == "bet" and H.ev == "main" then H.scr = "intro" end
        M.msg = "Lost the main event host - any bet goes back to you."
        DR.full = true
        saveCas()
        redraw()
      end
    end
  end
  if visible() and M.tab == "hr" and (H.scr == "intro" or H.scr == "bet") and up - (DR.slow or 0) >= 1 then
    DR.slow = up
    drawWindow()
  end
  if M.tab == "hr" and visible() and H.scr == "intro" and not MV and up - (DR.find or 0) >= 10 then
    DR.find = up
    hbroad("FIND")
  end
end

local function rules()
  local e = edge()
  dialog("Inside Track - Rules", {
    "Pick one of six horses and bet on it to win. Odds run from 2/1 to 31/1;",
    "a winning bet pays the bet times the odds plus the bet back ($100 at 28/1 = $2,900).",
    "Only the winner pays. Shorter odds win more often: a horse at n/1 wins with a",
    string.format("chance in proportion to 1/(n+1), set so every horse has the same %.1f%% house edge.", e * 100),
    "SINGLE EVENT: your own race, run as soon as the house accepts your bet.",
    "MAIN EVENT: shared with other Lymanos players in range. It starts " .. COUNT_MAIN .. " s after",
    "at least two players have a bet on it; others in the event watch the same race.",
    "Bets go to the house like every casino game; winnings come back after the race.",
  }, { { "OK" } })
end

return {
  state = function() local s = {}; for k, v in pairs(H) do s[k] = v end; s.card = H.card; return s end,
  setState = function(t)
    if type(t) ~= "table" then return end
    H = t
    H.hist = H.hist or {}
    H.scr, H.phase = H.scr or "intro", H.phase or "idle"
    H.pick, H.amt = H.pick or 1, H.amt or 100
  end,
  owns = function(rid) return H.rid == rid and H.phase == "betting" end,
  rid = function() return (H.phase == "betting" or H.phase == "wait" or H.phase == "run") and H.rid or nil end,
  onBet = onBet, draw = draw, pump = pump, tick = tick, onNet = onNet, rules = rules,
  place = function() if H.scr == "bet" then if H.ev == "main" then placeMain() else placeSingle() end end end,
  setAmt = function(v) H.amt = max(0, v) end, amt = function() return H.amt end,
  busy = function() return busy() or (MV ~= nil and isHost() and next(MV.players, next(MV.players)) ~= nil) end,
  fast = function() return H.scr == "race" and H.phase == "run" end,
  leave = function() leaveMain(false) end,
  -- after a restart: a race that was decided finishes now; a main-event bet that
  -- was waiting goes back (the event didn't survive the restart)
  resume = function()
    MV = nil
    if H.phase == "run" and H.race and H.race.order then
      if H.watch then H.phase, H.scr, H.watch = "idle", "intro", nil else finish() end
    elseif H.phase == "betting" then
      -- a single-event bet carries on when the house answers; a main-event bet goes back then
      local st = betState(H.rid, H.seq)
      if st ~= "w" then onBet(H.rid, H.seq, st == "ok", "refused") end
    elseif H.phase == "wait" then
      voidMine("restarted before the main event")
    elseif H.phase == "watch" then H.phase = "idle" end
    if H.scr == "race" and H.phase ~= "run" then H.scr = H.res and "results" or "intro" end
    if H.ev == "main" and H.scr == "bet" then H.scr = "intro" end
  end,
}
end)()

---------------------------------------------------------------- sportsbook
-- NFL, NBA and NHL lines from ESPN's public scoreboard (no key needed):
-- moneyline, point spread and total, as straight bets or a parlay. The bet
-- goes to the house like every casino game and stays open until ESPN marks the
-- games final; then Lymanos grades it and the house pays it (or keeps it).
-- Lines are ESPN's (usually DraftKings'). A game locks a minute before the start.
SBK = (function()
local LEAGUES = {
  { id = "nfl", name = "NFL", path = "football/nfl", per = 4, week = true },
  { id = "nba", name = "NBA", path = "basketball/nba", per = 4 },
  { id = "nhl", name = "NHL", path = "hockey/nhl", per = 3 },
}
local LG = {}
for _, l in ipairs(LEAGUES) do LG[l.id] = l end
local K = {          -- DraftKings-like dark theme
  bg = 0x161616, head = 0x101010, panel = 0x1F1F1F, row = 0x262626, btn = 0x333333, btn2 = 0x3D3D3D,
  green = 0x53D337, green2 = 0x2F7A20, white = 0xF2F2F2, dim = 0x9C9C9C, dim2 = 0x6A6A6A, dark = 0x0C0C0C,
  red = 0xE5483D, orange = 0xF58220, yellow = 0xF2C230, line = 0x333333, card = 0x242424, live = 0xFF3B30,
}
local SEP = "·"
-- saved: settings, the bet slip, open bets and recent results
local S = { lg = "nfl", view = "lines", amt = 10, mode = "parlay", slip = {}, bets = {}, hist = {}, filter = "open" }
local GAMES = { nfl = {}, nba = {}, nhl = {} }   -- league -> { [event id] = game }
local NET = { at = {}, busy = {}, err = {}, ok = {}, last = nil }
-- each panel keeps its own click regions so it can be redrawn alone (scrolling
-- redraws only the list, never the whole window)
local V = { scroll = 0, bscroll = 0, max = 0, bmax = 0, nreg = {}, lreg = {}, sreg = {}, dirty = {}, lastPart = 0, sig = {} }
local MAXBETS = 40          -- open bets kept at once

---------------------------------------------------------------- odds math
local function decOf(od) if od >= 0 then return 1 + od / 100 end return 1 + 100 / -od end
local function amerOf(d)
  if d >= 2 then return floor((d - 1) * 100 + 0.5) end
  return -floor(100 / (d - 1) + 0.5)
end
local function fmtOd(od)
  if not od then return "—" end
  if od == 100 then return "+100" end
  return od > 0 and ("+" .. od) or tostring(od)
end
local function fmtLn(x)
  if not x then return "—" end
  if math.abs(x) < 1e-9 then return "PK" end
  local s = (x == floor(x)) and string.format("%d", x) or string.format("%.1f", x)
  return x > 0 and ("+" .. s) or s
end
local function fmtTot(x)
  if not x then return "—" end
  return (x == floor(x)) and string.format("%d", x) or string.format("%.1f", x)
end
-- "+124", "-198", "EVEN", 145 -> number; "OFF", "" -> nil
local function amOdds(v)
  if v == nil then return nil end
  if type(v) == "number" then return (math.abs(v) >= 100) and floor(v + 0.5) or nil end
  v = tostring(v):upper()
  if v == "EVEN" or v == "EV" then return 100 end
  local n = tonumber((v:gsub("^%+", "")))
  if n and math.abs(n) >= 100 then return floor(n + 0.5) end
  return nil
end
local function lineNum(v)
  if v == nil then return nil end
  v = tostring(v):lower():gsub("^[ou]", "")
  if v == "pk" or v == "even" then return 0 end
  return tonumber((v:gsub("^%+", "")))
end

---------------------------------------------------------------- time
local function isoTime(s)        -- "2026-11-22T18:00Z" -> epoch (UTC)
  local y, mo, d, h, mi = (s or ""):match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+)")
  if not y then return nil end
  return daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60
end
local function ymd(t) local e = toEastern(t); return string.format("%04d%02d%02d", e.year, e.month, e.day) end
local function clock(t) local e = toEastern(t); local h, ap = h12(e); return string.format("%d:%02d %s", h, e.min, ap) end
local MON = { "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC" }
local function dayHead(t)
  local e = toEastern(t)
  local d = e.day
  local suf = (d % 10 == 1 and d ~= 11) and "ST" or (d % 10 == 2 and d ~= 12) and "ND" or (d % 10 == 3 and d ~= 13) and "RD" or "TH"
  return string.format("%s %s %d%s %d", e.wday:upper(), MON[e.month], d, suf, e.year)
end
local function shortDay(t) local e = toEastern(t); return e.wday .. " " .. clock(t) end

---------------------------------------------------------------- ESPN scoreboard parsing
-- The scoreboard JSON is big, so it is read piece by piece: every event starts
-- with its "uid":"s:..~l:..~e:<id>"; one event at a time is cut out and read.
local MARK = '"uid":"s:%d+~l:%d+~e:%d+"'
local function grab(s, key) return s:match('"' .. key .. '":%s*"?([^",}%]]+)') end

local function team(seg, side)
  local p = seg:find('"homeAway":"' .. side .. '"', 1, true)
  if not p then return nil end
  local sub = seg:sub(p)
  local q = sub:find('"homeAway":"', 14, true)
  if q then sub = sub:sub(1, q - 1) end
  local c = { ab = sub:match('"abbreviation":"([^"]+)"'), nm = sub:match('"name":"([^"]+)"'),
              loc = sub:match('"location":"([^"]+)"'), sc = tonumber(sub:match('"score":"(%d+)"')), ls = {} }
  local lsb = sub:match('"linescores":(%b[])')
  if lsb then for v in lsb:gmatch('"value":%s*(%-?[%d%.]+)') do c.ls[#c.ls + 1] = floor(tonumber(v) + 0.5) end end
  local rb = sub:match('"records":(%b[])')
  if rb then c.rec = rb:match('"summary":"([^"]+)"') end
  if not c.ab then return nil end
  return c
end

-- newer ESPN odds layout: { home = { close = { odds = "-198", line = "-3.5" } } }
local function side3(block, side, field)
  local sb = block and block:match('"' .. side .. '":(%b{})')
  if not sb then return nil end
  for _, w in ipairs({ "close", "current", "open" }) do
    local wb = sb:match('"' .. w .. '":(%b{})')
    local v = wb and grab(wb, field)
    if v then return v end
  end
  return grab(sb, field)
end

local function odds(seg)
  local op = seg:find('"odds":[', 1, true)
  if not op then return nil end
  local arr = seg:match("%b[]", op + 7)
  local o = arr and arr:match("%b{}")
  if not o then return nil end
  local O = { prov = (o:match('"provider":(%b{})') or ""):match('"name":"([^"]+)"'), det = o:match('"details":"([^"]*)"') }
  O.tot = tonumber(o:match('"overUnder":%s*(%-?[%d%.]+)'))
  O.spH = tonumber(o:match('"spread":%s*(%-?[%d%.]+)'))
  local aw, hm = o:match('"awayTeamOdds":(%b{})'), o:match('"homeTeamOdds":(%b{})')
  O.mlA = aw and amOdds(tonumber(aw:match('"moneyLine":%s*(%-?[%d%.]+)')))
  O.mlH = hm and amOdds(tonumber(hm:match('"moneyLine":%s*(%-?[%d%.]+)')))
  O.spAo = aw and amOdds(tonumber(aw:match('"spreadOdds":%s*(%-?[%d%.]+)')))
  O.spHo = hm and amOdds(tonumber(hm:match('"spreadOdds":%s*(%-?[%d%.]+)')))
  O.ovO = amOdds(tonumber(o:match('"overOdds":%s*(%-?[%d%.]+)')))
  O.unO = amOdds(tonumber(o:match('"underOdds":%s*(%-?[%d%.]+)')))
  -- the newer blocks win: they carry the current line
  local ml, ps, tt = o:match('"moneyline":(%b{})'), o:match('"pointSpread":(%b{})'), o:match('"total":(%b{})')
  if ml then
    O.mlH = amOdds(side3(ml, "home", "odds")) or O.mlH
    O.mlA = amOdds(side3(ml, "away", "odds")) or O.mlA
  end
  if ps then
    local hl = lineNum(side3(ps, "home", "line"))
    if hl then O.spH = hl end
    O.spHo = amOdds(side3(ps, "home", "odds")) or O.spHo
    O.spAo = amOdds(side3(ps, "away", "odds")) or O.spAo
  end
  if tt then
    local tl = lineNum(side3(tt, "over", "line"))
    if tl and tl > 0 then O.tot = tl end
    O.ovO = amOdds(side3(tt, "over", "odds")) or O.ovO
    O.unO = amOdds(side3(tt, "under", "odds")) or O.unO
  end
  -- a line with no price is quoted at the standard -110
  if O.spH then O.spHo, O.spAo = O.spHo or -110, O.spAo or -110 end
  if O.tot and O.tot > 0 then O.ovO, O.unO = O.ovO or -110, O.unO or -110 else O.tot = nil end
  return O
end

local function parseEvent(seg, lg)
  local id = seg:match('"uid":"s:%d+~l:%d+~e:(%d+)"')
  if not id then return end
  local g = { id = id, lg = lg, t = isoTime(seg:match('"date":"([^"]+)"')), short = seg:match('"shortName":"([^"]*)"') }
  for st in seg:gmatch('"state":"(%a+)"') do
    if st == "pre" or st == "in" or st == "post" then g.st = st; break end
  end
  g.done = seg:match('"completed":%s*(%a+)') == "true"
  g.det = seg:match('"shortDetail":"([^"]*)"')
  g.sname = seg:match('"name":"(STATUS_[%u_]+)"')
  g.home, g.away = team(seg, "home"), team(seg, "away")
  if not (g.t and g.st and g.home and g.away) then return end
  g.o = odds(seg)
  g.seen = now()
  GAMES[lg][id] = g
  return g
end

-- feeding the HTTP pump: cut the stream at each event's start
local function parseSafe(seg, lg)
  local ok, g = pcall(parseEvent, seg, lg)
  return ok and g
end
local function feed(cur, chunk)
  local old = #cur.buf
  local b = cur.buf .. chunk
  if not cur.inEv then
    local s1 = b:find(MARK, max(1, old - 60))
    if not s1 then cur.buf = b:sub(-300); return end
    b, old, cur.inEv = b:sub(s1), 0, true
  end
  -- the buffer starts at an event; look for the next one only in the new text
  local from = max(13, old - 60)
  while true do
    local s2 = b:find(MARK, from)
    if not s2 then break end
    if parseSafe(b:sub(1, s2 - 1), cur.lg) then cur.n = cur.n + 1 end
    b = b:sub(s2)
    from = 13
  end
  cur.buf = b
end

local gradeAll, drawAll, mark    -- below
-- a short fingerprint of a league's board: redraw only when something changed
local function boardSig(lg)
  local t = {}
  for id, g in pairs(GAMES[lg]) do
    local o = g.o or {}
    t[#t + 1] = table.concat({ id, g.st or "", g.det or "", g.away.sc or "", g.home.sc or "", o.mlH or "", o.mlA or "",
                               o.spH or "", o.spHo or "", o.spAo or "", o.tot or "", o.ovO or "", o.unO or "" }, ",")
  end
  table.sort(t)
  return table.concat(t, ";")
end
local function fetchDone(cur, err)
  if cur.inEv and cur.buf:find(MARK) and parseSafe(cur.buf, cur.lg) then cur.n = cur.n + 1 end
  cur.buf = ""
  NET.busy[cur.fk] = nil
  NET.err[cur.fk] = err
  if not err then NET.ok[cur.fk] = computer.uptime(); NET.last = now() end
  -- forget games that started over 3 days ago and aren't in a bet
  local keep = {}
  for _, B in ipairs(S.bets) do for _, L in ipairs(B.legs) do keep[L.ev] = true end end
  for _, tbl in pairs(GAMES) do
    for id, g in pairs(tbl) do
      if not keep[id] and ((g.t or 0) < now() - 3 * 86400 or g.st == "post") then tbl[id] = nil end
    end
  end
  gradeAll()
  mark("nav")
  local sg = boardSig(cur.lg)
  if sg ~= V.sig[cur.lg] then
    V.sig[cur.lg] = sg
    if S.view == "mybets" or cur.lg == S.lg then mark("list", "slip") end
  end
  if S.view == "mybets" then mark("list") end
end

-- ask ESPN (through the Brokerage's HTTP queue); day = "YYYYMMDD" or nil (the current slate)
local function fetch(lg, day, front)
  if not ST.hasInternet() then return false end
  local fk = lg .. ":" .. (day or "now")
  -- a download that never came back (over 2 minutes) doesn't block new ones
  if NET.busy[fk] and computer.uptime() - (NET.at[fk] or 0) < 120 then return false end
  NET.busy[fk], NET.at[fk] = true, computer.uptime()
  ST.fetch({ key = "#sb:" .. fk, kind = "sb", fk = fk, lg = lg, buf = "", n = 0, timeout = 90,
             url = "https://site.api.espn.com/apis/site/v2/sports/" .. LG[lg].path .. "/scoreboard" .. (day and ("?dates=" .. day) or ""),
             feed = feed, done = fetchDone }, front)       -- front: ahead of the Brokerage's stock quotes
  return true
end
-- the days a league's board is made of: NFL = this week ("now"), NBA/NHL = today
-- and tomorrow, plus yesterday while one of its games isn't final yet (late games)
local function boardDays(lg)
  if LG[lg].week then return { "now" } end
  local t = now()
  local days, y = { ymd(t), ymd(t + 86400) }, ymd(t - 86400)
  for _, g in pairs(GAMES[lg]) do
    if g.st ~= "post" and ymd(g.t) == y then table.insert(days, 1, y); break end
  end
  return days
end
local function fetchBoard(lg, force)
  local up = computer.uptime()
  for _, d in ipairs(boardDays(lg)) do
    local fk = lg .. ":" .. d
    if force or up - (NET.at[fk] or -1e9) >= 90 then fetch(lg, d ~= "now" and d or nil, true) end
  end
end

---------------------------------------------------------------- grading
-- "W", "L", "P" (push / no action) or nil (not decided yet)
local function gradeLeg(L, g)
  if not g then return nil end
  if g.st == "post" and not g.done then
    local n = g.sname or ""
    if n:find("POSTPONED") or n:find("CANCEL") or n:find("FORFEIT") then return "P" end
    return nil
  end
  if not g.done then return nil end
  local a, h = g.away.sc, g.home.sc
  if not a or not h then return nil end
  if L.mk == "tot" then
    local t = a + h
    if math.abs(t - L.ln) < 1e-9 then return "P" end
    return ((L.side == "over") == (t > L.ln)) and "W" or "L"
  end
  local mine, other = h, a
  if L.side == "away" then mine, other = a, h end
  if L.mk == "ml" then
    if mine == other then return "P" end
    return mine > other and "W" or "L"
  end
  local m = mine + L.ln - other
  if math.abs(m) < 1e-9 then return "P" end
  return m > 0 and "W" or "L"
end

local function boxOf(g)
  if not g then return nil end
  return { a = { ab = g.away.ab, nm = g.away.nm, sc = g.away.sc, ls = g.away.ls },
           h = { ab = g.home.ab, nm = g.home.nm, sc = g.home.sc, ls = g.home.ls }, det = g.det, st = g.st }
end

local function betTitle(B)
  if #B.legs == 1 then
    local L = B.legs[1]
    return ({ ml = "MONEYLINE", sp = "SPREAD", tot = "TOTAL" })[L.mk] .. "  " .. fmtOd(L.od)
  end
  return #B.legs .. " PICKS PARLAY  " .. fmtOd(amerOf(B.dec))
end

local function finishBet(B, pay, res)
  if B.st ~= "open" then return end
  B.st, B.pay, B.res, B.done = "done", pay, res, now()
  local o = res .. " " .. (#B.legs > 1 and (#B.legs .. "-leg parlay") or ({ ml = "moneyline", sp = "spread", tot = "total" })[B.legs[1].mk])
  local picks = {}
  for _, L in ipairs(B.legs) do picks[#picks + 1] = L.pick .. " " .. (L.r or "?") end
  settle(B.rid, pay, o, table.concat(picks, ", "))
  for i, x in ipairs(S.bets) do if x == B then table.remove(S.bets, i); break end end
  table.insert(S.hist, 1, B)
  while #S.hist > 25 do table.remove(S.hist) end
  M.msg = res == "WON" and ("Your bet won! " .. money(pay) .. " is on its way to your savings.")
    or (res == "LOST" and "A bet lost: " .. betTitle(B) .. "." or "A bet was a push - your " .. money(B.a) .. " comes back.")
end

gradeAll = function()
  local changed = false
  for i = #S.bets, 1, -1 do
    local B = S.bets[i]
    if B.st == "open" then
      local all, lost = true, false
      for _, L in ipairs(B.legs) do
        local g = GAMES[L.lg] and GAMES[L.lg][L.ev]
        if g and g.st ~= "pre" then L.box = boxOf(g) end
        if not L.r then
          local r = gradeLeg(L, g)
          if r then L.r = r; changed = true end
        end
        if L.r == "L" then lost = true end
        if not L.r then all = false end
      end
      if lost then finishBet(B, 0, "LOST"); changed = true
      elseif all then
        local mult, pushes = 1, 0
        for _, L in ipairs(B.legs) do
          if L.r == "W" then mult = mult * decOf(L.od) else pushes = pushes + 1 end
        end
        local pay = cents(min(B.a * mult, B.x or B.a * mult))
        finishBet(B, pay, pushes == #B.legs and "PUSH" or "WON")
        changed = true
      end
    end
  end
  if changed then saveCas() end
end

---------------------------------------------------------------- bet slip
local function rules() return R().sb or { on = false, legs = 8, cap = 100 } end
local function legKey(g, mk, side) return g.id .. ":" .. mk .. ":" .. side end
local function pickText(g, mk, side)
  local o = g.o
  if mk == "tot" then return (side == "over" and "Over " or "Under ") .. fmtTot(o.tot) end
  local t = side == "home" and g.home or g.away
  local name = t.ab .. " " .. (t.nm or "")
  if mk == "ml" then return name end
  local ln = side == "home" and o.spH or -o.spH
  return name .. " " .. fmtLn(ln)
end
-- the price and line on the board right now (nil = can't bet it)
local function priceOf(g, mk, side)
  local o = g.o
  if not o then return nil end
  if mk == "ml" then return side == "home" and o.mlH or o.mlA, nil end
  if mk == "sp" then
    if not o.spH then return nil end
    return side == "home" and o.spHo or o.spAo, side == "home" and o.spH or -o.spH
  end
  if not o.tot then return nil end
  return side == "over" and o.ovO or o.unO, o.tot
end
local function open4bets(g) return g.st == "pre" and (g.t or 0) > now() + 60 end

local function inSlip(key)
  for i, P in ipairs(S.slip) do if P.key == key then return i end end
end
local function toggle(g, mk, side)
  local key = legKey(g, mk, side)
  local i = inSlip(key)
  if i then table.remove(S.slip, i); saveCas(); return mark("list", "slip") end
  if not open4bets(g) then return sayDraw("That game has started - betting is closed.") end
  local od, ln = priceOf(g, mk, side)
  if not od then return sayDraw("No line on that right now.") end
  if #S.slip >= 12 then return sayDraw("The bet slip holds up to 12 picks.") end
  S.slip[#S.slip + 1] = { key = key, ev = g.id, lg = g.lg, t = g.t, day = ymd(g.t), gm = g.short or (g.away.ab .. " @ " .. g.home.ab),
                          mk = mk, side = side, od = od, ln = ln, pick = pickText(g, mk, side) }
  V.bscroll = max(0, #S.slip - 4)
  saveCas()
  mark("list", "slip")
end

-- parlay checks: same game twice, too many legs, payout cap
local function slipCheck()
  local n = #S.slip
  if n == 0 then return nil, "Tap a price to add a pick." end
  local rl = rules()
  local d = 1
  local seen = {}
  for _, P in ipairs(S.slip) do
    d = d * decOf(P.od)
    if S.mode == "parlay" and n > 1 then
      if seen[P.ev] then return nil, "Two picks from the same game can't be in one parlay - use STRAIGHT." end
      seen[P.ev] = true
    end
  end
  if S.mode == "parlay" and n > 1 then
    if n > (rl.legs or 8) then return nil, "The house allows up to " .. (rl.legs or 8) .. " legs in a parlay." end
    if d > (rl.cap or 100) then return nil, string.format("A parlay can pay at most %dx the bet (house rule) - this one is %.0fx.", rl.cap or 100, d) end
  end
  return d
end

local function place()
  if not ST.hasInternet() then return sayDraw("The sportsbook needs an Internet Card.") end
  if not R().sb then return sayDraw("The house server needs the newer houseview to take sports bets.") end
  if not rules().on then return sayDraw("The sportsbook is closed by the house right now.") end
  if #S.bets >= MAXBETS then return sayDraw("You have " .. MAXBETS .. " open bets - wait for some to finish.") end
  -- re-check every pick against the latest lines
  local moved = false
  for _, P in ipairs(S.slip) do
    local g = GAMES[P.lg] and GAMES[P.lg][P.ev]
    if not g or not open4bets(g) then return sayDraw(P.pick .. ": that game has started - remove it from the slip.") end
    local od, ln = priceOf(g, P.mk, P.side)
    if not od then return sayDraw(P.pick .. ": that line is off the board - remove it.") end
    if od ~= P.od or ln ~= P.ln then P.od, P.ln, P.pick, moved = od, ln, pickText(g, P.mk, P.side), true end
  end
  if moved then saveCas(); return sayDraw("The odds moved - check the bet slip and press PLACE BET again.") end
  local d, why = slipCheck()
  if not d then return sayDraw(why) end
  local groups = {}
  if S.mode == "parlay" and #S.slip > 1 then groups[1] = S.slip
  else for _, P in ipairs(S.slip) do groups[#groups + 1] = { P } end end
  local a = cents(S.amt)
  if a * #groups > ST.acct().cash + 1e-6 then return sayDraw("Not enough in savings: that's " .. money(a * #groups) .. " in total.") end
  local placed = 0
  for _, grp in ipairs(groups) do
    local dd = 1
    local legs = {}
    for _, P in ipairs(grp) do
      dd = dd * decOf(P.od)
      legs[#legs + 1] = { ev = P.ev, lg = P.lg, t = P.t, day = P.day, gm = P.gm, mk = P.mk, side = P.side, od = P.od, ln = P.ln, pick = P.pick }
    end
    local rid = newRid("S")
    local x = cents(a * dd)
    local seq, why = placeBet(rid, "sb", a, "main", x)
    if not seq then
      if placed == 0 then return sayDraw(why) end
      M.msg = placed .. " bet(s) placed; the next one was refused: " .. tostring(why)
      break
    end
    S.bets[#S.bets + 1] = { rid = rid, seq = seq, a = a, legs = legs, dec = dd, x = x, st = "betting", t = now() }
    placed = placed + 1
  end
  if placed == #groups then
    S.slip = {}
    M.msg = placed == 1 and ("Bet placed: " .. money(a) .. " - waiting for the house to accept it.")
      or (placed .. " bets placed - waiting for the house.")
  else
    for _ = 1, placed do table.remove(S.slip, 1) end
  end
  V.bscroll = 0
  saveCas()
  drawAll()
end

local function onBet(rid, seq, ok, why)
  for i, B in ipairs(S.bets) do
    if B.rid == rid and B.st == "betting" then
      if ok then
        B.st = "open"
        M.msg = "Bet accepted by the house: " .. betTitle(B) .. " for " .. money(B.a) .. "."
      else
        table.remove(S.bets, i)
        M.msg = "The house refused the bet: " .. tostring(why or "no reason given") .. " (money returned)"
      end
      saveCas()
      mark("nav", "list", "slip")
      return
    end
  end
end

---------------------------------------------------------------- drawing
local LX, LW = X0, 92                 -- lines / my bets
local RX, RW = X0 + 93, CW - 93       -- bet slip
local TOP = FT + 2                    -- first row under the league bar
local function dimIf(c, on) return on and c or K.dim2 end

local function nav()
  fill(X0, FT, CW, 2, K.head)
  local x = X0 + 1
  local items = {}
  for _, l in ipairs(LEAGUES) do items[#items + 1] = { "lines", l.id, l.name } end
  local nOpen = 0
  for _, B in ipairs(S.bets) do if B.st ~= "done" then nOpen = nOpen + 1 end end
  items[#items + 1] = { "mybets", nil, "MY BETS" .. (nOpen > 0 and (" (" .. nOpen .. ")") or "") }
  for _, it in ipairs(items) do
    local label = "  " .. it[3] .. "  "
    local on = (S.view == it[1]) and (it[1] == "mybets" or S.lg == it[2])
    local w = unicode.len(label)
    text(x, FT, label, on and K.white or K.dim, K.head)
    text(x, FT + 1, string.rep(on and "▀" or " ", w), K.green, K.head)
    region(V.nreg, x, FT, w, 2, function()
      S.view = it[1]
      if it[2] then S.lg = it[2]; fetchBoard(it[2], false) end
      V.scroll, V.full = 0, true
      saveCas()
      drawAll()
    end)
    x = x + w + 1
  end
  local up
  local busy = false
  for _ in pairs(NET.busy) do busy = true end
  local ferr
  for fk, e in pairs(NET.err) do if e and fk:sub(1, #S.lg) == S.lg then ferr = e end end
  if busy then up = "updating from ESPN..."
  elseif ferr then up = "ESPN didn't answer (" .. tostring(ferr):sub(1, 18) .. ") - retrying"
  elseif NET.last then up = "ESPN lines · updated " .. clock(NET.last)
  else up = ST.hasInternet() and "ESPN lines" or "no Internet Card" end
  textW(X1 - 52, FT, 40, up, K.dim, K.head, "right")
  text(X1 - 11, FT, " ↻ REFRESH ", K.green, K.head)
  region(V.nreg, X1 - 11, FT, 11, 1, function()
    if S.view == "lines" then fetchBoard(S.lg, true) end
    for _, B in ipairs(S.bets) do for _, L in ipairs(B.legs) do fetch(L.lg, L.day) end end
    mark("nav")
  end)
end

-- a DraftKings-style price button (2 rows)
local function priceBtn(x, y, w, top, bot, on, can, fn, topCol, nodraw)
  if not nodraw then
    local b = on and K.green or (can and K.btn or K.row)
    local fg1 = on and K.dark or (can and (topCol or K.white) or K.dim2)
    local fg2 = on and K.dark or (can and K.green or K.dim2)
    textW(x, y, w, top, fg1, b, "center")
    textW(x, y + 1, w, bot or "", fg2, b, "center")
  end
  if fn and can then region(V.lreg, x, y, w, 2, fn) end
end

local COLX = { 46, 61, 76 }           -- button columns (from LX) and width
local BW = 14
local function lines()
  local list = {}
  -- finished games leave the board; so does a game ESPN stopped listing hours ago
  local cut = now() - 3 * 3600
  for _, g in pairs(GAMES[S.lg]) do
    if g.st ~= "post" and (g.seen or 0) >= cut then list[#list + 1] = g end
  end
  table.sort(list, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.id < b.id end)
  local clip = V.clip                -- only these rows (scrolling); nil = all
  local y0 = TOP + 1
  local rows = BB - y0 + 1
  V.y0, V.rows = y0, rows
  if clip then
    fill(LX, y0 + clip[1], LW - 1, clip[2] - clip[1], K.bg)
  else
    fill(LX, TOP, LW, BB - TOP + 1, K.bg)
    fill(LX, TOP, LW, 1, K.panel)
    text(LX + 1, TOP, "● " .. LG[S.lg].name, K.green, K.panel)
    text(LX + 7, TOP, LG[S.lg].week and "this week" or "today & tomorrow", K.dim, K.panel)
  end
  if #list == 0 then
    local fk = S.lg .. ":" .. (LG[S.lg].week and "now" or ymd(now()))
    local msg = (NET.busy[fk] and "Loading " .. LG[S.lg].name .. " lines from ESPN...")
      or (NET.err[fk] and ("Couldn't reach ESPN: " .. tostring(NET.err[fk])))
      or (not ST.hasInternet() and "The sportsbook needs an Internet Card in this computer.")
      or ("No upcoming " .. LG[S.lg].name .. " games on the board right now.")
    textW(LX, y0 + 6, LW, msg, K.dim, K.bg, "center")
    V.max = 0
    return
  end
  -- lay out: a day header when the date changes, then 6 rows per game
  local items, total, lastDay = {}, 0, nil
  for _, g in ipairs(list) do
    local d = ymd(g.t)
    if d ~= lastDay then items[#items + 1] = { day = g.t, y = total }; total = total + 2; lastDay = d end
    items[#items + 1] = { g = g, y = total }
    total = total + 6
  end
  V.max = max(0, total - rows)
  V.scroll = max(0, min(V.scroll, V.max))
  local function vis(r) return r >= 0 and r < rows end
  local function dv(r) return vis(r) and (not clip or (r >= clip[1] and r < clip[2])) end
  for _, it in ipairs(items) do
    local r = it.y - V.scroll
    if it.day then
      if dv(r) then
        fill(LX, y0 + r, LW, 1, K.panel)
        text(LX + 2, y0 + r, dayHead(it.day), K.dim, K.panel)
        textW(LX + COLX[1], y0 + r, BW, "SPREAD", K.dim, K.panel, "center")
        textW(LX + COLX[2], y0 + r, BW, "TOTAL", K.dim, K.panel, "center")
        textW(LX + COLX[3], y0 + r, BW, "MONEYLINE", K.dim, K.panel, "center")
      end
    else
      local g = it.g
      local o = g.o or {}
      local can = open4bets(g)
      if dv(r) then
        local tl
        if g.st == "in" then
          text(LX + 2, y0 + r, "● LIVE", K.live, K.bg)
          text(LX + 9, y0 + r, g.det or "", K.white, K.bg)
        elseif g.st == "post" then
          text(LX + 2, y0 + r, (g.det or "Final"):upper(), K.dim, K.bg)
        else
          text(LX + 2, y0 + r, clock(g.t) .. " »", can and K.green or K.dim, K.bg)
          if not can then text(LX + 14, y0 + r, "betting closed", K.dim2, K.bg) end
        end
        if o.prov and g.st == "pre" then textW(LX + COLX[1], y0 + r, COLX[3] + BW - COLX[1], "lines: " .. o.prov, K.dim2, K.bg, "right") end
      end
      for ti, side in ipairs({ "away", "home" }) do
        local tm = g[side]
        local rr = r + 1 + (ti - 1) * 2
        if vis(rr) or vis(rr + 1) then
          local nm = (tm.ab or "?") .. " " .. (tm.nm or "")
          if dv(rr) then
            fill(LX, y0 + rr, LW, 1, K.bg)
            textW(LX + 2, y0 + rr, 34, nm, K.white, K.bg)
            if g.st ~= "pre" and tm.sc then
              local other = g[side == "home" and "away" or "home"].sc or 0
              textW(LX + 36, y0 + rr, 6, tostring(tm.sc), (g.st == "post" and tm.sc < other) and K.dim or K.white, K.bg, "right")
            end
          end
          if dv(rr + 1) then
            fill(LX, y0 + rr + 1, LW, 1, K.bg)
            textW(LX + 2, y0 + rr + 1, 30, tm.rec and ("(" .. tm.rec .. ")") or "", K.dim2, K.bg)
          end
          if vis(rr) and vis(rr + 1) and g.st ~= "post" then
            local nd = not (dv(rr) or dv(rr + 1))       -- click regions always, drawing only where needed
            -- spread
            local od, ln = priceOf(g, "sp", side)
            priceBtn(LX + COLX[1], y0 + rr, BW, ln and fmtLn(ln) or "—", od and fmtOd(od), inSlip(legKey(g, "sp", side)) ~= nil,
              can and od ~= nil, function() toggle(g, "sp", side) end, nil, nd)
            local tside = side == "away" and "over" or "under"
            od, ln = priceOf(g, "tot", tside)
            priceBtn(LX + COLX[2], y0 + rr, BW, ln and ((tside == "over" and "O " or "U ") .. fmtTot(ln)) or "—", od and fmtOd(od),
              inSlip(legKey(g, "tot", tside)) ~= nil, can and od ~= nil, function() toggle(g, "tot", tside) end, nil, nd)
            od = priceOf(g, "ml", side)
            priceBtn(LX + COLX[3], y0 + rr, BW, od and fmtOd(od) or "—", "", inSlip(legKey(g, "ml", side)) ~= nil,
              can and od ~= nil, function() toggle(g, "ml", side) end, K.green, nd)
          end
        end
      end
      if dv(r + 5) then fill(LX, y0 + r + 5, LW, 1, K.bg); text(LX + 2, y0 + r + 5, string.rep("─", LW - 4), K.line, K.bg) end
    end
  end
  if V.max > 0 then
    local sb = floor(V.scroll / V.max * (rows - 1) + 0.5)
    for i = 0, rows - 1 do text(LX + LW - 1, y0 + i, i == sb and "█" or "│", i == sb and K.dim or K.line, K.bg) end
  end
end

-- MY BETS: cards like the sportsbook app
local function legBox(x, y, w, L, rowsLeft, lgid)
  local b = L.box
  local per = LG[lgid] and LG[lgid].per or 4
  local n = max(per, b and #b.a.ls or 0, b and #b.h.ls or 0)
  n = min(n, 6)
  if rowsLeft(y) then
    local hdr = ""
    for i = 1, n do hdr = hdr .. string.format("%3s", i <= per and tostring(i) or (lgid == "nhl" and (i == per + 1 and "OT" or "SO") or "OT")) end
    textW(x, y, w, "", K.dim, K.row)
    text(x + 22, y, hdr .. "     T", K.dim2, K.row)
  end
  for k, side in ipairs({ "a", "h" }) do
    local t = b[side]
    if rowsLeft(y + k) then
      textW(x, y + k, w, "", K.white, K.row)
      text(x + 2, y + k, ((t.ab or "?") .. " " .. (t.nm or "")):upper():sub(1, 19), K.white, K.row)
      local s = ""
      for i = 1, n do s = s .. string.format("%3s", t.ls[i] and tostring(t.ls[i]) or "") end
      text(x + 22, y + k, s, K.dim, K.row)
      text(x + 22 + n * 3 + 2, y + k, string.format("%4s", t.sc and tostring(t.sc) or "-"), K.yellow, K.row)
    end
  end
  local st = (b.st == "post") and "FINAL" or ((b.det or ""):upper())
  if rowsLeft(y + 1) then textW(x + w - 16, y + 1, 14, st, b.st == "in" and K.live or K.white, K.row, "right") end
end

local function myBets()
  local clip = V.clip
  if clip then
    fill(LX, TOP + 2 + clip[1], LW - 1, clip[2] - clip[1], K.bg)
  else
    fill(LX, TOP, LW, BB - TOP + 1, K.bg)
    fill(LX, TOP, LW, 1, K.panel)
  end
  local list = S.filter == "open" and S.bets or S.hist
  local x = LX + 1
  for _, f in ipairs(clip and {} or { { "open", "OPEN (" .. #S.bets .. ")" }, { "done", "SETTLED" } }) do
    local on = S.filter == f[1]
    local lab = " " .. f[2] .. " "
    text(x, TOP, lab, on and K.dark or K.dim, on and K.green or K.panel)
    region(V.lreg, x, TOP, unicode.len(lab), 1, function() S.filter = f[1]; V.scroll = 0; mark("list") end)
    x = x + unicode.len(lab) + 1
  end
  local y0 = TOP + 2
  local rows = BB - y0 + 1
  V.y0, V.rows = y0, rows
  if #list == 0 then
    textW(LX, y0 + 5, LW, S.filter == "open" and "No open bets. Pick a price on the NFL, NBA or NHL board." or "No settled bets yet.", K.dim, K.bg, "center")
    V.max = 0
    return
  end
  -- heights first (for scrolling)
  local cw = LW - 4
  local function hOf(B)
    local h = 4
    for _, L in ipairs(B.legs) do h = h + 2 + (L.box and 3 or 1) end
    return h + 1
  end
  local total = 0
  for _, B in ipairs(list) do total = total + hOf(B) + 1 end
  V.max = max(0, total - rows)
  V.scroll = max(0, min(V.scroll, V.max))
  local yy = -V.scroll
  local function vis(r) return r >= 0 and r < rows and (not clip or (r >= clip[1] and r < clip[2])) end
  for _, B in ipairs(list) do
    local h = hOf(B)
    if yy + h >= 0 and yy < rows then
      local cx = LX + 2
      local function rowsLeft(r) return vis(r - y0) end
      for i = 0, h - 1 do if vis(yy + i) then fill(cx, y0 + yy + i, cw, 1, K.card) end end
      local badge, bc
      if B.st == "betting" then badge, bc = "SENDING", K.dim2
      elseif B.st == "open" then badge, bc = "OPEN", K.btn2
      elseif B.res == "WON" then badge, bc = "WON", K.green2
      elseif B.res == "LOST" then badge, bc = "LOST", 0xA3261E
      else badge, bc = B.res or "?", K.btn2 end
      if vis(yy) then
        text(cx + 2, y0 + yy, betTitle(B), K.white, K.card)
        text(cx + cw - unicode.len(badge) - 4, y0 + yy, " " .. badge .. " ", K.white, bc)
      end
      if vis(yy + 1) then
        local picks = {}
        for _, L in ipairs(B.legs) do picks[#picks + 1] = L.pick end
        textW(cx + 2, y0 + yy + 1, cw - 4, table.concat(picks, ", "), K.dim, K.card)
      end
      if vis(yy + 2) then
        local s = "Wager " .. money(B.a) .. "    " .. (B.st == "done" and ("Paid " .. money(B.pay or 0)) or ("To pay " .. money(B.x or 0)))
        text(cx + 2, y0 + yy + 2, s, B.st == "done" and (B.pay or 0) > 0 and K.green or K.white, K.card)
      end
      local ly = yy + 3
      for _, L in ipairs(B.legs) do
        if vis(ly) then
          local icon, ic = "○", K.dim
          if L.r == "W" then icon, ic = "✓", K.green elseif L.r == "L" then icon, ic = "✗", K.red elseif L.r == "P" then icon, ic = "–", K.yellow end
          text(cx + 2, y0 + ly, icon, ic, K.card)
          text(cx + 4, y0 + ly, (L.pick .. "  " .. fmtOd(L.od)):upper(), K.white, K.card)
        end
        if vis(ly + 1) then
          local s = ({ ml = "Moneyline", sp = "Spread", tot = "Total" })[L.mk] .. "  " .. SEP .. "  " .. L.gm
          if L.box and L.box.a.sc then s = s .. "    Result: " .. L.box.a.sc .. " : " .. L.box.h.sc end
          text(cx + 4, y0 + ly + 1, s, K.dim, K.card)
        end
        if L.box then
          legBox(cx + 4, y0 + ly + 2, cw - 8, L, function(r) return vis(r - y0) end, L.lg)
          ly = ly + 5
        else
          if vis(ly + 2) then text(cx + 4, y0 + ly + 2, "Starts " .. shortDay(L.t), K.dim2, K.card) end
          ly = ly + 3
        end
      end
      if vis(yy + h - 1) then
        local e = toEastern(B.t or now())
        local hh, ap = h12(e)
        text(cx + 2, y0 + yy + h - 1, string.format("Placed %s %d, %d:%02d %s   #%s", MON[e.month]:sub(1, 1) .. MON[e.month]:sub(2):lower(), e.day, hh, e.min, ap, B.rid), K.dim2, K.card)
      end
    end
    yy = yy + h + 1
  end
  if V.max > 0 then
    local sb = floor(V.scroll / V.max * (rows - 1) + 0.5)
    for i = 0, rows - 1 do text(LX + LW - 1, y0 + i, i == sb and "█" or "│", i == sb and K.dim or K.line, K.bg) end
  end
end

local function slip()
  fill(RX, TOP, RW, BB - TOP + 1, K.panel)
  fill(RX, TOP, RW, 1, K.head)
  text(RX + 1, TOP, "BET SLIP", K.white, K.head)
  if #S.slip > 0 then
    text(RX + 10, TOP, " " .. #S.slip .. " ", K.dark, K.green)
    text(RX + RW - 7, TOP, " CLEAR ", K.dim, K.head)
    region(V.sreg, RX + RW - 7, TOP, 7, 1, function() S.slip = {}; saveCas(); mark("list", "slip") end)
  end
  local bottom = TOP + 22            -- picks above, the ticket below
  if #S.slip == 0 then
    textW(RX + 2, TOP + 3, RW - 4, "Your bet slip is empty.", K.white, K.panel)
    local tips = { "Tap a price on the board to add a pick:", "", " SPREAD     the team covers the line",
      " TOTAL      combined score over / under", " MONEYLINE  the team wins the game", "",
      "Two or more picks make a parlay: every", "pick must win, the odds multiply.", "",
      "Bets settle when ESPN marks the games final.", "Lines lock a minute before the start." }
    for i, s in ipairs(tips) do textW(RX + 2, TOP + 4 + i, RW - 4, s, K.dim, K.panel) end
    return
  end
  -- picks (4 rows each), scrollable
  local per = 4
  local room = floor((bottom - TOP - 1) / per)
  V.bmax = max(0, #S.slip - room)
  V.bscroll = max(0, min(V.bscroll, V.bmax))
  for k = 1, room do
    local i = k + V.bscroll
    local P = S.slip[i]
    local y = TOP + 1 + (k - 1) * per
    if P then
      local g = GAMES[P.lg] and GAMES[P.lg][P.ev]
      local live = g and open4bets(g)
      textW(RX + 2, y, RW - 12, P.pick, K.white, K.panel)
      textW(RX + RW - 10, y, 8, fmtOd(P.od), K.white, K.panel, "right")
      textW(RX + 2, y + 1, RW - 4, ({ ml = "MONEYLINE", sp = "SPREAD", tot = "TOTAL" })[P.mk] .. "  " .. SEP .. "  " .. P.gm, K.dim, K.panel)
      textW(RX + 2, y + 2, RW - 8, live and shortDay(P.t) or "game started - remove", live and K.dim2 or K.red, K.panel)
      text(RX + RW - 4, y + 2, " ✕ ", K.dim, K.btn)
      region(V.sreg, RX + RW - 4, y + 2, 3, 1, function() table.remove(S.slip, i); saveCas(); mark("list", "slip") end)
      text(RX + 1, y + 3, string.rep("─", RW - 2), K.line, K.panel)
    end
  end
  if V.bmax > 0 then textW(RX + 2, bottom - 1, RW - 4, "scroll for " .. V.bmax .. " more", K.dim2, K.panel, "right") end
  -- ticket
  local y = bottom
  local n = #S.slip
  if n > 1 then
    for k, m in ipairs({ { "parlay", "PARLAY" }, { "straight", "STRAIGHT" } }) do
      local on = S.mode == m[1]
      local w = floor((RW - 5) / 2)
      local bx = RX + 2 + (k - 1) * (w + 1)
      textW(bx, y, w, m[2], on and K.dark or K.dim, on and K.green or K.btn, "center")
      region(V.sreg, bx, y, w, 1, function() S.mode = m[1]; saveCas(); mark("slip") end)
    end
  else
    textW(RX + 2, y, RW - 4, "STRAIGHT BET", K.dim, K.panel)
  end
  local d, why = slipCheck()
  local parlay = S.mode == "parlay" and n > 1
  local nb = parlay and 1 or n
  y = y + 2
  if parlay then
    text(RX + 2, y, n .. " PICKS PARLAY", K.white, K.panel)
    textW(RX + RW - 12, y, 10, d and fmtOd(amerOf(d)) or "—", K.green, K.panel, "right")
  else
    text(RX + 2, y, nb == 1 and "1 BET" or (nb .. " STRAIGHT BETS"), K.white, K.panel)
    if nb > 1 then textW(RX + RW - 22, y, 20, money(S.amt * nb) .. " total", K.dim, K.panel, "right") end
  end
  -- wager
  y = y + 2
  text(RX + 2, y, nb > 1 and "WAGER EACH" or "WAGER", K.dim, K.panel)
  local amtS = M.focus and ("$" .. M.input .. "_") or money(S.amt)
  textW(RX + 13, y, 13, amtS, K.white, M.focus and K.btn2 or K.btn, "center")
  region(V.sreg, RX + 13, y, 13, 1, function() M.focus, M.input = true, ""; mark("slip") end)
  local qx = RX + 28
  for _, q in ipairs({ 10, 50, 100 }) do
    local lab = "+" .. q
    text(qx, y, " " .. lab .. " ", K.white, K.btn)
    region(V.sreg, qx, y, unicode.len(lab) + 2, 1, function() S.amt = cents(S.amt + q); M.focus = false; saveCas(); mark("slip") end)
    qx = qx + unicode.len(lab) + 3
  end
  -- to win / payout
  y = y + 2
  local win, pay = 0, 0
  if parlay then pay = d and S.amt * d or 0
  else for _, P in ipairs(S.slip) do pay = pay + S.amt * decOf(P.od) end end
  win = pay - S.amt * nb
  text(RX + 2, y, "TO WIN", K.dim, K.panel)
  textW(RX + RW - 18, y, 16, money(max(0, win)), K.white, K.panel, "right")
  text(RX + 2, y + 1, "PAYOUT", K.dim, K.panel)
  textW(RX + RW - 18, y + 1, 16, money(max(0, pay)), K.green, K.panel, "right")
  -- place bet
  y = y + 3
  local ok = d ~= nil and online() and rules().on and S.amt > 0
  local b = ok and K.green or K.btn
  fill(RX + 2, y, RW - 4, 3, b)
  textW(RX + 2, y + 1, RW - 4, "PLACE BET  " .. money(S.amt * nb), ok and K.dark or K.dim, b, "center")
  if ok then region(V.sreg, RX + 2, y, RW - 4, 3, place) end
  if why or not rules().on or not online() then
    local w2 = why or (not online() and "The house server is offline." or "The sportsbook is closed by the house.")
    local ls = {}
    for word in w2:gmatch("%S+") do
      local cur = ls[#ls]
      if cur and unicode.len(cur) + 1 + unicode.len(word) <= RW - 4 then ls[#ls] = cur .. " " .. word else ls[#ls + 1] = word end
    end
    for i = 1, 2 do textW(RX + 2, y + 3 + i, RW - 4, ls[i] or "", K.orange, K.panel) end
  end
end

drawAll = function()
  if not (visible() and M.tab == "sb") then return end
  drawWindow()
end

local PARTS = {
  nav = function() V.nreg = {}; nav() end,
  list = function()
    V.lreg = {}
    if S.view == "mybets" then myBets() else lines() end
    V.drawn, V.drawnView = V.scroll, S.view
  end,
  slip = function() V.sreg = {}; slip() end,
}
local function draw()
  if S.view == "lines" then fetchBoard(S.lg, false) end
  PARTS.nav(); PARTS.list(); PARTS.slip()
  V.dirty = {}
  region(M.reg, X0, FT, CW, 2, function(x, y) hit(V.nreg, x, y) end)
  region(M.reg, LX, TOP, LW, BB - TOP + 1, function(x, y) hit(V.lreg, x, y) end)
  region(M.reg, RX, TOP, RW, BB - TOP + 1, function(x, y) hit(V.sreg, x, y) end)
end
-- ask for a panel to be redrawn (done together, a few times a second at most)
mark = function(...)
  for _, p in ipairs({ ... }) do V.dirty[p] = true end
end
local function pump()
  if not next(V.dirty) then return end
  if not (visible() and M.tab == "sb") then V.dirty = {}; return end
  local up = computer.uptime()
  -- the clock restarts once the last drawing has reached the screen, so scroll
  -- notches that pile up while the GPU is busy are merged into one redraw
  if V.sent then V.sent = nil; V.lastPart = up end
  if up - V.lastPart < 0.08 then return end
  local d = V.dirty
  -- while you're scrolling, new data waits (up to 2 s) so the list never stutters
  local scrolling = up - (V.scrollAt or -1e9) < 1.2
  if scrolling and not d.scroll and not d.nav and not d.slip and up - (V.heldSince or up) < 2 then
    V.heldSince = V.heldSince or up
    return
  end
  V.heldSince = nil
  V.lastPart = up
  V.dirty = {}
  if d.scroll then d.list = true end
  for _, p in ipairs({ "nav", "list", "slip" }) do if d[p] then PARTS[p]() end end
  V.sent = true
end

---------------------------------------------------------------- clock + input
local function tick()
  local up = computer.uptime()
  -- the board you're looking at: every 90 s (every 30 s while a game on it is live)
  if visible() and M.tab == "sb" and S.view == "lines" then
    local live = false
    for _, g in pairs(GAMES[S.lg]) do if g.st == "in" then live = true end end
    for _, d in ipairs(boardDays(S.lg)) do
      local fk = S.lg .. ":" .. d
      local every = NET.err[fk] and 15 or (live and 30 or 90)       -- a failed refresh tries again soon
      if up - (NET.at[fk] or -1e9) >= every then fetch(S.lg, d ~= "now" and d or nil, true) end
    end
    -- the other leagues every 5 minutes, so switching tabs shows fresh games at once
    for _, l in ipairs(LEAGUES) do
      if l.id ~= S.lg then
        for _, d in ipairs(boardDays(l.id)) do
          if up - (NET.at[l.id .. ":" .. d] or -1e9) >= 300 then fetch(l.id, d ~= "now" and d or nil) end
        end
      end
    end
  end
  -- open bets: check their games every 3 minutes once they've started (even with the casino closed)
  if up - (V.betCheck or -1e9) >= 20 then
    V.betCheck = up
    local want = {}
    for _, B in ipairs(S.bets) do
      if B.st == "open" then
        for _, L in ipairs(B.legs) do if not L.r and now() >= (L.t or 0) - 300 then want[L.lg .. ":" .. L.day] = L end end
      end
    end
    local looking = visible() and M.tab == "sb" and S.view == "mybets"
    for fk, L in pairs(want) do
      -- every minute while you watch My Bets, every 3 minutes otherwise
      if up - (NET.at[fk] or -1e9) >= (looking and 60 or 180) then fetch(L.lg, L.day, looking) end
    end
  end
  if visible() and M.tab == "sb" and up - (V.redrawAt or 0) >= 15 then V.redrawAt = up; mark("nav", "list", "slip") end
end

local function scroll(x, y, dir)
  if x >= RX then V.bscroll = max(0, min(V.bmax, V.bscroll - dir)); mark("slip")
  else
    local was = V.scroll
    V.scroll = max(0, min(V.max, V.scroll - dir * 3))
    V.scrollAt = computer.uptime()
    if V.scroll ~= was then mark("scroll") end
  end
end

return {
  state = function()
    return { lg = S.lg, view = S.view, amt = S.amt, mode = S.mode, slip = S.slip, bets = S.bets, hist = S.hist, filter = S.filter }
  end,
  setState = function(t)
    if type(t) ~= "table" then return end
    for k, v in pairs(t) do S[k] = v end
    S.slip, S.bets, S.hist = S.slip or {}, S.bets or {}, S.hist or {}
    if not LG[S.lg] then S.lg = "nfl" end
  end,
  -- after a restart: a bet the house hasn't answered keeps waiting; open bets stay open
  resume = function()
    for i = #S.bets, 1, -1 do
      local B = S.bets[i]
      if B.st == "betting" then
        local st = betState(B.rid, B.seq)
        if st == "ok" then B.st = "open" elseif st == nil then table.remove(S.bets, i) end
      end
    end
  end,
  mine = function(rid) for _, B in ipairs(S.bets) do if B.rid == rid then return true end end return false end,
  owns = function(rid) for _, B in ipairs(S.bets) do if B.rid == rid and B.st == "betting" then return true end end return false end,
  onBet = onBet, draw = draw, tick = tick, scroll = scroll, pump = pump,
  -- quick main-loop passes while a panel waits to be redrawn or ESPN is downloading
  fast = function() return next(V.dirty) ~= nil or V.sent ~= nil or next(NET.busy) ~= nil end,
  busy = function() for _, B in ipairs(S.bets) do if B.st == "betting" then return true end end return false end,
  setAmt = function(v) S.amt = max(0, v) end, amt = function() return S.amt end,
  place = place,
  open = function() fetchBoard(S.lg, false) end,
  openCount = function() return #S.bets end,
}
end)()

---------------------------------------------------------------- window, menus, keys
local function howBJ()
  local rl = R().bj
  dialog("How to play Blackjack", {
    "Get closer to 21 than the dealer without going over. Cards 2-10 count their",
    "value, J/Q/K count 10, an Ace counts 1 or 11. Ace + a 10-card is Blackjack.",
    "HIT takes a card, STAND keeps your total, DOUBLE doubles the bet for exactly",
    "one more card, SPLIT turns a pair into two hands (each with its own bet).",
    "Blackjack pays " .. payText(rl.pays) .. ", a win pays 1 to 1, a tie (push) gives the bet back.",
    "The dealer " .. (rl.h17 and "hits soft 17." or "draws to 16 and stands on all 17s (soft 17 too).") .. " No insurance.",
    "With a friend: Casino > Play with a friend, find them, invite. Same dealer;",
    "each of you bets and is paid from your own account.",
  }, { { "OK" } })
end
local function howRide()
  local rr = R().ride
  dialog("How to play Let it Ride", {
    "A crash game. Bet, press LAUNCH: the multiplier starts at 1.00x and climbs",
    "faster and faster - until it crashes at a random point. CASH OUT before the",
    "crash and you win your bet times the multiplier. Wait too long: you lose it.",
    string.format("House edge %.1f%%: a target of x is reached in %.1f%% / x of rounds, and", rr.edge * 100, (1 - rr.edge) * 100),
    string.format("About %.1f%% of rounds bust at 1.00x. Max multiplier %s.", (1 - (1 - rr.edge) / 1.01) * 100, multText(rr.cap)),
    "AUTO CASH OUT cashes out for you at the target (also when the window is closed).",
  }, { { "OK" } })
end
local function howRL()
  dialog("How to play Roulette", {
    "Pick a chip value, then click the table to place chips (right-click removes one).",
    "A number pays 35:1, a line between two numbers (split) 17:1, the bottom edge of a",
    "column (street, 3 numbers) 11:1, a corner (4) 8:1, the bottom corner between two",
    "columns (six line) 5:1, the corner at 0 / 1 (" .. (R().rl.wheel == "european" and "first four" or "0-00-1-2-3 basket") .. ").",
    "Dozens and columns pay 2:1; red/black, odd/even, 1-18/19-36 pay 1:1.",
    "SPIN sends all chips as one bet; winnings (bet included) come back after the spin.",
  }, { { "OK" } })
end
local function howPW()
  dialog("About the Prize Wheel", {
    "Every day at payday (9 PM ET) you get one free spin; the house can give extra spins.",
    "The wheel has 20 slots, each equally likely: cash, a share of stock, or nothing.",
    "Cash goes straight into your Bank savings; a share goes into your Brokerage",
    "portfolio, priced at the market (or the last close when the market is shut).",
    "Prizes are new money - they don't come out of the house wallet.",
  }, { { "OK" } })
end
local function aboutCas()
  dialog("About Casino", {
    "Lymanos Casino - your casino balance is your Brokerage cash.",
    "Every bet goes to the house server (houseview.lua) on port " .. CONFIG.HOUSE_PORT .. ";",
    "it confirms each bet and pays each result. Nothing unanswered is ever lost:",
    "it is saved in your account file and re-sent until the house answers.",
    "Blackjack tables with a friend use port " .. CONFIG.CASINO_PORT .. ".",
    "House: " .. (online() and (R().name .. " (" .. tostring(HS.addr):sub(1, 8) .. ")") or "not heard from"),
  }, { { "OK" } })
end

drawWindow = function()
  M.reg = {}
  UI.frame("Casino - " .. ({ bj = "Blackjack", ride = "Let it Ride", rl = "Roulette", pw = "Prize Wheel", hr = "Horse Racing", sb = "Sportsbook" })[M.tab])
  drawHeader(true)
  if M.tab == "bj" then drawTable() elseif M.tab == "ride" then drawRide()
  elseif M.tab == "rl" then RLT.draw() elseif M.tab == "hr" then HRC.draw() elseif M.tab == "sb" then SBK.draw() else PW.draw() end
  drawBar()
  drawStatus()
end

local function closeCas() M.open = false; M.focus = false; activeApp = nil; drawAll() end
local function casMenus()
  return {
    { "Casino", function() return {
        { "About Casino...", aboutCas },
        { "-" },
        { "Play solo", function() setMode("solo") end },
        { "Play with a friend...", function() M.tab = "bj"; setMode("multi") end },
        { "Leave / close table", leaveTable },
        { "-" },
        { "Close Casino", closeCas },
      } end },
    { "Games", function() return {
        { "Blackjack", function() M.tab = "bj" end },
        { "Let it Ride", function() M.tab = "ride" end },
        { "Roulette", function() M.tab = "rl" end },
        { "Horse Racing", function() M.tab = "hr" end },
        { "Prize Wheel", function() M.tab = "pw" end },
        { "Sportsbook", function() M.tab = "sb" end },
      } end },
    { "Help", function() return { { "How to play Blackjack...", howBJ }, { "How to play Let it Ride...", howRide },
        { "How to play Roulette...", howRL }, { "Horse Racing rules...", function() HRC.rules() end }, { "About the Prize Wheel...", howPW } } end },
  }
end

local function key(ch, code)
  if code == 28 or code == 156 then
    local v = tonumber(M.input)
    M.focus, M.input = false, ""
    if v then setBet(v) end
    drawWindow()
  elseif code == 1 then M.focus, M.input = false, ""; drawWindow()
  elseif code == 14 then M.input = M.input:sub(1, -2); if M.tab == "hr" or M.tab == "sb" then drawWindow() else drawBetBox() end
  elseif ch and ch > 0 then
    local c = string.char(ch)
    if c:match("[%d%.]") and #M.input < 10 then M.input = M.input .. c; if M.tab == "hr" or M.tab == "sb" then drawWindow() else drawBetBox() end end
  end
end

local function hotkey(ch, code)
  local c = (ch and ch > 0 and ch < 128) and string.char(ch):lower() or ""
  if M.tab == "bj" then
    if c == "h" then myAction("hit") elseif c == "s" then myAction("stand")
    elseif c == "d" then myAction("double") elseif c == "p" then myAction("split")
    elseif (code == 57 or code == 28) and not inRound() then deal() end
  elseif M.tab == "rl" then if code == 57 or code == 28 then RLT.spin() end
  elseif M.tab == "pw" then if code == 57 or code == 28 then PW.spin() end
  elseif M.tab == "hr" then if code == 57 or code == 28 then HRC.place() end
  elseif M.tab == "sb" then if code == 28 then SBK.place() end
  elseif code == 57 or code == 28 then rideButton() end
end

---------------------------------------------------------------- engine room
local function pumpTable()
  if GV or not S or #S.q == 0 then return end
  local up = computer.uptime()
  if up < (S.at or 0) then return end
  local st = table.remove(S.q, 1)
  exec(S, st)
  S.at = up + (DELAY[st[1]] or 0.4)
  changed()
end

local function pump()
  pumpTable()
  RLT.pump()
  PW.pump()
  HRC.pump()
  SBK.pump()
  if RD.phase == "count" or RD.phase == "fly" then
    local up = computer.uptime()
    if RD.phase == "count" and up >= RD.t0 then RD.phase, M.lastFrame = "fly", 0 end
    if RD.phase == "fly" then
      local m = rideMult(up - RD.t0)
      if RD.auto and not RD.out and RD.auto <= RD.crash and m >= RD.auto then cashOut(RD.auto) end
      if m >= RD.crash then return crashNow() end
    end
    if up - M.lastFrame >= 0.15 then
      M.lastFrame = up
      if visible() and M.tab == "ride" then drawGraph(); drawRideButton(); drawHeader(false)
      elseif visible() then drawStatus() end
    end
  end
end

local function fast() return (not GV and S ~= nil and #S.q > 0) or RD.phase == "count" or RD.phase == "fly" or RLT.fast() or PW.fast() or HRC.fast() or SBK.fast() end

local function tick()
  local up = computer.uptime()
  if up - M.lastRetry >= (up < (M.askTill or 0) and 0.9 or 3) then M.lastRetry = up; retry() end
  HRC.tick()
  SBK.tick()
  if not online() and up - M.lastHello >= 10 then
    M.lastHello = up
    pcall(wlan.broadcast, CONFIG.HOUSE_PORT, "HOUSE", "HELLO")
  elseif online() and up - (M.lastHi or 0) >= 15 then   -- so the house lists this computer as online
    M.lastHi = up
    hsend("HI", PLAYER_NAME)
  end
  if not GV and S.phase == "bet" and S.waitSince and up - S.waitSince > 45 then
    maybeDeal(true); M.msg = "Dealt in the players who were ready."; changed()
  end
  local g = S.seats[2]
  if g and not GV then
    if not g.gone and up - (g.heard or up) > 75 then removeGuest("lost connection"); changed()
    elseif S.phase == "play" and S.turn and S.turn[1] == 2 and #S.q == 0 and up - (S.turnAt or up) > 45 then
      act(S, 2, S.turn[2], "stand"); M.msg = tostring(g.name) .. " took too long - their hand stands."; changed()
    elseif g.gone and (S.phase == "bet" or S.phase == "done") then table.remove(S.seats, 2); changed()
    elseif up - M.lastAlive >= 4 then M.lastAlive = up; sendState() end
  elseif GV and up - M.lastAlive >= 4 then
    M.lastAlive = up
    tsend(GV.host, "ALIVE", GV.id)
  end
  if visible() and not fast() then
    if not GV and S.waitSince and M.tab == "bj" then drawWindow() else drawHeader(false); drawStatus() end
  end
end

local function load()
  M.hist, M.crashes, M.mode, M.inv, M.sent = {}, {}, "solo", nil, false
  me, RD, GV, S = { settled = true }, { phase = "idle" }, nil, nil
  RLT.setState({ phase = "idle" })
  PW.setState({ phase = "idle" })
  HRC.setState({})
  SBK.setState({})
  local raw = readFile(casPath())
  if raw then
    local ok, t = pcall(serialization.unserialize, raw)
    if ok and type(t) == "table" then
      S = type(t.S) == "table" and t.S or nil
      if type(t.me) == "table" then me = t.me end
      if type(t.rd) == "table" and t.rd.phase then RD = t.rd end
      M.hist = type(t.hist) == "table" and t.hist or {}
      M.crashes = type(t.crashes) == "table" and t.crashes or {}
      M.bet, M.rbet, M.auto = tonumber(t.bet) or M.bet, tonumber(t.rbet) or M.rbet, tonumber(t.auto) or 0
      RLT.setState(t.rl)
      PW.setState(t.pw)
      HRC.setState(t.hr)
      SBK.setState(t.sb)
    end
  end
  if not S or type(S.seats) ~= "table" or not S.seats[1] or type(S.shoe) ~= "string" then S = newTable() end
  S.q, S.at, S.id = S.q or {}, 0, nil
  if S.seats[2] then                      -- a friend's seat can't survive a restart
    table.remove(S.seats, 2)
    for i = #S.q, 1, -1 do if S.q[i][2] == 2 then table.remove(S.q, i) end end
    if S.turn and S.turn[1] == 2 then S.turn = nil end
  end
  if (S.phase == "play" or S.phase == "deal" or S.phase == "dealer") and #S.q == 0 and not S.turn then
    if S.phase == "deal" then S.phase = "play" end
    push(S, { "next" })
  end
  S.seats[1].name = PLAYER_NAME
  S.waitSince = nil
  if S.phase == "bet" then maybeDeal() end
  local L = ledger()
  if me.rid and not me.settled then
    if me.guest then
      me.settled = true
      if L[me.rid] then settle(me.rid, "void", "VOID (restarted at a friend's table)", "") end
    elseif me.waiting then
      local st = betState(me.rid, me.waiting.seq)
      if st ~= "w" then bjBet(me.rid, me.waiting.seq, st == "ok", "refused") end
    elseif S.phase == "done" then settleMine(S, 1) end
  end
  if RD.phase == "betting" then
    local st = RD.rid and betState(RD.rid, RD.seq)
    if st ~= "w" then rideBet(RD.rid, RD.seq, st == "ok", "refused") end
  elseif RD.phase == "count" or RD.phase == "fly" then
    if not RD.out then                   -- restarted mid-ride: auto cash out counts, else it crashed
      RD.phase = "fly"
      if RD.auto and RD.auto <= RD.crash then cashOut(RD.auto)
      else settle(RD.rid, 0, string.format("CRASHED %.2fx", RD.crash), "restarted mid-ride") end
    end
    RD.phase = "crashed"
    rideEnd()
  end
  RLT.resume()
  PW.resume()
  HRC.resume()
  SBK.resume()
  for rid, r in pairs(L) do             -- anything else unfinished: every bet goes back
    if not r.res and not r.void and rid ~= (inRound() and me.rid) and rid ~= (rideBusy() and RD.rid) and rid ~= RLT.rid() and rid ~= HRC.rid() and not SBK.mine(rid) then
      r.void = "interrupted"
    end
  end
  ST.saveAcct()
  saveCas()
end

onBet = function(rid, seq, ok, why)
  if RD.rid == rid then rideBet(rid, seq, ok, why)
  elseif RLT.owns(rid) then RLT.onBet(rid, seq, ok, why)
  elseif HRC.owns(rid) then HRC.onBet(rid, seq, ok, why)
  elseif SBK.owns(rid) then SBK.onBet(rid, seq, ok, why)
  else bjBet(rid, seq, ok, why) end
end
onPaid = function() redraw() end

return {
  drawWindow = function() drawWindow() end,
  regions = function() return M.reg end,
  button = function(b) M.button = b end,      -- mouse button of the click being handled (1 = right)
  isOpen = function() return M.open end,
  open = function() M.open = true; activeApp = "casino" end,
  close = closeCas, menus = casMenus,
  focus = function(v)
    if v ~= nil then M.focus = v; if not v then M.input = "" end end
    return M.focus
  end,
  key = key, hotkey = hotkey,
  onHouse = onHouse, onTable = onTable, onRace = function(...) return HRC.onNet(...) end,
  scroll = function(x, y, dir) if M.tab == "sb" and visible() then SBK.scroll(x, y, dir) end end,
  pump = pump, tick = tick, fast = fast,
  load = load, save = function() pcall(saveCas) end,
  houseWallet = function() return HS.wallet, online() end,
  busy = function()
    return inRound() or rideBusy() or RLT.busy() or PW.busy() or HRC.busy() or SBK.busy() or GV ~= nil or (S ~= nil and S.seats[2] ~= nil)
      or next((ledger())) ~= nil or #(ST.acct().prz or {}) > 0
  end,
  alert = function()
    local T, si = myView()
    return T ~= nil and T.phase == "play" and T.turn ~= nil and T.turn[1] == si and not visible()
  end,
}
end)()


------------------------------------------------------------------- BANK
-- Lymanos Bank: your savings account (the money every app spends from and
-- pays into), your investments (held in Brokerage, shown here), your salary,
-- and the size of the whole economy.
--   * The balance lives in your account file next to your Brokerage holdings,
--     so a trade changes both in one save. Every change goes through
--     ST.bankTx and shows up in the transaction history.
--   * Salary: set for each player on the Government server (lymanosgov.lua,
--     GOV_PORT). salary / 365 is deposited every day at PAYDAY_HOUR (Eastern).
--     The last salary heard is kept in the account file, so paydays still work
--     while the Government is offline. If Lymanos was off, missed paydays are
--     paid when it's back. Until the Government has answered once, paydays wait.
--   * Bonuses: the Government sends unpaid bonuses (each with an id); Lymanos
--     deposits each id once, saves, then answers BONUSOK. The Government resends
--     until it hears BONUSOK, so a bonus is never lost or paid twice.
--   * Economy: every Lymanos announces its owner's savings + investments on
--     BANK_PORT; the house wallet comes from houseview's broadcast and the
--     Government account from lymanosgov. Tax payments on their way count too.
--     Bots (lymanosbot.lua) announce themselves the same way with b = 1.
--   * Taxes: see "taxes" below.
BANK = (function()
local C = {
  green = 0x006D40, green2 = 0x339240, mint = 0x33B640, pale = 0xCCDBBF, page = 0xD2D2D2, bar = 0xF0F0F0,
  white = 0xFFFFFF, ink = 0x1E1E1E, head = 0x3C3C3C, dim = 0x696969, line = 0xD2D2D2, red = 0xCC2440,
  gold = 0xCC9240, blue = 0x336DBF, violet = 0x6649BF, teal = 0x3392BF,
}
local CLASS = { { "Stock", "Stocks", C.green2 }, { "Crypto", "Crypto", C.gold }, { "Option", "Options", C.violet }, { "Forex", "Forex", C.blue } }
local X0, X1, CW, HY, TOP, BOT, SY, LX, LW, RX, RW
local TXROWS = 20
-- the page follows the window (it is bigger in full screen)
local function place()
  local x, y, w, h = UI.geo("bank")
  X0, X1 = x + 1, x + w - 2
  CW = X1 - X0 + 1
  HY, TOP, BOT, SY = y + 3, y + 4, y + h - 3, y + h - 2
  LX, LW = X0 + 1, 70 + floor((w - 144) / 2)      -- left column
  RX = LX + LW + 1                                  -- right column
  RW = X1 - RX                                      -- (one column of page margin on the right)
  TXROWS = BOT - TOP - 20
end
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

local V = { tab = "assets", reg = {}, open = false, scroll = 0, sig = nil, lastStat = 0, lastSave = 0, lastRec = 0 }
-- economy: other players as last heard, the house wallet, and a 7-day history (15 min steps)
local E = { users = {}, house = nil, ht = {}, hv = {} }
local HIST_STEP, HIST_N = 900, 672

---------------------------------------------------------------- helpers
local function cents(v) return floor(v * 100 + 0.5) / 100 end
local function money(n)
  if not n then return "--" end
  local neg = n < 0
  n = math.abs(n)
  local whole = floor(n)
  local c = floor((n - whole) * 100 + 0.5)
  if c >= 100 then whole, c = whole + 1, c - 100 end
  return (neg and "-$" or "$") .. commas(whole) .. string.format(".%02d", c)
end
local function short(n)
  local a = math.abs(n)
  local s
  if a >= 1e9 then s = string.format("%.2fB", a / 1e9)
  elseif a >= 1e6 then s = string.format("%.2fM", a / 1e6)
  elseif a >= 1e4 then s = string.format("%.1fK", a / 1e3)
  else return money(n) end
  return (n < 0 and "-$" or "$") .. s
end
local function pct(v) return string.format(v >= 9.95 and "%.0f%%" or "%.1f%%", v) end
local function visible() return activeApp == "bank" and not overlay and not LOCK.isLocked() end
local function realTime(t) return t and t > 1e9 end
local function dayStamp(t)
  local e = toEastern(t)
  return MONTHS[e.month] .. string.format(" %02d", e.day)
end
local function clockText(h, m)
  if SETTINGS.clock24 then return string.format("%02d:%02d", h, m) end
  local hh = h % 12
  return string.format("%d:%02d %s", hh == 0 and 12 or hh, m, h < 12 and "AM" or "PM")
end
local function acctNo()
  local n = 7
  for i = 1, #PLAYER_NAME do n = (n * 31 + PLAYER_NAME:byte(i)) % 9973 end
  for i = 1, 6 do n = (n * 17 + wlan.address:byte(i)) % 9973 end
  return string.format("%04d", n)
end

---------------------------------------------------------------- big digits (5x7)
local FONT = {
  ["0"] = "01110100011001110101110011000101110", ["1"] = "00100011000010000100001000010001110",
  ["2"] = "01110100010000100010001000100011111", ["3"] = "11110000010000101110000010000111110",
  ["4"] = "00010001100101010010111110001000010", ["5"] = "11111100001111000001000011000101110",
  ["6"] = "00110010001000011110100011000101110", ["7"] = "11111000010001000100010000100001000",
  ["8"] = "01110100011000101110100011000101110", ["9"] = "01110100011000101111000010001001100",
  ["$"] = "00100011111010001110001011111000100", [","] = "00000000001110",
  ["."] = "00000000001111", ["-"] = "00000000000000011111000000000000000",
}
local function glyphW(ch) local g = FONT[ch]; return g and floor(#g / 7) or 3 end
local function bigWidth(s) local w = 0; for i = 1, #s do w = w + glyphW(s:sub(i, i)) + 1 end; return w - 1 end
-- 5x7 pixel digits, 4 text rows tall, on a canvas of fixed width w: every cell
-- of the area is painted each time, so nothing needs clearing first (no flicker)
local function bigText(x, y, w, s, col, bgc)
  local cv = newCanvas(w, 8, bgc)
  local cx = 1
  for i = 1, #s do
    local ch = s:sub(i, i)
    local g, gw = FONT[ch], glyphW(ch)
    if g then
      for r = 0, 6 do for c = 1, gw do
        if g:sub(r * gw + c, r * gw + c) == "1" then cset(cv, cx + c - 1, r + 1, col) end
      end end
    end
    cx = cx + gw + 1
  end
  crender(cv, x, y)
end
local function bigMoney(x, y, w, n, col, bgc)
  local s = money(n)
  if bigWidth(s) > w then s = s:gsub("%.%d%d$", "") end
  if bigWidth(s) > w then s = short(n) end
  bigText(x, y, w, s, col, bgc)
end

---------------------------------------------------------------- cards
-- Full draws (opening the app, switching tabs) paint the cards; refreshes only
-- repaint the contents, cell for cell, so the screen never flashes.
local function card(x, y, w, h, title, right)
  if V.full then
    fill(x, y, w, h, C.white)
    text(x + 2, y, title, C.head, C.white)
    text(x + 2, y + 1, string.rep("─", w - 4), C.line, C.white)
    if y + h <= BOT then text(x, y + h, string.rep("▀", w), 0xB4B4B4, C.page) end
  end
  local slot = w - unicode.len(title) - 6
  textW(x + w - 2 - slot, y, slot, right or "", C.dim, C.white, "right")
end
-- one table row painted left to right with no gaps: { {width, text, color, align}, ... }
local function cells(x, y, list)
  for _, c in ipairs(list) do
    textW(x, y, c[1], c[2] or "", c[3] or C.ink, C.white, c[4])
    x = x + c[1]
  end
end
local function linkBtn(x, y, s, fn)
  text(x, y, s, C.white, C.green2)
  if V.full then region(V.reg, x, y, unicode.len(s), 1, fn) end
end
-- a horizontal bar split in parts: { {value, color}, ... }
local function stackBar(x, y, w, parts, total)
  local used = 0
  for i, p in ipairs(parts) do
    local cw = (i == #parts) and (w - used) or floor(p[1] / total * w + 0.5)
    cw = max(0, min(cw, w - used))
    if cw > 0 then fill(x + used, y, cw, 1, p[2]) end
    used = used + cw
  end
  if used < w then fill(x + used, y, w - used, 1, C.line) end
end

---------------------------------------------------------------- government link
-- (lymanosgov, port GOV_PORT): SYNC -> INFO { n, sal, b = { bonuses }, tax = rates, acct = totals } -> BONUSOK
--   TAX { payment } -> TAXOK tag, number      ACCT { government account } to everyone
local GV = { at = nil, addr = nil, lastSync = -999, name = nil, gov = nil }
local taxStatus                                  -- forward
local function salary() return ST.acct().govSal end      -- nil until the Government has answered once
local function govOnline() return GV.at ~= nil and computer.uptime() - GV.at <= (CONFIG.GOV_STALE or 90) end
local function govSync()
  GV.lastSync, GV.name = computer.uptime(), PLAYER_NAME
  pcall(wlan.broadcast, CONFIG.GOV_PORT, "GOV", "SYNC", PLAYER_NAME, taxStatus())
end

---------------------------------------------------------------- salary
local function salaryDaily() return cents((salary() or 0) / 365) end
local function payMinute() return (CONFIG.PAYDAY_HOUR or 21) * 60 + (CONFIG.PAYDAY_MINUTE or 0) end
-- the most recent payday that has already happened (as a day number), and the time now
local function lastPayday(t)
  local e = toEastern(t)
  local day = daysFromCivil(e.year, e.month, e.day)
  if e.hour * 60 + e.min >= payMinute() then return day, e end
  return day - 1, e
end
local function secondsToPayday(t)
  local e = toEastern(t)
  local s = payMinute() * 60 - (e.hour * 3600 + e.min * 60 + e.sec)
  if s <= 0 then s = s + 86400 end
  return s
end
local function paydayText(t)
  local s = secondsToPayday(t)
  local when = clockText(CONFIG.PAYDAY_HOUR or 21, CONFIG.PAYDAY_MINUTE or 0) .. " ET"
  local e = toEastern(t)
  local today = e.hour * 60 + e.min < payMinute()
  return (today and "today at " or "tomorrow at ") .. when, s
end

local announce   -- forward
local function paySalary()
  local t = now()
  if not realTime(t) then return end            -- no real clock yet: never pay on a guess
  local pf = ST.acct()
  local last = lastPayday(t)
  if not pf.lastPay then pf.lastPay = last; ST.saveAcct(); return end   -- first payday is the next one
  local n = last - pf.lastPay
  if n <= 0 then return end
  if pf.govSal == nil then return end          -- never heard from the Government: the paydays wait for it
  local days = min(n, CONFIG.SALARY_BACKPAY_DAYS or 30)
  local amt = salaryDaily() * days
  pf.lastPay = last
  pf.spins = (pf.spins or 0) + days * (CONFIG.DAILY_SPINS or 1)   -- the Prize Wheel's daily free spin
  if amt > 0 then
    ST.tax("s", amt)
    ST.bankTx(amt, "SALARY", days == 1 and "Salary deposit" or ("Salary deposit · " .. days .. " days"))
    pf.deposits = pf.deposits + amt          -- new money, not trading profit
  end
  ST.saveAcct()
  V.sig = nil
  announce()
end

---------------------------------------------------------------- taxes
-- The Government (lymanosgov) sets the rates and how often taxes are collected.
-- pf.tax = { on, r = rates in % { s, r, c }, days, last = payday of the last collection,
--   a = income since then { s = salary, r = trading profit, c = casino, net }, owe = unpaid tax,
--   tag, q = this account's id and last payment number, pend = payments the Government
--   hasn't confirmed yet, paid = totals, hist = payments, newest first }
-- At payday the bill leaves the savings and becomes a numbered payment in the same
-- save. It is sent until the Government confirms it; the Government counts each
-- number once. So tax money is never lost, and never taken or counted twice.
local TK = { "s", "r", "c" }
local TNAME = { s = "Salary", r = "Trading profit", c = "Casino winnings" }
local TX = { try = -99, t0 = computer.uptime(), info = nil }
local function sum3(t) return t and ((t.s or 0) + (t.r or 0) + (t.c or 0)) or 0 end
local function taxes()
  local pf = ST.acct()
  local T = pf.tax
  if type(T) ~= "table" then T = {}; pf.tax = T end
  for _, k in ipairs({ "r", "a", "owe", "pend", "paid", "hist" }) do if type(T[k]) ~= "table" then T[k] = {} end end
  T.days = max(1, floor(tonumber(T.days) or 1))
  return T, pf
end
local function taxPending()                       -- paid, but not in the Government's account yet
  local n = 0
  for _, p in ipairs(taxes().pend) do n = n + sum3(p) end
  return n
end
-- the bill if it were collected now; soon = with the salary still to come before it
local function taxBill(soon)
  local T = taxes()
  local b, inc = {}, { s = T.a.s or 0, r = T.a.r or 0, c = T.a.c or 0 }
  if soon and T.on and T.last and realTime(now()) then
    inc.s = inc.s + salaryDaily() * max(1, T.last + T.days - lastPayday(now()))
  end
  for _, k in ipairs(TK) do b[k] = cents(max(0, inc[k]) * (T.r[k] or 0) / 100) end
  return b, inc
end
local function taxSend(force)
  local T, pf = taxes()
  local p = T.pend[1]                             -- one at a time, oldest first
  local up = computer.uptime()
  if not p or (not force and up - TX.try < 10) then return end
  TX.try = up
  if pf.unsaved then ST.saveAcct(); if pf.unsaved then return end end      -- never send what isn't on the disk
  local msg = serialization.serialize({ n = pf.owner, g = T.tag, q = p.q, t = p.t, s = p.s, r = p.r, c = p.c })
  if GV.addr and govOnline() then pcall(wlan.send, GV.addr, CONFIG.GOV_PORT, "GOV", "TAX", msg)
  else pcall(wlan.broadcast, CONFIG.GOV_PORT, "GOV", "TAX", msg) end
end
local function taxCollect()
  local T, pf = taxes()
  local t = now()
  if not T.on or not realTime(t) then return end
  if not GV.at and computer.uptime() - TX.t0 < 45 then return end      -- just started: hear today's rates first
  local last = lastPayday(t)
  if not T.last then T.last = last; ST.saveAcct(); return end
  if last - T.last < T.days then return end
  local bill, pay = taxBill(), {}
  local left = max(0, ST.free())                  -- savings that aren't held for short options
  for _, k in ipairs(TK) do
    local due = cents(bill[k] + (T.owe[k] or 0))
    pay[k] = min(due, floor(left * 100 + 1e-6) / 100)
    left = left - pay[k]
    T.owe[k] = cents(due - pay[k])
  end
  T.last = last
  T.a = { s = 0, r = min(0, T.a.r or 0), c = 0 }  -- trading losses count against later profits
  local amt = cents(sum3(pay))
  if amt > 0 then
    if not T.tag then T.tag = string.format("%s-%d-%d", wlan.address:sub(1, 4), floor(t), math.random(1000, 9999)) end
    T.q = (T.q or 0) + 1
    T.pend[#T.pend + 1] = { q = T.q, t = floor(t), s = pay.s, r = pay.r, c = pay.c }
    table.insert(T.hist, 1, { t = floor(t), s = pay.s, r = pay.r, c = pay.c })
    while #T.hist > 60 do table.remove(T.hist) end
    local w = {}
    for _, k in ipairs(TK) do
      T.paid[k] = cents((T.paid[k] or 0) + pay[k])
      if pay[k] > 0 then w[#w + 1] = ({ s = "salary", r = "trading", c = "casino" })[k] end
    end
    ST.bankTx(-amt, "TAX", "Taxes · " .. table.concat(w, ", "))
    pf.deposits = pf.deposits - amt               -- not a trading loss
  end
  ST.saveAcct()
  V.sig = nil
  announce()
  taxSend(true)
end
local function taxAnswer(tag, q)                  -- TAXOK: the money is in the Government's account
  local T = taxes()
  local p = T.pend[1]
  if not p or tag ~= T.tag or tonumber(q) ~= p.q then return end
  table.remove(T.pend, 1)
  ST.saveAcct()
  V.sig = nil
  announce()
  taxSend(true)
end
local function pctTxt(v) return (string.format("%.2f", v or 0):gsub("0+$", ""):gsub("%.$", "")) .. "%" end
local function everyTxt(d) return d == 1 and "every day" or ("every " .. d .. " days") end
-- the Government account + tax totals (in INFO, and broadcast after every payment)
local function acctNews(a)
  if type(a) ~= "table" or not tonumber(a.b) then return end
  local days = {}
  for v in tostring(a.d or ""):gmatch("[^,]+") do days[#days + 1] = tonumber(v) or 0 end
  E.gov = { b = tonumber(a.b), at = now(), s = tonumber(a.s) or 0, r = tonumber(a.r) or 0, c = tonumber(a.c) or 0, days = days }
  V.sig = nil
end
-- rates from the Government; true = something changed
local function taxNews(x)
  if type(x) ~= "table" then return end
  local T = taxes()
  local new = { on = x.on == true, days = max(1, min(30, floor(tonumber(x.days) or 1))), r = {} }
  for _, k in ipairs(TK) do new.r[k] = max(0, min(100, tonumber(x[k]) or 0)) end
  local same = (T.on == true) == new.on and T.days == new.days
  for _, k in ipairs(TK) do same = same and T.r[k] == new.r[k] end
  if same then return end
  local was = T.on == true
  T.r, T.days, T.on = new.r, new.days, new.on
  if was ~= new.on then                           -- only income from now on counts
    T.a, T.last = {}, nil
    if new.on and realTime(now()) then T.last = lastPayday(now()) end
  end
  if was or new.on then
    showOrQueue(function()
      if not new.on then
        dialog("Taxes", { "The Government turned taxes off." }, { { "OK" } })
        return
      end
      dialog("Taxes", { was and "The Government changed the taxes:" or "The Government turned taxes on:", "",
        "  Salary             " .. pctTxt(new.r.s), "  Trading profit     " .. pctTxt(new.r.r), "  Casino winnings    " .. pctTxt(new.r.c), "",
        "They are taken from your savings " .. everyTxt(new.days) .. " at payday.", "See Bank > Taxes." }, { { "OK" } })
    end)
  end
  return true
end

-- sent with every check-in: this Lymanos pays taxes, what it owes and what is on its way
taxStatus = function()
  local T = taxes()
  return serialization.serialize({ v = 1, o = cents(sum3(T.owe)), w = cents(taxPending()) })
end

---------------------------------------------------------------- economy
local function mine()
  local pf = ST.acct()
  local _, inv = ST.holdings()
  return pf.cash, inv
end
local function houseWallet()
  local w, live = CAS.houseWallet()
  if w then E.house = { w = w, at = now() } end
  return E.house and E.house.w, live
end
-- all players (me included, live) -> list sorted by total, totals
local function economy()
  local s, p = mine()
  for _, u in pairs(E.users) do u.me = nil end
  E.users[PLAYER_NAME] = { s = s, p = p, x = taxPending(), sal = salary() or 0, at = now(), me = true }
  local list, ts, tp, sal = {}, 0, 0, 0
  local gv = E.gov and E.gov.b or 0              -- Government account + taxes on their way to it
  for name, u in pairs(E.users) do
    list[#list + 1] = { name = name, u = u }
    ts, tp, sal = ts + (u.s or 0), tp + (u.p or 0), sal + (u.sal or 0)
    gv = gv + (u.x or 0)
  end
  table.sort(list, function(a, b) return (a.u.s + a.u.p) > (b.u.s + b.u.p) end)
  local hw = houseWallet() or 0
  return ts + tp + hw + gv, list, ts, tp, hw, sal, gv
end

announce = function()
  local s, p = mine()
  V.lastStat = computer.uptime()
  pcall(wlan.broadcast, CONFIG.BANK_PORT, "BANK", "STAT",
    serialization.serialize({ n = PLAYER_NAME, s = cents(s), p = cents(p), sal = salary() or 0, x = cents(taxPending()) }))
end

-- the Government's answer: this player's salary and any bonuses not paid yet
local function onGov(from, kind, a, b2)
  if CONFIG.GOV_ADDR and from:sub(1, #CONFIG.GOV_ADDR) ~= CONFIG.GOV_ADDR then return end
  if kind == "HELLO" then govSync(); return end           -- the Government just started
  if kind == "TAXOK" then return taxAnswer(a, b2) end
  if kind == "ACCT" then
    local ok, t = pcall(serialization.unserialize, a)
    return ok and acctNews(t)
  end
  if kind ~= "INFO" then return end
  local ok, t = pcall(serialization.unserialize, a)
  if not ok or type(t) ~= "table" or t.n ~= PLAYER_NAME then return end
  GV.at, GV.addr = computer.uptime(), from
  GV.gov = type(t.gov) == "string" and t.gov:sub(1, 30) or "the Government"
  local pf = ST.acct()
  acctNews(t.acct)
  local save, oldSal, newSal = taxNews(t.tax) or false, pf.govSal, nil
  local sal = tonumber(t.sal)
  if sal and sal >= 0 and sal < 1e12 then
    sal = cents(sal)
    if sal ~= pf.govSal then pf.govSal, newSal, save = sal, sal, true end
  end
  pf.bids = pf.bids or {}
  local got, lines, acks = 0, {}, {}
  for _, b in ipairs(type(t.b) == "table" and t.b or {}) do
    local id = type(b) == "table" and type(b.id) == "string" and b.id:sub(1, 40) or nil
    local amt = id and tonumber(b.amt)
    if id and amt and amt > 0 and amt < 1e12 then
      acks[#acks + 1] = id
      local have = false
      for _, x in ipairs(pf.bids) do if x == id then have = true; break end end
      if not have then
        amt = cents(amt)
        local memo = (tostring(b.m or ""):gsub("[%c\t]", " ")):sub(1, 40)
        ST.bankTx(amt, "BONUS", memo ~= "" and ("Bonus · " .. memo) or "Government bonus")
        pf.deposits = pf.deposits + amt          -- new money, not trading profit
        pf.bids[#pf.bids + 1] = id
        while #pf.bids > 200 do table.remove(pf.bids, 1) end
        got = got + amt
        lines[#lines + 1] = "  " .. money(amt) .. (memo ~= "" and ("   " .. memo) or "")
        save = true
      end
    end
  end
  if save then ST.saveAcct() end                 -- saved first: only then is the Government told "paid"
  for _, id in ipairs(acks) do pcall(wlan.send, from, CONFIG.GOV_PORT, "GOV", "BONUSOK", id, PLAYER_NAME) end
  if not save then return end
  V.sig = nil
  announce()
  if got > 0 then
    local msg = { "You received " .. (#lines == 1 and "a bonus" or (#lines .. " bonuses")) .. " from " .. GV.gov .. "!", "" }
    for i, l in ipairs(lines) do
      if i > 5 then msg[#msg + 1] = "  ... and " .. (#lines - 5) .. " more"; break end
      msg[#msg + 1] = l
    end
    msg[#msg + 1] = ""
    msg[#msg + 1] = money(got) .. " was added to your savings account."
    showOrQueue(function() dialog("Government Bonus", msg, { { "OK" } }) end)
  end
  if newSal and oldSal then
    showOrQueue(function()
      dialog("Salary Changed", { "The Government changed your salary:",
        money(oldSal) .. " a year  ->  " .. money(newSal) .. " a year",
        "That is " .. money(salaryDaily()) .. " every day at " .. clockText(CONFIG.PAYDAY_HOUR or 21, CONFIG.PAYDAY_MINUTE or 0) .. " ET." },
        { { "OK" } })
    end)
  end
end

local function onMessage(from, kind, a)
  if kind ~= "STAT" then return end
  local ok, t = pcall(serialization.unserialize, a)
  if not ok or type(t) ~= "table" or type(t.n) ~= "string" or t.n == PLAYER_NAME then return end
  if t.gone then                                 -- a bot that was removed or renamed (lymanosbot.lua)
    if E.users[t.n:sub(1, 24)] then E.users[t.n:sub(1, 24)] = nil; V.sig = nil end
    return
  end
  E.users[t.n:sub(1, 24)] = { b = t.b and 1 or nil, s = tonumber(t.s) or 0, p = tonumber(t.p) or 0, x = tonumber(t.x), sal = tonumber(t.sal) or 0, at = now(), addr = from }
end

local function saveEcon()
  local users = {}
  for name, u in pairs(E.users) do users[name] = { s = u.s, p = u.p, x = u.x, sal = u.sal, at = u.at, b = u.b } end
  local hv = {}
  for i, v in ipairs(E.hv) do hv[i] = string.format("%.2f", v) end
  writeFile(CONFIG.ECON_FILE, serialization.serialize({ users = users, house = E.house, gov = E.gov,
    t0 = E.ht[1], hv = table.concat(hv, ",") }))
  V.lastSave = computer.uptime()
end
local function loadEcon()
  E.users, E.house, E.gov, E.ht, E.hv = {}, nil, nil, {}, {}
  local raw = readFile(CONFIG.ECON_FILE)
  if not raw then return end
  local ok, t = pcall(serialization.unserialize, raw)
  if not ok or type(t) ~= "table" then return end
  if type(t.users) == "table" then
    for name, u in pairs(t.users) do
      if type(u) == "table" then E.users[name] = { s = tonumber(u.s) or 0, p = tonumber(u.p) or 0, x = tonumber(u.x), sal = tonumber(u.sal) or 0, at = tonumber(u.at), b = u.b and 1 or nil } end
    end
  end
  if type(t.house) == "table" and tonumber(t.house.w) then E.house = { w = tonumber(t.house.w), at = tonumber(t.house.at) } end
  if type(t.gov) == "table" and tonumber(t.gov.b) then E.gov = t.gov; if type(E.gov.days) ~= "table" then E.gov.days = {} end end
  local t0 = tonumber(t.t0)
  if t0 and type(t.hv) == "string" then
    local i = 0
    for v in t.hv:gmatch("[^,]+") do
      E.ht[#E.ht + 1], E.hv[#E.hv + 1] = t0 + i * HIST_STEP, tonumber(v) or 0
      i = i + 1
    end
  end
end
-- one point per 15 minutes (gaps while Lymanos was off are filled flat)
local function record()
  local t = now()
  if not realTime(t) then return end
  local slot = floor(t / HIST_STEP) * HIST_STEP
  local size = economy()
  local last = E.ht[#E.ht]
  if last and slot <= last then E.hv[#E.hv] = size; return end
  if last and slot - last > HIST_STEP then
    local lv = E.hv[#E.hv]
    for tt = last + HIST_STEP, min(slot - HIST_STEP, last + HIST_STEP * HIST_N), HIST_STEP do E.ht[#E.ht + 1], E.hv[#E.hv + 1] = tt, lv end
  end
  E.ht[#E.ht + 1], E.hv[#E.hv + 1] = slot, size
  while #E.ht > HIST_N do table.remove(E.ht, 1); table.remove(E.hv, 1) end
end

---------------------------------------------------------------- the bank page
local function header()
  fill(X0, HY, CW, 1, C.bar)
  text(X0 + 1, HY, (CONFIG.BANK_NAME or "Lymanos Bank"), C.green, C.bar)
  local x = X0 + floor(CW / 2) - 19
  for _, t in ipairs({ { "assets", "   Assets   " }, { "economy", "   Economy   " }, { "taxes", "   Taxes   " } }) do
    local on = V.tab == t[1]
    text(x, HY, t[2], on and C.white or C.ink, on and C.blue or 0xE1E1E1)
    region(V.reg, x, HY, #t[2], 1, function() V.tab, V.scroll = t[1], 0; BANK.drawWindow() end)
    x = x + #t[2] + 1
  end
  textW(X1 - 40, HY, 40, "Welcome, " .. tostring(PLAYER_NAME) .. " ", C.dim, C.bar, "right")
end

local TXKIND = { SALARY = C.mint, BONUS = 0xE0A100, CASINO = C.violet, STOCK = C.blue, OPTION = C.teal, ADJUST = C.gold, OPEN = C.green, PRIZE = 0xD0459A, DIVIDEND = C.green2, TAX = C.red }
local function txList()
  local pf = ST.acct()
  local x, y, w = LX, TOP + 16, LW
  local n = #pf.bank
  V.scroll = max(0, min(V.scroll, n - TXROWS))
  card(x, y, w, BOT - y + 1, "TRANSACTIONS", n > TXROWS
    and string.format("%d-%d of %d  ·  scroll for more", V.scroll + 1, min(n, V.scroll + TXROWS), n)
    or (n .. (n == 1 and " transaction" or " transactions")))
  if V.full then
    cells(x + 2, y + 2, { { 8, "DATE", C.dim }, { LW - 40, "DESCRIPTION", C.dim }, { 13, "AMOUNT", C.dim, "right" }, { 1 }, { 14, "BALANCE", C.dim, "right" } })
  end
  for r = 1, TXROWS do
    local yy = y + 2 + r
    local line = pf.bank[r + V.scroll]
    if line then
      local t, kind, amt, bal, desc = line:match("^(%d+)\t(%u+)\t(%S+)\t(%S+)\t(.*)$")
      t, amt, bal = tonumber(t), tonumber(amt) or 0, tonumber(bal) or 0
      cells(x + 1, yy, { { 1 }, { 7, t and realTime(t) and dayStamp(t) or "--", C.dim }, { 2, "●", TXKIND[kind] or C.dim },
        { LW - 41, desc or "" }, { 13, (amt > 0 and "+" or "") .. money(amt), amt > 0 and C.green2 or C.ink, "right" }, { 1 },
        { 14, money(bal), C.dim, "right" }, { 1 } })
    else
      textW(x + 1, yy, w - 2, (n == 0 and r == 2) and "  No transactions yet." or "", C.dim, C.white)
    end
  end
end

local function drawAssets()
  local pf = ST.acct()
  local t = now()
  -- savings
  card(LX, TOP + 1, LW, 8, "SAVINGS ACCOUNT  ····" .. acctNo(), "● Open")
  text(LX + LW - 8, TOP + 1, "●", C.mint, C.white)
  bigMoney(LX + 2, TOP + 3, LW - 4, pf.cash, C.green, C.white)
  local inM, outM = 0, 0
  local e = realTime(t) and toEastern(t)
  for _, line in ipairs(pf.bank) do
    local tt, kind, amt = line:match("^(%d+)\t(%u+)\t(%S+)")
    tt, amt = tonumber(tt), tonumber(amt) or 0
    if e and tt and realTime(tt) and kind ~= "OPEN" then
      local e2 = toEastern(tt)
      if e2.month == e.month and e2.year == e.year then
        if amt > 0 then inM = inM + amt else outM = outM - amt end
      end
    end
  end
  cells(LX + 2, TOP + 7, { { 22, "Available balance", C.dim }, { LW - 26, "This month  +" .. money(inM) .. "  ·  -" .. money(outM), C.dim, "right" } })
  -- salary
  card(LX, TOP + 10, LW, 5, "SALARY", "set by the Government · " .. (govOnline() and "online" or "offline"))
  local sal = salary()
  if sal and sal > 0 then
    cells(LX + 2, TOP + 12, { { 22, money(sal) .. " / year" },
      { LW - 26, money(salaryDaily()) .. " deposited daily at " .. clockText(CONFIG.PAYDAY_HOUR or 21, CONFIG.PAYDAY_MINUTE or 0) .. " ET", C.dim, "right" } })
    V.payY = TOP + 13
  elseif sal then
    textW(LX + 2, TOP + 12, LW - 4, "The Government has set no salary for you.", C.dim, C.white)
    textW(LX + 2, TOP + 13, LW - 4, "", C.dim, C.white)
    V.payY = nil
  else
    textW(LX + 2, TOP + 12, LW - 4, "Waiting for the Government server to send your salary.", C.dim, C.white)
    textW(LX + 2, TOP + 13, LW - 4, "Paydays are kept until then (up to " .. (CONFIG.SALARY_BACKPAY_DAYS or 30) .. " days).", C.dim, C.white)
    V.payY = nil
  end
  txList()
  -- investments
  local list, inv = ST.holdings()
  card(RX, TOP + 1, RW, 8, "INVESTMENTS", "held in Brokerage")
  bigMoney(RX + 2, TOP + 3, RW - 4, inv, C.ink, C.white)
  cells(RX + 2, TOP + 7, { { 20, "Portfolio value", C.dim }, { RW - 24, "Net worth " .. money(pf.cash + inv), C.green, "right" } })
  -- allocation
  card(RX, TOP + 10, RW, 9, "ALLOCATION")
  -- allocation, diversity and shares use what you own; short options (negative
  -- value: what it would cost to buy them back) only lower the total above
  local by, gross = {}, 0
  for _, h in ipairs(list) do if h.value > 0 then by[h.kind] = (by[h.kind] or 0) + h.value; gross = gross + h.value end end
  inv = gross
  local parts = {}
  for _, c in ipairs(CLASS) do if (by[c[1]] or 0) > 0 then parts[#parts + 1] = { by[c[1]], c[3], c[2] } end end
  local iw = RW - 4
  if inv > 0 then
    stackBar(RX + 2, TOP + 12, iw, parts, inv)
    for k = 0, 1 do
      local a, b = parts[k * 2 + 1], parts[k * 2 + 2]
      local function lbl(p) return p and (p[3] .. "  " .. pct(p[1] / inv * 100) .. "  " .. short(p[1])) or "" end
      cells(RX + 2, TOP + 14 + k, { { 2, a and "■" or "", a and a[2] }, { 30, lbl(a) }, { 2, b and "■" or "", b and b[2] }, { iw - 34, lbl(b) } })
    end
    -- diversity: effective number of holdings = 1 / sum(weight^2)
    local hh = 0
    for _, h in ipairs(list) do if h.value > 0 then hh = hh + (h.value / inv) ^ 2 end end
    local eff = hh > 0 and 1 / hh or 0
    local word = eff >= 6 and "well diversified" or (eff >= 3 and "diversified" or (eff >= 1.5 and "concentrated" or "very concentrated"))
    textW(RX + 2, TOP + 17, iw, string.format("Diversity %.1f (%s)  ·  largest %s %s", eff, word, list[1].label, pct(list[1].value / inv * 100)), C.dim, C.white)
  else
    fill(RX + 2, TOP + 12, iw, 1, C.line)
    textW(RX + 2, TOP + 14, iw, "Nothing invested yet.", C.dim, C.white)
    textW(RX + 2, TOP + 15, iw, "", C.dim, C.white)
    textW(RX + 2, TOP + 17, iw, "", C.dim, C.white)
  end
  -- holdings (its layout changes between "none" and a list: tick() redraws fully then)
  local hy = TOP + 20
  card(RX, hy, RW, BOT - hy + 1, "HOLDINGS", #list > 0 and (#list .. " position" .. (#list == 1 and "" or "s")) or nil)
  if #list == 0 then
    textW(RX + 2, hy + 3, iw, "Buy stocks, crypto or options in the Brokerage app;", C.dim, C.white)
    textW(RX + 2, hy + 4, iw, "they are listed here with their share of your portfolio.", C.dim, C.white)
    linkBtn(RX + 2, hy + 6, "  Open Brokerage  ", function() openStockApp(); drawAll() end)
    return
  end
  if V.full then
    cells(RX + 2, hy + 2, { { 20, "HOLDING", C.dim }, { 10, "QTY", C.dim, "right" }, { 1 }, { 13, "VALUE", C.dim, "right" }, { 2 }, { 19, "SHARE", C.dim } })
  end
  local stale = false
  local bw = RW - 56
  for i = 1, BOT - hy - 3 do
    local h = list[i]
    local yy = hy + 2 + i
    if h then
      local col = C.dim
      for _, c in ipairs(CLASS) do if c[1] == h.kind then col = c[3] end end
      cells(RX + 2, yy, { { 2, "■", col }, { 18, h.label .. (h.live and "" or "*") }, { 10, h.qty, C.dim, "right" }, { 1 },
        { 13, money(h.value), C.ink, "right" }, { 2 } })
      local share = inv > 0 and h.value / inv or 0
      local fw = share > 0 and max(1, floor(share * bw + 0.5)) or 0
      if fw > 0 then fill(RX + 48, yy, fw, 1, col) end
      if fw < bw then fill(RX + 48 + fw, yy, bw - fw, 1, C.pale) end
      cells(RX + 48 + bw, yy, { { 1 }, { 5, pct(share * 100), C.dim } })
      if not h.live then stale = true end
    else
      textW(RX + 2, yy, iw, "", C.ink, C.white)
    end
  end
  textW(RX + 2, BOT, iw, stale and "* no live price right now - shown at what you paid" or "", C.dim, C.white)
end

local function econChart(x, y, w, rows)
  local n = #E.hv
  local cv = newCanvas(w, rows * 2, C.white)
  if n < 2 then
    crender(cv, x, y)
    textW(x, y + floor(rows / 2), w, "The history fills in every 15 minutes while Lymanos runs.", C.dim, C.white, "center")
    textW(x, y + rows, w, "", C.dim, C.white)
    return
  end
  local lo, hi = math.huge, -math.huge
  for i = 1, n do lo, hi = min(lo, E.hv[i]), max(hi, E.hv[i]) end
  local span = max(hi - lo, math.abs(hi) * 0.02, 1)       -- at least 2%: small moves stay small
  local mid = (hi + lo) / 2
  lo, hi = mid - span / 2, mid + span / 2
  local pad = (hi - lo) * 0.12
  lo, hi = lo - pad, hi + pad
  local ph = rows * 2
  local function py(v) return ph - floor((v - lo) / (hi - lo) * (ph - 1) + 0.5) end
  local px0, py0
  for c = 1, w do
    local f = (c - 1) / (w - 1) * (n - 1) + 1
    local i = min(n, floor(f))
    local v = i < n and (E.hv[i] + (E.hv[i + 1] - E.hv[i]) * (f - i)) or E.hv[n]
    local yy = py(v)
    for y2 = yy + 1, ph do cset(cv, c, y2, C.pale) end
    if px0 then cline(cv, px0, py0, c, yy, C.green2) else cset(cv, c, yy, C.green2) end
    px0, py0 = c, yy
  end
  crender(cv, x, y)
  cells(x, y + rows, { { floor(w / 2), dayStamp(E.ht[1]), C.dim }, { w - floor(w / 2), "now", C.dim, "right" } })
end

local function drawEconomy()
  local size, list, ts, tp, hw, sal, gv = economy()
  local t = now()
  local lw2 = 80 + floor((CW - 142) / 2)
  local rx2, rw2 = LX + lw2 + 1, X1 - (LX + lw2 + 1)
  card(LX, TOP + 1, lw2, 8, "SIZE OF THE ECONOMY", "live")
  bigMoney(LX + 2, TOP + 3, lw2 - 4, size, C.green, C.white)
  local players, bots, pw, bw = 0, 0, 0, 0        -- people and bots (lymanosbot.lua): how many, their money
  for _, it in ipairs(list) do
    local v = (it.u.s or 0) + (it.u.p or 0)
    if it.u.b then bots, bw = bots + 1, bw + v else players, pw = players + 1, pw + v end
  end
  local who = players .. " player" .. (players == 1 and "" or "s") .. (bots > 0 and (" + " .. bots .. " bot" .. (bots == 1 and "" or "s")) or "")
  local ago
  for i = #E.ht, 1, -1 do if E.ht[i] <= t - 86400 then ago = E.hv[i]; break end end
  local ch = (ago and ago > 0) and (size - ago) or nil
  cells(LX + 2, TOP + 7, { { 58, (bots > 0 and who or ("Savings + investments of " .. who)) .. " + house + government", C.dim },
    { 18, ch and ("24h " .. (ch >= 0 and "+" or "") .. pct(ch / ago * 100)) or "", ch and (ch >= 0 and C.green2 or C.red) or C.dim, "right" } })
  local lo, hi
  for _, v in ipairs(E.hv) do lo, hi = min(lo or v, v), max(hi or v, v) end
  card(LX, TOP + 10, lw2, 14, "ECONOMY OVER TIME", lo and ("last 7 days · " .. short(lo) .. " - " .. short(hi)) or "last 7 days")
  econChart(LX + 2, TOP + 12, lw2 - 4, 10)
  card(LX, TOP + 25, lw2, BOT - TOP - 24, "WHERE THE MONEY IS")
  local parts = { { ts, C.green2, "Savings accounts" }, { tp, C.blue, "Investments" }, { hw, C.gold, "House wallet (casino)" }, { gv, C.teal, "Government account" } }
  if size > 0 then stackBar(LX + 2, TOP + 27, lw2 - 4, parts, size) end
  for i, p in ipairs(parts) do
    cells(LX + 2, TOP + 28 + i, { { 2, "■", p[2] }, { 30, p[3] }, { 20, money(p[1]), C.ink, "right" }, { 2 },
      { 10, size > 0 and pct(p[1] / size * 100) or "--", C.dim, "right" }, { lw2 - 68 } })
  end
  local hw2, live = houseWallet()
  textW(LX + 2, TOP + 33, lw2 - 4, hw2 and (live and "House wallet is live from the house server." or
    ("House server not heard from - last known wallet " .. money(hw2) .. ".")) or "The house server hasn't been heard from yet.", C.dim, C.white)
  if BOT >= TOP + 37 then                         -- people against bots
    if bots > 0 then stackBar(LX + 2, TOP + 35, lw2 - 4, { { pw, C.green2 }, { bw, C.violet } }, max(pw + bw, 1))
    else fill(LX + 2, TOP + 35, lw2 - 4, 1, C.white) end
    cells(LX + 2, TOP + 36, bots > 0 and { { 2, "■", C.green2 }, { 7, "People" }, { 28, short(pw) .. "  " .. pct(pw / max(pw + bw, 1) * 100), C.ink },
      { 2, "■", C.violet }, { 5, "Bots" }, { lw2 - 48, short(bw) .. "  " .. pct(bw / max(pw + bw, 1) * 100), C.ink } } or { { lw2 - 4 } })
  end
  -- salary
  card(rx2, TOP + 1, rw2, 8, "SALARY")
  local vw = rw2 - 22
  cells(rx2 + 2, TOP + 3, { { 18, "Your salary", C.dim }, { vw, salary() and (money(salary()) .. " / year") or "waiting for the Government", C.ink, "right" } })
  cells(rx2 + 2, TOP + 4, { { 18, "Paid daily", C.dim }, { vw, money(salaryDaily()) .. " at " .. clockText(CONFIG.PAYDAY_HOUR or 21, CONFIG.PAYDAY_MINUTE or 0) .. " ET", C.ink, "right" } })
  cells(rx2 + 2, TOP + 5, { { 18, bots > 0 and "Players + bots" or "All players", C.dim }, { vw, "+" .. money(cents(sal / 365)) .. " new money / day", C.green2, "right" } })
  V.payY2 = TOP + 7
  -- players (+ the house as the last row)
  local py0 = TOP + 10
  card(rx2, py0, rw2, BOT - py0 + 1, "PLAYERS", (bots > 0 and who or players) .. " + house" .. (E.gov and " + government" or ""))
  if V.full then
    cells(rx2 + 2, py0 + 2, { { 16, "NAME", C.dim }, { 12, "SAVINGS", C.dim, "right" }, { 1 }, { 12, "INVESTED", C.dim, "right" }, { 1 }, { 9, "SHARE", C.dim, "right" }, { 4 } })
    textW(rx2 + 2, BOT, rw2 - 4, "● online now   ● last known values (click to forget)", C.dim, C.white)
    text(rx2 + 2, BOT, "●", C.mint, C.white); text(rx2 + 17, BOT, "●", C.line, C.white)
  end
  local rows = BOT - py0 - 4
  V.names = {}
  local govRow = E.gov and min(#list + (hw ~= 0 and 2 or 1), rows) or nil
  local houseRow = (hw and hw ~= 0) and min(#list + 1, govRow and rows - 1 or rows) or nil
  for i = 1, rows do
    local yy = py0 + 2 + i
    local it = list[i]
    if i == houseRow then
      cells(rx2 + 2, yy, { { 2, "◆", C.gold }, { 14, "The House" }, { 12, short(hw), C.ink, "right" }, { 1 }, { 12 }, { 1 },
        { 9, size > 0 and pct(hw / size * 100) or "--", C.dim, "right" }, { 4 } })
    elseif i == govRow then
      cells(rx2 + 2, yy, { { 2, "◆", C.teal }, { 14, "The Government" }, { 12, short(gv), C.ink, "right" }, { 1 }, { 12 }, { 1 },
        { 9, size > 0 and pct(gv / size * 100) or "--", C.dim, "right" }, { 4 } })
    elseif it then
      local u = it.u
      local fresh = u.me or (u.at and t - u.at < 60)
      V.names[i] = it.name
      cells(rx2 + 2, yy, { { 2, "●", fresh and C.mint or C.line }, { 14, it.name .. (u.me and " (you)" or "") },
        { 12, short(u.s), C.ink, "right" }, { 1 }, { 12, short(u.p), C.ink, "right" }, { 1 },
        { 9, size > 0 and pct((u.s + u.p) / size * 100) or "--", C.dim, "right" }, { 4, u.b and " bot" or "", C.violet } })
    else
      textW(rx2 + 2, yy, rw2 - 4, "", C.ink, C.white)
    end
    if V.full then region(V.reg, rx2 + 2, yy, rw2 - 4, 1, function() BANK.forget(V.names[i]) end) end
  end
end
-- take somebody who isn't online any more off the list (they come back if they announce themselves again)
local function forget(name)
  local u = name and E.users[name]
  if not u or u.me or (u.at and now() - u.at < 60) then return end
  dialog("Forget " .. name, { "Take " .. name .. " (" .. money((u.s or 0) + (u.p or 0)) .. ", last known) out of the economy here?",
    "They come back by themselves when they are online again." },
    { { "Forget", function() E.users[name] = nil; V.sig = nil; saveEcon() end }, { "Cancel" } })
end

---------------------------------------------------------------- the Taxes tab
local function barChart(x, y, w, rows, list, col)      -- one bar per day, today on the right
  local cv = newCanvas(w, rows * 2, C.white)
  local n, top = #list, 0
  for _, v in ipairs(list) do top = max(top, v) end
  local bw = max(1, floor(w / max(1, n)))
  local x0 = w - bw * n
  for i, v in ipairs(list) do
    local h = top > 0 and v > 0 and max(1, floor(v / top * (rows * 2 - 1) + 0.5)) or 0
    for cx = 1, max(1, bw - 1) do
      cset(cv, x0 + (i - 1) * bw + cx, rows * 2, C.line)
      for k = 0, h - 1 do cset(cv, x0 + (i - 1) * bw + cx, rows * 2 - k, col) end
    end
  end
  crender(cv, x, y)
  return top
end
local TCOL = { s = C.green2, r = C.blue, c = C.violet }
local function taxDue(t)                          -- when the next bill is taken
  local T = taxes()
  if not (T.on and T.last and realTime(t)) then return end
  local n = max(1, T.last + T.days - lastPayday(t))
  return secondsToPayday(t) + (n - 1) * 86400, n
end
local function drawTaxes()
  local T = taxes()
  local iw = LW - 4
  local bill, inc = taxBill(true)
  local owed = sum3(T.owe)
  -- the next bill
  card(LX, TOP + 1, LW, 8, "YOUR NEXT TAX BILL", T.on and "estimate" or "taxes are off")
  bigMoney(LX + 2, TOP + 3, iw, T.on and sum3(bill) + owed or 0, T.on and C.red or C.dim, C.white)
  -- what it is made of
  card(LX, TOP + 10, LW, 8, "HOW IT ADDS UP", T.on and "since the last bill" or "")
  cells(LX + 2, TOP + 12, { { iw - 46, "INCOME", C.dim }, { 18, "AMOUNT", C.dim, "right" }, { 11, "RATE", C.dim, "right" }, { 17, "TAX", C.dim, "right" } })
  for i, k in ipairs(TK) do
    cells(LX + 2, TOP + 12 + i, { { 2, "■", TCOL[k] }, { iw - 48, TNAME[k] }, { 18, money(inc[k]), inc[k] < 0 and C.red or C.ink, "right" },
      { 11, pctTxt(T.r[k]), C.dim, "right" }, { 17, T.on and money(bill[k]) or "--", C.ink, "right" } })
  end
  textW(LX + 2, TOP + 16, iw, owed > 0 and ("Still owed from earlier bills: " .. money(owed)) or
    ((inc.r < 0) and "Trading losses are kept and lower the tax on later profits." or "Bonuses, dividends and Prize Wheel prizes are not taxed."), owed > 0 and C.red or C.dim, C.white)
  textW(LX + 2, TOP + 17, iw, "Salary includes the paydays still to come before this bill.", C.dim, C.white)
  -- payments
  local y = TOP + 19
  local wait = taxPending()
  card(LX, y, LW, BOT - y + 1, "YOUR TAX PAYMENTS", wait > 0 and (money(wait) .. " waiting for the Government") or (#T.hist > 0 and "newest first" or ""))
  local cw = floor((iw - 9) / 4)
  if V.full then
    cells(LX + 2, y + 2, { { iw - cw * 4, "DATE", C.dim }, { cw, "SALARY", C.dim, "right" }, { cw, "TRADING", C.dim, "right" }, { cw, "CASINO", C.dim, "right" }, { cw, "TOTAL", C.dim, "right" } })
  end
  for i = 1, BOT - y - 3 do
    local p = T.hist[i]
    if p then
      local function m(v) return (v or 0) > 0 and short(v) or "--" end
      cells(LX + 2, y + 2 + i, { { iw - cw * 4, dayStamp(p.t), C.dim }, { cw, m(p.s), C.ink, "right" }, { cw, m(p.r), C.ink, "right" },
        { cw, m(p.c), C.ink, "right" }, { cw, short(sum3(p)), C.red, "right" } })
    else textW(LX + 2, y + 2 + i, iw, (i == 2 and #T.hist == 0) and "No taxes paid yet." or "", C.dim, C.white) end
  end
  textW(LX + 2, BOT, iw, "Total paid  " .. money(sum3(T.paid)), C.ink, C.white)
  -- the government account
  local G, rw = E.gov, RW - 4
  card(RX, TOP + 1, RW, 8, "GOVERNMENT ACCOUNT", G and (govOnline() and "live" or "last known") or "not heard yet")
  bigMoney(RX + 2, TOP + 3, rw, G and G.b or 0, C.green, C.white)
  textW(RX + 2, TOP + 7, rw, "All the taxes players have paid. Part of the economy.", C.dim, C.white)
  local all = sum3(G)
  card(RX, TOP + 10, RW, 8, "COLLECTED FROM EVERYONE", "all time · " .. short(all))
  local parts = {}
  for i, k in ipairs(TK) do parts[i] = { G and G[k] or 0, TCOL[k] } end
  if all > 0 then stackBar(RX + 2, TOP + 12, rw, parts, all) else fill(RX + 2, TOP + 12, rw, 1, C.line) end
  for i, k in ipairs(TK) do
    cells(RX + 2, TOP + 13 + i, { { 2, "■", TCOL[k] }, { rw - 30, TNAME[k] }, { 18, money(parts[i][1]), C.ink, "right" }, { 10, all > 0 and pct(parts[i][1] / all * 100) or "--", C.dim, "right" } })
  end
  card(RX, TOP + 19, RW, BOT - TOP - 18, "COLLECTED PER DAY", "last 30 days")
  local rows = BOT - TOP - 23
  local days = G and G.days or {}
  local top = barChart(RX + 2, TOP + 21, rw, rows, days, C.green2)
  local today = days[#days] or 0
  cells(RX + 2, TOP + 21 + rows, { { rw - 34, top > 0 and ("best day " .. short(top)) or "Nothing collected yet.", C.dim }, { 34, "today " .. money(today), C.dim, "right" } })
end

-- the "next salary" line: repainted every second in place
local function drawCountdown()
  if V.tab == "taxes" then
    local s, n = taxDue(now())
    local when = paydayText(now())
    textW(LX + 2, TOP + 7, LW - 4, s and ("Taken from your savings " .. (n == 1 and when or ("in " .. n .. " paydays")) .. "  ·  in " .. (n == 1 and "" or floor(s / 86400) .. "d ") .. fmtDurLong(n == 1 and s or s % 86400))
      or (taxes().on and "" or "The Government isn't collecting taxes right now."), C.dim, C.white)
    return
  end
  if (salary() or 0) <= 0 then return end
  local t = now()
  if not realTime(t) then return end
  local when, s = paydayText(t)
  if V.tab == "assets" and V.payY then
    textW(LX + 2, V.payY, LW - 4, "Next deposit " .. money(salaryDaily()) .. " " .. when .. "  ·  in " .. fmtDurLong(s), C.green2, C.white)
  elseif V.tab == "economy" and V.payY2 then
    textW(LX + 83 + floor((CW - 142) / 2), V.payY2, X1 - LX - 85 - floor((CW - 142) / 2), "Next payday " .. when .. " · in " .. fmtDurLong(s), C.green2, C.white)
  end
end

local function drawStatus()
  fill(X0, SY, CW, 1, K.face)
  local _, live = houseWallet()
  textW(X0 + 1, SY, 90, V.tab == "taxes" and "The Government sets the rates. Taxes go into the Government account."
    or V.tab == "assets" and "Savings are spent by Brokerage and Casino and paid back into this account."
    or "Economy = every player's savings + investments + house wallet + Government account.", K.sh2, K.face)
  textW(X1 - 49, SY, 49, "house " .. (live and "online" or "offline")
    .. "  ·  government " .. (govOnline() and "online" or "offline"), K.sh, K.face, "right")
end

-- the layout: when it changes the page needs a full draw, otherwise a refresh is enough
local function layout()
  if V.tab ~= "assets" then return V.tab end
  local list = ST.holdings()
  return "assets" .. (#list > 0 and "+" or "-")
end
-- what's shown: when it changes the contents are repainted (no clearing)
local function signature()
  local pf = ST.acct()
  local _, inv = ST.holdings()
  local s = string.format("%.2f|%.2f|%d|%s|%d|%s|%s", pf.cash, inv, #pf.bank, pf.bank[1] or "", V.scroll,
    tostring(pf.govSal), tostring(govOnline()))
  if V.tab == "economy" then
    local size, list = economy()
    local _, live = houseWallet()
    s = s .. string.format("|%.2f|%d|%d|%s", size, #list, #E.hv, tostring(live))
  elseif V.tab == "taxes" then
    local T = taxes()
    s = s .. string.format("|%s|%d|%.2f|%.2f|%.2f|%d|%.2f", tostring(T.on), T.days, sum3(T.a), sum3(T.owe), taxPending(), #T.hist, E.gov and E.gov.b or -1)
  end
  return s
end

local function drawWindow()
  V.reg, V.full = {}, true
  place()
  UI.frame("Bank - " .. (V.tab == "assets" and "Assets" or V.tab == "taxes" and "Taxes" or "Economy"))
  header()
  fill(X0, TOP, CW, BOT - TOP + 1, C.page)
  if V.tab == "assets" then drawAssets() elseif V.tab == "taxes" then drawTaxes() else drawEconomy() end
  V.full = false
  drawCountdown()
  drawStatus()
  V.lay, V.sig = layout(), signature()
end

local function aboutBank()
  dialog("About " .. (CONFIG.BANK_NAME or "Lymanos Bank"), {
    "Your savings account is where your money lives. Brokerage buys and Casino",
    "bets are paid from it; stock sales, option payouts and winnings go back in.",
    "Stocks, crypto and options stay in Brokerage and are shown here.",
    "Salary: " .. (salary() and (money(salary()) .. " a year, paid as " .. money(salaryDaily()) .. " every day at "
      .. clockText(CONFIG.PAYDAY_HOUR or 21, CONFIG.PAYDAY_MINUTE or 0) .. " ET.") or "not received from the Government yet."),
    "Your salary and bonuses are set on the Government server (lymanosgov, port " .. CONFIG.GOV_PORT .. ").",
    "Missed paydays are paid when Lymanos runs again (up to " .. (CONFIG.SALARY_BACKPAY_DAYS or 30) .. " days).",
  }, { { "OK" } })
end
local function closeBank() V.open = false; activeApp = nil; drawAll() end
local function bankMenus()
  return {
    { "Bank", function() return {
        { "About the Bank...", aboutBank },
        { "-" },
        { "Open Brokerage", function() openStockApp() end },
        { "Open Casino", function() CAS.open() end },
        { "-" },
        { "Close Bank", closeBank },
      } end },
    { "View", function() return {
        { (V.tab == "assets" and "● " or "  ") .. "Assets", function() V.tab = "assets" end },
        { (V.tab == "economy" and "● " or "  ") .. "Economy", function() V.tab = "economy" end },
        { (V.tab == "taxes" and "● " or "  ") .. "Taxes", function() V.tab = "taxes" end },
      } end },
  }
end

local function refresh()
  if V.tab == "assets" then drawAssets() elseif V.tab == "taxes" then drawTaxes() else drawEconomy() end
  drawCountdown()
end

local function tick()
  local up = computer.uptime()
  if GV.name ~= PLAYER_NAME or up - GV.lastSync >= (CONFIG.GOV_SYNC or 30) then govSync() end
  paySalary()
  taxCollect()
  taxSend()
  if up - V.lastStat >= 20 then announce() end
  if up - V.lastRec >= 60 then
    V.lastRec = up
    record()
    if up - V.lastSave >= 900 then saveEcon() end
  end
  if visible() then
    if layout() ~= V.lay then drawWindow()
    else
      local s = signature()
      if s ~= V.sig then V.sig = s; refresh() else drawCountdown() end
    end
  end
end

return {
  drawWindow = function() drawWindow() end,
  regions = function() return V.reg end,
  isOpen = function() return V.open end,
  open = function() V.open = true; activeApp = "bank" end,
  close = closeBank, menus = bankMenus,
  tick = tick, onMessage = onMessage, onGov = onGov, salary = salary, forget = forget,
  load = function() loadEcon(); V.lastRec = computer.uptime(); announce(); govSync() end,   -- first point after a minute of listening
  save = function() pcall(saveEcon) end,
  scroll = function(x, y, dir)
    if LX and V.tab == "assets" and x <= LX + LW and y > TOP + 18 then
      V.scroll = max(0, V.scroll - dir * 3)
      txList()
    end
  end,
}
end)()


------------------------------------------------------------ LOCK SCREEN
-- Start > Lock, or automatically after SETTINGS.lockMins idle minutes.
-- Uses the overlay so every app keeps running underneath without drawing.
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
  { "Wallpaper", nil, nil, 0xF0F0F0 },      -- the desktop picture, darkened
}
local PICTURE = #STYLES
local locked, lastKey, lastDay, lastLine = false, nil, nil, nil
local lastActivity = computer.uptime()

local function styleNo() local n = tonumber(SETTINGS.lockLook) or PICTURE; return STYLES[n] and n or PICTURE end
local function style() return STYLES[styleNo()] end
local function paintBg(r1, r2)
  local s = style()
  for r = r1, r2 do
    if s[2] then
      bg(lerp(s[2], s[3], (r * 2 - 1) / 99)); fg(lerp(s[2], s[3], (r * 2 - 2) / 99))
      gpu.fill(1, r, W, 1, "▀")
    else WALL.paint(r, 1, W) end
  end
  if not s[2] then gpu.shade(1, r1, W, r2 - r1 + 1, 0.45) end
end

-- draws text in one of the bitmap fonts on top of what is there, with a soft
-- shadow; x0 = screen column, row0 = screen row
local function bigText(font, fw, fh, hexw, chars, s, x0, row0, color, gap)
  gap = gap or 0
  local n = #s
  local w = n * (fw + gap) - gap
  if w <= 0 then return end
  local on = {}
  for i = 1, n do
    local ch = s:sub(i, i)
    local idx = chars and chars:find(ch, 1, true) or (ch:byte() - 31)
    if idx and idx >= 1 and idx <= #font / (fh * hexw) then
      local base = (idx - 1) * fh * hexw
      for py = 0, fh - 1 do
        local bits = tonumber(font:sub(base + py * hexw + 1, base + (py + 1) * hexw), 16) or 0
        for px = 0, fw - 1 do
          if floor(bits / 2 ^ (fw - 1 - px)) % 2 == 1 then on[py * 512 + (i - 1) * (fw + gap) + px] = true end
        end
      end
    end
  end
  local function at(px, py, was)
    if on[py * 512 + px] then return color end
    if px > 0 and py > 0 and on[(py - 1) * 512 + px - 1] then return lerp(was, 0, 0.6) end
    return was
  end
  for r = 0, floor(fh / 2) do
    for c = 0, w do
      local t, b = gpu.px(x0 + c, row0 + r)
      local t2, b2 = at(c, r * 2, t), at(c, r * 2 + 1, b)
      if t2 ~= t or b2 ~= b then gpu.put(x0 + c, row0 + r, t2, b2) end
    end
  end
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
  if #name > room then name = name:match("^%S+") or name end      -- too long for the big letters: the first name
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
  paintBg(5, 16)          -- clear the clock band first (width changes, e.g. 9:59 -> 10:00)
  bigText(F2, F2W, F2H, 3, F2CH, ts, x0, 6, 0xFFFFFF)
  if ap then small(ap, x0 + tw + 3, 6, style()[4]) end
end

-- plain text on the background picture, right-aligned to column x2 or from column x
local function plain(x, y, s, color, w, right)
  paintBg(y, y)
  if right then x = x + w - unicode.len(s) end
  local i = 0
  for c in s:gmatch("[\0-\127\194-\244][\128-\191]*") do
    if c ~= " " then text(x + i, y, c, color, lerp((gpu.px(x + i, y)), 0, 0.5)) end
    i = i + 1
  end
end

local function statusLine()
  local parts = {}
  if MAIL.unread() > 0 then parts[#parts + 1] = "Email: " .. MAIL.unread() .. " new" end
  if CAS.alert() then parts[#parts + 1] = "Casino: your turn!" end
  parts[#parts + 1] = string.format("Power %d%%", floor(computer.energy() / max(1, computer.maxEnergy()) * 100 + 0.5))
  parts[#parts + 1] = string.format("RAM %dK free", floor(computer.freeMemory() / 1024))
  plain(W - 81, 49, table.concat(parts, "   ·   "), style()[4], 80, true)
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
  paintBg(1, H)
  drawTime(e)
  local date = (DAYS[e.wday] or e.wday) .. ", " .. MONTHS[e.month] .. " " .. e.day
  if #date > 22 then date = (DAYS[e.wday] or e.wday) .. ", " .. MONTHS[e.month]:sub(1, 3) .. " " .. e.day end
  centerSmall(date, 18, acc)
  -- round account picture with your initial
  local ax, ar = floor(W / 2) - 8, 26
  for py = 0, 17 do for px = 0, 17 do
    local dx, dy = px - 8.5, py - 8.5
    local d = dx * dx + dy * dy
    if d <= 76 then
      local r, first = ar + floor(py / 2), py % 2 == 0
      local tt, bt = gpu.px(ax + px, r)
      local c = d > 56 and 0xFFFFFF or lerp(0x3392FF, 0x002480, py / 17)
      if first then gpu.put(ax + px, r, c, bt) else gpu.put(ax + px, r, tt, c) end
    end
  end end
  small(tostring(PLAYER_NAME):sub(1, 1):upper(), ax + 6, ar + 1, 0xFFFFFF)
  centerSmall(greeting(e), 36, 0xFFFFFF)
  -- Log in button
  local bw = 24
  local bx = floor((W - bw) / 2) + 1
  for c = 0, bw - 1 do
    local edge = c == 0 or c == bw - 1
    local a1, b1 = gpu.px(bx + c, 43)
    local a2, b2 = gpu.px(bx + c, 45)
    if not edge then
      gpu.put(bx + c, 43, a1, lerp(b1, 0xFFFFFF, 0.55))
      gpu.put(bx + c, 45, lerp(a2, 0xFFFFFF, 0.25), b2)
    end
    local m = gpu.px(bx + c, 44)
    local g = lerp(m, 0xFFFFFF, 0.35)
    gpu.put(bx + c, 44, g, g)
    local s = "        Log In  ▸       "
    local ch = unicode.sub(s, c + 1, c + 1)
    if ch ~= " " then text(bx + c, 44, ch, 0xFFFFFF, g) end
  end
  region(overlay.regions, bx, 43, bw, 3, unlock)
  plain(3, 49, "Press Enter or click Log In", acc)
  statusLine()
end

local function lock()
  if locked then return end
  locked = true
  lockedFlag = true
  UI.cancel()
  UI.sys(draw)
end

-- once per second while locked
local function tick(t)
  local e = toEastern(t)
  local key = e.hour * 60 + e.min
  if key ~= lastKey then
    if e.day ~= lastDay or floor(key / 60) ~= floor((lastKey or 0) / 60) then draw()
    else lastKey = key; drawTime(e) end
  end
  if lastLine ~= floor(computer.uptime() / 5) then lastLine = floor(computer.uptime() / 5); statusLine() end
end

-- a small preview of a style (Settings)
local function preview(x, y, w, h)
  local s = style()
  if not s[2] then
    WALL.thumb(x, y, w, h, SETTINGS.wall or 1)
    text(x + floor(w / 2) - 2, y + floor(h / 2), "12:00", 0xFFFFFF, 0x1E1E1E)
    return
  end
  for r = 0, h - 1 do
    bg(lerp(s[2], s[3], (r * 2 + 1) / (h * 2 - 1))); fg(lerp(s[2], s[3], (r * 2) / (h * 2 - 1)))
    gpu.fill(x, y + r, w, 1, "▀")
  end
  text(x + floor(w / 2) - 2, y + floor(h / 2), "12:00", 0xFFFFFF, lerp(s[2], s[3], 0.5))
end

return {
  lock = lock, unlock = unlock, draw = function() UI.sys(draw) end, tick = function(t) UI.sys(tick, t) end, preview = preview,
  isLocked = function() return locked end,
  key = function(code) if code == 28 or code == 156 or code == 57 then unlock() end end,
  poke = function() lastActivity = computer.uptime() end,
  idle = function() return computer.uptime() - lastActivity end,
  styleCount = #STYLES, styleNo = styleNo, styleName = function() return style()[1] end,
}
end)()

---------------------------------------------------------------- SETTINGS
SET = (function()
local focus, input = nil, ""
local pane = "general"
local PANES = { { "general", "General" }, { "desktop", "Desktop" }, { "lock", "Lock Screen" }, { "stock", "Brokerage" }, { "remote", "Remote" }, { "about", "About" } }
local LOCK_MINS = { 0, 5, 10, 15, 30, 60, 120 }
local REFRESH = { 30, 60, 120, 300 }
local saved = nil       -- "Saved" flash text
local X, Y, WD, HT = 28, 7, 104, 34      -- the window
local L, F = X + 12, X + 36              -- labels, controls

local function idxOf(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
  return 1
end
local function step(list, v, d) return list[(idxOf(list, v) - 1 + d) % #list + 1] end

local function changed(msg) saveSettings(); saved = msg or "Saved"; drawAll() end

local function casinoBusy()
  if not CAS.busy() then return false end
  dialog("Casino", { "Finish your casino round first (and wait for any payout).",
    "Casino bets belong to the account of the current name." }, { { "OK" } })
  return true
end

local function setUser(n)
  n = n:gsub("^%s+", ""):gsub("%s+$", "")
  if casinoBusy() then return end
  SETTINGS.userName = (n ~= "") and n or nil
  PLAYER_NAME = SETTINGS.userName or CONFIG.PLAYER_NAME or ("Player-" .. wlan.address:sub(1, 4))
  pcall(ST.reloadAccount)
  pcall(CAS.load)
  if EMAIL.loaded() then EMAIL.unload() end              -- the Email window opens on the new mailbox next time
  changed("Name saved - Brokerage now uses " .. PLAYER_NAME .. "'s account, email is " .. MAIL.me())
end

local function field(id, x, y, w, value)
  bevel(x - 1, y - 1, w + 2, 3, "sunken", K.face, K.white)
  if focus == id then textW(x, y, w, " " .. input .. "_", K.black, K.white)
  else textW(x, y, w, " " .. value, K.sh2, K.white) end
  region(regions, x - 1, y - 1, w + 2, 3, function()
    focus, input = id, ""
    drawAll()
  end)
end

local function cycler(x, y, w, value, onStep)
  text(x, y, " ◄ ", K.navy, 0xF0F0F0)
  textW(x + 3, y, w, value, K.black, K.white, "center")
  text(x + 3 + w, y, " ► ", K.navy, 0xF0F0F0)
  region(regions, x, y, 3, 1, function() onStep(-1) end)
  region(regions, x + 3 + w, y, 3, 1, function() onStep(1) end)
end

local function label(y, s) textW(L, y, F - L - 2, s, K.black, K.face, "right") end
local function note(x, y, s) textW(x, y, X + WD - 3 - x, s, K.sh, K.face) end

local function drawFields()
  if pane == "remote" then
    local c = REMOTE.conf()
    field("pin", F, Y + 13, 12, REMOTE.pinOK() and ("•"):rep(#c.pin) or "none yet")
    field("port", F, Y + 18, 12, tostring(REMOTE.port()))
    return
  end
  if pane ~= "general" then return end
  field("user", F, Y + 10, 30, PLAYER_NAME)
  field("system", F, Y + 16, 30, SETTINGS.systemName or "Lymanos")
end

local function general()
  label(Y + 10, "Your name:")
  label(Y + 16, "System name:")
  drawFields()
  note(F, Y + 12, "Your Bank account and your email address go by this name.")
  note(F, Y + 13, "Click the box, type a name, press Enter.")
  note(F, Y + 18, "Shown on the menu bar and the lock screen.")
  label(Y + 21, "Clock:")
  cycler(F, Y + 21, 16, SETTINGS.clock24 and "24-hour" or "12-hour", function() SETTINGS.clock24 = not SETTINGS.clock24; changed() end)
  note(F, Y + 22, "Used on the menu bar, the lock screen and in the Bank.")
end

local function desktop()
  local names = WALL.names()
  local cur = SETTINGS.wall or 1
  for i, n in ipairs(names) do
    local tx, ty = X + 6 + ((i - 1) % 3) * 32, Y + 8 + floor((i - 1) / 3) * 10
    local on = i == cur
    fill(tx - 1, ty, 30, 8, on and K.navy or K.face)
    WALL.thumb(tx, ty, 28, 7, i)
    textW(tx, ty + 7, 28, n, on and K.white or K.black, on and K.navy or K.face, "center")
    region(regions, tx - 1, ty, 30, 8, function() SETTINGS.wall = i; WALL.build(); changed(n .. " is the wallpaper now") end)
  end
  local dc = DESK_COLORS[SETTINGS.desk] or DESK_COLORS[1]
  text(X + 6, Y + 28, "Color:", K.black, K.face)
  cycler(X + 13, Y + 28, 10, dc[1], function(d)
    SETTINGS.desk = (SETTINGS.desk - 1 + d) % #DESK_COLORS + 1
    SETTINGS.wall = #names
    WALL.build()
    changed()
  end)
  button(regions, X + 38, Y + 27, 22, "Clean Up Icons", function() SETTINGS.icons = {}; changed("Icons are back in place") end)
  note(X + 62, Y + 28, "Drag icons where you like them.")
  note(X + 62, Y + 29, "The Dock's icons can be moved too.")
end

local function lockPane()
  label(Y + 9, "Lock after:")
  local m = SETTINGS.lockMins or 0
  cycler(F, Y + 9, 22, m == 0 and "Never" or (m .. " min idle"), function(d)
    SETTINGS.lockMins = step(LOCK_MINS, m, d); LOCK.poke(); changed()
  end)
  label(Y + 12, "Background:")
  cycler(F, Y + 12, 22, LOCK.styleName(), function(d)
    SETTINGS.lockLook = (LOCK.styleNo() - 1 + d) % LOCK.styleCount + 1; changed()
  end)
  LOCK.preview(F, Y + 14, 28, 7)
  note(F, Y + 22, "Programs keep running while the screen is locked.")
  button(regions, F, Y + 24, 20, "Lock Now", function() LOCK.lock() end)
end

local function stockPane()
  label(Y + 9, "Refresh prices:")
  cycler(F, Y + 9, 22, "every " .. CONFIG.STOCK_REFRESH .. " s", function(d)
    local v = step(REFRESH, CONFIG.STOCK_REFRESH, d)
    CONFIG.STOCK_REFRESH, SETTINGS.stockRefresh = v, v; changed()
  end)
  note(F, Y + 10, "Faster refreshes use more internet requests.")
  label(Y + 13, "Option prices:")
  cycler(F, Y + 13, 22, CONFIG.OPTION_REAL_PRICES ~= false and "Yahoo + formula" or "Formula only", function()
    CONFIG.OPTION_REAL_PRICES = CONFIG.OPTION_REAL_PRICES == false
    SETTINGS.optReal = CONFIG.OPTION_REAL_PRICES; changed()
  end)
  note(F, Y + 14, "The formula fills in when Yahoo doesn't answer.")
end

local function remotePane()
  label(Y + 9, "Remote access:")
  cycler(F, Y + 9, 12, REMOTE.isOn() and "On" or "Off", function()
    local c = REMOTE.conf()
    if not REMOTE.isOn() and not REMOTE.pinOK() then
      focus, input = "pin", ""
      changed("Type a PIN first (4 to 8 digits), then press Enter.")
      return
    end
    c.on = not REMOTE.isOn()
    REMOTE.apply()
    changed(c.on and "Remote access is on" or "Remote access is off")
  end)
  label(Y + 13, "PIN:")
  label(Y + 18, "Port:")
  drawFields()
  note(F, Y + 15, "4 to 8 digits. The remote computer asks for it.")
  note(F, Y + 20, "The same number goes in lymremote.lua. 4050 is fine.")
  note(F, Y + 22, "Run lymremote.lua on a second computer in wireless range.")
  note(F, Y + 23, "Your data stays here, also while you use the remote.")
  note(F, Y + 24, "Keep this computer on meanwhile.")
  textW(F, Y + 27, 60, REMOTE.active() and "● You are using Lymanos remotely right now." or "", K.green, K.face)
end

local function about()
  UI.icon(X + 14, Y + 9, "logo")
  textW(X + 6, Y + 15, 26, tostring(SETTINGS.systemName or "Lymanos"), K.black, K.face, "center")
  textW(X + 6, Y + 16, 26, "Lymanos 3.3", K.sh, K.face, "center")
  local total, free = computer.totalMemory(), computer.freeMemory()
  local rows = {
    { "User:", tostring(PLAYER_NAME) },
    { "Email:", MAIL.me() },
    { "Memory:", string.format("%d K used of %d K", floor((total - free) / 1024), floor(total / 1024)) },
    { "Up for:", fmtDurLong(computer.uptime()) },
    { "Network card:", wlan.address:sub(1, 8) .. (wlan.isWireless() and " (wireless)" or " (wired)") },
    { "Salary:", BANK.salary() and ("$" .. commas(BANK.salary()) .. " a year") or "--" },
    { "Ports:", "email " .. CONFIG.MAIL_PORT .. ", casino " .. CONFIG.CASINO_PORT .. " / " .. CONFIG.HOUSE_PORT
      .. ", bank " .. CONFIG.BANK_PORT .. " / " .. CONFIG.GOV_PORT },
    { "Settings file:", CONFIG.SETTINGS_FILE },
  }
  for i, r in ipairs(rows) do
    textW(X + 34, Y + 8 + i, 15, r[1], K.sh, K.face, "right")
    textW(X + 50, Y + 8 + i, WD - 53, r[2], K.black, K.face)
  end
  note(X + 34, Y + 19, "Settings save automatically. CONFIG at the top of lymanos.lua holds")
  note(X + 34, Y + 20, "the defaults and the advanced options.")
  button(regions, X + 34, Y + 24, 24, "More Info...", function() APPS.sys.open(); drawAll() end)
  button(regions, X + 60, Y + 24, 24, "Reset Settings...", function()
    if casinoBusy() then return end
    dialog("Reset Settings", { "Put every setting back to its default?",
      "Your name goes back to the CONFIG default too. Accounts and email are kept:",
      "typing your name again brings them back." }, {
      { "Reset", function()
          for _, k in ipairs({ "userName", "stockRefresh", "optReal", "wall", "lockLook", "icons", "dock", "win", "remote" }) do SETTINGS[k] = nil end
          SETTINGS.systemName, SETTINGS.lockMins, SETTINGS.clock24, SETTINGS.desk = "Lymanos", 30, false, 1
          CONFIG.STOCK_REFRESH, CONFIG.OPTION_REAL_PRICES = 60, true
          PLAYER_NAME = CONFIG.PLAYER_NAME or ("Player-" .. wlan.address:sub(1, 4))
          REMOTE.apply()
          WALL.build()
          pcall(ST.reloadAccount)
          pcall(CAS.load)
          if EMAIL.loaded() then EMAIL.unload() end
          for _, k in ipairs(APPKEYS) do if APPS[k].resized then APPS[k].resized() end end
          saveSettings(); saved = "Settings reset"
        end },
      { "Cancel" } })
  end)
end

local function drawWindow()
  local name = ""
  for _, p in ipairs(PANES) do if p[1] == pane then name = p[2] end end
  UI.frame("Settings - " .. name)
  local bx = X + 4
  for _, p in ipairs(PANES) do
    button(regions, bx, Y + 3, 15, p[2], function() pane, focus, input = p[1], nil, ""; drawAll() end, pane == p[1])
    bx = bx + 16
  end
  text(X + 1, Y + 6, string.rep("─", WD - 2), K.line2, K.face)
  if pane == "general" then general() elseif pane == "desktop" then desktop() elseif pane == "lock" then lockPane()
  elseif pane == "stock" then stockPane() elseif pane == "remote" then remotePane() else about() end
  textW(X + 2, Y + HT - 2, WD - 4, saved or "Changes are saved automatically.", saved and K.navy or K.sh, K.face)
  saved = nil
end

local function key(ch, code)
  if code == 28 or code == 156 then
    local v = input
    local id = focus
    focus, input = nil, ""
    if v:gsub("%s", "") == "" then drawFields(); return end      -- nothing typed: keep what was there
    if id == "user" then setUser(v)
    elseif id == "system" then
      v = v:gsub("^%s+", ""):gsub("%s+$", "")
      SETTINGS.systemName = (v ~= "") and v or "Lymanos"
      changed("System name saved")
    elseif id == "pin" then
      if not v:match("^%d%d%d%d+$") or #v > 8 then changed("The PIN must be 4 to 8 digits."); return end
      REMOTE.conf().pin = v
      changed(REMOTE.isOn() and "PIN saved" or "PIN saved - now turn Remote access on")
    elseif id == "port" then
      local p = tonumber(v)
      local bad = REMOTE.portProblem(p)
      if bad then changed(bad); return end
      REMOTE.conf().port = p
      REMOTE.apply()
      changed("Port saved")
    end
  elseif code == 1 then focus, input = nil, ""; drawFields()
  elseif code == 14 then input = input:sub(1, -2); drawFields()
  elseif ch and ch >= 32 and ch < 127 then
    local c = string.char(ch)
    if (focus == "pin" or focus == "port") and not c:match("%d") then return end
    if c:match("[%w %-_%.']") and #input < 16 then input = input .. c; drawFields() end
  end
end

return {
  drawWindow = drawWindow, key = key, drawFields = drawFields,
  pane = function(p) pane = p end,
  focus = function(v) if v == false then focus, input = nil, "" end return focus ~= nil end,
}
end)()

local settingsOpenFlag = false
openSettings = function(p) if p then SET.pane(p) end; settingsOpenFlag = true; activeApp = "settings" end
closeSettings = function() settingsOpenFlag = false; SET.focus(false); activeApp = nil; drawAll() end
settingsOpen = function() return settingsOpenFlag end

------------------------------------------------------- APPS IN THEIR OWN FILES
-- Notepad and the Email window keep their code in their own files. A file is
-- loaded when its app opens and dropped when it closes, so it uses no RAM
-- while closed.
local function lazyApp(def)
  local mod, isOpen = nil, false
  local api
  local function unload()
    mod, isOpen = nil, false
    if activeApp == def.key then activeApp = nil end
  end
  -- an error inside the app: keep what can be kept, close it, keep Lymanos running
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
      dialog(def.name, { "Not enough free memory to open " .. def.name .. ".",
        "Close another app (Brokerage, Casino) and try again." }, { { "OK" } })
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
    groupBox = groupBox, button = button, dialog = dialog, popupMenu = popupMenu, sheet = sheet,
    -- the window: UI draws it (title bar, edges), the app only fills the inside
    frame = UI.frame, title = UI.title, geom = function() return UI.geo(def.key) end,
    minimize = function() activeApp = nil; drawAll() end,
    close = function() unload(); drawAll() end,
    now = now, clockOK = function() return clockOK end, toEastern = toEastern, h12 = h12,
    playerName = function() return PLAYER_NAME end,
    unicode = unicode, filesystem = filesystem, computer = computer, component = component,
    serialization = serialization,
  }
  for k, v in pairs(def.api or {}) do api[k] = v end
  return {
    open = function()
      if load() then isOpen = true; activeApp = def.key; call("opened") end
    end,
    isOpen = function() return isOpen end,
    -- ask the app to close (Notepad may want to save first)
    close = function()
      if mod and mod.requestClose then call("requestClose")
      else
        if mod and mod.emergency then pcall(mod.emergency) end
        unload(); drawAll()
      end
    end,
    menus = function() return call("menus") or { { def.name, function() return { { "Close " .. def.name, function() APPS[def.key].close() end } } end } } end,
    resized = function() call("resize") end,
    loaded = function() return mod ~= nil end,
    unload = function() if mod and mod.emergency then pcall(mod.emergency) end; unload() end,
    call = call,
    drawWindow = function() call("draw") end,
    touch = function(x, y, b) return call("touch", x, y, b) end,
    drag = function(x, y) call("drag", x, y) end,
    drop = function(x, y) call("drop", x, y) end,
    scroll = function(x, y, d) call("scroll", x, y, d) end,
    key = function(ch, code) call("key", ch, code) end,
    clipboard = function(s) call("clipboard", s) end,
    emergency = function() if mod and mod.emergency then pcall(mod.emergency) end end,
  }
end

NOTE = lazyApp({
  key = "notepad", name = "Notepad", file = CONFIG.NOTEPAD_FILE, fileName = "lymnotepad.lua",
  lost = "Unsaved text (if any) is in /home/Documents as \"... (recovered).txt\".",
  api = { config = { optsFile = CONFIG.NOTEPAD_DATA, maxKB = CONFIG.NOTEPAD_MAX_KB, tab = CONFIG.NOTEPAD_TAB,
                     undoKB = CONFIG.NOTEPAD_UNDO_KB } },
})
NOTE.unsaved = function() return NOTE.loaded() and NOTE.call("unsaved") == true end
NOTE.docName = function() return NOTE.call("docName") or "" end
NOTE.save = function() return NOTE.call("save") == true end

---------------------------------------------------------------- EMAIL: DELIVERY
-- This part of Email always runs (the window is lymemail.lua, loaded only while
-- open). Every Lymanos announces its address on MAIL_PORT, so everyone's
-- contact list fills itself. An email goes straight to the other computer,
-- which answers "got it"; until it does, the email waits in the outbox and is
-- sent again (right away when that computer comes back on).
--   your address: your name, lowercase, without spaces + @lymanos.com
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
local loadedFor = nil

local function addrOf(name)
  local s = tostring(name or ""):lower():gsub("[^%w%._%-]", "")
  if s == "" then s = "user" end
  return s .. DOMAIN
end
local function me() return addrOf(PLAYER_NAME) end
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

-- tell the Email window (if open) and update the badges
local function notify(what, h)
  if EMAIL and EMAIL.loaded() then EMAIL.call("onMail", what, h) end
  if what == "new" and h then
    UI.note("New email from " .. (h.fn ~= "" and h.fn or h.from), h.subj ~= "" and h.subj or "(no subject)", "email")
  end
  if running and not overlay and not LOCK.isLocked() then
    if activeApp == nil or activeApp == "email" or what == "new" then drawAll() else UI.drawFront() end
  end
end

local function load()
  loadedFor = me()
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
  if to then pcall(wlan.send, to, PORT, "MAIL", "HI", me(), tostring(PLAYER_NAME))
  else pcall(wlan.broadcast, PORT, "MAIL", "HI", me(), tostring(PLAYER_NAME)) end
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
    if d and d.c then pcall(wlan.send, d.c, PORT, "MAIL", "MSG", p.to, m.mid, i, n, piece)
    else pcall(wlan.broadcast, PORT, "MAIL", "MSG", p.to, m.mid, i, n, piece) end
  end
  p.n = (p.n or 0) + 1
  p.next = computer.uptime() + min(600, 15 * 2 ^ min(p.n, 6))
  return true
end

-- an email for this computer's user: into the Inbox
local function deliver(m, card)
  local key = keyOf(m.mid)
  if filesystem.exists(box() .. key .. ".msg") then return true end      -- already here (a resend)
  m.body = tostring(m.body or ""):sub(1, (CONFIG.MAIL_MAX_KB or 16) * 1024 + 1024)
  if type(m.to) ~= "table" then m.to = {} end
  -- attachments: plain names only (no folders), and no more than MAIL_ATTACH_KB in all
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
  m.from, m.fromName, m.t = me(), tostring(PLAYER_NAME), now()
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
      pcall(wlan.send, from, PORT, "MAIL", "ACK", me(), b)    -- we have it: say so again
      return
    end
    local buf = parts[b] or { n = d, got = {}, count = 0, t = computer.uptime() }
    parts[b] = buf
    if not buf.got[c] then buf.got[c] = e; buf.count = buf.count + 1 end
    if buf.count >= buf.n then
      parts[b] = nil
      local ok, m = pcall(serialization.unserialize, table.concat(buf.got, "", 1, buf.n))
      if ok and type(m) == "table" and m.mid == b and deliver(m, from) then
        pcall(wlan.send, from, PORT, "MAIL", "ACK", me(), b)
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
  if loadedFor ~= me() then load(); hello() end          -- the name was changed in Settings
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

EMAIL = lazyApp({
  key = "email", name = "Email", file = CONFIG.EMAIL_FILE, fileName = "lymemail.lua",
  lost = "The email you were writing (if any) was saved in Drafts.",
  api = { mail = MAIL, config = { maxKB = CONFIG.MAIL_MAX_KB, attachKB = CONFIG.MAIL_ATTACH_KB },
          -- "Open in Notepad" after downloading an attachment
          openInNotepad = function(path)
            NOTE.open()
            if NOTE.loaded() then NOTE.call("openFile", path) end
            drawAll()
          end },
})

local newLink = (function()
------------------------------------------------------------ THE LINE BETWEEN THE TWO COMPUTERS
-- (the same code is in lymanos.lua and lymremote.lua)
-- Messages (small tables) go through in order, each exactly once: every wireless
-- packet has a number and is sent again until the other side confirms it. Walls and
-- distance make wireless packets go missing, so a lost one is noticed quickly and
-- only that one is sent again; what came after it is kept meanwhile.
local function enc(v, o)                 -- adds the text of v to the list o (big strings are not copied)
  local t = type(v)
  if t == "string" then o[#o + 1] = "s" .. #v .. ":"; o[#o + 1] = v
  elseif t == "number" then
    o[#o + 1] = "d" .. (v == math.floor(v) and v > -1e15 and v < 1e15 and string.format("%d", v) or string.format("%.17g", v)) .. ";"
  elseif t == "boolean" then o[#o + 1] = v and "t" or "f"
  elseif t == "table" then
    o[#o + 1] = "{"
    for k, x in pairs(v) do enc(k, o); enc(x, o) end
    o[#o + 1] = "}"
  else o[#o + 1] = "n" end
end
local function dec(s, i)
  local c = s:sub(i, i)
  if c == "s" then
    local e = s:find(":", i, true)
    local n = tonumber(s:sub(i + 1, e - 1))
    return s:sub(e + 1, e + n), e + n + 1
  elseif c == "d" then
    local e = s:find(";", i, true)
    return tonumber(s:sub(i + 1, e - 1)), e + 1
  elseif c == "t" then return true, i + 1
  elseif c == "f" then return false, i + 1
  elseif c == "{" then
    local t = {}
    i = i + 1
    while s:sub(i, i) ~= "}" do
      local k, v
      k, i = dec(s, i)
      v, i = dec(s, i)
      t[k] = v
    end
    return t, i + 1
  end
  return nil, i + 1
end

local function newLink(raw)              -- raw(kind, ...) sends one packet
  local L = { heard = computer.uptime(), waiting = 0 }
  local out, off = {}, 1                 -- messages still to send (each a list of texts); place in the first text
  local un, seq, got = {}, 0, 0          -- packets not confirmed yet { number, text, send again at, wait }; numbers sent / received
  local early = {}                       -- packets that came before a missing one
  local quick = 0                        -- urgent messages at the front of out
  local begun, first = false, false      -- is out[1] partly sent; is it one of the urgent ones
  local inb, inN, need = {}, 0, nil
  local ackAt, ackN = nil, 0
  function L.push(msg, urgent)           -- urgent: goes before everything that hasn't started yet
    local b, n = { "" }, 0
    enc(msg, b)
    for i = 2, #b do n = n + #b[i] end
    b[1] = n .. ";"
    if n < 6000 then b = { table.concat(b) } end
    b.i = 1
    if urgent then
      quick = quick + 1
      table.insert(out, quick + (begun and not first and 1 or 0), b)
    else out[#out + 1] = b end
    L.waiting = L.waiting + n
  end
  function L.idle() return #out == 0 and #un == 0 end
  local function packet()
    local p, n = {}, 0
    while out[1] and n < 7000 do
      local m = out[1]
      if not begun then begun, first = true, quick > 0 end
      local piece = m[m.i]:sub(off, off + 6999 - n)
      p[#p + 1] = piece
      n = n + #piece
      off = off + #piece
      if off > #m[m.i] then
        m[m.i] = false                   -- sent: its memory can go
        m.i, off = m.i + 1, 1
        if not m[m.i] then
          table.remove(out, 1)
          if first then quick = quick - 1 end
          begun, first = false, false
        end
      end
    end
    L.waiting = max(0, L.waiting - n)
    return table.concat(p)
  end
  -- send what is due, at most n new packets (each one takes a game tick)
  function L.pump(n)
    local up = computer.uptime()
    for _, p in ipairs(un) do
      if up >= p[3] and n > 0 then
        raw("P", p[1], got, p[2])
        p[4] = min(2, p[4] * 1.25)       -- no answer at all: ask less and less often
        p[3] = computer.uptime() + p[4]
        ackAt, ackN = nil, 0
        n = n - 1
      end
    end
    while n > 0 and out[1] and #un < 8 do
      seq = seq + 1
      local p = { seq, packet(), 0, 0.4 }
      un[#un + 1] = p
      raw("P", seq, got, p[2])
      p[3] = computer.uptime() + p[4]
      ackAt, ackN = nil, 0
      n = n - 1
    end
    if ackAt and (computer.uptime() >= ackAt or ackN >= 4) then ackAt, ackN = nil, 0
      local have = {}                    -- what is here already although one before it is missing
      for k in pairs(early) do have[#have + 1] = k end
      raw("A", got, table.concat(have, ","))
    end
  end
  function L.busy() return ackAt ~= nil or un[1] ~= nil or out[1] ~= nil end
  local function confirmed(n)
    if type(n) ~= "number" then return end
    while un[1] and un[1][1] <= n do table.remove(un, 1) end
  end
  -- a packet came in; whole messages go to fn
  function L.recv(fn, kind, a, b, c)
    L.heard = computer.uptime()
    if kind == "A" then
      confirmed(a)
      if type(b) == "string" and b ~= "" then
        local top = 0
        for k in b:gmatch("%d+") do
          k = tonumber(k)
          top = max(top, k)
          for i = #un, 1, -1 do if un[i][1] == k then table.remove(un, i) end end
        end
        for _, p in ipairs(un) do        -- later ones arrived, this one didn't: again right away
          if p[1] < top and p[4] <= 0.4 then p[3], p[4] = 0, 0.41 end
        end
      end
      return
    end
    if kind == "Q" then ackAt = 0; return end          -- "are you there?"
    confirmed(b)
    if type(a) ~= "number" or type(c) ~= "string" then return end
    if a ~= got + 1 then
      if a > got and a <= got + 16 then early[a] = c end
      ackAt = 0
      return
    end
    ackN = ackN + 1
    ackAt = next(early) and 0 or ackAt or computer.uptime() + 0.1
    while c do
      got = got + 1
      inb[#inb + 1] = c
      inN = inN + #c
      c = early[got + 1]
      early[got + 1] = nil
    end
    while true do
      if need and inN < need then return end
      if not need and #inb == 0 then return end
      local s = table.concat(inb)
      if not need then
        local e = s:find(";", 1, true)
        if not e then inb = { s }; return end
        need = tonumber(s:sub(1, e - 1))
        s = s:sub(e + 1)
        inb, inN = { s }, #s
      end
      if inN < need then return end
      local msg = dec(s:sub(1, need), 1)
      s = s:sub(need + 1)
      inb, inN, need = s ~= "" and { s } or {}, #s, nil
      fn(msg)
    end
  end
  return L
end
return newLink
end)()

------------------------------------------------------------ REMOTE ACCESS
-- Use this Lymanos from a second computer (lymremote.lua) in wireless range.
-- When somebody connects with the PIN, Lymanos closes here (saving everything, like
-- Shut Down) and runs on the other computer instead, so clicks are instant there.
-- This computer becomes its hard drive and its network card: every file is read from
-- and written to THIS computer, and every message to the casino house, the Government
-- and other players leaves from here. The other computer saves none of your data.
-- Lymanos only ever runs in one of the two places, so there is never a second copy.
-- When the remote disconnects, Lymanos starts here again.
REMOTE = (function()
local TAG = "LYMR"
local FAR = LYMREMOTE                    -- set when this copy runs on the remote computer
local wrong, waitTill = 0, 0             -- wrong PINs
local openPort = nil
local guest = nil                        -- who just logged in: { addr, token }
local M = {}

local function conf()
  if type(SETTINGS.remote) ~= "table" then SETTINGS.remote = {} end
  return SETTINGS.remote
end
M.conf = conf
local function port() return tonumber(conf().port) or CONFIG.REMOTE_PORT or 4050 end
M.port = port
function M.pinOK() return type(conf().pin) == "string" and #conf().pin >= 4 end
function M.isOn() return conf().on == true and M.pinOK() end
function M.portProblem(p)
  if not p or p < 1 or p > 65535 then return "The port must be a number from 1 to 65535." end
  for _, k in ipairs({ "MAIL_PORT", "CASINO_PORT", "HOUSE_PORT", "BANK_PORT", "GOV_PORT" }) do
    if CONFIG[k] == p then return "Port " .. p .. " is used by another part of Lymanos." end
  end
end
function M.active() return FAR ~= nil end
function M.next() return guest ~= nil end
local function send(to, ...) pcall(wlan.send, to, port(), TAG, ...) end

-- FIND and LOGIN. true = this computer was just logged in
local function hello(from, kind, a)
  if kind == "FIND" then send(from, "HERE", tostring(SETTINGS.systemName or "Lymanos"), tostring(PLAYER_NAME))
  elseif kind == "LOGIN" then
    local up = computer.uptime()
    if up < waitTill then send(from, "NO", "Too many wrong PINs. Wait " .. ceil(waitTill - up) .. " seconds."); return end
    if tostring(a) ~= conf().pin then
      wrong = wrong + 1
      if wrong >= 5 then wrong, waitTill = 0, up + 60 end
      send(from, "NO", "That PIN is not right.")
      return
    end
    wrong = 0
    guest = { addr = from, token = string.format("%06x%06x", math.random(0, 16777215), math.random(0, 16777215)) }
    send(from, "OK", guest.token)
    return true
  end
end

-- main loop: every event passes through here first
function M.filter(ev)
  if FAR or ev[1] ~= "modem_message" or ev[6] ~= TAG then return ev end
  if ev[4] ~= port() or not M.isOn() then return {} end
  local kind = ev[7]
  if kind == "FIND" or kind == "LOGIN" then
    if hello(ev[3], kind, ev[8]) then running = false end
  else send(ev[3], "X", ev[8]) end               -- somebody still talks to a session that is over
  return {}
end
-- once a second on the remote: things its file system has to say
function M.tick()
  if FAR and FAR.note then UI.note(FAR.note:find("%.%w+$") and "The main computer couldn't save (drive full?):" or "Main computer", FAR.note); FAR.note = nil end
end
-- open / close the port after a change in Settings
function M.apply()
  if FAR then return end                          -- the main computer does this when it runs again
  local want = M.isOn() and port() or nil
  if openPort and openPort ~= want then pcall(wlan.close, openPort) end
  openPort = want
  if want then pcall(wlan.open, want) end
end

-- this file (the remote copies it)
function M.file()
  local p = os.getenv and os.getenv("_") or nil
  if p and p:find("lymanos[^/]*%.lua$") and filesystem.exists(p) then return p end
  return "/home/lymanos.lua"
end

------------------------------------------------------------ this computer while the remote runs Lymanos
local typed = ""
local function away()
  local function line(y, str, f)
    rgpu.setForeground(f)
    rgpu.set(1, y, fit(str, W, "center"))
  end
  rgpu.setBackground(0x000000)
  rgpu.fill(1, 1, W, H, " ")
  line(20, "◆", 0x3392FF)
  line(22, tostring(SETTINGS.systemName or "Lymanos") .. " is being used remotely", 0xFFFFFF)
  line(24, "Your data is here and is saved here. Keep this computer on.", 0x969696)
  line(25, "The desktop comes back when the remote disconnects.", 0x969696)
  line(28, "To take over now, type the PIN here and press Enter.", 0x969696)
  line(30, #typed > 0 and ("•"):rep(#typed) or " ", 0xFFFFFF)
end

local function readAll(p)
  if filesystem.isDirectory(p) then return nil end
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("*a") or ""
  f:close()
  return s
end
-- a new file first, then swapped in: never half a file
local function writeAll(p, s)
  local tmp = p .. ".lymtmp"
  local f, e = io.open(tmp, "wb")
  if not f then return false, e end
  local ok = true
  for i = 1, #s, 4096 do
    local r, e2 = f:write(s:sub(i, i + 4095))
    if not r then ok, e = false, e2; break end
  end
  if not pcall(f.close, f) then ok = false end
  if ok and (filesystem.size(tmp) or 0) ~= #s then ok, e = false, "the drive is full" end
  if not ok then filesystem.remove(tmp); return false, e end
  if filesystem.exists(p) then filesystem.remove(p) end
  return filesystem.rename(tmp, p)
end

function M.serve()
  local s = guest
  guest = nil
  gpu.free()
  if not s then return end
  typed = ""
  local L, inet, web, ports, done, stopAt
  local spool = {}                         -- big files on their way: id -> { path, f, n, bad }
  local bad = {}                           -- files that could not be written: a change alone is not enough for these
  do local a = component.list("internet")(); if a then inet = component.proxy(a) end end

  -- a big file comes in pieces and is written to a temporary file; "file" puts it in place
  local function spoolEnd(id, remove)
    local w = spool[id]
    if not w then return end
    spool[id] = nil
    if w.f and not pcall(w.f.close, w.f) then w.bad = w.bad or "the drive may be full" end
    if remove then filesystem.remove(w.path) end
    return w
  end
  local function spoolAdd(id, text, path)
    local w = spool[id]
    if not w then
      for k, x in pairs(spool) do if x.path == path .. ".lymtmp" then spoolEnd(k, true) end end
      w = { path = path .. ".lymtmp", n = 0 }
      spool[id] = w
      w.f, w.bad = io.open(w.path, "wb")
    end
    if w.bad then return end
    for i = 1, #text, 4096 do
      local r, e = w.f:write(text:sub(i, i + 4095))
      if not r then w.bad = e or "the drive is full"; return end
    end
    w.n = w.n + #text
  end

  local function apply(o)
    local k, p = o[1], o[2]
    local ok, e = true, nil
    if k == "put" then ok, e = writeAll(p, o[3])
    elseif k == "patch" then                -- only the part that changed: keep o[3] bytes in front, o[4] at the end
      local old = readAll(p)
      if not old or #old ~= o[6] or bad[p] then L.push({ "again", p }); return end
      ok, e = writeAll(p, old:sub(1, o[3]) .. o[5] .. (o[4] > 0 and old:sub(-o[4]) or ""))
    elseif k == "file" then
      local w = spoolEnd(o[3])
      if not w then ok = false
      elseif w.bad or w.n ~= o[4] or (filesystem.size(w.path) or 0) ~= w.n then
        filesystem.remove(w.path)
        ok, e = false, w.bad or "the drive is full"
      else
        if filesystem.exists(p) then filesystem.remove(p) end
        ok, e = filesystem.rename(w.path, p)
      end
    elseif k == "drop" then spoolEnd(o[3], true)
    elseif k == "add" then
      local f
      f, e = io.open(p, "ab")
      ok = f ~= nil
      if f then ok = f:write(o[3]) and true or false; f:close() end
    elseif k == "del" then filesystem.remove(p)
    elseif k == "ren" then ok, e = filesystem.rename(p, o[3])
    elseif k == "dir" then filesystem.makeDirectory(p) end
    if k == "ren" then bad[o[3]], bad[p] = bad[p], nil else bad[p] = not ok or nil end
    if not ok then L.push({ "fail", p, tostring(e or "the drive may be full") }) end
  end

  local function ask(what, p)
    if what == "list" then
      local ok, it = pcall(filesystem.list, p)
      if not filesystem.isDirectory(p) or not ok or not it then return nil end
      local r = {}
      for name in it do
        local d = name:sub(-1) == "/"
        r[#r + 1] = { d and name:sub(1, -2) or name, d and 0 or filesystem.size(p .. name) or 0, filesystem.lastModified(p .. name) or 0, d }
      end
      return r
    elseif what == "read" then return readAll(p)
    elseif what == "part" then               -- big files travel in pieces: { path, from, bytes }
      local f = io.open(p[1], "rb")
      if not f then return nil end
      f:seek("set", p[2])
      local t, n = {}, 0
      while n < p[3] do
        local c = f:read(min(4096, p[3] - n))
        if not c or c == "" then break end
        t[#t + 1] = c
        n = n + #c
      end
      f:close()
      return table.concat(t)
    elseif what == "mounts" then
      local r, info = {}, {}
      pcall(function() info = computer.getDeviceInfo() or {} end)
      for proxy, path in filesystem.mounts() do
        local function get(fn) local ok, v = pcall(function() return proxy[fn]() end); return ok and v or nil end
        local i = {}
        for k, v in pairs(info[proxy.address] or {}) do i[tostring(k)] = tostring(v) end
        r[#r + 1] = { path = path, a = proxy.address, label = get("getLabel"), ro = get("isReadOnly") or false,
                      total = get("spaceTotal"), used = get("spaceUsed"), info = i }
      end
      return r
    elseif what == "programs" then
      local r = {}
      for name, path in pairs({ ["lymanos.lua"] = M.file(), ["lymnotepad.lua"] = CONFIG.NOTEPAD_FILE or "/home/lymnotepad.lua",
          ["lymemail.lua"] = CONFIG.EMAIL_FILE or "/home/lymemail.lua", ["lymtrade.lua"] = CONFIG.TRADE_FILE or "/home/lymtrade.lua" }) do
        if filesystem.exists(path) then r[#r + 1] = { name, path, (filesystem.size(path) or 0) .. "-" .. string.format("%.0f", filesystem.lastModified(path) or 0) } end
      end
      return r
    end
  end

  local function onMessage(m)
    local k = m[1]
    if k == "save" then for _, o in ipairs(m[2]) do apply(o) end      -- one whole step of the program at a time
    elseif k == "w" then spoolAdd(m[2], m[3], m[4])
    elseif k == "ask" then
      local ok, r = pcall(ask, m[3], m[4])
      L.push({ "re", m[2], ok and r or nil })
    elseif k == "open" then ports[m[2]] = true; pcall(wlan.open, m[2])
    elseif k == "close" then ports[m[2]] = nil
    elseif k == "send" then pcall(wlan.send, m[2], m[3], table.unpack(m, 4, m.n))
    elseif k == "cast" then pcall(wlan.broadcast, m[2], table.unpack(m, 3, m.n))
    elseif k == "web" then
      local ok, h
      if inet then ok, h = pcall(inet.request, m[3], m[4], m[5]) end
      if ok and h then web[m[2]] = { h = h, at = computer.uptime() }
      else L.push({ "webx", m[2], tostring(h or "No Internet Card") }) end
    elseif k == "webend" then
      local w = web[m[2]]
      if w then pcall(w.h.close); web[m[2]] = nil end
    elseif k == "bye" then done = "The remote computer disconnected." end
  end

  -- web pages asked for by a remote without an Internet Card
  local function pumpWeb()
    for id, w in pairs(web) do
      if not w.on then
        local ok, r, e = pcall(w.h.finishConnect)
        if ok and r then
          w.on = true
          local okr, code, msg, hd = pcall(w.h.response)
          L.push({ "webok", id, okr and code or nil, okr and tostring(msg) or nil, okr and type(hd) == "table" and hd or nil })
        elseif not ok or r == nil then
          L.push({ "webx", id, tostring(ok and e or r) }); web[id] = nil
        elseif computer.uptime() - w.at > 60 then pcall(w.h.close); web[id] = nil end
      elseif L.waiting < 14000 then
        local ok, c = pcall(w.h.read, 8192)
        if not ok then L.push({ "webx", id, tostring(c) }); web[id] = nil
        elseif c == nil then
          local okr, code = pcall(w.h.response)
          L.push({ "webend", id, okr and code or nil }); pcall(w.h.close); web[id] = nil
        elseif c ~= "" then L.push({ "webd", id, c }) end
      end
    end
  end

  local function begin()
    L = newLink(function(kind, ...) send(s.addr, kind, s.token, ...) end)
    for id in pairs(spool) do spoolEnd(id, true) end
    web, ports = {}, {}
    L.push({ "hello", v = 2, addr = wlan.address, memory = computer.totalMemory(), name = tostring(SETTINGS.systemName or "Lymanos") })
  end
  away()
  begin()
  while not done do
    L.pump(8)
    pumpWeb()
    local ev = table.pack(event.pull((L.busy() or next(web)) and 0.05 or 0.5))
    local up = computer.uptime()
    if ev[1] == "modem_message" then
      if ev[4] == port() and ev[6] == TAG then
        if ev[3] == s.addr and ev[8] == s.token then
          local ok, e = pcall(L.recv, onMessage, ev[7], ev[9], ev[10], ev[11])
          if not ok then L.push({ "fail", "", tostring(e) }) end
        elseif ev[7] == "FIND" or ev[7] == "LOGIN" then
          if hello(ev[3], ev[7], ev[8]) then s, guest = guest, nil; begin() end      -- it was restarted, or another one took over
        else send(ev[3], "X", ev[8]) end
      elseif ports[ev[4]] then L.push({ "net", n = ev.n, table.unpack(ev, 3, ev.n) }, true) end
    elseif ev[1] == "key_down" then
      local ch, code = ev[3] or 0, ev[4]
      if code == 28 or code == 156 then
        if typed == conf().pin and not stopAt then stopAt = up; L.push({ "stop" }) end     -- it saves and leaves by itself
        typed = ""
      elseif code == 14 then typed = typed:sub(1, -2)
      elseif ch >= 48 and ch <= 57 and #typed < 8 then typed = typed .. string.char(ch) end
      away()
    end
    if stopAt and up - stopAt > 15 then done = "Taken over at this computer." end
    if up - L.heard > 60 then done = "The connection to the remote computer was lost." end
  end
  for id in pairs(spool) do spoolEnd(id, true) end
  for _ = 1, 3 do send(s.addr, "X", s.token) end
end
return M
end)()

------------------------------------------------------------- THE APPS
-- One line per app: its window in its own coordinates (x, y, w, h), where it
-- opens (ox, oy = shift), and whether its page grows in full screen (grow) or
-- is shown centered on black. menus = its part of the menu bar.
APPS.sys = { name = "Computer", x = 14, y = 2, w = 144, h = 44, ox = -12, grow = true, draw = SYS.drawWindow, isOpen = sysAppOpen,
  open = function(p) SYS.tab(p); openSysApp() end, close = closeSysApp, menus = SYS.menus }
APPS.email = { name = "Email", x = 14, y = 2, w = 144, h = 44, ox = -12, grow = true, draw = EMAIL.drawWindow, isOpen = EMAIL.isOpen,
  open = EMAIL.open, close = EMAIL.close, menus = EMAIL.menus, resized = EMAIL.resized }
APPS.stock = { name = "Brokerage", x = 14, y = 2, w = 144, h = 44, ox = -12, draw = ST.drawWindow, isOpen = function() return stockAppOpen() end,
  open = function() openStockApp() end, close = ST.close, menus = ST.menus }
APPS.bank = { name = "Bank", x = 14, y = 2, w = 144, h = 44, ox = -12, grow = true, draw = BANK.drawWindow, isOpen = BANK.isOpen,
  open = BANK.open, close = BANK.close, menus = BANK.menus }
APPS.casino = { name = "Casino", x = 14, y = 2, w = 144, h = 44, ox = -12, draw = CAS.drawWindow, isOpen = CAS.isOpen,
  open = CAS.open, close = CAS.close, menus = CAS.menus }
APPS.notepad = { name = "Notepad", x = 14, y = 2, w = 144, h = 44, ox = -12, grow = true, draw = NOTE.drawWindow, isOpen = NOTE.isOpen,
  open = NOTE.open, close = NOTE.close, menus = NOTE.menus, resized = NOTE.resized }
APPS.settings = { name = "Settings", x = 28, y = 7, w = 104, h = 34, ox = -7, oy = -1, draw = SET.drawWindow, isOpen = settingsOpen,
  open = function() openSettings() end, close = closeSettings }

drawAll = function(keepOverlay)
  if LOCK.isLocked() then LOCK.draw(); return end
  regions = {}
  ST.resetRegions()
  SYS.resetRegions()
  if not keepOverlay then overlay = nil end
  UI.drawBack()
  local a = activeApp and APPS[activeApp]
  if a then UI.app(a.draw) end
  UI.drawFront(true)
end

------------------------------------------------------------- MAIN LOOP
local oldW, oldH = gpu.getResolution()

local function main()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H then error("Lymanos needs a tier 3 GPU and screen (160x50).", 0) end
  gpu.setResolution(W, H)
  local jobs = { function() end, WALL.build, MAIL.start, ST.load, CAS.load, BANK.load }
  for i, job in ipairs(jobs) do UI.boot(i - 1, #jobs - 1); job() end
  UI.reset()
  drawAll()
  REMOTE.apply()
  pcall(wlan.broadcast, CONFIG.HOUSE_PORT, "HOUSE", "HELLO")      -- ask the house for its rules
  if ST.hasTickers() then ST.refreshAll() end

  -- clicking the menu bar, the Dock... finishes typing in the app's boxes, like a click next to the box does
  local function blur()
    if activeApp == "settings" and SET.focus() then SET.focus(false); SET.drawFields()
    elseif activeApp == "casino" and CAS.focus() then CAS.focus(false); CAS.drawWindow()
    elseif activeApp == "stock" and ST.focus() then ST.focus(false); ST.drawInput() end
  end
  -- a click inside the front window (x, y in the app's own coordinates)
  local function appTouch(x, y, btn)
    if activeApp == "settings" then
      local wasFocus = SET.focus()
      SET.focus(false)
      hit(regions, x, y)
      if wasFocus and not SET.focus() and activeApp == "settings" and not overlay then SET.drawFields() end
    elseif activeApp == "email" then
      local u0 = MAIL.unread()
      EMAIL.touch(x, y, btn)
      if MAIL.unread() ~= u0 and not overlay then drawAll() end      -- the unread badges
    elseif activeApp == "sys" then
      hit(SYS.regions(), x, y)
    elseif activeApp == "bank" then
      hit(BANK.regions(), x, y)
    elseif activeApp == "casino" then
      CAS.button(btn)
      local wasFocus = CAS.focus()
      CAS.focus(false)
      hit(CAS.regions(), x, y)
      if wasFocus and not CAS.focus() and activeApp == "casino" and not overlay then CAS.drawWindow() end
    elseif activeApp == "notepad" then
      NOTE.touch(x, y, btn)
    elseif activeApp == "stock" then
      local wasFocus = ST.focus()
      ST.focus(false)
      hit(ST.regions(), x, y)
      if wasFocus and not ST.focus() and activeApp == "stock" and not overlay then ST.drawInput() end
    end
  end
  local function toApp(x, y)
    local ox, oy = UI.offset(activeApp)
    return x - ox, y - oy
  end
  local scrolls = { email = EMAIL.scroll, notepad = NOTE.scroll, sys = SYS.scroll, stock = ST.scroll, bank = BANK.scroll,
                    casino = function(...) pcall(CAS.scroll, ...) end }
  local kb = require("keyboard")

  local lastTick = 0
  while running do
    UI.toast()
    gpu.flush()                        -- show this pass's drawing in one go
    local ev = { event.pull((ST.busy() or CAS.fast() or UI.pressed()) and 0.05 or 0.5) }
    local name = ev[1]
    UI.reset()
    ev = REMOTE.filter(ev)             -- a remote computer logging in
    name = ev[1]
    local locked = LOCK.isLocked()
    local free = activeApp ~= nil and not overlay and not locked       -- the app in front gets the input
    if name == "touch" or name == "drag" or name == "scroll" or name == "key_down" or name == "clipboard" then LOCK.poke() end
    if name == "interrupted" then
      -- Ctrl+C is Copy while Notepad is in front (use Shut Down in the ◆ menu instead)
      if not ((activeApp == "notepad" or activeApp == "email") and not locked) then running = false end
    elseif name == "key_down" and locked then
      LOCK.key(ev[4])
    elseif name == "key_down" and overlay then
      -- Enter answers a dialog with a single button
      if (ev[4] == 28 or ev[4] == 156) and overlay.enter and computer.uptime() - overlay.at > 0.7 then overlay.enter() end
    elseif name == "key_down" and ev[4] == 15 and kb.isControlDown() then
      UI.nextWindow()
    elseif name == "touch" then
      local x, y, btn = ev[3], ev[4], ev[5]
      if overlay then
        if not hit(overlay.regions, x, y) and not overlay.modal then
          local bar = overlay.bar
          closeOverlay()
          if bar and not overlay then UI.menuAt(x, y) end        -- straight to another menu
        end
      else
        blur()
        if not UI.touch(x, y, btn) then
          local ax, ay = toApp(x, y)
          appTouch(ax, ay, btn)
        end
      end
    elseif name == "drag" then
      if not overlay and not locked and not UI.drag(ev[3], ev[4]) and activeApp == "notepad" then NOTE.drag(toApp(ev[3], ev[4])) end
    elseif name == "drop" then
      if not UI.drop(ev[3], ev[4]) and activeApp == "notepad" then NOTE.drop(toApp(ev[3], ev[4])) end
    elseif name == "scroll" then
      if free and scrolls[activeApp] then
        local ax, ay = toApp(ev[3], ev[4])
        scrolls[activeApp](ax, ay, ev[5])
      end
    elseif name == "key_down" and free then
      if activeApp == "email" then
        local u0 = MAIL.unread()
        EMAIL.key(ev[3], ev[4])
        if MAIL.unread() ~= u0 and not overlay then drawAll() end
      elseif activeApp == "notepad" then NOTE.key(ev[3], ev[4])
      elseif activeApp == "casino" then
        if CAS.focus() then CAS.key(ev[3], ev[4]) else CAS.hotkey(ev[3], ev[4]) end
      elseif activeApp == "stock" and ST.focus() then ST.key(ev[3], ev[4])
      elseif activeApp == "settings" and SET.focus() then SET.key(ev[3], ev[4]) end
    elseif name == "clipboard" and free then
      if activeApp == "email" then EMAIL.clipboard(ev[3]) elseif activeApp == "notepad" then NOTE.clipboard(ev[3]) end
    elseif name == "modem_message" then
      local port, kind = ev[4], ev[6]
      if port == CONFIG.MAIL_PORT and kind == "MAIL" then
        local ok, e = pcall(MAIL.onMessage, ev[3], ev[7], ev[8], ev[9], ev[10], ev[11], ev[12])
        if not ok then UI.oops("Email", e) end
      elseif port == CONFIG.BANK_PORT and kind == "BANK" then
        pcall(BANK.onMessage, ev[3], ev[7], ev[8])
      elseif port == CONFIG.GOV_PORT and kind == "GOV" then
        local ok, e = pcall(BANK.onGov, ev[3], ev[7], ev[8], ev[9])
        if not ok then UI.oops("Bank", e) end
      elseif port == CONFIG.HOUSE_PORT and kind == "HOUSE" then
        local ok, e = pcall(CAS.onHouse, ev[3], ev[7], ev[8], ev[9], ev[10])
        if not ok then UI.oops("Casino", e) end
      elseif port == CONFIG.CASINO_PORT and kind == "BJ" then
        local ok, e = pcall(CAS.onTable, ev[3], ev[5], ev[7], ev[8], ev[9], ev[10])
        if not ok then UI.oops("Casino", e) end
      elseif port == CONFIG.CASINO_PORT and kind == "HR" then
        local ok, e = pcall(CAS.onRace, ev[3], ev[5], ev[7], ev[8], ev[9], ev[10])
        if not ok then UI.oops("Casino", e) end
      end
    end

    UI.tick()
    ST.pump()
    local okc, ce = pcall(CAS.pump)
    if not okc then UI.oops("Casino", ce) end
    if ST.hasInternet() and ST.hasTickers() and not ST.busy() and ST.due() then
      ST.refreshAll()
    end

    local up = computer.uptime()
    if running and up - lastTick >= 1 then
      lastTick = up
      local t = now()
      if LOCK.isLocked() then
        LOCK.tick(t)
      elseif not overlay then
        if activeApp == "stock" then ST.drawStatus() end
        UI.drawFront()
      end
      SYS.tick(activeApp == "sys" and not overlay and not LOCK.isLocked())
      REMOTE.tick()
      pcall(ST.tick)
      pcall(CAS.tick)
      local okm, me2 = pcall(MAIL.tick)
      if not okm then UI.oops("Email", me2) end
      local okb, be = pcall(BANK.tick)
      if not okb then UI.oops("Bank", be) end
      -- lock after the idle time set in Settings (0 = never)
      local mins = SETTINGS.lockMins or 0
      if mins > 0 and not LOCK.isLocked() and LOCK.idle() >= mins * 60 then LOCK.lock() end
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
pcall(NOTE.emergency)              -- Notepad: unsaved text -> /home/Documents/... (recovered).txt
pcall(EMAIL.emergency)             -- Email: the email being written -> Drafts
pcall(MAIL.save)                   -- Email: contacts
pcall(ST.save)                     -- Brokerage: price + portfolio-value history
pcall(CAS.save)                    -- Casino: table + history (money is already in the account file)
pcall(BANK.save)                   -- Bank: economy history (balances are already in the account file)
gpu.setResolution(oldW, oldH)
-- somebody logged in with lymremote.lua: Lymanos runs there now. Start again afterwards
if ok and REMOTE.next() then
  gpu.setResolution(W, H)
  local oks, es = xpcall(REMOTE.serve, debug.traceback)
  if not oks then io.stderr:write(tostring(es) .. "\n") end
  return LYMANOS()
end
rgpu.setBackground(0x000000)
rgpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then
  io.stderr:write(tostring(err) .. "\n")
end
end
return LYMANOS(...)
