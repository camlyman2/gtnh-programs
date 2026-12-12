-- tpuctl.lua  ·  Extreme Temperature Fluctuation Purification Unit controller
-- GTNH / OpenComputers
--
-- Every time the Water Purification Plant (WPP) starts a new 120 s cycle
-- (i.e. finishes the previous one), this runs the T5 unit through N heating
-- cycles: Helium Plasma on until 10,000 K, then Super Coolant on back to 0 K.
--
--   Helium Plasma : 10 L/s  x 100 K/L = +1,000 K/s  -> 10 s to reach 10,000 K
--   Super Coolant : 100 L/s x   5 K/L =   -500 K/s  -> 20 s to return to 0 K
--   3 cycles (+33 % each) = 99 % boost, ~100 s of a 120 s WPP cycle
--
-- Hardware:
--   * Adapter on the Water Purification Plant controller   (gt_machine)
--   * Adapter on the T5 unit controller (optional, but recommended) (gt_machine)
--   * Redstone I/O for the Helium Plasma fluid regulator
--   * Redstone I/O for the Super Coolant fluid regulator
--     (one Redstone I/O with two different sides also works)
--   * Tier 2+ GPU and screen (80x25)
--
-- Config is saved to /etc/tpuctl.cfg.  Run "tpuctl setup" to redo setup.

local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local term          = require("term")
local unicode       = require("unicode")
local serialization = require("serialization")
local fs            = require("filesystem")

local args = {...}
local VERSION  = "1.0"
local CFG_PATH = "/etc/tpuctl.cfg"

---------------------------------------------------------------------------
-- Config
---------------------------------------------------------------------------
local DEFAULTS = {
  plantAddr   = nil,     -- gt_machine address of the Water Purification Plant
  unitAddr    = nil,     -- gt_machine address of the T5 unit (nil = not monitored)
  plasma      = { addr = nil, side = "all", invert = false },
  coolant     = { addr = nil, side = "all", invert = false },
  plasmaRate  = 10,      -- L/s the Helium Plasma regulator is set to
  coolantRate = 100,     -- L/s the Super Coolant regulator is set to
  heatPerL    = 100,     -- K per L of plasma
  coolPerL    = 5,       -- K per L of coolant
  targetK     = 10000,   -- peak temperature of a heating cycle
  cycles      = 3,       -- heating cycles per WPP cycle (+33 % each)
  startDelay  = 1.0,     -- s to wait after the WPP cycle starts
  settle      = 1.5,     -- s with both valves closed between phases so hatches drain
  coolExtra   = 0.0,     -- extra seconds of coolant per cooling phase
  unitWait    = 5,       -- s to wait for the T5 to become active before skipping
  autoMode    = true,
}

local cfg

local function deepMerge(base, over)
  local out = {}
  for k, v in pairs(base) do
    if type(v) == "table" then out[k] = deepMerge(v, type(over[k]) == "table" and over[k] or {})
    elseif over[k] ~= nil then out[k] = over[k]
    else out[k] = v end
  end
  for k, v in pairs(over) do if out[k] == nil then out[k] = v end end
  return out
end

local function loadCfg()
  local loaded = {}
  if fs.exists(CFG_PATH) then
    local f = io.open(CFG_PATH, "r")
    if f then
      local data = f:read("*a"); f:close()
      local ok, t = pcall(serialization.unserialize, data)
      if ok and type(t) == "table" then loaded = t end
    end
  end
  cfg = deepMerge(DEFAULTS, loaded)
end

local function saveCfg()
  local f = io.open(CFG_PATH, "w")
  if f then f:write(serialization.serialize(cfg)); f:close() end
end

local function seqTimes()
  local heatT = cfg.targetK / (cfg.plasmaRate * cfg.heatPerL)
  local coolT = cfg.targetK / (cfg.coolantRate * cfg.coolPerL) + cfg.coolExtra
  local total = cfg.startDelay + cfg.cycles * (heatT + coolT + 2 * cfg.settle)
  return heatT, coolT, total
end

---------------------------------------------------------------------------
-- Hardware helpers
---------------------------------------------------------------------------
local function now() return computer.uptime() end

local function proxy(addr)
  if not addr then return nil end
  return component.proxy(addr)   -- nil if the component is gone
end

local function machineName(addr)
  local p = proxy(addr)
  if not p then return "?" end
  local ok, n = pcall(p.getName)
  if ok and n then return tostring(n) end
  return "gt_machine"
end

-- Reads isMachineActive / getWorkProgress / getWorkMaxProgress.
-- Each call on an adapter costs a game tick, so only ask for what is needed.
local function readMachine(addr, wantProgress, wantMax)
  local p = proxy(addr)
  if not p then return nil end
  local ok, active = pcall(p.isMachineActive)
  if not ok then return nil end
  local r = { active = active and true or false, prog = 0, max = nil }
  if wantProgress then
    local ok2, prog = pcall(p.getWorkProgress)
    r.prog = (ok2 and tonumber(prog)) or 0
  end
  if wantMax then
    local ok3, m = pcall(p.getWorkMaxProgress)
    r.max = ok3 and tonumber(m) or nil
  end
  return r
end

local function writeValve(ch, on)
  local c = cfg[ch]
  local rs = proxy(c.addr)
  if not rs then return false end
  local v = on
  if c.invert then v = not v end
  local level = v and 15 or 0
  if c.side == "all" then
    local t = {}
    for s = 0, 5 do t[s] = level end
    if not pcall(rs.setOutput, t) then
      for s = 0, 5 do pcall(rs.setOutput, s, level) end
    end
  else
    pcall(rs.setOutput, c.side, level)
  end
  return true
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------
local st = {
  phase = "IDLE",      -- IDLE ARMED HEAT SETTLE_H COOL SETTLE_C
  cycle = 0, done = 0,
  phaseStart = 0, phaseLen = 0,
  temp = 0, lastT = 0,
  plasmaOn = false, coolOn = false,
  phasePlasma = 0, phaseCool = 0,
  seqPlasma = 0, seqCool = 0,
  totPlasma = 0, totCool = 0,
  wppCycles = 0, runsOK = 0, runsFail = 0,
  lastResult = "none yet", lastResultCol = nil,
  unitOffSince = nil,
  log = "Waiting for the Water Purification Plant to start a cycle.", logCol = nil,
}

local plant, unit, lastPlant
local plantMax = nil
local lastPoll, lastMaxPoll = -1, -100

local function setValves(p, c)
  -- close first, then open, so both are never open at once
  if not p and st.plasmaOn then writeValve("plasma", false); st.plasmaOn = false end
  if not c and st.coolOn   then writeValve("coolant", false); st.coolOn = false end
  if p and not st.plasmaOn then writeValve("plasma", true);  st.plasmaOn = true end
  if c and not st.coolOn   then writeValve("coolant", true); st.coolOn = true end
end

local function forceValvesOff()
  writeValve("plasma", false); writeValve("coolant", false)
  st.plasmaOn, st.coolOn = false, false
end

---------------------------------------------------------------------------
-- Screen
---------------------------------------------------------------------------
local gpu = component.gpu
local W, H = 80, 25
local oldW, oldH = gpu.getResolution()

local C = {
  bg      = 0x0B0F14, head = 0x16202B, panel = 0x121A23, border = 0x34465A,
  text    = 0xE6EDF3, dim  = 0x7D8B99, accent = 0x4FC3F7,
  hot     = 0xFF7043, hotDim  = 0x4A2A20,
  cold    = 0x26C6DA, coldDim = 0x163C44,
  good    = 0x66BB6A, warn = 0xFFCA28, bad = 0xEF5350, bar = 0x26323F,
}
st.logCol = C.dim

local curFG, curBG
local function fg(c) if c ~= curFG then gpu.setForeground(c); curFG = c end end
local function bg(c) if c ~= curBG then gpu.setBackground(c); curBG = c end end
local function put(x, y, s, f, b) if b then bg(b) end; if f then fg(f) end; gpu.set(x, y, s) end
local function fill(x, y, w, h, b) bg(b); gpu.fill(x, y, w, h, " ") end

local function pad(s, n)
  s = tostring(s)
  local l = unicode.len(s)
  if l >= n then return unicode.sub(s, 1, n) end
  return s .. string.rep(" ", n - l)
end
local function rpad(s, n)
  s = tostring(s)
  local l = unicode.len(s)
  if l >= n then return unicode.sub(s, 1, n) end
  return string.rep(" ", n - l) .. s
end

local function commas(n)
  local s = tostring(math.floor((n or 0) + 0.5))
  local r
  repeat s, r = s:gsub("^(%-?%d+)(%d%d%d)", "%1,%2") until r == 0
  return s
end

local function fmtL(n)
  n = n or 0
  if n >= 1e6 then return string.format("%.2fM L", n / 1e6) end
  if n >= 1e4 then return string.format("%.1fk L", n / 1e3) end
  return commas(n) .. " L"
end

local function fmtRate(r)
  if r == math.floor(r) then return string.format("%d L/s", r) end
  return string.format("%.1f L/s", r)
end

local function panel(x, y, w, h, title, col)
  fill(x, y, w, h, C.panel)
  fg(C.border)
  gpu.set(x, y, "┌" .. string.rep("─", w - 2) .. "┐")
  for i = 1, h - 2 do gpu.set(x, y + i, "│"); gpu.set(x + w - 1, y + i, "│") end
  gpu.set(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘")
  if title then put(x + 2, y, " " .. title .. " ", col or C.accent, C.panel) end
end

local function bar(x, y, w, frac, col, back)
  frac = math.max(0, math.min(1, frac or 0))
  local n = math.floor(frac * w + 0.5)
  if n > 0 then fill(x, y, n, 1, col) end
  if n < w then fill(x + n, y, w - n, 1, back or C.bar) end
end

local FLOW_COLS = { 14, 9, 9, 9, 13, 10, 10 }
local function flowRow(y, cells, colors)
  local x = 4
  for i, wdt in ipairs(FLOW_COLS) do
    put(x, y, pad(cells[i], wdt), colors[i] or C.text, C.panel)
    x = x + wdt
  end
end

local function drawStatic()
  fill(1, 1, W, H, C.bg)
  fill(1, 1, W, 1, C.head)
  put(2, 1, "TPU CONTROL", C.accent, C.head)
  put(14, 1, "Extreme Temperature Fluctuation Purification Unit", C.dim, C.head)

  panel(2, 3, 38, 6, "WATER PURIFICATION PLANT")
  put(4, 4, "Status",  C.dim, C.panel)
  put(4, 5, "Cycle",   C.dim, C.panel)
  put(4, 7, "Seen",    C.dim, C.panel)

  panel(41, 3, 39, 6, "T5 PURIFICATION UNIT")
  put(43, 4, "Status",   C.dim, C.panel)
  put(43, 5, "Sequence", C.dim, C.panel)
  put(43, 6, "Phase",    C.dim, C.panel)
  put(43, 7, "Last run", C.dim, C.panel)

  panel(2, 10, 78, 7, "HEATING CYCLES", C.hot)
  put(4, 14, "Temp (est)", C.dim, C.panel)

  panel(2, 18, 78, 5, "FLOW RATES", C.cold)
  flowRow(19, { "Fluid", "Valve", "Flow", "Set", "This phase", "This run", "Session" },
    { C.dim, C.dim, C.dim, C.dim, C.dim, C.dim, C.dim })

  fill(1, 25, W, 1, C.head)
  put(2, 25, "[A]", C.accent, C.head); put(6, 25, "Auto on/off", C.dim, C.head)
  put(19, 25, "[R]", C.accent, C.head); put(23, 25, "Run now", C.dim, C.head)
  put(32, 25, "[X]", C.accent, C.head); put(36, 25, "Abort", C.dim, C.head)
  put(43, 25, "[C]", C.accent, C.head); put(47, 25, "Setup", C.dim, C.head)
  put(54, 25, "[Q]", C.accent, C.head); put(58, 25, "Quit", C.dim, C.head)
  put(68, 25, rpad("v" .. VERSION, 12), C.dim, C.head)
end

local PHASE_TEXT = {
  IDLE = "Waiting for WPP", ARMED = "Starting", HEAT = "HEATING",
  SETTLE_H = "Settling", COOL = "COOLING", SETTLE_C = "Settling",
}

local function drawDynamic()
  local t = now()
  local heatT, coolT, total = seqTimes()
  local e = t - st.phaseStart

  -- header badge
  if cfg.autoMode then put(73, 1, " AUTO  ", 0x000000, C.good)
  else put(73, 1, " MANUAL", 0x000000, C.warn) end

  -- WPP panel
  local wppMaxS = plantMax and plantMax > 0 and plantMax / 20 or 120
  if not cfg.plantAddr or not plant then
    put(12, 4, pad("● NO ADAPTER", 26), C.bad, C.panel)
    put(12, 5, pad("-", 26), C.dim, C.panel)
    bar(4, 6, 34, 0, C.accent)
  else
    if plant.active then put(12, 4, pad("● RUNNING", 26), C.good, C.panel)
    else put(12, 4, pad("● IDLE", 26), C.dim, C.panel) end
    local ps = (plant.prog or 0) / 20
    put(12, 5, pad(string.format("%.1f / %.1f s", ps, wppMaxS), 26), C.text, C.panel)
    bar(4, 6, 34, plant.active and ps / wppMaxS or 0, C.accent)
  end
  local budgetCol = total < wppMaxS and C.dim or C.bad
  put(12, 7, pad(string.format("%d cycles · run %ds of %ds", st.wppCycles, math.ceil(total), math.floor(wppMaxS)), 26),
    budgetCol, C.panel)

  -- T5 panel
  if not cfg.unitAddr then put(53, 4, pad("● NOT MONITORED", 25), C.warn, C.panel)
  elseif not unit then put(53, 4, pad("● NO ADAPTER", 25), C.bad, C.panel)
  elseif unit.active then put(53, 4, pad("● ACTIVE", 25), C.good, C.panel)
  else put(53, 4, pad("● IDLE", 25), C.dim, C.panel) end

  local seqTxt, seqCol = PHASE_TEXT[st.phase], C.dim
  if st.phase == "HEAT" then seqCol = C.hot elseif st.phase == "COOL" then seqCol = C.cold
  elseif st.phase ~= "IDLE" then seqCol = C.text end
  if st.phase ~= "IDLE" and st.phase ~= "ARMED" then
    seqTxt = seqTxt .. string.format(" · cycle %d/%d", st.cycle, cfg.cycles)
  end
  put(53, 5, pad(seqTxt, 25), seqCol, C.panel)

  if st.phase == "IDLE" then
    put(53, 6, pad("-", 10), C.dim, C.panel)
    bar(64, 6, 14, 0, C.accent)
  else
    local len = st.phaseLen
    if st.phase == "ARMED" then len = cfg.startDelay end
    put(53, 6, pad(string.format("%.1f/%.0fs", math.min(e, len), len), 10), C.text, C.panel)
    local col = st.phase == "HEAT" and C.hot or (st.phase == "COOL" and C.cold or C.dim)
    bar(64, 6, 14, len > 0 and e / len or 0, col)
  end
  put(53, 7, pad(st.lastResult, 25), st.lastResultCol or C.dim, C.panel)

  -- Heating cycle cards
  local n = math.max(1, cfg.cycles)
  local cw = math.floor((74 - (n - 1) * 2) / n)
  local hc = math.max(1, math.floor(cw * heatT / (heatT + coolT) + 0.5))
  local cc = cw - hc
  local running = st.phase ~= "IDLE" and st.phase ~= "ARMED"
  for i = 1, n do
    local x = 4 + (i - 1) * (cw + 2)
    local hf, cf, word, wcol = 0, 0, "PENDING", C.dim
    if i <= st.done then
      hf, cf, word, wcol = 1, 1, "DONE", C.good
    elseif running and i == st.cycle then
      if st.phase == "HEAT" then hf = e / st.phaseLen; word, wcol = "HEATING", C.hot
      elseif st.phase == "SETTLE_H" then hf = 1; word, wcol = "SETTLING", C.text
      elseif st.phase == "COOL" then hf = 1; cf = e / st.phaseLen; word, wcol = "COOLING", C.cold end
    end
    put(x, 11, pad("Cycle " .. i, cw - 9), C.text, C.panel)
    put(x + cw - 9, 11, rpad(word, 9), wcol, C.panel)
    bar(x, 12, hc, hf, C.hot, C.hotDim)
    if cc > 0 then bar(x + hc, 12, cc, cf, C.cold, C.coldDim) end
  end

  -- Temperature
  local tcol = (st.phase == "COOL" or st.phase == "SETTLE_C") and C.cold or C.hot
  bar(15, 14, 44, st.temp / cfg.targetK, tcol)
  put(60, 14, rpad(commas(st.temp) .. " / " .. commas(cfg.targetK) .. " K", 18), C.text, C.panel)

  local boost = math.min(99, st.done * 33)
  put(4, 15, "Success boost ", C.dim, C.panel)
  put(18, 15, pad("+" .. boost .. "%", 6), boost >= 99 and C.good or C.text, C.panel)
  put(24, 15, pad(string.format("Goal: 0K → %sK → 0K, x%d per WPP cycle  (%gs heat / %gs cool)",
    commas(cfg.targetK), cfg.cycles, heatT, coolT), 54), C.dim, C.panel)

  -- Flow rows
  local heatL = heatT * cfg.plasmaRate
  local coolL = (coolT) * cfg.coolantRate
  flowRow(20, {
    "Helium Plasma",
    st.plasmaOn and "OPEN" or "CLOSED",
    st.plasmaOn and fmtRate(cfg.plasmaRate) or "0 L/s",
    fmtRate(cfg.plasmaRate),
    string.format("%d/%d L", math.floor(st.phasePlasma + 0.5), math.floor(heatL + 0.5)),
    fmtL(st.seqPlasma),
    fmtL(st.totPlasma),
  }, { C.hot, st.plasmaOn and C.good or C.dim, st.plasmaOn and C.text or C.dim, C.dim, C.text, C.text, C.text })
  flowRow(21, {
    "Super Coolant",
    st.coolOn and "OPEN" or "CLOSED",
    st.coolOn and fmtRate(cfg.coolantRate) or "0 L/s",
    fmtRate(cfg.coolantRate),
    string.format("%d/%d L", math.floor(st.phaseCool + 0.5), math.floor(coolL + 0.5)),
    fmtL(st.seqCool),
    fmtL(st.totCool),
  }, { C.cold, st.coolOn and C.good or C.dim, st.coolOn and C.text or C.dim, C.dim, C.text, C.text, C.text })

  -- Log line
  put(2, 23, pad("» " .. st.log, 78), st.logCol or C.dim, C.bg)
  put(2, 24, pad(string.format("Runs: %d complete · %d skipped/aborted", st.runsOK, st.runsFail), 78), C.dim, C.bg)
end

---------------------------------------------------------------------------
-- Sequence logic
---------------------------------------------------------------------------
local function logMsg(m, col)
  st.log = os.date("%H:%M:%S") .. "  " .. m
  st.logCol = col or C.text
end

local function enterPhase(name, len)
  st.phase, st.phaseStart, st.phaseLen = name, now(), len
  st.phasePlasma, st.phaseCool = 0, 0
  setValves(name == "HEAT", name == "COOL")
end

local function beginSequence(reason)
  st.cycle, st.done, st.temp = 1, 0, 0
  st.seqPlasma, st.seqCool = 0, 0
  st.unitOffSince = nil
  st.phase, st.phaseStart, st.phaseLen = "ARMED", now(), cfg.startDelay
  st.phasePlasma, st.phaseCool = 0, 0
  setValves(false, false)
  logMsg(reason, C.accent)
end

local function finishSequence(ok, why)
  setValves(false, false)
  local boost = math.min(99, st.done * 33)
  if ok then
    st.runsOK = st.runsOK + 1
    st.lastResult = string.format("%d/%d OK · +%d%%", st.done, cfg.cycles, boost)
    st.lastResultCol = C.good
    logMsg(string.format("All %d heating cycles complete — success boost +%d%%", cfg.cycles, boost), C.good)
  else
    st.runsFail = st.runsFail + 1
    st.lastResult = string.format("%d/%d · %s", st.done, cfg.cycles, st.done > 0 and "aborted" or "skipped")
    st.lastResultCol = C.bad
    logMsg(why or "Sequence aborted", C.bad)
  end
  st.phase = "IDLE"
end

local function integrate(t)
  local dt = t - st.lastT
  st.lastT = t
  if dt <= 0 or dt > 5 then return end
  if st.plasmaOn then
    local L = dt * cfg.plasmaRate
    st.phasePlasma = st.phasePlasma + L
    st.seqPlasma   = st.seqPlasma + L
    st.totPlasma   = st.totPlasma + L
    st.temp = st.temp + L * cfg.heatPerL
  end
  if st.coolOn then
    local L = dt * cfg.coolantRate
    st.phaseCool = st.phaseCool + L
    st.seqCool   = st.seqCool + L
    st.totCool   = st.totCool + L
    st.temp = math.max(0, st.temp - L * cfg.coolPerL)
  end
end

local function unitActive()
  if not cfg.unitAddr then return true end   -- not monitored: assume running
  return unit ~= nil and unit.active
end

local function onNewWppCycle()
  st.wppCycles = st.wppCycles + 1
  if not cfg.autoMode then
    logMsg("WPP cycle started (auto is off, nothing sent)", C.warn)
    return
  end
  if st.phase ~= "IDLE" then
    finishSequence(false, "New WPP cycle began before the last run finished")
  end
  beginSequence(string.format("WPP cycle started — running %d heating cycles", cfg.cycles))
end

local function poll(t)
  -- Don't spend ticks on adapter calls right before a valve has to switch.
  if (st.phase == "HEAT" or st.phase == "COOL") and (st.phaseLen - (t - st.phaseStart)) < 0.4 then return end
  if t - lastPoll < 0.5 then return end
  lastPoll = t

  local wantMax = (t - lastMaxPoll) >= 5
  if cfg.plantAddr then
    plant = readMachine(cfg.plantAddr, true, wantMax)
    if plant and wantMax then
      lastMaxPoll = t
      if plant.max and plant.max > 0 then plantMax = plant.max end
    end
  end
  if cfg.unitAddr then unit = readMachine(cfg.unitAddr, false, false) end

  if plant and lastPlant then
    local started = plant.active and (not lastPlant.active or plant.prog + 20 < lastPlant.prog)
    if started then onNewWppCycle() end
  end
  lastPlant = plant
end

local function step(t)
  local heatT, coolT = seqTimes()
  local e = t - st.phaseStart

  if st.phase == "ARMED" then
    if e >= cfg.startDelay then
      if unitActive() then
        enterPhase("HEAT", heatT)
      elseif e >= cfg.startDelay + cfg.unitWait then
        finishSequence(false, "T5 unit is not running — sequence skipped (check its inputs)")
      end
    end
    return
  end

  if st.phase ~= "IDLE" then
    -- abort if the T5 stops mid-run
    if cfg.unitAddr and unit and not unit.active then
      st.unitOffSince = st.unitOffSince or t
      if t - st.unitOffSince >= 2 then
        finishSequence(false, "T5 unit stopped mid-sequence — valves closed")
        return
      end
    else
      st.unitOffSince = nil
    end
  end

  if st.phase == "HEAT" and e >= st.phaseLen then
    enterPhase("SETTLE_H", cfg.settle)
  elseif st.phase == "SETTLE_H" and e >= st.phaseLen then
    enterPhase("COOL", coolT)
  elseif st.phase == "COOL" and e >= st.phaseLen then
    st.done = st.cycle
    logMsg(string.format("Heating cycle %d/%d complete — boost +%d%%", st.cycle, cfg.cycles,
      math.min(99, st.done * 33)), C.text)
    enterPhase("SETTLE_C", cfg.settle)
  elseif st.phase == "SETTLE_C" and e >= st.phaseLen then
    if st.cycle >= cfg.cycles then
      finishSequence(true)
    else
      st.cycle = st.cycle + 1
      enterPhase("HEAT", heatT)
    end
  end
end

---------------------------------------------------------------------------
-- Setup wizard (text mode)
---------------------------------------------------------------------------
local SIDE_NAMES = { bottom = 0, down = 0, top = 1, up = 1, north = 2, south = 3, west = 4, east = 5 }
local SIDE_LABEL = { [0] = "bottom", "top", "north", "south", "west", "east" }

local function sideText(s) if s == "all" then return "all" end return SIDE_LABEL[s] or tostring(s) end

local function parseSide(s)
  s = tostring(s):lower()
  if s == "all" then return "all" end
  if SIDE_NAMES[s] then return SIDE_NAMES[s] end
  local n = tonumber(s)
  if n and n >= 0 and n <= 5 then return math.floor(n) end
  return nil
end

local function textMode()
  gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
  curFG, curBG = nil, nil
  term.clear()
end

local function ask(q, def)
  io.write(q .. (def ~= nil and (" [" .. tostring(def) .. "]") or "") .. ": ")
  local s = io.read()
  if s == nil then error("setup cancelled", 0) end
  s = s:match("^%s*(.-)%s*$")
  if s == "" then return def end
  return s
end

local function askNumber(q, def, minv)
  while true do
    local n = tonumber(ask(q, def))
    if n and (not minv or n >= minv) then return n end
    print("  Please enter a number" .. (minv and (" >= " .. minv) or "") .. ".")
  end
end

local function askIndex(q, def, maxn, allowZero)
  while true do
    local n = tonumber(ask(q, def))
    if n and n == math.floor(n) and ((allowZero and n == 0) or (n >= 1 and n <= maxn)) then return n end
    print("  Pick a number from the list.")
  end
end

local function askYes(q, def)
  local s = tostring(ask(q, def and "y" or "n")):lower()
  return s == "y" or s == "yes"
end

local function setup()
  textMode()
  print("=== TPU Control setup ===")
  print("")

  -- Machines
  local machines = {}
  for addr in component.list("gt_machine") do
    machines[#machines + 1] = { addr = addr, name = machineName(addr) }
  end
  table.sort(machines, function(a, b) return a.addr < b.addr end)
  if #machines == 0 then
    error("No GregTech machine found. Put an Adapter against the Water Purification Plant controller.", 0)
  end
  local defPlant, defUnit = 1, 0
  print("GregTech machines on this computer:")
  for i, m in ipairs(machines) do
    local low = m.name:lower()
    if low:find("purificationplant") then defPlant = i end
    if low:find("plasmaheater") or low:find("temperature") then defUnit = i end
    print(string.format("  %d) %s  %s", i, m.addr:sub(1, 8), m.name))
  end
  if cfg.plantAddr then for i, m in ipairs(machines) do if m.addr == cfg.plantAddr then defPlant = i end end end
  if cfg.unitAddr then for i, m in ipairs(machines) do if m.addr == cfg.unitAddr then defUnit = i end end end
  if defUnit == 0 and #machines >= 2 then defUnit = (defPlant == 1) and 2 or 1 end
  print("")
  local pi = askIndex("Water Purification Plant #", defPlant, #machines)
  local ui = askIndex("T5 Temperature Fluctuation unit # (0 = not monitored)", defUnit, #machines, true)
  cfg.plantAddr = machines[pi].addr
  cfg.unitAddr = ui > 0 and machines[ui].addr or nil
  print("")

  -- Redstone
  local rsList = {}
  for addr in component.list("redstone") do rsList[#rsList + 1] = addr end
  table.sort(rsList)
  if #rsList == 0 then error("No Redstone I/O found.", 0) end
  print("Redstone components (a Redstone card in this computer also shows up here):")
  for i, a in ipairs(rsList) do print(string.format("  %d) %s", i, a)) end
  print("Tip: look at a Redstone I/O block with an Analyzer to see its address.")
  print("Sides: all, bottom, top, north, south, west, east")
  print("")

  local function pickRs(label, chan, defIdx)
    for i, a in ipairs(rsList) do if a == cfg[chan].addr then defIdx = i end end
    local i = askIndex(label .. " regulator - Redstone #", defIdx, #rsList)
    local side
    repeat
      side = parseSide(ask(label .. " regulator - side", sideText(cfg[chan].side)))
      if side == nil then print("  Use all/bottom/top/north/south/west/east or 0-5.") end
    until side ~= nil
    local inv = askYes(label .. " - invert signal? (y if the regulator flows with NO signal)", cfg[chan].invert)
    cfg[chan] = { addr = rsList[i], side = side, invert = inv }
  end

  while true do
    pickRs("Helium Plasma", "plasma", 1)
    pickRs("Super Coolant", "coolant", math.min(2, #rsList))
    local p, c = cfg.plasma, cfg.coolant
    if p.addr == c.addr and (p.side == "all" or c.side == "all" or p.side == c.side) then
      print("")
      print("  Both regulators use the same Redstone I/O on overlapping sides.")
      print("  Use two blocks, or two different specific sides of one block.")
      print("")
    else break end
  end
  print("")

  -- Rates
  print("Regulator flow rates (what your fluid regulators are set to):")
  cfg.plasmaRate  = askNumber("Helium Plasma L/s", cfg.plasmaRate, 0.1)
  cfg.coolantRate = askNumber("Super Coolant L/s", cfg.coolantRate, 0.1)
  if cfg.plasmaRate > 10 then print("  Note: the T5 only uses up to 10 L/s of plasma; extra just sits in the hatch.") end
  if cfg.coolantRate > 100 then print("  Note: the T5 only uses up to 100 L/s of coolant; extra just sits in the hatch.") end

  local heatT, coolT, total = seqTimes()
  print("")
  print(string.format("Each heating cycle: %.1fs plasma (%d L), %.1fs coolant (%d L).",
    heatT, heatT * cfg.plasmaRate, coolT, coolT * cfg.coolantRate))
  print(string.format("Full run of %d cycles takes about %.0fs of the 120s WPP cycle.", cfg.cycles, total))
  if total >= 120 then print("  WARNING: that does not fit in a WPP cycle. Raise the flow rates.") end
  print("Timing extras (start delay, settle gap, extra coolant) can be edited in " .. CFG_PATH)
  saveCfg()
  print("")
  print("Saved. Press Enter to start.")
  io.read()
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------
local function handleKey(ch)
  if ch == "q" then return false end
  if ch == "a" then
    cfg.autoMode = not cfg.autoMode
    saveCfg()
    logMsg(cfg.autoMode and "Auto mode ON — runs on every WPP cycle" or "Auto mode OFF", cfg.autoMode and C.good or C.warn)
  elseif ch == "r" then
    if st.phase ~= "IDLE" then
      logMsg("A run is already in progress", C.warn)
    else
      local _, _, total = seqTimes()
      if plant and plant.active and plantMax and plantMax > 0 then
        local remain = (plantMax - plant.prog) / 20
        if remain < total then
          beginSequence(string.format("Manual run — only %.0fs left in this WPP cycle (needs %.0fs)", remain, total))
          st.logCol = C.warn
          return true
        end
      end
      beginSequence("Manual run started")
    end
  elseif ch == "x" then
    if st.phase ~= "IDLE" then finishSequence(false, "Aborted by user — valves closed")
    else forceValvesOff(); logMsg("Valves closed", C.dim) end
  elseif ch == "c" then
    if st.phase ~= "IDLE" then
      logMsg("Abort the current run [X] before opening setup", C.warn)
    else
      forceValvesOff()
      gpu.setResolution(oldW, oldH)
      local ok, err = pcall(setup)
      gpu.setResolution(W, H)
      curFG, curBG = nil, nil
      lastPlant = nil
      drawStatic()
      if not ok then logMsg("Setup not finished: " .. tostring(err), C.bad) end
    end
  end
  return true
end

local function main()
  loadCfg()

  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H then error("tpuctl needs a tier 2 or better GPU and screen (80x25).", 0) end

  if args[1] == "setup" or not cfg.plantAddr or not cfg.plasma.addr or not cfg.coolant.addr then
    setup()
  end

  forceValvesOff()
  gpu.setResolution(W, H)
  curFG, curBG = nil, nil
  drawStatic()
  st.lastT = now()
  local lastDraw = 0

  while true do
    local ev, _, char = event.pull(0.05)
    if ev == "interrupted" then break end
    if ev == "key_down" and char and char > 0 then
      if not handleKey(string.char(char):lower()) then break end
    end
    local t = now()
    integrate(t)
    step(t)
    poll(t)
    if t - lastDraw >= 0.25 then
      drawDynamic()
      lastDraw = t
    end
  end
end

local ok, err = xpcall(main, debug.traceback)
pcall(forceValvesOff)
pcall(gpu.setResolution, oldW, oldH)
textMode()
if not ok then
  io.stderr:write(tostring(err) .. "\n")
else
  print("tpuctl stopped. Both regulators are switched off.")
end
