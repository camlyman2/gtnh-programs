--[[
  spacectl.lua  -  Space Elevator pump control

  A new screen for the GTNH 2.9 Space Pumping scripts (Fox, samsonsin).
  The pumping logic is the same as the two wiki scripts; you switch between
  them on the screen:

    TARGET LEVELS    (Fox)        every fluid has its own target. A fluid is
                                  pumped when it falls below Threshold x target,
                                  highest priority first, up to its target.
    MEDIAN + OFFSET  (samsonsin)  one target for all fluids:
                                  Target = Median + Offset (default 10 GL),
                                  capped at 99% of a singularity cell. The pumps
                                  go to the highest priority, then the emptiest
                                  fluid, and each run is counted in advance so
                                  two pumps don't chase the same fluid.

  Per round (both modes): read the fluids in AE, pick the low ones, give each
  pump (MK-III first) a fluid: set planet + gas on all its threads, set the
  batch time, pulse "work allowed" once. When nothing is low, wait (3 min by
  default) and check again.

  Hardware:
    - Computer / server: CPU, memory, HDD with OpenOS, tier 3 GPU,
      tier 3 screen (160x50), keyboard
    - Adapter on every Pump Module controller (MK-I / MK-II / MK-III),
      all connected with OC cable
    - Adapter on the ME Controller (or an ME Interface) of the network that
      holds the pumped fluids

  Use:
    - Click a fluid to select it: set its priority (- / +), its target (Target
      Levels mode) or turn it OFF (never pumped, left out of the median).
    - Switch the mode, change the threshold / offset / batch times in SETTINGS.
    - Each pump card has ON / OFF (an OFF pump is never given a job).
    - PAUSE stops new jobs (running batches finish on their own).
  Numbers accept L suffixes: 500M, 10G, 1.5T, 2P, 4.5E (also k).

  Files: /home/spacectl.dat      Exit: Ctrl+C (the pumps just finish their batch)
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  DATA_FILE = "/home/spacectl.dat",
  AE_EVERY = 5,           -- seconds between AE reads for the display
  PUMP_EVERY = 1,         -- seconds between pump status reads
  PULSE = 0.2,            -- seconds "work allowed" stays on to start one batch
  GRACE = 2,              -- a pump counts as busy this long after its start pulse
  NO_PUMP_RETRY = 10,     -- seconds between retries when no pump is usable
  ME_ADDRESS = nil,       -- nil = first ME controller / interface found
  LOG_MAX = 80,
  MAX_BATCH = 128,        -- the pump modules cap a batch at 128 seconds
}

-- defaults for SETTINGS (changed on the screen, saved in DATA_FILE)
local DEFAULTS = {
  mode = "target",        -- "target" | "median"
  threshold = 0.75,       -- Target Levels: start pumping below this part of the target
  defTarget = 1e10,       -- Target Levels: target for a fluid you haven't set
  batchT = 30,            -- Target Levels: max seconds per batch
  offset = 10e9,          -- Median: added to the median
  cell = 4.61e18,         -- Median: singularity cell size (target is capped at 99%)
  batchM = 60,            -- Median: max seconds per batch
  idle = 180,             -- seconds to wait when everything is at target
}

-- planet, gas, rate (L/s per thread at 1x) - from the wiki scripts, do not change
local FLUIDS = {
  { "Chlorobenzene",     2, 1, 896000 },
  { "Ender Goo",         3, 1, 32000 },
  { "Very Heavy Oil",    3, 2, 1400000 },
  { "Lava",              3, 3, 1800000 },
  { "Natural Gas",       3, 4, 1400000 },
  { "Sulfuric Acid",     4, 1, 784000 },
  { "Molten Iron",       4, 2, 896000 },
  { "Oil",               4, 3, 1400000 },
  { "Heavy Oil",         4, 4, 1792000 },
  { "Molten Lead",       4, 5, 896000 },
  { "Raw Oil",           4, 6, 1400000 },
  { "Light Oil",         4, 7, 780000 },
  { "Carbon Dioxide",    4, 8, 1680000 },
  { "Carbon Monoxide",   5, 1, 4480000 },
  { "Helium-3",          5, 2, 2800000 },
  { "Salt Water",        5, 3, 2800000 },
  { "Helium",            5, 4, 1400000 },
  { "Liquid Oxygen",     5, 5, 896000 },
  { "Neon",              5, 6, 32000 },
  { "Argon",             5, 7, 32000 },
  { "Krypton",           5, 8, 8000 },
  { "Methane",           5, 9, 1792000 },
  { "Hydrogen Sulfide",  5, 10, 392000 },
  { "Ethane",            5, 11, 1194000 },
  { "Deuterium",         6, 1, 1568000 },
  { "Tritium",           6, 2, 240000 },
  { "Ammonia",           6, 3, 240000 },
  { "Xenon",             6, 4, 16000 },
  { "Ethylene",          6, 5, 1792000 },
  { "Hydrofluoric Acid", 7, 1, 672000 },
  { "Fluorine",          7, 2, 1792000 },
  { "Nitrogen",          7, 3, 1792000 },
  { "Oxygen",            7, 4, 1792000 },
  { "Hydrogen",          8, 1, 1568000 },
  { "Liquid Air",        8, 2, 875000 },
  { "Molten Copper",     8, 3, 672000 },
  { "Unknown Liquid",    8, 4, 672000 },
  { "Distilled Water",   8, 5, 17920000 },
  { "Radon",             8, 6, 64000 },
  { "Molten Tin",        8, 7, 672000 },
}

-- pump module tiers - from the wiki scripts
local TIERS = {
  projectmodulepumpt1 = { tier = 1, name = "MK-I",   threads = 1, mult = 4 },
  projectmodulepumpt2 = { tier = 2, name = "MK-II",  threads = 4, mult = 16 },
  projectmodulepumpt3 = { tier = 3, name = "MK-III", threads = 4, mult = 256 },
}

--------------------------------------------------------------- MODULES
local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local serialization = require("serialization")
local unicode       = require("unicode")
local term          = require("term")
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

------------------------------------------------------------- SCREEN BUFFER
-- Everything is drawn into memory; flush() sends only the changed cells (no flicker).
local rgpu = component.gpu
local gpu
do
  local SW, SH = rgpu.getResolution()
  local P = 16777216
  local wc, wk, hc, hk, lo, hi = {}, {}, {}, {}, {}, {}
  local cf, cb, rf, rb = 0xFFFFFF, 0x000000, nil, nil
  local CH = "[\0-\127\194-\244][\128-\191]*"
  local function touch(y, a, b)
    if not lo[y] or a < lo[y] then lo[y] = a end
    if not hi[y] or b > hi[y] then hi[y] = b end
  end
  gpu = setmetatable({}, { __index = rgpu })
  function gpu.setForeground(c) cf = c end
  function gpu.setBackground(c) cb = c end
  function gpu.set(x, y, s)
    if y < 1 or y > SH then return end
    local k, i, base, first = cf * P + cb, 0, (y - 1) * SW, nil
    for ch in s:gmatch(CH) do
      local xx = x + i
      if xx >= 1 and xx <= SW then wc[base + xx], wk[base + xx] = ch, k; first = first or xx end
      i = i + 1
    end
    if first then touch(y, first, min(SW, x + i - 1)) end
  end
  function gpu.fill(x, y, w, h, ch)
    local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(1, y), min(SH, y + h - 1)
    if x1 > x2 or y1 > y2 then return end
    local k = cf * P + cb
    for yy = y1, y2 do
      local base = (yy - 1) * SW
      for xx = x1, x2 do wc[base + xx], wk[base + xx] = ch or " ", k end
      touch(yy, x1, x2)
    end
  end
  function gpu.setResolution(w, h)
    local ok = rgpu.setResolution(w, h)
    SW, SH = w, h
    wc, wk, hc, hk, lo, hi, rf, rb = {}, {}, {}, {}, {}, {}, nil, nil
    return ok
  end
  function gpu.flush()
    for y = 1, SH do
      local a = lo[y]
      if a then
        local b = hi[y]
        lo[y], hi[y] = nil, nil
        local base, x = (y - 1) * SW, a
        while x <= b do
          local i = base + x
          local c, k = wc[i], wk[i]
          if c ~= nil and (c ~= hc[i] or k ~= hk[i]) then
            local parts = { c }
            hc[i], hk[i] = c, k
            local x2 = x + 1
            while x2 <= b do
              local j = base + x2
              if wk[j] ~= k or wc[j] == nil then break end
              parts[#parts + 1] = wc[j]
              hc[j], hk[j] = wc[j], k
              x2 = x2 + 1
            end
            local bgc = k % P
            local fgc = (k - bgc) / P
            if bgc ~= rb then rgpu.setBackground(bgc); rb = bgc end
            if fgc ~= rf then rgpu.setForeground(fgc); rf = fgc end
            rgpu.set(x, y, table.concat(parts))
            x = x2
          else
            x = x + 1
          end
        end
      end
    end
  end
end

------------------------------------------------------------- DRAW HELPERS
local W, H = 160, 50
-- "orbit" palette: near-black space, cyan + orange accents
local C = {
  bg = 0x05070F, panel = 0x0D1324, head = 0x18213A, line = 0x263150, text = 0xE6EAF2, dim = 0x7D88A3,
  cyan = 0x38BDF8, cyan2 = 0x0C4A6E, orange = 0xFB923C, orange2 = 0x7C2D12, green = 0x4ADE80,
  amber = 0xFBBF24, red = 0xF87171, white = 0xFFFFFF, black = 0x000000, field = 0x03050B,
  focus = 0x123A5C, sel = 0x1B2D4D, planet = 0x111A30, off = 0x3A4256,
}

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
local function text(x, y, s, f, b) gpu.setBackground(b); gpu.setForeground(f); gpu.set(x, y, s) end
local function textW(x, y, w, s, f, b, align) if w > 0 then text(x, y, fit(s, w, align), f, b) end end
local function fill(x, y, w, h, b) gpu.setBackground(b); gpu.fill(x, y, w, h, " ") end

local regions = {}
local function region(x, y, w, h, fn) regions[#regions + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
local function hit(x, y)
  for i = #regions, 1, -1 do
    local r = regions[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.fn(x, y); return true end
  end
end
local function btn(x, y, label, b, fn, f)
  local w = unicode.len(label) + 2
  text(x, y, " " .. label .. " ", f or C.white, b)
  region(x, y, w, 1, fn)
  return x + w + 1
end
local function header(x, y, w, title, right)
  fill(x, y, w, 1, C.head)
  text(x, y, "▌", C.cyan, C.head)
  textW(x + 2, y, w - 3, title, C.text, C.head)
  if right then textW(x + w - unicode.len(right) - 1, y, unicode.len(right), right, C.dim, C.head) end
end
local function bar(x, y, w, frac, col, bgc, mark)
  frac = max(0, min(1, frac or 0))
  local n = floor(frac * w + 0.5)
  local s = {}
  for i = 1, w do s[i] = i <= n and "█" or "░" end
  if n > 0 then text(x, y, table.concat(s, "", 1, n), col, bgc) end
  if w - n > 0 then text(x + n, y, table.concat(s, "", n + 1, w), C.line, bgc) end
  if mark then                                   -- a tick at a fraction (threshold)
    local mx = x + max(0, min(w - 1, floor(mark * w + 0.5) - 1))
    text(mx, y, "│", C.orange, mx < x + n and col or bgc)
  end
end

-- litres with SI prefixes, like the wiki script (but shorter)
local PREFIX = { "", "k", "M", "G", "T", "P", "E", "Z" }
local function L(n, dec)
  if n == nil then return "?" end
  local v, i = math.abs(n), 1
  while v >= 1000 and i < #PREFIX do v = v / 1000; i = i + 1 end
  if n < 0 then v = -v end
  if i == 1 then return string.format("%d L", floor(v + 0.5)) end
  return string.format("%." .. (dec or 2) .. "f %sL", v, PREFIX[i])
end
local function pct(f)
  if f == nil then return "?" end
  if f >= 9.995 then return ">999%" end
  return string.format("%d%%", floor(f * 100 + 0.5))
end
-- "10G", "1.5T", "4.61e18", "750,000" -> litres
local MULT = { k = 1e3, m = 1e6, g = 1e9, b = 1e9, t = 1e12, p = 1e15, e = 1e18 }
local function parseL(s)
  s = tostring(s or ""):lower():gsub("[,%s_]", ""):gsub("l$", "")
  if s == "" then return nil end
  local v = tonumber(s)
  if not v then
    local m = MULT[s:sub(-1)]
    if not m then return nil end
    v = tonumber(s:sub(1, -2))
    if not v then return nil end
    v = v * m
  end
  if v < 0 then return nil end
  return v
end
local function dur(s)
  s = floor(max(0, s))
  if s < 60 then return s .. "s" end
  if s < 3600 then return floor(s / 60) .. "m " .. (s % 60) .. "s" end
  return floor(s / 3600) .. "h " .. floor(s % 3600 / 60) .. "m"
end
local function ago(t)
  if not t then return "never" end
  return dur(computer.uptime() - t) .. " ago"
end
local function clock()
  local s = floor(computer.uptime())
  return string.format("%02d:%02d:%02d", floor(s / 3600) % 100, floor(s / 60) % 60, s % 60)
end

------------------------------------------------------------------ DATA
-- D.fl[label] = { prio, target, off }      D.pumpOff[address] = true
local D = { fl = {}, pumpOff = {}, paused = false }
for k, v in pairs(DEFAULTS) do D[k] = v end

local FL, BYNAME = {}, {}                          -- runtime fluid records
for i, r in ipairs(FLUIDS) do
  local f = { i = i, label = r[1], planet = r[2], gas = r[3], rate = r[4], lc = r[1]:lower() }
  FL[i], BYNAME[f.lc] = f, f
end

local S = {
  amt = {}, aeAt = nil, aeErr = nil, lastAE = -99, lastPump = -99,
  pumps = {}, me = nil,
  phase = "start", nextCheck = 0, round = nil, roundNo = 0,
  medLabel = nil, medAmt = nil, mTarget = nil,     -- median mode, last round
  pumping = {},                                    -- label -> pump (running now)
  added = {}, jobs = {}, totalJobs = 0,            -- this session
  log = {}, sel = nil, pumpScroll = 0, msg = nil, msgAt = 0, msgBad = false,
}
local E = { focus = nil }                          -- form fields (text)

local function cfgOf(f)
  local c = D.fl[f.label]
  if not c then c = { prio = 0, target = D.defTarget, off = false }; D.fl[f.label] = c end
  return c
end

local function save()
  local ok, s = pcall(serialization.serialize, D)
  if not ok then return end
  local fh = io.open(CONFIG.DATA_FILE, "w")
  if fh then fh:write(s); fh:close() end
end
local function load()
  local fh = io.open(CONFIG.DATA_FILE, "r")
  if fh then
    local raw = fh:read("*a"); fh:close()
    local ok, t = pcall(serialization.unserialize, raw)
    if ok and type(t) == "table" then for k, v in pairs(t) do D[k] = v end end
  end
  if type(D.fl) ~= "table" then D.fl = {} end
  if type(D.pumpOff) ~= "table" then D.pumpOff = {} end
  for k, v in pairs(DEFAULTS) do if type(D[k]) ~= type(v) then D[k] = v end end
  if D.mode ~= "median" then D.mode = "target" end
  for _, f in ipairs(FL) do cfgOf(f) end
end

local function logLine(s, kind)
  S.log[#S.log + 1] = { t = computer.uptime(), c = clock(), s = s, kind = kind }
  while #S.log > CONFIG.LOG_MAX do table.remove(S.log, 1) end
end
local function flash(m, bad) S.msg, S.msgAt, S.msgBad = m, computer.uptime(), bad end

------------------------------------------------------------ COMPONENTS
local function findME()
  S.me = nil
  if CONFIG.ME_ADDRESS then
    local ok, p = pcall(component.proxy, component.get(CONFIG.ME_ADDRESS))
    if ok and p then S.me = p end
  end
  if not S.me then
    for _, kind in ipairs({ "me_controller", "me_interface" }) do
      local a = component.list(kind)()
      if a then S.me = component.proxy(a); break end
    end
  end
end

local function findPumps()
  local old = {}
  for _, p in ipairs(S.pumps) do old[p.addr] = p end
  local list = {}
  for addr in component.list("gt_machine") do
    local m = component.proxy(addr)
    local ok, name = pcall(m.getName)
    local t = ok and TIERS[name]
    if t then
      local p = old[addr] or { addr = addr, module = m }
      p.module, p.tier, p.tname, p.threads, p.mult = m, t.tier, t.name, t.threads, t.mult
      p.offline = false
      list[#list + 1] = p
    end
  end
  -- MK-III first (like the wiki script); same tier: stable by address
  table.sort(list, function(a, b)
    if a.tier ~= b.tier then return a.tier > b.tier end
    return a.addr < b.addr
  end)
  local n = {}
  for _, p in ipairs(list) do
    n[p.tier] = (n[p.tier] or 0) + 1
    p.label = p.tname .. " #" .. n[p.tier]
  end
  S.pumps = list
end

local function findComponents() findME(); findPumps() end

------------------------------------------------------------------ AE
local function readAE()
  S.lastAE = computer.uptime()
  if not S.me then S.aeErr = "No ME Controller / Interface (Adapter) found"; return nil end
  local ok, list = pcall(S.me.getFluidsInNetwork)
  if not ok or type(list) ~= "table" then S.aeErr = "AE did not answer: " .. tostring(list); return nil end
  local amt = {}
  for _, f in ipairs(FL) do amt[f.label] = 0 end
  for i = 1, (list.n or #list) do
    local x = list[i]
    if x then
      local f = BYNAME[tostring(x.label or ""):lower()]
      if f then amt[f.label] = amt[f.label] + (tonumber(x.amount) or 0) end
    end
  end
  S.amt, S.aeAt, S.aeErr = amt, computer.uptime(), nil
  return amt
end

--------------------------------------------------------------- PUMPS
local function usable(p) return not D.pumpOff[p.addr] and not p.offline end

-- true while the pump is running a batch (records the finished job)
local function busy(p)
  if p.offline then return false end
  if p.job and computer.uptime() - p.job.started < CONFIG.GRACE then return true end
  local ok, act = pcall(p.module.isMachineActive)
  if not ok then
    p.offline = true
    logLine(p.label .. " stopped answering (adapter / chunk?)", "bad")
    return false
  end
  p.active = act and true or false
  if not act and p.job then
    p.last, p.job = p.job, nil
    if S.pumping[p.last.label] == p then S.pumping[p.last.label] = nil end
  end
  return p.active
end

local function pollPumps()
  S.lastPump = computer.uptime()
  for _, p in ipairs(S.pumps) do busy(p) end
end

-- GTNH 2.9: setParameter("recipe0.planetType", v) - older packs: setParameters(hatch, index, v)
local function configure(m, threads, f, batch)
  if m.setParameter then
    for i = 0, threads - 1 do
      m.setParameter("recipe" .. i .. ".planetType", f.planet)
      m.setParameter("recipe" .. i .. ".gasType", f.gas)
    end
    m.setParameter("batch", batch)
  elseif m.setParameters then
    for i = 0, threads - 1 do
      m.setParameters(2 * i, 0, f.planet)
      m.setParameters(2 * i, 1, f.gas)
    end
    m.setParameters(9, 1, batch)
  else
    error("this pump has no setParameter function", 0)
  end
end

-- set planet + gas on every thread, batch time, pulse once (wiki scripts)
local function startJob(p, f, batch, gain)
  local m = p.module
  local ok, err = pcall(function()
    configure(m, p.threads, f, batch)
    m.setWorkAllowed(true)
    os.sleep(CONFIG.PULSE)
    m.setWorkAllowed(false)
  end)
  if not ok then
    pcall(m.setWorkAllowed, false)
    p.offline = true
    logLine(p.label .. ": could not start " .. f.label .. " (" .. tostring(err) .. ")", "bad")
    return false
  end
  p.job = { label = f.label, planet = f.planet, gas = f.gas, batch = batch, gain = gain, started = computer.uptime() }
  S.pumping[f.label] = p
  S.added[f.label] = (S.added[f.label] or 0) + gain
  S.jobs[f.label] = (S.jobs[f.label] or 0) + 1
  S.totalJobs = S.totalJobs + 1
  logLine(string.format("%-9s → %-17s P%d·G%-2d  %3ds  +%s", p.label, f.label, f.planet, f.gas, batch, L(gain)), "job")
  return true
end

----------------------------------------------------------- SCHEDULER
-- One round = one pass of the wiki script's main loop. Turned into steps so the
-- screen keeps working while the script would be sleeping / waiting for a pump.
local function tracked(f) return not cfgOf(f).off end

local function anyUsable()
  for _, p in ipairs(S.pumps) do if usable(p) then return true end end
  return false
end

local function goIdle(why)
  S.phase, S.round = "idle", nil
  S.nextCheck = computer.uptime() + D.idle
  logLine(why .. " - next check in " .. dur(D.idle), "idle")
end

local function startRound()
  S.round = nil
  if D.paused then S.phase = "paused"; return end
  if not anyUsable() then
    S.phase, S.nextCheck = "nopumps", computer.uptime() + CONFIG.NO_PUMP_RETRY
    return
  end
  local amt = readAE()
  if not amt then S.phase, S.nextCheck = "aewait", computer.uptime() + CONFIG.AE_EVERY; return end
  S.roundNo = S.roundNo + 1
  local work, low = {}, {}
  for _, f in ipairs(FL) do work[f.label] = amt[f.label] end

  if D.mode == "median" then
    -- median of the tracked fluids (wiki: element ceil(n/2) of the sorted list)
    local arr = {}
    for _, f in ipairs(FL) do if tracked(f) then arr[#arr + 1] = f end end
    table.sort(arr, function(a, b) return work[a.label] < work[b.label] end)
    local maxStore = D.cell * 0.99
    local med = arr[ceil(#arr / 2)]
    if med then
      S.medLabel, S.medAmt = med.label, work[med.label]
      S.mTarget = min(work[med.label] + D.offset, maxStore)
    else
      S.medLabel, S.medAmt, S.mTarget = nil, nil, maxStore
    end
    for _, f in ipairs(arr) do if work[f.label] < S.mTarget then low[#low + 1] = f end end
  else
    for _, f in ipairs(FL) do
      local c = cfgOf(f)
      if tracked(f) and c.target > 0 and work[f.label] < D.threshold * c.target then low[#low + 1] = f end
    end
    -- highest priority first (ties: the emptiest compared with its target)
    table.sort(low, function(a, b)
      local ca, cb = cfgOf(a), cfgOf(b)
      if ca.prio ~= cb.prio then return ca.prio > cb.prio end
      return work[a.label] / ca.target < work[b.label] / cb.target
    end)
  end

  if #low == 0 then
    goIdle(D.mode == "median" and ("Everything is at the target (" .. L(S.mTarget) .. ")") or "Everything is above its threshold")
    return
  end
  S.round = { low = low, work = work, ptr = 1, c = 1, mode = D.mode }
  S.phase = "assign"
end

-- the next fluid for this pump, or nil
local function pickFluid(R, p)
  if R.mode == "median" then
    local target, work = S.mTarget, R.work
    -- drop fluids that the runs given out this round already bring to the target
    for i = #R.low, 1, -1 do
      local g = R.low[i]
      if work[g.label] >= target or cfgOf(g).off then table.remove(R.low, i) end
    end
    table.sort(R.low, function(a, b)
      local pa, pb = cfgOf(a).prio, cfgOf(b).prio
      if pa ~= pb then return pa > pb end
      return work[a.label] < work[b.label]
    end)
    local f = R.low[1]
    if not f then return nil end
    local rate = f.rate * p.mult
    local batch = max(1, min(D.batchM, CONFIG.MAX_BATCH, ceil((D.cell * 0.99 - work[f.label]) / rate)))
    local gain = batch * rate
    work[f.label] = work[f.label] + gain           -- counted in advance (wiki script)
    return f, batch, gain
  else
    local f = R.low[R.c]
    while f and cfgOf(f).off do R.c = R.c + 1; f = R.low[R.c] end   -- turned off mid-round
    if not f then return nil end
    R.c = R.c + 1
    local rate = f.rate * p.mult
    local batch = max(1, min(D.batchT, CONFIG.MAX_BATCH, ceil((cfgOf(f).target - R.work[f.label]) / rate)))
    return f, batch, batch * rate
  end
end

local function step()
  local up = computer.uptime()
  local ph = S.phase
  if ph == "start" then startRound(); return end
  if ph == "paused" then if not D.paused then startRound() end; return end
  if D.paused and ph ~= "assign" then S.phase, S.round = "paused", nil; return end
  if ph == "idle" or ph == "nopumps" or ph == "aewait" then
    if up >= S.nextCheck then startRound() end
    return
  end
  if ph == "drain" then                            -- Target Levels: wait for every pump
    for _, p in ipairs(S.pumps) do if usable(p) and busy(p) then return end end
    startRound()
    return
  end
  if ph == "assign" then
    local R = S.round
    if D.paused or R.mode ~= D.mode then S.phase, S.round = D.paused and "paused" or "start", nil; return end
    while R.ptr <= #S.pumps do
      local p = S.pumps[R.ptr]
      if usable(p) then
        if busy(p) then S.waitOn = p.label; return end   -- wait for this pump (wiki: os.sleep loop)
        local f, batch, gain = pickFluid(R, p)
        if not f then break end
        startJob(p, f, batch, gain)
      end
      R.ptr = R.ptr + 1
    end
    S.waitOn = nil
    -- all pumps have a job (or nothing is left)
    if R.mode == "median" then startRound() else S.phase = "drain" end
  end
end

------------------------------------------------------------- ACTIONS
local function selected() return S.sel and FL[S.sel] end

local function setField(id, v) E[id] = v end
local function loadSettings()
  E.threshold = tostring(floor(D.threshold * 100 + 0.5))
  E.defTarget = L(D.defTarget):gsub(" ", "")
  E.batchT = tostring(D.batchT)
  E.offset = L(D.offset):gsub(" ", "")
  E.cell = L(D.cell):gsub(" ", "")
  E.batchM = tostring(D.batchM)
  E.idle = tostring(D.idle)
end
local function loadFluidForm(f)
  if not f then return end
  E.ftarget = L(cfgOf(f).target):gsub(" ", "")
end
local function selectFluid(f)
  S.sel = f and f.i or nil
  E.focus = nil
  loadFluidForm(f)
end

local function newRoundSoon()
  if S.phase ~= "assign" then S.phase = "start" end
end

local function saveFluid()
  local f = selected()
  if not f then return end
  local v = parseL(E.ftarget)
  if not v or v <= 0 then flash("Target needs a number like 10G, 500M, 1.5T", true); return end
  cfgOf(f).target = v
  save(); E.focus = nil
  loadFluidForm(f)
  flash(f.label .. ": target " .. L(v))
  if D.mode == "target" and S.phase == "idle" then newRoundSoon() end
end

local function setPrio(f, d)
  local c = cfgOf(f)
  c.prio = max(0, min(99, c.prio + d))
  save()
  flash(f.label .. ": priority " .. c.prio)
end

local function toggleFluid(f)
  local c = cfgOf(f)
  c.off = not c.off
  save()
  flash(f.label .. (c.off and ": OFF (never pumped" .. (D.mode == "median" and ", left out of the median)" or ")") or ": ON"))
end

local function saveSettings()
  local th = tonumber(E.threshold)
  local dt, of, ce = parseL(E.defTarget), parseL(E.offset), parseL(E.cell)
  local bt, bm, id = tonumber(E.batchT), tonumber(E.batchM), tonumber(E.idle)
  if not th or th <= 0 or th > 100 then flash("Threshold is a % from 1 to 100", true); return end
  if not dt or dt <= 0 then flash("Default target needs a number like 10G", true); return end
  if not of then flash("Offset needs a number like 10G", true); return end
  if not ce or ce <= 0 then flash("Cell size needs a number like 4.61E", true); return end
  if not bt or bt < 1 or not bm or bm < 1 then flash("Batch times are whole seconds (1 or more)", true); return end
  if bt > CONFIG.MAX_BATCH or bm > CONFIG.MAX_BATCH then flash("The pumps allow at most " .. CONFIG.MAX_BATCH .. " s per batch", true); return end
  if not id or id < 5 then flash("Idle wait is at least 5 seconds", true); return end
  D.threshold, D.offset, D.cell = th / 100, of, ce
  D.defTarget, D.batchT, D.batchM, D.idle = dt, floor(bt), floor(bm), floor(id)
  save(); E.focus = nil
  loadSettings()
  flash("Settings saved")
  if S.phase == "idle" then S.nextCheck = min(S.nextCheck, computer.uptime() + D.idle) end
end

local function setAllTargets()
  local v = parseL(E.defTarget)
  if not v or v <= 0 then flash("Type the target in Default target first (10G ...)", true); return end
  for _, f in ipairs(FL) do cfgOf(f).target = v end
  D.defTarget = v
  save(); loadSettings(); loadFluidForm(selected())
  flash("Every fluid's target is now " .. L(v))
end

local function setMode(m)
  if D.mode == m then return end
  D.mode = m
  save()
  logLine("Mode: " .. (m == "median" and "MEDIAN + OFFSET" or "TARGET LEVELS"), "mode")
  flash("Mode: " .. (m == "median" and "Median + Offset" or "Target Levels") .. " (from the next pump)")
  S.phase = "start"
end

------------------------------------------------------------- DRAWING
local COLS = { { x = 2, planets = { 2, 3, 4, 5 } }, { x = 54, planets = { 6, 7, 8 } } }
local CW = 51                                       -- fluid column width
local PX, PW = 106, 54                              -- right panel

-- level fraction and "start" mark of a fluid, in the current mode
local function levelOf(f)
  local a, c = S.amt[f.label], cfgOf(f)
  if a == nil then return nil end
  if D.mode == "median" then
    local t = S.mTarget
    if not t or t <= 0 then return nil end
    return a / t, nil, a < t, t
  end
  return a / c.target, D.threshold, a < D.threshold * c.target, c.target
end

local function statusOf(f)
  local c = cfgOf(f)
  if c.off then return "·", C.dim, "OFF" end
  local p = S.pumping[f.label]
  if p then return "●", C.cyan, "pumping on " .. p.label end
  local frac, _, low = levelOf(f)
  if frac == nil then return " ", C.dim, "no AE reading" end
  if low then return "◷", C.amber, D.mode == "median" and "below the target" or "below the threshold" end
  return "✓", C.green, "stocked"
end

local function drawHeader()
  fill(1, 1, W, 3, C.panel)
  fill(1, 1, W, 1, C.cyan2)
  text(2, 1, " ▲ SPACE ELEVATOR · PUMP CONTROL ", C.black, C.cyan)
  local aeTxt = S.aeErr and ("AE: " .. S.aeErr) or ("AE read " .. ago(S.aeAt))
  textW(W - 71, 1, 70, aeTxt .. "  ", S.aeErr and C.amber or C.white, C.cyan2, "right")

  -- line 2: mode + how the target is set
  local mx = 2
  if D.mode == "median" then
    text(mx, 2, " MEDIAN + OFFSET ", C.black, C.orange)
    local s
    if S.medLabel then
      s = "Target = median " .. L(S.medAmt) .. " (" .. S.medLabel .. ") + offset " .. L(D.offset) ..
        " = " .. L(S.mTarget) .. (S.mTarget >= D.cell * 0.99 and "  (capped at 99% of a cell)" or "")
    else
      s = "Target = median + offset " .. L(D.offset) .. "  (set at the next round)"
    end
    textW(mx + 18, 2, 120, s, C.text, C.panel)
  else
    text(mx, 2, " TARGET LEVELS ", C.black, C.cyan)
    textW(mx + 16, 2, 120, "Each fluid is pumped when it drops below " .. floor(D.threshold * 100 + 0.5) ..
      "% of its own target, up to the target", C.text, C.panel)
  end

  -- line 3: what the controller is doing
  local up = computer.uptime()
  local ph, s, col = S.phase, "", C.dim
  local running = 0
  for _, p in ipairs(S.pumps) do if p.job then running = running + 1 end end
  if D.paused then s, col = "PAUSED - no new jobs" .. (running > 0 and (" (" .. running .. " batch(es) finishing)") or ""), C.amber
  elseif ph == "assign" then
    s, col = "Round " .. S.roundNo .. ": " .. (S.waitOn and ("next job waits for " .. S.waitOn .. " to finish") or "giving out jobs") ..
      " · " .. running .. " pump(s) running", C.cyan
  elseif ph == "drain" then s, col = "Round " .. S.roundNo .. ": waiting for " .. running .. " pump(s) to finish", C.cyan
  elseif ph == "idle" then s, col = "Idle - next check in " .. dur(S.nextCheck - up), C.green
  elseif ph == "nopumps" then s, col = "No usable pump module - check the adapters / turn a pump ON", C.red
  elseif ph == "aewait" then s, col = "Waiting for AE - " .. tostring(S.aeErr), C.red
  else s = "Starting" end
  textW(2, 3, 100, s, col, C.panel)
  local tot = 0
  for _, v in pairs(S.added) do tot = tot + v end
  textW(104, 3, W - 105, S.totalJobs .. " jobs · " .. L(tot) .. " pumped this session", C.dim, C.panel, "right")
end

local function drawFluidRow(f, x, y)
  local sel = S.sel == f.i
  local c = cfgOf(f)
  local bgc = sel and C.sel or C.bg
  fill(x, y, CW, 1, bgc)
  local g, gc = statusOf(f)
  text(x, y, g, gc, bgc)
  local frac, mark, low = levelOf(f)
  textW(x + 2, y, 17, f.label, c.off and C.off or (sel and C.white or C.text), bgc)
  textW(x + 20, y, 8, S.amt[f.label] and L(S.amt[f.label], 1) or "?", c.off and C.off or C.dim, bgc, "right")
  if c.off then
    textW(x + 29, y, 10, "off", C.off, bgc)
  else
    bar(x + 29, y, 10, frac, S.pumping[f.label] and C.cyan or (low and C.amber or C.green), bgc, mark)
    textW(x + 40, y, 5, pct(frac), low and C.amber or C.dim, bgc, "right")
  end
  if c.prio > 0 then textW(x + 46, y, 4, "p" .. c.prio, C.orange, bgc, "right") end
  region(x, y, CW, 1, function() selectFluid(f) end)
end

local function drawFluids()
  for ci, col in ipairs(COLS) do
    header(col.x, 4, CW, ci == 1 and "FLUIDS · PLANETS 2-5" or "FLUIDS · PLANETS 6-8",
      D.mode == "median" and "level / target" or "level / own target")
    fill(col.x, 5, CW, 29, C.bg)
    local y = 5
    for _, pl in ipairs(col.planets) do
      fill(col.x, y, CW, 1, C.planet)
      local n, low = 0, 0
      for _, f in ipairs(FL) do
        if f.planet == pl then
          n = n + 1
          local _, _, l = levelOf(f)
          if l and not cfgOf(f).off then low = low + 1 end
        end
      end
      textW(col.x + 1, y, 20, "PLANET " .. pl, C.cyan, C.planet)
      textW(col.x + 22, y, CW - 23, n .. " gases" .. (low > 0 and (" · " .. low .. " low") or ""),
        low > 0 and C.amber or C.dim, C.planet, "right")
      y = y + 1
      for _, f in ipairs(FL) do
        if f.planet == pl then drawFluidRow(f, col.x, y); y = y + 1 end
      end
    end
  end
  -- legend under the short column
  local lx, ly = COLS[2].x, 25
  textW(lx + 1, ly + 1, CW - 2, "● pumping   ◷ low   ✓ stocked   · off", C.dim, C.bg)
  textW(lx + 1, ly + 2, CW - 2, D.mode == "median" and "Bar: level compared with the shared target" or
    "Bar: level / target  · orange │ = threshold", C.dim, C.bg)
  textW(lx + 1, ly + 3, CW - 2, "pN = priority (higher is pumped first)", C.dim, C.bg)
  textW(lx + 1, ly + 5, CW - 2, "Click a fluid to edit it →", C.dim, C.bg)
end

local PROWS = 8                                   -- pump cards visible (2 lines each)
local function drawPumps()
  local n = #S.pumps
  local maxScroll = max(0, n - PROWS)
  S.pumpScroll = max(0, min(S.pumpScroll, maxScroll))
  header(PX, 4, PW, "PUMP MODULES", n .. " found" .. (maxScroll > 0 and " · scroll" or ""))
  fill(PX, 5, PW, PROWS * 2, C.panel)
  if n == 0 then
    textW(PX + 2, 6, PW - 4, "No Pump Module found.", C.red, C.panel)
    textW(PX + 2, 7, PW - 4, "Put an Adapter on each pump module controller,", C.dim, C.panel)
    textW(PX + 2, 8, PW - 4, "connect it with cable, then press Rescan.", C.dim, C.panel)
    return
  end
  local up = computer.uptime()
  for k = 1, PROWS do
    local p = S.pumps[S.pumpScroll + k]
    if not p then break end
    local y = 5 + (k - 1) * 2
    local on = not D.pumpOff[p.addr]
    btn(PX + 1, y, on and "ON " or "OFF", on and C.cyan2 or C.off, function()
      D.pumpOff[p.addr] = on or nil
      save()
      flash(p.label .. (on and " OFF - gets no new jobs" or " ON"))
      if not on and (S.phase == "nopumps") then S.phase = "start" end
    end)
    textW(PX + 7, y, 10, p.label, C.text, C.panel)
    textW(PX + 17, y, 12, p.threads .. "×" .. p.mult .. "x", C.dim, C.panel)
    if p.offline then
      textW(PX + 29, y, PW - 30, "! not answering", C.red, C.panel)
      textW(PX + 7, y + 1, PW - 8, "check its adapter / chunk loading, then Rescan", C.dim, C.panel)
    elseif p.job then
      local j = p.job
      textW(PX + 29, y, PW - 30, "● " .. j.label .. " P" .. j.planet .. "·G" .. j.gas, C.cyan, C.panel)
      local el = up - j.started
      bar(PX + 7, y + 1, 22, el / j.batch, C.cyan, C.panel)
      textW(PX + 30, y + 1, PW - 31, floor(min(el, j.batch)) .. "/" .. j.batch .. "s  +" .. L(j.gain), C.dim, C.panel)
    elseif p.active then
      textW(PX + 29, y, PW - 30, "● running (started by hand)", C.amber, C.panel)
    else
      textW(PX + 29, y, PW - 30, on and "idle" or "off", C.dim, C.panel)
      if p.last then
        textW(PX + 7, y + 1, PW - 8, "last: " .. p.last.label .. " +" .. L(p.last.gain), C.off, C.panel)
      end
    end
  end
end

local function field(id, x, y, w, value)
  local f = E.focus == id
  textW(x, y, w, " " .. (value or "") .. (f and "_" or ""), f and C.white or C.text, f and C.focus or C.field)
  region(x, y, w, 1, function() E.focus = id end)
end

local function drawFluidPanel()
  fill(PX, 22, PW, 12, C.panel)
  local f = selected()
  header(PX, 22, PW, f and ("FLUID · " .. f.label) or "FLUID")
  local lx = PX + 2
  if not f then
    textW(lx, 24, PW - 4, "Click a fluid on the left to:", C.text, C.panel)
    textW(lx, 25, PW - 4, "· set its priority (higher is pumped first)", C.dim, C.panel)
    textW(lx, 26, PW - 4, "· set its own target (Target Levels mode)", C.dim, C.panel)
    textW(lx, 27, PW - 4, "· turn it OFF (never pumped)", C.dim, C.panel)
    return
  end
  local c = cfgOf(f)
  local _, gc, st = statusOf(f)
  textW(lx, 23, PW - 4, "Planet " .. f.planet .. " · Gas " .. f.gas .. " · " .. L(f.rate, 0) .. "/s per thread", C.dim, C.panel)
  textW(lx, 24, PW - 4, "In AE: " .. L(S.amt[f.label], 3) .. "   ·   " .. st, gc, C.panel)
  local frac, mark, low, tgt = levelOf(f)
  if not c.off and frac then
    bar(lx, 25, PW - 12, frac, low and C.amber or C.green, C.panel, mark)
    textW(lx + PW - 11, 25, 7, pct(frac), C.text, C.panel, "right")
  end
  -- what each tier adds per second (rate x mult, like the wiki script's L/s column)
  local r = {}
  for _, t in ipairs({ { "I", 4 }, { "II", 16 }, { "III", 256 } }) do r[#r + 1] = t[1] .. " " .. L(f.rate * t[2], 1) end
  textW(lx, 26, PW - 4, "Per second: " .. table.concat(r, " · "), C.dim, C.panel)

  textW(lx, 28, 10, "Priority:", C.text, C.panel)
  local px = btn(lx + 11, 28, "−", C.head, function() setPrio(f, -1) end)
  textW(px, 28, 4, tostring(c.prio), C.orange, C.panel, "center")
  px = btn(px + 5, 28, "+", C.head, function() setPrio(f, 1) end)
  btn(PX + PW - 12, 28, c.off and "  OFF  " or "  ON   ", c.off and C.off or C.cyan2, function() toggleFluid(f) end)

  textW(lx, 30, 10, "Target:", D.mode == "target" and C.text or C.dim, C.panel)
  field("ftarget", lx + 11, 30, 14, E.ftarget)
  btn(lx + 27, 30, "SAVE", C.green, saveFluid, C.black)
  textW(lx, 31, PW - 4, D.mode == "target" and ("Pumping starts below " .. L(c.target * D.threshold) .. " (threshold)")
    or "Not used in Median + Offset (one shared target)", C.dim, C.panel)
  local jobs = S.jobs[f.label]
  textW(lx, 32, PW - 4, jobs and ("This session: " .. jobs .. " job(s), +" .. L(S.added[f.label])) or "Not pumped this session",
    C.dim, C.panel)
end

local function drawSettings()
  fill(PX, 35, PW, 14, C.panel)
  header(PX, 35, PW, "MODE & SETTINGS")
  local lx = PX + 2
  local x = btn(lx, 36, "TARGET LEVELS", D.mode == "target" and C.cyan or C.head, function() setMode("target") end,
    D.mode == "target" and C.black or C.white)
  btn(x, 36, "MEDIAN + OFFSET", D.mode == "median" and C.orange or C.head, function() setMode("median") end,
    D.mode == "median" and C.black or C.white)

  local tcol = D.mode == "target" and C.text or C.dim
  local mcol = D.mode == "median" and C.text or C.dim
  textW(lx, 38, 25, "Target Levels", C.cyan, C.panel)
  textW(lx + 27, 38, 25, "Median + Offset", C.orange, C.panel)
  textW(lx, 39, 13, "Threshold %", tcol, C.panel);    field("threshold", lx + 13, 39, 10, E.threshold)
  textW(lx + 27, 39, 11, "Offset", mcol, C.panel);    field("offset", lx + 38, 39, 12, E.offset)
  textW(lx, 40, 13, "Max batch s", tcol, C.panel);    field("batchT", lx + 13, 40, 10, E.batchT)
  textW(lx + 27, 40, 11, "Max batch s", mcol, C.panel); field("batchM", lx + 38, 40, 12, E.batchM)
  textW(lx, 41, 13, "Def. target", tcol, C.panel);    field("defTarget", lx + 13, 41, 10, E.defTarget)
  textW(lx + 27, 41, 11, "Cell size", mcol, C.panel); field("cell", lx + 38, 41, 12, E.cell)
  btn(lx, 42, "Set all targets", C.head, setAllTargets)
  textW(lx + 27, 42, 11, "Idle wait s", C.text, C.panel); field("idle", lx + 38, 42, 12, E.idle)

  btn(lx, 44, "SAVE SETTINGS", C.green, saveSettings, C.black)
  textW(lx + 17, 44, PW - 20, "Enter saves the field you're in", C.dim, C.panel)

  local bx = btn(lx, 46, D.paused and "RESUME" or "PAUSE", D.paused and C.green or C.amber, function()
    D.paused = not D.paused
    save()
    logLine(D.paused and "Paused" or "Resumed", "mode")
    flash(D.paused and "Paused - running batches finish, no new jobs" or "Running")
    if not D.paused then S.phase = "start" end
  end, C.black)
  bx = btn(bx, 46, "Check now", C.head, function()
    if S.phase == "idle" or S.phase == "nopumps" or S.phase == "aewait" then S.phase = "start"; flash("Checking now")
    else flash("A round is already running") end
  end)
  btn(bx, 46, "Rescan", C.head, function()
    findComponents()
    for _, p in ipairs(S.pumps) do p.offline = false end
    flash(#S.pumps .. " pump module(s) found" .. (S.me and "" or " · no ME found"), not S.me)
    if S.phase == "nopumps" or S.phase == "aewait" then S.phase = "start" end
  end)
  textW(lx, 48, PW - 4, "ME: " .. (S.me and "connected" or "NOT FOUND") .. "  ·  data: " .. CONFIG.DATA_FILE,
    S.me and C.dim or C.red, C.panel)
end

local function drawLog()
  local w = 103
  header(2, 35, w, "ACTIVITY", "newest at the bottom")
  fill(2, 36, w, 13, C.bg)
  local n = #S.log
  for r = 1, 13 do
    local l = S.log[n - 13 + r]
    if l then
      local col = l.kind == "bad" and C.red or (l.kind == "job" and C.text or (l.kind == "mode" and C.orange or C.dim))
      textW(3, 35 + r, 9, l.c, C.off, C.bg)
      textW(13, 35 + r, w - 12, l.s, col, C.bg)
    end
  end
end

local function drawAll()
  regions = {}
  fill(1, 1, W, H, C.bg)
  drawHeader()
  drawFluids()
  drawPumps()
  drawFluidPanel()
  drawSettings()
  drawLog()
  fill(1, 49, 104, 2, C.bg)
  if S.msg and computer.uptime() - S.msgAt < 8 then textW(2, 49, 103, S.msg, S.msgBad and C.red or C.amber, C.bg) end
  textW(2, 50, 103, "Click to select · scroll the pump list · Tab next field · Enter saves · Ctrl+C quits", C.dim, C.bg)
end

------------------------------------------------------------- INPUT
local SET_FIELDS = { "threshold", "batchT", "defTarget", "offset", "batchM", "cell", "idle" }
local function onKey(ch, code)
  local f = E.focus
  if not f then return end
  if code == 28 or code == 156 then                -- Enter
    if f == "ftarget" then saveFluid() else saveSettings() end
  elseif code == 15 then                           -- Tab
    if f ~= "ftarget" then
      for i, k in ipairs(SET_FIELDS) do if k == f then E.focus = SET_FIELDS[i % #SET_FIELDS + 1]; break end end
    end
  elseif code == 14 then E[f] = unicode.sub(E[f] or "", 1, -2)   -- Backspace
  elseif ch and ch >= 32 and ch < 127 then
    local c = string.char(ch)
    local v = E[f] or ""
    if f == "threshold" or f == "batchT" or f == "batchM" or f == "idle" then
      if c:match("[%d%.]") and #v < 6 then E[f] = v .. c end
    elseif c:match("[%d%.,eEkKmMgGtTpPlL]") and #v < 12 then
      E[f] = v .. c
    end
  end
end

------------------------------------------------------------- MAIN
local oldW, oldH = rgpu.getResolution()

local function main()
  local mw, mh = rgpu.maxResolution()
  if mw < W or mh < H then error("spacectl needs a tier 3 GPU and screen (160x50).", 0) end
  gpu.setResolution(W, H)
  load()
  loadSettings()
  findComponents()
  logLine("Started · " .. #S.pumps .. " pump module(s) · mode " ..
    (D.mode == "median" and "MEDIAN + OFFSET" or "TARGET LEVELS"), "mode")
  readAE()
  pollPumps()
  while true do
    drawAll()
    gpu.flush()
    local ev = { event.pull(0.5) }
    local name = ev[1]
    if name == "interrupted" then break
    elseif name == "touch" then
      E.focus = nil
      hit(ev[3], ev[4])
    elseif name == "scroll" then
      if ev[3] >= PX and ev[4] >= 4 and ev[4] <= 20 then S.pumpScroll = S.pumpScroll - ev[5] end
    elseif name == "key_down" then onKey(ev[3], ev[4])
    elseif name == "component_added" or name == "component_removed" then
      if ev[3] == "gt_machine" or tostring(ev[3]):find("^me_") then findComponents() end
    end
    local up = computer.uptime()
    if up - S.lastPump >= CONFIG.PUMP_EVERY then pcall(pollPumps) end
    if up - S.lastAE >= CONFIG.AE_EVERY then pcall(readAE) end
    local ok, err = pcall(step)
    if not ok then
      logLine("Program error: " .. tostring(err), "bad")
      S.phase, S.round, S.nextCheck = "aewait", nil, up + 10
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
save()
gpu.setResolution(oldW, oldH)
rgpu.setBackground(0x000000)
rgpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
