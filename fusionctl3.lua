--[[
  fusionctl.lua - Fusion Reactor "bouncer" + AE2 level maintainer
  for GTNH / OpenComputers

  TAB 1  REACTOR
    * Reads the Fusion Control Computer through an Adapter (gt_machine)
    * Shows the internal energy buffer as a battery (same look as lscfuel)
    * BUFFER CHECK: the program never switches the reactor off for power.
      Instead it waits to REQUEST its next craft from AE until the buffer
      holds that rule's start EU (from NEI) + 5,000,000 EU (editable), or a
      % of the full buffer for rules without a start EU.
    * While a recipe runs and the buffer is falling, it judges the buffer
      the reactor will have when that recipe ends
    * Notices when something else shuts the reactor down (power fail or a
      mallet). AUTO-RECOVER turns it back on once the buffer is ready.
    * HOLD button keeps the reactor off
    * NOTE: player crafts are not held back by the buffer check

  TAB 2  LEVEL MAINTAIN
    * Rules: item or fluid, start below / fill up to, produce this amount,
      priority (1 = most important), fusion start EU. Saved to
      /home/fusionctl.cfg
    * One program craft at a time, on the crafting CPU named "Fusion"
    * A higher-priority rule that runs low PAUSES the running lower one.
      OpenComputers can't suspend AE jobs, so "pause" = the job is cancelled
      (AE returns everything to storage) and the rest is requested again
      once the higher one is done.
    * Player crafts that use the fusion pause all program crafts until the
      fusion part of them is done
    * A higher-priority rule pauses the running craft at once, but is only
      requested once the buffer is ready for it

  Run with:  fusionctl     (saved as /home/bin/fusionctl.lua)
  Quit with: Q             Switch tabs: click them, or the Tab key
]]

local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local term          = require("term")
local unicode       = require("unicode")
local serialization = require("serialization")

----------------------------------------------------------------
-- CONFIG  (edit this section)
----------------------------------------------------------------
local config = {
  -- Fusion Control Computer (Adapter touching it). nil = auto-detect.
  fusionAddress      = nil,
  fusionNamePatterns = { "fusion" },     -- matched against getName()
  pollInterval       = 0.5,   -- seconds between buffer reads
  frameInterval      = 0.25,  -- seconds between screen frames
  slowReadInterval   = 5,     -- seconds between sensor-text / buffer-size reads

  -- Starting values for the on-screen settings (saved once changed there)
  fallbackPct  = 99,     -- buffer % needed before requesting a rule with no start EU
  marginEU     = 5000000, -- extra EU on top of a rule's start EU
  autoRecover  = true,   -- turn the reactor back on after a power fail once recharged
  playerMode   = "fusion", -- "fusion" = only player crafts that use the fusion pause
                           -- the program, "any" = every player craft does

  -- The fusion tops its buffer up in chunks, so it never reaches exactly
  -- 100%. A request never waits for more than this % of the buffer.
  reachablePct = 99.5,
  predictive   = true,   -- while a recipe runs, judge the buffer it will have at recipe end

  -- What happens to the reactor when this program quits or crashes:
  --   "off"  = switch it off
  --   "hold" = leave it as it is
  onExit = "hold",

  -- AE2: Adapter on an ME Interface (or ME Controller). nil = auto-detect.
  meAddress     = nil,
  aeInterval    = 5,       -- seconds between AE reads / crafting decisions
  -- Name of the crafting CPU the program crafts on (name one of its crafting
  -- blocks in an anvil). Busy CPUs with other names = player crafts.
  programCpu    = "Fusion",
  -- Extra things the fusion makes (exact AE names) besides your rules. A
  -- player craft that needs any of these counts as "using the fusion".
  fusionProducts = {
    -- "Helium Plasma", "Molten Naquadria",
  },
  failCooldown  = 60,      -- seconds before retrying a rule AE refused
  startGrace    = 30,      -- seconds a new craft may take to appear on the CPU

  saveFile = "/home/fusionctl.cfg",

  -- Optional Wireless Network Card: broadcasts buffer + ready state for
  -- graph/log programs on other computers (port must not clash with yours)
  wireless          = true,
  wirelessPort      = 4050,
  wirelessStrength  = 400,
  broadcastInterval = 5,

  resolution = { 120, 40 },   -- needs a tier 3 GPU + screen

  colors = {
    background = 0x0B0F14,
    border     = 0x2A3A5A,
    text       = 0xD8DCF0,
    dim        = 0x7F8AA8,
    accent     = 0x00B7FF,
    good       = 0x3FD068,
    warn       = 0xF0C030,
    bad        = 0xF05050,
    purple     = 0xC080FF,
    barBg      = 0x1A2230,
    fieldBg    = 0x1F3F5F,
    gradLow    = 0xE03030,
    gradMid    = 0xF0A020,
    gradHigh   = 0x30D060,
  },
}

----------------------------------------------------------------
-- HELPERS
----------------------------------------------------------------
local C = config.colors
local gpu = component.gpu
local W, H = 120, 40

local function try(proxy, method, ...)
  if not proxy then return nil end
  local okI, fn = pcall(function() return proxy[method] end)
  if not okI or not fn then return nil end
  local ok, result = pcall(fn, ...)
  if ok then return result end
  return nil
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function lc(s) return tostring(s or ""):lower() end

local function commas(n)
  local s = string.format("%.0f", n or 0)
  local neg = s:sub(1, 1) == "-"
  if neg then s = s:sub(2) end
  local r = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  r = r:gsub("^,", "")
  return (neg and "-" or "") .. r
end

-- 1234567 -> "1.23M"
local function short(n)
  if not n then return "n/a" end
  local a = math.abs(n)
  if a >= 1e12 then return string.format("%.2fT", n / 1e12)
  elseif a >= 1e9 then return string.format("%.2fG", n / 1e9)
  elseif a >= 1e6 then return string.format("%.2fM", n / 1e6)
  elseif a >= 1e4 then return string.format("%.1fk", n / 1e3) end
  return string.format("%.0f", n)
end

-- "64k" / "1.5M" / "2g" / "10,000" -> number
local function parseNum(s)
  s = lc(s):gsub("[,%s_]", "")
  local n, suf = s:match("^(%d+%.?%d*)([kmgt]?)$")
  if not n then return nil end
  local mul = ({ k = 1e3, m = 1e6, g = 1e9, t = 1e12 })[suf] or 1
  return math.floor(tonumber(n) * mul + 0.5)
end

local function fmtUptime(s)
  s = math.floor(s)
  return string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60)
end

local function fmtDur(s)
  if not s or s ~= s or s == math.huge or s < 0 then return "--:--" end
  s = math.floor(s)
  if s >= 3600 then
    return string.format("%d:%02d:%02d", math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60)
  end
  return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local function rgb(c) return math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256 end

local function mix(c1, c2, t)
  t = clamp(t, 0, 1)
  local r1, g1, b1 = rgb(c1)
  local r2, g2, b2 = rgb(c2)
  return math.floor(r1 + (r2 - r1) * t + 0.5) * 65536
       + math.floor(g1 + (g2 - g1) * t + 0.5) * 256
       + math.floor(b1 + (b2 - b1) * t + 0.5)
end

local function gradient(t)
  t = clamp(t, 0, 1)
  if t < 0.5 then return mix(C.gradLow, C.gradMid, t / 0.5) end
  return mix(C.gradMid, C.gradHigh, (t - 0.5) / 0.5)
end

local function stripCodes(s) return (tostring(s):gsub("\194\167.", "")) end

-- "12,345,678" / "12 345 678" -> "12345678" so numbers can be read
local function normNums(s)
  s = s:gsub("\194\160", " "):gsub("\226\128\175", " ")
  local prev
  repeat prev = s; s = s:gsub("(%d)[ ,']+(%d%d%d)", "%1%2") until s == prev
  return s
end

local function numbersIn(s)
  local t = {}
  for n in normNums(s):gmatch("%d+%.?%d*") do t[#t + 1] = tonumber(n) end
  return t
end

----------------------------------------------------------------
-- SAVED SETTINGS + RULES
----------------------------------------------------------------
-- rule = { name=, kind="item"|"fluid", low=, target=, batch=, prio=,
--          startEU= (nil = unknown), enabled=, craftLabel= (found pattern name) }
local S = {
  fallbackPct = config.fallbackPct,
  marginEU    = config.marginEU,
  autoRecover = config.autoRecover,
  playerMode  = config.playerMode,
  lmEnabled   = true,
  held        = false,
  rules       = {},
}

local function save()
  local f = io.open(config.saveFile, "w")
  if not f then return false end
  f:write(serialization.serialize(S))
  f:close()
  return true
end

local function loadSettings()
  local f = io.open(config.saveFile, "r")
  if not f then return end
  local txt = f:read("*a")
  f:close()
  local ok, t = pcall(serialization.unserialize, txt)
  if ok and type(t) == "table" then
    for k, v in pairs(t) do S[k] = v end
  end
  if type(S.rules) ~= "table" then S.rules = {} end
end
loadSettings()

-- runtime info per rule (not saved)
local RTS = setmetatable({}, { __mode = "k" })
local function RT(r)
  local t = RTS[r]
  if not t then t = {}; RTS[r] = t end
  return t
end

local function sortedRules()
  local list = {}
  for i, r in ipairs(S.rules) do list[i] = r end
  table.sort(list, function(a, b)
    if a.prio ~= b.prio then return a.prio < b.prio end
    return lc(a.name) < lc(b.name)
  end)
  return list
end

local function unit(r) return r and r.kind == "fluid" and " L" or "" end

----------------------------------------------------------------
-- STATE
----------------------------------------------------------------
local state = {
  fusion = nil,          -- { proxy=, address= }
  me = nil,
  data = nil,            -- last reactor reading
  slow = {},             -- slow reads (name, size, sensor text)
  lastSlow = -math.huge,
  lastReactor = -math.huge,
  rate = nil,            -- buffer change, EU per tick (smoothed)
  lastStored = nil, lastT = nil,
  req = nil, reqSrc = "-", reqWarn = false,
  door = nil,            -- true = buffer ready for the next request
  waitRule = nil,        -- rule whose request is waiting for the buffer
  restartOk = false,     -- RESTART clicked: turn on once the buffer is ready
  weSet = nil,           -- what we last told the reactor
  extOff = false,        -- shut down by something else
  extCount = 0, extLast = nil,
  reason = "starting...",
  lastAction = "none yet",
  job = nil,             -- { rule=, amount=, status=, started=, seenBusy=, cancelling= }
  tab = "reactor",
  edit = nil,            -- reactor tab inline edit { key=, buf= }
  form = nil,            -- rule editor
  log = {},
}

local ae = { ok = false, err = "not read yet", progCpu = nil, players = {}, at = nil }

local function stamp() return "[" .. fmtUptime(computer.uptime()) .. "] " end

local function addLog(text, color)
  table.insert(state.log, 1, { t = stamp() .. text, c = color or C.text })
  if #state.log > 30 then table.remove(state.log) end
end

----------------------------------------------------------------
-- COMPONENTS
----------------------------------------------------------------
local function findFusion()
  if config.fusionAddress then
    local a = component.get(config.fusionAddress)
    if a then return { proxy = component.proxy(a), address = a } end
    return nil
  end
  for a in component.list("gt_machine") do
    local p = component.proxy(a)
    local name = lc(try(p, "getName"))
    for _, pat in ipairs(config.fusionNamePatterns) do
      if name:find(pat, 1, true) then return { proxy = p, address = a } end
    end
  end
  return nil
end

local function findME()
  if config.meAddress then
    local a = component.get(config.meAddress)
    if a then return component.proxy(a) end
    return nil
  end
  for _, t in ipairs({ "me_interface", "me_controller" }) do
    local a = component.list(t)()
    if a then return component.proxy(a) end
  end
  return nil
end

local wlan = nil
if config.wireless then
  for addr in component.list("modem") do
    local m = component.proxy(addr)
    if m.isWireless() then wlan = m; break end
  end
  if wlan then pcall(wlan.setStrength, config.wirelessStrength) end
end

----------------------------------------------------------------
-- REACTOR READING
----------------------------------------------------------------
-- The fusion sensor text looks like (colour codes removed):
--   Fusion Reactor MK 1
--   Power Required: 40,960EU/t
--   Stored Energy: 12,345,678 EU / 160,000,000 EU
--   Plasma Output: 15L/t
local function parseSensor(t, info)
  for i = 1, #info do
    local l = stripCodes(info[i])
    local low = l:lower()
    local n = numbersIn(l)
    if low:find("fusion", 1, true) and low:find("mk", 1, true) then
      t.tier = l:match("[Mm][Kk]%s*([%dIVXivx]+)")
    elseif low:find("eu/t", 1, true) and (low:find("req", 1, true) or low:find("power", 1, true)) then
      t.euReq = n[1]
    elseif low:find("plasma", 1, true) or low:find("l/t", 1, true) then
      t.plasma = n[1]
    elseif #n >= 2 and low:find("eu", 1, true) and l:find("/", 1, true) then
      t.stored, t.capacity = n[1], n[2]
    end
  end
end

local function slowRead(p)
  local s = { name = try(p, "getName"), capacity = tonumber(try(p, "getEUMaxStored")) }
  local info = try(p, "getSensorInformation")
  if type(info) == "table" then
    local t = {}
    parseSensor(t, info)
    s.tier, s.euReq, s.plasma, s.sStored, s.sCap = t.tier, t.euReq, t.plasma, t.stored, t.capacity
  end
  -- the sensor text is what the controller GUI shows, so it wins when present
  if s.sCap and s.sCap > 0 then s.capacity = s.sCap end
  if s.capacity and s.capacity <= 0 then s.capacity = nil end
  if not s.tier and s.name then s.tier = tostring(s.name):match("(%d)%s*$") end
  state.slow = s
  state.lastSlow = computer.uptime()
end

local function readFusion()
  local d = { online = false }
  local p = state.fusion and state.fusion.proxy
  if not p then return d end
  d.stored  = tonumber(try(p, "getEUStored"))
  d.allowed = try(p, "isWorkAllowed")
  d.active  = try(p, "isMachineActive")
  if d.stored == nil and d.allowed == nil and d.active == nil then return d end
  d.online = true
  if d.active then
    d.progress    = tonumber(try(p, "getWorkProgress"))
    d.maxProgress = tonumber(try(p, "getWorkMaxProgress"))
  end
  -- buffer size + sensor text every few seconds; every poll if the sensor
  -- text is the only place the stored EU can be read from
  if d.stored == nil or not state.slow.name
      or computer.uptime() - state.lastSlow >= config.slowReadInterval then
    slowRead(p)
  end
  local s = state.slow
  d.name, d.tier, d.euReq, d.plasma, d.capacity = s.name, s.tier, s.euReq, s.plasma, s.capacity
  if d.stored == nil then d.stored = s.sStored end
  if d.stored and d.capacity and d.capacity > 0 then
    d.percent = clamp(d.stored / d.capacity * 100, 0, 100)
  end
  return d
end

local function setWork(on)
  local p = state.fusion and state.fusion.proxy
  if not p then return false, "reactor not found" end
  if not p.setWorkAllowed then return false, "setWorkAllowed not available" end
  local ok, err = pcall(p.setWorkAllowed, on)
  if ok then state.weSet = on end
  return ok, err
end

----------------------------------------------------------------
-- BUFFER CHECK (runs before everything else)
----------------------------------------------------------------
-- EU the buffer must hold before a craft for rule r is requested
-- (r = nil: nothing waiting, the fallback level is shown for reference)
local function needFor(r, cap)
  local reach = cap * config.reachablePct / 100
  if r and r.startEU and r.startEU > 0 then
    if r.startEU > reach then
      return reach, "#" .. r.prio .. " " .. r.name .. " needs MORE than this buffer can hold!", true
    end
    return math.min(r.startEU + S.marginEU, reach),
      string.format("#%d %s: start %s + %s EU margin", r.prio, r.name, short(r.startEU), short(S.marginEU)), false
  end
  local fb = math.min(cap * clamp(S.fallbackPct, 1, 100) / 100, reach)
  if r then return fb, "#" .. r.prio .. " " .. r.name .. " (no start EU set - fallback %)", false end
  return fb, "no program craft waiting (fallback level shown)", false
end

-- buffer the reactor will have when it is free for the next recipe:
-- while a recipe runs and the buffer is falling, project it to recipe end
local function usableBuffer(d)
  if not d.stored then return nil end
  if config.predictive and d.active and d.maxProgress and d.progress
      and d.maxProgress > d.progress and state.rate and state.rate < 0 then
    return d.stored + state.rate * (d.maxProgress - d.progress)
  end
  return d.stored
end

local function pollReactor()
  local now = computer.uptime()
  state.lastReactor = now
  if not state.fusion then state.fusion = findFusion() end
  local d = readFusion()
  state.data = d
  if not d.online then
    state.fusion, state.door = nil, nil
    state.reason = "Fusion Control Computer not found / not responding"
    return
  end

  -- buffer trend in EU/t (smoothed)
  if d.stored and state.lastStored and state.lastT and now > state.lastT then
    local r = (d.stored - state.lastStored) / ((now - state.lastT) * 20)
    state.rate = state.rate and (state.rate * 0.6 + r * 0.4) or r
  end
  state.lastStored, state.lastT = d.stored, now

  -- what the next request needs: the rule waiting for power, else the running one
  local job = state.job
  local focus = state.waitRule or (job and not job.cancelling and job.rule) or nil
  local req, src, warn
  if d.capacity and d.capacity > 0 then req, src, warn = needFor(focus, d.capacity)
  else req, src, warn = nil, "buffer size unknown", true end
  state.req, state.reqSrc, state.reqWarn = req, src, warn

  local usable = usableBuffer(d)
  state.door = (usable ~= nil and req ~= nil and usable >= req)

  local why
  if not usable or not req then
    why = "buffer can't be read - no new crafts are requested"
  elseif state.door then
    why = string.format("buffer ready (%s >= %s EU) - next craft can be requested", short(usable), short(req))
  elseif usable < d.stored then
    why = "buffer falling - it will be short when this recipe ends, next request waits"
  else
    why = string.format("charging: %s of %s EU", short(d.stored), short(req))
    if state.rate and state.rate > 0 then
      why = why .. " - ready in " .. fmtDur((req - d.stored) / state.rate / 20)
    end
  end

  -- switched off by something that isn't us? (power fail / mallet)
  if d.allowed == false and state.weSet == true and not S.held and not state.extOff then
    state.extOff = true
    state.restartOk = false
    state.extCount = state.extCount + 1
    state.extLast = now
    addLog("Reactor SHUT DOWN by something else (power fail or mallet)", C.bad)
    computer.beep(800, 0.3)
  end

  -- The reactor is only switched by HOLD and by power-fail recovery.
  -- The buffer check holds back AE requests instead (see aePoll).
  local want = nil
  if S.held then
    want = false
    why = "HOLD is on - reactor kept off (click RELEASE HOLD)"
  elseif d.allowed == false then
    if state.extOff then
      if (S.autoRecover or state.restartOk) and state.door then want = true
      elseif not (S.autoRecover or state.restartOk) then why = "reactor was shut down - click RESTART REACTOR"
      else why = "reactor was shut down - turns back on when the buffer is ready" end
    elseif state.weSet == nil and state.door then
      want = true   -- found switched off at startup
    end
  end
  state.reason = why

  if want ~= nil and want ~= d.allowed then
    local ok, err = setWork(want)
    if ok then
      if want and state.extOff then addLog("Reactor turned back ON after the shutdown", C.good) end
      if want then state.extOff, state.restartOk = false, false end
      state.lastAction = stamp() .. (want and "Reactor switched ON" or "Reactor switched OFF (hold)")
    else
      state.lastAction = stamp() .. "setWorkAllowed FAILED: " .. tostring(err)
    end
  elseif d.allowed ~= nil then
    state.weSet = d.allowed
    if d.allowed then state.extOff, state.restartOk = false, false end
  end
end

-- fresh check: may a craft for rule r be requested right now?
local function powerReady(r)
  pollReactor()
  local d = state.data or {}
  if not d.online or not d.capacity or d.capacity <= 0 then return false end
  if S.held or d.allowed == false then return false end
  local usable = usableBuffer(d)
  return usable ~= nil and usable >= needFor(r, d.capacity)
end

-- keeps the buffer reading fresh while slow AE calls are running
local function guard()
  if computer.uptime() - state.lastReactor >= config.pollInterval then pollReactor() end
end

----------------------------------------------------------------
-- AE2: STOCK, CPUs, CRAFTING
----------------------------------------------------------------
local function stripDrop(l) return (lc(l):gsub("^drop of ", "")) end

local function itemCount(me, label)
  local ok, list = pcall(me.getItemsInNetwork, { label = label })
  guard()
  if not ok or type(list) ~= "table" then return nil end
  local n = 0
  for i = 1, (list.n or #list) do
    local it = list[i]
    if it then n = n + (it.size or 0) end
  end
  return n
end

local function fluidMap(me)
  if not me.getFluidsInNetwork then return nil end
  local ok, list = pcall(me.getFluidsInNetwork)
  guard()
  if not ok or type(list) ~= "table" then return nil end
  local m = {}
  for i = 1, (list.n or #list) do
    local f = list[i]
    if f then
      local a, l, nm = f.amount or 0, lc(f.label), lc(f.name)
      m[l] = (m[l] or 0) + a
      if nm ~= l then m[nm] = (m[nm] or 0) + a end
    end
  end
  return m
end

-- names that mean "this craft uses the fusion"
local function fusionSet()
  local set = {}
  for _, r in ipairs(S.rules) do
    set[lc(r.name)] = true
    if r.craftLabel then set[stripDrop(r.craftLabel)] = true end
  end
  for _, n in ipairs(config.fusionProducts) do set[lc(n)] = true end
  return set
end

local function labelOf(x)
  if type(x) ~= "table" then return nil end
  return x.label or x.name
end

-- does this busy CPU's job need something the fusion makes?
local function classifyCpu(c, set)
  local cpu = c.cpu
  local fo = try(cpu, "finalOutput") or try(cpu, "getFinalOutput")
  guard()
  local what = labelOf(fo)
  if what and set[stripDrop(what)] then return true, what end
  if S.playerMode == "any" then return false, what end
  for _, m in ipairs({ "activeItems", "pendingItems" }) do
    local list = try(cpu, m)
    guard()
    if type(list) == "table" then
      for i = 1, (list.n or #list) do
        local l = labelOf(list[i])
        if l and set[stripDrop(l)] then return true, what or l end
      end
    end
  end
  return false, what
end

local function firstCraftable(me, filter)
  local ok, list = pcall(me.getCraftables, filter)
  guard()
  if ok and type(list) == "table" and list[1] then return list[1] end
  return nil
end

-- the AE pattern for a rule. Fluids are crafted as AE2FC fluid drops;
-- the drop's name is found once and remembered (rule.craftLabel).
local function findCraftable(me, r)
  if r.kind ~= "fluid" then return firstCraftable(me, { label = r.name }) end
  if r.craftLabel then
    local c = firstCraftable(me, { label = r.craftLabel })
    if c then return c end
  end
  for _, lab in ipairs({ r.name, "Drop of " .. r.name, "drop of " .. r.name }) do
    local c = firstCraftable(me, { label = lab })
    if c then r.craftLabel = lab; save(); return c end
  end
  -- slow path: look through every fluid drop pattern once
  local ok, list = pcall(me.getCraftables, { name = "ae2fc:fluid_drop" })
  guard()
  if not ok or type(list) ~= "table" then return nil end
  local want, partial, partialLabel = lc(r.name), nil, nil
  for i = 1, (list.n or #list) do
    local c = list[i]
    local st = c and try(c, "getItemStack")
    local l = labelOf(st)
    if l then
      local s = stripDrop(l)
      if s == want then r.craftLabel = l; save(); return c end
      if not partial and s:find(want, 1, true) then partial, partialLabel = c, l end
    end
    if i % 8 == 0 then guard() end
  end
  if partial then r.craftLabel = partialLabel; save() end
  return partial
end

local function fail(r, tag, msg)
  if not r then return end
  local rt = RT(r)
  rt.cooldownUntil = computer.uptime() + config.failCooldown
  rt.failText = tag
  addLog("#" .. r.prio .. " " .. r.name .. ": " .. msg, C.bad)
end

local function startJob(me, r)
  local rt = RT(r)
  local craft = findCraftable(me, r)
  if not craft then
    fail(r, "NO PATTERN", "no AE pattern found (check the name)")
    return
  end
  -- always the rule's "produce this amount"; another one follows while
  -- the stock is still under "fill up to"
  local amount = math.ceil(r.batch)
  if amount < 1 then return end
  local ok, status
  if config.programCpu then
    ok, status = pcall(craft.request, amount, false, config.programCpu)
  else
    ok, status = pcall(craft.request, amount)
  end
  guard()
  if not ok or status == nil then
    fail(r, "REFUSED", "request failed: " .. tostring(status))
    return
  end
  state.job = { rule = r, amount = amount, status = status, started = computer.uptime(), seenBusy = false }
  if rt.paused then
    addLog("Resumed #" .. r.prio .. " " .. r.name .. ": " .. commas(amount) .. unit(r), C.good)
  else
    addLog("Crafting #" .. r.prio .. " " .. r.name .. ": " .. commas(amount) .. unit(r), C.accent)
  end
  rt.paused, rt.failText = nil, nil
end

local function pauseJob(job, prog, why)
  if not prog or not prog.cpu then
    addLog("Can't pause: CPU '" .. tostring(config.programCpu) .. "' not visible", C.bad)
    return
  end
  local ok, err = pcall(prog.cpu.cancel)
  guard()
  if ok then
    job.cancelling = true
    if job.rule then
      RT(job.rule).paused = why
      addLog("Pausing #" .. job.rule.prio .. " " .. job.rule.name .. " for " .. why, C.purple)
    end
  else
    addLog("Pausing failed (cancel): " .. tostring(err), C.bad)
  end
end

local function pickBest(now)
  local best
  for _, r in ipairs(S.rules) do
    local rt = RT(r)
    if r.enabled and rt.needs and rt.stock
        and not (rt.cooldownUntil and now < rt.cooldownUntil)
        and not (state.job and state.job.rule == r) then
      if not best or r.prio < best.prio then best = r end
    end
  end
  return best
end

local function aePoll()
  local now = computer.uptime()
  if not state.me then state.me = findME() end
  local me = state.me
  if not me then ae.ok, ae.err = false, "no ME Interface / ME Controller found"; return end

  -- 1. stock levels + hysteresis
  local fluids
  for _, r in ipairs(S.rules) do
    local rt = RT(r)
    if r.kind == "fluid" then
      if fluids == nil then fluids = fluidMap(me) or false end
      rt.stock = fluids and (fluids[lc(r.name)] or 0) or nil
    else
      rt.stock = itemCount(me, r.name)
    end
    if rt.stock then
      if not r.enabled then rt.needs = false
      elseif rt.stock < r.low then rt.needs = true
      elseif rt.stock >= r.target then rt.needs, rt.paused = false, nil end
    end
  end

  -- 2. crafting CPUs: ours, and player crafts that use the fusion
  local ok, cpus = pcall(me.getCpus)
  guard()
  if not ok or type(cpus) ~= "table" then
    ae.ok, ae.err = false, "getCpus failed: " .. tostring(cpus)
    state.me = nil
    return
  end
  local set = fusionSet()
  local players, prog = {}, nil
  local job = state.job
  for i = 1, (cpus.n or #cpus) do
    local c = cpus[i]
    if c then
      if c.busy == nil then c.busy = try(c.cpu, "isBusy") and true or false end
      local isProg = config.programCpu and lc(c.name) == lc(config.programCpu)
      if isProg then prog = c end
      if c.busy and not (isProg and job) then
        local touches, what = classifyCpu(c, set)
        if S.playerMode == "any" or touches then
          local nm = (c.name and c.name ~= "") and c.name or ("CPU #" .. i)
          players[#players + 1] = { name = nm, what = what or "?" }
        end
      end
    end
  end
  ae.players, ae.progCpu, ae.ok, ae.err, ae.at = players, prog, true, nil, now

  -- 3. follow our own craft
  if job then
    local r = job.rule
    local busy = prog and prog.busy
    if busy then job.seenBusy = true end
    local canceled = try(job.status, "isCanceled")
    local computing = try(job.status, "isComputing")
    guard()
    if job.cancelling then
      if not busy then
        state.job = nil
        if r then addLog("Paused #" .. r.prio .. " " .. r.name .. " (AE returned its items)", C.purple) end
      end
    elseif canceled == true and not job.seenBusy then
      state.job = nil
      fail(r, "REFUSED", "AE refused the craft (missing ingredients?)")
    elseif job.seenBusy and not busy then
      state.job = nil
      if canceled == true then
        fail(r, "CANCELLED", "craft was cancelled outside this program")
      elseif r then
        addLog("Done #" .. r.prio .. " " .. r.name .. ": " .. commas(job.amount) .. unit(r), C.good)
      end
    elseif not job.seenBusy and computing ~= true and now - job.started > config.startGrace then
      state.job = nil
      addLog("Craft never showed up on CPU '" .. tostring(config.programCpu) .. "' - treated as finished", C.warn)
    end
  end

  -- 4. decide
  job = state.job
  if not config.programCpu then state.waitRule = nil; return end
  if #players > 0 then
    state.waitRule = nil
    if job and not job.cancelling then pauseJob(job, prog, "a player craft") end
    return
  end
  if not S.lmEnabled then state.waitRule = nil; return end
  local best = pickBest(now)
  if job then
    -- a higher priority rule pauses the running craft right away,
    -- even if the buffer isn't ready for it yet
    state.waitRule = nil
    if not job.cancelling and best and job.rule and best.prio < job.rule.prio then
      pauseJob(job, prog, "#" .. best.prio .. " " .. best.name)
    end
  elseif best and prog and not prog.busy then
    -- THE BUFFER CHECK: only request once the fusion can start this recipe
    if powerReady(best) then
      state.waitRule = nil
      startJob(me, best)
    else
      if state.waitRule ~= best then
        addLog("#" .. best.prio .. " " .. best.name .. ": waiting for the fusion buffer before requesting", C.warn)
      end
      state.waitRule = best
    end
  else
    state.waitRule = nil
  end
end

----------------------------------------------------------------
-- WIRELESS SHARING
----------------------------------------------------------------
local lastShare = -math.huge
local function share()
  lastShare = computer.uptime()
  if not wlan then return end
  local d = state.data or {}
  local job = state.job
  pcall(wlan.broadcast, config.wirelessPort, "FUSIONCTL", 1, serialization.serialize({
    v = 1,
    online = d.online or false,
    stored = d.stored, capacity = d.capacity, percent = d.percent,
    required = state.req, door = state.door, active = d.active,
    held = S.held, shutdown = state.extOff, shutdowns = state.extCount,
    job = job and job.rule and job.rule.name or nil,
    playerCrafts = #ae.players,
  }))
end

----------------------------------------------------------------
-- UI PRIMITIVES (same look as lscfuel)
----------------------------------------------------------------
local function fit(text, width)
  text = tostring(text or "")
  if width <= 0 then return "" end
  local len = unicode.len(text)
  if len > width then return unicode.sub(text, 1, width) end
  return text .. string.rep(" ", width - len)
end

local function put(x, y, text, fg, bg)
  gpu.setBackground(bg or C.background)
  gpu.setForeground(fg or C.text)
  gpu.set(x, y, text)
end

local function field(x, y, width, text, fg, bg) put(x, y, fit(text, width), fg, bg) end

local function panel(x, y, w, h, title)
  gpu.setBackground(C.background)
  gpu.setForeground(C.border)
  gpu.fill(x, y, w, h, " ")
  gpu.set(x, y, "┌" .. string.rep("─", w - 2) .. "┐")
  gpu.set(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘")
  gpu.fill(x, y + 1, 1, h - 2, "│")
  gpu.fill(x + w - 1, y + 1, 1, h - 2, "│")
  if title then put(x + 2, y, " " .. title .. " ", C.accent) end
end

local function drawBtn(x, y, w, h, text, fg, bg)
  gpu.setBackground(bg)
  gpu.fill(x, y, w, h, " ")
  local pad = math.max(0, math.floor((w - unicode.len(text)) / 2))
  put(x, y + math.floor(h / 2), fit(string.rep(" ", pad) .. text, w), fg, bg)
end

local function inside(tx, ty, x, y, w, h) return tx >= x and tx < x + w and ty >= y and ty < y + h end

-- Big 3x5 block font
local FONT = {
  ["0"] = { "###", "#.#", "#.#", "#.#", "###" },
  ["1"] = { ".#.", "##.", ".#.", ".#.", "###" },
  ["2"] = { "###", "..#", "###", "#..", "###" },
  ["3"] = { "###", "..#", "###", "..#", "###" },
  ["4"] = { "#.#", "#.#", "###", "..#", "..#" },
  ["5"] = { "###", "#..", "###", "..#", "###" },
  ["6"] = { "###", "#..", "###", "#.#", "###" },
  ["7"] = { "###", "..#", "..#", "..#", "..#" },
  ["8"] = { "###", "#.#", "###", "#.#", "###" },
  ["9"] = { "###", "#.#", "###", "..#", "###" },
  ["."] = { ".", ".", ".", ".", "#" },
  ["%"] = { "#.#", "..#", ".#.", "#..", "#.#" },
  ["-"] = { "...", "...", "###", "...", "..." },
}

local function drawBig(x, y, text, color)
  local rows = { "", "", "", "", "" }
  for i = 1, #text do
    local g = FONT[text:sub(i, i)] or FONT["-"]
    for r = 1, 5 do
      rows[r] = rows[r] .. g[r]:gsub("#", "██"):gsub("%.", "  ") .. "  "
    end
  end
  for r = 1, 5 do put(x, y + r - 1, fit(rows[r], 52), color) end
end

----------------------------------------------------------------
-- UI: THE BUFFER "BATTERY" (from lscfuel)
----------------------------------------------------------------
local BAR_X, BAR_Y, BAR_W = 4, 12, 106
local PARTIAL = { "▏", "▎", "▍", "▌", "▋", "▊", "▉" }

local function drawBarFrame(color)
  gpu.setBackground(C.background)
  gpu.setForeground(color)
  gpu.set(BAR_X - 1, BAR_Y - 1, "╔" .. string.rep("═", BAR_W) .. "╗")
  gpu.set(BAR_X - 1, BAR_Y + 3, "╚" .. string.rep("═", BAR_W) .. "╝")
  for r = 0, 2 do
    gpu.set(BAR_X - 1, BAR_Y + r, "║")
    gpu.set(BAR_X + BAR_W, BAR_Y + r, "║")
    gpu.set(BAR_X + BAR_W + 1, BAR_Y + r, "██")
  end
end

local function drawBar(pct, charging, frame)
  pct = pct or 0
  local fill = pct / 100 * BAR_W
  local full = math.min(BAR_W, math.floor(fill))
  local eighths = (full >= BAR_W) and 0 or math.floor((fill - full) * 8)
  local runs = {}
  for i = 0, full - 1 do
    local q = math.floor(i / BAR_W * 16)
    local last = runs[#runs]
    if last and last.q == q then last.n = last.n + 1
    else runs[#runs + 1] = { q = q, x = i, n = 1 } end
  end
  local emptyStart = full + (eighths > 0 and 1 or 0)
  for row = 0, 2 do
    local y = BAR_Y + row
    gpu.setBackground(C.barBg)
    for _, r in ipairs(runs) do
      gpu.setForeground(gradient((r.q + 0.5) / 16))
      gpu.set(BAR_X + r.x, y, string.rep("█", r.n))
    end
    if eighths > 0 then
      gpu.setForeground(gradient(full / BAR_W))
      gpu.set(BAR_X + full, y, PARTIAL[eighths])
    end
    if emptyStart < BAR_W then
      gpu.setForeground(C.barBg)
      gpu.set(BAR_X + emptyStart, y, string.rep(" ", BAR_W - emptyStart))
    end
  end
  -- moving highlight while the buffer is charging
  if charging and full > 3 then
    local pos = (frame * 3) % (full + 6) - 3
    for i = pos, pos + 2 do
      if i >= 0 and i < full then
        gpu.setBackground(C.barBg)
        gpu.setForeground(mix(gradient(i / BAR_W), 0xFFFFFF, 0.55))
        for row = 0, 2 do gpu.set(BAR_X + i, BAR_Y + row, "█") end
      end
    end
  end
  local frameColor = C.border
  if charging then frameColor = (frame % 4 < 2) and 0x00E5FF or 0x0077AA end
  drawBarFrame(frameColor)
end

----------------------------------------------------------------
-- UI: HEADER + TABS
----------------------------------------------------------------
local TABS = { { id = "reactor", label = "  REACTOR  " }, { id = "lm", label = "  LEVEL MAINTAIN  " } }
local tabRects = {}

local function doorLook(frame)
  local d = state.data or {}
  if not d.online then return "REACTOR NOT FOUND", 0xFFFFFF, C.bad end
  if S.held then return "REACTOR HELD OFF", 0x1A1000, C.warn end
  if state.extOff and not (S.autoRecover or state.restartOk) then
    return "SHUT DOWN  -  RESTART NEEDED", 0xFFFFFF, (frame % 4 < 2) and C.bad or 0x801818
  end
  if state.extOff then return "SHUT DOWN  -  WAITING FOR BUFFER", 0xFFFFFF, 0xA03030 end
  if state.door then return "BUFFER READY  -  NEXT CRAFT CAN GO", 0x001A0A, 0x2ECC71 end
  return "CHARGING  -  NEXT REQUEST WAITS", 0x1A1000, 0xF0A020
end

local function drawTabs()
  gpu.setBackground(C.background)
  gpu.fill(1, 2, W, 1, " ")
  local x = 2
  for _, t in ipairs(TABS) do
    local active = state.tab == t.id
    local len = unicode.len(t.label)
    put(x, 2, t.label, active and 0xFFFFFF or C.dim, active and C.accent or C.barBg)
    tabRects[t.id] = { x, 2, len, 1 }
    x = x + len + 1
  end
end

local function renderHeader(frame)
  local d = state.data or {}
  local _, _, bg = doorLook(frame)
  local txt = (state.door and "BUFFER READY" or "CHARGING") ..
    (d.percent and string.format("  %.1f%%", d.percent) or "") ..
    "   |   uptime " .. fmtUptime(computer.uptime()) .. " "
  local x0 = W - 52
  gpu.setBackground(C.accent)
  gpu.fill(x0, 1, W - x0 + 1, 1, " ")
  local x = W - unicode.len(txt) - 3
  put(x, 1, "●", bg, C.accent)
  put(x + 2, 1, txt, 0xFFFFFF, C.accent)
end

----------------------------------------------------------------
-- UI: REACTOR TAB
----------------------------------------------------------------
local function holdRect()    return W - 33, 30, 31, 3 end
local function recoverRect() return W - 33, 34, 31, 3 end
local EDIT_ROWS = { fallbackPct = 32, marginEU = 33 }

local function staticReactor()
  panel(1, 3, W, 16, "INTERNAL ENERGY BUFFER")
  panel(1, 19, W, 10, "REACTOR")
  panel(1, 29, W, 10, "CONTROLLER")
  gpu.setForeground(C.border)
  gpu.fill(60, 20, 1, 8, "│")
  put(62, 20, "CRAFTING", C.accent)
end

local function editText(key, value, suffix, width, x, y, label)
  if state.edit and state.edit.key == key then
    field(x, y, width, label .. state.edit.buf .. "_", 0x000000, C.accent)
  else
    local s = label .. value .. suffix
    field(x, y, width - 7, s, C.text)
    put(x + width - 7, y, " [edit]", C.accent, C.fieldBg)
  end
end

local function renderReactor(frame)
  local d = state.data or {}
  local now = computer.uptime()
  local x, w = 3, W - 4

  -- PANEL 1: buffer
  if not state.fusion then
    field(x, 4, w, "Fusion Control Computer not found. Put an Adapter against it (or set config.fusionAddress).", C.bad)
  elseif d.stored and d.capacity then
    field(x, 4, w, "Stored: " .. commas(d.stored) .. " EU  of  " .. commas(d.capacity) .. " EU", C.text)
  else
    field(x, 4, w, "Stored: n/a", C.dim)
  end
  drawBig(4, 5, d.percent and string.format("%.1f%%", d.percent) or "--.-%",
    d.percent and gradient(d.percent / 100) or C.dim)

  local RX, RW = 58, W - 60
  local text, fg, bg = doorLook(frame)
  gpu.setBackground(bg)
  gpu.fill(RX, 5, RW, 1, " ")
  gpu.fill(RX, 7, RW, 1, " ")
  local pad = math.max(0, math.floor((RW - unicode.len(text)) / 2))
  put(RX, 6, fit(string.rep(" ", pad) .. text, RW), fg, bg)

  local charging = (state.rate or 0) > 0 and not state.door
  if charging then
    local s = ""
    for i = 0, RW - 1 do s = s .. (((i - frame) % 4 == 0) and "»" or " ") end
    put(RX, 8, fit(s, RW), C.warn)
  elseif state.door then
    field(RX, 8, RW, "the next program craft can be requested", C.dim)
  else
    field(RX, 8, RW, "waiting for power", C.dim)
  end
  if state.req and d.capacity then
    field(RX, 9, RW, string.format("Needed before requesting: %s EU (%.1f%%)", short(state.req), state.req / d.capacity * 100), C.text)
  else
    field(RX, 9, RW, "Needed before requesting: n/a", C.dim)
  end
  field(RX, 10, RW, "For: " .. tostring(state.reqSrc), state.reqWarn and C.bad or C.dim)

  drawBar(d.percent, charging, frame)

  gpu.setBackground(C.background)
  gpu.fill(2, 16, W - 2, 2, " ")
  put(BAR_X, 17, "0%", C.dim)
  put(BAR_X + BAR_W - 3, 17, "100%", C.dim)
  if state.req and d.capacity and d.capacity > 0 then
    local rp = clamp(state.req / d.capacity, 0, 1)
    local mx = clamp(BAR_X + math.floor(BAR_W * rp), BAR_X, BAR_X + BAR_W - 1)
    put(mx, 16, "▲", C.accent)
    local lab = string.format("next request at %s EU (%.1f%%)", short(state.req), rp * 100)
    local lx = mx - unicode.len(lab) + 1
    if lx < BAR_X + 4 then lx = mx end
    put(lx, 17, lab, C.accent)
  end

  -- PANEL 2 left: the reactor
  local L, LW = 3, 56
  local status, sc
  if not d.online then status, sc = "OFFLINE", C.bad
  elseif state.extOff then status, sc = "SHUT DOWN (power fail / mallet)", C.bad
  elseif S.held then status, sc = "HELD OFF (hold button)", C.warn
  elseif d.active then status, sc = "RUNNING A RECIPE", C.good
  elseif d.allowed == false then status, sc = "OFF (work disabled)", C.warn
  else status, sc = "IDLE - waiting for inputs", C.dim end
  field(L, 20, LW, "Reactor: " .. tostring(d.name or "?") .. (d.tier and ("   MK " .. d.tier) or "") ..
    (state.fusion and ("   [" .. state.fusion.address:sub(1, 8) .. "]") or ""))
  field(L, 21, LW, "Status:  " .. status, sc)
  if d.active and d.maxProgress and d.maxProgress > 0 and d.progress then
    local t = clamp(d.progress / d.maxProgress, 0, 1)
    local bw = 26
    local n = math.floor(t * bw + 0.5)
    put(L, 22, "Recipe:  ", C.text)
    put(L + 9, 22, string.rep("█", n), C.accent, C.barBg)
    put(L + 9 + n, 22, string.rep(" ", bw - n), C.text, C.barBg)
    field(L + 9 + bw, 22, LW - 9 - bw, string.format("  %.1fs / %.1fs", d.progress / 20, d.maxProgress / 20), C.dim)
  else
    field(L, 22, LW, "Recipe:  -", C.dim)
  end
  field(L, 23, LW, "Power required: " .. (d.euReq and (commas(d.euReq) .. " EU/t") or "n/a") ..
    "     Plasma out: " .. (d.plasma and (commas(d.plasma) .. " L/t") or "n/a"))
  local rate = state.rate
  field(L, 24, LW, "Buffer flow: " .. (rate and ((rate >= 0 and "+" or "") .. short(rate) .. " EU/t") or "n/a"),
    rate and (rate >= 0 and C.good or C.warn) or C.dim)
  if d.active and rate and rate < 0 and d.stored and d.maxProgress and d.progress then
    local empty = d.stored / -rate / 20
    local left = (d.maxProgress - d.progress) / 20
    local bad = empty < left
    field(L, 25, LW, "Draining: empty in " .. fmtDur(empty) .. ", recipe ends in " .. fmtDur(left) ..
      (bad and "  POWER FAIL RISK!" or ""), bad and C.bad or C.warn)
  else
    field(L, 25, LW, "Draining: no", C.dim)
  end
  field(L, 26, LW, "Work allowed: " .. (d.allowed == nil and "?" or (d.allowed and "yes" or "no")) ..
    "     buffer: " .. (state.door == nil and "?" or (state.door and "ready" or "charging")))
  field(L, 27, LW, "Shutdowns by something else: " .. state.extCount ..
    (state.extLast and ("   (last " .. fmtDur(now - state.extLast) .. " ago)") or ""),
    state.extCount > 0 and C.warn or C.dim)

  -- PANEL 2 right: crafting
  local R, RW2 = 62, W - 64
  local job = state.job
  if job and job.rule then
    local r = job.rule
    field(R, 21, RW2, "Program: #" .. r.prio .. " " .. r.name .. "  x " .. commas(job.amount) .. unit(r), C.accent)
    field(R, 22, RW2, "  " .. (job.cancelling and "pausing..." or "crafting") .. " for " .. fmtDur(now - job.started) ..
      (r.startEU and ("   start EU " .. short(r.startEU)) or "   start EU not set"), C.dim)
  elseif state.waitRule then
    local r = state.waitRule
    field(R, 21, RW2, "Program: #" .. r.prio .. " " .. r.name .. " waiting for the buffer", C.warn)
    field(R, 22, RW2, "  requested as soon as the buffer is ready", C.dim)
  else
    field(R, 21, RW2, "Program: nothing crafting", C.dim)
    field(R, 22, RW2, "", C.dim)
  end
  local np = #ae.players
  field(R, 23, RW2, "Player crafts using the fusion: " .. np, np > 0 and C.warn or C.dim)
  for i = 1, 2 do
    local p = ae.players[i]
    field(R, 23 + i, RW2, p and ("  " .. p.name .. ": " .. p.what) or "", C.warn)
  end
  local paused = {}
  for _, r in ipairs(S.rules) do if RT(r).paused then paused[#paused + 1] = r.name end end
  field(R, 26, RW2, "Paused: " .. (#paused > 0 and table.concat(paused, ", ") or "none"), #paused > 0 and C.purple or C.dim)
  field(R, 27, RW2, ae.ok and ("AE: ok, read " .. fmtDur(now - (ae.at or now)) .. " ago") or ("AE: " .. tostring(ae.err)),
    ae.ok and C.dim or C.bad)

  -- PANEL 3: controller
  local cw = W - 38
  field(x, 30, cw, "Reason: " .. tostring(state.reason))
  field(x, 31, cw, "Last action: " .. state.lastAction, C.dim)
  editText("fallbackPct", string.format("%g", S.fallbackPct), "% of the full buffer", cw, x, EDIT_ROWS.fallbackPct,
    "Rule without start EU waits for: ")
  editText("marginEU", commas(S.marginEU), " EU on top of a rule's start EU", cw, x, EDIT_ROWS.marginEU,
    "Safety margin: ")
  field(x, 34, cw, "Recent events:", C.accent)
  for i = 1, 3 do
    local e = state.log[i]
    field(x, 34 + i, cw, e and e.t or "", e and e.c or C.dim)
  end

  local bx, by, bw, bh = holdRect()
  if state.extOff and not (S.autoRecover or state.restartOk) then
    drawBtn(bx, by, bw, bh, "▶ RESTART REACTOR", 0xFFFFFF, (frame % 4 < 2) and C.bad or 0x801818)
  elseif state.extOff then
    drawBtn(bx, by, bw, bh, "RESTART WHEN BUFFER READY", 0xFFFFFF, 0xA03030)
  elseif S.held then
    drawBtn(bx, by, bw, bh, "▶ RELEASE HOLD", 0x1A1000, C.warn)
  else
    drawBtn(bx, by, bw, bh, "■ HOLD REACTOR OFF", 0xFFFFFF, 0x8A2A2A)
  end
  bx, by, bw, bh = recoverRect()
  if S.autoRecover then
    drawBtn(bx, by, bw, bh, "AUTO-RECOVER: ON", 0x001A0A, 0x2ECC71)
  else
    drawBtn(bx, by, bw, bh, "AUTO-RECOVER: OFF", 0xFFFFFF, 0x3A4058)
  end
  field(bx, 37, bw, "restart after a power fail", C.dim)
end

----------------------------------------------------------------
-- UI: LEVEL MAINTAIN TAB
----------------------------------------------------------------
local COLS = {
  { "#",           3,   3 },
  { "NAME",        7,  26 },
  { "TYPE",       34,   5 },
  { "IN AE",      40,  16 },
  { "START BELOW",57,  13 },
  { "FILL TO",    71,  13 },
  { "PRODUCE",    85,  11 },
  { "START EU",   97,   9 },
  { "STATUS",    107,  12 },
}
local RULE_TOP, RULE_ROWS = 5, 19
local ADD_RECT = { 3, 25, 16, 1 }
local LM_TOGGLE = { 21, 29, 14, 1 }
local MODE_TOGGLE = { 37, 30, 32, 1 }
local shownRules = {}

local function ruleStatus(r, now)
  local rt = RT(r)
  local job = state.job
  if job and job.rule == r then
    if job.cancelling then return "PAUSING", C.purple end
    return "CRAFTING", C.accent
  end
  if state.waitRule == r then return "WAIT POWER", C.warn end
  if not r.enabled then return "OFF", C.dim end
  if rt.stock == nil then return "NO DATA", C.dim end
  if rt.cooldownUntil and now < rt.cooldownUntil then return rt.failText or "REFUSED", C.bad end
  if rt.paused then return "PAUSED", C.purple end
  if rt.needs then return "WAITING", C.warn end
  return "OK", C.good
end

local function staticLM()
  panel(1, 3, W, 24, "LEVEL MAINTAIN RULES")
  panel(1, 27, W, 13, "SCHEDULER")
  if not state.form then
    for _, c in ipairs(COLS) do put(c[2], 4, c[1], C.accent) end
  end
  gpu.setForeground(C.border)
  gpu.fill(72, 28, 1, 11, "│")
  put(74, 28, "EVENT LOG", C.accent)
end

-- rule editor
local FORM = {
  { key = "name",    label = "Name (exactly as AE shows it)",            row = 6,  w = 40 },
  { key = "kind",    label = "Type",                                     row = 8,  toggle = true },
  { key = "low",     label = "Start crafting when below",                row = 10, w = 16 },
  { key = "target",  label = "Fill up to",                               row = 12, w = 16 },
  { key = "batch",   label = "Produce this amount",                      row = 14, w = 16 },
  { key = "prio",    label = "Priority (1 = most important)",            row = 16, w = 6 },
  { key = "startEU", label = "Fusion start EU from NEI (blank = unknown)", row = 18, w = 16 },
  { key = "enabled", label = "Enabled",                                  row = 20, toggle = true },
}
local FORM_IX = 52
local SAVE_R, CANCEL_R, DEL_R = { 5, 23, 14, 1 }, { 21, 23, 14, 1 }, { 37, 23, 14, 1 }

local function openForm(r)
  local v
  if r then
    v = { name = r.name, kind = r.kind, low = string.format("%.0f", r.low), target = string.format("%.0f", r.target),
          batch = string.format("%.0f", r.batch), prio = tostring(r.prio),
          startEU = r.startEU and string.format("%.0f", r.startEU) or "", enabled = r.enabled }
  else
    v = { name = "", kind = "fluid", low = "", target = "", batch = "", prio = tostring(#S.rules + 1),
          startEU = "", enabled = true }
  end
  state.form = { rule = r, vals = v, focus = nil, buf = "", msg = nil }
end

local function commitFocus()
  local f = state.form
  if f and f.focus then f.vals[f.focus] = f.buf; f.focus = nil end
end

local function formSave()
  commitFocus()
  local f = state.form
  local v = f.vals
  local function msg(m) f.msg = m end
  local name = trim(v.name)
  if name == "" then return msg("Name is empty") end
  local low, target, batch = parseNum(v.low), parseNum(v.target), parseNum(v.batch)
  local prio = tonumber(trim(v.prio))
  if not low then return msg("'Start crafting when below' is not a number (64k / 1.5M work)") end
  if not target or target <= 0 or target < low then return msg("'Fill up to' must be a number >= 'start below'") end
  if not batch or batch < 1 then return msg("'Produce this amount' must be 1 or more") end
  if not prio or prio < 1 then return msg("Priority must be 1 or more") end
  local sEU = nil
  if trim(v.startEU) ~= "" then
    sEU = parseNum(v.startEU)
    if not sEU then return msg("Start EU is not a number (e.g. 160M)") end
  end
  local r = f.rule or {}
  if r.name ~= name or r.kind ~= v.kind then r.craftLabel = nil end
  r.name, r.kind, r.low, r.target, r.batch = name, v.kind, low, target, batch
  r.prio, r.startEU, r.enabled = math.floor(prio), sEU, v.enabled and true or false
  if not f.rule then table.insert(S.rules, r) end
  save()
  addLog((f.rule and "Edited" or "Added") .. " rule #" .. r.prio .. " " .. r.name, C.text)
  state.form = nil
  return true
end

local function formDelete()
  local r = state.form.rule
  if not r then state.form = nil; return end
  for i, x in ipairs(S.rules) do if x == r then table.remove(S.rules, i); break end end
  save()
  addLog("Deleted rule " .. r.name .. (state.job and state.job.rule == r and " (its craft keeps running)" or ""), C.warn)
  state.form = nil
end

local function renderForm()
  local f = state.form
  local v = f.vals
  put(5, 4, fit(f.rule and ("EDIT RULE: " .. f.rule.name) or "NEW RULE", W - 8), C.accent)
  for _, fd in ipairs(FORM) do
    field(5, fd.row, FORM_IX - 6, fd.label, C.text)
    if fd.key == "kind" then
      put(FORM_IX, fd.row, " ITEM ", v.kind == "item" and 0x000000 or C.dim, v.kind == "item" and C.accent or C.barBg)
      put(FORM_IX + 7, fd.row, " FLUID ", v.kind == "fluid" and 0x000000 or C.dim, v.kind == "fluid" and C.accent or C.barBg)
      field(FORM_IX + 15, fd.row, 40, v.kind == "fluid" and "amounts in L" or "amounts in items", C.dim)
    elseif fd.key == "enabled" then
      put(FORM_IX, fd.row, v.enabled and " YES " or " NO  ", 0x000000, v.enabled and C.good or C.warn)
    elseif f.focus == fd.key then
      field(FORM_IX, fd.row, fd.w, f.buf .. "_", 0x000000, C.accent)
    else
      field(FORM_IX, fd.row, fd.w, v[fd.key], 0xFFFFFF, C.fieldBg)
    end
  end
  field(5, 21, W - 8, "Numbers can use k / M / G (e.g. 64k, 1.5M). Click a box, type, Enter. Esc = close.", C.dim)
  drawBtn(SAVE_R[1], SAVE_R[2], SAVE_R[3], 1, "SAVE", 0x001A0A, 0x2ECC71)
  drawBtn(CANCEL_R[1], CANCEL_R[2], CANCEL_R[3], 1, "CANCEL", 0xFFFFFF, 0x3A4058)
  if f.rule then drawBtn(DEL_R[1], DEL_R[2], DEL_R[3], 1, "DELETE", 0xFFFFFF, 0x8A2A2A) end
  field(5, 25, W - 8, f.msg or "", C.bad)
end

local function renderLM(frame)
  local now = computer.uptime()
  if state.form then
    renderForm()
  else
    shownRules = sortedRules()
    for i = 1, RULE_ROWS do
      local y = RULE_TOP + i - 1
      local r = shownRules[i]
      if r then
        local rt = RT(r)
        local st, sc = ruleStatus(r, now)
        local stockColor = C.dim
        if rt.stock then
          stockColor = (rt.stock < r.low and C.bad) or (rt.stock < r.target and C.warn) or C.good
        end
        local fg = r.enabled and C.text or C.dim
        local bg = (i % 2 == 0) and 0x10161E or C.background
        gpu.setBackground(bg)
        gpu.fill(2, y, W - 2, 1, " ")
        field(COLS[1][2], y, COLS[1][3], tostring(r.prio), C.accent, bg)
        field(COLS[2][2], y, COLS[2][3], r.name, fg, bg)
        field(COLS[3][2], y, COLS[3][3], r.kind == "fluid" and "fluid" or "item", C.dim, bg)
        field(COLS[4][2], y, COLS[4][3], rt.stock and (commas(rt.stock) .. unit(r)) or "?", stockColor, bg)
        field(COLS[5][2], y, COLS[5][3], commas(r.low) .. unit(r), fg, bg)
        field(COLS[6][2], y, COLS[6][3], commas(r.target) .. unit(r), fg, bg)
        field(COLS[7][2], y, COLS[7][3], commas(r.batch) .. unit(r), fg, bg)
        field(COLS[8][2], y, COLS[8][3], r.startEU and short(r.startEU) or "-", fg, bg)
        field(COLS[9][2], y, COLS[9][3], st, sc, bg)
      else
        field(2, y, W - 2, "", C.dim)
      end
    end
    local more = #shownRules - RULE_ROWS
    field(3, 24, W - 4, more > 0 and ("(+" .. more .. " more rules not shown)") or
      (#shownRules == 0 and "No rules yet - click + ADD RULE" or ""), C.dim)
    drawBtn(ADD_RECT[1], ADD_RECT[2], ADD_RECT[3], 1, "+ ADD RULE", 0xFFFFFF, 0x1F5FBF)
    field(21, 25, W - 23, "click a rule to edit / delete it   |   priority 1 = most important", C.dim)
  end

  -- scheduler (left)
  local x, w = 3, 68
  local cpuTxt
  if not config.programCpu then
    cpuTxt = "No program CPU set (config.programCpu) - level maintain is OFF", C.bad
  elseif not ae.ok then
    cpuTxt = "Crafting CPU '" .. config.programCpu .. "': AE not readable"
  elseif not ae.progCpu then
    cpuTxt = "Crafting CPU '" .. config.programCpu .. "' NOT FOUND - name one in an anvil"
  else
    cpuTxt = "Crafting CPU '" .. config.programCpu .. "': " .. (ae.progCpu.busy and "busy" or "free")
  end
  field(x, 28, w, cpuTxt, (config.programCpu and ae.progCpu) and C.text or C.bad)
  field(x, 29, 18, "Level maintain:", C.text)
  if S.lmEnabled then put(LM_TOGGLE[1], 29, fit("  ON  ", LM_TOGGLE[3]), 0x001A0A, 0x2ECC71)
  else put(LM_TOGGLE[1], 29, fit("  PAUSED  ", LM_TOGGLE[3]), 0x1A1000, C.warn) end
  field(x, 30, 34, "Player crafts pause the program:", C.text)
  put(MODE_TOGGLE[1], 30, fit(S.playerMode == "any" and " ANY PLAYER CRAFT" or " ONLY IF THEY USE THE FUSION",
    MODE_TOGGLE[3]), 0xFFFFFF, 0x1F5FBF)
  local job = state.job
  if job and job.rule then
    field(x, 32, w, "Now crafting: #" .. job.rule.prio .. " " .. job.rule.name .. "  x " .. commas(job.amount) ..
      unit(job.rule) .. "   (" .. fmtDur(now - job.started) .. ")" .. (job.cancelling and "  - pausing" or ""), C.accent)
  else
    field(x, 32, w, "Now crafting: nothing", C.dim)
  end
  local paused = {}
  for _, r in ipairs(S.rules) do
    local p = RT(r).paused
    if p then paused[#paused + 1] = r.name .. " (for " .. p .. ")" end
  end
  field(x, 33, w, "Paused: " .. (#paused > 0 and table.concat(paused, ", ") or "none"), #paused > 0 and C.purple or C.dim)
  local np = #ae.players
  local names = {}
  for i, p in ipairs(ae.players) do if i <= 3 then names[#names + 1] = p.name .. ": " .. p.what end end
  field(x, 34, w, (S.playerMode == "any" and "Player crafts running: " or "Player crafts using the fusion: ") .. np,
    np > 0 and C.warn or C.dim)
  field(x, 35, w, np > 0 and ("  " .. table.concat(names, "  |  ")) or "", C.warn)
  local d = state.data or {}
  field(x, 36, w, "Fusion buffer: " .. (state.door and "READY" or "CHARGING") ..
    (d.percent and string.format("   buffer %.1f%%", d.percent) or "") ..
    ((state.req and d.capacity) and string.format("   needs %.1f%%", state.req / d.capacity * 100) or ""),
    state.door and C.good or C.warn)
  field(x, 37, w, ae.ok and ("AE read " .. fmtDur(now - (ae.at or now)) .. " ago") or ("AE: " .. tostring(ae.err)),
    ae.ok and C.dim or C.bad)
  field(x, 38, w, "Pause = AE job cancelled + rest requested again later (OC can't suspend)", C.dim)

  -- event log (right)
  local lx, lw = 74, W - 76
  for i = 1, 10 do
    local e = state.log[i]
    field(lx, 28 + i, lw, e and e.t or "", e and e.c or C.dim)
  end
end

----------------------------------------------------------------
-- DRAW + INPUT
----------------------------------------------------------------
local function drawStatic()
  gpu.setBackground(C.background)
  gpu.fill(1, 1, W, H, " ")
  gpu.setBackground(C.accent)
  gpu.fill(1, 1, W, 1, " ")
  put(2, 1, " FUSION REACTOR CONTROLLER ", 0xFFFFFF, C.accent)
  drawTabs()
  if state.tab == "reactor" then staticReactor() else staticLM() end
  put(2, H, fit(" Q quit  |  Tab / click to switch tabs  |  Wireless: " ..
    (wlan and ("sharing on port " .. config.wirelessPort) or "off / no wireless card"), W - 2), C.dim)
end

local function render(frame)
  renderHeader(frame)
  if state.tab == "reactor" then renderReactor(frame) else renderLM(frame) end
end

local function switchTab(id)
  if state.tab == id then return end
  state.tab, state.edit, state.form = id, nil, nil
  drawStatic()
end

-- typed text: returns new buffer, or nil + "enter"/"esc"
local function typeKey(buf, ch, code, maxLen, numeric)
  if code == 28 or code == 156 then return nil, "enter" end
  if code == 1 then return nil, "esc" end
  if code == 14 then return unicode.sub(buf, 1, -2) end
  if ch and ch >= 32 and ch ~= 127 and unicode.len(buf) < maxLen then
    local c = unicode.char(ch)
    if numeric and not c:match("[%d%.]") then return buf end
    return buf .. c
  end
  return buf
end

local function editKey(ch, code)
  local e = state.edit
  local isEU = e.key == "marginEU"
  local nb, act = typeKey(e.buf, ch, code, isEU and 14 or 6, not isEU)
  if act == "enter" then
    local n = isEU and parseNum(e.buf) or tonumber(e.buf)
    if e.key == "fallbackPct" and n and n >= 1 and n <= 100 then
      S.fallbackPct = n
      addLog("Rules without start EU now wait for " .. n .. "% of the buffer", C.text)
    elseif isEU and n then
      S.marginEU = n
      addLog("Safety margin set to " .. commas(n) .. " EU", C.text)
    else state.lastAction = stamp() .. "not a valid number - nothing changed"; state.edit = nil; return end
    save()
    state.edit = nil
    pollReactor()
  elseif act == "esc" then state.edit = nil
  else e.buf = nb end
end

local function formKey(ch, code)
  local f = state.form
  if f.focus then
    local fd
    for _, x in ipairs(FORM) do if x.key == f.focus then fd = x end end
    local nb, act = typeKey(f.buf, ch, code, fd and fd.w - 1 or 30, false)
    if act == "enter" then commitFocus()
    elseif act == "esc" then f.focus = nil
    else f.buf = nb end
  elseif code == 28 or code == 156 then
    if formSave() then drawStatic() end
  elseif code == 1 then
    state.form = nil
    drawStatic()
  end
end

local function clickReactor(tx, ty)
  local hx, hy, hw, hh = holdRect()
  if inside(tx, ty, hx, hy, hw, hh) then
    if state.extOff and not (S.autoRecover or state.restartOk) then
      state.restartOk = true
      addLog("RESTART clicked - reactor turns on once the buffer is ready", C.good)
    elseif S.held then
      S.held = false
      local ok, err = setWork(true)
      addLog("Hold released - reactor ON" .. (ok and "" or (" FAILED: " .. tostring(err))), C.good)
    else
      S.held = true
      local ok, err = setWork(false)
      addLog("HOLD - reactor kept off" .. (ok and "" or (" FAILED: " .. tostring(err))), C.warn)
    end
    save()
    pollReactor()
    return
  end
  local rx, ry, rw, rh = recoverRect()
  if inside(tx, ty, rx, ry, rw, rh) then
    S.autoRecover = not S.autoRecover
    save()
    addLog("Auto-recover " .. (S.autoRecover and "ON" or "OFF"), C.text)
    return
  end
  for key, row in pairs(EDIT_ROWS) do
    if ty == row and tx >= 3 and tx < W - 35 then
      state.edit = { key = key, buf = "" }
      return
    end
  end
  state.edit = nil
end

local function clickForm(tx, ty)
  local f = state.form
  local v = f.vals
  local function hit(r) return inside(tx, ty, r[1], r[2], r[3], r[4]) end
  if hit(SAVE_R) then if formSave() then drawStatic() end; return end
  if hit(CANCEL_R) then state.form = nil; drawStatic(); return end
  if f.rule and hit(DEL_R) then formDelete(); drawStatic(); return end
  for _, fd in ipairs(FORM) do
    if ty == fd.row then
      if fd.key == "kind" then
        commitFocus()
        if tx >= FORM_IX and tx < FORM_IX + 6 then v.kind = "item"
        elseif tx >= FORM_IX + 7 and tx < FORM_IX + 14 then v.kind = "fluid" end
      elseif fd.key == "enabled" then
        commitFocus()
        if tx >= FORM_IX and tx < FORM_IX + 5 then v.enabled = not v.enabled end
      elseif tx >= FORM_IX and tx < FORM_IX + fd.w then
        commitFocus()
        f.focus, f.buf = fd.key, tostring(v[fd.key] or "")
      else
        commitFocus()
      end
      return
    end
  end
  commitFocus()
end

local function clickLM(tx, ty)
  if state.form then clickForm(tx, ty); return end
  if inside(tx, ty, ADD_RECT[1], ADD_RECT[2], ADD_RECT[3], ADD_RECT[4]) then
    openForm(nil); drawStatic(); return
  end
  if ty >= RULE_TOP and ty < RULE_TOP + RULE_ROWS and tx >= 2 and tx < W then
    local r = shownRules[ty - RULE_TOP + 1]
    if r then openForm(r); drawStatic() end
    return
  end
  if inside(tx, ty, LM_TOGGLE[1], LM_TOGGLE[2], LM_TOGGLE[3], LM_TOGGLE[4]) then
    S.lmEnabled = not S.lmEnabled
    save()
    addLog("Level maintain " .. (S.lmEnabled and "ON" or "PAUSED (running craft finishes)"), C.text)
    return
  end
  if inside(tx, ty, MODE_TOGGLE[1], MODE_TOGGLE[2], MODE_TOGGLE[3], MODE_TOGGLE[4]) then
    S.playerMode = (S.playerMode == "any") and "fusion" or "any"
    save()
    addLog("Player crafts pause the program: " .. (S.playerMode == "any" and "any player craft" or "only fusion ones"), C.text)
  end
end

local function click(tx, ty)
  if ty == 2 then
    for id, r in pairs(tabRects) do
      if inside(tx, ty, r[1], r[2], r[3], r[4]) then switchTab(id); return end
    end
  end
  if state.tab == "reactor" then clickReactor(tx, ty) else clickLM(tx, ty) end
end

----------------------------------------------------------------
-- MAIN LOOP
----------------------------------------------------------------
local function run()
  local maxW, maxH = gpu.maxResolution()
  W = math.min(config.resolution[1], maxW)
  H = math.min(config.resolution[2], maxH)
  BAR_W = W - 14
  gpu.setResolution(W, H)
  term.setCursorBlink(false)
  addLog("Started. " .. #S.rules .. " rule(s) loaded.", C.text)
  drawStatic()

  local frame, lastAE = 0, -math.huge
  while true do
    local now = computer.uptime()
    -- 1. buffer reading first, always
    if now - state.lastReactor >= config.pollInterval then pollReactor() end
    -- 2. AE: stock, player crafts, our crafts
    if now - lastAE >= config.aeInterval
        or (state.waitRule and state.door and now - lastAE >= 1) then
      lastAE = now
      local ok, err = pcall(aePoll)
      if not ok then
        ae.ok, ae.err = false, tostring(err)
        state.me = nil
        addLog("AE error: " .. tostring(err), C.bad)
      end
      guard()
    end
    if computer.uptime() - lastShare >= config.broadcastInterval then share() end

    frame = frame + 1
    render(frame)
    local ev, p1, p2, p3 = event.pull(config.frameInterval)
    if ev == "key_down" then
      if state.form then formKey(p2, p3)
      elseif state.edit then editKey(p2, p3)
      elseif p2 == 113 or p2 == 81 then break
      elseif p3 == 15 then switchTab(state.tab == "reactor" and "lm" or "reactor")
      end
    elseif ev == "touch" and p1 == gpu.getScreen() then
      click(math.floor(p2), math.floor(p3))
    end
  end
end

local ok, err = pcall(run)

if config.onExit == "off" and state.fusion then
  pcall(setWork, false)
  state.door = false
  pcall(share)
end

pcall(function()
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  gpu.setResolution(gpu.maxResolution())
  term.clear()
end)

if not ok and not tostring(err):find("interrupted") then
  io.stderr:write("fusionctl crashed: " .. tostring(err) .. "\n")
end
if config.onExit == "off" then
  print("fusionctl stopped - the fusion reactor was switched OFF.")
end
