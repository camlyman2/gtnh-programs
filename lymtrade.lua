--[[
  lymtrade.lua  -  the Trade tab of Lymanos' Brokerage app
  Put it next to lymanos.lua: /home/lymtrade.lua (CONFIG.TRADE_FILE)

  Lymanos loads this file when the Trade tab opens and drops it when you leave
  the tab, so it uses no RAM the rest of the time. It can't run on its own.

    STOCKS    buy / sell shares of any ticker
    OPTIONS   strategies with ready-made legs (covered call, collar, spreads,
              butterfly, iron condor...) or your own mix of up to 4 legs,
              filled as one order, and closing one or many legs together

  Typing legs: strikes one after the other with Space, Tab, / or Enter between
  them. Enter on the last leg places the order:  195 200 220 225 <Enter>
]]
local A = ...
local G, SK, D, V, tk, OF, BX, CFG = A.G, A.SK, A.D, A.V, A.tk, A.OF, A.BX, A.CONFIG
local text, textW, fill, fit, lerp = A.text, A.textW, A.fill, A.fit, A.lerp
local fmtPrice, money, signedMoney, commas, now = A.fmtPrice, A.money, A.signedMoney, A.commas, A.now
local quotes, stocks, unicode, computer = A.quotes, A.stocks, A.unicode, A.computer
local ncdf, plColor = A.ncdf, A.plColor
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local CON = A.CONTRACT
local YEAR = 365 * 86400

-- layout: bar on top, then three columns
local X, W, TOP, BOT = A.X, A.W, A.TOP, A.BOT
local CY = TOP + 4                         -- first row under the bar
local LX, LW = X, 24                       -- strategies / ticker list
local MX, MW = X + 25, 62                  -- the order
local RX = X + 88                          -- chart, positions
local RW = W - 88
local PY = CY + 16                         -- "your options" panel
local PROWS = BOT - PY - 6
local GREEN, RED, OFF = 0x1F5A2E, 0x6A2020, G.track
local reg = false                          -- a full draw: click areas are being registered
local place, preview, stepK                -- forward

-------------------------------------------------------------- STRATEGIES
-- legs: { side (1 buy, -1 sell), type, suggested strike in "expected moves" from
-- the price, ratio }. rel: how each strike must compare with the next one.
local STRATS = {
  { h = "BASICS" },
  { id = "single", n = "Single option", legs = { { 1, "C", 0 } },
    d = "One call or put. Click BUY/SELL and CALL/PUT to change it." },
  { id = "csput", n = "Cash-secured put", legs = { { -1, "P", -0.7 } },
    d = "Get paid now. You lose if it falls well below the strike." },
  { h = "WITH YOUR SHARES" },
  { id = "ccall", n = "Covered call", shares = true, legs = { { -1, "C", 0.7 } },
    d = "Your shares back the call, no savings held. Above the strike they are sold at it." },
  { id = "pput", n = "Protective put", shares = true, legs = { { 1, "P", -0.7 } },
    d = "Insurance for shares you own: below the strike the put pays you." },
  { id = "collar", n = "Collar", shares = true, rel = "<", legs = { { 1, "P", -0.7 }, { -1, "C", 0.7 } },
    d = "A covered call pays for a protective put. Small risk, small gain." },
  { h = "UP OR DOWN" },
  { id = "bullc", n = "Bull call spread", rel = "<", legs = { { 1, "C", 0 }, { -1, "C", 1 } },
    d = "Up: pay a little, make the most at or above the sold strike." },
  { id = "bearp", n = "Bear put spread", rel = "<", legs = { { -1, "P", -1 }, { 1, "P", 0 } },
    d = "Down: pay a little, make the most at or below the sold strike." },
  { id = "bullp", n = "Bull put spread", rel = "<", legs = { { 1, "P", -1.6 }, { -1, "P", -0.8 } },
    d = "Get paid now, keep it if the price stays above the sold put." },
  { id = "bearc", n = "Bear call spread", rel = "<", legs = { { -1, "C", 0.8 }, { 1, "C", 1.6 } },
    d = "Get paid now, keep it if the price stays below the sold call." },
  { h = "BIG MOVE" },
  { id = "strad", n = "Straddle", rel = "=", legs = { { 1, "P", 0 }, { 1, "C", 0 } },
    d = "A call and a put at the same strike: wins on a big move either way." },
  { id = "strang", n = "Strangle", rel = "<", legs = { { 1, "P", -0.7 }, { 1, "C", 0.7 } },
    d = "Like a straddle but cheaper, and it needs a bigger move." },
  { h = "STAYS IN A RANGE" },
  { id = "condor", n = "Iron condor", rel = "<<<", legs = { { 1, "P", -1.6 }, { -1, "P", -1 }, { -1, "C", 1 }, { 1, "C", 1.6 } },
    d = "Get paid now, keep it all if the price ends between the two sold strikes." },
  { id = "fly", n = "Butterfly", rel = "<<", legs = { { 1, "C", -1 }, { -1, "C", 0, 2 }, { 1, "C", 1 } },
    d = "Cheap bet that the price ends near the middle strike." },
  { id = "ifly", n = "Iron butterfly", rel = "<=<", legs = { { 1, "P", -1.2 }, { -1, "P", 0 }, { -1, "C", 0 }, { 1, "C", 1.2 } },
    d = "Get paid now, best if the price ends right at the middle strike." },
  { h = "YOUR OWN" },
  { id = "custom", n = "Custom, up to 4 legs", legs = { { 1, "C", 0 } },
    d = "Click a leg's action, ratio or type to change it. Add up to 4 legs." },
}
local BYID = {}
for _, s in ipairs(STRATS) do if s.id then BYID[s.id] = s end end
local function strat() return BYID[tk.strat] or BYID.single end
local function relAt(i) return (strat().rel or ""):sub(i, i) end

--------------------------------------------------------------- STRIKES, DATES
local function curExp()
  local l = A.expiries()
  for i, e in ipairs(l) do if e == tk.exp then return e, i, l end end
  tk.exp = l[1]                             -- the chosen date has passed: the next one
  return l[1], 1, l
end

local function curPrice()
  local q = tk.sym and quotes[tk.sym]
  return q and not q.err and q.price or nil
end

local function gridStep(p)
  for _, s in ipairs({ 0.01, 0.02, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000 }) do
    if s >= p * 0.02 then return s end
  end
  return 10000
end

local function nearestIdx(list, v)
  local best, bd = 1, math.huge
  for i, k in ipairs(list) do local d = abs(k - v); if d < bd then best, bd = i, d end end
  return best
end

-- Yahoo's listed strikes for this ticker and date, when known
local function listed()
  local e = OF.chain(tk.sym, (curExp()))
  return e and e.strikes
end

local function clean(k) return floor(k * 10000 + 0.5) / 10000 end
local function pick(target, S, list)
  if list then return list[nearestIdx(list, target)] end
  local st = gridStep(S)
  return clean(max(st, floor(target / st + 0.5) * st))
end

-- the next strike up (d = 1) or down (d = -1)
stepK = function(k, d)
  local list = listed()
  if list and k >= list[1] and k <= list[#list] then
    local i = nearestIdx(list, k)
    if abs(list[i] - k) < 1e-6 then i = i + d
    elseif (list[i] - k) * d < 0 then i = i + d end
    return list[max(1, min(#list, i))]
  end
  local st = gridStep(curPrice() or k)
  local g = floor(k / st + 0.5) * st
  if (g - k) * d <= 1e-6 then g = g + d * st end
  return clean(max(st, g))
end

-- fill in sensible strikes: distances follow how far the price usually moves by that date
local function suggest(only)
  local S = curPrice()
  if not S or not tk.legs then return end
  local exp, list = curExp(), listed()
  local em = max(gridStep(S), S * A.volatility(tk.sym) * math.sqrt(max(0, exp - now()) / YEAR))
  for i, l in ipairs(tk.legs) do
    if not (only and l.k) then
      l.k = pick(S + (l.off or 0) * em, S, list)
      local p, r = tk.legs[i - 1], relAt(i - 1)
      if p and r == "=" then l.k = p.k
      elseif p and r == "<" and l.k <= p.k then l.k = stepK(p.k, 1) end
    end
  end
  if tk.strat == "fly" and not only then     -- both wings the same width
    local a, b, c = tk.legs[1], tk.legs[2], tk.legs[3]
    local k = pick(2 * b.k - a.k, S, list)
    if k > b.k then c.k = k end
  end
end

local function setStrat(id)
  local st = BYID[id] or BYID.single
  tk.strat, tk.auto, tk.buySh, tk.msg, tk.flip, tk.snap = st.id, true, false, nil, false, nil
  tk.legs = {}
  for i, l in ipairs(st.legs) do tk.legs[i] = { s = l[1], t = l[2], off = l[3], q = l[4] or 1 } end
  suggest()
end

-- the user changed what a leg is: it isn't the template any more
local function customize()
  if tk.strat == "single" or tk.strat == "custom" then return end
  tk.strat, tk.flip, tk.buySh, tk.auto = "custom", false, false, false
end

local function setLeg(i, k)
  local L = tk.legs
  if not L[i] or not k then return end
  L[i].k, tk.auto = k, false
  if relAt(i) == "=" and L[i + 1] then L[i + 1].k = k end
  if relAt(i - 1) == "=" and L[i - 1] then L[i - 1].k = k end
end

local function typedLeg(i, str)
  local v = tonumber(str)
  if not v or v <= 0 then return end
  v = clean(v)
  local list = listed()
  if list and v >= list[1] and v <= list[#list] then
    local k = list[nearestIdx(list, v)]
    if abs(k - v) > 1e-6 then tk.msg, tk.snap = "There is no " .. fmtPrice(v) .. " strike that day, so leg " .. i .. " is now " .. fmtPrice(k) .. ".", true end
    v = k
  end
  setLeg(i, v)
end

local function fmtK(k)
  if not k then return "--" end
  local s = fmtPrice(k)
  return (s:gsub("%.00$", ""))
end

-- option prices: cents, unless the stock itself is a penny stock
local function fmtOpt(p)
  if p and p < 1 and (curPrice() or 100) >= 5 then return string.format("%.2f", p) end
  return fmtPrice(p)
end

-------------------------------------------------------------- THE MATH
-- Greeks per share: delta, gamma, theta per calendar day
local function greeks(S, K2, T, r, v, isCall)
  if T <= 0 or v <= 0 or S <= 0 or K2 <= 0 then
    local itm = isCall and S > K2 or (not isCall and S < K2)
    return itm and (isCall and 1 or -1) or 0, 0, 0
  end
  local sqT = math.sqrt(T)
  local d1 = (math.log(S / K2) + (r + v * v / 2) * T) / (v * sqT)
  local d2 = d1 - v * sqT
  local pdf = 0.3989422804014327 * math.exp(-d1 * d1 / 2)
  local disc = K2 * math.exp(-r * T)
  local gamma = pdf / (S * v * sqT)
  local decay = -S * pdf * v / (2 * sqT)
  if isCall then return ncdf(d1), gamma, (decay - r * disc * ncdf(d2)) / 365 end
  return ncdf(d1) - 1, gamma, (decay + r * disc * ncdf(-d2)) / 365
end

local function owned(sym) local h = sym and A.pf().stocks[sym]; return h and h.sh or 0, h end
-- shares of sym that back short calls (they can't be sold)
local function reserved(sym) local _, cov = BX.hold(); return (cov[sym] or 0) * CON end

-- everything about the order on screen, for n contracts. P.err = why it can't be placed
preview = function(n)
  local pf, sym, S, st = A.pf(), tk.sym, curPrice(), strat()
  local exp = curExp()
  local P = { n = n, S = S, exp = exp, legs = {} }
  if not sym then P.err = "Type a ticker in the SYMBOL box first."; return P end
  if not S then
    P.err = quotes[sym] and quotes[sym].err and (sym .. ": " .. quotes[sym].err) or ("Waiting for the price of " .. sym .. "...")
    return P
  end
  local function bad(m) if not P.err then P.err = m end end
  local T, r = max(0, exp - now()) / YEAR, CFG.OPTION_RATE or 0.04
  local net, dl, gm, th, vsum, ok = 0, 0, 0, 0, 0, true
  local extra = {}
  for i, l in ipairs(tk.legs) do
    if not l.k then ok = false; bad("Type a strike for leg " .. i .. "."); break end
    local mid, ask, bid, src, v = OF.price(sym, l.t, l.k, exp, S)
    local d, g, h = greeks(S, l.k, T, r, v, l.t == "C")
    P.legs[i] = { ask = ask, bid = bid, src = src, v = v, d = d }
    local w = l.s * l.q
    net = net + w * (l.s > 0 and ask or bid)
    dl, gm, th, vsum = dl + w * d, gm + w * g, th + w * h, vsum + v
    extra[i] = { sym = sym, otype = l.t, K = l.k, exp = exp, qty = w * n }
    local nx, rl = tk.legs[i + 1], relAt(i)
    if nx and nx.k and rl == "<" and nx.k <= l.k then
      bad("Strikes must go up: leg " .. (i + 1) .. " has to be above " .. fmtK(l.k) .. ".")
    elseif nx and nx.k and rl == "=" and nx.k ~= l.k then bad("Legs " .. i .. " and " .. (i + 1) .. " need the same strike.") end
    for j = 1, i - 1 do
      if tk.legs[j].t == l.t and tk.legs[j].k == l.k then bad("Legs " .. j .. " and " .. i .. " are the same option. Change one strike.") end
    end
    if l.s > 0 and ask <= 0 then bad("Nobody is selling leg " .. i .. " right now (ask is 0). Try another strike.") end
    if l.s < 0 and bid <= 0 then bad("Nobody is buying leg " .. i .. " right now (bid is 0). Try another strike.") end
    for _, o in ipairs(pf.options) do
      if o.sym == sym and o.otype == l.t and o.exp == exp and abs(o.K - l.k) < 1e-6 and o.qty * l.s < 0 then
        bad("You already " .. (o.qty > 0 and "own" or "sold") .. " the option in leg " .. i .. ". Close it on the right first.")
      end
    end
  end
  if not ok then return P end
  P.net = net
  P.cost = net * CON * n                                   -- > 0 pay, < 0 receive
  P.d, P.g, P.th = dl * CON * n, gm * CON * n, th * CON * n

  -- shares behind the order
  local have = owned(sym)
  local need1, cov1 = BX.hold()
  local free = max(0, have - (cov1[sym] or 0) * CON)
  P.buy = 0
  if st.shares then
    P.short = max(0, CON * n - free)
    if P.short > 0 then
      if tk.buySh then P.buy = P.short
      else bad(string.format("You have %s free %s shares, this needs %s. Click \"Buy missing shares\".", commas(free), sym, commas(CON * n))) end
    end
  end
  local need2, cov2 = BX.hold(extra, { [sym] = P.buy })
  P.free = free
  P.cov = max(0, (cov2[sym] or 0) - (cov1[sym] or 0))      -- calls your shares cover in this order
  P.hold = need2 - need1
  P.pay = P.cost + P.buy * S
  P.avail = pf.cash - need1
  P.left = pf.cash - P.pay - need2
  if pf.cash - P.pay < -1e-6 or (P.left < -1e-6 and P.left < P.avail - 1e-6) then
    P.poor = true
    bad(string.format("Not enough savings: this uses %s, you have %s available.", money(P.pay + P.hold), money(max(0, P.avail))))
  end

  -- profit at expiry, per share; shares count from today's price
  local sh = st.shares and 1 or P.cov / n
  P.sh = sh
  function P.at(x)
    local v = sh * (x - S) - net
    for _, l in ipairs(tk.legs) do
      v = v + l.s * l.q * (l.t == "C" and max(0, x - l.k) or max(0, l.k - x))
    end
    return v
  end
  local pts, slope = { 0 }, sh
  for _, l in ipairs(tk.legs) do pts[#pts + 1] = l.k; if l.t == "C" then slope = slope + l.s * l.q end end
  table.sort(pts)
  P.kmin, P.kmax = pts[2], pts[#pts]
  local hi, lo = -math.huge, math.huge
  for _, x in ipairs(pts) do local v = P.at(x); hi, lo = max(hi, v), min(lo, v) end
  if abs(slope) < 1e-9 then slope = 0 end
  P.maxP = slope <= 0 and hi * CON * n or nil              -- nil = unlimited
  P.maxL = slope >= 0 and lo * CON * n or nil
  -- break-even prices and the chance of ending between them
  pts[#pts + 1] = (P.kmax + S) * 20
  P.be = {}
  local iv = max(0.01, vsum / #tk.legs)
  P.iv = iv
  local function below(x)                                  -- chance the price ends below x
    if x <= 0 then return 0 end
    if T <= 0 then return x > S and 1 or 0 end
    return ncdf((math.log(x / S) - (r - iv * iv / 2) * T) / (iv * math.sqrt(T)))
  end
  local pop, from = 0, (P.at(pts[1]) > 0) and 0 or nil
  for i = 1, #pts - 1 do
    local a, b = pts[i], pts[i + 1]
    local va, vb = P.at(a), P.at(b)
    if (va > 0) ~= (vb > 0) and b > a then
      local x = a + (b - a) * va / (va - vb)
      P.be[#P.be + 1] = x
      if from then pop = pop + below(x) - below(from); from = nil else from = x end
    end
  end
  if from then pop = pop + 1 - below(from) end
  P.pop = max(0, min(1, pop))
  P.T, P.r = T, r
  return P
end

-- the most contracts you can afford
local function maxContracts()
  local one = preview(1)
  if not one.net then return 1 end
  local n = 1
  local use = one.pay + one.hold
  if strat().shares and not tk.buySh then n = floor(one.free / CON)
  elseif one.cov > 0 and #tk.legs == 1 then n = floor(one.free / CON)
  elseif use > 0 then n = floor(one.avail / use)
  else return tk.oqty end
  n = max(1, min(9999, n))
  while n > 1 and preview(n).poor do n = max(1, floor(n * 0.98 - 0.01)) end
  return n
end

------------------------------------------------------------------- ORDERS
local function say(m) tk.msg = m end
local function expStr(exp) local e = A.toEastern(exp); return string.format("%02d/%02d", e.month, e.day) end
local function word(t) return t == "C" and "CALL" or "PUT" end
local function srcOf(src) return src == "formula" and "formula" or "Yahoo" end
local function stratName()
  return ((tk.flip and "Short " or "") .. (tk.strat == "custom" and "Custom spread" or strat().n))
end

local function addShares(sym, n, p)
  local pf = A.pf()
  BX.mark(sym)
  local h = pf.stocks[sym] or { sh = 0, avg = 0 }
  h.avg = (h.sh * h.avg + n * p) / (h.sh + n)
  h.sh = h.sh + n
  pf.stocks[sym] = h
  A.bankTx(-n * p, "STOCK", string.format("Bought %s %s @ %s", commas(n), sym, fmtPrice(p)))
  A.logTrade(string.format("BUY %d %s @ %s = %s", n, sym, fmtPrice(p), money(n * p)))
end

local function addOption(sym, t, K2, exp, dq, price)
  local list = A.pf().options
  for _, o in ipairs(list) do
    if o.sym == sym and o.otype == t and o.exp == exp and abs(o.K - K2) < 1e-6 and o.qty * dq > 0 then
      o.paid = (o.paid * abs(o.qty) + price * abs(dq)) / (abs(o.qty) + abs(dq))
      o.qty = o.qty + dq
      return
    end
  end
  list[#list + 1] = { sym = sym, otype = t, K = K2, exp = exp, qty = dq, paid = price }
end

-- all legs fill together or not at all
place = function()
  local sym, n = tk.sym, tk.oqty
  if not sym then return say("Type a ticker in the SYMBOL box first.") end
  local P = preview(n)
  if P.err then return say(P.err) end
  local S, why = A.tradePrice(sym)
  if not S then return say(why) end
  if P.buy > 0 then addShares(sym, P.buy, S) end
  local date, L = expStr(P.exp), tk.legs
  local how = P.cost > 0 and ("for " .. money(P.cost)) or ("and got " .. money(-P.cost))
  for i, l in ipairs(L) do addOption(sym, l.t, l.k, P.exp, l.s * l.q * n, l.s > 0 and P.legs[i].ask or P.legs[i].bid) end
  if #L == 1 then
    local l, p = L[1], P.legs[1]
    local c, px = l.q * n, l.s > 0 and p.ask or p.bid
    A.bankTx(-P.cost, "OPTION", string.format("%s %d %s %s %s", l.s > 0 and "Bought" or "Wrote", c, sym, fmtPrice(l.k), word(l.t):lower()))
    A.logTrade(string.format("%s %d %s %s %s exp %s @ %s = %s [%s]", l.s > 0 and "BUY" or "SELL TO OPEN", c, sym, fmtPrice(l.k),
      word(l.t), date, fmtPrice(px), money(abs(P.cost)), srcOf(p.src)))
    say(string.format("%s %d %s %s %s %s.", l.s > 0 and "Bought" or "Sold", c, sym, fmtK(l.k), word(l.t):lower(), how))
  else
    local ks, src = {}, "Yahoo"
    for i, l in ipairs(L) do
      ks[i] = (l.s > 0 and "+" or "-") .. (l.q > 1 and l.q .. "x" or "") .. fmtK(l.k) .. l.t
      if P.legs[i].src == "formula" then src = "formula" end
    end
    A.bankTx(-P.cost, "OPTION", string.format("%s: %d %s %s", stratName(), n, sym, date))
    A.logTrade(string.format("SPREAD %d %s %s %s %s = %s [%s]", n, sym, stratName(), date, table.concat(ks, " "), signedMoney(-P.cost), src))
    say(string.format("Filled: %d %s on %s %s.", n, stratName():lower(), sym, how))
  end
  if P.cov > 0 then say(tk.msg .. string.format(" %s of your shares cover it.", commas(P.cov * CON))) end
  A.save()
  tk.buySh = false
end

local function buyStock()
  local pf, sym, n = A.pf(), tk.sym, tk.qty
  if not sym then return say("Type a ticker in the SYMBOL box first.") end
  if n <= 0 then return say("Type how many shares, or use the + buttons.") end
  local p, why = A.tradePrice(sym)
  if not p then return say(why) end
  local need1 = BX.hold()
  local need2 = BX.hold(nil, { [sym] = n })               -- the new shares may cover calls you sold
  local left = pf.cash - n * p - need2
  if n * p > pf.cash + 1e-6 or (left < -1e-6 and left < pf.cash - need1 - 1e-6) then
    return say("Not enough savings: that costs " .. money(n * p) .. ", you have " .. money(max(0, pf.cash - need1)) .. " available"
      .. (need1 > 0 and " (" .. money(need1) .. " is held for your short options)." or "."))
  end
  addShares(sym, n, p)
  A.save()
  tk.qty = 0
  say("Bought " .. commas(n) .. " " .. sym .. " at " .. fmtPrice(p) .. " for " .. money(n * p) .. ".")
end

local function sellStock()
  local pf, sym, n = A.pf(), tk.sym, tk.qty
  local have, h = owned(sym)
  if not h then return say("You don't own any " .. tostring(sym or "shares yet") .. ".") end
  if n <= 0 then return say("Type how many shares, or use the + buttons.") end
  if n > have then return say("You only own " .. commas(have) .. " shares of " .. sym .. ".") end
  local res = reserved(sym)
  if n > have - res then
    return say(string.format("%s of your %s shares cover calls you sold, so you can sell %s. Buy the calls back first (Options).",
      commas(res), sym, commas(max(0, have - res))))
  end
  local p, why = A.tradePrice(sym)
  if not p then return say(why) end
  local got, pl = p * n, (p - h.avg) * n
  BX.mark(sym)
  h.sh = h.sh - n
  if h.sh <= 0 then pf.stocks[sym] = nil end
  A.bankTx(got, "STOCK", string.format("Sold %s %s @ %s", commas(n), sym, fmtPrice(p)))
  A.logTrade(string.format("SELL %d %s @ %s = %s (P/L %s)", n, sym, fmtPrice(p), money(got), signedMoney(pl)))
  if A.tax then A.tax("r", pl) end                           -- for the tax bill (Bank > Taxes)
  A.save()
  tk.qty = 0
  say("Sold " .. commas(n) .. " " .. sym .. " at " .. fmtPrice(p) .. " for " .. money(got) .. ". Profit/loss " .. signedMoney(pl) .. ".")
end

-- the marked options and what closing them does
local function closePlan()
  local pf = A.pf()
  local C = { list = {}, cash = 0, pl = 0 }
  for _, o in ipairs(pf.options) do if tk.marks[o] then C.list[#C.list + 1] = { o = o } end end
  if #C.list == 0 then return C end
  local extra = {}
  for i, c in ipairs(C.list) do
    local o = c.o
    local full = abs(o.qty)
    c.n = max(1, min(tk.cq or full, full))                 -- "up to n of each leg"
    C.most = max(C.most or 1, full)
    local q = quotes[o.sym]
    if q and q.price then
      local _, ask, bid, src = OF.price(o.sym, o.otype, o.K, o.exp, q.price)
      c.px, c.src = o.qty > 0 and bid or ask, src
      local sg = o.qty > 0 and 1 or -1
      C.cash = C.cash + sg * c.px * CON * c.n
      C.pl = C.pl + sg * (c.px - o.paid) * CON * c.n
      extra[i] = { sym = o.sym, otype = o.otype, K = o.K, exp = o.exp, qty = -sg * c.n }
    else C.err = "Waiting for the price of " .. o.sym .. "..." end
    if o.exp <= now() then C.err = "That option has expired and is being settled." end
  end
  if C.err then return C end
  local need1, need2 = BX.hold(), BX.hold(extra)
  local left1, left2 = pf.cash - need1, pf.cash + C.cash - need2
  if pf.cash + C.cash < -1e-6 then C.err = "Not enough savings: closing this costs " .. money(-C.cash) .. "."
  elseif left2 < -1e-6 and left2 < left1 - 1e-6 then
    C.err = "This option protects one you sold: without it " .. money(need2) .. " must be held. Select the other legs too."
  end
  return C
end

local function closeMarked()
  local pf, C = A.pf(), closePlan()
  if #C.list == 0 then return say("Click one or more of your options first.") end
  if C.err then return say(C.err) end
  for _, c in ipairs(C.list) do
    local S, why = A.tradePrice(c.o.sym)
    if not S then return say(why) end
  end
  local o1, c1 = C.list[1].o, C.list[1]
  if #C.list == 1 then
    local own = o1.qty > 0
    A.bankTx(C.cash, "OPTION", string.format("%s %d %s %s %s", own and "Sold" or "Bought back", c1.n, o1.sym, fmtPrice(o1.K), word(o1.otype):lower()))
    A.logTrade(string.format("%s %d %s %s %s @ %s = %s (P/L %s) [%s]", own and "SELL" or "BUY TO CLOSE", c1.n, o1.sym, fmtPrice(o1.K),
      word(o1.otype), fmtPrice(c1.px), money(abs(C.cash)), signedMoney(C.pl), srcOf(c1.src)))
    say(string.format("%s %d contract(s) for %s. Profit/loss %s.", own and "Sold" or "Bought back", c1.n, money(abs(C.cash)), signedMoney(C.pl)))
  else
    A.bankTx(C.cash, "OPTION", string.format("Closed %d option legs: %s", #C.list, o1.sym))
    A.logTrade(string.format("CLOSE %d legs %s = %s (P/L %s)", #C.list, o1.sym, signedMoney(C.cash), signedMoney(C.pl)))
    say(string.format("Closed %d legs: %s savings. Profit/loss %s.", #C.list, signedMoney(C.cash), signedMoney(C.pl)))
  end
  for _, c in ipairs(C.list) do
    local o = c.o
    o.qty = o.qty + (o.qty > 0 and -c.n or c.n)
    if o.qty == 0 then
      for i = #pf.options, 1, -1 do if pf.options[i] == o then table.remove(pf.options, i) end end
    end
  end
  if A.tax then A.tax("r", C.pl) end
  tk.marks, tk.cq = {}, nil
  A.save()
end

----------------------------------------------------------------- CONTROLS
local function act(fn) return function() tk.snap = nil; fn(); A.redraw() end end

-- a clicked control lights up for a moment so you see it landed
local lit = false                          -- the lit control was drawn again in this pass
local function clickable(x, y, w, h, paint, fn)
  local f = tk.flash
  local on = f and f.x == x and f.y == y
  if on then lit, f.paint = true, paint end      -- un-light it as it looks now, not as it looked when clicked
  paint(on)
  if reg then A.region(x, y, w, h, function()
    tk.flash, tk.snap = { x = x, y = y, at = computer.uptime(), paint = paint }, nil
    fn()
    A.redraw()
  end) end
end

local function chip(x, y, label, fn, b, f)
  clickable(x, y, unicode.len(label), 1, function(on) text(x, y, label, on and G.dark or (f or G.text), on and G.accent or (b or G.button)) end, fn)
  return x + unicode.len(label) + 1
end

local function big(x, y, w, label, fn, col, off)
  clickable(x, y, w, 3, function(on)
    local b = on and G.accent or (off and OFF or col)
    fill(x, y, w, 3, b)
    textW(x, y + 1, w, label, on and G.dark or (off and G.dim or 0xFFFFFF), b, "center")
  end, fn)
end

-- a box you can type in
local FIELDS = {}                          -- id -> { x, y, w, value }
local function drawField(id)
  local f = FIELDS[id]
  if not f then return end
  if tk.focus == id then
    local s = tk.input
    if s == "" then textW(f[1], f[2], f[3], "_" .. f[4], 0x9A9A70, 0xFFFFC0)      -- the old value stays unless you type
    else textW(f[1], f[2], f[3], " " .. unicode.sub(s, -(f[3] - 2)) .. "_", G.dark, 0xFFFFC0) end
  else
    textW(f[1], f[2], f[3], " " .. f[4], f[5] or G.accent, G.track)
  end
end
local function field(id, x, y, w, value, col)
  FIELDS[id] = { x, y, w, value, col }
  drawField(id)
  if reg then A.region(x, y, w, 1, function()
    tk.focus, tk.input, tk.msg = id, "", nil
    A.redraw()
  end) end
end

local function label(x, y, s, v, col) text(x, y, s, G.dim, G.panel); if v then text(x + unicode.len(s) + 1, y, v, col or G.text, G.panel) end end
local function stat(x, y, w, l, v, col) D.segs(x, y, w, { { fit(l, 12), G.dim }, { v, col or G.text } }) end
local function rule(y) text(MX + 2, y, string.rep("─", MW - 4), G.grid, G.panel) end
local function message(y, rows, err)
  local m = tk.msg or err
  local lines = A.wrapText(m or "", MW - 4, rows)
  for i = 1, rows do textW(MX + 2, y + i - 1, MW - 4, lines[i] or "", tk.msg and G.accent or G.warn, G.panel) end
end

---------------------------------------------------------------- TYPING
local function order()                      -- the boxes in the order Tab visits them
  if tk.mode == "stock" then return { "sym", "qty", "spend" } end
  local l = { "sym" }
  for i = 1, #(tk.legs or {}) do if relAt(i - 1) ~= "=" then l[#l + 1] = "leg" .. i end end
  l[#l + 1] = "oqty"
  return l
end

local function commit()
  local id, s = tk.focus, tk.input
  tk.input = ""
  if not id or s == "" then return end
  if id == "sym" then
    BX.setSym(s:upper())
    if tk.mode == "option" then suggest() end
  elseif id == "qty" then tk.qty = max(0, min(9999999, floor(tonumber(s) or tk.qty)))
  elseif id == "spend" then
    local S, v = curPrice(), tonumber(s)
    if S and S > 0 and v then tk.qty = max(0, floor(v / S)) end
  elseif id == "oqty" then tk.oqty = max(1, min(9999, floor(tonumber(s) or tk.oqty)))
  else
    local i = tonumber(id:match("^leg(%d)$"))
    if i and tk.legs and tk.legs[i] then typedLeg(i, s) end
  end
end

local function go(d)
  local l, at = order(), 1
  for i, id in ipairs(l) do if id == tk.focus then at = i end end
  tk.focus = l[(at - 1 + d) % #l + 1]
end

local function key(ch, code)
  local id = tk.focus
  local c = (ch and ch >= 32 and ch < 127) and string.char(ch) or ""
  if code == 28 or code == 156 then                         -- Enter: next leg, or place the order on the last
    commit()
    if id == "sym" then go(1)
    elseif id == "qty" or id == "spend" then tk.focus = false
    else
      local l = order()
      if id ~= "oqty" and id ~= l[#l - 1] then go(1)
      elseif tk.snap then                                   -- a strike was changed: show it before ordering
        tk.snap, tk.msg = nil, tk.msg .. " Press Enter again to place the order."
      else tk.focus, tk.msg = false, nil; place() end
    end
    A.redraw()
  elseif code == 15 or code == 208 or (id ~= "sym" and (c == " " or c == "/" or c == ",")) then
    commit(); go(1); A.redraw()
  elseif code == 200 then commit(); go(-1); A.redraw()
  elseif code == 14 then
    if tk.input == "" then go(-1); A.redraw() else tk.input = tk.input:sub(1, -2); drawField(id) end
  elseif c ~= "" then
    if id == "sym" then
      if c:match("[%w%.%-%^=]") and #tk.input < 12 then tk.input = tk.input .. c:upper(); drawField(id) end
    elseif (c:match("%d") or (c == "." and not tk.input:find(".", 1, true))) and #tk.input < 10 then
      tk.input = tk.input .. c; drawField(id)
    end
  end
end

--------------------------------------------------------------- TOP BAR
local function cycleSym(d)
  local list = stocks.tickers
  if #list == 0 then return end
  local idx = 0
  for i, s in ipairs(list) do if s == tk.sym then idx = i end end
  if idx == 0 then idx = d > 0 and 0 or 1 end
  BX.setSym(list[(idx - 1 + d) % #list + 1])
  suggest()
end

local function modeTab(x, w, lab, mode)
  local on = tk.mode == mode
  fill(x, TOP, w, 3, on and G.accent or G.button)
  textW(x, TOP + 1, w, (on and "● " or "") .. lab, on and G.dark or G.text, on and G.accent or G.button, "center")
  if reg then A.region(x, TOP, w, 3, act(function() tk.mode, tk.msg = mode, nil end)) end
end

local function drawBar()
  local pf, sym = A.pf(), tk.sym
  local q = sym and quotes[sym]
  local S = curPrice()
  modeTab(X, 12, "STOCKS", "stock")
  modeTab(X + 12, 12, "OPTIONS", "option")
  local x, w = MX, W - 25
  fill(x, TOP, w, 3, G.panel)
  label(x + 2, TOP, "SYMBOL")
  field("sym", x + 9, TOP, 14, sym or "click to type", sym and G.accent or G.dim)
  chip(x + 24, TOP, " ◄ ", function() cycleSym(-1) end)
  chip(x + 28, TOP, " ► ", function() cycleSym(1) end)
  local chg, pct, col = A.fmtChange(q)
  local rx = x + 34
  if q and q.err then textW(rx, TOP, w - 36, "! " .. q.err, G.bad, G.panel)
  else
    D.segs(rx, TOP, w - 36, { { S and fmtPrice(S) or (sym and "loading..." or "--"), 0xFFFFFF }, { "  " .. chg .. " (" .. pct .. ")", col },
      { q and q.name and ("   " .. q.name) or "", G.dim } }, q and q.low and ("day " .. fmtPrice(q.low) .. " - " .. fmtPrice(q.high)) or "")
  end
  local need, cov = BX.hold()
  local have, h = owned(sym)
  local res = (cov[sym] or 0) * CON
  D.segs(x + 2, TOP + 1, w - 4, { { "YOU OWN ", G.dim },
    { h and (commas(have) .. " shares") or "no shares", h and G.text or G.dim }, { h and (" at " .. fmtPrice(h.avg)) or "", G.dim },
    { res > 0 and string.format("   %s cover %d sold call%s", commas(res), res / CON, res > CON and "s" or "") or "", G.violet },
    { h and ("   " .. commas(max(0, have - res)) .. " free") or "", SK.up } },
    (A.marketOpen(sym or "SPY") and "● market open" or "○ market closed"), G.panel, A.marketOpen(sym or "SPY") and SK.up or G.dim)
  D.segs(x + 2, TOP + 2, w - 4, { { "AVAILABLE ", G.dim }, { money(max(0, pf.cash - need)), G.gold }, { "   savings ", G.dim }, { money(pf.cash), G.text },
    { need > 0 and "   held for short options " or "", G.dim }, { need > 0 and money(need) or "", G.warn } })
end

------------------------------------------------------------ OPTIONS: LEFT
local function drawStrats()
  if not reg then return end                               -- nothing here changes between clicks
  D.panel(LX, CY, LW, BOT - CY + 1, "STRATEGY", G.gold)
  local y = CY + 1
  for i, s in ipairs(STRATS) do
    if s.h then
      if i > 1 then y = y + 1 end
      textW(LX + 1, y, LW - 2, s.h, G.dim, G.panel)
    else
      local on = tk.strat == s.id
      textW(LX + 1, y, LW - 2, (on and "► " or "  ") .. s.n, on and G.dark or G.text, on and G.gold or G.alt)
      A.region(LX, y, LW, 1, act(function()
        setStrat(s.id)
        tk.focus, tk.input = tk.sym and "leg1" or "sym", ""
      end))
    end
    y = y + 1
  end
end

------------------------------------------------------------ OPTIONS: ORDER
local function drawLeg(i, y, p)
  local l, x = tk.legs[i], MX + 2
  local cust = tk.strat == "custom"
  if cust and #tk.legs > 1 then
    chip(x, y, "x", function() table.remove(tk.legs, i); tk.auto = false end, G.track, G.bad)
  else text(x, y, tostring(i), G.dim, G.panel) end
  chip(x + 2, y, l.s > 0 and " BUY  " or " SELL ", function()
    customize(); l.s = -l.s; tk.msg = nil
  end, l.s > 0 and GREEN or RED, 0xFFFFFF)
  if cust or l.q > 1 then
    chip(x + 9, y, " x" .. l.q .. " ", function() customize(); l.q = l.q % 4 + 1; tk.msg = nil end)
  else textW(x + 9, y, 4, "", nil, G.panel) end
  chip(x + 14, y, l.t == "C" and " CALL " or " PUT  ", function()
    customize(); l.t = l.t == "C" and "P" or "C"; tk.msg = nil
  end, nil, l.t == "C" and SK.up or SK.down)
  local function move(d) return function() if l.k then tk.msg = nil; setLeg(i, stepK(l.k, d)) end end end
  chip(x + 21, y, " ◄ ", move(-1))
  field("leg" .. i, x + 25, y, 10, fmtK(l.k))
  chip(x + 36, y, " ► ", move(1))
  if p then
    textW(x + 39, y, 6, fmtOpt(p.bid), l.s < 0 and G.gold or G.dim, G.panel, "right")
    textW(x + 45, y, 7, fmtOpt(p.ask), l.s > 0 and G.gold or G.dim, G.panel, "right")
    textW(x + 52, y, 6, string.format("%+.2f", p.d), G.dim, G.panel, "right")
  else textW(x + 39, y, 19, "", nil, G.panel) end
end

local function drawOrder(P)
  local x, y, w = MX + 2, CY, MW - 4
  local st, sym = strat(), tk.sym
  if reg then
    D.panel(MX, CY, MW, BOT - CY + 1, stratName():upper() .. (sym and (" · " .. sym) or ""), G.accent,
      #tk.legs == 1 and "1 leg" or (#tk.legs .. " legs, one order"))
    label(x, y + 4, "EXPIRES")
    textW(x, y + 7, w, "  ACTION      TYPE      STRIKE            BID    ASK DELTA", G.dim, G.panel)
  end
  local dl = A.wrapText(st.d, w, 2)
  for i = 1, 2 do textW(x, y + i, w, dl[i] or "", G.dim, G.panel) end
  local exp, ei, exps = curExp()
  local cx = x + 9
  for i, e in ipairs(exps) do
    cx = chip(cx, y + 4, " " .. expStr(e) .. " ", function()
      tk.exp, tk.msg = e, nil
      if tk.auto then suggest() end
    end, i == ei and G.accent or nil, i == ei and G.dark or nil)
  end
  local days = (exp - now()) / 86400
  local e, src = sym and OF.chains[sym .. "@" .. OF.dateOf(exp)], ""
  local yh = 0
  for _, p in ipairs(P.legs) do if p.src ~= "formula" then yh = yh + 1 end end
  if yh > 0 then src = yh == #tk.legs and "Yahoo prices" or (yh .. " of " .. #tk.legs .. " prices from Yahoo")
  elseif CFG.OPTION_REAL_PRICES == false then src = "formula prices (Yahoo off)"
  elseif e and e.pending then src = "formula prices, asking Yahoo..."
  elseif (e and e.err) or OF.status then src = "formula prices, " .. tostring((e and e.err) or OF.status)
  else src = "formula prices" end
  D.segs(x, y + 5, w, { { "         Friday 4 PM ET, ", G.dim }, { days < 1 and (floor(days * 24) .. " hours left") or (floor(days + 0.5) .. " days left"), G.text } },
    src, G.panel, yh > 0 and SK.up or G.dim)
  -- legs
  for i in ipairs(tk.legs) do drawLeg(i, y + 7 + i * 2 - 1, P.legs[i]) end
  local ny = y + 7 + #tk.legs * 2 + 1
  if st.shares and sym then
    if (P.short or 0) > 0 then
      D.segs(x, ny, w, { { "+ ", G.dim }, { tk.buySh and " BUY  " or " NEED ", 0xFFFFFF },
        { string.format("  %s more %s shares (%s)", commas(P.short), sym, P.S and money(P.short * P.S) or "--"), G.warn } })
      chip(x + 2, ny + 2, tk.buySh and " ● Buying them in this order " or " Buy missing shares ", function() tk.buySh = not tk.buySh; tk.msg = nil end, tk.buySh and GREEN or nil)
    else
      D.segs(x, ny, w, { { "+ ", G.dim }, { commas(CON * tk.oqty) .. " of your " .. sym .. " shares", SK.up }, { "  you keep them unless the call ends in the money", G.dim } })
      if st.id == "pput" then D.segs(x, ny, w, { { "+ ", G.dim }, { commas(CON * tk.oqty) .. " of your " .. sym .. " shares", SK.up }, { "  are insured", G.dim } }) end
    end
  elseif tk.strat == "custom" and #tk.legs < 4 then
    chip(x, ny, " + Add a leg ", function()
      tk.legs[#tk.legs + 1] = { s = -1, t = "C", q = 1, off = 0.5 * #tk.legs }
      tk.msg = nil
      suggest(true)
      local new, clash = tk.legs[#tk.legs], false
      for _ = 1, 8 do                          -- not a strike that is already in the order
        clash = false
        for i = 1, #tk.legs - 1 do if tk.legs[i].t == new.t and tk.legs[i].k == new.k then clash = true end end
        if not clash or not new.k then break end
        new.k = stepK(new.k, 1)
      end
      tk.auto = false
      tk.focus, tk.input = "leg" .. #tk.legs, ""
    end)
  elseif tk.strat == "custom" then textW(x, ny, w, "", nil, G.panel) end
  -- quantity
  local qy = CY + 16
  label(x, qy, "CONTRACTS")
  field("oqty", x + 11, qy, 8, commas(tk.oqty))
  cx = x + 21
  for _, d in ipairs({ -10, -1, 1, 10 }) do
    cx = chip(cx, qy, string.format(" %+d ", d), function() tk.oqty = max(1, min(9999, tk.oqty + d)); tk.msg = nil end)
  end
  chip(cx, qy, " Max ", function() tk.oqty = maxContracts(); tk.msg = nil end)
  rule(qy + 1)
  -- the numbers
  local sy, hw = qy + 2, floor(w / 2)
  local x2 = x + hw + 1
  if P.net then
    local pay = P.cost > 0
    stat(x, sy, hw, pay and "YOU PAY" or "YOU GET", money(abs(P.cost)), pay and G.gold or SK.up)
    stat(x2, sy, hw - 1, "PER SHARE", fmtOpt(abs(P.net)) .. (pay and " debit" or " credit"))
    stat(x, sy + 1, hw, "MAX PROFIT", P.maxP and money(P.maxP) or "unlimited", (P.maxP or 1) > 0 and SK.up or SK.down)
    stat(x2, sy + 1, hw - 1, "MAX LOSS", P.maxL and money(-min(0, P.maxL)) or "unlimited", SK.down)
    local be = {}
    for i, b in ipairs(P.be) do if i <= 2 then be[i] = fmtPrice(b) end end
    stat(x, sy + 2, hw, "BREAK-EVEN", #be > 0 and table.concat(be, " / ") or "none")
    stat(x2, sy + 2, hw - 1, "WIN CHANCE", string.format("about %d%%", floor(P.pop * 100 + 0.5)))
    stat(x, sy + 3, hw, "ON HOLD", signedMoney(P.hold), P.hold > 0.005 and G.warn or G.dim)
    stat(x2, sy + 3, hw - 1, "LEFT TO USE", money(P.left), P.left < 0 and G.bad or G.text)
    if P.buy > 0 then stat(x, sy + 4, w, "PLUS SHARES", commas(P.buy) .. " " .. sym .. " for " .. money(P.buy * P.S), G.gold)
    elseif st.shares and P.short > 0 then stat(x, sy + 4, w, "COVERED BY", "nothing yet: " .. commas(P.short) .. " more shares needed", G.warn)
    elseif P.cov > 0 then stat(x, sy + 4, w, "COVERED BY", commas(P.cov * CON) .. " " .. sym .. " shares, kept aside until you close it", G.violet)
    else stat(x, sy + 4, w, "COVERED BY", P.hold > 0.005 and "your savings" or "nothing needed", G.dim) end
    D.segs(x, sy + 5, w, { { fit("GREEKS", 12), G.dim }, { string.format("Δ %+.1f   Γ %+.2f   ", P.d, P.g), G.text },
      { "Θ " .. signedMoney(P.th), P.th < 0 and SK.down or SK.up }, { " a day", G.dim } })
  else for i = 0, 5 do textW(x, sy + i, w, "", nil, G.panel) end end
  -- buttons
  local by = sy + 7
  big(x, by, 34, "PLACE ORDER   (Enter)", place, (P.net or 0) > 0 and GREEN or 0x1F4A6A, P.err ~= nil)
  big(x + 35, by, 12, "Swap sides", function()
    if st.shares then return say("A " .. st.n:lower() .. " only works one way round.") end
    for _, l in ipairs(tk.legs) do l.s = -l.s end
    if tk.strat ~= "single" and tk.strat ~= "custom" then tk.flip = not tk.flip end
    tk.msg = nil
  end, G.button, st.shares)
  big(x + 48, by, 10, "Suggest", function() tk.auto, tk.msg = true, nil; suggest() end, G.button)
  local hint = P.err
  if not hint and tk.focus and tostring(tk.focus):find("^leg") and not tk.msg then
    hint = #tk.legs > 1 and "Type the strikes with a space between them, then press Enter to place the order." or "Type the strike, then press Enter to place the order."
  end
  if not hint and P.maxP and P.maxP <= 0 then hint = "At these prices this order can't make money. Try other strikes or a later date." end
  message(by + 4, BOT - by - 3, hint)
end

---------------------------------------------------------------- PROFIT CHART
local function drawPayoff(P)
  local x, y, w, h = RX, CY, RW, 15
  if reg then D.panel(x, y, w, h, "PROFIT / LOSS", G.gold, "by the stock's price") end
  if not P.net then
    fill(x, y + 1, w, h - 1, G.panel)
    textW(x, y + 6, w, "Fill in the legs to see the chart.", G.dim, G.panel, "center")
    return
  end
  local lw, rows = 9, h - 5
  local cw, ph = w - lw - 2, rows * 2
  local S, k = P.S, CON * P.n
  local em = S * P.iv * math.sqrt(max(P.T, 1 / 365))
  local pad = max(em * 1.2, (P.kmax - P.kmin) * 0.4, S * 0.01)
  local x0, x1 = max(0, min(S, P.kmin) - pad), max(S, P.kmax) + pad
  local function px(c) return x0 + (x1 - x0) * (c - 1) / (cw - 1) end
  local v, t, lo, hi = {}, {}, 0, 0
  for c = 1, cw do
    local p = px(c)
    v[c] = P.at(p) * k
    lo, hi = min(lo, v[c]), max(hi, v[c])
    if c % 2 == 1 then                       -- value if the price moved there today
      local n = P.sh * (p - S) - P.net
      for i, l in ipairs(tk.legs) do n = n + l.s * l.q * A.blackScholes(p, l.k, P.T, P.r, P.legs[i].v, l.t == "C") end
      t[c] = n * k
      lo, hi = min(lo, t[c]), max(hi, t[c])
    end
  end
  local m = max((hi - lo) * 0.06, 0.01)
  lo, hi = lo - m, hi + m
  local function py(a) return max(1, min(ph, ph - floor((a - lo) / (hi - lo) * (ph - 1) + 0.5))) end
  local cv, zero = A.newCanvas(cw, ph, G.panel), py(0)
  local ga, ra = lerp(SK.up, G.panel, 0.72), lerp(SK.down, G.panel, 0.72)
  local sc = max(1, min(cw, 1 + floor((S - x0) / (x1 - x0) * (cw - 1) + 0.5)))
  for c = 1, cw do
    local yy = py(v[c])
    for r = min(yy, zero), max(yy, zero) do A.cset(cv, c, r, v[c] >= 0 and ga or ra) end
  end
  for c = 1, cw, 2 do A.cset(cv, c, zero, G.axis) end
  for r = 1, ph, 2 do A.cset(cv, sc, r, G.accent) end
  for c = 1, cw, 2 do A.cset(cv, c, py(t[c]), G.violet) end
  for c = 2, cw do A.cline(cv, c - 1, py(v[c - 1]), c, py(v[c]), v[c] >= 0 and SK.up or SK.down) end
  A.crender(cv, x + lw + 1, y + 1)
  -- money on the left, prices below
  fill(x, y + 1, lw + 1, rows, G.panel)
  fill(x + w - 1, y + 1, 1, rows, G.panel)
  local function ylab(a, col)
    textW(x, y + 1 + floor((py(a) - 1) / 2), lw, D.shortMoney(a), col, G.panel, "right")
  end
  local mv, Mv = math.huge, -math.huge
  for c = 1, cw do mv, Mv = min(mv, v[c]), max(Mv, v[c]) end
  ylab(mv, mv < 0 and SK.down or SK.up); ylab(Mv, Mv > 0 and SK.up or SK.down)
  if zero > 4 and zero < ph - 3 then ylab(0, G.dim) end
  local items, last = {}, -99
  local ks = {}
  for _, l in ipairs(tk.legs) do ks[#ks + 1] = l.k end
  table.sort(ks)
  for _, K2 in ipairs(ks) do
    local c = 1 + floor((K2 - x0) / (x1 - x0) * (cw - 1) + 0.5)
    local s = fmtK(K2)
    if c - floor(#s / 2) > last + 1 then items[#items + 1] = { c, s }; last = c - floor(#s / 2) + #s end
  end
  fill(x, y + rows + 1, w, 3, G.panel)
  text(x + lw + 1, y + rows + 1, D.labelRow(cw, items), G.text, G.panel)
  D.segs(x + 1, y + rows + 2, w - 2, { { "━ ", SK.up }, { "at expiry   ", G.dim }, { "━ ", G.violet }, { "if it moves today   ", G.dim },
    { "┆ ", G.accent }, { "price now", G.dim } })
  local a1 = px(1)
  D.segs(x + 1, y + rows + 3, w - 2, { { "from " .. fmtPrice(a1) .. " to " .. fmtPrice(px(cw)), G.dim } },
    string.format("1 typical move = %s", fmtPrice(em)))
end

----------------------------------------------------------------- YOUR OPTIONS
local function drawPositions()
  local pf = A.pf()
  local x, y, w = RX, PY, RW
  local ops = pf.options
  tk.oScroll = max(0, min(tk.oScroll, #ops - PROWS))
  if reg then
    D.panel(x, y, w, BOT - y + 1, "YOUR OPTIONS", G.violet)
    textW(x, y + 1, w, "   QTY CONTRACT                 NOW         P/L", G.dim, G.panel)
  end
  textW(x + 16, y, w - 17, #ops > PROWS and string.format("%d-%d of %d (scroll)", tk.oScroll + 1, tk.oScroll + PROWS, #ops)
    or (#ops > 0 and "click to select" or ""), G.dark, G.violet, "right")
  for r = 1, PROWS do
    local o, ry = ops[r + tk.oScroll], y + 1 + r
    if o then
      local q, on = quotes[o.sym], tk.marks[o]
      local b = on and G.button or (r % 2 == 0 and G.alt or G.panel)
      local mid = q and q.price and OF.price(o.sym, o.otype, o.K, o.exp, q.price)
      local pl = mid and (mid - o.paid) * CON * o.qty
      textW(x, ry, 2, on and "►" or " ", G.accent, b)
      textW(x + 2, ry, 4, string.format("%+d", o.qty), o.qty > 0 and SK.up or SK.down, b, "right")
      textW(x + 6, ry, 23, string.format(" %s %s %s %s", o.sym, fmtK(o.K), word(o.otype), expStr(o.exp)), G.text, b)
      textW(x + 29, ry, 9, mid and fmtOpt(mid) or "--", G.text, b, "right")
      textW(x + 38, ry, 13, signedMoney(pl), plColor(pl), b, "right")
      textW(x + 51, ry, w - 51, "", nil, b)
    else fill(x, ry, w, 1, G.panel) end
    if reg then A.region(x, ry, w, 1, act(function()
      local p = A.pf().options[r + tk.oScroll]
      if p then tk.marks[p] = (not tk.marks[p]) or nil; tk.cq, tk.msg = nil, nil end
    end)) end
  end
  if #ops == 0 then textW(x, y + 4, w, "Options you open are listed here.", G.dim, G.panel, "center") end
  local C = closePlan()
  local n, by = #C.list, BOT - 4
  fill(x, by, w, 5, G.panel)
  if n == 0 then
    textW(x + 1, by, w - 2, #ops > 0 and "Select one, or every leg of a spread, to close." or "", G.dim, G.panel)
    big(x + 1, BOT - 2, w - 2, "CLOSE", closeMarked, OFF, true)
    return
  end
  local o = C.list[1].o
  D.segs(x + 1, by, w - 2, { { n == 1 and "1 selected  " or (n .. " legs selected  "), G.text },
    { C.cash >= 0 and "you get " or "you pay ", G.dim }, { money(abs(C.cash)), G.gold } }, signedMoney(C.pl), G.panel, plColor(C.pl))
  local cx = x + 1
  if C.most > 1 then                         -- how many contracts (of each leg)
    local cur = min(tk.cq or C.most, C.most)
    cx = chip(cx, by + 1, " - ", function() tk.cq, tk.msg = max(1, cur - 1), nil end)
    local s = (n > 1 and "up to " or "") .. cur .. (n > 1 and " each" or " of " .. C.most)
    textW(cx, by + 1, 13, s, G.accent, G.panel, "center")
    cx = chip(cx + 14, by + 1, " + ", function() tk.cq, tk.msg = min(C.most, cur + 1), nil end)
  end
  cx = chip(cx, by + 1, " All " .. o.sym .. " " .. expStr(o.exp) .. " ", function()
    for _, p in ipairs(A.pf().options) do if p.sym == o.sym and p.exp == o.exp then tk.marks[p] = true end end
    tk.cq, tk.msg = nil, nil
  end)
  chip(cx, by + 1, " None ", function() tk.marks, tk.cq, tk.msg = {}, nil, nil end)
  big(x + 1, BOT - 2, w - 2, n > 1 and ("CLOSE " .. n .. " LEGS TOGETHER") or (o.qty > 0 and "SELL TO CLOSE" or "BUY TO CLOSE"),
    closeMarked, C.cash >= 0 and RED or GREEN, C.err ~= nil)
end

------------------------------------------------------------------- STOCKS
local function drawTickers()
  if reg then D.panel(LX, CY, LW, BOT - CY + 1, "TICKERS", G.gold, "watchlist") end
  local list, seen = {}, {}
  for _, s in ipairs(stocks.tickers) do list[#list + 1] = s; seen[s] = true end
  for _, s in ipairs(A.holdSyms()) do if not seen[s] then list[#list + 1] = s end end
  local room = BOT - CY - 1
  local gap = #list * 2 <= room and 2 or 1
  for i = 1, min(#list, room) do
    local s, y = list[i], CY + 2 + (i - 1) * gap
    local q, on = quotes[s], s == tk.sym
    local b = on and G.button or G.alt
    local _, pct, col = A.fmtChange(q)
    textW(LX + 1, y, 8, (on and "►" or " ") .. s, G.accent, b)
    textW(LX + 9, y, 7, q and q.price and (q.price < 10000 and fmtPrice(q.price) or commas(q.price)) or "--", G.text, b, "right")
    textW(LX + 16, y, 7, q and q.prev and q.price and string.format("%+.1f%%", (q.price / q.prev - 1) * 100) or "--", col, b, "right")
    if reg then A.region(LX, y, LW, 1, act(function() BX.setSym(s) end)) end
  end
  if #list == 0 then textW(LX, CY + 3, LW, "watchlist is empty", G.dim, G.panel, "center") end
end

local function drawStockOrder()
  local pf, sym, S = A.pf(), tk.sym, curPrice()
  local x, y, w = MX + 2, CY, MW - 4
  local hw = floor(w / 2)
  local x2 = x + hw + 1
  if reg then D.panel(MX, CY, MW, BOT - CY + 1, "STOCK ORDER" .. (sym and (" · " .. sym) or ""), G.accent, "fills at the latest price") end
  local have, h = owned(sym)
  local need, cov = BX.hold()
  local res = (cov[sym] or 0) * CON
  local avail = max(0, pf.cash - need)
  stat(x, y + 2, hw, "YOU OWN", h and commas(have) or "none", h and G.text or G.dim)
  stat(x2, y + 2, hw - 1, "AVG COST", h and fmtPrice(h.avg) or "--")
  stat(x, y + 3, hw, "WORTH", h and S and money(have * S) or "--")
  local pl = h and S and (S - h.avg) * have
  stat(x2, y + 3, hw - 1, "PROFIT/LOSS", signedMoney(pl), plColor(pl))
  stat(x, y + 4, w, "CAN SELL", h and (commas(max(0, have - res)) .. (res > 0 and ("  (" .. commas(res) .. " cover calls you sold)") or "")) or "--", res > 0 and G.violet or G.text)
  rule(y + 5)
  label(x, y + 7, "SHARES")
  field("qty", x + 12, y + 7, 12, commas(tk.qty))
  label(x + 27, y + 7, "OR SPEND $")
  field("spend", x + 39, y + 7, 14, S and commas(tk.qty * S) or "--", G.dim)
  local cx = x + 12
  for _, d in ipairs({ -100, -10, -1, 1, 10, 100 }) do
    cx = chip(cx, y + 9, string.format(" %+d ", d), function() tk.qty, tk.msg = max(0, tk.qty + d), nil end)
  end
  local function some(f) return function() tk.msg = nil; if S and S > 0 then tk.qty = floor(avail * f / S) end end end
  label(x, y + 11, "BUY WITH")
  cx = chip(x + 12, y + 11, " 10% ", some(0.1))
  cx = chip(cx, y + 11, " 25% ", some(0.25))
  cx = chip(cx, y + 11, " 50% ", some(0.5))
  cx = chip(cx, y + 11, " Max buy ", some(1))
  label(x, y + 13, "SELL")
  cx = chip(x + 12, y + 13, " Half ", function() tk.qty, tk.msg = floor((have - res) / 2), nil end)
  cx = chip(cx, y + 13, " All free shares ", function() tk.qty, tk.msg = max(0, floor(have - res)), nil end)
  cx = chip(cx, y + 13, " Clear ", function() tk.qty, tk.msg = 0, nil end)
  rule(y + 14)
  local n = tk.qty
  local cost = S and S * n
  stat(x, y + 16, hw, "ORDER VALUE", cost and money(cost) or "--", G.gold)
  stat(x2, y + 16, hw - 1, "AVAILABLE", money(avail))
  stat(x, y + 17, hw, "IF YOU BUY", cost and n > 0 and ((commas(have + n)) .. " sh at " .. fmtPrice(((h and h.avg or 0) * have + cost) / (have + n))) or "--")
  stat(x2, y + 17, hw - 1, "LEFT TO USE", cost and n > 0 and money(avail - cost) or "--", cost and cost > avail and G.bad or G.text)
  local can = h and S and n > 0 and n <= have - res
  stat(x, y + 18, hw, "IF YOU SELL", can and (commas(have - n) .. " sh left") or "--")
  local spl = can and (S - h.avg) * n or nil
  stat(x2, y + 18, hw - 1, "PROFIT/LOSS", signedMoney(spl), plColor(spl))
  big(x, y + 20, 28, "BUY", buyStock, GREEN, not (cost and n > 0 and cost <= avail))
  big(x + 30, y + 20, 28, "SELL", sellStock, RED, not can)
  local lots = floor(max(0, have - res) / CON)
  if lots > 0 then
    chip(x, y + 24, string.format(" Sell %s covered call%s on these shares ► ", lots == 1 and "a" or commas(lots), lots == 1 and "" or "s"), function()
      tk.mode = "option"
      setStrat("ccall")
      tk.oqty = lots
      tk.focus, tk.input = "leg1", ""
    end)
  else textW(x, y + 24, w, "", nil, G.panel) end
  message(y + 26, BOT - y - 25, not S and sym and ("Waiting for the price of " .. sym .. "...") or nil)
end

local function drawDay()
  local x, y, w, h, sym = RX, CY, RW, 15, tk.sym
  local q = sym and quotes[sym]
  if reg then D.panel(x, y, w, h, "TODAY" .. (sym and (" · " .. sym) or ""), G.gold) end
  local hist = sym and stocks.history[sym]
  local info, i0, ds, n
  if hist then
    n = A.count(hist)
    i0, ds = A.rangeStart(hist, 1)
    local d = q and q.price and q.prev and q.price < q.prev
    info = D.chart(x + 1, y + 1, w - 2, h - 3, hist, i0, n, { color = d and SK.down or SK.up, prev = q and q.prev, days = ds,
      labelW = 9, area = true })
  end
  if not info then
    fill(x, y + 1, w, h - 1, G.panel)
    textW(x, y + 6, w, "Add it to the watchlist (box above)", G.dim, G.panel, "center")
    textW(x, y + 7, w, "to get a price chart.", G.dim, G.panel, "center")
    return
  end
  fill(x, y + h - 2, w, 2, G.panel)
  text(x + 10, y + h - 2, A.dateLabels(info, hist, i0, n, ds, w - 11), G.dim, G.panel)
  D.segs(x + 1, y + h - 1, w - 2, { { "- - ", SK.prevLine }, { "yesterday's close", G.dim } })
end

local function drawMine()
  local x, y, w, rows = RX, PY, RW, BOT - PY - 1
  local syms, pf = A.holdSyms(), A.pf()
  tk.hScroll = max(0, min(tk.hScroll, #syms - rows))
  if reg then
    D.panel(x, y, w, BOT - y + 1, "YOUR STOCKS", G.violet)
    textW(x, y + 1, w, "  SYMBOL      SHARES      LAST           P/L", G.dim, G.panel)
  end
  textW(x + 16, y, w - 17, #syms > rows and string.format("%d-%d of %d (scroll)", tk.hScroll + 1, tk.hScroll + rows, #syms)
    or (#syms > 0 and "click to load" or ""), G.dark, G.violet, "right")
  for r = 1, rows do
    local s, ry = syms[r + tk.hScroll], y + 1 + r
    if s then
      local h, q, on = pf.stocks[s], quotes[s], s == tk.sym
      local b = on and G.button or (r % 2 == 0 and G.alt or G.panel)
      local pl = q and q.price and (q.price - h.avg) * h.sh
      textW(x, ry, 11, (on and "► " or "  ") .. s, G.accent, b)
      textW(x + 11, ry, 9, commas(h.sh), G.text, b, "right")
      textW(x + 20, ry, 10, q and fmtPrice(q.price) or "--", G.text, b, "right")
      textW(x + 30, ry, 14, signedMoney(pl), plColor(pl), b, "right")
      textW(x + 44, ry, w - 44, pl and h.avg > 0 and string.format("%+.1f%% ", (q.price / h.avg - 1) * 100) or "", plColor(pl), b, "right")
    else fill(x, ry, w, 1, G.panel) end
    if reg then A.region(x, ry, w, 1, act(function()
      local p = A.holdSyms()[r + tk.hScroll]
      if p then BX.setSym(p); tk.qty = max(0, floor(owned(p) - reserved(p))) end
    end)) end
  end
  if #syms == 0 then textW(x, y + 5, w, "Stocks you buy are listed here.", G.dim, G.panel, "center") end
end

----------------------------------------------------------------- THE TAB
local function draw(full)
  reg, lit = full and true or false, false
  if not tk.legs then setStrat(tk.strat) end
  if tk.mode == "option" then
    OF.ensure(tk.sym, (curExp()))
    -- strikes follow the price and Yahoo's list until you change one
    if tk.auto and not (tk.focus and tk.input ~= "") then suggest() else suggest(true) end
  end
  if full then
    for k in pairs(FIELDS) do FIELDS[k] = nil end
    fill(X - 1, TOP, W + 2, BOT - TOP + 1, G.bg)
  end
  drawBar()
  if tk.mode == "option" then
    local P = preview(tk.oqty)
    drawStrats()
    drawOrder(P)
    drawPayoff(P)
    drawPositions()
  else
    drawTickers()
    drawStockOrder()
    drawDay()
    drawMine()
  end
  if full and not lit then tk.flash = nil end    -- that control isn't there any more
  reg = false
end

return {
  taxes = true,                             -- profits are reported for the tax bill (Lymanos 3.3)
  draw = draw,
  key = key,
  blur = commit,
  scroll = function(x, y, d)
    if x < RX or y < PY then return end
    if tk.mode == "option" then tk.oScroll = tk.oScroll - d; drawPositions()
    else tk.hScroll = tk.hScroll - d; drawMine() end
  end,
}
