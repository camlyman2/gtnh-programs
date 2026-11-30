--[[
  lscfuel.lua - Lapotronic Supercapacitor (LSC) fuel controller for GTNH / OpenComputers

  * Reads the LSC charge % from an Adapter touching the LSC controller
  * Turns a redstone signal ON  (fluid regulators run) when charge < lowPercent  (10%)
  * Keeps it ON until charge >= highPercent (95%), then turns it OFF (hysteresis)
  * Between the two thresholds it holds whatever the output already is
  * If the LSC cannot be read, it changes nothing
  * Shows the fuel stored in your AE2 network (Adapter on an ME Interface).
    Click the fuel name on screen to type a different fluid to track; it is
    saved to /home/lscfuel_fuel.cfg and used again after a restart
  * Optional Wireless Network Card: broadcasts the LSC readings and fuel
    signal on port 4041 every 5 s, and instantly when the signal turns
    ON/OFF, for lscstats.lua, gtgraphs.lua and Lymanos on other computers
  * Optional SECOND Redstone I/O block: gets exactly the same ON/OFF signal
    (on its own output faces), shown in the REDSTONE I/O #2 panel. If it ever
    differs from the first block it is put back in step within a second.
  * FUEL START button: force the regulators ON (runs until the charge reaches
    highPercent, or click again to stop early)
  * FUEL STOP button: hold the regulators OFF until you click it again
  * FAILSAFE: if the regulators are ON but the charge still falls below
    failsafePercent (5%) - i.e. the fuel ran out - the regulators AND the LSC
    are switched off so the stored power isn't drained. Click RESET FAILSAFE
    to turn the LSC back on.

  Run with:  lscfuel      (if saved as /home/bin/lscfuel.lua)
  Quit with: Q
]]

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local sides     = require("sides")
local term      = require("term")
local unicode   = require("unicode")
local serialization = require("serialization")

----------------------------------------------------------------
-- CONFIG  (edit this section)
----------------------------------------------------------------
local config = {
  lowPercent     = 10,    -- regulators turn ON  below this charge %
  highPercent    = 95,    -- regulators turn OFF at/above this charge %
  updateInterval = 1,     -- seconds between LSC reads / control decisions
  frameInterval  = 0.25,  -- seconds between screen animation frames

  -- Leave nil to auto-detect. Otherwise paste the full or partial address.
  lscAddress      = nil,
  lscNamePatterns = { "supercapacitor" },   -- matched against getName()

  -- AE2 fuel counter: an Adapter touching an ME Interface / ME Controller.
  meAddress     = nil,            -- nil = auto-detect
  fuelName      = "nitrobenzene", -- default fuel; change it on screen (click the fuel name)
  fuelFile      = "/home/lscfuel_fuel.cfg",   -- the on-screen choice is saved here
  nitroInterval = 5,              -- seconds between AE2 reads

  -- Redstone I/O block (or redstone card). nil = first one found.
  redstoneAddress = nil,
  -- Faces of the Redstone I/O that output the signal. List several to power
  -- several neighbours at once, e.g. { sides.top, sides.east }.
  -- Use the side test from the guide to find the right face(s).
  outputSides = { sides.west, sides.east },
  -- Second Redstone I/O block: switched ON/OFF together with the first.
  -- With both addresses nil, the two blocks are told apart by address
  -- order. Paste the addresses shown on screen here to pin them.
  redstone2Address = nil,
  redstone2        = true,     -- false = ignore a second block
  outputSides2     = { sides.west, sides.east },   -- faces of block #2 that output
  onLevel     = 15,       -- signal strength that means "regulators ON"
  offLevel    = 0,        -- signal strength that means "regulators OFF"

  -- Failsafe (out of fuel): regulators ON + charge below failsafePercent
  -- -> regulators OFF and the LSC switched off (setWorkAllowed false).
  -- failsafeGrace = seconds the regulators must have been ON first, so a
  -- start from very low charge gets time for the fuel to kick in.
  failsafe        = true,
  failsafePercent = 5,
  failsafeGrace   = 60,

  -- What to do with the signal when this program quits or crashes:
  --   "off"  = switch the regulators off (nothing is watching the LSC any more)
  --   "hold" = leave the signal as it is
  onExit = "off",

  -- Wireless sharing with lscstats.lua, gtgraphs.lua + Lymanos (Wireless Network Card).
  -- Broadcasts the LSC readings + fuel signal state. Works without a card;
  -- sharing is simply switched off. Control logic is not affected.
  wireless          = true,
  wirelessPort      = 4041,   -- must match FUEL_PORT in lscstats / LSC_PORT in gtgraphs / FUEL_PORT in lymanos
  wirelessStrength  = 400,    -- range in blocks (tier 2 card max 400)
  broadcastInterval = 5,      -- seconds between broadcasts (also sent instantly on ON/OFF)

  resolution = { 100, 38 },

  colors = {
    background = 0x0B0F14,
    border     = 0x2A3A5A,
    text       = 0xD8DCF0,
    dim        = 0x7F8AA8,
    accent     = 0x00B7FF,
    good       = 0x3FD068,
    warn       = 0xF0C030,
    bad        = 0xF05050,
    barBg      = 0x1A2230,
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
local W, H = 100, 34

local function try(proxy, method, ...)
  if not proxy then return nil end
  local fn = proxy[method]
  if not fn then return nil end
  local ok, result = pcall(fn, ...)
  if ok then return result end
  return nil
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function commas(n)
  local s = string.format("%.0f", n or 0)
  local r = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (r:gsub("^,", ""))
end

local function fmtUptime(s)
  s = math.floor(s)
  return string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60)
end

local function rgb(c)
  return math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256
end

local function mix(c1, c2, t)
  t = clamp(t, 0, 1)
  local r1, g1, b1 = rgb(c1)
  local r2, g2, b2 = rgb(c2)
  local r = math.floor(r1 + (r2 - r1) * t + 0.5)
  local g = math.floor(g1 + (g2 - g1) * t + 0.5)
  local b = math.floor(b1 + (b2 - b1) * t + 0.5)
  return r * 65536 + g * 256 + b
end

local function gradient(t)
  t = clamp(t, 0, 1)
  if t < 0.5 then return mix(C.gradLow, C.gradMid, t / 0.5) end
  return mix(C.gradMid, C.gradHigh, (t - 0.5) / 0.5)
end

----------------------------------------------------------------
-- STATE + COMPONENT DISCOVERY
----------------------------------------------------------------
local state = {
  lsc = nil,        -- { proxy=, address= }
  rs = nil,         -- redstone proxy
  rsAddress = nil,
  rs2 = nil,        -- second redstone proxy (nil = not connected)
  rs2Address = nil,
  data = nil,       -- last LSC reading
  outputOn = nil,   -- true/false/nil (unknown)
  reason = "-",
  lastAction = "none yet",
  manual = false,   -- true while a manual run (FUEL START) is active
  held = false,     -- true while FUEL STOP holds the regulators off
  tripped = false,  -- true after the failsafe switched the LSC off
  onSince = nil,    -- uptime the regulators were last switched on
  firstRead = true,
  me = nil,         -- AE2 proxy
  nitro = nil,      -- tracked fuel in the ME network (mB / L), nil = unknown
  nitroErr = nil,
  fuelName = nil,   -- what we search for (set below from fuelFile / config)
  fuelLabel = nil,  -- the matching fluid's in-game name
  fuelMatch = nil,  -- "exact" / "partial" / "none"
  editFuel = false, fuelInput = "", fuelMsg = nil,
  lastNitro = -math.huge,
  changedAt = nil,        -- uptime when the fuel signal last flipped
  changeObserved = false, -- true once we have seen a real flip (not just startup)
}

local function findLSC()
  if config.lscAddress then
    local a = component.get(config.lscAddress)
    if a then return { proxy = component.proxy(a), address = a } end
    return nil
  end
  for a in component.list("gt_machine") do
    local p = component.proxy(a)
    local name = try(p, "getName")
    if name then
      local lname = tostring(name):lower()
      for _, pat in ipairs(config.lscNamePatterns) do
        if lname:find(pat, 1, true) then return { proxy = p, address = a } end
      end
    end
  end
  return nil
end

-- every redstone component, sorted so the order is the same after a restart
local function redstoneList()
  local list = {}
  for a in component.list("redstone") do list[#list + 1] = a end
  table.sort(list)
  return list
end

local function findRS()
  if config.redstoneAddress then
    local a = component.get(config.redstoneAddress)
    if a then return component.proxy(a), a end
    return nil
  end
  local pinned2 = config.redstone2Address and component.get(config.redstone2Address)
  for _, a in ipairs(redstoneList()) do
    if a ~= pinned2 then return component.proxy(a), a end
  end
  return nil
end

local function findRS2()
  if not config.redstone2 then return nil end
  if config.redstone2Address then
    local a = component.get(config.redstone2Address)
    if a and a ~= state.rsAddress then return component.proxy(a), a end
    return nil
  end
  if not state.rsAddress then return nil end      -- pick #1 first
  for _, a in ipairs(redstoneList()) do
    if a ~= state.rsAddress then return component.proxy(a), a end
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

----------------------------------------------------------------
-- LSC DATA
----------------------------------------------------------------
-- The LSC reports translation keys, e.g.
--   kekztech.infodata.lapotronic_super_capacitor.used_capacity\\0.000000%
-- so we parse by key instead of showing the raw lines.

local function stripCodes(s)
  return (tostring(s):gsub("\194\167.", ""))
end

-- Number at the start of a string. Returns nil for things like "1.08x10^10".
local function leadingNumber(val)
  local s = val:gsub(",", "")
  local n, rest = s:match("^%s*(%d+%.?%d*)(.*)$")
  if not n then return nil end
  if rest:match("^%s*[xXeE%^]") then return nil end
  return tonumber(n)
end

local function digitsToNumber(s)
  if type(s) == "number" then return s end
  if type(s) ~= "string" then return nil end
  local digits = s:gsub("[^%d]", "")
  if digits == "" then return nil end
  return tonumber(digits)
end

local function parseInfo(d, info)
  for i = 1, #info do
    local line = stripCodes(info[i])
    local key, val = line:match("^(.-)\\+(.*)$")
    if not key then key, val = line, "" end

    if key:find("used_capacity", 1, true) then
      d.percent = d.percent or leadingNumber(val)
    elseif key:find("total_capacity", 1, true) then
      d.capacity = d.capacity or leadingNumber(val)
    elseif key:find("eu_stored", 1, true) then
      d.stored = d.stored or leadingNumber(val)
    elseif key:find("passive_loss", 1, true) then
      d.passive = d.passive or leadingNumber(val)
    elseif key:find("avg_eu_in.sec", 1, true) then
      d.avgIn = d.avgIn or leadingNumber(val)
    elseif key:find("avg_eu_out.sec", 1, true) then
      d.avgOut = d.avgOut or leadingNumber(val)
    elseif key:find("time_to", 1, true) then
      d.timeTo[#d.timeTo + 1] = { which = key:match("time_to%.(%w+)") or "?", text = val }
    elseif key:find("wireless_mode", 1, true) then
      d.wirelessMode = key:match("wireless_mode%.(%w+)") or val
    elseif key:find("wireless_eu", 1, true) then
      d.wirelessEU = d.wirelessEU or leadingNumber(val)
    elseif key:find("maintenance_status", 1, true) then
      d.maintenance = key:match("maintenance_status%.(%w+)") or val
    elseif key:find("capacitors", 1, true) then
      local tier, count = val:match("^(%w+)\\+(%d+)")
      if tier then d.capacitors[#d.capacitors + 1] = tier .. " x" .. count end
    end
  end
end

local function readLSC()
  local d = { online = false, capacitors = {}, timeTo = {} }
  local f = state.lsc
  if not f then return d end
  local p = f.proxy
  d.name    = try(p, "getName")
  d.active  = try(p, "isMachineActive")
  d.allowed = try(p, "isWorkAllowed")    -- false = LSC switched off

  local info = try(p, "getSensorInformation")
  if type(info) == "table" then parseInfo(d, info) end

  -- Fallbacks if the sensor text was missing or changed format
  if not d.stored   then d.stored   = digitsToNumber(try(p, "getStoredEUString")) end
  if not d.capacity then d.capacity = digitsToNumber(try(p, "getEUCapacityString")) end
  if not d.percent and d.stored and d.capacity and d.capacity > 0 then
    d.percent = d.stored / d.capacity * 100
  end
  if d.percent then d.percent = clamp(d.percent, 0, 100) end

  d.online = d.name ~= nil
  return d
end

----------------------------------------------------------------
-- AE2: FUEL COUNT (fluid chosen on screen)
----------------------------------------------------------------
local function loadFuel()
  state.fuelName = config.fuelName
  local f = io.open(config.fuelFile, "r")
  if not f then return end
  local line = f:read("*l")
  f:close()
  line = line and line:gsub("^%s+", ""):gsub("%s+$", "")
  if line and line ~= "" then state.fuelName = line end
end

local function saveFuel()
  local f = io.open(config.fuelFile, "w")
  if not f then return false end
  f:write(state.fuelName, "\n")
  f:close()
  return true
end
loadFuel()

-- Returns amount (L/mB) or nil, errorMessage.
-- An exact name match wins (so "Benzene" doesn't also count Nitrobenzene);
-- if nothing matches exactly, any fluid whose name contains the text counts.
local function readNitro()
  if not state.me then return nil, "no ME Interface found" end
  if not state.me.getFluidsInNetwork then return nil, "no getFluidsInNetwork method" end
  local ok, fluids = pcall(state.me.getFluidsInNetwork)
  if not ok or type(fluids) ~= "table" then return nil, "ME network unavailable" end
  local want = state.fuelName:lower()
  local exact, part, exactLabel, partLabel = 0, 0, nil, nil
  for i = 1, (fluids.n or #fluids) do
    local f = fluids[i]
    if f then
      local label = tostring(f.label or "")
      local l, n = label:lower(), tostring(f.name or ""):lower()
      if l == want or n == want then
        exact = exact + (f.amount or 0); exactLabel = exactLabel or label
      elseif l:find(want, 1, true) or n:find(want, 1, true) then
        part = part + (f.amount or 0); partLabel = partLabel or label
      end
    end
  end
  if exactLabel then
    state.fuelLabel, state.fuelMatch = exactLabel, "exact"
    return exact, nil
  elseif partLabel then
    state.fuelLabel, state.fuelMatch = partLabel, "partial"
    return part, nil
  end
  state.fuelLabel, state.fuelMatch = nil, "none"
  return 0, nil
end

----------------------------------------------------------------
-- WIRELESS SHARING (for lscstats.lua, gtgraphs.lua, Lymanos)
----------------------------------------------------------------
local wlan = nil
if config.wireless then
  for addr in component.list("modem") do
    local m = component.proxy(addr)
    if m.isWireless() then wlan = m; break end
  end
  if wlan then pcall(wlan.setStrength, config.wirelessStrength) end
end

local lastShare = -math.huge
local function shareData()
  if not wlan then return end
  local d = state.data or {}
  local payload = serialization.serialize({
    v = 1,
    online   = d.online or false,
    percent  = d.percent,
    stored   = d.stored,
    capacity = d.capacity,
    avgIn    = d.avgIn,
    avgOut   = d.avgOut,
    passive  = d.passive,
    outputOn = state.outputOn,   -- true = fuel regulators running (charging)
    manual   = state.manual,
    held     = state.held,       -- FUEL STOP is holding the regulators off
    failsafe = state.tripped,    -- failsafe tripped: LSC switched off
    -- seconds since the signal last flipped, so receivers can timestamp the
    -- flip exactly even if they missed the instant broadcast
    sinceChange    = state.changedAt and (computer.uptime() - state.changedAt) or 0,
    changeObserved = state.changeObserved,
    nitro    = state.nitro,      -- tracked fuel in AE2 (L), nil = unknown
    fuel     = state.fuelLabel or state.fuelName,   -- which fluid "nitro" is
  })
  pcall(wlan.broadcast, config.wirelessPort, "LSCFUEL", 1, payload)
  lastShare = computer.uptime()
end

----------------------------------------------------------------
-- REDSTONE CONTROL
----------------------------------------------------------------
local function stamp() return "[up " .. fmtUptime(computer.uptime()) .. "] " end

local function outputOn()
  if not state.rs then return nil end
  local ok, lvl = pcall(state.rs.getOutput, config.outputSides[1])
  if not ok or type(lvl) ~= "number" then return nil end
  return lvl > 0
end

local function setBlock(rs, sideList, level)
  for _, s in ipairs(sideList) do
    local ok, err = pcall(rs.setOutput, s, level)
    if not ok then return false, tostring(err) end
  end
  return true
end

-- second block's signal: true/false, nil = unknown / not connected
local function output2On()
  if not state.rs2 then return nil end
  local ok, lvl = pcall(state.rs2.getOutput, config.outputSides2[1])
  if not ok or type(lvl) ~= "number" then return nil end
  return lvl > 0
end

-- switches BOTH blocks (block #2 too, even if block #1 failed)
local function setOutput(on)
  local level = on and config.onLevel or config.offLevel
  local ok, err = true, nil
  if state.rs then ok, err = setBlock(state.rs, config.outputSides, level)
  else ok, err = false, "no Redstone I/O found" end
  if state.rs2 then
    local ok2, err2 = setBlock(state.rs2, config.outputSides2, level)
    if not ok2 then
      state.rs2 = nil                                  -- re-find it next poll
      if ok then ok, err = false, "I/O #2: " .. tostring(err2) end
    end
  end
  return ok, err
end

-- keep block #2 in step with block #1 (newly connected, or changed by hand)
local function syncSecond()
  if not state.rs2 then return end
  local want = outputOn()
  if want == nil then return end
  local cur = output2On()
  if cur ~= want then
    local ok = setBlock(state.rs2, config.outputSides2, want and config.onLevel or config.offLevel)
    if ok then state.lastAction = stamp() .. "Redstone I/O #2 set " .. (want and "ON" or "OFF") .. " to match I/O #1"
    else state.rs2 = nil end
  end
end

local function setLSC(on)
  local p = state.lsc and state.lsc.proxy
  if not p then return false, "LSC not found" end
  if not p.setWorkAllowed then return false, "setWorkAllowed unavailable" end
  local ok, err = pcall(p.setWorkAllowed, on)
  return ok, err
end

-- out of fuel: regulators OFF, LSC OFF, and stay that way until RESET
local function tripFailsafe(pct)
  local ok1, e1 = setOutput(false)
  local ok2, e2 = setLSC(false)
  state.tripped, state.manual, state.held = true, false, false
  state.reason = string.format("FAILSAFE: charge %.1f%% with fuel ON -> fuel ran out?", pct)
  state.lastAction = stamp() .. "FAILSAFE TRIPPED - regulators OFF" .. (ok1 and "" or (" (FAILED: " .. tostring(e1) .. ")"))
    .. ", LSC OFF" .. (ok2 and "" or (" (FAILED: " .. tostring(e2) .. ")"))
  computer.beep(1000, 0.3)
end

local function resetFailsafe()
  local ok, err = setLSC(true)
  state.tripped = false
  state.lastAction = stamp() .. "Failsafe reset -> LSC ON, automatic control" ..
    (ok and "" or (" - FAILED: " .. tostring(err)))
end

local function control(pct)
  local current = outputOn()
  local want
  if state.tripped then
    want = false
    state.reason = "FAILSAFE -> fuel + LSC OFF. Refill, then RESET FAILSAFE"
  elseif state.held then
    want = false
    state.reason = (pct < config.lowPercent)
      and string.format("FUEL STOP held - charge under %g%%! Click RESUME AUTO", config.lowPercent)
      or "FUEL STOP -> regulators held OFF (RESUME AUTO to undo)"
  elseif state.manual then
    -- Manual run: force ON until the normal OFF threshold, then hand back to auto
    if pct >= config.highPercent then
      state.manual = false
      want = false
      state.reason = string.format("manual run finished at %g%% -> regulators OFF", config.highPercent)
    else
      want = true
      state.reason = string.format("MANUAL RUN -> forcing regulators ON until %g%%", config.highPercent)
    end
  elseif pct < config.lowPercent then
    want = true
    state.reason = string.format("charge below %g%% -> regulators should be ON", config.lowPercent)
  elseif pct >= config.highPercent then
    want = false
    state.reason = string.format("charge reached %g%% -> regulators should be OFF", config.highPercent)
  else
    want = current
    state.reason = "between thresholds -> holding current output"
  end
  if want ~= nil and want ~= current then
    local ok, err = setOutput(want)
    state.lastAction = string.format("[up %s] Regulators %s (charge %.1f%%)%s",
      fmtUptime(computer.uptime()),
      want and "ENABLED" or "DISABLED",
      pct,
      ok and "" or (" - FAILED: " .. tostring(err)))
  end
end

-- FUEL STOP button: hold the regulators off / release back to automatic
local function toggleHold()
  if state.held then
    state.held = false
    state.lastAction = stamp() .. "Fuel stop released -> automatic control"
  else
    state.held, state.manual = true, false
    local ok, err = setOutput(false)
    state.lastAction = stamp() .. "FUEL STOP -> regulators DISABLED (held)" ..
      (ok and "" or (" - FAILED: " .. tostring(err)))
  end
end

-- FUEL START button
local function toggleManual()
  local pct = state.data and state.data.percent
  local stamp = stamp()
  state.held = false
  if state.manual then
    state.manual = false
    if not pct or pct >= config.lowPercent then
      local ok, err = setOutput(false)
      state.lastAction = stamp .. "Manual run stopped -> regulators DISABLED" ..
        (ok and "" or (" - FAILED: " .. tostring(err)))
    else
      state.lastAction = stamp .. "Manual run stopped (charge below low threshold, automatic ON continues)"
    end
  else
    state.manual = true
    state.lastAction = stamp .. "Manual run STARTED"
  end
end

----------------------------------------------------------------
-- UI PRIMITIVES
----------------------------------------------------------------
local function fit(text, width)
  text = tostring(text or "")
  local len = unicode.len(text)
  if len > width then return unicode.sub(text, 1, width) end
  return text .. string.rep(" ", width - len)
end

local function put(x, y, text, fg, bg)
  gpu.setBackground(bg or C.background)
  gpu.setForeground(fg or C.text)
  gpu.set(x, y, text)
end

local function field(x, y, width, text, fg)
  put(x, y, fit(text, width), fg)
end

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

-- Big 3x5 block font. '#' = filled, '.' = empty.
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
      local line = g[r]:gsub("#", "██"):gsub("%.", "  ")
      rows[r] = rows[r] .. line .. "  "
    end
  end
  for r = 1, 5 do put(x, y + r - 1, fit(rows[r], 52), color) end
end

----------------------------------------------------------------
-- UI: THE CHARGE BAR
----------------------------------------------------------------
local BAR_X, BAR_Y, BAR_W = 4, 12, 86
local PARTIAL = { "▏", "▎", "▍", "▌", "▋", "▊", "▉" }   -- 1/8 .. 7/8 blocks

local function drawBarFrame(color)
  gpu.setBackground(C.background)
  gpu.setForeground(color)
  gpu.set(BAR_X - 1, BAR_Y - 1, "╔" .. string.rep("═", BAR_W) .. "╗")
  gpu.set(BAR_X - 1, BAR_Y + 3, "╚" .. string.rep("═", BAR_W) .. "╝")
  for r = 0, 2 do
    gpu.set(BAR_X - 1, BAR_Y + r, "║")
    gpu.set(BAR_X + BAR_W, BAR_Y + r, "║")
    gpu.set(BAR_X + BAR_W + 1, BAR_Y + r, "██")   -- battery terminal
  end
end

local function drawBar(pct, on, frame)
  pct = pct or 0
  local fill = pct / 100 * BAR_W
  local full = math.min(BAR_W, math.floor(fill))
  local eighths = (full >= BAR_W) and 0 or math.floor((fill - full) * 8)

  -- Merge neighbouring cells of the same gradient shade into runs
  local runs = {}
  for i = 0, full - 1 do
    local q = math.floor(i / BAR_W * 16)
    local last = runs[#runs]
    if last and last.q == q then
      last.n = last.n + 1
    else
      runs[#runs + 1] = { q = q, x = i, n = 1 }
    end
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

  -- Moving highlight while the regulators are running ("charging")
  if on and full > 3 then
    local pos = (frame * 3) % (full + 6) - 3
    for i = pos, pos + 2 do
      if i >= 0 and i < full then
        gpu.setBackground(C.barBg)
        gpu.setForeground(mix(gradient(i / BAR_W), 0xFFFFFF, 0.55))
        for row = 0, 2 do gpu.set(BAR_X + i, BAR_Y + row, "█") end
      end
    end
  end

  -- Frame pulses while running
  local frameColor = C.border
  if on then frameColor = (frame % 4 < 2) and 0x00E5FF or 0x0077AA end
  drawBarFrame(frameColor)
end

----------------------------------------------------------------
-- UI LAYOUT
----------------------------------------------------------------
local function drawStatic()
  gpu.setBackground(C.background)
  gpu.fill(1, 1, W, H, " ")
  gpu.setBackground(C.accent)
  gpu.fill(1, 1, W, 1, " ")
  put(2, 1, " LSC POWER CONTROLLER ", 0xFFFFFF, C.accent)

  panel(1, 3, W, 17, "LAPOTRONIC SUPERCAPACITOR")
  panel(1, 20, W, 8, "ENERGY FLOW")
  panel(1, 28, W, 6, "CONTROLLER")
  panel(1, 34, W, 4, "REDSTONE I/O #2")

  -- Threshold markers under the bar
  local lowX  = BAR_X + math.floor(BAR_W * config.lowPercent / 100)
  local highX = BAR_X + math.floor(BAR_W * config.highPercent / 100)
  put(lowX, 16, "▲", C.bad)
  put(highX, 16, "▲", C.good)
  put(lowX, 17, string.format("%g%%  fuel ON below", config.lowPercent), C.bad)
  local highLabel = string.format("fuel OFF at %g%%", config.highPercent)
  put(highX - #highLabel + 1, 17, highLabel, C.good)
  if config.failsafe then
    local fsX = BAR_X + math.floor(BAR_W * config.failsafePercent / 100)
    put(fsX, 16, "▲", 0xFF00FF)
    put(fsX, 18, string.format("%g%%  failsafe: fuel + LSC OFF if the fuel runs out", config.failsafePercent), 0xFF00FF)
  end
  put(BAR_X, 17, "0%", C.dim)
  put(BAR_X + BAR_W - 4, 17, "100%", C.dim)

  put(2, H, " Press Q to quit   |   Wireless: " ..
    (wlan and ("sharing on port " .. config.wirelessPort) or "off / no wireless card") .. " ", C.dim)
end

-- Buttons (bottom-right of the CONTROLLER panel): FUEL START | FUEL STOP,
-- or one RESET FAILSAFE button after the failsafe tripped
local function buttonRect()
  return W - 33, 29, 31, 3   -- whole button area: x, y, width, height
end
local function startRect() local x, y, w, h = buttonRect(); return x, y, 15, h end
local function stopRect()  local x, y, w, h = buttonRect(); return x + 16, y, w - 16, h end

-- Fuel counter (bottom-right of the ENERGY FLOW panel, above the buttons).
-- Row 24 is the fuel name: click it to type a different fluid.
local FUEL_ROW = 24
local function drawNitro()
  local bx, _, bw = buttonRect()
  local name = state.fuelLabel or state.fuelName
  if state.editFuel then
    put(bx, FUEL_ROW, fit(" FUEL: " .. state.fuelInput .. "_", bw), 0x000000, C.accent)
  else
    put(bx, FUEL_ROW, fit(" FUEL: " .. name, bw - 7), 0xFFFFFF, 0x1F3F5F)
    put(bx + bw - 7, FUEL_ROW, " [edit]", C.accent, 0x1F3F5F)
  end
  local text, color, sub
  if state.nitro then
    text = commas(state.nitro) .. " L"
    color = (state.nitro > 0) and C.good or C.bad
    if state.fuelMatch == "none" then
      sub, color = "no fluid called \"" .. state.fuelName .. "\" in ME", C.bad
    elseif state.nitro > 0 then
      sub = state.fuelMatch == "partial" and "partial name match - fuel available" or "fuel supply available"
    else
      sub = "OUT OF " .. name:upper()
    end
  else
    text, color = "n/a", C.bad
    sub = tostring(state.nitroErr or "waiting for ME data...")
  end
  if state.editFuel then sub = "type a fluid name: Enter = save, Esc = cancel"
  elseif state.fuelMsg then sub = state.fuelMsg end
  field(bx, 25, bw, text, color)
  field(bx, 26, bw, sub, C.dim)
end

-- typing a new fuel name
local function fuelKey(ch, code)
  if code == 28 or code == 156 then                     -- Enter
    local v = state.fuelInput:gsub("^%s+", ""):gsub("%s+$", "")
    state.editFuel, state.fuelInput = false, ""
    if v == "" then state.fuelMsg = "empty name - nothing changed"; return end
    state.fuelName = v
    state.fuelLabel, state.nitro, state.lastNitro = nil, nil, -math.huge   -- re-read right away
    state.fuelMsg = saveFuel() and ("now tracking \"" .. v .. "\" - saved") or "in use, but could not save!"
    state.lastAction = stamp() .. "Fuel tracked changed to \"" .. v .. "\""
  elseif code == 1 then state.editFuel, state.fuelInput = false, ""     -- Esc
  elseif code == 14 then state.fuelInput = state.fuelInput:sub(1, -2)   -- Backspace
  elseif ch and ch >= 32 and ch < 127 and #state.fuelInput < 28 then
    state.fuelInput = state.fuelInput .. string.char(ch)
  end
end

local function drawBtn(x, y, w, h, text, fg, bg)
  gpu.setBackground(bg)
  gpu.fill(x, y, w, h, " ")
  local pad = math.max(0, math.floor((w - unicode.len(text)) / 2))
  put(x, y + math.floor(h / 2), fit(string.rep(" ", pad) .. text, w), fg, bg)
end

local function drawButton(frame)
  local bx, by, bw, bh = buttonRect()
  if state.tripped then
    local flash = (frame % 4 < 2)
    drawBtn(bx, by, bw, bh, "[ RESET FAILSAFE ]", 0xFFFFFF, flash and C.bad or 0x801818)
    field(bx, by + 3, bw, "turns the LSC back on", C.bad)
    return
  end
  local x, y, w, h = startRect()
  if state.manual then drawBtn(x, y, w, h, "■ STOP RUN", 0x1A1000, C.warn)
  else drawBtn(x, y, w, h, "▶ FUEL START", 0xFFFFFF, 0x1F5FBF) end
  x, y, w, h = stopRect()
  if state.held then drawBtn(x, y, w, h, "▶ RESUME AUTO", 0x1A1000, C.warn)
  else drawBtn(x, y, w, h, "■ FUEL STOP", 0xFFFFFF, 0x8A2A2A) end
  gpu.setBackground(C.background)
  gpu.fill(bx + 15, by, 1, bh, " ")
  field(bx, by + 3, bw, "click a button to toggle it", C.dim)
end

local function render(frame)
  local d = state.data or { capacitors = {}, timeTo = {} }
  local pct = d.percent
  local on = state.outputOn
  local x, w = 3, W - 4
  local w3 = w - 34   -- controller panel text leaves room for the button

  put(W - 20, 1, fit("uptime " .. fmtUptime(computer.uptime()), 19), 0xFFFFFF, C.accent)

  -- Panel 1: stored line, big percentage, status banner, bar
  if not state.lsc then
    field(x, 4, w, "LSC not found. Set config.lscAddress (see probe.lua).", C.bad)
  elseif not d.online then
    field(x, 4, w, "LSC not responding.", C.bad)
  elseif d.stored and d.capacity then
    field(x, 4, w, "Stored: " .. commas(d.stored) .. " EU  of  " .. commas(d.capacity) .. " EU", C.text)
  else
    field(x, 4, w, "Stored: n/a", C.dim)
  end

  drawBig(4, 5, pct and string.format("%.1f%%", pct) or "--.-%", pct and gradient(pct / 100) or C.dim)

  local RX, RW = 58, W - 60
  local text, fg, bg
  if state.tripped then
    text, fg, bg = "FAILSAFE: FUEL + LSC OFF", 0xFFFFFF, (frame % 4 < 2) and C.bad or 0x801818
  elseif state.held then
    text, fg, bg = "FUEL REGULATORS: HELD OFF", 0x1A1000, C.warn
  elseif on == true then
    text, fg, bg = "FUEL REGULATORS: ON", 0x001A0A, 0x2ECC71
  elseif on == false then
    text, fg, bg = "FUEL REGULATORS: OFF", 0xFFFFFF, 0x3A4058
  else
    text, fg, bg = "REGULATOR OUTPUT: UNKNOWN", 0xFFFFFF, 0xA03030
  end
  gpu.setBackground(bg)
  gpu.fill(RX, 5, RW, 1, " ")
  gpu.fill(RX, 7, RW, 1, " ")
  local pad = math.max(0, math.floor((RW - unicode.len(text)) / 2))
  put(RX, 6, fit(string.rep(" ", pad) .. text, RW), fg, bg)

  if on == true then
    local s = ""
    for i = 0, RW - 1 do s = s .. (((i - frame) % 4 == 0) and "»" or " ") end
    put(RX, 8, fit(s, RW), C.good)
  else
    field(RX, 8, RW, "regulators idle", C.dim)
  end
  field(RX, 9, RW, string.format("ON below %g%%   |   OFF at %g%%", config.lowPercent, config.highPercent), C.dim)
  if state.tripped then
    field(RX, 10, RW, "LSC switched off to save its power", C.bad)
  elseif d.allowed == false then
    field(RX, 10, RW, "LSC is switched OFF", C.warn)
  else
    field(RX, 10, RW, config.failsafe and string.format("failsafe armed at %g%%", config.failsafePercent) or "failsafe disabled", C.dim)
  end

  drawBar(pct, on == true, frame)

  -- Panel 2: energy flow
  local ex = 3
  field(ex, 21, w, string.format("Average input (5s):  %s      Average output (5s):  %s",
    d.avgIn and commas(d.avgIn) or "n/a", d.avgOut and commas(d.avgOut) or "n/a"))
  field(ex, 22, w, "Passive loss:  " .. (d.passive and (commas(d.passive) .. " EU/t") or "n/a"))
  if #d.timeTo > 0 then
    local t = d.timeTo[1]
    field(ex, 23, w, "Time to " .. t.which .. ":  " .. t.text)
  else
    field(ex, 23, w, "Time to empty/full:  n/a", C.dim)
  end
  field(ex, 24, w3, "Capacitors:  " .. (#d.capacitors > 0 and table.concat(d.capacitors, "   ") or "n/a"))
  field(ex, 25, w3, "Wireless mode:  " .. tostring(d.wirelessMode or "n/a") ..
    (d.wirelessEU and ("   (wireless EU: " .. commas(d.wirelessEU) .. ")") or ""))
  local mColor = (d.maintenance == "ok") and C.good or C.warn
  field(ex, 26, w3, "Maintenance:  " .. tostring(d.maintenance or "n/a"), d.maintenance and mColor or C.dim)
  drawNitro()

  -- Panel 3: controller
  local status, sColor
  if not d.online then status, sColor = "OFFLINE", C.bad
  elseif d.active then status, sColor = "ACTIVE", C.good
  else status, sColor = "IDLE", C.dim end
  field(ex, 29, w3, "LSC: " .. tostring(d.name or "?") ..
    (state.lsc and ("  [" .. state.lsc.address:sub(1, 8) .. "]") or "") .. "   status: " .. status, sColor)

  if state.rs then
    local names = {}
    for _, s in ipairs(config.outputSides) do names[#names + 1] = tostring(sides[s] or s) end
    field(ex, 30, w3, "Redstone I/O: " .. state.rsAddress:sub(1, 8) .. "   output sides: " ..
      table.concat(names, ", ") .. "   ON=" .. config.onLevel .. "  OFF=" .. config.offLevel)
  else
    field(ex, 30, w3, "No Redstone I/O found - regulators cannot be controlled!", C.bad)
  end
  field(ex, 31, w3, "Reason: " .. tostring(state.reason))
  field(ex, 32, w3, "Last action: " .. state.lastAction, C.dim)
  drawButton(frame)

  -- Panel 4: second Redstone I/O block
  if not config.redstone2 then
    field(ex, 35, w, "Second Redstone I/O disabled (config.redstone2 = false)", C.dim)
    field(ex, 36, w, "", C.dim)
  elseif state.rs2 then
    local on2 = output2On()
    local parts = {}
    for _, s in ipairs(config.outputSides2) do
      local ok, lvl = pcall(state.rs2.getOutput, s)
      parts[#parts + 1] = tostring(sides[s] or s) .. "=" .. ((ok and type(lvl) == "number") and lvl or "?")
    end
    local inStep = (on2 == outputOn())
    field(ex, 35, w, "Redstone I/O #2: " .. state.rs2Address:sub(1, 8) .. "   output sides: " ..
      table.concat(parts, ", ") .. "   ON=" .. config.onLevel .. "  OFF=" .. config.offLevel)
    local txt, col
    if on2 == nil then txt, col = "Output: UNKNOWN", C.bad
    else txt, col = "Output: " .. (on2 and "ON" or "OFF"), on2 and C.good or C.dim end
    field(ex, 36, w, txt .. (inStep and "   (in step with I/O #1)" or "   (out of step - fixing)"), inStep and col or C.warn)
  else
    field(ex, 35, w, "Redstone I/O #2: not connected - connect a second block to the computer network", C.warn)
    field(ex, 36, w, "Searching every second. Only I/O #1 is switched for now.", C.dim)
  end
end

----------------------------------------------------------------
-- MAIN LOOP
----------------------------------------------------------------
local function poll()
  if not state.lsc then state.lsc = findLSC() end
  if not state.rs then state.rs, state.rsAddress = findRS() end
  if not state.rs2 then
    state.rs2, state.rs2Address = findRS2()
    if state.rs2 then state.lastAction = stamp() .. "Redstone I/O #2 found [" .. state.rs2Address:sub(1, 8) .. "]" end
  end

  if computer.uptime() - state.lastNitro >= config.nitroInterval then
    state.lastNitro = computer.uptime()
    if not state.me then state.me = findME() end
    state.nitro, state.nitroErr = readNitro()
    if not state.nitro then state.me = nil end  -- force re-discovery
  end

  local d = readLSC()
  state.data = d
  if not d.online then state.lsc = nil end  -- force re-discovery

  -- LSC already switched off when we start (e.g. failsafe before a restart):
  -- show the RESET button so it can be turned back on from here
  if state.firstRead and d.online then
    state.firstRead = false
    if d.allowed == false then
      state.tripped = true
      state.lastAction = stamp() .. "LSC found switched OFF at startup - click RESET FAILSAFE to turn it on"
    end
  end
  -- failsafe: fuel ON for a while but the charge still fell below failsafePercent
  if config.failsafe and not state.tripped and d.percent and outputOn() == true
      and state.onSince and computer.uptime() - state.onSince >= config.failsafeGrace
      and d.percent < config.failsafePercent then
    tripFailsafe(d.percent)
  end

  if d.percent then
    control(d.percent)
  elseif state.tripped or state.held then
    if outputOn() ~= false then setOutput(false) end
    state.reason = state.tripped and "FAILSAFE TRIPPED -> regulators + LSC OFF" or "FUEL STOP -> regulators held OFF"
  elseif state.manual then
    state.reason = "MANUAL RUN (LSC unreadable) -> forcing regulators ON"
    if outputOn() ~= true then setOutput(true) end
  else
    state.reason = "LSC read failed -> holding current output"
  end
  syncSecond()
  local before = state.outputOn
  state.outputOn = outputOn()
  if state.outputOn == true and before ~= true then state.onSince = computer.uptime() end
  if state.outputOn ~= true then state.onSince = nil end
  if state.outputOn ~= before then
    state.changedAt = computer.uptime()
    state.changeObserved = (before ~= nil and state.outputOn ~= nil)
  end
  -- share every broadcastInterval, and right away when the fuel signal flips
  if state.outputOn ~= before or computer.uptime() - lastShare >= config.broadcastInterval then
    shareData()
  end
end

local function run()
  local maxW, maxH = gpu.maxResolution()
  W = math.min(config.resolution[1], maxW)
  H = math.min(config.resolution[2], maxH)
  BAR_W = W - 14
  gpu.setResolution(W, H)
  term.setCursorBlink(false)
  drawStatic()

  local frame = 0
  local lastPoll = -math.huge
  while true do
    if computer.uptime() - lastPoll >= config.updateInterval then
      lastPoll = computer.uptime()
      poll()
    end
    frame = frame + 1
    render(frame)
    local ev, scr, a, b = event.pull(config.frameInterval)
    if ev == "key_down" then
      if state.editFuel then
        fuelKey(a, b)
        if not state.editFuel then lastPoll = -math.huge end
      elseif a == 113 or a == 81 then
        break
      end
    end
    if ev == "touch" and scr == gpu.getScreen() then
      local tx, ty = math.floor(a), math.floor(b)
      local function inside(x, y, w, h) return tx >= x and tx < x + w and ty >= y and ty < y + h end
      local hitAny = true
      local fx, _, fw = buttonRect()
      if inside(fx, FUEL_ROW, fw, 1) then
        state.editFuel, state.fuelInput, state.fuelMsg = true, "", nil
        hitAny = false
      elseif state.editFuel then
        state.editFuel, state.fuelInput = false, ""        -- clicked elsewhere: cancel typing
      end
      if not inside(fx, FUEL_ROW, fw, 1) then
      if state.tripped then
        if inside(buttonRect()) then resetFailsafe() else hitAny = false end
      elseif inside(startRect()) then toggleManual()
      elseif inside(stopRect()) then toggleHold()
      else hitAny = false end
      end
      if hitAny then lastPoll = -math.huge end   -- apply the change immediately
    end
  end
end

local ok, err = pcall(run)

if config.onExit == "off" and state.rs then
  pcall(setOutput, false)
  -- tell lscstats/gtgraphs right away that the regulators are now OFF
  if state.outputOn ~= false then
    state.outputOn, state.changedAt, state.changeObserved = false, computer.uptime(), true
  end
  pcall(shareData)
end

pcall(function()
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  gpu.setResolution(gpu.maxResolution())
  term.clear()
end)

if not ok and not tostring(err):find("interrupted") then
  io.stderr:write("lscfuel crashed: " .. tostring(err) .. "\n")
end
