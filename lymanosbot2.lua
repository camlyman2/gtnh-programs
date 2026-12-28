--[[
  lymanosbot.lua  -  Lymanos Bots: simulated citizens for the Lymanos economy

  Every bot has a name, a personality and its own bank account. By themselves they
    - get the salary the Government server sets for them, every day at payday
    - pay the Government's taxes on salary, trading profit and casino winnings
    - buy and sell stocks at real prices while the New York market is open
    - visit the casino and play against the real house wallet
    - have the odd stroke of good or bad luck (can be turned off)
  Their savings and investments count in the economy like any player's.

  Pages (click, or press 1 / 2 / 3):
    Citizens   every bot, what it is doing now, and the latest news
    Bot        one bot: net worth graph, holdings, account, taxes, casino
    Economy    mood (recession / normal / boom), how busy they are, casino and
               life events on or off, where the bots' money is, links, prices

  How it talks to the other servers (the same messages a player's Lymanos sends):
    port 4045  "BANK", "STAT"   every bot's balances, about every 25 s (b = 1: a bot).
               A removed bot is announced with gone = 1, so it leaves the lists.
    port 4047  "GOV"            SYNC / INFO / BONUSOK / TAX / TAXOK with lymanosgov.lua
    port 4044  "HOUSE"          BET / BETOK / RESULT / PAID with houseview.lua. A whole
               casino visit is ONE bet: the money brought in, and what was left of it.
  Every step that moves money is saved first and sent until it is answered, so a
  restart or a lost message never loses or doubles money.

  Files written on this computer:
    /home/lymanosbot_data.dat       the list of bots, settings, news
    /home/lymanosbots/<id>.dat      one file per bot

  Needs: tier 3 GPU + tier 3 screen (160x50), a Wireless Network Card (tier 2:
  400 blocks) and an Internet Card (without one the bots don't trade).
  Exit: the red button or Ctrl+C.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  BANK_PORT = 4045,            -- these must match lymanos.lua, lymanosgov.lua and houseview.lua
  HOUSE_PORT = 4044,
  GOV_PORT = 4047,
  PAYDAY_HOUR = 21,            -- US Eastern time, the same as in lymanos.lua
  PAYDAY_MINUTE = 0,
  BACKPAY_DAYS = 30,           -- paydays missed while this computer was off: paid later, at most this many
  MAX_BOTS = 100,
  -- what the bots can buy (Yahoo symbols). Up to about 15 is fine
  TICKERS = { "SPY", "AAPL", "MSFT", "NVDA", "TSLA", "AMZN", "AMD", "KO", "XOM", "JPM" },
  INCOME = { "KO", "XOM", "JPM", "SPY" },    -- what a retiree buys
  WILD = { "TSLA", "NVDA", "AMD" },          -- what a gambler buys
  QUOTE_EVERY = 60,            -- seconds between prices of one stock while the market is open
  QUOTE_CLOSED = 1800,         -- the same while it is closed
  DIVIDEND_EVERY = 21600,      -- seconds between dividend checks per stock the bots own
  STAT_EVERY = 25,             -- seconds between announcements of each bot
  SYNC_EVERY = 45,             -- seconds between check-ins of each bot with the Government
  BROKE = 100,                 -- net worth below this = broke (the Government may pay welfare)
  DATA_FILE = "/home/lymanosbot_data.dat",
  BOT_DIR = "/home/lymanosbots",
}

--------------------------------------------------------------- MODULES
local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local filesystem    = require("filesystem")
local serialization = require("serialization")
local unicode       = require("unicode")
local term          = require("term")

local floor, ceil, max, min, abs = math.floor, math.ceil, math.max, math.min, math.abs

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
  gpu = setmetatable({}, { __index = rgpu })
  function gpu.setForeground(c) local o = cf; cf = c; return o end
  function gpu.setBackground(c) local o = cb; cb = c; return o end
  function gpu.getForeground() return cf end
  function gpu.getBackground() return cb end
  function gpu.set(x, y, s, vertical)
    local k, i = cf * P + cb, 0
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
        if yy >= 1 and yy <= SH and x >= 1 and x <= SW then
          local idx = (yy - 1) * SW + x
          wc[idx], wk[idx] = ch, k
          touch(yy, x, x)
        end
        i = i + 1
      end
    elseif y >= 1 and y <= SH then
      local base, first = (y - 1) * SW, nil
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

----------------------------------------------------------------- WIRELESS
local wlan
for addr in component.list("modem") do
  local m = component.proxy(addr)
  if m.isWireless() then wlan = m; break end
end
if not wlan then
  local a = component.list("modem")()
  if a then wlan = component.proxy(a) end
end
if not wlan then
  io.stderr:write("No network card found. Install a Wireless Network Card (tier 2).\n")
  return
end
wlan.open(CONFIG.BANK_PORT)
wlan.open(CONFIG.HOUSE_PORT)
wlan.open(CONFIG.GOV_PORT)
local inet = component.list("internet")()
inet = inet and component.proxy(inet)

------------------------------------------------------- REAL-WORLD TIME
-- Writing a file stamps it with the server's real clock (checked every 20 s).
local syncReal, syncUp
local function now()
  local up = computer.uptime()
  if not syncUp or up - syncUp >= 20 or not syncReal then
    syncUp, syncReal = up, nil
    for _, p in ipairs({ "/tmp/.lymanosbot_clock", "/home/.lymanosbot_clock" }) do
      local f = io.open(p, "w")
      if f then
        f:write("t"); f:close()
        local v = filesystem.lastModified(p)
        if v and v > 1e11 then v = v / 1000 end
        if v and v > 1e9 then syncReal = v; break end
      end
    end
  end
  return syncReal and syncReal + (up - syncUp) or up
end
local function realTime(t) return t and t > 1e9 end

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

-- the parts of a time, worked out once a second
local eastT, eastV
local function east(t)
  t = floor(t)
  if t ~= eastT then eastT, eastV = t, toEastern(t) end
  return eastV
end
local function dayNo(t) local e = east(t); return daysFromCivil(e.year, e.month, e.day) end

------------------------------------------------------------ HELPERS
local function cents(v) return floor(v * 100 + 0.5) / 100 end
local function rnd(a, b) return a + (b - a) * math.random() end
local function chance(p) return math.random() < p end
local function pick(l) return l[math.random(#l)] end
local function commas(n)
  local s, k = string.format("%d", floor(n + 0.5)), nil
  repeat s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2") until k == 0
  return s
end
local function money(n)
  if not n then return "--" end
  local neg = n < 0
  local c = floor(abs(n) * 100 + 0.5)
  return (neg and c > 0 and "-$" or "$") .. commas(floor(c / 100)) .. string.format(".%02d", c % 100)
end
local function short(n)
  local a = abs(n)
  local s
  if a >= 1e9 then s = string.format("%.2fB", a / 1e9)
  elseif a >= 1e6 then s = string.format("%.2fM", a / 1e6)
  elseif a >= 1e4 then s = string.format("%.1fK", a / 1e3)
  else return money(n) end
  return (n < 0 and "-$" or "$") .. s
end
local function signed(n, f) return (n > 0.004 and "+" or "") .. (f or money)(n) end
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local function dayStamp(t)
  if not realTime(t) then return "--" end
  local e = toEastern(t)
  return MONTHS[e.month] .. string.format(" %02d", e.day)
end
local function clock(t)
  if not realTime(t) then return "--:--" end
  local e = toEastern(t)
  local h = e.hour % 12
  return string.format("%d:%02d %s", h == 0 and 12 or h, e.min, e.hour < 12 and "AM" or "PM")
end

-- a new file first, then swapped in: a crash or a full drive never leaves half a file
local function saveFile(path, t)
  local ok, raw = pcall(serialization.serialize, t)
  if not ok then return false end
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  local w = f:write(raw)
  f:close()
  if not w or (filesystem.size(tmp) or 0) < #raw then filesystem.remove(tmp); return false end
  if filesystem.exists(path) then filesystem.remove(path) end
  filesystem.rename(tmp, path)
  return true
end
local function loadFile(path)
  for _, p in ipairs({ path, path .. ".tmp" }) do
    local f = io.open(p, "r")
    if f then
      local raw = f:read("*a"); f:close()
      local ok, t = pcall(serialization.unserialize, raw)
      if ok and type(t) == "table" then return t end
    end
  end
end

------------------------------------------------------- PERSONALITIES
-- start = money at birth, visits = { chance of a casino night, most visits that
-- night }, stake = part of the savings brought along, games = what it plays,
-- iv = minutes between looks at the market
local PERS = {
  saver   = { name = "Saver", col = 0x339240, start = { 40000, 80000 }, iv = 390,
              about = "Rarely invests, never gambles." },
  index   = { name = "Index investor", col = 0x336DBF, start = { 30000, 60000 }, iv = 390, visits = { 0.03, 1 }, stake = { 0.005, 0.01 },
              games = { "bj" }, about = "Buys SPY after every payday and holds it, whatever happens." },
  trader  = { name = "Day trader", col = 0x6649BF, start = { 35000, 70000 }, iv = 45, visits = { 0.12, 1 }, stake = { 0.01, 0.03 },
              games = { "bj", "ride" }, about = "Trades all day, chases winners, cuts losers." },
  panic   = { name = "Panic seller", col = 0xCC9240, start = { 25000, 50000 }, iv = 30, visits = { 0.10, 1 }, stake = { 0.01, 0.02 },
              games = { "rl", "hr" }, about = "Buys what is already up, sells everything when it drops." },
  gambler = { name = "Gambler", col = 0xCC2440, start = { 8000, 20000 }, iv = 200, visits = { 0.85, 3 }, stake = { 0.10, 0.30 },
              games = { "bj", "ride", "rl", "hr" }, about = "At the casino most nights. Going broke is only a matter of time." },
  retiree = { name = "Retiree", col = 0x3392BF, start = { 110000, 160000 }, iv = 390, visits = { 0.15, 1 }, stake = { 0.003, 0.008 },
              games = { "hr" }, about = "Lives off savings and dividends. A little horse racing on the side." },
}
local PKEYS = { "saver", "index", "trader", "panic", "gambler", "retiree" }
-- the first six citizens (first start only)
local FIRST = { { "Penny", "saver" }, { "Victor", "index" }, { "Dash", "trader" }, { "Nelly", "panic" }, { "Ace", "gambler" }, { "Walter", "retiree" } }
local NAMES = {}
for n in ([[Gary Linda Marcus Rosa Otto Hazel Felix Ruby Stanley Mabel Hugo Ivy Clyde Pearl Rufus Dottie Vince Wanda Earl Greta
  Boris Tilly Cedric Opal Duncan Flora Mitch Sasha Norman Bianca Percy Lola Quentin Maude Ralph Nina Silas Trudy Ernie Zelda
  Barney Cleo Desmond Edith Frank Gloria Harvey Irma Jasper Kiki Leroy Mona Nigel Olga Pablo Queenie Randall Sylvia Theo Uma
  Vernon Willa Xavier Yolanda Zack Agnes Bruno Celeste Dexter Elsie Floyd Ginger Howard Inez Jerome Kelly Lionel Marge Ned
  Odette Pierce Roxy Sheldon Tess Ulysses Vera Wendell Yvonne]]):gmatch("%a+") do NAMES[#NAMES + 1] = n end
local GNAME = { bj = "Blackjack", ride = "Let it Ride", rl = "Roulette", hr = "Horse Racing" }

--------------------------------------------------------------- STATE
local G = { bots = {}, mood = 0, pace = 1, casino = true, life = true, paused = false,
            feed = {}, gone = {}, people = {}, seq = 0, q = {} }
local byName, byRid = {}, {}
local dirty = false                       -- the shared file needs saving
local function news(b, text, col)
  table.insert(G.feed, 1, { t = floor(now()), n = b and b.n or "", x = text, c = col or 1 })
  while #G.feed > 80 do table.remove(G.feed) end
  dirty = true
end
local function saveShared()
  local ids = {}
  for i, b in ipairs(G.bots) do ids[i] = b.id end
  local q = {}
  for s, v in pairs(G.q) do q[s] = { p = v.price, c = v.prev, t = v.time } end
  if saveFile(CONFIG.DATA_FILE, { v = 1, ids = ids, mood = G.mood, pace = G.pace, casino = G.casino, life = G.life,
      paused = G.paused, feed = G.feed, gone = G.gone, people = G.people, seq = G.seq, q = q }) then dirty = false end
end

----------------------------------------------------------------- BOTS
local BOT = {}
local function path(b) return CONFIG.BOT_DIR .. "/" .. b.id .. ".dat" end
-- false = it couldn't be written (full drive): then nothing may be sent
local function save(b)
  local r = {}
  for k, v in pairs(b) do if k:sub(1, 1) ~= "_" then r[k] = v end end
  r.hist = nil
  r.h = table.concat(b.hist, ",")
  b._dirty = not saveFile(path(b), r)
  return not b._dirty
end
-- THE place a bot's savings change
local function tx(b, amt, kind, desc)
  b.cash = cents(b.cash + amt)
  table.insert(b.tx, 1, { floor(now()), kind, cents(amt), b.cash, desc })
  while #b.tx > 60 do table.remove(b.tx) end
  b._dirty = true
end
local function priceOf(sym, h) local q = G.q[sym]; return q and q.price or (h and h.avg) or 0 end
local function invested(b)
  local v = 0
  for s, h in pairs(b.st) do v = v + h.sh * priceOf(s, h) end
  return v
end
local function pendTax(b)
  local n = 0
  for _, p in ipairs(b.tax.pend) do n = n + (p.s or 0) + (p.r or 0) + (p.c or 0) end
  return n
end
-- savings + shares. Money on the casino table still belongs to the bot here
local function worth(b) return b.cash + invested(b) end
local function onTable(b) return b.cas and b.cas.a or 0 end
local function broke(b) return worth(b) + onTable(b) < CONFIG.BROKE end

local function newTax() return { on = false, r = {}, days = 1, a = {}, owe = {}, pend = {}, paid = {} } end
local function make(name, k, cash)
  local P = PERS[k]
  G.seq = G.seq + 1
  local t = floor(now())
  local b = { id = string.format("b%d-%d", G.seq, t % 1000000), n = name, k = k, born = t, cash = 0, risk = floor(rnd(70, 135)) / 100,
    st = {}, tx = {}, hist = {}, tax = newTax(), bids = {}, dh = {}, divs = {}, div = 0, sals = 0, cv = 0, cn = 0, tn = 0, lk = 0, nt = 0 }
  cash = cash or floor(rnd(P.start[1], P.start[2]) / 100) * 100
  b.start = cash
  tx(b, cash, "OPEN", "Account opened")
  return b
end
local function add(b)
  G.bots[#G.bots + 1] = b
  byName[b.n] = b
  if b.cas then byRid[b.cas.id] = b end
end
local RESERVED = { house = true, government = true, everyone = true, bots = true }
-- why a name can't be used (nil = fine). Names must be unique in the whole economy
local function nameTaken(name, except)
  local l = name:lower()
  if RESERVED[l] or RESERVED[l:gsub("^the ", "")] then return "That name is reserved." end
  for _, b in ipairs(G.bots) do if b ~= except and b.n:lower() == l then return "There already is a bot called " .. b.n .. "." end end
  for p in pairs(G.people) do if p:lower() == l then return p .. " is a player's name." end end
end
local function freeName()
  local l = {}
  for _, n in ipairs(NAMES) do if not nameTaken(n) then l[#l + 1] = n end end
  if #l > 0 then return pick(l) end
  local i = 2
  while true do
    local n = pick(NAMES):sub(1, 9) .. " " .. i
    if not nameTaken(n) then return n end
    i = i + 1
  end
end
local function goodName(s)
  s = tostring(s or ""):gsub("[^%w %-_%.']", ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
  return s:sub(1, 14)
end

function BOT.load()
  if not filesystem.exists(CONFIG.BOT_DIR) then filesystem.makeDirectory(CONFIG.BOT_DIR) end
  local t = loadFile(CONFIG.DATA_FILE)
  if not t then return false end
  for _, k in ipairs({ "mood", "pace", "seq" }) do G[k] = tonumber(t[k]) or G[k] end
  for _, k in ipairs({ "feed", "gone", "people" }) do if type(t[k]) == "table" then G[k] = t[k] end end
  G.casino, G.life, G.paused = t.casino ~= false, t.life ~= false, t.paused == true
  for s, v in pairs(type(t.q) == "table" and t.q or {}) do G.q[s] = { price = v.p, prev = v.c, time = v.t, at = nil } end
  local bad = 0
  for _, id in ipairs(t.ids or {}) do
    local b = loadFile(CONFIG.BOT_DIR .. "/" .. id .. ".dat")
    if b and b.id and b.n and PERS[b.k] and tonumber(b.cash) then
      b.hist = {}
      for v in tostring(b.h or ""):gmatch("[^,]+") do b.hist[#b.hist + 1] = tonumber(v) end
      b.h = nil
      for _, k in ipairs({ "st", "tx", "bids", "dh", "divs" }) do b[k] = b[k] or {} end
      b.tax = b.tax or newTax()
      add(b)
    else bad = bad + 1 end
  end
  if bad > 0 then news(nil, bad .. " bot file(s) could not be read and were left out.", 3) end
  return true
end
function BOT.start()
  if BOT.load() then return end
  for _, f in ipairs(FIRST) do
    local b = make(nameTaken(f[1]) and freeName() or f[1], f[2])
    add(b); save(b)
    news(b, "moved to town with " .. money(b.cash) .. ".", 1)
  end
  saveShared()
end

-- one net worth point an hour, 30 days (hours while this was off are filled flat)
local HOURS = 720
local function record(b, t)
  local slot = floor(t / 3600)
  local v = floor(worth(b) + onTable(b) + 0.5)
  if not b.ht or #b.hist == 0 then b.ht, b.hist = slot, { v }
  elseif slot > b.ht then
    local last = b.hist[#b.hist]
    for _ = 1, min(slot - b.ht - 1, HOURS) do b.hist[#b.hist + 1] = last end
    b.hist[#b.hist + 1] = v
    b.ht = slot
    while #b.hist > HOURS do table.remove(b.hist, 1) end
    b._dirty = true
  else b.hist[#b.hist] = v end
  local d = dayNo(t)
  if b.dday ~= d then b.dday, b.dstart = d, v; b._dirty = true end
end

----------------------------------------------------------------- STOCKS
local MK = { cur = nil, hold = 0, div = {}, err = nil, spySeen = nil }
local function urlEncode(s) return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end)) end
local function jnum(s, key) return tonumber(s:match('"' .. key .. '"%s*:%s*([%-%d%.eE+]+)')) end
local function byClock(t)
  if not realTime(t) then return false end
  local e = east(t)
  local m = e.hour * 60 + e.min
  return e.wday ~= "Sat" and e.wday ~= "Sun" and m >= 570 and m < 960
end
-- open = the usual hours, and SPY really traded in the last 20 minutes (so not on holidays)
function MK.open()
  local t = now()
  if not byClock(t) then return false end
  local q = G.q[CONFIG.TICKERS[1]]
  return q ~= nil and q.at ~= nil and q.time ~= nil and t - q.time < 1200
end
local function change(sym)
  local q = G.q[sym]
  return q and q.price and q.prev and q.prev > 0 and (q.price / q.prev - 1) * 100 or 0
end
-- a price that is good enough to trade at
local function fresh(sym)
  local q = G.q[sym]
  return q and q.at and q.price and q.price > 0 and computer.uptime() - q.at < 240 and q.price or nil
end

local function sharesAt(b, sym, d)
  for _, e in ipairs(b.dh[sym] or {}) do if e[1] >= d then return e[2] end end
  return b.st[sym] and b.st[sym].sh or 0
end
local function mark(b, sym)                       -- before the number of shares changes
  local d, l = dayNo(now()), b.dh[sym] or {}
  b.dh[sym] = l
  if l[#l] and l[#l][1] == d then return end
  l[#l + 1] = { d, b.st[sym] and b.st[sym].sh or 0 }
  while #l > 1 and l[1][1] < d - 40 do table.remove(l, 1) end
end
local function dividends(sym, body)
  local block = body:match('"dividends"%s*:%s*(%b{})')
  if not block then return end
  local today = dayNo(now())
  for obj in block:sub(2, -2):gmatch("%b{}") do
    local a, t = jnum(obj, "amount"), jnum(obj, "date")
    local d = t and dayNo(t)
    if a and a > 0 and d and d <= today and d > today - 30 then
      for _, b in ipairs(G.bots) do
        local key = sym .. ":" .. d
        if d > dayNo(b.born) and not b.divs[key] then
          b.divs[key] = d
          local pay = cents(a * sharesAt(b, sym, d))
          if pay > 0 then
            tx(b, pay, "DIVIDEND", sym .. " dividend")
            b.div = cents(b.div + pay)
            news(b, "got a " .. money(pay) .. " dividend from " .. sym .. ".", 2)
          end
          for k, dd in pairs(b.divs) do if dd < today - 60 then b.divs[k] = nil end end
          b._dirty = true
        end
      end
    end
  end
end

local function finish(err)
  local c = MK.cur
  MK.cur = nil
  pcall(c.h.close)
  local up = computer.uptime()
  local body = table.concat(c.parts)
  local price = not err and jnum(body, "regularMarketPrice")
  if not price and not err then err = body:match('"description"%s*:%s*"([^"]*)"') or "no price in the reply" end
  if err then
    MK.err = c.sym .. ": " .. tostring(err)
    if tostring(err):find("429") then MK.hold = up + 120 end
    if c.div then MK.div[c.sym] = up - CONFIG.DIVIDEND_EVERY + 900 else G.q[c.sym] = G.q[c.sym] or {}; G.q[c.sym].try = up end
    return
  end
  MK.err = nil
  if c.div then MK.div[c.sym] = up; dividends(c.sym, body); return end
  G.q[c.sym] = { price = price, prev = jnum(body, "chartPreviousClose") or jnum(body, "previousClose") or price,
                 time = jnum(body, "regularMarketTime"), at = up, try = up }
end
local function nextRequest()
  local up = computer.uptime()
  if up < MK.hold then return end
  local every = byClock(now()) and CONFIG.QUOTE_EVERY or CONFIG.QUOTE_CLOSED
  local best, late
  for _, s in ipairs(CONFIG.TICKERS) do
    local q = G.q[s]
    if not q or not q.try then return s end
    local d = up - q.try - every
    if d >= 0 and (not late or d > late) then best, late = s, d end
  end
  if best then return best end
  if not realTime(now()) then return end
  for _, b in ipairs(G.bots) do
    for s in pairs(b.st) do if up - (MK.div[s] or -1e9) >= CONFIG.DIVIDEND_EVERY then return s, true end end
  end
end
-- one download at a time, a little work per pass
function MK.pump()
  if not inet then return end
  if not MK.cur then
    local sym, div = nextRequest()
    if not sym then return end
    local url = "https://query1.finance.yahoo.com/v8/finance/chart/" .. urlEncode(sym) .. (div and "?interval=1d&range=1mo&events=div" or "?interval=1d&range=1d")
    local ok, h, why = pcall(inet.request, url, nil, { ["User-Agent"] = "Mozilla/5.0 (compatible; OpenComputers Lymanos)", ["Accept"] = "application/json" })
    MK.cur = { sym = sym, div = div, parts = {}, t0 = computer.uptime(), h = ok and h or { close = function() end } }
    if not ok or not h then finish("request failed: " .. tostring(ok and why or h)) end
    return
  end
  local c = MK.cur
  if computer.uptime() - c.t0 > 20 then return finish("timed out") end
  if not c.on then
    local ok, done, why = pcall(c.h.finishConnect)
    if not ok then return finish(done) end
    if done == nil then return finish(why or "connection failed") end
    c.on = done
    if not done then return end
  end
  for _ = 1, 4 do
    local ok, chunk, why = pcall(c.h.read, 8192)
    if not ok then return finish(chunk) end
    if chunk == nil then
      local okc, code = pcall(c.h.response)
      if why then return finish(why) end
      if okc and code == 429 then return finish("HTTP 429") end
      return finish()
    end
    if chunk == "" then return end
    c.parts[#c.parts + 1] = chunk
  end
end
function MK.busy() return MK.cur ~= nil end

-------------------------------------------------------------- TRADING
local TR = {}
-- income for the next tax bill: "s" salary, "r" trading profit, "c" casino (net)
local function taxable(b, k, v)
  if b.tax.on then b.tax.a[k] = cents((b.tax.a[k] or 0) + v) end
end
local function buy(b, sym, usd, why)
  local p = fresh(sym)
  if not p then return end
  local n = floor(min(usd, b.cash) / p)
  if n < 1 then return end
  local cost = cents(n * p)
  if cost > b.cash then return end
  mark(b, sym)
  local h = b.st[sym] or { sh = 0, avg = 0 }
  h.avg = (h.avg * h.sh + cost) / (h.sh + n)
  h.sh = h.sh + n
  b.st[sym] = h
  tx(b, -cost, "STOCK", "Bought " .. n .. " " .. sym .. " @ " .. money(p))
  news(b, "bought " .. n .. " " .. sym .. " for " .. money(cost) .. (why and " (" .. why .. ")" or "") .. ".", 1)
  return n
end
local function sell(b, sym, n, why)
  local h, p = b.st[sym], fresh(sym)
  if not h or not p then return end
  n = min(floor(n), h.sh)
  if n < 1 then return end
  local got = cents(n * p)
  local pl = cents(got - h.avg * n)
  mark(b, sym)
  h.sh = h.sh - n
  if h.sh <= 0 then b.st[sym] = nil end
  taxable(b, "r", pl)
  b.tn = cents(b.tn + pl)
  tx(b, got, "STOCK", "Sold " .. n .. " " .. sym .. " @ " .. money(p))
  news(b, "sold " .. n .. " " .. sym .. ", " .. (pl >= 0 and "making " or "losing ") .. money(abs(pl)) .. (why and " (" .. why .. ")" or "") .. ".", pl >= 0 and 2 or 3)
  return pl
end
local function sellAll(b, why)
  local l, sum = {}, nil
  for s in pairs(b.st) do l[#l + 1] = s end
  for _, s in ipairs(l) do local pl = sell(b, s, 1e9, why); if pl then sum = (sum or 0) + pl end end
  return sum
end
local function hottest(n)                         -- the n stocks that are up most today
  local l = {}
  for _, s in ipairs(CONFIG.TICKERS) do if fresh(s) then l[#l + 1] = s end end
  table.sort(l, function(x, y) return change(x) > change(y) end)
  while #l > n do table.remove(l) end
  return l
end

local THINK = {}
function THINK.saver(b, cash, inv, tot, m)
  if m < 0 and inv > 0 and chance(0.3) then return sellAll(b, "playing it safe") end
  if chance(0.3) and inv < tot * (0.15 + 0.05 * m) then buy(b, pick({ "KO", "SPY" }), max(tot * 0.04, 900), "a little nest egg") end
end
function THINK.index(b, cash)                     -- never sells
  local spare = cash - 500
  if spare > 0 then buy(b, CONFIG.TICKERS[1], max(min(spare, 3000), spare * 0.25), "as always") end
end
function THINK.trader(b, cash, inv, tot, m)
  local hold = {}
  for s, h in pairs(b.st) do hold[#hold + 1] = { s, h } end
  for _, x in ipairs(hold) do
    local p = fresh(x[1])
    local pl = p and (p / x[2].avg - 1) * 100 or 0
    if pl > 1.4 * b.risk then sell(b, x[1], x[2].sh, "taking profit")
    elseif pl < -0.9 * b.risk then sell(b, x[1], x[2].sh, "cutting losses")
    elseif chance(0.08) then sell(b, x[1], x[2].sh, "bored of it") end
  end
  if b.cash > tot * 0.1 and chance(0.6 + 0.2 * m) then
    local l = hottest(3)
    if #l > 0 then buy(b, pick(l), b.cash * rnd(0.15, 0.35) * b.risk, "chasing a winner") end
  end
end
function THINK.panic(b, cash, inv, tot, m)
  local spy, t = change(CONFIG.TICKERS[1]), now()
  if inv > 0 then
    b.pk = max(b.pk or 0, inv)
    local drop = (1 - inv / b.pk) * 100
    if drop > 1.6 * b.risk * (1 + 0.5 * m) or spy < -1.1 then
      sellAll(b, "PANIC!")
      b.pk, b.sulk = nil, floor(t + rnd(18, 50) * 3600)
      return
    end
  end
  if (b.sulk or 0) < t and inv < tot * 0.5 and spy > (m > 0 and -0.3 or 0.15) and chance(0.5) then
    local s = hottest(1)[1]
    if s and buy(b, s, b.cash * rnd(0.35, 0.6), "everyone is buying it") then b.pk = invested(b) end
  end
end
function THINK.gambler(b, cash, inv, tot, m)
  if inv > 0 and (cash < 2000 or chance(0.15)) then sellAll(b, "needs chips")
  elseif chance(0.15 + 0.1 * m) then buy(b, pick(CONFIG.WILD), max(500, cash * rnd(0.1, 0.25)), "a hunch") end
end
function THINK.retiree(b, cash, inv, tot, m)
  if m < 0 and inv > tot * 0.35 and chance(0.4) then
    for s, h in pairs(b.st) do return sell(b, s, ceil(h.sh / 3), "too old for this") end
  end
  if cash < 3000 and inv > 0 then
    for s, h in pairs(b.st) do return sell(b, s, max(1, ceil(h.sh * 0.1)), "pocket money") end
  end
  if inv < tot * (0.6 + 0.1 * m) then buy(b, pick(CONFIG.INCOME), tot * 0.1, "for the dividends") end
end

function TR.tick(b, t)
  if G.paused or b.pz then return end
  local iv = PERS[b.k].iv / G.pace
  local d = dayNo(t)
  if b.sday ~= d then                             -- a new session: nobody rushes in at 9:30 sharp
    b.sday, b.nt = d, t + rnd(1, min(iv, 180)) * 60
    b._dirty = true
    return
  end
  if t < b.nt then return end
  b.nt = t + iv * 60 * rnd(0.6, 1.4)
  local inv = invested(b)
  THINK[b.k](b, b.cash, inv, b.cash + inv, G.mood)
  b._dirty = true
end

--------------------------------------------------------------- CASINO
-- A visit: the stake is one bet with the house, the evening is played out here with
-- the house's own rules and odds, and what is left of the stake is the result.
local CZ = { addr = nil, heard = nil, rules = nil, wallet = nil, parsed = -99 }
function CZ.online() return CZ.heard ~= nil and computer.uptime() - CZ.heard <= 20 end
local function toHouse(kind, a) if CZ.addr then pcall(wlan.send, CZ.addr, CONFIG.HOUSE_PORT, "HOUSE", kind, a) end end

-- one hand of blackjack (endless shoe, a player who mostly knows what to do): result in bets
local function card() local c = math.random(13); return c == 1 and 11 or min(c, 10) end
local function handOf(...)
  local tot, soft = 0, 0
  for _, c in ipairs({ ... }) do tot = tot + c; if c == 11 then soft = soft + 1 end end
  while tot > 21 and soft > 0 do tot, soft = tot - 10, soft - 1 end
  return tot, soft
end
local function hit(tot, soft)
  local c = card()
  tot = tot + c
  if c == 11 then soft = soft + 1 end
  while tot > 21 and soft > 0 do tot, soft = tot - 10, soft - 1 end
  return tot, soft
end
local function blackjack(R)
  local a, b2, up, hole = card(), card(), card(), card()
  local p, ps = handOf(a, b2)
  local d, ds = handOf(up, hole)
  if p == 21 or d == 21 then return p == d and 0 or (p == 21 and R.pays or -1) end
  local bet = 1
  if ps == 0 and (p == 11 or p == 10) and up < 10 then
    bet = 2
    p, ps = hit(p, ps)
  else
    while true do
      local stand
      if ps > 0 then stand = p >= 18 else stand = p >= 17 or (p >= 13 and up <= 6) or (p == 12 and up >= 4 and up <= 6) end
      if stand then break end
      p, ps = hit(p, ps)
      if p > 21 then return -bet end
    end
  end
  if p > 21 then return -bet end
  while d < 17 or (d == 17 and ds > 0 and R.h17) do d, ds = hit(d, ds) end
  if d > 21 or p > d then return bet end
  return p == d and 0 or -bet
end
-- one bet -> what comes back on top of it, in bets (-1 = lost)
local PLAY = {
  bj = function(R) return blackjack(R.bj) end,
  ride = function(R) local x = pick({ 1.5, 2, 2, 3 }); return chance((1 - R.ride.edge) / x) and x - 1 or -1 end,
  rl = function(R)
    local n = R.rl.wheel == "european" and 37 or 38
    if chance(0.15) then return chance(1 / n) and 35 or -1 end      -- a lucky number
    return chance(18 / n) and 1 or -1                               -- red
  end,
  hr = function(R) local x = pick({ 2, 3, 4, 6, 10 }); return chance((1 - R.hr.edge) / x) and x - 1 or -1 end,
}
local ROUNDS = { bj = "hands", ride = "rides", rl = "spins", hr = "races" }

local function rulesFrom(t)
  local function sub(k) return type(t[k]) == "table" and t[k] or {} end
  local function num(v, d, lo, hi) v = tonumber(v); if not v or v ~= v then return d end return max(lo, min(hi, v)) end
  local bj, ride, rl, hr = sub("bj"), sub("ride"), sub("rl"), sub("hr")
  return { open = t.open ~= false, min = num(t.min, 1, 0.01, 1e12), max = num(t.max, 5000, 0.01, 1e12),
    bj = { on = bj.on ~= false, pays = num(bj.pays, 1.5, 1, 2), h17 = bj.h17 == true },
    ride = { on = t.ride ~= nil and ride.on ~= false, edge = num(ride.edge, 0.03, 0, 0.9), cap = num(ride.cap, 100, 1, 1e6) },
    rl = { on = t.rl ~= nil and rl.on ~= false, wheel = rl.wheel },
    hr = { on = t.hr ~= nil and hr.on ~= false, edge = num(hr.edge, 0.05, 0, 0.9) } }
end
-- the most a visit may pay back, as a multiple of the stake (the house checks this too)
local function capOf(g, R)
  if g == "bj" then return 1 + max(1, R.bj.pays) elseif g == "ride" then return R.ride.cap end
  return g == "rl" and 8 or 5
end

-- in the morning: is it a casino night, and when?
local function plan(b, t)
  local P, d = PERS[b.k], dayNo(t)
  if b.cday == d then return end
  b.cday, b.go = d, {}
  b._dirty = true
  if not P.visits then return end
  local p = min(0.97, P.visits[1] * (1 + 0.4 * G.mood) * (0.6 + 0.4 * G.pace))
  if not chance(p) then return end
  local e = east(t)
  local midnight = floor(t) - (e.hour * 3600 + e.min * 60 + e.sec)
  for i = 1, math.random(P.visits[2]) do b.go[i] = floor(midnight + rnd(16, 23.6) * 3600) end
  table.sort(b.go)
end
local function sendBet(b)
  local c = b.cas
  c.try = computer.uptime()
  toHouse("BET", serialization.serialize({ r = c.id, s = 1, a = c.a, g = c.g, k = "main", p = b.n, x = cents(c.a * c.cap) }))
end
local function sendResult(b)
  local c = b.cas
  c.try = computer.uptime()
  toHouse("RESULT", serialization.serialize({ r = c.id, p = c.res, g = c.g, o = c.o, d = c.d, pl = b.n }))
end
local function visit(b, t)
  local R, P = CZ.rules, PERS[b.k]
  if not R or not R.open or not CZ.online() then return end
  local l = {}
  for _, g in ipairs(P.games) do if R[g].on and capOf(g, R) >= 1.8 then l[#l + 1] = g end end
  if #l == 0 then return end
  local a = b.cash * rnd(P.stake[1], P.stake[2]) * b.risk
  if b.k == "gambler" and b.cash < 1500 then a = b.cash end          -- all in
  a = floor(min(max(a, R.min, 20), R.max, b.cash))
  if a < R.min or a < 5 then return end
  local g = pick(l)
  local id = "bot" .. wlan.address:sub(1, 4) .. string.format("%x%03x", floor(t), math.random(0, 4095))
  b.cas = { id = id, g = g, a = a, st = "w", cap = capOf(g, R), t = floor(t), till = floor(t + rnd(120, 480)) }
  byRid[id] = b
  tx(b, -a, "CASINO", GNAME[g] .. ": money for the night")
  if save(b) then sendBet(b) end
end
-- plays the evening out: 8 bets fit in the stake; stops when broke, well ahead, or tired
local function play(b)
  local c, R = b.cas, CZ.rules
  if not R then return end
  local unit, left, n = c.a / 8, c.a, 0
  local goal = c.a * min(2.2, c.cap - 0.3)
  local tired = math.random(10, 45)
  while left >= unit * 0.99 and left < goal and n < tired do
    left = left + unit * PLAY[c.g](R)
    n = n + 1
  end
  left = cents(max(0, min(left, c.a * c.cap)))
  c.res = left
  c.o = n .. " " .. ROUNDS[c.g] .. ", " .. (left <= 0 and "lost it all" or (left >= c.a and "left ahead" or "left behind"))
  c.d = "brought " .. money(c.a) .. ", left with " .. money(left)
end
function CZ.tick(b, t)
  local c = b.cas
  local up = computer.uptime()
  if c then
    if b._dirty and not save(b) then return end
    if up - (c.try or -99) < 5 then return end
    if c.st == "w" then sendBet(b)
    elseif c.res then sendResult(b)
    elseif t >= c.till then
      play(b)
      if c.res and save(b) then sendResult(b) end
    end
    return
  end
  if G.paused or b.pz or b.off or b.leave or not G.casino then return end
  plan(b, t)
  if b.go and b.go[1] and t >= b.go[1] then
    local late = t - table.remove(b.go, 1)
    b._dirty = true
    if late < 1200 then visit(b, t) end           -- missed ones (computer was off) are skipped
  end
end
function CZ.message(from, kind, a, s, why)
  if kind == "RULES" then
    local up = computer.uptime()
    if CZ.addr == from and up - CZ.parsed < 14 then CZ.heard = up; return end
    local ok, t = pcall(serialization.unserialize, a)
    if ok and type(t) == "table" then CZ.addr, CZ.heard, CZ.parsed, CZ.rules, CZ.wallet = from, up, up, rulesFrom(t), tonumber(t.wallet) end
    return
  end
  if from ~= CZ.addr then return end
  local b = byRid[a]
  local c = b and b.cas
  if not c or c.id ~= a then return end
  if kind == "BETOK" and c.st == "w" then
    c.st = "ok"
    c.till = max(c.till, floor(now()) + 60)
    save(b)
    news(b, "sat down at the casino with " .. money(c.a) .. " (" .. GNAME[c.g] .. ").", 4)
  elseif kind == "BETNO" and c.st == "w" then
    b.cas, byRid[a] = nil, nil
    tx(b, c.a, "CASINO", "Bet returned by the house")
    save(b)
    news(b, "was turned away by the casino: " .. tostring(why) .. ".", 3)
  elseif kind == "PAID" and c.res then
    local got = cents(tonumber(s) or 0)
    b.cas, byRid[a] = nil, nil
    if got > 0 then tx(b, got, "CASINO", GNAME[c.g] .. ": " .. c.o) end
    local net = cents(got - c.a)
    b.cv, b.cn = b.cv + 1, cents(b.cn + net)
    taxable(b, "c", net)
    save(b)
    news(b, (got <= 0 and "lost it all, " .. money(c.a) or (net >= 0 and "won " or "lost ") .. money(abs(net))) .. ", at " .. GNAME[c.g] .. ".", net >= 0 and 2 or 3)
    if broke(b) then news(b, "is broke!", 3) end
  end
end

----------------------------------------------------- GOVERNMENT + BANK
-- the same rules as a player's Bank in lymanos.lua
local GV = { addr = nil, at = nil, t0 = computer.uptime(), acct = nil }
local TK = { "s", "r", "c" }
function GV.online() return GV.at ~= nil and computer.uptime() - GV.at <= 90 end
local function payMinute() return CONFIG.PAYDAY_HOUR * 60 + CONFIG.PAYDAY_MINUTE end
local function lastPayday(t)
  local e = east(t)
  local d = daysFromCivil(e.year, e.month, e.day)
  return e.hour * 60 + e.min >= payMinute() and d or d - 1
end
local function daily(b) return cents((b.sal or 0) / 365) end
local function sync(b)
  b._sync = computer.uptime()
  local T, o = b.tax, 0
  for _, k in ipairs(TK) do o = o + (T.owe[k] or 0) end
  pcall(wlan.broadcast, CONFIG.GOV_PORT, "GOV", "SYNC", b.n,
    serialization.serialize({ v = 1, o = cents(o), w = cents(pendTax(b)), b = 1, k = broke(b) and 1 or nil }))
end
local function announce(b)
  b._stat = computer.uptime()
  pcall(wlan.broadcast, CONFIG.BANK_PORT, "BANK", "STAT", serialization.serialize({ n = b.n, s = b.cash, p = cents(invested(b)),
    sal = (b.off and 0 or b.sal) or 0, x = cents(pendTax(b)), b = 1 }))
end
local function salary(b, t)
  local last = lastPayday(t)
  if not b.lastPay then b.lastPay = last; b._dirty = true; return end
  local n = last - b.lastPay
  if n <= 0 or b.sal == nil then return end       -- never heard from the Government: paydays wait for it
  local days = 0
  for d = max(b.lastPay + 1, last - CONFIG.BACKPAY_DAYS + 1), last do if not b.off or d > b.off then days = days + 1 end end
  b.lastPay = last
  local amt = cents(daily(b) * days)
  if amt > 0 then
    taxable(b, "s", amt)
    b.sals = cents(b.sals + amt)
    tx(b, amt, "SALARY", days == 1 and "Salary" or ("Salary, " .. days .. " days"))
  end
  if b.off and last >= b.off then
    b.off = nil
    news(b, "found a new job.", 2)
  end
  b._dirty = true
  announce(b)
end
local function taxSend(b, force)
  local T, p = b.tax, b.tax.pend[1]
  local up = computer.uptime()
  if not p or (not force and up - (b._tax or -99) < 10) then return end
  b._tax = up
  if b._dirty and not save(b) then return end     -- never send what isn't on the disk
  local msg = serialization.serialize({ n = b.n, g = T.tag, q = p.q, t = p.t, s = p.s, r = p.r, c = p.c })
  if GV.addr and GV.online() then pcall(wlan.send, GV.addr, CONFIG.GOV_PORT, "GOV", "TAX", msg)
  else pcall(wlan.broadcast, CONFIG.GOV_PORT, "GOV", "TAX", msg) end
end
local function taxCollect(b, t)
  local T = b.tax
  if not T.on or (not GV.at and computer.uptime() - GV.t0 < 45) then return end
  local last = lastPayday(t)
  if not T.last then T.last = last; b._dirty = true; return end
  if last - T.last < (T.days or 1) then return end
  local left, pay, sum = b.cash, {}, 0
  for _, k in ipairs(TK) do
    local due = cents(max(0, T.a[k] or 0) * (T.r[k] or 0) / 100 + (T.owe[k] or 0))
    pay[k] = max(0, min(due, left))
    left = cents(left - pay[k])
    T.owe[k] = cents(due - pay[k])
    sum = cents(sum + pay[k])
  end
  T.last = last
  T.a = { s = 0, r = min(0, T.a.r or 0), c = 0 }  -- trading losses count against later profits
  if sum > 0 then
    if not T.tag then T.tag = string.format("bot%s-%s-%d", wlan.address:sub(1, 4), b.id, math.random(1000, 9999)) end
    T.q = (T.q or 0) + 1
    T.pend[#T.pend + 1] = { q = T.q, t = floor(t), s = pay.s, r = pay.r, c = pay.c }
    local w = {}
    for _, k in ipairs(TK) do
      T.paid[k] = cents((T.paid[k] or 0) + pay[k])
      if pay[k] > 0 then w[#w + 1] = ({ s = "salary", r = "trading", c = "casino" })[k] end
    end
    tx(b, -sum, "TAX", "Taxes: " .. table.concat(w, ", "))
  end
  save(b)
  announce(b)
  taxSend(b, true)
end
local function rates(b, x)
  if type(x) ~= "table" then return end
  local T = b.tax
  local on, days, same = x.on == true, max(1, min(30, floor(tonumber(x.days) or 1))), true
  local r = {}
  for _, k in ipairs(TK) do r[k] = max(0, min(100, tonumber(x[k]) or 0)); same = same and T.r[k] == r[k] end
  if same and T.on == on and T.days == days then return end
  if (T.on == true) ~= on then                    -- only income from now on counts
    T.a, T.last = {}, nil
    if on and realTime(now()) then T.last = lastPayday(now()) end
  end
  T.r, T.days, T.on = r, days, on
  b._dirty = true
end
function GV.message(from, kind, a, q)
  if kind == "HELLO" then for i, b in ipairs(G.bots) do b._sync = computer.uptime() - CONFIG.SYNC_EVERY + i * 0.3 end return end
  if kind == "TAXOK" then
    for _, b in ipairs(G.bots) do
      local p = b.tax.pend[1]
      if p and b.tax.tag == a and p.q == tonumber(q) then
        table.remove(b.tax.pend, 1)
        save(b); announce(b); taxSend(b, true)
        return
      end
    end
    return
  end
  if kind ~= "INFO" and kind ~= "ACCT" then return end
  local ok, t = pcall(serialization.unserialize, a)
  if not ok or type(t) ~= "table" then return end
  if kind == "ACCT" then GV.acct = tonumber(t.b) or GV.acct; return end
  local b = type(t.n) == "string" and byName[t.n]
  if not b then return end
  GV.addr, GV.at = from, computer.uptime()
  GV.acct = type(t.acct) == "table" and tonumber(t.acct.b) or GV.acct
  rates(b, t.tax)
  local sal = tonumber(t.sal)
  if sal and sal >= 0 and sal < 1e12 and cents(sal) ~= b.sal then
    if b.sal then news(b, (sal > b.sal and "got a raise to " or "had their pay cut to ") .. money(sal) .. " a year.", sal > b.sal and 2 or 3) end
    b.sal, b._dirty = cents(sal), true
  end
  local acks = {}
  for _, x in ipairs(type(t.b) == "table" and t.b or {}) do
    local id = type(x) == "table" and type(x.id) == "string" and x.id:sub(1, 40)
    local amt = id and tonumber(x.amt)
    if amt and amt > 0 and amt < 1e12 then
      acks[#acks + 1] = id
      local have = false
      for _, y in ipairs(b.bids) do if y == id then have = true end end
      if not have then
        local memo = tostring(x.m or ""):gsub("[%c]", " "):sub(1, 40)
        tx(b, amt, "BONUS", memo ~= "" and memo or "Government bonus")
        b.lk = cents(b.lk + amt)
        b.bids[#b.bids + 1] = id
        while #b.bids > 60 do table.remove(b.bids, 1) end
        news(b, "received " .. money(amt) .. " from the Government" .. (memo ~= "" and " (" .. memo .. ")" or "") .. ".", 2)
      end
    end
  end
  if #acks > 0 then
    if b._dirty and not save(b) then return end   -- saved first: only then is the Government told "paid"
    for _, id in ipairs(acks) do pcall(wlan.send, from, CONFIG.GOV_PORT, "GOV", "BONUSOK", id, b.n) end
    announce(b)
  end
end

---------------------------------------------------------- LIFE EVENTS
local LIFE = {
  { 3, function(b) local d = math.random(3, 7); b.off = lastPayday(now()) + d; return "was laid off. No salary for " .. d .. " days.", 0 end },
  { 2, function() local a = floor(rnd(4, 40)) * 1000; return "inherited " .. money(a) .. " from a distant aunt.", a, "Inheritance" end },
  { 3, function() local a = floor(rnd(2, 30)) * 100; return "won " .. money(a) .. " on a scratch card.", a, "Scratch card" end },
  { 2, function() local a = floor(rnd(3, 15)) * 100; return "sold old furniture for " .. money(a) .. ".", a, "Garage sale" end },
  { 3, function(b) local a = floor(min(b.cash * rnd(0.05, 0.15), 6000)); return "broke a leg. The hospital wants " .. money(a) .. ".", -a, "Hospital bill" end },
  { 3, function(b) local a = floor(min(b.cash * 0.2, rnd(300, 2500))); return "crashed the car: " .. money(a) .. " for repairs.", -a, "Car repairs" end },
  { 2, function(b) local a = floor(min(b.cash * 0.1, rnd(50, 600))); return "had a wallet with " .. money(a) .. " stolen.", -a, "Stolen wallet" end },
}
local function life(b, t)
  local d = dayNo(t)
  if b.lday == d then return end
  if not b.lday then b.lday = d; return end
  local e = east(t)
  if not b.lh then b.lh = rnd(9, 20) end
  if e.hour + e.min / 60 < b.lh then return end
  b.lday, b.lh, b._dirty = d, nil, true
  if not G.life or G.paused or b.pz or not chance(0.04) then return end          -- about once in 25 days
  local sum = 0
  for _, x in ipairs(LIFE) do sum = sum + x[1] end
  local r = rnd(0, sum)
  for _, x in ipairs(LIFE) do
    r = r - x[1]
    if r <= 0 then
      if b.off and x == LIFE[1] then return end
      local s, a, desc = x[2](b)
      if a ~= 0 then tx(b, a, "LIFE", desc); b.lk = cents(b.lk + a) elseif desc then return end
      news(b, s, a > 0 and 2 or 3)
      return
    end
  end
end

------------------------------------------------------- MANAGING BOTS
-- a bot that left is announced with nothing left for 30 days, so computers that were off hear it too
local function farewell(name, to)
  for i = #G.gone, 1, -1 do if G.gone[i].n == name then table.remove(G.gone, i) end end
  G.gone[#G.gone + 1] = { n = name, t = floor(now()), to = to }
  G._bye = nil
  dirty = true
end
local function sayGone()
  local t = now()
  for i = #G.gone, 1, -1 do
    local g = G.gone[i]
    if realTime(t) and t - g.t > 30 * 86400 or byName[g.n] then table.remove(G.gone, i); dirty = true
    else pcall(wlan.broadcast, CONFIG.BANK_PORT, "BANK", "STAT", serialization.serialize({ n = g.n, s = 0, p = 0, sal = 0, x = 0, b = 1, gone = 1, to = g.to })) end
  end
end
local function remove(b)
  for i, x in ipairs(G.bots) do if x == b then table.remove(G.bots, i) end end
  byName[b.n] = nil
  if b.cas then byRid[b.cas.id] = nil end
  farewell(b.n)
  news(b, "left town with " .. money(worth(b)) .. ".", 3)
  saveShared()                                    -- off the list first, then the file goes
  pcall(filesystem.remove, path(b))
end
function BOT.remove(b)
  if b.cas then b.leave = true; b._dirty = true; return "leaves after the casino visit" end
  remove(b)
end
function BOT.rename(b, name)
  local old = b.n
  byName[old] = nil
  b.n = name
  byName[name] = b
  for i = #G.gone, 1, -1 do if G.gone[i].n == name then table.remove(G.gone, i) end end
  farewell(old, name)
  save(b); saveShared()
  sayGone(); announce(b); sync(b)
  news(b, "is the new name of " .. old .. ".", 1)
end
function BOT.create(name, k, cash)
  local b = make(name, k, cash)
  add(b); save(b)
  for i = #G.gone, 1, -1 do if G.gone[i].n == name then table.remove(G.gone, i) end end
  news(b, "moved to town with " .. money(b.cash) .. ".", 1)
  saveShared()
  announce(b); sync(b)
  return b
end
-- players announce themselves on BANK_PORT: their names are off limits for bots
function BOT.heard(from, a)
  local ok, t = pcall(serialization.unserialize, a)
  if not ok or type(t) ~= "table" or type(t.n) ~= "string" or t.b then return end
  local n = t.n:sub(1, 24)
  if not G.people[n] then
    G.people[n] = true
    dirty = true
    for _, b in ipairs(G.bots) do
      if b.n:lower() == n:lower() then BOT.rename(b, freeName()); break end    -- a new player has a bot's name
    end
  end
end

-- what a bot is doing right now
local function status(b, t)
  if b.leave then return "Packing to leave", 0x696969 end
  if b.cas then return "At the casino", 0x6649BF end
  if b.pz or G.paused then return "Paused", 0x969696 end
  if broke(b) then return "Broke", 0xCC2440 end
  if b.off then return "Laid off", 0xCC9240 end
  if not realTime(t) then return "Waiting for the clock", 0x969696 end
  local e = east(t)
  if e.hour >= 23 or e.hour < 7 then return "Asleep", 0x787878 end
  if (b.sulk or 0) > t then return "Hiding from the market", 0xCC9240 end
  if MK.open() and (b.k == "trader" or b.k == "panic") then return "Watching the market", 0x336DBF end
  if b.k == "retiree" then return e.hour < 12 and "Feeding the ducks" or "On the porch", 0x339240 end
  if e.wday ~= "Sat" and e.wday ~= "Sun" and e.hour >= 9 and e.hour < 17 then return "At work", 0x339240 end
  return "At home", 0x339240
end

-------------------------------------------------------- THE WORLD CLOCK
local turn = 0
local function world()                            -- once a second
  local up, t = computer.uptime(), now()
  local n = #G.bots
  if G._bye == nil or up - G._bye > 240 then G._bye = up; sayGone() end
  if n == 0 or not realTime(t) then return end
  local open = MK.open()
  -- money matters: a few bots per second, everyone at least every 20 s
  for _ = 1, min(n, max(1, ceil(n / 20))) do
    turn = turn % n + 1
    local b = G.bots[turn]
    salary(b, t)
    taxCollect(b, t)
    life(b, t)
    record(b, t)
    if open then TR.tick(b, t) end
  end
  -- messages, spread out so they never come in one burst
  local stats, syncs = 0, 0
  for i, b in ipairs(G.bots) do
    b._stat = b._stat or up - CONFIG.STAT_EVERY + i * 0.4
    b._sync = b._sync or up - CONFIG.SYNC_EVERY + i * 0.4
    if stats < 1 + n / 15 and up - b._stat >= CONFIG.STAT_EVERY then announce(b); stats = stats + 1 end
    if syncs < 1 + n / 20 and up - b._sync >= CONFIG.SYNC_EVERY then sync(b); syncs = syncs + 1 end
    taxSend(b)
    CZ.tick(b, t)
  end
  for i = n, 1, -1 do
    local b = G.bots[i]
    if b.leave and not b.cas then remove(b)
    elseif b._dirty and up - (b._saved or -99) >= 10 then b._saved = up; save(b) end
  end
  if dirty and up - (G._saved or -99) >= 30 then G._saved = up; saveShared() end
end

------------------------------------------------------------- DRAWING
local W, H = 160, 50
local C = {
  green = 0x006D40, green2 = 0x339240, mint = 0x33B640, pale = 0xCCDBBF, page = 0xD2D2D2, bar = 0xF0F0F0,
  white = 0xFFFFFF, ink = 0x1E1E1E, head = 0x3C3C3C, dim = 0x696969, line = 0xD2D2D2, red = 0xCC2440,
  gold = 0xCC9240, blue = 0x336DBF, violet = 0x6649BF, teal = 0x3392BF, soft = 0xE1E1E1, face = 0xE1E1E1,
}
local FEEDCOL = { C.dim, C.green2, C.red, C.violet }
local curFG, curBG
local function fg(c) if c ~= curFG then gpu.setForeground(c); curFG = c end end
local function bg(c) if c ~= curBG then gpu.setBackground(c); curBG = c end end
local function text(x, y, s, f, b)
  if b then bg(b) end
  if f then fg(f) end
  gpu.set(x, y, s)
end
local function fill(x, y, w, h, c) if w > 0 and h > 0 then bg(c); gpu.fill(x, y, w, h, " ") end end
local function fit(s, w, align)
  s = tostring(s)
  local len = unicode.len(s)
  if len > w then return unicode.sub(s, 1, w) end
  if align == "right" then return (" "):rep(w - len) .. s end
  if align == "center" then local l = floor((w - len) / 2); return (" "):rep(l) .. s .. (" "):rep(w - len - l) end
  return s .. (" "):rep(w - len)
end
local function textW(x, y, w, s, f, b, align) if w > 0 then text(x, y, fit(s, w, align), f, b) end end
local function lerp(c1, c2, f)
  local function ch(c, sh) return floor(c / sh) % 256 end
  local function m(sh) return floor(ch(c1, sh) + (ch(c2, sh) - ch(c1, sh)) * f) end
  return m(65536) * 65536 + m(256) * 256 + m(1)
end

local HALF = unicode.char(0x2580)
local CV = { w = 0, h = 0, g = {} }               -- one canvas, reused: two pixels per character
local function canvas(w, h, c) for i = 1, w * h do CV.g[i] = c end CV.w, CV.h = w, h; return CV end
local function cset(x, y, c) if x >= 1 and x <= CV.w and y >= 1 and y <= CV.h then CV.g[(y - 1) * CV.w + x] = c end end
local function cline(x0, y0, x1, y1, c)
  local dx, dy = abs(x1 - x0), -abs(y1 - y0)
  local sx, sy, err = x0 < x1 and 1 or -1, y0 < y1 and 1 or -1, dx + dy
  while true do
    cset(x0, y0, c)
    if x0 == x1 and y0 == y1 then return end
    local e2 = 2 * err
    if e2 >= dy then err = err + dy; x0 = x0 + sx end
    if e2 <= dx then err = err + dx; y0 = y0 + sy end
  end
end
local function crender(sx, sy)
  local g, w = CV.g, CV.w
  for r = 1, ceil(CV.h / 2) do
    local ti = (r * 2 - 2) * w
    local bi = r * 2 <= CV.h and (r * 2 - 1) * w or ti
    local x = 1
    while x <= w do
      local t, b, x2 = g[ti + x], g[bi + x], x + 1
      while x2 <= w and g[ti + x2] == t and g[bi + x2] == b do x2 = x2 + 1 end
      if t == b then bg(t); gpu.set(sx + x - 1, sy + r - 1, (" "):rep(x2 - x))
      else bg(b); fg(t); gpu.set(sx + x - 1, sy + r - 1, HALF:rep(x2 - x)) end
      x = x2
    end
  end
end

local FONT = {                                    -- 5x7 digits
  ["0"] = "01110100011001110101110011000101110", ["1"] = "00100011000010000100001000010001110",
  ["2"] = "01110100010000100010001000100011111", ["3"] = "11110000010000101110000010000111110",
  ["4"] = "00010001100101010010111110001000010", ["5"] = "11111100001111000001000011000101110",
  ["6"] = "00110010001000011110100011000101110", ["7"] = "11111000010001000100010000100001000",
  ["8"] = "01110100011000101110100011000101110", ["9"] = "01110100011000101111000010001001100",
  ["$"] = "00100011111010001110001011111000100", [","] = "00000000001110", ["."] = "00000000001111",
}
local function bigMoney(x, y, w, n, col)
  local s = money(n)
  local function wide(z) local l = -1; for i = 1, #z do l = l + (FONT[z:sub(i, i)] and #FONT[z:sub(i, i)] / 7 or 3) + 1 end return l end
  if wide(s) > w then s = s:gsub("%.%d%d$", "") end
  canvas(w, 8, C.white)
  local cx = 1
  for i = 1, #s do
    local g = FONT[s:sub(i, i)]
    local gw = g and floor(#g / 7) or 3
    if g then for r = 0, 6 do for c = 1, gw do if g:byte(r * gw + c) == 49 then cset(cx + c - 1, r + 1, col) end end end end
    cx = cx + gw + 1
  end
  crender(x, y)
end

-- a line graph of a list of numbers, w characters wide and rows high
local function graph(x, y, w, rows, v, col, area)
  local ph, n = rows * 2, #v
  canvas(w, ph, C.white)
  if n >= 1 then
    local lo, hi = math.huge, -math.huge
    for i = 1, n do lo, hi = min(lo, v[i]), max(hi, v[i]) end
    local span = max(hi - lo, abs(hi) * 0.02, 1)
    local mid = (hi + lo) / 2
    lo, hi = mid - span * 0.6, mid + span * 0.6
    local lx, ly
    for c = 1, w do
      local f = w > 1 and n > 1 and (c - 1) / (w - 1) * (n - 1) + 1 or 1
      local i = min(n, floor(f))
      local val = i < n and v[i] + (v[i + 1] - v[i]) * (f - i) or v[n]
      local yy = max(1, min(ph, ph - floor((val - lo) / (hi - lo) * (ph - 1) + 0.5)))
      for y2 = yy + 1, ph do cset(c, y2, area) end
      if lx then cline(lx, ly, c, yy, col) else cset(c, yy, col) end
      lx, ly = c, yy
    end
  end
  crender(x, y)
end

-- a 16 x 16 pixel portrait, always the same for the same bot
local function portrait(b, x, y)
  local P = PERS[b.k]
  local s = 7
  for i = 1, #b.id do s = (s * 31 + b.id:byte(i)) % 100003 end
  local function roll(n) s = (s * 73 + 41) % 100003; return s % n + 1 end
  local back = lerp(P.col, 0xFFFFFF, 0.55)
  local skin = ({ 0xFFDBBF, 0xFFB680, 0xCC9240, 0x996D40, 0xFFDB80 })[roll(5)]
  local hair = b.k == "retiree" and 0xE1E1E1 or ({ 0x332400, 0x000000, 0x996D00, 0xCC6D00, 0xFFDB40, 0x660000 })[roll(6)]
  local style, mouth = roll(4), roll(2)
  canvas(16, 16, back)
  local function box(x1, y1, x2, y2, c) for yy = y1, y2 do for xx = x1, x2 do cset(xx, yy, c) end end end
  box(3, 14, 14, 16, P.col); box(5, 13, 12, 13, P.col); box(7, 12, 10, 14, lerp(skin, 0x000000, 0.12))
  box(5, 4, 12, 11, skin); box(4, 6, 13, 9, skin); box(6, 12, 11, 12, skin)
  box(5, 2, 12, 4, hair); box(6, 1, 11, 1, hair)
  if style == 1 then box(4, 3, 4, 10, hair); box(13, 3, 13, 10, hair)
  elseif style == 2 then box(4, 3, 4, 6, hair); box(5, 5, 7, 5, hair)
  elseif style == 3 then box(4, 3, 4, 5, hair); box(13, 3, 13, 5, hair); box(10, 5, 12, 5, hair)
  else box(4, 2, 13, 4, hair); box(3, 3, 3, 12, hair); box(14, 3, 14, 12, hair) end
  if b.k == "gambler" then box(5, 7, 7, 8, 0x000000); box(10, 7, 12, 8, 0x000000); box(8, 7, 9, 7, 0x000000)
  else
    cset(6, 7, 0x1E1E1E); cset(11, 7, 0x1E1E1E)
    if b.k == "retiree" or b.k == "index" then for _, q in ipairs({ 5, 7, 10, 12 }) do cset(q, 7, 0x787878) end cset(8, 7, 0x787878); cset(9, 7, 0x787878) end
  end
  local lip = 0xCC4940
  if broke(b) or b.off or (b.sulk or 0) > now() then box(7, 10, 10, 10, lip); cset(6, 11, lip); cset(11, 11, lip)
  elseif mouth == 1 then box(7, 11, 10, 11, lip); cset(6, 10, lip); cset(11, 10, lip)
  else box(7, 10, 10, 10, lip) end
  crender(x, y)
end

local regs = {}
local function region(x, y, w, h, fn) regs[#regs + 1] = { x, y, w, h, fn } end
local function hitAt(l, x, y)
  for i = #l, 1, -1 do local r = l[i]; if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then r[5](x, y); return true end end
end
local function card(x, y, w, h, title, right)
  fill(x, y, w, h, C.white)
  text(x + 2, y, title, C.head, C.white)
  if right then textW(x + unicode.len(title) + 4, y, w - unicode.len(title) - 6, right, C.dim, C.white, "right") end
  text(x + 2, y + 1, ("─"):rep(w - 4), C.line, C.white)
  if y + h <= H - 1 then text(x, y + h, ("▀"):rep(w), 0xB4B4B4, C.page) end
end
-- one row of a table: { {width, text, color, align}, ... }
local function cells(x, y, list, b)
  for _, c in ipairs(list) do textW(x, y, c[1], c[2] or "", c[3] or C.ink, b or C.white, c[4]); x = x + c[1] end
end
local function pill(x, y, s, fn, col, front)
  text(x, y, s, front or C.white, col or C.blue)
  region(x, y, unicode.len(s), 1, fn)
  return x + unicode.len(s) + 1
end
-- a choice of a few: the current one is blue
local function choice(x, y, opts, cur, fn)
  for _, o in ipairs(opts) do
    local on = o[1] == cur
    local s = "  " .. o[2] .. "  "
    text(x, y, s, on and C.white or C.ink, on and C.blue or C.soft)
    region(x, y, #s, 1, function() fn(o[1]) end)
    x = x + #s + 1
  end
end
local function stack(x, y, w, parts)
  local sum, used = 0, 0
  for _, p in ipairs(parts) do sum = sum + max(0, p[1]) end
  fill(x, y, w, 1, C.line)
  if sum <= 0 then return end
  for i, p in ipairs(parts) do
    local cw = i == #parts and w - used or floor(max(0, p[1]) / sum * w + 0.5)
    fill(x + used, y, min(cw, w - used), 1, p[2])
    used = used + cw
  end
end
local function wrap(s, w)
  local out, line = {}, ""
  for word in s:gmatch("%S+") do
    if line ~= "" and unicode.len(line) + 1 + unicode.len(word) > w then out[#out + 1] = line; line = word
    else line = line == "" and word or line .. " " .. word end
  end
  out[#out + 1] = line
  return out
end

--------------------------------------------------------------- DIALOGS
-- D = { title, lines, rows = { { label, text = "..." } or { label, opts = {}, i = 1 } }, buttons = { { label, fn } } }
-- a button's function returns a message to stay open, nothing to close
local draw                                        -- forward
local UI = { page = "bots", sel = nil, scroll = 0, tscroll = 0, range = 168, msg = nil, D = nil, at = 0, stale = true }
local running = true
local function ask(d) UI.D = d; d.focus = nil; for i, r in ipairs(d.rows or {}) do if r.text and not d.focus then d.focus = i end end draw() end
local function close() UI.D = nil; draw() end
local function press(b)
  local d = UI.D
  local why = b[2] and b[2](d)
  if why then d.err = why; draw() elseif UI.D == d then close() end
end
local function drawDialog()
  local d = UI.D
  local w = 64
  for _, l in ipairs(d.lines or {}) do w = max(w, unicode.len(l) + 6) end
  local nr = d.rows and #d.rows * 2 or 0
  local h = 9 + #(d.lines or {}) + nr
  local x, y = floor((W - w) / 2) + 1, floor((H - h) / 2)
  regs = {}
  fill(x + 1, y + h, w, 1, 0x969696); fill(x + w, y + 1, 1, h - 1, 0x969696)
  fill(x, y, w, h, C.face)
  textW(x, y + 1, w, d.title, C.ink, C.face, "center")
  text(x, y + 2, HALF:rep(w), 0xC3C3C3, C.face)
  local yy = y + 4
  for _, l in ipairs(d.lines or {}) do text(x + 3, yy, l, C.ink, C.face); yy = yy + 1 end
  for i, r in ipairs(d.rows or {}) do
    if i == 1 and #(d.lines or {}) > 0 then yy = yy + 1 end
    textW(x + 3, yy, 18, r[1], C.head, C.face)
    if r.text then
      local on = d.focus == i
      textW(x + 21, yy, 26, " " .. r.text .. (on and "_" or ""), (r.text == "" and not on) and C.dim or C.ink, on and 0xFFFFBF or C.white)
      if r.text == "" and r.hint then textW(x + 23, yy, 24, r.hint, C.dim, on and 0xFFFFBF or C.white) end
      region(x + 21, yy, 26, 1, function() d.focus = i; draw() end)
    else
      local function turnBy(n) r.i = (r.i - 1 + n) % #r.opts + 1; d.err = nil; draw() end
      text(x + 21, yy, " ◄ ", C.white, C.blue)
      textW(x + 24, yy, 24, r.opts[r.i][2], C.ink, C.white, "center")
      text(x + 48, yy, " ► ", C.white, C.blue)
      region(x + 21, yy, 3, 1, function() turnBy(-1) end)
      region(x + 24, yy, 27, 1, function() turnBy(1) end)
    end
    yy = yy + 2
  end
  textW(x + 3, y + h - 4, w - 6, d.err or "", C.red, C.face)
  local bx = x + w - 2
  for i = #d.buttons, 1, -1 do
    local b = d.buttons[i]
    local bw = max(12, unicode.len(b[1]) + 4)
    bx = bx - bw - 1
    local main = i == #d.buttons
    local col = main and (b.col or C.blue) or C.white
    text(bx, y + h - 3, " " .. ("▄"):rep(bw - 2) .. " ", col, C.face)
    text(bx, y + h - 2, "▐" .. ("█"):rep(bw - 2) .. "▌", col, C.face)
    textW(bx + 1, y + h - 2, bw - 2, b[1], main and C.white or C.ink, col, "center")
    text(bx, y + h - 1, " " .. ("▀"):rep(bw - 2) .. " ", col, C.face)
    region(bx, y + h - 3, bw, 3, function() press(b) end)
  end
end

local function parseMoney(s)
  s = tostring(s or ""):lower():gsub("[%$,%s]", "")
  local mult = ({ k = 1e3, m = 1e6 })[s:sub(-1)]
  if mult then s = s:sub(1, -2) end
  local v = tonumber(s)
  return v and v == v and v >= 0 and v <= 1e9 and cents(v * (mult or 1)) or nil
end
local function kinds(any)
  local l = any and { { false, "Surprise me" } } or {}
  for _, k in ipairs(PKEYS) do l[#l + 1] = { k, PERS[k].name } end
  return l
end
local function askAdd()
  ask({ title = "Add Bots", rows = {
      { "Name", text = "", hint = "empty = random name" }, { "Personality", opts = kinds(true), i = 1 },
      { "Starting money", text = "", hint = "empty = what fits them" },
      { "How many", opts = { { 1, "1 bot" }, { 2, "2 bots" }, { 5, "5 bots" }, { 10, "10 bots" }, { 25, "25 bots" } }, i = 1 } },
    lines = { "New bots bring their starting money into the economy." },
    buttons = { { "Cancel" }, { "Add", function(d)
      local name, k, n = goodName(d.rows[1].text), d.rows[2].opts[d.rows[2].i][1], d.rows[4].opts[d.rows[4].i][1]
      local cash
      if d.rows[3].text ~= "" then
        cash = parseMoney(d.rows[3].text)
        if not cash then return "Type an amount like 50000, 50k or 1.5m." end
      end
      if #G.bots + n > CONFIG.MAX_BOTS then return "That would be more than " .. CONFIG.MAX_BOTS .. " bots." end
      if n > 1 and name ~= "" then return "A name only works for 1 bot. Leave it empty for random names." end
      if name ~= "" and nameTaken(name) then return nameTaken(name) end
      local b
      for _ = 1, n do b = BOT.create(name ~= "" and name or freeName(), k or pick(PKEYS), cash) end
      UI.msg = n == 1 and (b.n .. " (" .. PERS[b.k].name .. ") moved to town.") or n .. " bots moved to town."
    end } } })
end
local function askRename(b)
  ask({ title = "Rename " .. b.n, lines = { "Their account, salary and taxes move along to the new name." }, rows = { { "New name", text = b.n } },
    buttons = { { "Cancel" }, { "Rename", function(d)
      local n = goodName(d.rows[1].text)
      if n == "" then return "Type a name." end
      if n == b.n then return end
      local why = nameTaken(n, b)
      if why then return why end
      UI.msg = b.n .. " is now called " .. n .. "."
      BOT.rename(b, n)
    end } } })
end
local function askKind(b)
  local l, i = kinds(), 1
  for j, o in ipairs(l) do if o[1] == b.k then i = j end end
  ask({ title = "Change " .. b.n .. "'s Personality", lines = { "Their money and shares stay as they are." }, rows = { { "Personality", opts = l, i = i } },
    buttons = { { "Cancel" }, { "Change", function(d)
      local k = l[d.rows[1].i][1]
      if k == b.k then return end
      b.k, b.cday, b.pk, b.sulk = k, nil, nil, nil
      save(b)
      news(b, "had a change of heart: now a " .. PERS[k].name .. ".", 1)
    end } } })
end
local function askRemove(b)
  ask({ title = "Remove " .. b.n, lines = { b.n .. " leaves town and takes " .. money(worth(b) + onTable(b)) .. " out of the economy.",
      "The account and its history are deleted. This can't be undone.", b.cas and "They are at the casino now and leave after this visit." or "" },
    buttons = { { "Cancel" }, { "Remove", function()
      local n = b.n
      UI.msg = n .. " " .. (BOT.remove(b) or "left town") .. "."
      if not b.leave then UI.sel, UI.page = nil, "bots" end
    end, col = C.red } } })
end
local function askQuit()
  ask({ title = "Shut Down", lines = { "Close Lymanos Bots? Nothing is lost: missed paydays and taxes", "are caught up on after the restart. Missed trades are skipped." },
    buttons = { { "Cancel" }, { "Shut down", function() running = false end } } })
end

----------------------------------------------------------------- PAGES
local function header(t)
  fill(1, 1, W, 1, C.bar)
  text(2, 1, "●", 0xFF4940, C.bar); region(1, 1, 3, 1, askQuit)
  text(5, 1, "Lymanos Bots", C.ink, C.bar)
  local x = 58
  for i, p in ipairs({ { "bots", "Citizens" }, { "bot", "Bot" }, { "eco", "Economy" } }) do
    local s = "   " .. p[2] .. "   "
    local on = UI.page == p[1]
    text(x, 1, s, on and C.white or C.ink, on and C.blue or C.soft)
    region(x, 1, #s, 1, function() UI.page = p[1]; draw() end)
    x = x + #s + 1
  end
  local e = realTime(t) and east(t)
  textW(W - 40, 1, 40, e and (e.wday .. " " .. dayStamp(t) .. "  " .. clock(t) .. " ET ") or "waiting for the clock ", C.dim, C.bar, "right")
end
local function footer()
  fill(1, H, W, 1, C.face)
  textW(2, H, 90, UI.msg or (G.paused and "Everyone is paused: no trades and no casino. Salaries and taxes go on." or ({ bots = "Click a bot to see everything about it.", bot = "Left and right arrow keys: the other bots." })[UI.page] or "Everything here is saved by itself."), UI.msg and C.blue or C.dim, C.face)
  local x = W - 66
  for _, l in ipairs({ { "Government", GV.online() }, { "Casino", CZ.online() }, { "Prices", inet ~= nil and not MK.err }, { "Market " .. (MK.open() and "open" or "closed"), MK.open() } }) do
    text(x, H, "●", l[2] and C.mint or 0xA5A5A5, C.face); text(x + 2, H, l[1], C.dim, C.face)
    x = x + 5 + #l[1]
  end
end
local function sums()
  local s = { cash = 0, inv = 0, tab = 0, start = 0, tax = 0, sal = 0, cas = 0, tr = 0, div = 0, pay = 0 }
  for _, b in ipairs(G.bots) do
    local v = invested(b)
    s.cash, s.inv, s.tab, s.start = s.cash + b.cash, s.inv + v, s.tab + onTable(b), s.start + (b.dstart or worth(b))
    for _, k in ipairs(TK) do s.tax = s.tax + (b.tax.paid[k] or 0) end
    s.sal, s.cas, s.tr, s.div, s.pay = s.sal + b.sals, s.cas + b.cn, s.tr + b.tn, s.div + b.div, s.pay + (b.off and 0 or b.sal or 0)
  end
  s.all = s.cash + s.inv + s.tab
  return s
end
local function delta(v) return v > 0.5 and C.green2 or (v < -0.5 and C.red or C.dim) end
local function tail(h, n) local o = {}; for i = max(1, #h - n + 1), #h do o[#o + 1] = h[i] end return o end

local ROWS = 10
local function pageBots(t)
  local s = sums()
  -- the top cards
  card(2, 3, 66, 7, "NET WORTH OF ALL BOTS", #G.bots .. (#G.bots == 1 and " bot" or " bots"))
  bigMoney(4, 5, 60, s.all, C.green)
  local d = s.all - s.start
  textW(4, 9, 60, "Today " .. signed(d) .. (s.start > 0 and string.format("  (%+.2f%%)", d / s.start * 100) or ""), delta(d), C.white)
  card(69, 3, 44, 7, "WHERE THEIR MONEY IS")
  local parts = { { s.cash, C.green2, "Savings" }, { s.inv, C.blue, "Stocks" }, { s.tab, C.violet, "On the casino tables" } }
  stack(71, 5, 40, parts)
  for i, p in ipairs(parts) do cells(71, 5 + i, { { 2, "■", p[2] }, { 24, p[3] }, { 14, money(p[1]), C.ink, "right" } }) end
  card(114, 3, 46, 7, "STOCK MARKET", MK.open() and "open" or "closed")
  local l = {}
  for _, sym in ipairs(CONFIG.TICKERS) do if G.q[sym] and G.q[sym].price then l[#l + 1] = sym end end
  for i = 1, 8 do
    local sym = l[i]
    if sym then
      local c = change(sym)
      cells(116 + (i - 1) % 2 * 22, 5 + floor((i - 1) / 2), { { 5, sym }, { 8, string.format("%.2f", G.q[sym].price), C.dim, "right" }, { 7, string.format("%+.1f%%", c), delta(c * 100), "right" } })
    end
  end
  if #l == 0 then textW(116, 6, 42, inet and (MK.err or "Waiting for prices...") or "No Internet Card: the bots don't trade.", C.dim, C.white) end
  -- everyone
  local n = #G.bots
  UI.scroll = max(0, min(UI.scroll, n - ROWS))
  card(2, 11, 111, 38, "CITIZENS", n > ROWS and string.format("%d-%d of %d  ·  scroll for more", UI.scroll + 1, min(n, UI.scroll + ROWS), n) or "")
  cells(4, 13, { { 7 }, { 18, "NAME", C.dim }, { 23, "DOING", C.dim }, { 12, "SAVINGS", C.dim, "right" }, { 12, "STOCKS", C.dim, "right" }, { 13, "NET WORTH", C.dim, "right" }, { 11, "TODAY", C.dim, "right" }, { 2 }, { 9, "7 DAYS", C.dim } })
  for i = 1, ROWS do
    local b = G.bots[i + UI.scroll]
    local y = 14 + (i - 1) * 3 + 1
    if b then
      local P = PERS[b.k]
      local st, sc = status(b, t)
      local w = worth(b) + onTable(b)
      local td = w - (b.dstart or w)
      text(4, y, "▐███▌", P.col, C.white); text(6, y, b.n:sub(1, 1):upper(), C.white, P.col)
      cells(11, y, { { 18, b.n, C.ink }, { 23, st, sc }, { 12, short(b.cash), C.ink, "right" }, { 12, short(invested(b)), C.ink, "right" },
        { 13, short(w), C.ink, "right" }, { 11, signed(td, short), delta(td), "right" } })
      cells(11, y + 1, { { 41, P.name, P.col } })
      local h = tail(b.hist, 168)
      h[#h + 1] = w
      graph(102, y, 9, 2, h, h[1] <= w and C.green2 or C.red, h[1] <= w and C.pale or 0xFFDBBF)
      if i < ROWS and G.bots[i + UI.scroll + 1] then text(4, y + 2, ("─"):rep(107), 0xE1E1E1, C.white) end
      region(2, y, 111, 2, function() UI.sel, UI.page, UI.tscroll = b.id, "bot", 0; draw() end)
    end
  end
  if n == 0 then textW(4, 20, 107, "Nobody lives here yet. Add the first bot below.", C.dim, C.white, "center") end
  local x = pill(4, 47, "  + Add bots  ", askAdd)
  pill(x, 47, G.paused and "  Resume everyone  " or "  Pause everyone  ", function() G.paused = not G.paused; dirty = true; UI.msg = nil; draw() end, G.paused and C.gold or 0x787878)
  textW(50, 47, 61, "Salaries and bonuses are set on the Government server.", C.dim, C.white, "right")
  -- the news
  card(114, 11, 46, 38, "LATEST NEWS")
  local today = realTime(t) and dayNo(t)
  local y = 13
  for _, f in ipairs(G.feed) do
    local lines = wrap((f.n ~= "" and f.n .. " " or "") .. f.x, 33)
    if y + #lines - 1 > 47 then break end
    textW(116, y, 8, realTime(t) and realTime(f.t) and dayNo(f.t) ~= today and dayStamp(f.t) or clock(f.t), C.dim, C.white, "right")
    for j, ln in ipairs(lines) do
      text(125, y, ln, FEEDCOL[f.c] or C.dim, C.white)
      if j == 1 and f.n ~= "" then text(125, y, f.n, C.ink, C.white) end
      y = y + 1
    end
  end
end

local TXCOL = { SALARY = C.mint, BONUS = 0xE0A100, CASINO = C.violet, STOCK = C.blue, OPEN = C.green, DIVIDEND = C.green2, TAX = C.red, LIFE = C.gold }
local function selected()
  for i, b in ipairs(G.bots) do if b.id == UI.sel then return b, i end end
  local b = G.bots[1]
  UI.sel = b and b.id
  return b, 1
end
local function pageBot(t)
  local b, at = selected()
  if not b then card(2, 3, 158, 8, "BOT"); textW(4, 6, 150, "There are no bots yet.", C.dim, C.white); return end
  local P = PERS[b.k]
  -- who
  card(2, 3, 52, 21, "WHO", at .. " of " .. #G.bots)
  portrait(b, 4, 5)
  local function go(n) UI.sel, UI.tscroll = G.bots[(at - 1 + n) % #G.bots + 1].id, 0; draw() end
  text(22, 5, b.n, C.ink, C.white)
  text(22, 6, P.name, P.col, C.white)
  local st, sc = status(b, t)
  text(22, 7, "● ", sc, C.white); text(24, 7, st, C.ink, C.white)
  for i, ln in ipairs(wrap(P.about, 30)) do if i <= 3 then text(22, 8 + i, ln, C.dim, C.white) end end
  pill(22, 13, " ◄ ", function() go(-1) end); pill(26, 13, " ► ", function() go(1) end)
  local rows = { { "In town since", dayStamp(b.born) .. "  with " .. short(b.start) }, { "Salary", b.sal and money(b.sal) .. " a year" .. (b.off and "  (laid off)" or "") or "waiting for the Government" },
    { "Bravery", b.risk < 0.85 and "careful" or (b.risk > 1.15 and "reckless" or "average") } }
  for i, r in ipairs(rows) do cells(4, 14 + i, { { 16, r[1], C.dim }, { 32, r[2], C.ink, "right" } }) end
  local x = pill(4, 20, " Rename ", function() askRename(b) end)
  x = pill(x, 20, " Personality ", function() askKind(b) end)
  x = pill(x, 20, b.pz and " Resume " or " Pause ", function() b.pz = not b.pz or nil; save(b); draw() end, b.pz and C.gold or 0x787878)
  pill(x, 20, " Remove ", function() askRemove(b) end, C.red)
  textW(4, 22, 48, "A paused bot still gets paid and pays taxes.", C.dim, C.white)
  -- net worth
  local w = worth(b) + onTable(b)
  card(55, 3, 105, 21, "NET WORTH")
  bigMoney(57, 5, 62, w, C.green)
  local h = tail(b.hist, UI.range)
  h[#h + 1] = w
  local d, d0 = w - h[1], w - (b.dstart or w)
  textW(122, 5, 36, "Today " .. signed(d0), delta(d0), C.white, "right")
  textW(122, 6, 36, ({ [24] = "24 hours ", [168] = "7 days ", [720] = "30 days " })[UI.range] .. signed(d), delta(d), C.white, "right")
  choice(133, 8, { { 24, "24h" }, { 168, "7d" }, { 720, "30d" } }, UI.range, function(v) UI.range = v; draw() end)
  graph(57, 10, 101, 12, h, d >= 0 and C.green2 or C.red, d >= 0 and C.pale or 0xFFDBBF)
  cells(57, 22, { { 50, #h > 2 and dayStamp((b.ht or 0) * 3600 - (#h - 2) * 3600) or "", C.dim }, { 51, "now", C.dim, "right" } })
  -- what they own
  local list = {}
  for s, hd in pairs(b.st) do list[#list + 1] = { s, hd, hd.sh * priceOf(s, hd) } end
  table.sort(list, function(p, q) return p[3] > q[3] end)
  card(2, 25, 52, 13, "WHAT THEY OWN", money(b.cash + invested(b)))
  cells(4, 27, { { 14, "", C.dim }, { 8, "SHARES", C.dim, "right" }, { 13, "VALUE", C.dim, "right" }, { 13, "PROFIT", C.dim, "right" } })
  cells(4, 28, { { 2, "■", C.green2 }, { 20, "Savings" }, { 13, money(b.cash), C.ink, "right" }, { 13 } })
  for i = 1, 8 do
    local e = list[i]
    if e then
      local pl = e[3] - e[2].avg * e[2].sh
      cells(4, 28 + i, { { 2, "■", C.blue }, { 12, e[1] }, { 8, commas(e[2].sh), C.dim, "right" }, { 13, money(e[3]), C.ink, "right" }, { 13, signed(pl), delta(pl), "right" } })
    end
  end
  if #list == 0 then textW(4, 30, 48, "No stocks right now.", C.dim, C.white) end
  card(2, 39, 52, 10, "SO FAR")
  local T = b.tax
  local tp, rate = 0, {}
  for _, k in ipairs(TK) do tp = tp + (T.paid[k] or 0); rate[#rate + 1] = string.format("%g%%", T.r[k] or 0) end
  for i, r in ipairs({ { "Salary received", money(b.sals) }, { "Profit from selling stocks", signed(b.tn), b.tn }, { "Dividends", money(b.div) },
      { "Casino, " .. b.cv .. (b.cv == 1 and " visit" or " visits"), signed(b.cn), b.cn }, { "Taxes paid", money(tp) },
      { "Bonuses, welfare and luck", signed(b.lk), b.lk },
      { "Tax on pay / stocks / casino", T.on and table.concat(rate, " / ") or "taxes are off" } }) do
    cells(4, 40 + i, { { 28, r[1], C.dim }, { 20, r[2], r[3] and delta(r[3]) or C.ink, "right" } })
  end
  local owe = 0
  for _, k in ipairs(TK) do owe = owe + (T.owe[k] or 0) end
  if owe > 0 then textW(4, 48, 48, "Still owes " .. money(owe) .. " in taxes.", C.red, C.white) end
  -- the account
  local R = 20
  UI.tscroll = max(0, min(UI.tscroll, #b.tx - R))
  card(55, 25, 105, 24, "BANK ACCOUNT", #b.tx > R and string.format("%d-%d of %d  ·  scroll for more", UI.tscroll + 1, UI.tscroll + R, #b.tx) or "newest first")
  cells(57, 27, { { 18, "WHEN", C.dim }, { 53, "WHAT", C.dim }, { 15, "AMOUNT", C.dim, "right" }, { 15, "BALANCE", C.dim, "right" } })
  for i = 1, R do
    local r = b.tx[i + UI.tscroll]
    if r then
      cells(57, 27 + i, { { 18, dayStamp(r[1]) .. "  " .. clock(r[1]), C.dim }, { 2, "●", TXCOL[r[2]] or C.dim }, { 51, r[5] },
        { 15, signed(r[3]), r[3] > 0 and C.green2 or C.ink, "right" }, { 15, money(r[4]), C.dim, "right" } })
    end
  end
end

local function pageEco(t)
  local s = sums()
  card(2, 3, 78, 21, "CONTROLS", "changes work right away")
  local function set(k) return function(v) G[k] = v; dirty = true; draw() end end
  local onoff = { { true, "On" }, { false, "Off" } }
  local ctl = {
    { "Mood", { { -1, "Recession" }, { 0, "Normal" }, { 1, "Boom" } }, "mood", ({ [-1] = "They sell, save and stay home more.", [0] = "Business as usual.", [1] = "They buy more and go out more." })[G.mood] },
    { "How busy", { { 0.5, "Quiet" }, { 1, "Normal" }, { 2, "Busy" } }, "pace", "How often they trade and go to the casino." },
    { "Casino", onoff, "casino", "They play against the real house wallet, at its odds." },
    { "Life events", onoff, "life", "Inheritance, layoff, hospital bill: about one a month each." },
  }
  for i, c in ipairs(ctl) do
    local y = 3 + i * 4 - 2
    textW(4, y + 1, 14, c[1], C.ink, C.white)
    choice(18, y + 1, c[2], G[c[3]], set(c[3]))
    textW(18, y + 2, 60, c[4], C.dim, C.white)
  end
  textW(4, 22, 74, "The mood changes the bots, not the real stock prices.", C.dim, C.white)
  card(81, 3, 79, 21, "THE BOTS IN NUMBERS", "since they moved in")
  local nums = { { "Net worth", money(s.all) }, { "Salaries per year", money(s.pay) }, { "Salaries received", money(s.sal) }, { "Taxes paid", money(s.tax) },
    { "Dividends", money(s.div) }, { "Profit from selling stocks", signed(s.tr), s.tr }, { "Won or lost at the casino", signed(s.cas), s.cas } }
  for i, r in ipairs(nums) do cells(83, 4 + i * 2, { { 40, r[1], C.dim }, { 35, r[2], r[3] and delta(r[3]) or C.ink, "right" } }) end
  textW(83, 20, 75, "Government account  " .. (GV.acct and money(GV.acct) or "not heard yet") .. "     House wallet  " .. (CZ.wallet and money(CZ.wallet) or "not heard yet"), C.ink, C.white)
  textW(83, 22, 75, "Tax rates, salaries and welfare are set on the Government server.", C.dim, C.white)
  -- rich list
  local l = {}
  for _, b in ipairs(G.bots) do l[#l + 1] = { b, worth(b) + onTable(b) } end
  table.sort(l, function(x, y) return x[2] > y[2] end)
  card(2, 25, 78, 24, "RICH LIST", "of all bots")
  local top = l[1] and l[1][2] or 1
  for i = 1, min(#l, 21) do
    local b, v = l[i][1], l[i][2]
    local y = 26 + i
    cells(4, y, { { 4, i .. ".", C.dim }, { 15, b.n }, { 16, PERS[b.k].name, PERS[b.k].col }, { 13, short(v), C.ink, "right" }, { 2 } })
    fill(54, y, 24, 1, C.soft)
    fill(54, y, max(v > 0 and 1 or 0, floor(24 * v / max(top, 1) + 0.5)), 1, PERS[b.k].col)
  end
  card(81, 25, 79, 24, "PRICES THE BOTS TRADE AT", MK.err or (inet and (MK.open() and "live" or "market closed") or "no Internet Card"))
  cells(83, 27, { { 10, "STOCK", C.dim }, { 13, "PRICE", C.dim, "right" }, { 12, "TODAY", C.dim, "right" }, { 14, "BOTS OWN", C.dim, "right" }, { 16, "WORTH", C.dim, "right" } })
  for i, sym in ipairs(CONFIG.TICKERS) do
    if i > 20 then break end
    local q, own = G.q[sym], 0
    for _, b in ipairs(G.bots) do own = own + (b.st[sym] and b.st[sym].sh or 0) end
    local c = change(sym)
    cells(83, 27 + i, { { 10, sym }, { 13, q and q.price and money(q.price) or "--", C.ink, "right" }, { 12, string.format("%+.2f%%", c), delta(c * 100), "right" },
      { 14, own > 0 and commas(own) or "--", C.dim, "right" }, { 16, own > 0 and q and q.price and money(own * q.price) or "--", C.ink, "right" } })
  end
end

draw = function()
  local t = now()
  regs = {}
  fill(1, 1, W, H, C.page)
  if UI.page == "bots" then pageBots(t) elseif UI.page == "bot" then pageBot(t) else pageEco(t) end
  header(t)
  footer()
  if UI.D then drawDialog() end
  UI.at, UI.stale = computer.uptime(), false
end

---------------------------------------------------------------- INPUT
local function key(ch, code)
  local d = UI.D
  if d then
    local r = d.focus and d.rows[d.focus]
    if code == 28 or code == 156 then press(d.buttons[#d.buttons])
    elseif code == 15 and d.rows then
      local i = d.focus or 0
      for _ = 1, #d.rows do i = i % #d.rows + 1; if d.rows[i].text then d.focus = i; break end end
      draw()
    elseif r and code == 14 then r.text = unicode.sub(r.text, 1, -2); d.err = nil; draw()
    elseif r and ch and ch >= 32 and ch < 127 and #r.text < 14 then r.text = r.text .. string.char(ch); d.err = nil; draw() end
    return
  end
  local c = ch and ch > 0 and ch < 127 and string.char(ch)
  if c == "1" then UI.page = "bots" elseif c == "2" then UI.page = "bot" elseif c == "3" then UI.page = "eco"
  elseif UI.page == "bot" and (code == 203 or code == 205) and #G.bots > 0 then
    local _, at = selected()
    UI.sel, UI.tscroll = G.bots[(at - 1 + (code == 205 and 1 or -1)) % #G.bots + 1].id, 0
  else return end
  draw()
end

----------------------------------------------------------------- MAIN
local oldW, oldH = gpu.getResolution()
local function main()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H then error("Lymanos Bots needs a tier 3 GPU and screen (160x50).", 0) end
  gpu.setResolution(W, H)
  math.randomseed(floor(now() * 10) % 2147483647)
  BOT.start()
  pcall(wlan.broadcast, CONFIG.HOUSE_PORT, "HOUSE", "HELLO")
  draw()
  local lastTick, lastHello = 0, 0
  while running do
    gpu.flush()
    local ev = { event.pull(MK.busy() and 0.1 or 0.5) }
    local name = ev[1]
    if name == "interrupted" then running = false
    elseif name == "modem_message" then
      local port = ev[4]
      if port == CONFIG.GOV_PORT and ev[6] == "GOV" then GV.message(ev[3], ev[7], ev[8], ev[9])
      elseif port == CONFIG.HOUSE_PORT and ev[6] == "HOUSE" then CZ.message(ev[3], ev[7], ev[8], ev[9], ev[10])
      elseif port == CONFIG.BANK_PORT and ev[6] == "BANK" and ev[7] == "STAT" then BOT.heard(ev[3], ev[8]) end
    elseif name == "touch" then
      UI.msg = nil
      hitAt(regs, floor(ev[3]), floor(ev[4]))
    elseif name == "scroll" and not UI.D then
      if UI.page == "bots" then UI.scroll = UI.scroll - ev[5]; draw()
      elseif UI.page == "bot" then UI.tscroll = UI.tscroll - ev[5] * 3; draw() end
    elseif name == "key_down" then key(ev[3], ev[4]) end
    MK.pump()
    local up = computer.uptime()
    if up - lastTick >= 1 then
      lastTick = up
      if not CZ.online() and up - lastHello > 15 then lastHello = up; pcall(wlan.broadcast, CONFIG.HOUSE_PORT, "HOUSE", "HELLO") end
      world()
      if not UI.D and up - UI.at >= 3 then draw() end
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
for _, b in ipairs(G.bots) do if b._dirty then pcall(save, b) end end
pcall(saveShared)
if MK.cur then pcall(MK.cur.h.close) end
gpu.setResolution(oldW, oldH)
rgpu.setBackground(0x000000)
rgpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
