--[[
  lymticker.lua  -  Stock ticker for a 1-block-tall screen (GTNH / OpenComputers)

  Stocks roll slowly from right to left. Each one shows its symbol, price,
  change today (green up / red down) and a small graph of today's prices.
  Once per loop the market status and the time (US Eastern) roll by.

  CONTROLS
    Tap the screen, or just start typing   open the stock list
    In the list:  type a symbol + Enter    add it
                  [x]                      remove it
                  SPEED [-] [+]            scrolling speed (also - and + while rolling)
                  DONE (or Enter on an empty box)   back to the ticker
    Ctrl+C                                 exit
    The list closes by itself after a minute without a key or tap.

  WHAT YOU CAN ADD (anything Yahoo Finance has a price for)
    BROWSE                   a list to tap: indexes, rates, commodities, currencies, crypto
    stocks and funds         AAPL, BRK-B, SPY, 7203.T (Toyota, Tokyo)
    names from the list      SPX, NDX, DJI, VIX, DXY, US10Y, GOLD, OIL, BTC ...
    currency pairs           EURUSD or EUR/USD
    futures                  /ES, /NQ, /ZC (a slash, then the futures code)
    Yahoo's own symbols      ^GSPC, DX-Y.NYB, GC=F
    company names            NINTENDO, "COCA COLA": the closest matches are shown to tap
  A few short names are also real tickers (GOLD, BTC, ETH, SOL, DAX ...). Put
  a $ in front to get the stock or fund instead: $GOLD.
  Stocks and speed are saved in CONFIG.FILE.

  Needs: tier 3 GPU + tier 3 screen, Internet Card, keyboard touching the
  screen. Made for 8x1 blocks (150x7 characters); other widths also work.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  TICKERS  = { "AAPL", "MSFT", "NVDA", "AMZN", "TSLA", "SPY" },  -- first run only
  MAX      = 15,             -- most stocks on the list (15 fit on the list screen)
  SPEED    = 3,              -- 1 slowest .. 5 fastest (first run only)
  REFRESH  = 60,             -- seconds between price updates of a stock
  REFRESH_CLOSED = 300,      -- the same while the market is closed
  GRAPH_REFRESH  = 300,      -- seconds between graph updates (a bigger download)
  SHOW_CLOCK = true,         -- market status + time once per loop
  PANEL_TIMEOUT = 60,        -- seconds until the stock list closes by itself
  FILE     = "/home/lymticker.cfg",
}

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local filesystem = require("filesystem")
local unicode   = require("unicode")
local term      = require("term")

local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local gpu = component.gpu
local inet = component.list("internet")()
inet = inet and component.proxy(inet)

-- all of these are exact colors of the tier 3 palette
local C = {
  bg = 0x000000, sym = 0xFFB600, price = 0xFFFFFF, dim = 0x787878, sep = 0x3C3C3C,
  up = 0x33FF40, upFill = 0x004900, down = 0xFF2440, downFill = 0x660000, flat = 0xB4B4B4,
  bar = 0x003340, slot = 0x1E1E1E, button = 0x334940, text = 0xF0F0F0, accent = 0x00B6FF,
}
-- { game ticks per step, columns per step }
local SPEEDS = { { 4, 1 }, { 3, 1 }, { 2, 1 }, { 1, 1 }, { 1, 2 } }

----------------------------------------------------------------- FONTS
-- Rows are read top to bottom, "#" = lit. One pixel = half a character.
local function font(src, h)
  local f = {}
  for ch, rows in src:gmatch("(%S) (%S+)") do
    local g, n = { h = h }, 0
    for r in rows:gmatch("[^/]+") do n = n + 1; g[n] = r; g.w = #r end
    f[ch] = g
  end
  return f
end

local BIG = font([[
% ##....##/##...##./.....##./....##../....##../...##.../...##.../..##..../.##...##/##....##
/ ....##/....##/...##./...##./..##../..##../.##.../.##.../##..../##....
A .####./######/##..##/##..##/##..##/######/######/##..##/##..##/##..##
B #####./######/##..##/##..##/#####./#####./##..##/##..##/######/#####.
C .####./######/##..##/##..../##..../##..../##..../##..##/######/.####.
D #####./######/##..##/##..##/##..##/##..##/##..##/##..##/######/#####.
E ######/######/##..../##..../#####./#####./##..../##..../######/######
F ######/######/##..../##..../#####./#####./##..../##..../##..../##....
G .####./######/##..##/##..../##.###/##.###/##..##/##..##/######/.####.
H ##..##/##..##/##..##/##..##/######/######/##..##/##..##/##..##/##..##
I ##/##/##/##/##/##/##/##/##/##
J ....##/....##/....##/....##/....##/....##/##..##/##..##/######/.####.
K ##..##/##..##/##.##./##.##./####../####../##.##./##.##./##..##/##..##
L ##..../##..../##..../##..../##..../##..../##..../##..../######/######
M ##....##/###..###/########/########/##.##.##/##.##.##/##....##/##....##/##....##/##....##
N ##...##/###..##/###..##/####.##/####.##/##.####/##.####/##..###/##..###/##...##
O .####./######/##..##/##..##/##..##/##..##/##..##/##..##/######/.####.
P #####./######/##..##/##..##/######/#####./##..../##..../##..../##....
Q .####./######/##..##/##..##/##..##/##..##/##..##/##.###/######/.###.#
R #####./######/##..##/##..##/######/#####./##.##./##.##./##..##/##..##
S .####./######/##..##/##..../#####./.#####/....##/##..##/######/.####.
T ######/######/..##../..##../..##../..##../..##../..##../..##../..##..
U ##..##/##..##/##..##/##..##/##..##/##..##/##..##/##..##/######/.####.
V ##..##/##..##/##..##/##..##/##..##/##..##/##..##/.####./.####./..##..
W ##....##/##....##/##....##/##....##/##.##.##/##.##.##/########/########/###..###/##....##
X ##..##/##..##/##..##/.####./..##../..##../.####./##..##/##..##/##..##
Y ##..##/##..##/##..##/##..##/.####./.####./..##../..##../..##../..##..
Z ######/######/....##/...##./...##./..##../.##.../##..../######/######
0 .####./######/##..##/##..##/##..##/##..##/##..##/##..##/######/.####.
1 .##./###./###./.##./.##./.##./.##./.##./####/####
2 .####./######/##..##/....##/...###/..###./.###../###.../######/######
3 .####./######/##..##/....##/..###./..###./....##/##..##/######/.####.
4 ...###/..####/..####/.##.##/.##.##/##..##/######/######/....##/....##
5 ######/######/##..../##..../#####./######/....##/##..##/######/.####.
6 .####./#####./##..../##..../#####./######/##..##/##..##/######/.####.
7 ######/######/....##/....##/...##./...##./..##../..##../..##../..##..
8 .####./######/##..##/##..##/.####./.####./##..##/##..##/######/.####.
9 .####./######/##..##/##..##/######/.#####/....##/....##/.#####/.####.
. ../../../../../../../../##/##
, ../../../../../../../##/##/#.
- ..../..../..../..../####/####/..../..../..../....
^ ..##../.####./##..##/....../....../....../....../....../....../......
= ..../..../..../####/####/..../####/####/..../....
_ ..../..../..../..../..../..../..../..../..../....
]], 10)

local SMALL = font([[
A .#./#.#/###/#.#/#.#
B ##./#.#/##./#.#/##.
C .##/#../#../#../.##
D ##./#.#/#.#/#.#/##.
E ###/#../##./#../###
F ###/#../##./#../#..
G .##/#../#.#/#.#/.##
H #.#/#.#/###/#.#/#.#
I #/#/#/#/#
J ..#/..#/..#/#.#/.#.
K #.#/#.#/##./#.#/#.#
L #../#../#../#../###
M #...#/##.##/#.#.#/#...#/#...#
N #..#/##.#/#.##/#..#/#..#
O ###/#.#/#.#/#.#/###
P ###/#.#/###/#../#..
Q ###/#.#/#.#/###/..#
R ##./#.#/##./#.#/#.#
S .##/#../.#./..#/##.
T ###/.#./.#./.#./.#.
U #.#/#.#/#.#/#.#/###
V #.#/#.#/#.#/#.#/.#.
W #...#/#...#/#.#.#/##.##/#...#
X #.#/#.#/.#./#.#/#.#
Y #.#/#.#/.#./.#./.#.
Z ###/..#/.#./#../###
0 ###/#.#/#.#/#.#/###
1 .#/##/.#/.#/.#
2 ###/..#/###/#../###
3 ###/..#/.##/..#/###
4 #.#/#.#/###/..#/..#
5 ###/#../###/..#/###
6 ###/#../###/#.#/###
7 ###/..#/..#/.#./.#.
8 ###/#.#/###/#.#/###
9 ###/#.#/###/..#/###
. ././././#
: ./#/./#/.
+ .../.#./###/.#./...
- .../.../###/.../...
% #..#/...#/.##./#.../#..#
_ .../.../.../.../...
]], 5)

------------------------------------------------------- REAL-WORLD TIME
-- Writing a file stamps it with the server's real clock.
local syncReal, syncUp
local function now()
  local up = computer.uptime()
  if not syncUp or up - syncUp >= 60 then
    syncUp = up
    syncReal = nil
    for _, p in ipairs({ "/tmp/.lymticker_clock", "/home/.lymticker_clock" }) do
      local f = io.open(p, "w")
      if f then
        f:write("t"); f:close()
        local v = filesystem.lastModified(p)
        if v and v > 1e11 then v = v / 1000 end
        if v and v > 1e9 then syncReal = v; break end
      end
    end
  end
  return syncReal and syncReal + (up - syncUp)
end

local function daysFromCivil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = floor(y / 400)
  local yoe = y - era * 400
  local doy = floor((153 * (m > 2 and m - 3 or m + 9) + 2) / 5) + d - 1
  return era * 146097 + yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy - 719468
end

local function nthSunday(y, m, n)
  local first = daysFromCivil(y, m, 1)
  return first + (7 - (first + 4) % 7) % 7 + (n - 1) * 7
end

-- US Eastern: weekday (0 = Sunday), minutes since midnight
local function eastern(utc)
  local y = 1970 + floor(utc / 31556952)
  local dst = utc >= nthSunday(y, 3, 2) * 86400 + 7 * 3600 and utc < nthSunday(y, 11, 1) * 86400 + 6 * 3600
  local loc = floor(utc) - (dst and 4 or 5) * 3600
  return (floor(loc / 86400) + 4) % 7, floor(loc % 86400 / 60)
end

-------------------------------------------------------------- CATALOG
-- { short name, Yahoo symbol, description }. Add your own lines freely
-- (up to 20 per group; short names up to 8 letters).
local CATALOG = {
  { "US INDEXES", {
    { "SPX", "^GSPC", "S&P 500" }, { "NDX", "^NDX", "Nasdaq 100" }, { "IXIC", "^IXIC", "Nasdaq Composite" },
    { "DJI", "^DJI", "Dow Jones" }, { "RUT", "^RUT", "Russell 2000" }, { "VIX", "^VIX", "Volatility" },
    { "SOX", "^SOX", "Semiconductors" }, { "MID", "^MID", "S&P MidCap 400" }, { "SML", "^SP600", "S&P SmallCap 600" },
    { "OEX", "^OEX", "S&P 100" }, { "NYA", "^NYA", "NYSE Composite" }, { "RUI", "^RUI", "Russell 1000" },
    { "RUA", "^RUA", "Russell 3000" }, { "DJT", "^DJT", "Dow Transports" }, { "DJU", "^DJU", "Dow Utilities" },
    { "VXN", "^VXN", "Nasdaq volatility" }, { "SKEW", "^SKEW", "Crash risk index" }, { "BKX", "^BKX", "Banks" } } },
  { "WORLD", {
    { "FTSE", "^FTSE", "UK FTSE 100" }, { "DAX", "^GDAXI", "Germany 40" }, { "CAC", "^FCHI", "France 40" },
    { "STOXX50", "^STOXX50E", "Euro Stoxx 50" }, { "STOXX600", "^STOXX", "Europe 600" }, { "IBEX", "^IBEX", "Spain 35" },
    { "AEX", "^AEX", "Netherlands" }, { "SMI", "^SSMI", "Switzerland" }, { "NIKKEI", "^N225", "Japan 225" },
    { "HSI", "^HSI", "Hong Kong" }, { "SHCOMP", "000001.SS", "China Shanghai" }, { "KOSPI", "^KS11", "South Korea" },
    { "TAIEX", "^TWII", "Taiwan" }, { "ASX200", "^AXJO", "Australia 200" }, { "NIFTY", "^NSEI", "India 50" },
    { "SENSEX", "^BSESN", "India 30" }, { "STI", "^STI", "Singapore" }, { "TSX", "^GSPTSE", "Canada" },
    { "BOVESPA", "^BVSP", "Brazil" }, { "MEXBOL", "^MXX", "Mexico" } } },
  { "DOLLAR + RATES", {
    { "DXY", "DX-Y.NYB", "US Dollar Index" }, { "US3M", "^IRX", "3-month T-bill" }, { "US5Y", "^FVX", "5-year Treasury" },
    { "US10Y", "^TNX", "10-year Treasury" }, { "US30Y", "^TYX", "30-year Treasury" }, { "ZN", "ZN=F", "10-year futures" },
    { "ZB", "ZB=F", "30-year futures" }, { "TLT", "TLT", "20+ year bond ETF" }, { "HYG", "HYG", "Junk bond ETF" },
    { "MOVE", "^MOVE", "Bond volatility" } } },
  { "COMMODITIES", {
    { "GOLD", "GC=F", "Gold futures" }, { "SILVER", "SI=F", "Silver futures" }, { "COPPER", "HG=F", "Copper futures" },
    { "PLATINUM", "PL=F", "Platinum futures" }, { "PALLAD", "PA=F", "Palladium futures" }, { "OIL", "CL=F", "US crude (WTI)" },
    { "BRENT", "BZ=F", "Brent crude" }, { "NATGAS", "NG=F", "Natural gas" }, { "GASOLINE", "RB=F", "Gasoline futures" },
    { "HEATOIL", "HO=F", "Heating oil" }, { "CORN", "ZC=F", "Corn futures" }, { "WHEAT", "ZW=F", "Wheat futures" },
    { "SOYBEAN", "ZS=F", "Soybean futures" }, { "COFFEE", "KC=F", "Coffee futures" }, { "COCOA", "CC=F", "Cocoa futures" },
    { "SUGAR", "SB=F", "Sugar futures" }, { "COTTON", "CT=F", "Cotton futures" }, { "CATTLE", "LE=F", "Live cattle" } } },
  { "FUTURES", {
    { "ES", "ES=F", "S&P 500 futures" }, { "NQ", "NQ=F", "Nasdaq futures" }, { "YM", "YM=F", "Dow futures" },
    { "RTY", "RTY=F", "Russell futures" } } },
  { "CURRENCIES", {
    { "EUR/USD", "EURUSD=X", "Euro" }, { "GBP/USD", "GBPUSD=X", "British pound" }, { "USD/JPY", "USDJPY=X", "Japanese yen" },
    { "USD/CAD", "USDCAD=X", "Canadian dollar" }, { "AUD/USD", "AUDUSD=X", "Australian dollar" }, { "NZD/USD", "NZDUSD=X", "NZ dollar" },
    { "USD/CHF", "USDCHF=X", "Swiss franc" }, { "USD/CNY", "USDCNY=X", "Chinese yuan" }, { "USD/MXN", "USDMXN=X", "Mexican peso" },
    { "USD/INR", "USDINR=X", "Indian rupee" }, { "USD/KRW", "USDKRW=X", "Korean won" }, { "USD/BRL", "USDBRL=X", "Brazilian real" },
    { "EUR/GBP", "EURGBP=X", "Euro in pounds" }, { "EUR/JPY", "EURJPY=X", "Euro in yen" } } },
  { "CRYPTO", {
    { "BTC", "BTC-USD", "Bitcoin" }, { "ETH", "ETH-USD", "Ethereum" }, { "SOL", "SOL-USD", "Solana" },
    { "XRP", "XRP-USD", "XRP" }, { "BNB", "BNB-USD", "BNB" }, { "DOGE", "DOGE-USD", "Dogecoin" },
    { "ADA", "ADA-USD", "Cardano" }, { "LTC", "LTC-USD", "Litecoin" }, { "BCH", "BCH-USD", "Bitcoin Cash" },
    { "LINK", "LINK-USD", "Chainlink" }, { "AVAX", "AVAX-USD", "Avalanche" }, { "XLM", "XLM-USD", "Stellar" } } },
}
-- other names for the same things
local ALIAS = {
  SP500 = "^GSPC", ["S&P"] = "^GSPC", ["S&P500"] = "^GSPC", GSPC = "^GSPC", INX = "^GSPC", NASDAQ = "^IXIC", COMP = "^IXIC",
  NDQ = "^NDX", NAS100 = "^NDX", DJIA = "^DJI", US30 = "^DJI", RUSSELL = "^RUT", USDX = "DX-Y.NYB", DOLLAR = "DX-Y.NYB",
  TNX = "^TNX", TYX = "^TYX", FVX = "^FVX", IRX = "^IRX", N225 = "^N225", NI225 = "^N225", UKX = "^FTSE", GER40 = "^GDAXI",
  SX5E = "^STOXX50E", XAU = "GC=F", XAG = "SI=F", XAUUSD = "GC=F", XAGUSD = "SI=F", WTI = "CL=F", USOIL = "CL=F",
  CRUDE = "CL=F", BITCOIN = "BTC-USD", ETHEREUM = "ETH-USD", DOGECOIN = "DOGE-USD", SOLANA = "SOL-USD",
}
local LABEL, DESC = {}, {}               -- Yahoo symbol -> short name / description
for _, g in ipairs(CATALOG) do
  for _, e in ipairs(g[2]) do
    LABEL[e[2]], DESC[e[2]] = e[1], e[3]
    -- two-letter futures codes are also stocks (ES, ZN ...): those need the slash
    if g[1] ~= "FUTURES" and #e[1] > 2 then ALIAS[e[1]] = e[2] end
  end
end
local YIELD = { ["^IRX"] = true, ["^FVX"] = true, ["^TNX"] = true, ["^TYX"] = true }
local MONEY = {}
for c in ("USD EUR GBP JPY CAD AUD NZD CHF CNY CNH HKD SGD KRW INR MXN BRL ZAR SEK NOK DKK PLN TRY THB TWD ILS CZK HUF IDR PHP MYR"):gmatch("%u+") do
  MONEY[c] = true
end

-- what the user typed -> Yahoo symbol
local function resolve(s)
  if s:sub(1, 1) == "$" then return s:sub(2) end
  if s:match("^/%w+$") then return s:sub(2) .. "=F" end
  if ALIAS[s] then return ALIAS[s] end
  local a, b = s:match("^(%u%u%u)/?(%u%u%u)$")
  if a and MONEY[a] and MONEY[b] then return a .. b .. "=X" end
  return s
end

-- the name shown on the screen
local function labelOf(sym)
  if LABEL[sym] then return LABEL[sym] end
  local a, b = sym:match("^(%u%u%u)(%u%u%u)=X$")
  if a then return a .. "/" .. b end
  return (sym:gsub("%-USD$", ""):gsub("^(%w+)=F$", "/%1"):gsub("^%^", ""))
end

---------------------------------------------------------------- STOCKS
local tickers, speed = {}, CONFIG.SPEED
local quotes = {}          -- symbol -> { price, prev, pts, err, at, barsAt, open, close }

local function save()
  local f = io.open(CONFIG.FILE, "w")
  if not f then return end
  f:write("speed ", speed, "\n")
  for _, s in ipairs(tickers) do f:write("stock ", s, "\n") end
  f:close()
end

local function load()
  local f = io.open(CONFIG.FILE, "r")
  if not f then
    for i, s in ipairs(CONFIG.TICKERS) do tickers[i] = s end
    return
  end
  for line in f:lines() do
    local k, v = line:match("^(%S+) (%S+)")
    if k == "stock" and #tickers < CONFIG.MAX then tickers[#tickers + 1] = v
    elseif k == "speed" then speed = max(1, min(#SPEEDS, floor(tonumber(v) or speed))) end
  end
  f:close()
end

-- trades outside New York hours: crypto, currencies, futures, dollar index
local function roundClock(sym) return (sym:find("%-USD$") or sym:find("=", 1, true) or sym:find("%.NYB$")) ~= nil end
-- follows the New York stock market's own session
local NY_INDEX = { ["^GSPC"] = true, ["^DJI"] = true, ["^IXIC"] = true, ["^NDX"] = true }
local function isNewYork(sym) return NY_INDEX[sym] or not sym:find("[%^=%.]") and not sym:find("%-USD$") end

-- normal New York hours, no holidays
local function usualHours(t)
  local wd, m = eastern(t)
  return wd >= 1 and wd <= 5 and m >= 570 and m < 960
end

-- Yahoo sends today's real session with each US stock (so holidays and half
-- days are right); without one, the usual hours are used.
local function marketOpen()
  local t = now()
  if not t then return nil end
  for _, s in ipairs(tickers) do
    local q = quotes[s]
    if q and q.open and q.usd and isNewYork(s) then
      return t >= q.open and t < q.close
    end
  end
  return usualHours(t)
end

local function commas(n)
  local s, k = string.format("%d", n), nil
  repeat s, k = s:gsub("^(%d+)(%d%d%d)", "%1,%2") until k == 0
  return s
end

local fmtPrice
fmtPrice = function(p, sym)
  if YIELD[sym] then return string.format("%.3f%%", p) end          -- 4.125%
  if p < 0 then return "-" .. fmtPrice(-p) end
  if p < 1 or (p < 20 and sym and sym:find("=X$")) then return string.format("%.4f", p) end
  if p >= 100000 then return commas(floor(p + 0.5)) end
  local cents = floor(p * 100 + 0.5)
  return commas(floor(cents / 100)) .. string.format(".%02d", cents % 100)
end

-- change today: percent, color, darker color
local function changeOf(q)
  if not q.price or not q.prev or q.prev == 0 then return nil, C.flat, C.sep end
  local pct = (q.price - q.prev) / q.prev * 100
  if abs(pct) < 0.005 then return 0, C.flat, C.sep end
  if pct > 0 then return pct, C.up, C.upFill end
  return pct, C.down, C.downFill
end

-------------------------------------------------------------- DOWNLOAD
-- One request at a time, a small piece per pass, so scrolling never waits.
local cur, holdUntil, onUpdate = nil, 0, nil
local lookup, onLookup                 -- a name to search for / called with the matches

local function urlEncode(s)
  return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end
local function jnum(b, key) return tonumber(b:match('"' .. key .. '"%s*:%s*([%-%d%.eE+]+)')) end

local function parse(q, body, bars)
  local price = jnum(body, "regularMarketPrice")
  if not price then return body:match('"description"%s*:%s*"([^"]*)"') or "no price in the reply" end
  q.price = price
  q.prev = jnum(body, "chartPreviousClose") or jnum(body, "previousClose")
  q.usd = body:match('"currency"%s*:%s*"([^"]*)"') == "USD"
  local reg = body:match('"regular"%s*:%s*(%b{})')
  q.open, q.close = reg and jnum(reg, "start"), reg and jnum(reg, "end")
  if not q.close then q.open = nil end
  if bars then
    local pts, cl = {}, body:match('"close"%s*:%s*%[(.-)%]')
    for v in (cl or ""):gmatch("[^,]+") do pts[#pts + 1] = tonumber(v) end   -- gaps are null
    q.pts, q.barsAt = pts, computer.uptime()
  end
end

-- search reply -> up to 4 { symbol, name }
local function parseSearch(body)
  local out = {}
  for obj in (body:match('"quotes"%s*:%s*(%b[])') or ""):gmatch("%b{}") do
    local sym = obj:match('"symbol"%s*:%s*"([^"]+)"')
    local name = obj:match('"shortname"%s*:%s*"([^"]*)"') or obj:match('"longname"%s*:%s*"([^"]*)"') or ""
    if sym and #sym <= 20 and #out < 4 then
      name = name:gsub("\\u0026", "&"):gsub("\\.", ""):gsub("[^\32-\126]", ""):gsub("%s+", " ")
      out[#out + 1] = { sym, name }
    end
  end
  return out
end

local function finish(err)
  local c = cur
  cur = nil
  pcall(c.h.close)
  if c.find then
    if onLookup then onLookup(c.find, not err and parseSearch(table.concat(c.parts)) or {}) end
    return
  end
  local q = quotes[c.sym]
  if not q then return end                       -- removed in the meantime
  q.at = computer.uptime()
  err = err or parse(q, table.concat(c.parts), c.bars)
  if err then
    err = tostring(err)
    if err:find("429") then holdUntil = q.at + 120; err = "Yahoo is busy, trying again in 2 minutes"
    elseif err:find("404") or err:lower():find("not found") or err:find("finance/chart", 1, true) or err:find("No data found") then
      err = "Yahoo doesn't know this symbol"
      q.unknown = true
    end
  end
  q.err = err
  if onUpdate then onUpdate(c.sym) end
end

-- the stock whose price is most overdue
local function nextDue()
  local up, t = computer.uptime(), now()
  if up < holdUntil then return end
  local slow = t and not marketOpen() and not usualHours(t)
  local best, late
  for _, s in ipairs(tickers) do
    quotes[s] = quotes[s] or {}
    local q = quotes[s]
    if not q.at then return s end
    local d = up - q.at - ((slow and q.usd and not roundClock(s)) and CONFIG.REFRESH_CLOSED or CONFIG.REFRESH)
    if d >= 0 and (not late or d > late) then best, late = s, d end
  end
  return best
end

local function pump()
  if not inet then return end
  if not cur then
    local find, sym, bars, url = lookup, nil, nil, nil
    lookup = nil
    if find then
      url = "https://query1.finance.yahoo.com/v1/finance/search?q=" .. urlEncode(find) .. "&quotesCount=4&newsCount=0"
    else
      sym = nextDue()
      if not sym then return end
      local q = quotes[sym]
      bars = not q.barsAt or computer.uptime() - q.barsAt >= CONFIG.GRAPH_REFRESH
      url = "https://query1.finance.yahoo.com/v8/finance/chart/" .. urlEncode(sym)
        .. "?range=1d&interval=" .. (bars and "5m" or "1d")
    end
    local ok, h, why = pcall(inet.request, url, nil, {
      ["User-Agent"] = "Mozilla/5.0 (compatible; OpenComputers Lymanos)", ["Accept"] = "application/json" })
    cur = { find = find, sym = sym, bars = bars, parts = {}, t0 = computer.uptime(), h = ok and h or { close = function() end } }
    if not ok or not h then finish("request failed: " .. tostring(ok and why or h)) end
    return
  end
  if computer.uptime() - cur.t0 > 20 then return finish("timed out") end
  if not cur.connected then
    local ok, done, why = pcall(cur.h.finishConnect)
    if not ok then return finish(done) end
    if done == nil then return finish(why or "connection failed") end
    cur.connected = done
    return
  end
  local ok, chunk, why = pcall(cur.h.read, 8192)
  if not ok then return finish(chunk) end
  if chunk == nil then
    local okc, code = pcall(cur.h.response)
    if why then return finish(why) end
    if okc and code == 429 then return finish("HTTP 429") end
    return finish()
  end
  if chunk ~= "" then cur.parts[#cur.parts + 1] = chunk end
end

local function waiting()             -- stocks without any answer yet
  local n = 0
  for _, s in ipairs(tickers) do if not (quotes[s] and quotes[s].at) then n = n + 1 end end
  return n
end

------------------------------------------------------------------ TAPE
-- An item is a picture 14 pixels tall: item[(x-1)*14 + y] = color (nil = black)
local PH = 14
local HALF = unicode.char(0x2580)
local W, H = 150, 7

local function strW(f, s)
  local w = 0
  for c in s:gmatch(".") do w = w + (f[c] or f["-"]).w + 1 end
  return w - 1
end

local function put(it, f, x, y, s, color)          -- returns the next free x
  for c in s:gmatch(".") do
    local g = f[c] or f["-"]
    for r = 1, g.h do
      local row = g[r]
      for i = 1, g.w do
        if row:byte(i) == 35 then it[(x + i - 2) * PH + y + r - 1] = color end
      end
    end
    x = x + g.w + 1
  end
  return x
end

local function separator(it, x)                     -- a small diamond between items
  for dx = -2, 2 do
    for dy = -(2 - abs(dx)), 2 - abs(dx) do it[(x + dx + 1) * PH + 7 + dy] = C.sep end
  end
  return x + 11
end

local function arrow(it, x, y, pct, color)
  for r = 0, 2 do
    for dx = -r, r do it[(x + 1 + dx) * PH + (pct > 0 and y + 1 + r or y + 3 - r)] = color end
  end
end

-- today's prices as a filled line, w x h pixels
local function sparkline(it, x, y, w, h, q, color, fill)
  local p, n = q.pts, q.pts and #q.pts or 0
  if n < 2 then
    for i = 0, w - 1, 3 do it[(x + i - 1) * PH + y + h - 1] = C.sep end
    return
  end
  local lo, hi = math.huge, -math.huge
  for i = 1, n do lo, hi = min(lo, p[i]), max(hi, p[i]) end
  local span = hi > lo and hi - lo or 1
  local last
  for i = 0, w - 1 do
    local f = 1 + i / (w - 1) * (n - 1)
    local a = floor(f)
    local v = p[a] + ((p[a + 1] or p[a]) - p[a]) * (f - a)
    local yy = y + h - 1 - floor((v - lo) / span * (h - 1) + 0.5)
    for r = yy + 1, y + h - 1 do it[(x + i - 1) * PH + r] = fill end
    local from, to = yy, yy                            -- join steep moves
    if last and last < yy - 1 then from = last + 1 elseif last and last > yy + 1 then to = last - 1 end
    for r = from, to do it[(x + i - 1) * PH + r] = color end
    last = yy
  end
end

local function stockItem(sym)
  local it, q = {}, quotes[sym] or {}
  local x = put(it, BIG, 1, 3, labelOf(sym), C.sym) + 4
  if not q.price then
    it.w = separator(it, put(it, SMALL, x, 6, "NO_DATA", C.dim) + 7)
    return it
  end
  local pct, color, fill = changeOf(q)
  x = put(it, BIG, x, 3, fmtPrice(q.price, sym), C.price) + 4
  local s = pct and string.format("%.2f%%", abs(pct)) or "--"
  local w = max(32, strW(SMALL, s) + 8)
  if pct and pct ~= 0 then arrow(it, x + 1, 2, pct, color) end
  put(it, SMALL, x + 8, 2, s, color)
  sparkline(it, x, 8, w, 6, q, color, fill)
  it.w = separator(it, x + w + 7)
  return it
end

local function clockItem()
  local t = now()
  if not t then return nil end
  local it, open = {}, marketOpen()
  local color = open and C.up or C.down
  for dx = 0, 3 do for dy = 0, 3 do
    if (dx % 3 ~= 0) or (dy % 3 ~= 0) then it[dx * PH + 3 + dy] = color end
  end end
  local x = put(it, SMALL, 7, 2, open and "MARKET_OPEN" or "MARKET_CLOSED", color)
  local _, m = eastern(t)
  local h = floor(m / 60)
  put(it, SMALL, 7, 9, string.format("%d:%02d_%s_ET", (h + 11) % 12 + 1, m % 60, h < 12 and "AM" or "PM"), C.price)
  it.w = separator(it, x + 7)
  return it
end

local item, itemX, itemN = nil, 0, 0

local function nextItem()
  itemN = itemN + 1
  if itemN > #tickers then
    itemN = 0
    local c = CONFIG.SHOW_CLOCK and clockItem()
    if c then return c end
    itemN = 1
  end
  return stockItem(tickers[itemN])
end

local curF, curB
local function color(f, b)
  if f and f ~= curF then gpu.setForeground(f); curF = f end
  if b ~= curB then gpu.setBackground(b); curB = b end
end

-- draws one pixel column at screen column x, equal cells joined into one call
local function drawColumn(x, it, ix)
  local y = 1
  while y <= H do
    local base = (ix - 1) * PH + y * 2
    local a, b = it[base - 1] or 0, it[base] or 0
    local n = 1
    while y + n <= H and (it[base + n * 2 - 1] or 0) == a and (it[base + n * 2] or 0) == b do n = n + 1 end
    if a == b then color(nil, a) else color(a, b) end
    gpu.set(x, y, (a == b and " " or HALF):rep(n), true)
    y = y + n
  end
end

local function advance(n)
  gpu.copy(n + 1, 1, W - n, H, -n, 0)
  for x = W - n + 1, W do
    itemX = itemX + 1
    if not item or itemX > item.w then item, itemX = nextItem(), 1 end
    drawColumn(x, item, itemX)
  end
end

--------------------------------------------------------------- SCREENS
local mode                       -- "wait" | "tape" | "panel"
local nextStep, modeAt = 0, 0
local input, msg, msgColor, buttons = "", "", C.dim, {}
local group = nil                -- catalog group on screen, nil = the stock list
local found = {}                 -- search matches offered as buttons

local function setSize(w)
  if gpu.getResolution() ~= w or select(2, gpu.getResolution()) ~= H then gpu.setResolution(w, H) end
  curF, curB = nil, nil
  color(C.text, C.bg)
  gpu.fill(1, 1, w, H, " ")
end

local function drawStill(s, col)                     -- one centered line of big text
  local it = {}
  local w = strW(BIG, s)
  put(it, BIG, 1, 3, s, col)
  color(nil, C.bg)
  gpu.fill(1, 1, W, H, " ")
  local x0 = floor((W - w) / 2)
  for x = 1, w do if x0 + x >= 1 and x0 + x <= W then drawColumn(x0 + x, it, x) end end
end

local function startTape()
  setSize(W)
  modeAt = computer.uptime()
  if #tickers == 0 then mode = "wait"; drawStill("TAP_TO_ADD_A_STOCK", C.sym); return end
  if not inet then mode = "wait"; drawStill("NO_INTERNET_CARD", C.down); return end
  if waiting() > 0 then mode = "wait"; drawStill("LOADING_PRICES", C.sym); return end
  mode, item, itemN = "tape", nil, 0
  for x = 1, W do                                    -- start with a full screen
    itemX = itemX + 1
    if not item or itemX > item.w then item, itemX = nextItem(), 1 end
    drawColumn(x, item, itemX)
  end
  nextStep = computer.uptime() + 0.5
end

local PW, SLOT = 160, 32       -- list screen: 5 x 3 slots, 160 = smallest text a tier 3 screen has

local function text(x, y, s, f, b) color(f, b); gpu.set(x, y, s) end
local function button(x, y, s, f, b, fn)
  text(x, y, s, f, b)
  buttons[#buttons + 1] = { x = x, y = y, w = #s, fn = fn }
end

local drawPanel
local function say(s, col) msg, msgColor, found = s, col or C.dim, {} end

local function indexOf(sym)
  for i, v in ipairs(tickers) do if v == sym then return i end end
end

local function removeStock(i)
  local s = table.remove(tickers, i)
  if not s then return end
  quotes[s] = nil
  save()
  say("Removed " .. labelOf(s) .. ".")
  drawPanel()
end

local function fullName(sym)             -- "SPX (S&P 500, ^GSPC)"
  local l = labelOf(sym)
  if DESC[sym] then return l .. " (" .. DESC[sym] .. (l ~= sym and ", " .. sym or "") .. ")" end
  return l ~= sym and l .. " (" .. sym .. ")" or l
end

local function addSymbol(sym, typedAs)
  if indexOf(sym) then say(fullName(sym) .. " is already on the list.", C.sym); return drawPanel() end
  if #tickers >= CONFIG.MAX then say("The list is full. Remove a stock first.", C.down); return drawPanel() end
  tickers[#tickers + 1] = sym
  quotes[sym] = { new = typedAs or sym }
  save()
  say("Added " .. fullName(sym) .. ", getting its price...", C.accent)
  drawPanel()
end

local function search(s)
  lookup = s
  say("Searching Yahoo for " .. s .. "...", C.accent)
  drawPanel()
end

local function addStock()
  local s = input:upper():gsub("^%s+", ""):gsub("%s+$", "")
  input = ""
  if s == "" then return startTape() end
  local sym = resolve(s)
  if sym:find("[%s&/$]") then return search(s) end      -- a name, not a symbol
  if sym == "" then return drawPanel() end
  addSymbol(sym, s)
end

local function setSpeed(d)
  speed = max(1, min(#SPEEDS, speed + d))
  save()
  if mode == "panel" then drawPanel() end
end

local function drawInput()
  text(14, 6, " " .. input .. "_" .. (" "):rep(20 - #input), C.text, C.slot)
end

-- the catalog: tap a group on top, tap an entry to add or remove it
local function drawBrowse()
  buttons = {}
  color(C.text, C.bg)
  gpu.fill(1, 1, PW, H, " ")
  color(C.text, C.bar)
  gpu.fill(1, 1, PW, 1, " ")
  local x = 2
  for i, g in ipairs(CATALOG) do
    local on = i == group
    button(x, 1, " " .. g[1] .. " ", on and 0x000000 or C.text, on and C.sym or C.button,
      function() group = i; say("Tap to add, tap again to remove."); drawPanel() end)
    x = x + #g[1] + 3
  end
  local s = #tickers .. " of " .. CONFIG.MAX .. " on the ticker"
  text(PW - #s, 1, s, C.text, C.bar)
  for i, e in ipairs(CATALOG[group][2]) do
    if i > 20 then break end
    local ex, y = (i - 1) % 5 * SLOT + 1, floor((i - 1) / 5) + 2
    local on = indexOf(e[2])
    local b = on and C.upFill or C.slot
    button(ex, y, (" "):rep(SLOT - 1), C.text, b, function()
      if on then removeStock(on) else addSymbol(e[2]) end
    end)
    text(ex + 1, y, e[1]:sub(1, 8), C.sym, b)
    text(ex + 10, y, e[3]:sub(1, 17), C.text, b)
    text(ex + 28, y, on and "ON" or "+", on and C.up or C.dim, b)
  end
  text(2, 6, unicode.sub(msg, 1, PW - 2), msgColor, C.bg)
  button(2, 7, "  < BACK TO THE LIST  ", C.text, C.button, function() group = nil; say(""); drawPanel() end)
  button(PW - 12, 7, "    DONE    ", 0x000000, C.up, startTape)
end

drawPanel = function()
  if group then return drawBrowse() end
  buttons = {}
  color(C.text, C.bar)
  gpu.fill(1, 1, PW, 1, " ")
  text(2, 1, "STOCK TICKER", C.sym, C.bar)
  text(16, 1, #tickers .. " of " .. CONFIG.MAX .. " stocks", C.text, C.bar)
  local open = marketOpen()
  if open ~= nil then
    local s = open and "MARKET OPEN" or "MARKET CLOSED"
    text(PW - #s, 1, s, open and C.up or C.down, C.bar)
  end
  for i = 1, 15 do
    local x, y = (i - 1) % 5 * SLOT + 1, floor((i - 1) / 5) + 2
    local s = tickers[i]
    color(C.text, s and C.slot or C.bg)
    gpu.fill(x, y, SLOT - 1, 1, " ")
    if s then
      local q = quotes[s] or {}
      text(x + 1, y, labelOf(s):sub(1, 9), C.sym, C.slot)
      if q.price then
        local pct, col = changeOf(q)
        text(x + 10, y, string.format("%9s", fmtPrice(q.price, s)), C.text, C.slot)
        text(x + 19, y, string.format("%8s", pct and string.format("%+.2f%%", pct) or "--"), col, C.slot)
      else
        text(x + 13, y, q.err and "no data" or "loading...", q.err and C.down or C.dim, C.slot)
      end
      button(x + 28, y, " x ", C.text, C.downFill, function() removeStock(i) end)
    end
  end
  color(C.dim, C.bg)
  gpu.fill(1, 5, PW, 3, " ")
  text(2, 5, unicode.sub(msg, 1, PW - 2), msgColor, C.bg)
  local fx = unicode.len(msg) + 4
  for _, m in ipairs(found) do                        -- search matches
    local lab = " " .. m[1] .. "  " .. m[2]:sub(1, 20) .. " "
    if fx + #lab > PW then break end
    button(fx, 5, lab, C.text, C.button, function() addSymbol(m[1]) end)
    fx = fx + #lab + 1
  end
  text(2, 6, "ADD SYMBOL", C.text, C.bg)
  drawInput()
  button(37, 6, "  ADD  ", 0x000000, C.sym, function() if input ~= "" then addStock() end end)
  button(46, 6, "  BROWSE  ", 0x000000, C.accent, function()
    group = 1; say("Tap to add, tap again to remove."); drawPanel() end)
  text(59, 6, "AAPL   SPX   DXY   US10Y   GOLD   BTC   EUR/USD   /ES   or a company name", C.dim, C.bg)
  text(2, 7, "SPEED", C.text, C.bg)
  button(14, 7, "  -  ", C.text, C.button, function() setSpeed(-1) end)
  text(20, 7, speed .. "/" .. #SPEEDS, C.accent, C.bg)
  button(24, 7, "  +  ", C.text, C.button, function() setSpeed(1) end)
  button(PW - 12, 7, "    DONE    ", 0x000000, C.up, startTape)
end

local function openPanel(ch)
  mode, input, group = "panel", ch or "", nil
  say("Type a symbol or a name and press Enter, or tap BROWSE. Tap x to remove one.")
  setSize(PW)
  modeAt = computer.uptime()
  drawPanel()
end

onUpdate = function(sym)
  local q = quotes[sym]
  local new = q.new
  q.new = nil
  if new and q.unknown then            -- just added but not a symbol: take it off, search for it
    local i = indexOf(sym)
    if i then table.remove(tickers, i) end
    quotes[sym] = nil
    save()
    if group then say("Yahoo has no data for " .. new .. " right now.", C.down); return drawPanel() end
    lookup = new:gsub("^[$/]", "")
    if mode == "panel" then say("No symbol " .. new .. ", searching for it as a name...", C.sym); drawPanel() end
    return
  end
  if mode ~= "panel" then return end
  if q.err then say(labelOf(sym) .. ": " .. q.err, C.down)
  elseif new then say("Added " .. fullName(sym) .. ".", C.up) end
  drawPanel()
end

onLookup = function(what, list)
  if mode ~= "panel" then return end
  if #list == 0 then say("Yahoo found nothing for " .. what .. ".", C.down)
  else say("Matches for " .. what .. ", tap to add:", C.sym); found = list end
  drawPanel()
end

local function typed(ch)
  if #input < 20 and ch:match("^[%w%.%-%^=/&$ ]$") then input = input .. ch:upper(); drawInput() end
end

local function onKey(char, code)
  local ch = (char and char > 32 and char < 127) and string.char(char) or nil
  if mode ~= "panel" then
    if ch == "+" or ch == "=" then setSpeed(1)
    elseif ch == "-" then setSpeed(-1)
    elseif ch then openPanel(ch:match("^[%w%^/$]$") and ch:upper())
    elseif char == 13 then openPanel() end
    return
  end
  modeAt = computer.uptime()
  if group and (ch or char == 13 or char == 8) then      -- typing goes back to the list
    group = nil; say(""); drawPanel()
    if not ch then return end
  end
  if char == 32 then return typed(" ") end
  if char == 13 then addStock()
  elseif char == 8 then input = input:sub(1, -2); drawInput()
  elseif ch then typed(ch) end
end

local function onTouch(x, y)
  if mode ~= "panel" then return openPanel() end
  modeAt = computer.uptime()
  for _, b in ipairs(buttons) do
    if y == b.y and x >= b.x and x < b.x + b.w then return b.fn() end
  end
end

------------------------------------------------------------------ MAIN
local oldW, oldH = gpu.getResolution()
local oldDepth = gpu.getDepth()

local function main()
  local mw, mh = gpu.maxResolution()
  if mw < PW or gpu.maxDepth() < 8 then error("lymticker needs a tier 3 GPU and a tier 3 screen.", 0) end
  gpu.setDepth(8)
  local bw, bh = component.invoke(gpu.getScreen(), "getAspectRatio")
  -- 7 rows, and as many columns as fill this screen (8x1 blocks = 150)
  W = max(40, min(mw, floor(H * 2 * (16 * bw - 4.5) / (16 * bh - 4.5) + 0.01)))
  load()
  startTape()
  while true do
    local up = computer.uptime()
    local ev = { event.pull(mode == "tape" and max(0, nextStep - up) or 0.05) }
    if ev[1] == "interrupted" then return
    elseif ev[1] == "touch" then onTouch(floor(ev[3]), floor(ev[4]))
    elseif ev[1] == "key_down" then onKey(ev[3], ev[4])
    elseif ev[1] == "clipboard" and mode == "panel" then
      for c in tostring(ev[3]):gmatch(".") do typed(c) end
    end
    up = computer.uptime()
    if mode == "tape" then
      if up >= nextStep - 0.001 then
        local sp = SPEEDS[speed]
        local step = sp[1] / 20
        local n = floor((up - nextStep) / step + 0.01) + 1     -- catch up after a slow tick
        if n > 4 then n, nextStep = 1, up end
        nextStep = nextStep + n * step
        advance(n * sp[2])
        pump()
      end
    else
      pump()
      if mode == "wait" and #tickers > 0 and inet and (waiting() == 0 or up - modeAt > 25) then
        for _, s in ipairs(tickers) do quotes[s] = quotes[s] or {}; quotes[s].at = quotes[s].at or up end
        startTape()
      elseif mode == "panel" and up - modeAt > CONFIG.PANEL_TIMEOUT then startTape() end
    end
  end
end

local ok, err = xpcall(main, function(e)
  return type(e) == "string" and not e:find("needs a tier 3") and debug.traceback(e) or e
end)
if cur then pcall(cur.h.close) end
gpu.setDepth(oldDepth)
gpu.setResolution(oldW, oldH)
gpu.setForeground(0xFFFFFF)
gpu.setBackground(0x000000)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
