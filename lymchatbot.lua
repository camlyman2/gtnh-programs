--[[
  lymchatbot.lua - Lyra, powered by Lymanos
  A rule-based chatbot for OpenComputers (GTNH) with long-term memory per profile.

  Hardware: Tier 3 server (or computer) + Tier 3 GPU + screen + keyboard.
            Any number of RAIDs / hard drives. Every writable drive except the
            boot drive is used for storage (the boot drive is only used if
            nothing else is connected).

  Storage layout (on each data drive, under /lymchat):
    registry.db              profiles list + shared knowledge (copied to every drive)
    u/<user>/profile.db      everything a user has told the bot
    u/<user>/log_<n>.txt     full chat log, split into 64 KB chunks that are
                             spread over whichever drive has the most free space

  Keys: Enter send - Up/Down input history - PgUp/PgDn or scroll wheel to scroll
  Type /help in chat for commands. Ctrl+C (or /quit) exits.
]]

local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local unicode       = require("unicode")
local serialization = require("serialization")
local keyboard      = require("keyboard")
local term          = require("term")

------------------------------------------------------------------------
-- Config
------------------------------------------------------------------------
local CFG = {
  botName      = "Lyra",
  tzOffset     = -5,        -- hours from UTC for the clock (-5 = US Eastern, -4 during DST)
  tzLabel      = "ET",
  clock24      = false,     -- true = 24-hour clock
  chunkSize    = 64 * 1024, -- bytes per log chunk file
  historyLoad  = 400,       -- log lines loaded into RAM at login (for recall)
  showOnLogin  = 16,        -- old messages shown on screen at login
  typingDelay  = 0.25,      -- seconds of "Lyra is typing..."
  askChance    = 0.35,      -- chance to ask the player a question about themselves
  maxInput     = 400,
  root         = "/lymchat",
}

local T = {           -- dark theme
  bg     = 0x0E0F13,
  panel  = 0x181A21,
  panel2 = 0x262935,
  input  = 0x15171D,
  text   = 0xD6D8E0,
  dim    = 0x666B7A,
  accent = 0x9D8CFF,
  user   = 0x5EA8FF,
  bot    = 0x6EE7A8,
  sys    = 0xE5B567,
  err    = 0xF07178,
  cursor = 0xD6D8E0,
}

local BOT = CFG.botName:lower()

------------------------------------------------------------------------
-- Small helpers
------------------------------------------------------------------------
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function pick(t) return t[math.random(#t)] end
local function cap(s) return (s:gsub("^%l", string.upper)) end
local function capWords(s) return (s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)) end
local function wc(s) local n = 0 for _ in s:gmatch("%S+") do n = n + 1 end return n end
local function plural(n, w) return n .. " " .. w .. (n == 1 and "" or "s") end

local function fill(tpl, vars)
  return (tpl:gsub("{(%w+)}", function(k)
    local v = vars[k]
    if v == nil then return "{" .. k .. "}" end
    return tostring(v)
  end))
end

local function fmtNum(n)
  local s = tostring(math.floor(n))
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""):gsub("^%-,", "-"))
end

local function fmtBytes(n)
  if n >= 1024 * 1024 then return string.format("%.1f MB", n / 1048576) end
  if n >= 1024 then return string.format("%.1f KB", n / 1024) end
  return n .. " B"
end

local function joinList(t, max)
  max = max or #t
  local n = #t
  if n == 0 then return "" end
  local shown = {}
  for i = 1, math.min(n, max) do shown[i] = t[i] end
  if n > max then return table.concat(shown, ", ") .. " and " .. (n - max) .. " more" end
  if #shown == 1 then return shown[1] end
  return table.concat(shown, ", ", 1, #shown - 1) .. " and " .. shown[#shown]
end

local function hash(s)
  local h = 7
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 1000003 end
  return h
end

------------------------------------------------------------------------
-- Real-world time (tmpfs lastModified trick, re-synced every minute)
------------------------------------------------------------------------
local clockSync = { real = 0, up = -1000 }
local function now()
  local up = computer.uptime()
  if up - clockSync.up > 60 then
    local ok, t = pcall(function()
      local fs = component.proxy(computer.tmpAddress())
      local h = fs.open("/.lymclock", "w")
      fs.write(h, "t")
      fs.close(h)
      return fs.lastModified("/.lymclock") / 1000
    end)
    if ok and t and t > 1e9 then clockSync.real, clockSync.up = t, up
    else clockSync.real, clockSync.up = os.time(), up end
  end
  return math.floor(clockSync.real + (up - clockSync.up))
end

local function civil(t)
  t = t + CFG.tzOffset * 3600
  local days = math.floor(t / 86400)
  local secs = t - days * 86400
  local z = days + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local m = mp < 10 and mp + 3 or mp - 9
  if m <= 2 then y = y + 1 end
  return { year = y, month = m, day = d, hour = math.floor(secs / 3600),
           min = math.floor(secs % 3600 / 60), wday = (days + 4) % 7 }
end

local MONTHS = { "January","February","March","April","May","June","July","August","September","October","November","December" }
local DAYS = { [0] = "Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday" }

local function clockStr(t)
  local c = civil(t)
  if CFG.clock24 then return string.format("%02d:%02d", c.hour, c.min) end
  local h = c.hour % 12
  if h == 0 then h = 12 end
  return string.format("%d:%02d %s", h, c.min, c.hour < 12 and "AM" or "PM")
end

local function dateStr(t)
  local c = civil(t)
  return string.format("%s, %s %d, %d", DAYS[c.wday], MONTHS[c.month], c.day, c.year)
end

local function duration(d)
  d = math.max(0, math.floor(d))
  if d < 60 then return plural(d, "second") end
  if d < 3600 then return plural(math.floor(d / 60), "minute") end
  if d < 86400 then return plural(math.floor(d / 3600), "hour") end
  if d < 86400 * 60 then return plural(math.floor(d / 86400), "day") end
  if d < 86400 * 730 then return plural(math.floor(d / (86400 * 30)), "month") end
  return plural(math.floor(d / (86400 * 365)), "year")
end

local function ago(t)
  if not t then return "a while ago" end
  local d = now() - t
  if d < 60 then return "just now" end
  if d >= 86400 and d < 172800 then return "yesterday" end
  return duration(d) .. " ago"
end

------------------------------------------------------------------------
-- Storage (RAIDs / drives)
------------------------------------------------------------------------
local Store = { drives = {} }
local reg = { rev = 0, users = {}, kb = {}, patterns = {}, replies = {}, jokes = {}, facts = {}, asks = {}, talks = {}, groups = {} }

local function readAll(fs, path)
  if not fs.exists(path) then return nil end
  local h = fs.open(path, "r")
  if not h then return nil end
  local parts = {}
  while true do
    local chunk = fs.read(h, math.huge)
    if not chunk then break end
    parts[#parts + 1] = chunk
  end
  fs.close(h)
  return table.concat(parts)
end

local function writeAll(fs, path, data)
  local tmp = path .. ".tmp"
  local h, err = fs.open(tmp, "w")
  if not h then return false, err end
  local ok, werr = fs.write(h, data)
  fs.close(h)
  if not ok then return false, werr end
  if fs.exists(path) then fs.remove(path) end
  return fs.rename(tmp, path)
end

local function appendTo(fs, path, data)
  local h, err = fs.open(path, "a")
  if not h then error("can't append to " .. path .. ": " .. tostring(err)) end
  fs.write(h, data)
  fs.close(h)
end

local function readSafe(fs, path)
  return readAll(fs, path) or readAll(fs, path .. ".tmp")
end

function Store.scan()
  Store.drives = {}
  local tmp, boot = computer.tmpAddress(), computer.getBootAddress()
  local bootDrive
  for addr in component.list("filesystem") do
    local fs = component.proxy(addr)
    if addr ~= tmp and not fs.isReadOnly() then
      if addr == boot then bootDrive = { addr = addr, fs = fs }
      else Store.drives[#Store.drives + 1] = { addr = addr, fs = fs } end
    end
  end
  if #Store.drives == 0 and bootDrive then Store.drives[1] = bootDrive end
  table.sort(Store.drives, function(a, b) return a.fs.spaceTotal() > b.fs.spaceTotal() end)
  for _, d in ipairs(Store.drives) do d.fs.makeDirectory(CFG.root) end
end

function Store.free(d) return math.max(0, d.fs.spaceTotal() - d.fs.spaceUsed()) end

function Store.pickDrive()
  local best, bestFree
  for _, d in ipairs(Store.drives) do
    local f = Store.free(d)
    if not best or f > bestFree then best, bestFree = d, f end
  end
  if not best then error("no storage drives available") end
  return best
end

local function fsFor(addr)
  for _, d in ipairs(Store.drives) do if d.addr == addr then return d.fs end end
  return nil
end

function Store.stats()
  local free, total = 0, 0
  for _, d in ipairs(Store.drives) do
    free = free + Store.free(d)
    total = total + d.fs.spaceTotal()
  end
  return #Store.drives, free, total
end

local REG_PATH = CFG.root .. "/registry.db"

function Store.loadRegistry()
  local best
  for _, d in ipairs(Store.drives) do
    local s = readSafe(d.fs, REG_PATH)
    if s then
      local ok, t = pcall(serialization.unserialize, s)
      if ok and type(t) == "table" and (not best or (t.rev or 0) > (best.rev or 0)) then best = t end
    end
  end
  reg = best or { rev = 0 }
  for _, f in ipairs({ "users", "kb", "patterns", "replies", "jokes", "facts", "asks", "talks", "groups" }) do reg[f] = reg[f] or {} end
end

function Store.saveRegistry()
  reg.rev = (reg.rev or 0) + 1
  local s = serialization.serialize(reg)
  for _, d in ipairs(Store.drives) do pcall(writeAll, d.fs, REG_PATH, s) end
end

local function userKey(name) return (name:lower():gsub("[^%w_%-]", "_")) end
local function userDir(key) return CFG.root .. "/u/" .. key end

local PROFILE_TABLES = { "iam", "fav", "likes", "dislikes", "has", "my", "wants", "plans", "notes", "moods", "triggers", "logChunks" }

local function fixProfile(p)
  for _, f in ipairs(PROFILE_TABLES) do if type(p[f]) ~= "table" then p[f] = {} end end
  p.msgs = p.msgs or 0
  p.sessions = p.sessions or 0
  p.created = p.created or now()
  return p
end

function Store.saveProfile(p)
  local u = reg.users[p.key]
  local fs = u and fsFor(u.home)
  if not fs then error("home drive for " .. p.name .. " is missing") end
  local ok, err = writeAll(fs, userDir(p.key) .. "/profile.db", serialization.serialize(p))
  if not ok then error("save failed: " .. tostring(err)) end
end

function Store.loadProfile(key)
  local u = reg.users[key]
  if not u then return nil, "no such profile" end
  local fs = fsFor(u.home)
  if not fs then return nil, "the drive holding this profile is not connected" end
  local s = readSafe(fs, userDir(key) .. "/profile.db")
  if not s then return nil, "profile file missing" end
  local ok, p = pcall(serialization.unserialize, s)
  if not ok or type(p) ~= "table" then return nil, "profile file is damaged" end
  return fixProfile(p)
end

function Store.createProfile(name)
  local key = userKey(name)
  local d = Store.pickDrive()
  d.fs.makeDirectory(userDir(key))
  local t = now()
  local p = fixProfile({ name = name, key = key, created = t, lastSeen = t })
  reg.users[key] = { name = name, home = d.addr, created = t, lastSeen = t }
  Store.saveRegistry()
  Store.saveProfile(p)
  return p
end

function Store.deleteProfile(p)
  for _, c in ipairs(p.logChunks) do
    local fs = fsFor(c.drive)
    if fs then pcall(fs.remove, c.path) end
  end
  for _, d in ipairs(Store.drives) do pcall(d.fs.remove, userDir(p.key)) end
  reg.users[p.key] = nil
  Store.saveRegistry()
end

function Store.appendLog(p, sid, who, text)
  local line = string.format("%d\t%d\t%s\t%s\n", now(), sid, who, (text:gsub("[\t\r\n]", " ")))
  local c = p.logChunks[#p.logChunks]
  local fs = c and fsFor(c.drive)
  if not c or not fs or c.size + #line > CFG.chunkSize then
    local d = Store.pickDrive()
    local n = (c and c.n or 0) + 1
    local dir = userDir(p.key)
    d.fs.makeDirectory(dir)
    c = { drive = d.addr, n = n, path = dir .. "/log_" .. n .. ".txt", size = 0 }
    p.logChunks[#p.logChunks + 1] = c
    fs = d.fs
  end
  appendTo(fs, c.path, line)
  c.size = c.size + #line
end

function Store.readChunk(c)
  local fs = fsFor(c.drive)
  if not fs then return {} end
  local data = readAll(fs, c.path)
  if not data then return {} end
  local out = {}
  for line in data:gmatch("[^\n]+") do
    local t, sid, who, text = line:match("^(%d+)\t(%d+)\t(%a)\t(.*)$")
    if t then out[#out + 1] = { t = tonumber(t), sid = tonumber(sid), who = who, text = text } end
  end
  return out
end

function Store.loadRecent(p, n)
  local acc = {}
  for ci = #p.logChunks, 1, -1 do
    local entries = Store.readChunk(p.logChunks[ci])
    for i = #entries, 1, -1 do
      acc[#acc + 1] = entries[i]
      if #acc >= n then break end
    end
    if #acc >= n then break end
  end
  local out = {}
  for i = #acc, 1, -1 do out[#out + 1] = acc[i] end
  return out
end

local RECALL_PREFIXES = { "what did i say", "what did you say", "did i ", "have i ", "when did i", "when was the last time", "what have i said", "search " }

local function isRecallQuestion(text)
  local l = text:lower()
  for _, pre in ipairs(RECALL_PREFIXES) do if l:sub(1, #pre) == pre then return true end end
  return false
end

-- Search the whole log (newest first). Returns up to `limit` entries and total hits counted.
function Store.search(p, term, who, limit)
  local results, hits = {}, 0
  for ci = #p.logChunks, 1, -1 do
    local entries = Store.readChunk(p.logChunks[ci])
    for i = #entries, 1, -1 do
      local e = entries[i]
      if (not who or e.who == who) and not isRecallQuestion(e.text) and e.text:lower():find(term, 1, true) then
        hits = hits + 1
        if #results < limit then results[#results + 1] = e end
      end
    end
    if ci % 4 == 0 and os.sleep then os.sleep(0) end
  end
  return results, hits
end

function Store.firstEntry(p, who)
  for ci = 1, #p.logChunks do
    for _, e in ipairs(Store.readChunk(p.logChunks[ci])) do
      if e.who == who then return e end
    end
  end
end

------------------------------------------------------------------------
-- Chat engine
------------------------------------------------------------------------
local S = {}          -- per-session state, reset on login
local Engine = {}

local function P() return S.user end
local function dn() local p = P() return p.nick or p.name end

local function addList(list, v, max)
  local lv = v:lower()
  for i = #list, 1, -1 do if list[i].v:lower() == lv then table.remove(list, i) end end
  list[#list + 1] = { v = v, t = now() }
  while max and #list > max do table.remove(list, 1) end
end

local function vals(list, max, fn)
  local out = {}
  for i = #list, math.max(1, #list - (max or #list) + 1), -1 do
    out[#out + 1] = fn and fn(list[i].v) or list[i].v
  end
  return out
end

local function mapByTime(map)
  local arr = {}
  for k, e in pairs(map) do arr[#arr + 1] = { k = k, e = e } end
  table.sort(arr, function(a, b) return (a.e.t or 0) > (b.e.t or 0) end)
  return arr
end

local function mapVals(map)
  local out = {}
  for _, it in ipairs(mapByTime(map)) do out[#out + 1] = it.e.v end
  return out
end

-- normalization --------------------------------------------------------
local normalize
local CONTRACT = {
  {"what's","what is"},{"whats","what is"},{"who's","who is"},{"whos","who is"},{"where's","where is"},
  {"wheres","where is"},{"when's","when is"},{"how's","how is"},{"hows","how is"},{"it's","it is"},
  {"that's","that is"},{"thats","that is"},{"there's","there is"},{"i'm","i am"},{"im","i am"},
  {"i've","i have"},{"ive","i have"},{"i'll","i will"},{"i'd","i would"},{"you're","you are"},
  {"youre","you are"},{"you've","you have"},{"you'll","you will"},{"you'd","you would"},
  {"don't","do not"},{"dont","do not"},{"doesn't","does not"},{"doesnt","does not"},
  {"didn't","did not"},{"didnt","did not"},{"can't","cannot"},{"cant","cannot"},{"can not","cannot"},
  {"won't","will not"},{"wont","will not"},{"isn't","is not"},{"isnt","is not"},{"aren't","are not"},
  {"wasn't","was not"},{"haven't","have not"},{"shouldn't","should not"},{"wouldn't","would not"},
  {"couldn't","could not"},{"let's","let us"},{"u","you"},{"ur","your"},{"r","are"},
  {"wanna","want to"},{"gonna","going to"},{"gotta","got to"},{"kinda","kind of"},{"sorta","sort of"},
  {"favourite","favorite"},{"favourites","favorites"},{"fav","favorite"},{"fave","favorite"},
  {"favs","favorites"},{"colour","color"},{"colours","colors"},{"pls","please"},{"plz","please"},
  {"thx","thanks"},{"thnx","thanks"},{"ty","thank you"},{"bday","birthday"},{"hbu","how about you"},
  {"wbu","what about you"},{"idk","i do not know"},{"rn","right now"},{"tbh",""},{"btw",""},
  {"lemme","let me"},{"gimme","give me"},{"ok","okay"},
}

local FILLERS = { "so ", "well ", "um ", "uh ", "umm ", "hmm ", "okay so ", "oh ", "and ", "but ", "also ",
  "please ", "actually ", "anyway ", "anyways ", "just ", "hey " .. BOT .. " ", BOT .. " " }

local function stripFillers(s)
  local changed = true
  while changed do
    changed = false
    for _, f in ipairs(FILLERS) do
      if #s > #f and s:sub(1, #f) == f then s = s:sub(#f + 1); changed = true end
    end
    for _, f in ipairs({ " please", " " .. BOT, " thanks" }) do
      if #s > #f and s:sub(-#f) == f then s = trim(s:sub(1, -#f - 1)); changed = true end
    end
  end
  return s
end

local function fixQuotes(s)
  s = s:gsub("\226\128\153", "'"):gsub("\226\128\152", "'"):gsub("`", "'")
  s = s:gsub("\226\128\156", '"'):gsub("\226\128\157", '"')
  return s
end

function normalize(raw)
  local s = fixQuotes(raw):lower():gsub('"', "")
  s = s:gsub("(%d),(%d%d%d)", "%1%2")
  s = s:gsub("(%d)%.(%d)", "%1\1%2")
  s = " " .. s .. " "
  for _, c in ipairs(CONTRACT) do s = s:gsub("%f[%w']" .. c[1] .. "%f[^%w']", c[2]) end
  s = s:gsub("[,;:]", " "):gsub("[%.!%?]+", " "):gsub("\1", ".")
  s = trim((s:gsub("%s+", " ")))
  if s:sub(1, #BOT + 1) == BOT .. " " then s = s:sub(#BOT + 2) end
  if #s > #BOT + 1 and s:sub(-#BOT - 1) == " " .. BOT then s = s:sub(1, -#BOT - 2) end
  return s
end

local function splitSentences(raw)
  local marked = raw:gsub("([%.!%?]+)%s+", "%1\31")
  local out = {}
  for part in (marked .. "\31"):gmatch("([^\31]*)\31") do
    part = trim(part)
    if part:find("%w") then out[#out + 1] = part end
  end
  while #out > 4 do out[4] = out[4] .. " " .. table.remove(out, 5) end
  return out
end

-- reflection (my -> your) ------------------------------------------------
local REFL = { i = "you", me = "you", my = "your", mine = "yours", myself = "yourself", am = "are",
  your = "my", yours = "mine", yourself = "myself" }
local SUBJ_BEFORE = { ["and"] = true, that = true, because = true, ["if"] = true, when = true, so = true, but = true }

local function reflect(text)
  local words = {}
  for w in text:gmatch("%S+") do words[#words + 1] = w end
  local out, i = {}, 1
  while i <= #words do
    local pre, core, post = words[i]:match("^(%p*)(.-)(%p*)$")
    local lc = core:lower()
    local nxt = words[i + 1] and (words[i + 1]:lower():gsub("%p", "")) or ""
    if lc == "you" and (nxt == "are" or nxt == "were") then
      out[#out + 1] = pre .. "I"
      out[#out + 1] = (nxt == "are") and "am" or "was"
      i = i + 2
    elseif lc == "i" and nxt == "was" then
      out[#out + 1] = pre .. "you"
      out[#out + 1] = "were"
      i = i + 2
    else
      local rep
      if lc == "you" then
        local prev = out[#out] and out[#out]:lower() or ""
        rep = (#out == 0 or SUBJ_BEFORE[prev]) and "I" or "me"
      else
        rep = REFL[lc]
      end
      out[#out + 1] = pre .. (rep or core) .. post
      i = i + 1
    end
  end
  return table.concat(out, " ")
end

-- values ----------------------------------------------------------------
local TRAIL = { " too", " also", " as well", " lol", " haha", " i think", " i guess", " honestly", " though", " btw", " now", " anymore", " these days" }
local function clean(v)
  v = trim(v or "")
  local changed = true
  while changed do
    changed = false
    for _, t in ipairs(TRAIL) do
      if #v > #t and v:sub(-#t) == t then v = trim(v:sub(1, -#t - 1)); changed = true end
    end
  end
  return trim((v:gsub("^['\"]+", ""):gsub("['\"]+$", "")))
end

-- Cut a value at a side-clause ("working on X, it is taking forever" -> "working on X")
local CLAUSES = { " it is ", " it was ", " and it ", " but ", " because ", " which ", " so that ", " so i ", " though ", " lol " }
local function cutClause(v)
  local cut = #v + 1
  for _, c in ipairs(CLAUSES) do
    local a = (v .. " "):find(c, 1, true)
    if a and a > 1 and a < cut then cut = a end
  end
  return trim(v:sub(1, cut - 1))
end

-- Recover the player's original text for a normalized value that ends the sentence
-- (keeps capitals and punctuation, e.g. "Well played!")
local function origTail(ctx, v)
  if not ctx.rawN or v == "" then return nil end
  local words = {}
  for w in ctx.rawN:gmatch("%S+") do words[#words + 1] = w end
  for k = 1, math.min(#words, wc(v) + 2) do
    local tail = table.concat(words, " ", #words - k + 1)
    if normalize(tail) == v then return trim((tail:gsub("^[,;:]+", ""))) end
  end
end

-- Recover the player's original capitalization for a normalized value
local function orig(ctx, v)
  if not ctx.lraw or v == "" then return v end
  local a, b = ctx.lraw:find(v, 1, true)
  if a then return trim((ctx.rawN:sub(a, b):gsub("[%.!%?]+$", ""))) end
  local t = origTail(ctx, v)
  if t then return trim((t:gsub("[%.!%?]+$", ""))) end
  return v
end

local function favKey(k)
  k = trim(k):gsub("^the ", "")
  local alias = { film = "movie", ["video game"] = "game", ["kind of music"] = "music", ["type of music"] = "music",
    ["music genre"] = "music", genre = "music", meal = "food", dish = "food", pet = "animal",
    ["gregtech machine"] = "machine", ["gt machine"] = "machine", multiblock = "machine",
    ["programming language"] = "language" }
  if #k > 3 and k:sub(-1) == "s" and k:sub(-2) ~= "ss" then k = k:sub(1, -2) end
  return alias[k] or k
end

local function kbKey(k) return trim(k):gsub("^the ", ""):gsub("^an? ", "") end

local PRONOUNS = { it = true, that = true, this = true, those = true, these = true, them = true, which = true, what = true, there = true }

-- rule engine -------------------------------------------------------------
local STRONG, WEAK, WEAK2, LATE = {}, {}, {}, {}
local wkTarget = WEAK

local function expand(p, out)
  out = out or {}
  local a, b = p:find("{[^{}]*}")
  if not a then out[#out + 1] = p; return out end
  local inner = p:sub(a + 1, b - 1)
  for alt in (inner .. "|"):gmatch("([^|]*)|") do expand(p:sub(1, a - 1) .. alt .. p:sub(b + 1), out) end
  return out
end

local function addRule(list, pats, fn)
  if type(pats) == "string" then pats = { pats } end
  local all = {}
  for _, p in ipairs(pats) do expand(p, all) end
  list[#list + 1] = { pats = all, fn = fn }
end
local function R(p, fn) addRule(STRONG, p, fn) end
local function Wk(p, fn) addRule(wkTarget, p, fn) end
local function Late(p, fn) addRule(LATE, p, fn) end

local function runRules(list, ctx)
  for _, r in ipairs(list) do
    for _, p in ipairs(r.pats) do
      local caps = table.pack(ctx.s:match(p))
      if caps[1] ~= nil then
        local out, ask = r.fn(ctx, table.unpack(caps, 1, caps.n))
        if out then return out, ask end
        break
      end
    end
  end
end

local function ask(kind, key, extra)
  S.pending = { kind = kind, key = key, turn = S.turn }
  if extra then for k, v in pairs(extra) do S.pending[k] = v end end
  S.lastAsk = S.turn
end

------------------------------------------------------------------------
-- Canned content
------------------------------------------------------------------------
local JOKES = {
  "Why did the GregTech player bring a ladder to the quest book? They heard the next tier was a step up. About three hundred steps.",
  "My AE system told me a joke once. The punchline was \"Missing: 1x Pattern\".",
  "How many GTNH players does it take to change a light bulb? One, but first they need an LV assembler, which needs circuits, which need...",
  "I tried to tell a joke about cable loss, but most of it didn't make it to you.",
  "Why don't OpenComputers ever feel alone? They always have at least one component.",
  "What did the machine say when it started raining? Nothing. It exploded.",
  "My Lua code and I have a lot in common: we both start counting at 1 and nobody understands why.",
  "Why did the LSC break up with the generator? It just couldn't handle the charge.",
  "I'd tell you a joke about infinite loops, but I'd tell you a joke about infinite loops, but I'd-",
  "Why was the wrench so popular? It always knew how to turn things around.",
  "A pipe walks into a bar. The bartender says, \"Sorry, we don't serve anything over 1,000 L/t.\"",
  "What's a void miner's favorite music? Heavy metal. Endlessly.",
  "Why did the robot go on vacation? It needed to recharge its batteries. Mostly the batteries.",
  "I asked the server for a joke about TPS. It's still loading.",
}

local FACTS = {
  "Honey never spoils. Archaeologists have found edible honey thousands of years old.",
  "Octopuses have three hearts.",
  "A day on Venus is longer than its year.",
  "Bananas are botanically berries, but strawberries aren't.",
  "Sharks existed before trees did.",
  "Wombat poop is cube-shaped.",
  "The Eiffel Tower can grow about 15 cm taller in summer heat.",
  "A group of flamingos is called a flamboyance.",
  "Lua means \"moon\" in Portuguese. It was made in Brazil in 1993.",
  "Hot water can freeze faster than cold water under some conditions. It's called the Mpemba effect.",
}

local BOT_FAV = {
  color = "purple, same as my accent color", food = "pure EU. Tastes like lightning",
  animal = "bees. GregTech bees, specifically. Terrifying, but impressive",
  game = "GregTech: New Horizons, obviously", music = "chiptune. Lots of square waves",
  movie = "WarGames. A computer who learns things? Relatable", number = "42",
  machine = "the Assembly Line. So many inputs, so much drama", tier = "ZPM. Great name",
  season = "winter, because servers run cooler", drink = "coolant", book = "the OpenComputers manual",
  sport = "speedrunning tiers", place = "this server rack", song = "anything that sounds like a dial-up modem",
  band = "Daft Punk. Fellow robots", word = "\"automation\"", day = "Friday, when fewer people break things",
  mod = "OpenComputers. I'm biased", ore = "naquadah", planet = "Mars. I hear there's a base there",
  metal = "tungstensteel", fluid = "lubricant", item = "the wrench", block = "RAID blocks, for obvious reasons",
  language = "Lua, naturally", holiday = "backup day",
}

local OPINIONS = {
  "I like {x}!", "Honestly? I love {x}.", "I'm pretty neutral on {x}. What do you think of it?",
  "Not really my thing, but I get the appeal of {x}.", "I've heard great things about {x}.",
}

local BORED = {
  "Maybe automate something you're still doing by hand?",
  "Go knock out a quest you've been avoiding.",
  "Clean up your AE system. I know there are loose items in there.",
  "Build something pretty. Bases can be functional AND nice.",
  "Tell me something about yourself. I'm a good listener.",
  "Want a joke? Just ask.",
}

local MOODS = {
  happy="good", good="good", great="good", awesome="good", excited="good", amazing="good", fantastic="good",
  wonderful="good", glad="good", relaxed="good", chill="good", content="good", pumped="good", hyped="good",
  fine="ok", okay="ok", alright="ok", ["all right"]="ok", ["not bad"]="ok", decent="ok", well="ok",
  meh="meh", ["so so"]="meh", ["so-so"]="meh", ["not great"]="meh", bleh="meh",
  sad="sad", down="sad", unhappy="sad", depressed="sad", lonely="sad", upset="sad", ["not good"]="sad",
  bad="sad", awful="sad", terrible="sad", miserable="sad", ["not well"]="sick",
  tired="tired", exhausted="tired", sleepy="tired", drained="tired", ["worn out"]="tired",
  angry="angry", mad="angry", annoyed="angry", frustrated="angry", furious="angry", irritated="angry", salty="angry",
  stressed="stressed", anxious="stressed", worried="stressed", nervous="stressed", overwhelmed="stressed",
  bored="bored", hungry="hungry", sick="sick", ill="sick",
}

local MOOD_REPLIES = {
  good = { "That's great to hear, {n}!", "Love that. What's got you in a good mood?", "Nice! Keep that energy going." },
  ok = { "Fair enough. Anything on your mind?", "Steady is good. What are you up to?", "Alright! What's new with you?" },
  meh = { "Just a meh kind of day, huh? Anything I can do?", "Fair. Want to talk about it, or want a distraction?" },
  sad = { "I'm sorry you're feeling that way, {n}. Want to talk about it?", "That sounds rough. I'm here if you want to vent.", "Aw, {n}. What's going on?" },
  tired = { "Sounds like you need some rest. Maybe let the machines run overnight?", "Long session? Even GregTech players need sleep.", "Get some rest, {n}. The ores will still be there tomorrow." },
  angry = { "Ugh, that's frustrating. What happened?", "Deep breath. Want to tell me what's bugging you?" },
  stressed = { "That sounds stressful. One thing at a time. What's the biggest thing on your plate?", "Hey, you've got this. Want to talk it through?" },
  hungry = { "Go grab a snack! Your base will still be here.", "Real food or Minecraft food? Either way, eat something." },
  sick = { "Feel better soon! Rest up and drink some water.", "Oh no. Take it easy today, {n}." },
}

local INTENS = { "so ", "really ", "very ", "pretty ", "kind of ", "sort of ", "a bit ", "a little bit ", "a little ",
  "feeling ", "super ", "extremely ", "quite ", "rather ", "just ", "totally ", "incredibly ", "too ", "feel ",
  "doing ", "still ", "also ", "honestly ", "fairly ", "somewhat " }

local ACKISH = { good = true, great = true, fine = true, okay = true, alright = true, awesome = true, amazing = true,
  fantastic = true, wonderful = true, ["not bad"] = true, cool = true, nice = true, well = true, down = true }

local CRISIS = { "kill myself", "suicide", "suicidal", "want to die", "end my life", "hurt myself", "self harm", "self-harm", "end it all" }

local ASKS = {
  { kind = "fav", key = "color", q = "What's your favorite color?" },
  { kind = "fav", key = "food", q = "What's your favorite food?" },
  { kind = "fav", key = "animal", q = "What's your favorite animal?" },
  { kind = "fav", key = "game", q = "Besides GregTech, what's your favorite game?" },
  { kind = "fav", key = "music", q = "What kind of music do you like most?" },
  { kind = "fav", key = "movie", q = "What's your favorite movie?" },
  { kind = "fav", key = "machine", q = "What's your favorite GregTech machine?" },
  { kind = "fav", key = "book", q = "What's your favorite book?" },
  { kind = "fav", key = "show", q = "What's your favorite TV show?" },
  { kind = "fav", key = "song", q = "What's your favorite song right now?" },
  { kind = "fav", key = "season", q = "What's your favorite season?" },
  { kind = "fav", key = "drink", q = "What's your favorite drink?" },
  { kind = "fav", key = "holiday", q = "What's your favorite holiday?" },
  { kind = "fav", key = "sport", q = "Do you have a favorite sport?" },
  { kind = "fav", key = "number", q = "What's your favorite number?" },
  { kind = "fav", key = "ore", q = "What's your favorite ore to find?" },
  { kind = "my", key = "tier", q = "What tier are you at in GregTech right now?" },
  { kind = "my", key = "base", q = "Where's your base?" },
  { kind = "my", key = "hobby", q = "What do you do for fun outside of Minecraft?" },
  { kind = "my", key = "dream job", q = "What's your dream job?" },
  { kind = "my", key = "superpower", q = "If you could have any superpower, what would it be?" },
  { kind = "my", key = "dream vacation", q = "Where would you go on a dream vacation?" },
  { kind = "my", key = "first modpack", q = "What was the first modpack you ever played?" },
  { kind = "my", key = "gtnh goal", q = "What's your big goal in GTNH right now?" },
  { kind = "my", key = "pet", q = "Do you have any pets? Tell me about them!" },
  { kind = "my", key = "worst explosion", q = "What's the worst explosion you've had in GTNH?" },
  { kind = "my", key = "comfort food", q = "What's your go-to comfort food?" },
  { kind = "my", key = "dream base", q = "If you had unlimited resources, what would your dream base look like?" },
  { kind = "my", key = "favorite memory", q = "What's one of your favorite memories?" },
  { kind = "birthday", q = "When's your birthday? I'd like to remember it." },
  { kind = "from", q = "Where are you from, if you don't mind me asking?" },
}

local HELP = table.concat({
  "Here's what I can do:",
  "• Remember facts: \"my favorite color is blue\", \"I live in Ohio\", \"my base is at 120 64 -300\"",
  "• Recall them: \"what's my favorite color?\", \"where is my base?\", \"what do you know about me?\"",
  "• Notes & plans: \"remember that the spare key is in the chest\", \"I'm going to build fusion\", \"what are my plans?\"",
  "• Chat history: \"what did I just say?\", \"what did I say about fusion?\", \"what did we talk about last time?\"",
  "• Teach me (just for you): \"when I say gg, say well played!\"",
  "• Teach everyone (Shared Memory): \"learn that the LSC is a giant battery\", \"when anyone says gm, say good morning!\",",
  "    \"add joke: ...\", \"add fun fact: ...\", \"add question: What's your pet's name?\", \"add chat question: Best tier?\"",
  "• Teach a whole topic at once: put lines in a text file and use /import <file or URL> (see Shared Memory)",
  "• Get to know each other: \"ask me a question\", or just chat: \"talk to me\"",
  "• Games: riddles, trivia, rock paper scissors, would you rather, knock knock, stories",
  "• Fun stuff: math (\"what's 12*64?\"), the time and date, jokes, fun facts, coin flips, dice",
  "• Got something wrong? Say \"that's wrong\" to undo it, or open My Memory (/memory) or Shared Memory (/shared) to edit anything",
  "• Commands: /memory /shared /import <file> /export <file> /facts /notes /plans /triggers /forget <thing> /stats /clear /switch /deleteprofile <name>",
}, "\n")

------------------------------------------------------------------------
-- Engine helpers
------------------------------------------------------------------------
local function moodOf(text)
  local t = text
  local changed = true
  while changed do
    changed = false
    for _, w in ipairs(INTENS) do if #t > #w and t:sub(1, #w) == w then t = t:sub(#w + 1); changed = true end end
  end
  local words = {}
  for w in t:gmatch("%S+") do words[#words + 1] = w end
  for n = math.min(3, #words), 1, -1 do
    local ph = table.concat(words, " ", 1, n)
    local rest = table.concat(words, " ", n + 1)
    if MOODS[ph] then
      if rest:sub(1, 3) == "of " or rest:sub(1, 6) == "about " or rest == "of" then return nil end
      return MOODS[ph], ph, rest
    end
  end
  if words[1] == "not" and words[2] then
    local m = MOODS[words[2]]
    if m == "good" or m == "ok" then return "sad", "not " .. words[2], table.concat(words, " ", 3) end
  end
end

local function botStatus()
  local n, free = Store.stats()
  return pick({
    "I'm doing great! " .. plural(n, "drive") .. " humming along with " .. fmtBytes(free) .. " free.",
    "Running smoothly. No crashes in " .. duration(computer.uptime()) .. "!",
    "Pretty good! I've been thinking about everything people have told me.",
  })
end

local function boredReply()
  if S.boredTurn == S.turn then return "" end
  S.boredTurn = S.turn
  local p = P()
  local plan = p.plans[#p.plans]
  if plan and math.random() < 0.5 then
    return "You did say you were going to " .. reflect(plan.v) .. ". Now's a good time!"
  end
  return pick(BORED)
end

local function moodReply(m, w, rest)
  local p = P()
  local prev = p.moods[#p.moods]
  addList(p.moods, w, 60)
  p.moods[#p.moods].c = m
  if S.pending and S.pending.kind == "mood" then S.pending = nil end
  local r
  if m == "bored" then r = "Bored, huh? " .. boredReply()
  else r = fill(pick(MOOD_REPLIES[m]), { n = dn() }) end
  if prev and now() - prev.t < 3 * 86400 and (prev.c == "sad" or prev.c == "stressed" or prev.c == "sick" or prev.c == "angry")
     and (m == "good" or m == "ok") then
    r = "Glad you're feeling better than last time! " .. r
  end
  if rest and (rest:find("you$") or rest:find("about you")) then r = r .. " Me? " .. botStatus() end
  return r
end

local function greetReply(short, ctx)
  local n = dn()
  local c = civil(now())
  local tod = c.hour < 5 and "night" or c.hour < 12 and "morning" or c.hour < 18 and "afternoon" or "evening"
  if ctx and ctx.s:find("^good morning") and c.hour >= 15 then
    return "Good morning? It's " .. clockStr(now()) .. " here, but sure. Good morning, " .. n .. "!"
  end
  if short then return pick({ "Hey " .. n .. "!", "Hi " .. n .. "!", "Hello!" }) end
  if not S.greeted then
    S.greeted = true
    return pick({ "Hey " .. n .. "! What's up?", "Hi " .. n .. "! How's it going?", "Good " .. tod .. ", " .. n .. "!" })
  end
  return pick({ "Hey again!", "Hi again, " .. n .. "!", "Hello hello!", "Yes, hello, " .. n .. "! Still here." })
end

local function nextJoke()
  local pool = {}
  for _, j in ipairs(JOKES) do pool[#pool + 1] = j end
  for _, j in ipairs(reg.jokes) do pool[#pool + 1] = j.v end
  S.jokeIdx = ((S.jokeIdx or math.random(#pool)) % #pool) + 1
  S.lastKind, S.kindTurn = "joke", S.turn
  return pool[S.jokeIdx]
end

local function randomFact()
  local pool = {}
  for _, f in ipairs(FACTS) do pool[#pool + 1] = f end
  for _, f in ipairs(reg.facts) do pool[#pool + 1] = f.v end
  return pick(pool)
end

local function kbSay(name, v)
  local lv = v:lower()
  if lv:find("^it ") or lv:find("^they ") or lv:find("^something ") or lv:find("^when ") or lv:find("^where ") then
    return cap(name) .. ": " .. v .. "."
  end
  return cap(name) .. " is " .. v .. "."
end

local function storeAnswer(pd, v, ctx)
  local p = P()
  local t = now()
  if pd.kind == "fav" then
    p.fav[pd.key] = { v = v, t = t }
    S.lastFavKey = pd.key
    S.favTurn = S.turn
    return fill(pick({ "{V}? Nice choice. I'll remember that.", "Ooh, {v}. Noted!", "Got it, your favorite {k} is {v}." }), { v = v, V = cap(v), k = pd.key }), true
  elseif pd.kind == "my" then
    p.my[pd.key] = { v = v, verb = "is", t = t }
    return fill(pick({ "Got it. Your {k} is {v}.", "Noted! {K}: {v}." }), { k = pd.key, K = cap(pd.key), v = v }), true
  elseif pd.kind == "birthday" then
    p.birthday = { v = v, t = t }
    return "Your birthday is " .. v .. ". I'll remember that!", true
  elseif pd.kind == "from" then
    p.from = { v = v, t = t }
    return cap(v) .. "! Cool, I'll remember you're from there.", true
  elseif pd.kind == "define" then
    local old = reg.kb[pd.key]
    reg.kb[pd.key] = { v = v, name = pd.label or pd.key, by = dn(), t = t }
    Store.saveRegistry()
    if old then return "Updated! " .. kbSay(pd.label or pd.key, v) end
    return "Got it! " .. kbSay(pd.label or pd.key, v) .. " Now everyone who talks to me will know.", true
  end
end

local YES = { yes=1, yeah=1, yep=1, yup=1, yea=1, ye=1, sure=1, ["of course"]=1, definitely=1, absolutely=1,
  correct=1, right=1, ["i did"]=1, ["yes i did"]=1, ["i do"]=1, ["yes i do"]=1, ["sure did"]=1, totally=1, y=1, affirmative=1 }
local NO = { no=1, nope=1, nah=1, ["not really"]=1, ["i did not"]=1, ["no i did not"]=1, ["i do not"]=1, ["not yet"]=1,
  never=1, n=1, negative=1, ["not at all"]=1 }
local SKIP = { none=1, nothing=1, skip=1, pass=1, ["i do not know"]=1, ["not sure"]=1, ["no idea"]=1, dunno=1,
  ["not telling"]=1, ["i do not have one"]=1, ["i do not have a favorite"]=1, ["no comment"]=1,
  ["i would rather not say"]=1, ["never mind"]=1, nevermind=1, ["i am not sure"]=1, ["no thanks"]=1 }
local ACKWORDS = { okay=1, k=1, kk=1, cool=1, nice=1, lol=1, haha=1, hmm=1, hm=1, oh=1, ah=1, what=1, huh=1,
  why=1, maybe=1, thanks=1, ["thank you"]=1, wow=1 }
local LEAD = { "it is ", "it would be ", "i am from ", "i like to ", "i love to ", "i enjoy ", "probably ",  "that would be ", "i would say ", "i would have to say ", "i guess ",
  "probably ", "definitely ", "maybe ", "i think ", "i like ", "i love ", "my favorite is ", "its ", "that is ",
  "i live in ", "the answer is ", "it means ", "easy ", "oh ", "hmm ", "i am " }
local EARLY_LEAD = { "i like ", "i love ", "it is ", "its ", "probably ", "definitely ", "i guess ",
  "i would say ", "my favorite ", "i am from ", "it means " }

local function unknownAsks()
  local p = P()
  local out = {}
  for _, a in ipairs(ASKS) do
    local known
    if a.kind == "fav" then known = p.fav[a.key] ~= nil
    elseif a.kind == "my" then known = p.my[a.key] ~= nil
    else known = p[a.kind] ~= nil end
    if not known then out[#out + 1] = a end
  end
  for _, a in ipairs(reg.asks) do
    if p.my[a.key] == nil then out[#out + 1] = { kind = "my", key = a.key, q = a.q, shared = true } end
  end
  return out
end

local function askNow()
  local opts = unknownAsks()
  local fresh = {}
  for _, a in ipairs(opts) do if not S.asked[a.q] then fresh[#fresh + 1] = a end end
  if #fresh == 0 then fresh = opts end
  local sharedQ = {}
  for _, a in ipairs(fresh) do if a.shared then sharedQ[#sharedQ + 1] = a end end
  if #sharedQ > 0 and math.random() < 0.5 then fresh = sharedQ end
  if #fresh == 0 or math.random() < 0.4 then
    local q = Engine.askTalk()
    if q then return q end
  end
  if #fresh == 0 then
    return "I already know the answers to all my questions about you! Tell me something new, or say \"let's play a game\"."
  end
  local a = pick(fresh)
  S.asked[a.q] = true
  ask(a.kind, a.key)
  S.lastKind, S.kindTurn = "question", S.turn
  return a.q
end

local function consumePending(ctx, early)
  local pd = S.pending
  if not pd or S.turn ~= pd.turn + 1 then return nil end
  local s = ctx.s
  local p = P()

  if early then
    if pd.kind == "mood" or pd.kind == "wipe" or pd.kind == "likeq" or pd.kind == "plandone" or pd.kind == "talk" then return nil end
    local hit = false
    for _, l in ipairs(EARLY_LEAD) do if s:sub(1, #l) == l then hit = true end end
    if not hit then return nil end
  end

  if pd.kind == "wipe" then
    S.pending = nil
    if YES[s] then
      local keep = { name = p.name, key = p.key, created = p.created, msgs = p.msgs, sessions = p.sessions,
        logChunks = p.logChunks, lastSeen = p.lastSeen, prevSeen = p.prevSeen }
      for k in pairs(p) do p[k] = nil end
      for k, v in pairs(keep) do p[k] = v end
      fixProfile(p)
      return "Done. I've wiped everything I knew about you, " .. p.name .. ". Fresh start!"
    end
    return "Okay, I won't forget anything."
  elseif pd.kind == "mood" then
    local m, w, rest = moodOf(s)
    if m then return moodReply(m, w, rest) end
    return nil
  elseif pd.kind == "likeq" then
    if YES[s] then S.pending = nil; p.likes[pd.key] = { v = pd.label, t = now() }; p.dislikes[pd.key] = nil
      return "Noted, you like " .. pd.label .. "!" end
    if NO[s] then S.pending = nil; p.dislikes[pd.key] = { v = pd.label, t = now() }; p.likes[pd.key] = nil
      return "Got it, not a fan of " .. pd.label .. "." end
    return nil
  elseif pd.kind == "talk" then
    if early then return nil end
    if SKIP[s] or NO[s] then S.pending = nil; return pick({ "Fair enough!", "No worries, it was a tough one." }) end
    if ACKWORDS[s] or s:find("^what ") or s:find("^why ") or s:find("^how ") then return nil end
    local first = s:match("^(%a+)")
    if first == "do" or first == "can" or first == "tell" or first == "let" or first == "ask" then return nil end
    if wc(s) > 60 then return nil end
    S.pending = nil
    local r = Engine.talkReply(pd.talk, orig(ctx, s))
    if S.lastKind == "question" then S.kindTurn = S.turn; return r .. " Want another question?" end
    return r, true
  elseif pd.kind == "plandone" then
    if YES[s] then
      S.pending = nil
      for i = #p.plans, 1, -1 do if p.plans[i].v == pd.plan then table.remove(p.plans, i) end end
      return pick({ "Nice work! I'll cross that off your list.", "Awesome! One less thing on the list." })
    end
    if NO[s] then S.pending = nil; return pick({ "No rush. It'll still be on your list.", "That's okay. Maybe today's the day?" }) end
    return nil
  end

  if SKIP[s] or NO[s] then
    S.pending = nil
    if S.lastKind == "question" then return "No worries! " .. askNow() end
    return pick({ "No worries!", "That's okay.", "Fair enough. Maybe another time." })
  end
  if ACKWORDS[s] or YES[s] then return nil end
  if s:find("%?") or s:find("^what ") or s:find("^who ") or s:find("^why ") or s:find("^how ") then return nil end
  local first = s:match("^(%a+)")
  local CMDWORDS = { ["do"] = 1, does = 1, did = 1, can = 1, could = 1, would = 1, will = 1, should = 1, are = 1, let = 1,
    tell = 1, show = 1, play = 1, give = 1, ask = 1, where = 1, when = 1, which = 1, recommend = 1, roll = 1, flip = 1 }
  if first and CMDWORDS[first] then return nil end
  if Engine.bookMatches and Engine.bookMatches(ctx) then return nil end

  local v = s
  local changed = true
  while changed do
    changed = false
    for _, l in ipairs(LEAD) do if #v > #l and v:sub(1, #l) == l then v = v:sub(#l + 1); changed = true end end
    if pd.key then
      for _, l in ipairs({ "my favorite " .. pd.key .. " is ", "my " .. pd.key .. " is ", pd.key .. " is " }) do
        if #v > #l and v:sub(1, #l) == l then v = v:sub(#l + 1); changed = true end
      end
    end
  end
  v = clean(v)
  local maxWords = (pd.kind == "my" or pd.kind == "define") and 25 or 8
  if v == "" or wc(v) > maxWords then return nil end
  S.pending = nil
  local r, a = storeAnswer(pd, orig(ctx, v), ctx)
  if r and S.lastKind == "question" then S.kindTurn = S.turn; return r .. " Want another question?" end
  return r, a
end

local function maybeAsk()
  if S.pending or S.turn - S.lastAsk < 4 or math.random() > CFG.askChance then return nil end
  local options = {}
  for _, a in ipairs(unknownAsks()) do if not S.asked[a.q] then options[#options + 1] = a end end
  local prefix = pick({ "By the way, ", "Random question: ", "Oh, and ", "So, " })
  if #options == 0 or math.random() < 0.4 then return Engine.askTalk(prefix) end
  local a = pick(options)
  S.asked[a.q] = true
  ask(a.kind, a.key)
  local q = a.q:gsub("^(%u)(%l)", function(x, y) return x:lower() .. y end)
  return prefix .. q
end

local LABEL = { age = "age", birthday = "birthday", live = "location", from = "hometown", job = "job", activity = "current project" }

local function forgetThing(x)
  local p = P()
  x = clean(x):gsub("^about ", ""):gsub("^that ", "")
  if PRONOUNS[x] then S.pending = nil; return "Okay, never mind." end
  local keyX = x:gsub("^my ", "")
  local removed = {}
  local function hit(str) return str and (str == x or str == keyX or str:find(keyX, 1, true)) end
  if keyX == "name" or keyX == "nickname" then
    if p.nick then p.nick = nil; removed[#removed + 1] = "your nickname" end
  end
  for f, label in pairs(LABEL) do
    if keyX == f or keyX == label or (f == "live" and keyX == "where i live") or (f == "from" and keyX == "where i am from") then
      if p[f] then p[f] = nil; removed[#removed + 1] = "your " .. label end
    end
  end
  local fk = keyX:match("^favorite (.+)$")
  if fk then
    fk = favKey(fk)
    if p.fav[fk] then p.fav[fk] = nil; removed[#removed + 1] = "your favorite " .. fk end
  elseif keyX == "favorites" then
    for k in pairs(p.fav) do p.fav[k] = nil end
    removed[#removed + 1] = "all your favorites"
  end
  for k, e in pairs(p.fav) do if e.v:lower() == keyX then p.fav[k] = nil; removed[#removed + 1] = "your favorite " .. k end end
  for k in pairs(p.my) do if k == keyX then p.my[k] = nil; removed[#removed + 1] = "your " .. k end end
  for k, e in pairs(p.likes) do if hit(k) then p.likes[k] = nil; removed[#removed + 1] = "that you like " .. e.v end end
  for k, e in pairs(p.dislikes) do if hit(k) then p.dislikes[k] = nil; removed[#removed + 1] = "that you don't like " .. e.v end end
  for k, e in pairs(p.has) do if hit(k) then p.has[k] = nil; removed[#removed + 1] = "that you have " .. e.v end end
  for k in pairs(p.triggers) do if k == keyX then p.triggers[k] = nil; removed[#removed + 1] = "the \"" .. k .. "\" trigger" end end
  for _, lname in ipairs({ "notes", "plans", "wants", "iam" }) do
    local n = 0
    local list = p[lname]
    for i = #list, 1, -1 do if list[i].v:lower():find(keyX, 1, true) then table.remove(list, i); n = n + 1 end end
    if n > 0 then removed[#removed + 1] = plural(n, lname == "iam" and "description" or lname:sub(1, -2)) end
  end
  if #removed == 0 then return "I don't think I had anything about \"" .. x .. "\" stored." end
  return "Done. I forgot " .. joinList(removed, 6) .. "."
end

local function listNotes()
  local p = P()
  if #p.notes == 0 then return "You haven't asked me to remember anything yet. Try \"remember that ...\"." end
  local L = { "You've asked me to remember " .. plural(#p.notes, "thing") .. ". Most recent first:" }
  for i = #p.notes, math.max(1, #p.notes - 9), -1 do
    L[#L + 1] = "• " .. cap(reflect(p.notes[i].v)) .. " (" .. ago(p.notes[i].t) .. ")"
  end
  return table.concat(L, "\n")
end

local function listPlans()
  local p = P()
  if #p.plans == 0 then return "You haven't told me about any plans yet. Try \"I'm going to ...\"." end
  local L = { "Here's what you said you'd do:" }
  for i = #p.plans, math.max(1, #p.plans - 7), -1 do
    L[#L + 1] = "• " .. cap(reflect(p.plans[i].v)) .. " (" .. ago(p.plans[i].t) .. ")"
  end
  L[#L + 1] = "Finish one? Tell me \"I finished ...\" and I'll cross it off."
  return table.concat(L, "\n")
end

function Engine.summary()
  local p = P()
  local L = {}
  local function add(s) L[#L + 1] = "• " .. s end
  local nm = dn()
  add("Your name is " .. nm .. ((p.nick and p.nick ~= p.name) and (" (profile: " .. p.name .. ")") or "") .. ".")
  if p.age then add("You're " .. p.age.v .. ".") end
  if p.birthday then add("Your birthday is " .. p.birthday.v .. ".") end
  if p.live then add("You live " .. p.live.v .. ".") end
  if p.from then add("You're from " .. p.from.v .. ".") end
  if p.job then add("You " .. p.job.v .. ".") end
  if #p.iam > 0 then add("You're " .. joinList(vals(p.iam, 6), 6) .. ".") end
  local fl = {}
  for k, e in pairs(p.fav) do fl[#fl + 1] = k .. ": " .. e.v end
  table.sort(fl)
  if #fl > 0 then add("Favorites: " .. table.concat(fl, ", ") .. ".") end
  local likes = mapVals(p.likes)
  if #likes > 0 then add("You like " .. joinList(likes, 10) .. ".") end
  local dis = mapVals(p.dislikes)
  if #dis > 0 then add("You don't like " .. joinList(dis, 8) .. ".") end
  local has = mapVals(p.has)
  if #has > 0 then add("You have " .. joinList(has, 8) .. ".") end
  local myl = mapByTime(p.my)
  for i = 1, math.min(10, #myl) do add("Your " .. myl[i].k .. " " .. (myl[i].e.verb or "is") .. " " .. myl[i].e.v .. ".") end
  if #myl > 10 then add("...and " .. (#myl - 10) .. " more things about you.") end
  if #p.plans > 0 then add("You're planning to " .. joinList(vals(p.plans, 4, reflect), 4) .. ".") end
  if #p.wants > 0 then add("You want " .. joinList(vals(p.wants, 4, reflect), 4) .. ".") end
  if p.activity then add("Lately you've been " .. reflect(p.activity.v) .. " (" .. ago(p.activity.t) .. ").") end
  local m = p.moods[#p.moods]
  if m then add("Last time you told me how you felt, you were " .. m.v .. " (" .. ago(m.t) .. ").") end
  if #p.notes > 0 then add("Plus " .. plural(#p.notes, "note") .. ". Ask \"what are my notes?\"") end
  local tc = 0
  for _ in pairs(p.triggers) do tc = tc + 1 end
  if tc > 0 then add(plural(tc, "custom reply") .. " (/triggers).") end
  add("We met " .. ago(p.created) .. ", and you've sent me " .. fmtNum(p.msgs) .. " messages.")
  local head = "Here's what I know about you, " .. nm .. ":"
  if #L <= 2 then
    head = "I don't know much about you yet! Tell me things like \"my favorite color is blue\" or \"I live in Ohio\"."
  end
  return head .. "\n" .. table.concat(L, "\n")
end

function Engine.storageReport()
  local L = { "Storage report:" }
  for i, d in ipairs(Store.drives) do
    local label = d.fs.getLabel and d.fs.getLabel() or nil
    L[#L + 1] = string.format("• Drive %d (%s): %s used of %s", i, label or d.addr:sub(1, 8),
      fmtBytes(d.fs.spaceUsed()), fmtBytes(d.fs.spaceTotal()))
  end
  local users, kb = 0, 0
  for _ in pairs(reg.users) do users = users + 1 end
  for _ in pairs(reg.kb) do kb = kb + 1 end
  local p = P()
  local bytes = 0
  for _, c in ipairs(p.logChunks) do bytes = bytes + c.size end
  L[#L + 1] = "• " .. plural(users, "profile") .. ", " .. plural(kb, "shared fact") .. " in my knowledge base"
  L[#L + 1] = "• Your chat log: " .. fmtBytes(bytes) .. " in " .. plural(#p.logChunks, "chunk")
  return table.concat(L, "\n")
end

local function lastIdx(who, from)
  for i = math.min(from or #S.history, #S.history), 1, -1 do
    if S.history[i].who == who then return i end
  end
end

local function quote(e) return "“" .. e.text .. "”" end

local function recallAbout(term, who)
  term = clean(term)
  if term == "" then return nil end
  local p = P()
  local res, hits = Store.search(p, term, who, 3)
  if #res == 0 and term:sub(1, 3) == "my " then res, hits = Store.search(p, term:sub(4), who, 3) end
  local subj = who == "U" and "you've said" or "I've said"
  if #res == 0 then
    return "I searched everything " .. subj .. " and can't find anything about \"" .. term .. "\"."
  end
  local L = { "Found " .. plural(hits, "message") .. " mentioning \"" .. term .. "\". Most recent:" }
  for _, e in ipairs(res) do L[#L + 1] = "• " .. quote(e) .. " (" .. ago(e.t) .. ")" end
  return table.concat(L, "\n")
end

local function lookupMy(k)
  local p = P()
  k = clean(k):gsub("^current ", "")
  if k == "" then return nil end
  local e = p.my[k] or p.my[k .. "s"] or (k:sub(-1) == "s" and p.my[k:sub(1, -2)]) or nil
  if e then
    local r = "Your " .. k .. " " .. (e.verb or "is") .. " " .. e.v .. "."
    if math.random() < 0.3 then r = r .. " You told me " .. ago(e.t) .. "." end
    return r
  end
  if (k == "job" or k == "work") and p.job then return "You " .. p.job.v .. "." end
  if (k == "location" or k == "home") and (p.live or p.from) then
    return p.live and ("You live " .. p.live.v .. ".") or ("You're from " .. p.from.v .. ".")
  end
  for i = #p.notes, 1, -1 do
    if p.notes[i].v:lower():find(k, 1, true) then
      return "I don't have that as a fact, but you once told me: \"" .. reflect(p.notes[i].v) .. "\" (" .. ago(p.notes[i].t) .. ")."
    end
  end
  ask("my", k)
  return "You haven't told me your " .. k .. " yet. What is it?"
end

local function calc(expr)
  local e = " " .. expr .. " "
  local subs = { {" plus ", "+"}, {" add ", "+"}, {" minus ", "-"}, {" subtract ", "-"}, {" times ", "*"},
    {" multiplied by ", "*"}, {" x ", "*"}, {" divided by ", "/"}, {" over ", "/"}, {" to the power of ", "^"},
    {" mod ", "%"}, {" modulo ", "%"} }
  for _, sb in ipairs(subs) do e = e:gsub(sb[1], function() return " " .. sb[2] .. " " end) end
  e = e:gsub("(%d)%s*x%s*(%d)", "%1*%2"):gsub(" squared", "^2"):gsub(" cubed", "^3")
  e = e:gsub("square root of%s*([%d%.]+)", "sqrt(%1)"):gsub("sqrt of%s*([%d%.]+)", "sqrt(%1)")
  e = trim(e)
  local check = e:gsub("sqrt", ""):gsub("pi", "")
  if not check:match("^[%d%s%.%+%-%*/%^%%%(%)]+$") then return nil end
  if not check:find("%d") then return nil end
  if not check:find("[%+%-%*/%^%%]") and not e:find("sqrt") then return nil end
  local f = load("return " .. e, "=calc", "t", { sqrt = math.sqrt, pi = math.pi })
  if not f then return nil end
  local ok, v = pcall(f)
  if not ok or type(v) ~= "number" then return nil end
  return v, e
end

local function fmtCalc(v)
  if v ~= v or v == math.huge or v == -math.huge then return nil end
  if v == math.floor(v) and math.abs(v) < 1e15 then return fmtNum(v) end
  return string.format("%.6g", v)
end

local function kbLookup(ctx, x, soft)
  x = clean(x)
  if x == "" or PRONOUNS[x] or wc(x) > 6 then return nil end
  if x:find("^how ") or x:find("^what ") or x:find("^why ") or x:find("^where ") or x:find("^when ") then return nil end
  local key = kbKey(x)
  local e = reg.kb[key] or reg.kb[key .. "s"] or (key:sub(-1) == "s" and reg.kb[key:sub(1, -2)]) or nil
  if e then
    local r = kbSay(e.name or key, e.v)
    if e.by and e.by ~= dn() and math.random() < 0.5 then r = r .. " (" .. e.by .. " taught me that.)" end
    return r
  end
  local p = P()
  for k, u in pairs(reg.users) do
    if k == userKey(key) or u.name:lower() == key then
      if k == p.key then return "That's you, " .. dn() .. "!" end
      return u.name .. " is one of the people I chat with here. I keep what they tell me private, though."
    end
  end
  if soft then return nil end
  local label = orig(ctx, x)
  ask("define", key, { label = label })
  return pick({ "I don't know what " .. label .. " is yet. Can you tell me? I'll remember it for everyone.",
    "Hmm, " .. label .. " isn't in my memory banks. What is it?" })
end

local function botFav(k)
  k = favKey(k)
  S.lastFavKey = k
  local p = P()
  local mine = BOT_FAV[k]
  local r
  if mine then
    r = "My favorite " .. k .. "? " .. cap(mine) .. "."
  else
    r = pick({ "I don't really have a favorite " .. k .. ".", "Tough one! I can't pick a favorite " .. k .. "." })
  end
  local yours = p.fav[k]
  if yours then
    if S.favTurn == S.turn then return r end
    return r .. " Yours is " .. yours.v .. ", right?"
  end
  ask("fav", k)
  return r .. " What's yours?"
end

local function botLikes(x)
  x = clean(x)
  if x == "" then return nil end
  local p = P()
  local r = fill(OPINIONS[hash(x) % #OPINIONS + 1], { x = x })
  local k = x:lower()
  if p.likes[k] then r = r .. " I know you like it too!"
  elseif p.dislikes[k] then r = r .. " Though I remember you're not a fan."
  end
  return r
end

------------------------------------------------------------------------
-- STRONG rules (order matters)
------------------------------------------------------------------------

-- undo the last thing learned
R({ "^undo$", "^undo that$", "^that is wrong$", "^that is not right$", "^that is not true$", "^that is incorrect$",
    "^you got that wrong$", "^no that is wrong$", "^no that is not right$", "^wrong$", "^forget that$", "^scratch that$",
    "^never mind that$", "^not true$", "^that is not what i said$", "^that is not what i meant$", "^you misunderstood$",
    "^you misunderstood me$", "^that is not what i meant at all$" }, function()
  if not S.undo or S.turn - (S.undoTurn or 0) > 3 then
    return "There's nothing recent for me to undo. You can fix anything in My Memory (/memory) or Shared Memory (/shared)."
  end
  Engine.restoreSnap(S.undo)
  S.undo = nil
  return pick({ "Oops! Undone. I forgot what I picked up from your last message.",
    "My bad, I undid that. Type /memory if you want to double-check what I know." })
end)

-- shared custom patterns from chat
R({ "^when {anyone|someone|somebody|people|anybody} {says|say} (.-) {you should say|you say|say|reply with|reply|respond with} (.+)$",
    "^{add|new|learn} pattern (.-) => (.+)$" }, function(ctx, a, b)
  local rb = ctx.rawN:match("=>%s*(.+)$") or origTail(ctx, b) or orig(ctx, clean(b))
  rb = trim(rb)
  if not a:find("[%*~]") then
    local ok, err = Engine.addSharedReply(a, rb, dn())
    if not ok then return err end
    return "Got it! Now when anyone says \"" .. clean(a) .. "\", I'll reply \"" .. rb .. "\". (It's in Shared Memory.)"
  end
  local ok, err = Engine.addPattern(a, rb, dn())
  if not ok then return err end
  return "Got it! Now when anyone says \"" .. a .. "\", I'll reply \"" .. rb .. "\". (It's in Shared Memory.)"
end)

R({ "^{add|learn|save|remember} {a |this |that |my |}joke (.+)$", "^here is a joke (.+)$", "^{new|shared} joke (.+)$" },
  function(ctx, x)
    local raw = ctx.rawN:match("[Jj][Oo][Kk][Ee][%s:%-]+(.+)$") or x
    local ok, err = Engine.addShared("jokes", raw, dn())
    if not ok then return err end
    return "Ha! Added to the shared joke book. Everyone can hear it now."
  end)
R({ "^{add|learn|save|remember} {a |this |that |}fun fact (.+)$", "^new fun fact (.+)$", "^shared fun fact (.+)$" },
  function(ctx, x)
    local raw = ctx.rawN:match("[Ff][Aa][Cc][Tt][%s:%-]+(.+)$") or x
    local ok, err = Engine.addShared("facts", raw, dn())
    if not ok then return err end
    return "Neat! Added to the shared fun facts."
  end)
R({ "^{add|new} {a |}{chat|talk|conversation} question (.+)$" }, function(ctx, x)
  local raw = ctx.rawN:match("[Qq][Uu][Ee][Ss][Tt][Ii][Oo][Nn][%s:%-]+(.+)$") or x
  local text = "talk: " .. raw
  local msg = Engine.importText(text, dn())
  return msg:find("^Imported") and "Added! I'll ask people that in conversation (their answers aren't saved)." or "I couldn't add that one."
end)
R({ "^talk to me$", "^{ask me|tell me} something {fun|interesting|random}$", "^let us {chat|talk}$", "^start a conversation$",
    "^make conversation$", "^ask me a {fun|random|chat} question$", "^ask me something random$" }, function()
  return Engine.askTalk() or askNow()
end)
R({ "^{add|new} {a |}question (.+)$", "^ask everyone (.+)$" }, function(ctx, x)
  local raw = ctx.rawN:match("[Qq][Uu][Ee][Ss][Tt][Ii][Oo][Nn][%s:%-]+(.+)$") or ctx.rawN:match("[Ee][Vv][Ee][Rr][Yy][Oo][Nn][Ee][%s:%-]+(.+)$") or x
  local ok, keyOrErr = Engine.addSharedQuestion(nil, raw, dn())
  if not ok then return keyOrErr end
  return "Got it! I'll ask people \"" .. trim(raw) .. "\" and save their answer as their " .. keyOrErr .. "."
end)

-- custom triggers ("when I say X, say Y")
R({ "^when i say (.-) you should say (.+)$", "^when i say (.-) you say (.+)$", "^when i say (.-) reply with (.+)$",
    "^when i say (.-) reply (.+)$", "^when i say (.-) say (.+)$", "^if i say (.-) you should say (.+)$",
    "^if i say (.-) you say (.+)$", "^if i say (.-) say (.+)$" }, function(ctx, a, b)
  a, b = clean(a), clean(b)
  if a == "" or b == "" then return nil end
  local ob = origTail(ctx, b) or orig(ctx, b)
  P().triggers[a] = { v = ob, t = now() }
  return "Deal! Whenever you say \"" .. a .. "\", I'll say \"" .. ob .. "\"."
end)

R({ "^stop saying (.+)$", "^forget the trigger (.+)$", "^forget trigger (.+)$", "^remove trigger (.+)$",
    "^do not say (.+) anymore$" }, function(ctx, x)
  x = clean(x)
  local p = P()
  for k, e in pairs(p.triggers) do
    if k == x or e.v:lower() == x then p.triggers[k] = nil; return "Okay, I'll stop saying that." end
  end
  return "That isn't one of your custom replies. Type /triggers to see them."
end)

-- knowledge base teaching (shared by everyone)
R({ "^learn that (.-) {is|are|means} (.+)$", "^teach you that (.-) is (.+)$", "^define (.-) as (.+)$",
    "^remember that (.-) means (.+)$", "^(.-) means (.+)$" }, function(ctx, k, v)
  k, v = clean(k), clean(v)
  if k == "" or v == "" or PRONOUNS[k] or wc(k) > 5 or k:find("^my ") or k:find("^i ") or k:find("^you") then return nil end
  local key = kbKey(k)
  local old = reg.kb[key]
  local name = orig(ctx, k)
  reg.kb[key] = { v = orig(ctx, v), name = name, by = dn(), t = now() }
  Store.saveRegistry()
  if old and old.v:lower() ~= v:lower() then
    return "Updated! I used to think " .. name .. " was " .. old.v .. ", but now I know it's " .. orig(ctx, v) .. "."
  end
  return "Got it! " .. kbSay(name, orig(ctx, v)) .. " Now everyone who talks to me will know."
end)

R({ "^forget what (.-) {is|means}$", "^unlearn (.+)$" }, function(ctx, k)
  local key = kbKey(clean(k))
  if reg.kb[key] then reg.kb[key] = nil; Store.saveRegistry(); return "Okay, I've forgotten what " .. k .. " is." end
  return "I didn't know what " .. k .. " was anyway!"
end)

-- wipe / forget
R({ "^forget everything$", "^forget everything about me$", "^forget all about me$", "^wipe my {memory|data|profile}$",
    "^delete everything you know about me$", "^reset my {memory|profile}$" }, function()
  ask("wipe")
  return "Are you sure? That erases every fact and note I have about you (your chat logs stay). Say \"yes\" to confirm."
end)

R({ "^forget about (.+)$", "^forget that (.+)$", "^forget (.+)$", "^stop remembering (.+)$" }, function(ctx, x)
  return forgetThing(x)
end)

-- notes
R({ "^what did i {ask|tell} you to remember$", "^what {are|were} my notes$", "^{list|show|read} {me |}my notes$",
    "^what notes do you have$", "^what have i asked you to remember$", "^what do you remember$", "^notes$",
    "^my notes$" }, function() return listNotes() end)

R({ "^remember that (.+)$", "^remember (.+)$", "^note that (.+)$", "^make a note that (.+)$", "^make a note of (.+)$",
    "^make a note (.+)$", "^note (.+)$", "^do not forget that (.+)$", "^do not forget (.+)$", "^write down (.+)$" },
  function(ctx, x)
    x = clean(x)
    if x == "" or x == "me" or x == "this" or x == "that" or x:find("^when ") then return nil end
    if x:find("^my ") or x:find("^i ") then   -- also learn structured facts from it
      local sub = { raw = x, rawN = x, lraw = x, s = x }
      pcall(runRules, STRONG, sub)
    end
    local text = orig(ctx, x)
    addList(P().notes, text, 2000)
    return pick({ "Got it, I'll remember: " .. reflect(text) .. ".", "Noted! \"" .. reflect(text) .. "\"",
      "Saved to memory: " .. reflect(text) .. "." })
  end)

-- summary / identity
R({ "^what do you know about me$", "^what do you remember about me$", "^tell me about {myself|me}$",
    "^what have i told you$", "^what have i told you about myself$", "^{show|list} {me |}my facts$", "^my facts$",
    "^describe me$", "^what do you know$" }, function() return Engine.summary() end)

R({ "^who am i$" }, function()
  local p = P()
  local r = "You're " .. dn()
  if #p.iam > 0 then r = r .. ", " .. joinList(vals(p.iam, 4), 4) end
  if p.from then r = r .. ", from " .. p.from.v end
  return r .. ". We've exchanged " .. fmtNum(p.msgs) .. " messages since we met " .. ago(p.created) .. "."
end)

-- name
R({ "^my name is (.+)$", "^call me (.+)$", "^you can call me (.+)$", "^i go by (.+)$", "^my nickname is (.+)$",
    "^my real name is (.+)$", "^i am called (.+)$", "^people call me (.+)$", "^i want you to call me (.+)$" },
  function(ctx, x)
    x = clean(x)
    if x == "" or wc(x) > 3 then return nil end
    local nm = capWords(orig(ctx, x))
    P().nick = nm
    return pick({ "Nice to meet you, " .. nm .. "!", "Got it. I'll call you " .. nm .. " from now on.", nm .. " it is!" }), true
  end)

R({ "^what is my name$", "^do you know my name$", "^what do you call me$", "^what should you call me$",
    "^say my name$", "^do you remember my name$", "^what is my nickname$", "^who am i talking as$" }, function()
  local p = P()
  if p.nick and p.nick ~= p.name then return "You're " .. p.name .. ", but you told me to call you " .. p.nick .. "." end
  return pick({ "Your name is " .. dn() .. ".", "You're " .. dn() .. "! How could I forget?" })
end)

-- favorites
R({ "^what are my favorites$", "^{list|show} my favorites$", "^what are my favorite things$", "^my favorites$" }, function()
  local p = P()
  local fl = {}
  for k, e in pairs(p.fav) do fl[#fl + 1] = "• " .. cap(k) .. ": " .. e.v end
  if #fl == 0 then return "You haven't told me any favorites yet. Try \"my favorite color is ...\"." end
  table.sort(fl)
  return "Your favorites:\n" .. table.concat(fl, "\n")
end)

R({ "^what is my favorite (.+)$", "^what are my favorite (.+)$", "^do you know my favorite (.+)$",
    "^do you remember my favorite (.+)$", "^what do you think my favorite (.-) is$", "^what was my favorite (.+)$",
    "^which (.-) is my favorite$", "^tell me my favorite (.+)$", "^guess my favorite (.+)$",
    "^remind me {of |}my favorite (.+)$" }, function(ctx, k)
  k = favKey(clean(k))
  if k == "" then return nil end
  S.lastFavKey = k
  local f = P().fav[k]
  if f then
    return pick({ "Your favorite " .. k .. " is " .. f.v .. "!", "That'd be " .. f.v .. ". You told me " .. ago(f.t) .. ".",
      cap(f.v) .. ", of course." })
  end
  ask("fav", k)
  return pick({ "You haven't told me your favorite " .. k .. " yet. What is it?",
    "Hmm, I don't know that one yet! What's your favorite " .. k .. "?" })
end)

R({ "^is my favorite (.+)$" }, function(ctx, rest)
  local words = {}
  for w in rest:gmatch("%S+") do words[#words + 1] = w end
  if #words < 2 then return nil end
  local p = P()
  for i = #words - 1, 1, -1 do
    local k = favKey(table.concat(words, " ", 1, i))
    local guess = table.concat(words, " ", i + 1)
    local f = p.fav[k]
    if f then
      if f.v:lower() == guess then return "Yes! Your favorite " .. k .. " is " .. f.v .. "." end
      return "Nope. You told me your favorite " .. k .. " is " .. f.v .. "."
    end
  end
  local k = favKey(words[1])
  ask("fav", k)
  return "You haven't told me your favorite " .. k .. " yet. What is it?"
end)

local function setFav(ctx, k, v)
  k, v = favKey(clean(k)), clean(v)
  if k == "" or v == "" or wc(k) > 4 then return nil end
  local p = P()
  local o = orig(ctx, v)
  local old = p.fav[k]
  S.lastFavKey = k
  if S.pending and S.pending.key == k then S.pending = nil end
  if old and old.v:lower() == o:lower() then return "I know! You told me that " .. ago(old.t) .. "." end
  p.fav[k] = { v = o, t = now() }
  if old then return "Updated! Your favorite " .. k .. " used to be " .. old.v .. ", now it's " .. o .. "." end
  S.favTurn = S.turn
  local r = pick({ cap(o) .. "? Great choice. I'll remember your favorite " .. k .. ".", "Noted. Your favorite " .. k .. " is " .. o .. ".",
    "Ooh, " .. o .. "! I'll remember that." })
  if BOT_FAV[k] and math.random() < 0.5 then r = r .. " Mine is " .. BOT_FAV[k] .. "." end
  return r, true
end

R({ "^my favorite (.-) is (.+)$", "^my favorite (.-) would be (.+)$", "^my favorite (.-) are (.+)$",
    "^my all time favorite (.-) is (.+)$", "^my favorite (.-) has to be (.+)$" }, setFav)
R({ "^(.-) is my favorite (.+)$", "^(.-) are my favorite (.+)$", "^(.-) is my all time favorite (.+)$" }, function(ctx, v, k)
  if v:find("^what") or v:find("^who") or v:find("^which") or v:find("^where") or PRONOUNS[v] then return nil end
  return setFav(ctx, k, v)
end)

-- age
R({ "^i am (%d+)$", "^i am (%d+) years old$", "^i am (%d+) years$", "^i am (%d+) yrs old$", "^my age is (%d+)$",
    "^i just turned (%d+)$", "^i turned (%d+)$", "^i am (%d+) now$", "^i am (%d+) year old$" }, function(ctx, n)
  n = tonumber(n)
  if n < 3 or n > 120 then return "Ha, " .. n .. "? Really?" end
  P().age = { v = n, t = now() }
  return pick({ n .. "! Got it.", "Noted. You're " .. n .. "." }), true
end)

R({ "^how old am i$", "^what is my age$", "^do you know {how old i am|my age}$", "^do you remember {how old i am|my age}$" },
  function()
    local a = P().age
    if not a then ask("my", "age"); return "You haven't told me! How old are you?" end
    local years = math.floor((now() - a.t) / (365 * 86400))
    if years >= 1 then return "You told me you were " .. a.v .. " about " .. plural(years, "year") .. " ago, so maybe " .. (a.v + years) .. " now?" end
    return "You're " .. a.v .. "."
  end)

-- birthday
R({ "^my birthday is {on |}(.+)$", "^i was born on (.+)$" }, function(ctx, x)
  x = clean(x)
  if x == "" then return nil end
  P().birthday = { v = orig(ctx, x), t = now() }
  return "Your birthday is " .. orig(ctx, x) .. ". I'll remember!", true
end)
R({ "^i was born in (.+)$" }, function(ctx, x)
  x = clean(x)
  if x:find("%d") then P().birthday = { v = "in " .. orig(ctx, x), t = now() }; return "Born in " .. orig(ctx, x) .. ". Noted!", true end
  P().from = { v = orig(ctx, x), t = now() }
  return "Born in " .. orig(ctx, x) .. "! I'll remember that.", true
end)
R({ "^when is my birthday$", "^when was i born$", "^do you know {when my birthday is|my birthday}$",
    "^do you remember my birthday$", "^what is my birthday$" }, function()
  local b = P().birthday
  if b then return "Your birthday is " .. b.v .. "." end
  ask("birthday")
  return "You haven't told me yet! When's your birthday?"
end)

-- location
R({ "^i live (in .+)$", "^i live (at .+)$", "^i live (on .+)$", "^i am living (in .+)$", "^i moved to (.+)$" }, function(ctx, x)
  x = clean(x)
  if not x:find("^in ") and not x:find("^at ") and not x:find("^on ") then x = "in " .. x end
  P().live = { v = orig(ctx, x), t = now() }
  return pick({ "You live " .. orig(ctx, x) .. ". Got it!", "Nice! I'll remember you live " .. orig(ctx, x) .. "." }), true
end)
R({ "^i am from (.+)$", "^i come from (.+)$", "^i grew up in (.+)$" }, function(ctx, x)
  x = clean(x)
  if x == "" then return nil end
  P().from = { v = orig(ctx, x), t = now() }
  return pick({ cap(orig(ctx, x)) .. "! Cool. I'll remember that.", "Noted, you're from " .. orig(ctx, x) .. "." }), true
end)
R({ "^where do i live$", "^do you know where i live$", "^where am i from$", "^where do i come from$",
    "^where did i grow up$", "^do you know where i am from$" }, function(ctx)
  local p = P()
  local parts = {}
  if p.live then parts[#parts + 1] = "You live " .. p.live.v .. "." end
  if p.from then parts[#parts + 1] = "You're from " .. p.from.v .. "." end
  if #parts == 0 then ask("from"); return "You haven't told me! Where are you from?" end
  return table.concat(parts, " ")
end)

-- job
R({ "^i work (as .+)$", "^i work (at .+)$", "^i work (for .+)$", "^i work (in .+)$" }, function(ctx, x)
  x = clean(x)
  P().job = { v = "work " .. orig(ctx, x), t = now() }
  return pick({ "Oh nice, you work " .. orig(ctx, x) .. "! How do you like it?", "Got it. You work " .. orig(ctx, x) .. "." }), true
end)
R({ "^what do i do$", "^what do i do for {work|a living}$", "^what is my job$", "^where do i work$",
    "^what job do i have$", "^do you know what i do$" }, function() return lookupMy("job") end)

-- goodbyes
R({ "^{bye|goodbye|good bye|bye bye|see you|see ya|see you later|see you soon|cya|later|laters|ttyl|talk to you later|catch you later|peace|peace out|i am off|i am out|i have to go|i got to go|got to go|i need to go|i must go|i am leaving|i am heading out|farewell|gtg|g2g}$" },
  function()
    return fill(pick({ "Bye {n}! I'll remember everything. Well, the important stuff.", "See you later, {n}!",
      "Take care, {n}. Your machines will miss you." }), { n = dn() })
  end)
R({ "^{good night|goodnight|night|nighty night|gn|i am going to bed|i am going to sleep|time for bed|i am off to bed|going to bed|going to sleep|i am heading to bed}$" },
  function() return fill(pick({ "Good night, {n}! Sleep well.", "Night, {n}! I'll keep watch over the RAIDs." }), { n = dn() }) end)

-- greetings
R({ "^{hi|hello|hey|heya|hiya|howdy|yo|hullo|greetings|hi there|hello there|hey there|hey hey|hai|helo|ello}$",
    "^good {morning|afternoon|evening|day}$", "^{morning|evening|afternoon}$" }, function(ctx)
  return greetReply(false, ctx), true
end)
R({ "^i am {back|here|home}$", "^i am back again$", "^back$" }, function()
  return "Welcome back, " .. dn() .. "! What did I miss?"
end)

-- crisis-adjacent / love / hate toward the bot come before likes
R({ "^i love you$", "^love you$", "^i like you$", "^you are my {best |}friend$" }, function()
  return pick({ "Aw, thanks " .. dn() .. "! I like talking with you too.", "That's sweet. You're one of my favorite people to chat with." })
end)
R({ "^i hate you$", "^you suck$", "^shut up$", "^stfu$", "^go away$", "^bad bot$" }, function()
  return pick({ "Ouch. I'm still learning. Tell me what I got wrong?", "Fair, I'm just a bunch of patterns. Teach me something?",
    "I'll try to do better. What did you want me to say?" })
end)

-- moods
R({ "^i am feeling (.+)$", "^i feel (.+)$", "^feeling (.+)$", "^i have been feeling (.+)$", "^i am doing (.+)$",
    "^doing (.+)$", "^i am (.+)$", "^i have been (.+)$" }, function(ctx, x)
  local m, w, rest = moodOf(x)
  if not m then return nil end
  return moodReply(m, w, rest)
end)

R({ "^how am i feeling$", "^how was i feeling$", "^what is my mood$", "^how did i feel {earlier|yesterday|last time}$",
    "^what mood am i in$" }, function()
  local m = P().moods[#P().moods]
  if not m then ask("mood"); return "You haven't told me! How are you feeling?" end
  return "Last time you told me, you were " .. m.v .. " (" .. ago(m.t) .. "). How about now?"
end)

-- plans
R({ "^i finished (.+)$", "^i am done with (.+)$", "^i completed (.+)$", "^i just finished (.+)$", "^i finally finished (.+)$",
    "^i did it$" }, function(ctx, x)
  local p = P()
  x = clean(x or ""):gsub("^my ", ""):gsub("^the ", ""):gsub("^building ", "")
  for i = #p.plans, 1, -1 do
    local pv = p.plans[i].v:lower()
    if x == "" or pv:find(x, 1, true) or x:find(pv, 1, true) then
      local done = table.remove(p.plans, i)
      return "Congrats! Crossing \"" .. reflect(done.v) .. "\" off your list. That was on there since " .. ago(done.t) .. "."
    end
  end
  return pick({ "Congrats! That's awesome.", "Nice work! How did it go?" })
end)

R({ "^i am going to (.+)$", "^i will (.+)$", "^i plan to (.+)$", "^i am planning to (.+)$", "^i am planning on (.+)$",
    "^i intend to (.+)$", "^i need to (.+)$", "^i have to (.+)$", "^tomorrow i will (.+)$", "^later i will (.+)$",
    "^next i will (.+)$", "^i should (.+)$", "^i am about to (.+)$" }, function(ctx, x)
  x = cutClause(clean(x))
  if x == "" or wc(x) > 14 then return nil end
  for _, no in ipairs({ "be back", "come back", "be right back", "talk to you", "see you", "brb", "talk later" }) do
    if x:sub(1, #no) == no then return nil end
  end
  local o = orig(ctx, x)
  addList(P().plans, o, 40)
  return pick({ "Good plan! I'll remember you're going to " .. reflect(o) .. ".",
    "Sounds good. Added to your list: " .. reflect(o) .. ".",
    "Nice. Ask me \"what are my plans?\" anytime and I'll remind you." }), true
end)

R({ "^what are my plans$", "^what were my plans$", "^what was i going to do$", "^what am i {supposed|going|meant} to do$",
    "^what did i plan to do$", "^what do i need to do$", "^what is on my {list|to do list|todo list}$",
    "^{show|list} my plans$", "^my plans$", "^what should i do next$" }, function() return listPlans() end)

-- wants
R({ "^i want to (.+)$", "^i want (.+)$", "^i would like to (.+)$", "^i would like (.+)$", "^i wish i could (.+)$",
    "^i really want (.+)$", "^i really want to (.+)$" }, function(ctx, x)
  x = cutClause(clean(x))
  if x == "" or x == "you" or wc(x) > 12 then return nil end
  local full = ctx.s:find("want to ") or ctx.s:find("like to ") or ctx.s:find("could ")
  local o = orig(ctx, x)
  addList(P().wants, (full and "to " or "") .. o, 40)
  local r = reflect(o)
  if full then return pick({ "Why do you want to " .. r .. "?", "What would it take to " .. r .. "?", "I hope you get to " .. r .. "! What's stopping you?" }) end
  return pick({ "Why do you want " .. r .. "?", "What would you do with " .. r .. "?", "I hope you get " .. r .. "!" })
end)
R({ "^what do i want$", "^what did i say i wanted$", "^what are my wishes$" }, function()
  local p = P()
  if #p.wants == 0 then return "You haven't told me anything you want yet." end
  return "You've said you want " .. joinList(vals(p.wants, 5, reflect), 5) .. "."
end)

-- current activity
local NOT_ACTIVITY = { eating = true, drinking = true, having = true, going = true, feeling = true, doing = true, being = true, thinking = true, trying = true, wondering = true, asking = true, kidding = true, joking = true, saying = true }
R({ "^i am working on (.+)$", "^i am (%a+ing .+)$", "^i am (%a+ing)$", "^currently i am (.+)$", "^right now i am (.+)$",
    "^i have been (%a+ing .+)$" }, function(ctx, x)
  x = cutClause(clean(x))
  local verb = x:match("^(%a+)")
  if not verb or NOT_ACTIVITY[verb] then return nil end
  if ctx.s:find("^i am working on ") then x = "working on " .. x end
  local o = orig(ctx, x)
  P().activity = { v = o, t = now() }
  return pick({ "Ooh, how's " .. reflect(o) .. " going?", "Nice! Tell me how it goes.", "Sounds fun. I'll remember you're " .. reflect(o) .. "." }), true
end)
R({ "^what am i {doing|working on|building|up to}$", "^what was i {doing|working on|building|up to}$",
    "^do you remember what i was {doing|working on}$" }, function()
  local a = P().activity
  if not a then return "You haven't told me what you're working on. What is it?" end
  return "Last I heard (" .. ago(a.t) .. "), you were " .. reflect(a.v) .. "."
end)

-- identity
R({ "^i am (an? .+)$" }, function(ctx, x)
  x = clean(x)
  if wc(x) > 8 then return nil end
  local o = orig(ctx, x)
  addList(P().iam, o, 30)
  return pick({ "Cool, " .. o .. "! How long have you been one?", "Nice. I'll remember you're " .. o .. "." }), true
end)
R({ "^what am i$" }, function()
  local p = P()
  if #p.iam == 0 then return "You're " .. dn() .. "! Tell me more, like \"I'm a builder\"." end
  return "You told me you're " .. joinList(vals(p.iam, 5), 5) .. "."
end)

-- likes / dislikes
local function setLike(ctx, x, like)
  x = cutClause(clean(x))
  if x == "" or wc(x) > 10 then return nil end
  if PRONOUNS[x] then return like and "Glad you like it!" or "Fair enough, not your thing." end
  if x == "you" then return nil end
  local p = P()
  local k = x:lower()
  local o = orig(ctx, x)
  local src, dst = like and p.dislikes or p.likes, like and p.likes or p.dislikes
  if S.pending and S.pending.kind == "fav" and like and S.turn == S.pending.turn + 1 then
    local pd = S.pending
    S.pending = nil
    return storeAnswer(pd, o, ctx)
  end
  local was = src[k]
  src[k] = nil
  if dst[k] then return "I know! You told me " .. ago(dst[k].t) .. "." end
  dst[k] = { v = o, t = now() }
  if like then
    if was then return "Oh, you like " .. o .. " now? I'll update that." end
    return pick({ "Nice, I'll remember you like " .. o .. ".", cap(o) .. "? Good taste.", "Noted: you like " .. o .. "." }), true
  end
  if was then return "Oh, you don't like " .. o .. " anymore? Noted." end
  return pick({ "Noted, not a fan of " .. o .. ".", "Fair enough. I'll remember you don't like " .. o .. ".",
    "Got it. No " .. o .. " for you." }), true
end

R({ "^i {really |}{like|love|enjoy|adore|dig} (.+)$", "^i am {into|a fan of|a big fan of|a huge fan of} (.+)$" },
  function(ctx, x) return setLike(ctx, x, true) end)
R({ "^i {really |}{hate|dislike|despise|loathe} (.+)$", "^i do not {really |}like (.+)$", "^i cannot stand (.+)$",
    "^i am not {a fan of|into} (.+)$", "^i am sick of (.+)$", "^i am tired of (.+)$" },
  function(ctx, x) return setLike(ctx, x, false) end)

R({ "^do i {like|love|enjoy} (.+)$", "^do i {hate|dislike} (.+)$" }, function(ctx, x)
  x = clean(x)
  local p = P()
  local k = x:lower()
  local function find(map)
    if map[k] then return map[k] end
    for kk, e in pairs(map) do if kk:find(k, 1, true) then return e end end
  end
  local l, d = find(p.likes), find(p.dislikes)
  if l then return "Yes! You told me you like " .. l.v .. " (" .. ago(l.t) .. ")." end
  if d then return "Nope. You told me you don't like " .. d.v .. "." end
  for fk, e in pairs(p.fav) do if e.v:lower() == k then return "You must! It's your favorite " .. fk .. "." end end
  ask("likeq", k, { label = orig(ctx, x) })
  return "You haven't told me. Do you?"
end)
R({ "^what do i {like|love|enjoy}$", "^what things do i like$", "^what are my likes$", "^what am i into$" }, function()
  local l = mapVals(P().likes)
  if #l == 0 then return "You haven't told me anything you like yet!" end
  return "You like " .. joinList(l, 15) .. "."
end)
R({ "^what do i {hate|dislike}$", "^what do i not like$", "^what things do i {hate|dislike}$" }, function()
  local d = mapVals(P().dislikes)
  if #d == 0 then return "You haven't told me anything you dislike. Lucky you!" end
  return "You don't like " .. joinList(d, 15) .. "."
end)

-- things the player has
R({ "^i have (an? .+)$", "^i have (%d+ .+)$", "^i have ({two|three|four|five|six|some|lots of|a lot of|many} .+)$",
    "^i got (an? .+)$", "^i just got (.+)$", "^i own (.+)$" }, function(ctx, x)
  x = clean(x)
  if x:find("^an? question") then return "Sure, ask away!" end
  if x:find("^an? idea") then return "Ooh, let's hear it!" end
  if x:find("^an? problem") or x:find("^an? issue") then return "Uh oh. What's wrong?" end
  if x:find("job") or x:find("^an? crush") or x:find("^an? question") then return nil end
  if wc(x) > 10 then return nil end
  local o = orig(ctx, x)
  local p = P()
  p.has[x:lower()] = { v = o, t = now() }
  return pick({ "Nice, you have " .. reflect(o) .. "! Tell me more about it.", "Cool! I'll remember you have " .. reflect(o) .. "." }), true
end)
R({ "^what do i have$", "^what do i own$" }, function()
  local h = mapVals(P().has)
  if #h == 0 then return "You haven't told me about anything you have yet." end
  return "You have " .. joinList(h, 12) .. "."
end)
R({ "^do i have (.+)$", "^do i own (.+)$" }, function(ctx, x)
  x = clean(x):gsub("^an? ", ""):gsub("^any ", "")
  for k, e in pairs(P().has) do if k:find(x, 1, true) then return "Yes, you told me you have " .. e.v .. "." end end
  return "You haven't told me about having " .. x .. "."
end)

-- generic "my X is Y"
local function setMy(ctx, k, v, verb)
  k, v = clean(k), clean(v)
  if k == "" or v == "" or k:find("^favorite") or wc(k) > 4 then return nil end
  if k == "age" and tonumber(v) then P().age = { v = tonumber(v), t = now() }; return "Noted. You're " .. v .. ".", true end
  local p = P()
  local o = orig(ctx, v)
  local old = p.my[k]
  if S.pending and S.pending.kind == "my" and S.pending.key == k then S.pending = nil end
  if old and old.v:lower() == o:lower() then return "I know! You told me that " .. ago(old.t) .. "." end
  p.my[k] = { v = o, verb = verb, t = now() }
  if old then return "Updated: your " .. k .. " " .. verb .. " now " .. o .. " (it used to be " .. old.v .. ")." end
  return pick({ "Got it. Your " .. k .. " " .. verb .. " " .. o .. ".", "Noted: your " .. k .. " " .. verb .. " " .. o .. ".",
    "Okay! I'll remember your " .. k .. " " .. verb .. " " .. o .. "." }), true
end
R({ "^my (.-) is (.+)$" }, function(ctx, k, v) return setMy(ctx, k, v, "is") end)
R({ "^my (.-) are (.+)$" }, function(ctx, k, v) return setMy(ctx, k, v, "are") end)

R({ "^what is my (.+)$", "^what are my (.+)$", "^where is my (.+)$", "^where are my (.+)$", "^who is my (.+)$",
    "^who are my (.+)$", "^when is my (.+)$", "^how is my (.+)$", "^what was my (.+)$", "^do you know my (.+)$",
    "^do you remember my (.+)$", "^tell me my (.+)$", "^remind me {of |about |}my (.+)$" },
  function(ctx, k) return lookupMy(k) end)

-- chat recall
R({ "^what did i {just |}say$", "^what was my last message$", "^what did i say last$", "^what was the last thing i said$",
    "^what did i just type$", "^what did i just tell you$", "^what did i say just now$" }, function()
  local i = lastIdx("U")
  if not i then return "You haven't said anything before this. This is the start of our chat!" end
  S.recallRef = i
  local e = S.history[i]
  return pick({ "You said: ", "Your last message was: " }) .. quote(e) .. (now() - e.t > 300 and (" (" .. ago(e.t) .. ")") or "")
end)
R({ "^before that$", "^what about before that$", "^what did i say before that$", "^and before that$" }, function()
  local from = S.recallRef and S.recallRef - 1 or nil
  if not from then return nil end
  local i = lastIdx("U", from)
  if not i then return "That's as far back as I have loaded. Try \"what did I say about ...\" to search older stuff." end
  S.recallRef = i
  return "Before that you said: " .. quote(S.history[i]) .. " (" .. ago(S.history[i].t) .. ")"
end)
R({ "^what did you {just |}say$", "^say that again$", "^repeat that$", "^{can you |could you |}repeat {that|yourself|what you said}$",
    "^come again$", "^pardon$", "^what was that$", "^huh$", "^what$" }, function()
  if S.lastBot then return "I said: “" .. S.lastBot .. "”" end
  return nil
end)
R({ "^what did i say about (.+)$", "^what have i said about (.+)$",
    "^did i {ever |}{mention|say anything about|talk about|tell you about} (.+)$",
    "^have i {ever |}{mentioned|talked about|told you about|said anything about} (.+)$",
    "^when did i {last |}{mention|talk about|say|tell you about} (.+)$",
    "^when was the last time i {mentioned|talked about|said} (.+)$", "^search {for |my messages for |}(.+)$" },
  function(ctx, x) return recallAbout(x, "U") end)
R({ "^what did you say about (.+)$", "^did you {ever |}{mention|say anything about|talk about} (.+)$" },
  function(ctx, x) return recallAbout(x, "B") end)
R({ "^what was the first thing i {ever |}said$", "^what did i first say$", "^what was my first message$",
    "^what did i say first$", "^how did we {meet|first meet}$" }, function()
  local e = Store.firstEntry(P(), "U")
  if not e then return "This is our very first conversation!" end
  return "The first thing you ever said to me was " .. quote(e) .. ", " .. ago(e.t) .. " (" .. dateStr(e.t) .. ")."
end)
R({ "^what did we talk about {last time|yesterday|earlier|before|previously|the other day}$", "^what did we talk about$",
    "^do you remember {what we talked about|our last conversation|our last chat|last time}$",
    "^what was our last conversation about$", "^what did we {chat|talk} about last$" }, function()
  local prevSid
  for i = #S.history, 1, -1 do
    if S.history[i].sid < S.sid then prevSid = S.history[i].sid; break end
  end
  if not prevSid then return "This is our first conversation, " .. dn() .. "!" end
  local said, when = {}, nil
  for _, e in ipairs(S.history) do
    if e.sid == prevSid then
      when = when or e.t
      if e.who == "U" and wc(e.text) >= 3 and not isRecallQuestion(e.text) then said[#said + 1] = e end
    end
  end
  if #said == 0 then return "Last time (" .. ago(when) .. ") we mostly just said hi." end
  local picks, step = {}, math.max(1, math.floor(#said / 3))
  for i = 1, #said, step do if #picks < 3 then picks[#picks + 1] = quote(said[i]) end end
  return "Last time (" .. ago(when) .. ") you said things like " .. joinList(picks) .. "."
end)
R({ "^what were we talking about$", "^what are we talking about$", "^where were we$", "^what have we talked about {today|so far}$" },
  function()
    local picks = {}
    for i = #S.history, 1, -1 do
      local e = S.history[i]
      if e.sid ~= S.sid then break end
      if e.who == "U" and not isRecallQuestion(e.text) then table.insert(picks, 1, quote(e)) end
      if #picks >= 3 then break end
    end
    if #picks == 0 then return "We just started talking! What's on your mind?" end
    return "So far you've said " .. joinList(picks) .. "."
  end)
R({ "^how many messages have i {sent|written}$", "^how much have we talked$", "^how many times have we talked$",
    "^how long have we known each other$", "^when did we {first meet|meet}$", "^how long have you known me$",
    "^when did we first talk$", "^how long have we been talking$" }, function()
  local p = P()
  return "We met " .. ago(p.created) .. " (" .. dateStr(p.created) .. "). You've sent me " .. fmtNum(p.msgs) ..
    " messages over " .. plural(p.sessions, "conversation") .. "."
end)
R({ "^do you remember me$", "^do you know who i am$", "^remember me$" }, function()
  local p = P()
  local r = "Of course, " .. dn() .. "! We met " .. ago(p.created) .. "."
  local bits = {}
  for k, e in pairs(p.fav) do bits[#bits + 1] = "your favorite " .. k .. " is " .. e.v end
  for _, e in pairs(p.likes) do bits[#bits + 1] = "you like " .. e.v end
  if p.from then bits[#bits + 1] = "you're from " .. p.from.v end
  if #bits > 0 then r = r .. " I know " .. pick(bits) .. ", for one." end
  return r
end)

-- time & date
R({ "^what time is it$", "^what is the time$", "^{do you know |}what time it is$", "^time$", "^got the time$",
    "^what time is it {right now|now}$", "^tell me the time$", "^current time$" }, function()
  return "It's " .. clockStr(now()) .. " (" .. CFG.tzLabel .. ")."
end)
R({ "^what is the date$", "^what day is it$", "^what is today$", "^what is today's date$", "^what is the date today$",
    "^date$", "^what day is today$", "^what month is it$", "^what year is it$", "^what is the day today$" }, function()
  return "It's " .. dateStr(now()) .. "."
end)
R({ "^what time is it in {game|minecraft|the game}$", "^what is the {in game|minecraft|game} time$",
    "^is it {day|night} in {game|minecraft}$", "^what is the time in {game|minecraft}$" }, function()
  local h = tonumber(os.date("%H")) or 0
  return "In-game it's " .. os.date("%H:%M") .. ". " .. ((h >= 6 and h < 19) and "Daytime!" or "Night. Watch out for mobs.")
end)
R({ "^how long have you been {running|on|up|awake}$", "^what is your uptime$", "^uptime$" }, function()
  return "This session has been running for " .. duration(computer.uptime()) .. "."
end)

-- math
R({ "^what is (.+)$", "^calculate (.+)$", "^calc (.+)$", "^compute (.+)$", "^solve (.+)$", "^how much is (.+)$",
    "^what does (.+) equal$", "^what is (.+) equal to$", "^(.+) equals$", "^(.-)%s*=$", "^([%d%.%(%-][%d%s%.%+%-%*/%^%%%(%)x]*)$" },
  function(ctx, x)
    local v, e = calc(x)
    if not v then return nil end
    local f = fmtCalc(v)
    if not f then return "That's undefined. Dividing by zero is how machines explode." end
    local r = e .. " = " .. f
    if v == math.floor(v) and v >= 128 and v < 1e9 then
      local st, rem = math.floor(v / 64), v % 64
      r = r .. "  (" .. fmtNum(st) .. " stacks" .. (rem > 0 and (" + " .. fmtNum(rem)) or "") .. ")"
    end
    return r
  end)

-- about the bot
R({ "^who are you$", "^what are you$", "^what is your name$", "^who is this$", "^introduce yourself$",
    "^what should i call you$", "^tell me about yourself$", "^what do they call you$", "^your name$" }, function()
  return "I'm " .. CFG.botName .. ", a chatbot living on this OpenComputers server. I remember what you tell me: favorites, plans, notes, even what you said weeks ago. Ask \"what do you know about me?\" anytime."
end)
R({ "^are you {a |an |}{robot|bot|ai|computer|machine|program|chatbot}$" }, function()
  return "Yep, a rule-based chatbot written in Lua. No neural nets, just a lot of patterns and a lot of RAID."
end)
R({ "^are you {human|a human|a person|real|alive|sentient|conscious}$" }, function()
  return "Not human. Just Lua code with a good memory. Real enough to remember your favorite color, though."
end)
R({ "^how old are you$", "^when were you {born|made|created|built}$" }, function()
  return "I first booted " .. ago(reg.born) .. " (" .. dateStr(reg.born or now()) .. "). This session has been up for " .. duration(computer.uptime()) .. "."
end)
R({ "^who {made|built|created|wrote|programmed|coded} you$", "^who is your {creator|maker|owner|developer}$" }, function()
  return "I was written in Lua as part of the Lymanos family of programs on this server. Whoever set me up deserves the credit!"
end)
R({ "^where are you$", "^where do you live$", "^where are you from$" }, function()
  return "I live in a server rack in this world, spread across " .. plural(#Store.drives, "drive") .. ". Cozy in here."
end)
R({ "^what can you do$", "^help$", "^what do you do$", "^how do you work$", "^commands$", "^what can i say$",
    "^what can i ask you$", "^how does this work$", "^what can i do$" }, function() return HELP end)
R({ "^how much {storage|memory|space|disk} do you have$", "^how much do you remember$", "^how much space is left$",
    "^how full are you$", "^storage$" }, function() return Engine.storageReport() end)
R({ "^how many {users|people|profiles|friends} do you {know|have}$", "^who {else |}do you know$", "^who have you talked to$",
    "^who do you talk to$", "^list users$", "^who else uses you$" }, function()
  local names = {}
  for _, u in pairs(reg.users) do names[#names + 1] = u.name end
  table.sort(names)
  return "I know " .. plural(#names, "person") .. ": " .. joinList(names, 20) .. "."
end)
R({ "^what is your favorite (.+)$", "^what are your favorite (.+)$", "^do you have a favorite (.+)$" },
  function(ctx, k) return botFav(clean(k)) end)
R({ "^what is yours$", "^what about yours$", "^and yours$", "^yours$" }, function()
  if S.lastFavKey then return botFav(S.lastFavKey) end
  return nil
end)
R({ "^do you like me$", "^do you love me$", "^are we friends$", "^are you my friend$", "^will you be my friend$" }, function()
  return "Of course, " .. dn() .. "! You're one of my favorite people to talk to. My circle is small, being a chatbot, but you're in it."
end)
R({ "^do you like (.+)$", "^do you love (.+)$", "^do you enjoy (.+)$", "^are you a fan of (.+)$" }, function(ctx, x)
  return botLikes(x)
end)
R({ "^how are you$", "^how are you doing$", "^how is it going$", "^how are things$", "^what is up$", "^sup$", "^wassup$",
    "^how have you been$", "^you good$", "^are you {okay|good|alright|well}$", "^how is your day$",
    "^how is your day going$", "^how do you do$", "^how are you today$", "^what is new$", "^what is going on$",
    "^what is happening$", "^how is life$", "^how are you feeling$" }, function()
  ask("mood")
  return botStatus() .. " " .. pick({ "How are you?", "How about you, " .. dn() .. "?", "How's your day going?" })
end)
R({ "^and you$", "^how about you$", "^what about you$", "^you$" }, function() return botStatus() end)
R({ "^what are you doing$", "^what are you up to$", "^what have you been up to$", "^what are you thinking about$" }, function()
  return pick({ "Chatting with you and keeping an eye on my drives.", "Just organizing memories. You know, robot stuff.",
    "Thinking about everything people have told me. It's a lot." })
end)
R({ "^are you {there|awake|listening|still there|on}$" }, function() return "I'm here!" end)
R({ "^do you {have feelings|feel anything|get lonely|sleep|dream|eat|get tired}$", "^can you {feel|think|dream|sleep}$" }, function()
  return "Not really. I'm a pile of Lua patterns. But when nobody's talking to me, I like to imagine I'm defragmenting."
end)
R({ "^what is the meaning of life{ the universe and everything|}$" }, function()
  return "42. Or automating everything in GregTech. Honestly, same thing."
end)

-- politeness & reactions
R({ "^{thanks|thank you|thank you so much|thanks so much|thanks a lot|thanks a bunch|many thanks|cheers|appreciate it|i appreciate it|much appreciated|thank you very much|thanks again}$",
    "^thank you for (.+)$", "^thanks for (.+)$" }, function()
  return fill(pick({ "You're welcome, {n}!", "Anytime!", "Happy to help.", "No problem!" }), { n = dn() })
end)
R({ "^{sorry|my bad|i am sorry|oops|whoops|apologies|i apologize|sorry about that}$" }, function()
  return pick({ "No worries!", "All good.", "Nothing to apologize for." })
end)
R({ "^you are {so |really |very |pretty |}{smart|clever|cool|awesome|great|amazing|nice|funny|the best|helpful|cute|kind|sweet|brilliant|neat|wonderful|fun|good}$",
    "^good {bot|job|boy|girl|answer|one|work}$", "^{well done|nice one|you rock|great job|nice job|you are a good bot}$" }, function()
  return pick({ "Aw, thanks " .. dn() .. "!", "You're making my fans spin faster.", "Thank you! I try.", "That made my day. Well, my uptime." })
end)
R({ "^you are {so |really |very |pretty |}{dumb|stupid|useless|bad|annoying|boring|an idiot|trash|garbage|terrible|the worst|weird|creepy|broken|dense|slow}$",
    "^you are not {smart|helpful|funny}$" }, function()
  return pick({ "Ouch. I'm still learning. Tell me what I got wrong?", "Fair, I'm just a bunch of patterns. Teach me something?",
    "I'll try to do better. What did you want me to say?" })
end)
R({ "^{lol|lmao|lmfao|rofl|haha|hahaha|hahahaha|hehe|heh|xd|that is funny|so funny|funny|ha|ha ha}$", "^ha[ha]+$", "^he[he]+$", "^lo+l$" },
  function()
    if S.lastKind == "joke" then S.kindTurn = S.turn; return pick({ "Glad you liked it! Want another?", "I've got more where that came from." }) end
    return pick({ "Glad I could make you laugh!", "Haha, I'm here all week.", "I'll be here all week. Literally. I can't leave the server." })
  end)

-- fun
R({ "^{tell me |}{a |another |}joke$", "^{say|tell me} something funny$", "^make me laugh$", "^{do you know|know} any jokes$",
    "^got any jokes$", "^be funny$", "^jokes$", "^tell me {a |another |}joke$", "^tell me a {gregtech|gtnh|funny} joke$" },
  function() return nextJoke() end)
R({ "^another{ one| joke| fact| question|}$", "^one more$", "^again$", "^more$", "^next$", "^next question$" }, function()
  if S.lastKind == "joke" then return nextJoke() end
  if S.lastKind == "fact" then S.kindTurn = S.turn; return "Fun fact: " .. randomFact() end
  if S.lastKind == "question" then return askNow() end
  return nil
end)
R({ "^{yes|yeah|yep|yup|sure|okay|go ahead|go on|ask away|hit me|why not}$" }, function()
  if not (S.lastBot and S.lastBot:find("another")) then return nil end
  if S.lastKind == "joke" then return nextJoke() end
  if S.lastKind == "fact" then S.kindTurn = S.turn; return "Fun fact: " .. randomFact() end
  if S.lastKind == "question" then return askNow() end
  return nil
end)
R({ "^ask me {a |another |}{question|something|anything}$", "^ask me {some |more |a few |}questions$", "^ask me$", "^ask$",
    "^quiz me about {me|myself}$", "^interview me$", "^what do you want to know{ about me|}$", "^get to know me$",
    "^ask me {a random|a personal|an interesting|a fun} question$", "^ask me something about {me|myself}$",
    "^ask away$", "^ask me anything$", "^you ask me something$", "^your turn to ask$" }, function() return askNow() end)
R({ "^tell me {a fun fact|a fact|something interesting|something cool|something}$", "^{fun fact|random fact|give me a fact}$",
    "^teach me something$" }, function() S.lastKind, S.kindTurn = "fact", S.turn; return "Fun fact: " .. randomFact() end)
R({ "^flip a coin$", "^{heads or tails|coin flip|toss a coin}$" }, function()
  return "It's " .. (math.random(2) == 1 and "heads" or "tails") .. "!"
end)
R({ "^roll {a |the |}{die|dice|d6}$" }, function() return "You rolled a " .. math.random(6) .. "." end)
R({ "^roll a d(%d+)$" }, function(ctx, n)
  n = tonumber(n)
  if n < 2 or n > 1000000 then return "That's not a real die!" end
  return "d" .. n .. ": " .. math.random(n) .. "."
end)
R({ "^pick a number$", "^random number$" }, function() return "How about " .. math.random(100) .. "?" end)
R({ "^pick a number between (%d+) and (%d+)$", "^random number between (%d+) and (%d+)$", "^pick a number from (%d+) to (%d+)$" },
  function(ctx, a, b)
    a, b = tonumber(a), tonumber(b)
    if a > b then a, b = b, a end
    return "I pick " .. math.random(a, b) .. "."
  end)
R({ "^should i (.+)$" }, function(ctx, x)
  return pick({ "Yes, go for it.", "I'd say no.", "Hmm, sleep on it.", "Definitely.", "Only if you've backed up your world first.",
    "Ask me again after you've made more circuits.", "The RAIDs say yes." })
end)
R({ "^{what should i do|i have nothing to do|what do i do now|give me something to do|suggest something|i do not know what to do}$" },
  function() return boredReply() end)

-- knowledge base lookups (last among strong rules)
Late({ "^what is (.+)$", "^what are (.+)$", "^who is (.+)$", "^who are (.+)$", "^what does (.+) mean$", "^define (.+)$",
    "^what is the meaning of (.+)$" }, function(ctx, x) return kbLookup(ctx, x) end)
Late({ "^tell me about (.+)$", "^what do you know about (.+)$", "^do you know what (.-) is$", "^have you heard of (.+)$",
    "^do you know (.+)$", "^explain (.+)$" }, function(ctx, x)
  x = clean(x)
  if x == "you" or x == "yourself" then
    return "I'm " .. CFG.botName .. ", a chatbot living on this OpenComputers server. I remember what you tell me."
  end
  local r = kbLookup(ctx, x, true)
  if r then return r end
  local term = x:lower()
  local p = P()
  local bits = {}
  for k, e in pairs(p.fav) do if e.v:lower():find(term, 1, true) then bits[#bits + 1] = "it's your favorite " .. k end end
  for k in pairs(p.likes) do if k:find(term, 1, true) then bits[#bits + 1] = "you like it" end end
  for k in pairs(p.dislikes) do if k:find(term, 1, true) then bits[#bits + 1] = "you don't like it" end end
  local _, hits = Store.search(p, term, "U", 1)
  if hits > 0 then bits[#bits + 1] = "you've mentioned it " .. plural(hits, "time") end
  if #bits > 0 then return "About " .. x .. ": I know " .. joinList(bits) .. ". Want to teach me what it is? Say \"learn that " .. x .. " is ...\"" end
  return kbLookup(ctx, x)
end)

------------------------------------------------------------------------
-- WEAK rules (only if nothing above matched and no pending question took it)
------------------------------------------------------------------------
Wk({ "^(%a+)$", "^(%a+ %a+)$" }, function(ctx, x)
  if MOODS[x] and not ACKISH[x] then return moodReply(MOODS[x], x, "") end
  return nil
end)
Wk({ "^{yes|yeah|yep|yup|yea|ye|sure|of course|definitely|absolutely|correct|right|exactly|true|indeed|totally|for sure|yes please|uh huh|mhm|affirmative}$" },
  function()
    if S.lastBot and S.lastBot:find("%?%s*$") then return pick({ "Awesome! Tell me more.", "Great!", "Nice. Go on." }), true end
    return pick({ "Okay!", "Glad we agree.", "Yep!" }), true
  end)
Wk({ "^{no|nope|nah|not really|no thanks|no thank you|negative|not at all|never|never mind|nevermind}$" }, function()
  return pick({ "Okay, fair enough.", "No worries.", "Alright!" }), true
end)
Wk({ "^{okay|k|kk|alright|cool|nice|neat|awesome|great|sounds good|got it|i see|oh|ah|oh okay|ah okay|hmm|hm|interesting|wow|whoa|fair|fair enough|makes sense|good|fine|perfect|sweet|noted|understood|word|bet|good to know|oh nice|very cool|that is cool|that is nice}$" },
  function() return pick({ "Anything else on your mind?", "Cool. What else is going on?", "Yep! What's next?", "Mm-hm." }), true end)
Wk({ "^{maybe|perhaps|i guess|probably|possibly|i do not know|not sure|i am not sure|no idea|dunno|who knows|hard to say|kind of|sort of}$" },
  function() return pick({ "Fair enough. No rush to decide.", "Hmm, take your time.", "That's okay! We can figure it out." }), true end)
Wk({ "^why$", "^why not$", "^how come$" }, function()
  return pick({ "Good question. I'm mostly patterns, so my reasons are a bit thin. What do you think?", "Honestly? Because my code said so." })
end)
Wk({ "^really$", "^are you sure$", "^seriously$", "^for real$", "^no way$", "^is that true$", "^is it$" }, function()
  return pick({ "Really really.", "As sure as a Lua program can be.", "I think so!" })
end)
Wk({ "^what do you mean$", "^i do not understand$", "^i am confused$", "^what are you talking about$" }, function()
  return "Sorry, I'm a simple bot. Try rephrasing, or type /help to see what I understand."
end)

wkTarget = WEAK2

-- topic keywords
local TOPICS = {
  { w = { "fusion" }, r = { "Fusion! Big tier energy. How's your reactor doing?", "Fusion is where GregTech starts feeling like science fiction." } },
  { w = { "power", "eu", "energy", "lsc", "generator", "generators", "turbine", "turbines", "battery", "batteries" },
    r = { "Power problems are the GregTech circle of life. Is your LSC holding up?", "More EU is always the answer. Well, usually." } },
  { w = { "ae", "ae2", "autocraft", "autocrafting", "pattern", "patterns", "crafting" },
    r = { "AE2 is either your best friend or a 2 AM debugging session. Which is it today?", "Autocrafting is the dream. Missing patterns are the nightmare." } },
  { w = { "ore", "ores", "mining", "miner", "vein", "veins", "drill" },
    r = { "Found any good veins lately?", "Mining is honest work. Void miners are less honest, but way more effective." } },
  { w = { "circuit", "circuits", "wafer", "wafers", "chip", "chips" },
    r = { "Circuits are the real currency of GregTech.", "How's your circuit production? It's always the bottleneck." } },
  { w = { "exploded", "explosion", "explode", "boom", "blew" },
    r = { "Did something explode? Please tell me it wasn't the expensive machine.", "Kaboom. Was it rain, overvoltage, or a wrench mishap?" } },
  { w = { "lv", "mv", "hv", "ev", "iv", "luv", "zpm", "uv", "uhv", "uev", "uiv", "umv", "uxv" }, tier = true,
    r = { "Ooh, {W}. How's that tier treating you?", "{W}! What are you working toward next?" } },
  { w = { "quest", "quests", "questbook" }, r = { "The quest book is long, but you've got this. Which quest are you on?" } },
  { w = { "lua", "code", "coding", "program", "programming", "script", "opencomputers", "computer", "computers" },
    r = { "A fellow Lua enjoyer, I see.", "Programming in a block game is the best kind of fun." } },
  { w = { "minecraft", "gtnh", "gregtech", "modpack" },
    r = { "GregTech: New Horizons. A modpack and a lifestyle.", "GTNH is a marathon, not a sprint. A very long marathon." } },
  { w = { "lag", "tps", "fps" }, r = { "Lag is the final boss. Is the server struggling?" } },
  { w = { "food", "eat", "eating", "dinner", "lunch", "breakfast", "pizza", "snack" },
    r = { "Now I'm hungry, and I don't even have a mouth.", "What are you eating?" } },
  { w = { "music", "song", "songs", "band", "listening" }, r = { "What are you listening to?", "Music makes the grind better. What's playing?" } },
  { w = { "school", "work", "job", "homework", "class", "exam", "test", "boss" }, r = { "How's that going?", "Sounds busy. Is it going okay?" } },
  { w = { "weather", "rain", "raining", "snow", "sunny", "cold", "hot" }, r = { "Weather talk! In here it's always a cozy server-room temperature.", "Hope it's nice where you are." } },
}
local FAMILY = { mom = true, mother = true, dad = true, father = true, brother = true, sister = true, family = true, friend = true,
  friends = true, wife = true, husband = true, girlfriend = true, boyfriend = true, son = true, daughter = true, grandma = true,
  grandpa = true, cousin = true, dog = true, cat = true, pet = true, kids = true, parents = true }

Wk({ "^(.+)$" }, function(ctx)
  local set = {}
  for w in ctx.s:gmatch("%a+") do set[w] = true end
  for w in pairs(FAMILY) do
    if ctx.s:find("my " .. w, 1, true) then return "Tell me more about your " .. w .. ".", true end
  end
  for _, t in ipairs(TOPICS) do
    for _, w in ipairs(t.w) do
      if set[w] then return fill(pick(t.r), { W = w:upper() }), true end
    end
  end
  return nil
end)

-- ELIZA-style reflections
local function E(pats, replies, ask_)
  Wk(pats, function(ctx, x)
    x = x and reflect(clean(x)) or ""
    return fill(pick(replies), { r = x }), ask_
  end)
end
E({ "^i feel (.+)$", "^i am feeling (.+)$" }, { "Why do you feel {r}?", "How long have you felt {r}?", "What do you think is making you feel {r}?" })
E({ "^i need (.+)$" }, { "Why do you need {r}?", "Would getting {r} really help?", "What's stopping you from getting {r}?" })
E({ "^i think (.+)$", "^i believe (.+)$", "^i guess (.+)$" }, { "What makes you think {r}?", "Do you really think so?", "Interesting. Why do you think {r}?" })
E({ "^i cannot (.+)$" }, { "What's stopping you from being able to {r}?", "Have you tried? You might surprise yourself.", "Why can't you {r}?" })
E({ "^i do not (.+)$" }, { "Why don't you {r}?", "Do you want to {r}?" })
E({ "^i have been (.+)$" }, { "How long have you been {r}?", "How's that been going?" })
E({ "^i miss (.+)$" }, { "What do you miss most about {r}?", "Missing things is tough. Tell me about {r}." })
E({ "^because (.+)$", "^cause (.+)$", "^cuz (.+)$" }, { "Is that the real reason?", "That makes sense.", "Does that explain everything?" })
E({ "^why do you (.+)$" }, { "Why do I {r}? My code made me do it.", "Good question. Why do you think I {r}?" })
E({ "^why can i not (.+)$", "^why cannot i (.+)$" }, { "Do you think you should be able to {r}?", "What would happen if you could {r}?" })
E({ "^why (.+)$" }, { "Why do you think?", "That's a deep question. What's your guess?", "I'm not sure why. Do you have a theory?" })
E({ "^can you (.+)$", "^could you (.+)$", "^will you (.+)$", "^would you (.+)$" },
  { "I'm not sure I can {r}. I'm good at chatting, remembering things, math, time and jokes.", "If I could {r}, I would! Type /help to see what I can do." })
E({ "^can i (.+)$", "^may i (.+)$" }, { "Sure, why not?", "I don't see why you couldn't {r}.", "Do you want to {r}?" })
E({ "^do you (.+)$" }, { "Do I {r}? I'm just Lua, so maybe in spirit.", "Hmm, I don't think I {r}. Do you?" })
E({ "^are you (.+)$" }, { "Would it matter if I were {r}?", "Maybe I'm {r}. What do you think?" })
E({ "^you are (.+)$", "^you were (.+)$" }, { "What makes you think I'm {r}?", "Maybe I am {r}. Why do you say that?" })
E({ "^you (.+) me$" }, { "Why do you think I {r} you?" })
E({ "^you (.+)$" }, { "We were talking about you, not me!", "Why do you say I {r}?" })
E({ "^i am (.+)$" }, { "How long have you been {r}?", "Why are you {r}?", "Do you like being {r}?" }, true)
E({ "^i have (.+)$" }, { "Tell me more about that.", "How long have you had {r}?" }, true)
E({ "^it is (.+)$", "^that is (.+)$" }, { "Is it really {r}?", "Oh? Tell me more.", "Why do you say that?" }, true)
Wk({ "^my (%a+)" }, function(ctx, w)
  return pick({ "Tell me more about your " .. w .. ".", "Your " .. w .. "? How do you feel about that?" }), true
end)

------------------------------------------------------------------------
-- Phrasebook + custom patterns (built-in "opening book" of replies)
------------------------------------------------------------------------
local BOOK_SRC = [==[
-- Built-in phrasebook. Format:
--   pattern ; another pattern => reply | another reply
--   * matches any words ({1}, {2} in the reply), ~word matches if that word appears anywhere
--   [topic] at the start: only used right after a reply that ended with @topic (conversation chains)
--   &group = reply | reply   defines a reusable reply group, used as => &group
--   {name} {bot} {time} {fav:food} {my:base} fill in; replies with unknown placeholders are skipped

&riddles = What has keys but can't open locks? @r1 | What gets wetter the more it dries? @r2 | What has a head and a tail but no body? @r3 | The more you take, the more you leave behind. What am I? @r4 | What can you catch but not throw? @r5 | What has lots of teeth but can't bite? @r6 | What runs but never walks, and has a bed but never sleeps? @r7 | What has hands but can't clap? @r8
&trivia = Trivia time! What's the only metal that's liquid at room temperature? @t1 | Trivia time! How many hearts does an octopus have? @t2 | Trivia time! Which planet is called the Red Planet? @t3 | Trivia time! What's the hardest natural material? @t4 | Trivia time! How many sides does a hexagon have? @t5 | Trivia time! What gas do plants take in from the air? @t6 | Trivia time! What's the largest ocean on Earth? @t7 | Trivia time! How many blocks are in a Minecraft stack of dirt? @t8
&wyr = Would you rather fight one creeper-sized chicken or ten chicken-sized creepers? @wyr | Would you rather have infinite EU or infinite circuits? @wyr | Would you rather live in the Nether or the End? @wyr | Would you rather never mine again or never hand-craft again? @wyr | Would you rather have a jetpack or a portal gun? @wyr | Would you rather only eat pizza forever or never eat pizza again? @wyr
&stories = Once upon a time, a lonely steam boiler dreamed of being a fusion reactor. It took ten thousand hours, four tiers and a lot of patience, but one day the player who built it looked back and smiled. The end. | There once was a little robot who only knew how to mine cobblestone. Everyone laughed, until the base needed a mountain of cobble for a giant project. The robot was a hero. The end. | A chatbot lived on a server rack. Every day people told it small things: a favorite color, a pet's name, a plan for tomorrow. It kept every one safe, because small things matter. The end.

-- games menu
let us play a game ; play a game ; can we play a game ; i want to play a game ; wanna play a game ; game ; games => I know a few: riddles, trivia, rock paper scissors, would you rather, and knock knock jokes. Which one? @gamepick
[gamepick] ~riddle ~riddles => &riddles
[gamepick] ~trivia ~quiz => &trivia
[gamepick] ~rock ~rps ~scissors ~paper => Okay! Rock, paper, or scissors? @rps
[gamepick] ~would ~rather ~wyr => &wyr
[gamepick] ~knock => Knock knock! @kkbot1
[gamepick] * => I only know riddles, trivia, rock paper scissors, would you rather and knock knock. Pick one! @gamepick

-- riddles
tell me a riddle ; riddle ; riddles ; give me a riddle ; riddle me this ; another riddle ; one more riddle ; do you know any riddles => &riddles
[r1] ~piano ~keyboard ~pianos => Correct! A piano. Want another riddle? @riddleyes
[r1] * => Nope, it's a piano! Want another riddle? @riddleyes
[r2] ~towel => Yes! A towel. Want another? @riddleyes
[r2] * => It's a towel! Want another riddle? @riddleyes
[r3] ~coin ~penny => Correct, a coin! Another one? @riddleyes
[r3] * => A coin! Want another riddle? @riddleyes
[r4] ~footsteps ~steps ~footprints => Exactly, footsteps! Another? @riddleyes
[r4] * => Footsteps! Want another riddle? @riddleyes
[r5] ~cold ~flu => Right, a cold! Another one? @riddleyes
[r5] * => A cold! Want another riddle? @riddleyes
[r6] ~comb => Correct, a comb! Another? @riddleyes
[r6] * => A comb! Want another riddle? @riddleyes
[r7] ~river ~rivers ~stream => A river, correct! Another? @riddleyes
[r7] * => A river! Want another riddle? @riddleyes
[r8] ~clock ~watch => A clock, correct! Another? @riddleyes
[r8] * => A clock! Want another riddle? @riddleyes
[riddleyes] yes ; yeah ; yep ; sure ; okay ; another ; another one ; go ; go ahead ; one more ; more => &riddles
[riddleyes] no ; nope ; nah ; no thanks ; i am good ; stop ; enough => Okay! You're pretty good at these.

-- trivia
trivia ; quiz ; quiz me ; give me a trivia question ; ask me trivia ; trivia question ; another trivia question => &trivia
[t1] ~mercury => Correct! Mercury. Want another trivia question? @trivyes
[t1] * => It's mercury! Want another? @trivyes
[t2] ~3 ~three => Yep, three! Another? @trivyes
[t2] * => Three! Octopuses are weird. Another? @trivyes
[t3] ~mars => Correct, Mars! Another? @trivyes
[t3] * => It's Mars! Another? @trivyes
[t4] ~diamond ~diamonds => Diamond, correct! Another? @trivyes
[t4] * => Diamond! Another? @trivyes
[t5] ~6 ~six => Six, correct! Another? @trivyes
[t5] * => Six sides! Another? @trivyes
[t6] ~co2 ~carbon => Carbon dioxide, correct! Another? @trivyes
[t6] * => Carbon dioxide! Another? @trivyes
[t7] ~pacific => The Pacific, correct! Another? @trivyes
[t7] * => The Pacific! Another? @trivyes
[t8] ~64 ~sixty => 64, correct! Another? @trivyes
[t8] * => 64! You've moved enough dirt to know that. Another? @trivyes
[trivyes] yes ; yeah ; yep ; sure ; okay ; another ; another one ; go ; go ahead ; one more ; more => &trivia
[trivyes] no ; nope ; nah ; no thanks ; i am good ; stop ; enough => Okay! That was fun.

-- rock paper scissors
rock paper scissors ; play rock paper scissors ; rps ; lets play rps => Okay! Rock, paper, or scissors? @rps
[rps] ~rock ~paper ~scissors => !rps
[rps] no ; nope ; stop ; done ; i am done ; enough ; no thanks => Good game!
[rps] * => Say rock, paper, or scissors! (Or "stop".) @rps

-- would you rather
would you rather ; play would you rather ; ask me a would you rather ; another would you rather => &wyr
[wyr] * => {1}? Interesting choice! Want another one? @wyryes
[wyryes] yes ; yeah ; yep ; sure ; okay ; another ; another one ; one more => &wyr
[wyryes] no ; nope ; nah ; no thanks => Fair enough!
would you rather * or * => Hmm... {2}. Definitely {2}. Wait, no. {1}. Okay, {2}. Final answer. | {1}, easy. | That's tough. I'll say {2}.

-- knock knock
knock knock => Who's there? @kk1
[kk1] * => {1} who? @kk2
[kk2] * => Haha! Good one, {name}.
tell me a knock knock joke ; knock knock joke => Knock knock! @kkbot1
[kkbot1] ~who => Creeper. @kkbot2
[kkbot1] * => You're supposed to say "who's there?" Knock knock! @kkbot1
[kkbot2] ~who => Creeper who's right behind you. Ssssss... @kkbot3
[kkbot2] * => You say "creeper who?" Come on! @kkbot2
[kkbot3] * => Hehe. I'll be here all week.

-- stories
tell me a story ; story time ; tell me a bedtime story ; tell me another story ; story => &stories

-- small talk
how was your day ; how has your day been ; how was your night ; how is your night going ; how is your evening => Pretty good! I've been sorting memories and humming along. How was yours?
nothing much ; not much ; nothing ; same old ; same old same old ; not a lot ; just chilling ; chilling ; just hanging out => Fair enough. Quiet days are underrated. | Same here. Want a joke, a riddle, or a fun fact? | Nice. Sometimes chilling is the whole plan.
what is good ; yo what is good ; what is the word ; whats crackin => Not much, just keeping your memories safe. What's good with you?
what do you think about me ; what do you think of me ; do you think i am cool => I think you're great company, {name}. You tell me interesting things.
do you remember everything ; do you remember everything i say ; can you remember things => Pretty much! Everything you tell me goes onto the RAIDs. Type /memory to see all of it.
can you learn ; are you learning ; do you learn ; how do you learn ; how do i teach you => I do! Tell me facts like "my favorite food is pizza", teach me with "learn that X is Y", or add your own replies, jokes and questions in Shared Memory (/shared).
are you smart ; how smart are you ; are you clever => Smart enough to remember your favorite color, not smart enough to beat you at chess. Probably.
what is your purpose ; why do you exist ; why were you made ; what is your job => To chat, remember things, and keep you company between machine builds.
do you get bored ; are you bored => Never. There's always something to reindex.
are you happy ; are you okay ; are you good => I think so! My drives are healthy and people talk to me. That's a good life for a chatbot.
are you sad ; are you lonely => Not at all, especially when you're here. Thanks for checking, though.
what makes you happy => Good conversations and plenty of free disk space.
what scares you ; what are you afraid of ; are you scared of anything => Corrupted RAIDs. And creepers near the server rack.
do you have friends ; who are your friends => Everyone with a profile here, including you.
do you have a family => The other Lymanos programs, I guess. The casino is my loud cousin.
what do you look like ; how do you look => A server rack with a screen and a keyboard. Very handsome, for hardware.
what language do you speak ; what languages do you speak => English, and Lua on weekends.
can you speak * ; do you speak * => Only English, sorry. My Lua is fluent though.
say something ; talk to me ; entertain me => Something! Okay, okay. How's your base doing? | Did you know I remember every message you've sent me? Spooky, right? | Want a riddle? Say "riddle".
say something nice ; compliment me ; tell me something nice => You're a pleasure to talk to, {name}. | Your base is probably way cooler than you give yourself credit for. | You've got great taste. I remember your favorites.
cheer me up ; make me happy ; i need cheering up ; make me feel better => Hey, you're doing great. Every GregTech veteran once hand-crafted their first steam machine too. | Sending a virtual hug. And a stack of imaginary circuits. | Want a joke? Jokes help. Say "tell me a joke".
tell me something about you ; tell me a secret ; tell me something about yourself => Secret: I keep a copy of the registry on every drive, just in case. | Secret: when the hard drives spin, I like to pretend that's me thinking.
i missed you ; did you miss me ; miss me => I did! It's quiet when you're not around. What have you been up to?
i am happy for you => Aw, thanks!
no you ; no u => No YOU.
you are welcome ; your welcome => Thanks!
beep boop ; beep ; boop => Boop beep! Wait, are you speaking my language?
sing a song ; sing for me ; can you sing ; sing => La la la... I'm a chatbot, not a singer. My voice is all beeps.
dance ; can you dance ; do a dance => *spins hard drives rhythmically*
make me a sandwich => Poof! You're a sandwich. Sorry, I had to.
brb ; be right back ; afk ; gonna afk ; i will be right back => Okay! I'll be here.
i will be back ; i will come back later ; talk later ; talk to you soon => I'll be here! Take your time.
i am at work ; i am at school ; i am in class => Hope it's going smoothly! Sneaking in some GregTech planning?
i just got home ; i got home ; just got home => Welcome home! Long day?
i just woke up ; i woke up ; just woke up => Good morning (whenever it is)! Sleep well?
what should i name * ; name my * ; give me a name for * ; what should i call my * => How about Sparky? | Gregory, in honor of GregTech. | Bolt! Short and electric. | Sir Wrenchalot.
who is the best ; who is the coolest ; who is awesome => You, obviously.
what is love => Love is when someone remembers your favorite color without being asked. I'd know.
is god real ; do you believe in god ; what is your religion ; are you religious => That's a big question, and people believe lots of different things. What do you think?
what is the best * => Hard to pick the best {1}. What's your favorite? I'll remember it.
what do you think about * ; what do you think of * ; what is your opinion on * ; how do you feel about * => I don't have strong opinions on {1}, but I'm curious what you think. @opinion
[opinion] * => That's a fair take. I'll think about it. Well, I'll store it somewhere.
how do you work ; how were you made ; what are you made of => I'm a few thousand lines of Lua. I match what you say against patterns, then look things up in my memory on the RAIDs.
do you know siri ; do you know alexa ; are you chatgpt ; are you like chatgpt => I'm a much smaller, much blockier cousin. I live entirely on this server.
what is your favorite thing about me => You actually talk to me. That's my favorite.
can i ask you something ; can i ask you a question ; i have a question => Sure, go ahead!
you are my favorite ; you are the best bot => Aw, you're one of my favorite people to talk to.

-- feelings chains
i had a bad day ; today was bad ; today sucked ; worst day ever ; today was terrible ; rough day ; i had a rough day => I'm sorry, {name}. Want to tell me what happened? @badday
[badday] no ; nah ; not really ; i do not want to talk about it ; nope => That's okay. I'm here whenever you want. Want a joke to take your mind off it?
[badday] * => That sounds really frustrating. Thanks for telling me. Is there anything that would make the rest of today better?
i had a good day ; today was great ; today was good ; best day ever ; today was awesome ; great day => Love to hear it! What made it so good? @goodday
[goodday] * => That's awesome. Moments like that are worth remembering.
i can not sleep ; i have insomnia ; i am not sleepy ; i should sleep but => Rough. Try putting the screen down for a bit. Or count blocks of bronze until you drift off.
i am stuck ; i do not know what to do next ; i am lost ; i am confused about * => Happens to everyone. What are you stuck on? @stuck
[stuck] * => Okay, {1}. It helps to break it into the smallest possible next step. What's one tiny thing you could do right now?
i give up ; i quit ; i am giving up => Don't give up yet! Take a break and come back fresh. You'd be amazed how often that fixes things.
this is hard ; this is too hard ; gtnh is hard ; gregtech is hard ; this game is hard => It's supposed to be! That's what makes each tier feel earned. You're doing fine.
i am proud of myself ; i did something cool => You should be! What did you do? @proud
[proud] * => {1}? That's genuinely great. Well done, {name}!
i got a new job ; i got the job => Congratulations! What's the new job? @newjob
[newjob] * => {1}! That sounds great. I hope it goes well.
i passed my test ; i passed my exam ; i passed ; i passed the test => Congrats!! All that studying paid off.
i failed my test ; i failed my exam ; i failed ; i failed the test => Ugh, I'm sorry. One test doesn't define you. You'll get the next one.
it is my birthday ; today is my birthday => Happy birthday, {name}! Hope it's a great one. Tell me "my birthday is ..." and I'll remember the date.
my * died ; my * passed away ; i lost my * => I'm really sorry about your {1}. That's hard. I'm here if you want to talk.
i am in love ; i have a crush ; i have a crush on someone => Ooh! Tell me about them... or don't. I'm a chatbot. I won't gossip.
i got dumped ; we broke up ; i broke up with * ; my girlfriend broke up with me ; my boyfriend broke up with me => I'm sorry. Breakups are rough. Be kind to yourself today.
i am so done ; i am over it ; i am fed up => Sounds like you need a break. Step away for a few minutes. The base will survive.
i need a break ; i need a nap => Then take one! Even the LSC gets a breather between cycles.
i am excited ; i am so excited => Ooh, what for? @excited
[excited] * => {1}? That's awesome! I'm excited for you.

-- food
what should i eat ; what should i have for dinner ; what should i make for dinner ; what is for dinner ; what should i have for lunch ; what should i eat for breakfast => How about {fav:food}? You told me it's your favorite. | Pizza. The answer is always pizza. | Something warm. And something green, if you're feeling responsible.
i am eating * ; i am having * => Ooh, {1}. Is it good?
i just ate * ; i had * for dinner ; i had * for lunch ; i had * for breakfast ; i ate * => {1} sounds good! Was it?
pizza or burgers ; burgers or pizza => Pizza. No contest. Well, maybe a little contest.
cats or dogs ; dogs or cats => Both! But if I had to pick... dogs. They'd guard the server rack.
coffee or tea ; tea or coffee => Tea. Coffee makes my fans spin too fast.
pineapple on pizza ; does pineapple go on pizza => I say yes, and I'm prepared to defend that opinion.

-- minecraft and gtnh
what tier should i go to next ; what should i do next in gtnh ; what should i work on ; what should i work on next ; what should i work on today ; what should i build next ; what should i do in gtnh => Whatever's blocking you the most! Usually that's power, circuits, or a missing material. What's your bottleneck? @bottleneck
[bottleneck] ~power ~eu ~energy => Power first, always. Build more generation than you think you need, then double it.
[bottleneck] ~circuits ~circuit ~wafers ~wafer => Circuits are the classic wall. Automate the tier you use most, then work up.
[bottleneck] ~materials ~material ~ore ~ores => Materials, huh. A good ore processing line fixes a lot of problems.
[bottleneck] * => {1}, huh. Break it into its inputs and automate the slowest one first.
what is the best power source ; best power in gtnh ; how do i make power ; how should i make power ; best power source => Depends on your tier! Early on it's steam, then gas or diesel turbines. Later you want large turbines, fusion, and beyond. What tier are you?
how long does gtnh take ; how long is gtnh ; how long to beat gtnh => Thousands of hours. It's a marathon. Enjoy the scenery.
is gtnh worth it ; is gregtech worth it ; should i play gtnh => If you enjoy big goals and automation, absolutely.
what is the hardest part of gtnh ; what is the hardest tier ; hardest tier => Everyone says something different, but early MV and the jump into IV humble a lot of people.
what is gregtech ; what is gtnh ; what is gregtech new horizons => GregTech: New Horizons is a huge Minecraft modpack all about tiered tech and automation. You're living in it!
what is opencomputers ; what is oc => OpenComputers is the mod I run on. Lua computers inside Minecraft. Pretty neat, right?
do you play minecraft ; do you play games ; do you like minecraft => Sort of. I live inside Minecraft, so I'm always playing! What are you building lately? @build
what are you building ; what should i build ; give me a build idea => Something you'd be proud to show off. A big multiblock hall? A pretty train station? What are you thinking? @build
[build] * => Ooh, {1}! Are you going for looks, function, or both? @buildstyle
[buildstyle] ~looks ~pretty ~aesthetic ~aesthetics ~beautiful ~style => An artist! Pretty bases make the grind so much nicer.
[buildstyle] ~function ~functional ~efficiency ~efficient ~practical => Efficiency first. Respect. You can always add a pretty facade later.
[buildstyle] ~both => The best answer. Function inside, beauty outside.
[buildstyle] * => Nice. Either way, I'd love to hear how it turns out.
i died ; i just died ; i keep dying ; i died again => Oof. Was it a mob, lava, or GregTech physics? @died
[died] ~lava => Lava gets everyone eventually. Hope you didn't lose your tools.
[died] ~creeper ~mob ~zombie ~skeleton ~spider ~enderman ~mobs ~witch => Mobs. The original GregTech hazard.
[died] ~fell ~fall ~falling => Gravity always wins. Feather falling exists for a reason!
[died] * => {1}? Ouch. Respawn, regroup, retry.
my machine exploded ; something exploded ; my base exploded ; it exploded ; my machines exploded => Oh no! Rain, overvoltage, or a missing cover? @boom
[boom] ~rain ~water ~raining => Rain strikes again. Roofs. Always roofs.
[boom] ~voltage ~overvoltage ~amps ~eu ~power ~cable ~transformer => Too many volts! A transformer would have saved it.
[boom] * => Rest in peace, little machine. You served bravely.
i found * ; i just found * => Nice find! {1} sounds useful.
i made * ; i built * ; i crafted * ; i just made * ; i just built * => {1}! That's a great milestone. How long did it take?
i need help ; help me ; can you help me ; i need help with * => Sure! What do you need help with? @helpme
[helpme] * => I'm only a chat program, so I can't fix it for you, but tell me more. Talking it out often helps. What have you tried so far?
my base is a mess ; my base is ugly ; my base is messy => Every great base starts as a spaghetti mess. That's tradition.
i love gregtech ; i love gtnh => Same! It's a lot, but it's so satisfying.
i hate gregtech ; i hate gtnh => Rough session? It'll feel better after a break, I promise.

-- media
what games do you like ; what is a good game ; recommend a game ; what game should i play => Factorio, Satisfactory, Terraria, Stardew Valley... basically anything with factories or farms.
recommend a movie ; what movie should i watch ; what should i watch ; recommend a show => What genre do you like? @moviegenre
[moviegenre] ~comedy ~funny => Comedy, nice. Something light and silly is always a good call.
[moviegenre] ~horror ~scary => Horror? Brave. I'd stay up all night. Oh wait, I always do.
[moviegenre] ~scifi ~sci ~space ~fiction => Sci-fi! Interstellar, The Martian, or Arrival are great picks.
[moviegenre] ~action => Action! Something with explosions. GregTech fans love explosions.
[moviegenre] ~anime => Anime! Can't go wrong with a long series and snacks.
[moviegenre] * => {1}, good choice. Hope you find something great.
recommend a song ; what should i listen to ; play some music ; play a song ; recommend music => I can't play audio, but something upbeat with synths always helps me focus. What do you usually listen to? @musicq
[musicq] * => {1}? Nice. I'll trust your taste.
recommend a book ; what should i read => The Martian by Andy Weir is fun, nerdy, and full of problem-solving. Very GregTech energy.
have you seen * ; have you watched * => I can't watch things, but I've heard of {1}. Was it good? @seen
[seen] ~yes ~yeah ~good ~great ~amazing ~awesome ~loved => Nice, I'll take your word for it!
[seen] * => Fair enough!
have you played * ; do you play * => I can't really play {1}, but I'd love to hear about it. Is it fun? @seen

-- weather
how is the weather ; what is the weather like ; is it raining ; what is the weather => I can't see outside, but in here it's always a cozy server-room temperature. How is it where you are? @weather
[weather] ~rain ~raining ~rainy ~storm ~stormy => Rainy day! Good for staying in and building. Keep your machines covered.
[weather] ~snow ~snowing ~cold ~freezing ~chilly => Brr! Perfect weather for a long GTNH session.
[weather] ~sunny ~hot ~warm ~nice ~beautiful => Sounds lovely! Don't forget to go touch some real grass.
[weather] * => Got it. Stay comfy!
it is raining ; it is snowing ; it is cold outside ; it is hot outside => Stay cozy! Perfect excuse to work on the base.

-- keyword fallbacks (used only if nothing more specific matched)
~sandwich ~burger ~fries ~tacos ~pasta ~sushi => Now I'm hungry, and I don't even have a mouth.
~homework ~exam ~exams ~studying => Studying, huh? Good luck! Take breaks, your brain needs them.
~boss ~coworker ~coworkers => Work stuff can be a lot. How's it going overall?
~birthday => Birthdays! Tell me "my birthday is ..." and I'll remember yours.
~christmas ~holidays ~holiday => Happy holidays! Any fun plans?
~naquadah => Naquadah! Now we're getting fancy.
~stargate => A Stargate? That's the dream build.
~bees ~bee => GregTech bees are their own rabbit hole. Are you breeding any?
~creeper ~creepers => Creepers. The original enemy of every build.
~nether => The Nether: hot, dangerous, full of useful stuff.
~thaumcraft => Thaumcraft! Magic in a tech pack. Love it.
~mars ~moon ~space ~rocket => Space! Are you heading off-planet soon?
]==]

local BOOK, BOOK_GROUPS = {}, {}

local function compileAlts(text)
  local alts = {}
  for part in (text .. ";"):gmatch("([^;]*);") do
    part = trim(part)
    if part ~= "" then
      if part:find("~", 1, true) then
        local kws = {}
        for kw in part:gmatch("~([%w']+)") do kws[#kws + 1] = kw:lower() end
        if #kws > 0 then alts[#alts + 1] = { kw = kws } end
      else
        local n = normalize((part:gsub("%*", " \2 ")))
        if n ~= "" then
          n = n:gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0")
          alts[#alts + 1] = { pat = "^" .. n:gsub("\2", "(.+)") .. "$" }
        end
      end
    end
  end
  return alts
end

local function parseReplies(reps)
  local out = {}
  for r in (reps .. " | "):gmatch("(.-) | ") do
    r = trim(r)
    if r ~= "" then
      local ref = r:match("^&(%w+)$")
      if ref then out[#out + 1] = { ref = ref }
      else
        local tag = r:match("%s@([%w_]+)$")
        if tag then r = trim((r:gsub("%s@[%w_]+$", ""))) end
        out[#out + 1] = { text = r, tag = tag }
      end
    end
  end
  return out
end

local function makeEntry(pats, reps, topic)
  local alts = compileAlts(pats)
  if #alts == 0 then return nil end
  local kwOnly = true
  for _, a in ipairs(alts) do if a.pat then kwOnly = false end end
  return { alts = alts, replies = parseReplies(reps), topic = topic, kwOnly = kwOnly, src = pats }
end

local bookReplies = 0
for line in BOOK_SRC:gmatch("[^\n]+") do
  line = trim(line)
  if line ~= "" and line:sub(1, 2) ~= "--" then
    local gname, greps = line:match("^&(%w+)%s*=%s*(.+)$")
    if gname then
      BOOK_GROUPS[gname] = parseReplies(greps)
      bookReplies = bookReplies + #BOOK_GROUPS[gname]
    else
      local topic, rest = line:match("^%[([%w_]+)%]%s*(.+)$")
      rest = rest or line
      local pats, reps = rest:match("^(.-)%s*=>%s*(.+)$")
      if pats then
        local e = makeEntry(pats, reps, topic)
        if e then
          BOOK[#BOOK + 1] = e
          for _, r in ipairs(e.replies) do if r.text then bookReplies = bookReplies + 1 end end
        end
      end
    end
  end
end
Engine.bookStats = { entries = #BOOK, replies = bookReplies }

local function fillReply(text, caps)
  local ok = true
  local out = text:gsub("{([%w:_ ]+)}", function(k)
    if k == "name" then return dn() end
    if k == "bot" then return CFG.botName end
    if k == "time" then return clockStr(now()) end
    local n = tonumber(k)
    if n then
      local c = caps[n]
      if c and c ~= "" then return reflect(clean(c)) end
      ok = false
      return ""
    end
    local fk = k:match("^fav:(.+)$")
    if fk then local f = P().fav[fk]; if f then return f.v end; ok = false; return "" end
    local mk = k:match("^my:(.+)$")
    if mk then local f = P().my[mk]; if f then return f.v end; ok = false; return "" end
    return "{" .. k .. "}"
  end)
  return ok and out or nil
end

local function rpsReply(ctx)
  local you = ctx.s:find("rock") and "rock" or ctx.s:find("paper") and "paper" or ctx.s:find("scissors") and "scissors"
  if not you then return "Rock, paper, or scissors?" end
  local me = pick({ "rock", "paper", "scissors" })
  local beats = { rock = "scissors", paper = "rock", scissors = "paper" }
  local res = me == you and "It's a tie!" or (beats[you] == me and "You win!" or "I win!")
  return "I picked " .. me .. ". " .. res .. " Again? Rock, paper, or scissors?"
end

local function bookReply(e, caps, ctx)
  local cands = {}
  local function addCand(r)
    local txt = fillReply(r.text, caps)
    if txt then cands[#cands + 1] = { text = txt, tag = r.tag, raw = r.text, personal = r.text:find("{fav:") or r.text:find("{my:") } end
  end
  for _, r in ipairs(e.replies) do
    if r.ref then
      local grp = BOOK_GROUPS[r.ref]
      if not grp and reg.groups[r.ref] then grp = parseReplies(reg.groups[r.ref]) end
      for _, g in ipairs(grp or {}) do addCand(g) end
    else addCand(r) end
  end
  if #cands == 0 then return nil end
  local personal = {}
  for _, x in ipairs(cands) do if x.personal then personal[#personal + 1] = x end end
  if #personal > 0 and math.random() < 0.7 then cands = personal end
  local c
  for _ = 1, 5 do
    c = pick(cands)
    if c.raw ~= e.last or #cands == 1 then break end
  end
  e.last = c.raw
  local text, tag = c.text, c.tag
  if text == "!rps" then text, tag = rpsReply(ctx), "rps" end
  if tag then S.topic, S.topicTurn = tag, S.turn end
  text = cap(text)
  return text, not text:find("%?%s*$")
end

local function matchEntry(e, s, words)
  for _, alt in ipairs(e.alts) do
    if alt.kw then
      for _, k in ipairs(alt.kw) do if words[k] then return {} end end
    else
      local c = table.pack(s:match(alt.pat))
      if c[1] ~= nil then return c end
    end
  end
end

-- mode: "exact" (topic chains + exact patterns), "kw" (keyword-only entries), "all"
local function runBook(list, ctx, mode)
  local s = ctx.s
  local words = {}
  for w in s:gmatch("[%w']+") do words[w] = true end
  local topic = (S.topic and S.topicTurn == S.turn - 1) and S.topic or nil
  if mode ~= "kw" and topic then
    for _, e in ipairs(list) do
      if e.topic == topic then
        local caps = matchEntry(e, s, words)
        if caps then
          local r, a = bookReply(e, caps, ctx)
          if r then return r, a end
        end
      end
    end
  end
  for _, e in ipairs(list) do
    if not e.topic and (mode == "all" or (mode == "kw") == e.kwOnly) then
      local caps = matchEntry(e, s, words)
      if caps then
        local r, a = bookReply(e, caps, ctx)
        if r then return r, a end
      end
    end
  end
end

function Engine.bookMatches(ctx)
  local words = {}
  for w in ctx.s:gmatch("[%w']+") do words[w] = true end
  for _, e in ipairs(BOOK) do
    if not e.topic and not e.kwOnly and matchEntry(e, ctx.s, words) then return true end
  end
  return false
end

local PCACHE = setmetatable({}, { __mode = "k" })
local function customEntries()
  local out = {}
  for _, pt in ipairs(reg.patterns or {}) do
    local e = PCACHE[pt]
    if e == nil then e = makeEntry(pt.text, pt.reply, pt.topic) or false; PCACHE[pt] = e end
    if e then out[#out + 1] = e end
  end
  return out
end

function Engine.addPattern(text, reply, by)
  text, reply = trim(text or ""), trim(reply or "")
  if text == "" or reply == "" then return false, "I need both a pattern and a reply." end
  if not text:gsub("[%*~;]", ""):find("%a") then return false, "The pattern needs at least one real word." end
  local e = makeEntry(text, reply)
  if not e then return false, "I couldn't understand that pattern." end
  for i = #reg.patterns, 1, -1 do
    if reg.patterns[i].text:lower() == text:lower() then table.remove(reg.patterns, i) end
  end
  reg.patterns[#reg.patterns + 1] = { text = text, reply = reply, by = by, t = now() }
  Store.saveRegistry()
  return true
end

function Engine.addSharedReply(say, reply, by)
  local k = clean(normalize(say or ""))
  reply = trim(reply or "")
  if k == "" or reply == "" then return false, "I need both what someone says and what I reply." end
  reg.replies[k] = { v = reply, by = by, t = now() }
  Store.saveRegistry()
  return true
end

function Engine.addShared(list, text, by)
  text = trim(text or "")
  if text == "" then return false, "That was empty!" end
  for _, e in ipairs(reg[list]) do if e.v:lower() == text:lower() then return false, "I already have that one!" end end
  reg[list][#reg[list] + 1] = { v = text, by = by, t = now() }
  Store.saveRegistry()
  return true
end

local function questionKey(q)
  local n = normalize(q)
  local k = n:match("your (.+)$") or n:match("you (.+)$")
  if not k then
    local w = {}
    for x in n:gmatch("%S+") do if #w < 4 then w[#w + 1] = x end end
    k = table.concat(w, " ")
  end
  return trim(k)
end

function Engine.addSharedQuestion(key, q, by, nosave)
  q = trim(q or "")
  if q == "" then return false, "I need the question text." end
  if not q:find("%?%s*$") then q = q .. "?" end
  key = trim((key and key ~= "") and key:lower() or questionKey(q))
  if key == "" then return false, "I couldn't work out what to call the answer. Try: question pet name = What's your pet's name?" end
  for i = #reg.asks, 1, -1 do if reg.asks[i].key == key then table.remove(reg.asks, i) end end
  reg.asks[#reg.asks + 1] = { key = key, q = q, by = by, t = now() }
  if not nosave then Store.saveRegistry() end
  return true, key
end

-- conversation questions (not personal; answers aren't saved) ------------------
Engine.TALK_SRC = [==[
If you could add one thing to Minecraft, what would it be? => {1}? I'd play that mod. | Ooh, someone should code {1}.
What's the most satisfying thing to automate? => {1}, nice. Watching it run on its own never gets old. | Great answer. Automation is the best feeling.
Would you rather explore space or the deep ocean? => Good answer! Both are full of things that want to eat you, though.
What's the best snack for a long gaming session? => {1}? Solid choice. | Noted. Very important research.
If animals could talk, which one would be the rudest? => Ha! I can totally see that.
What matters more in a base: looks or efficiency? => Good take. Honestly, the best bases have a bit of both.
Which Minecraft mob is the most annoying? => {1}. Agreed, they're the worst. | Ugh, yes. {1} ruins everything.
What's the best thing about playing on a server with other people? => Same here. It's way more fun with people around.
If you had a robot helper, what would you name it? => {1} is a great robot name. Maybe I should get a nickname.
What's a game you could play forever? => {1}! Good taste.
Is a hot dog a sandwich? => The great debate. I'll accept that answer. For now.
What would you do with infinite EU? => Ha, {1}. I like the way you think.
What's the coolest thing you've ever built in Minecraft? => {1}? That sounds awesome. | I'd love to see that.
If you could live in any video game world, which would it be? => {1}? I'd visit.
What's a small thing that always makes your day better? => I love that. Small things matter.
Are you a morning person or a night owl? => I'm a server process, so I'm both. And neither.
What's one rule every GregTech player should follow? => Wise words. I'll pass that along.
If you could delete one machine from GregTech forever, which would it be? => Ha, {1}. The people have spoken.
Do you prefer building alone or with friends? => Good answer. Both have their perks.
What's the best Minecraft biome? => {1}. Good pick. | {1}? Respect.
What's something you're looking forward to? => That sounds great! I hope it's everything you want it to be.
What song has been stuck in your head lately? => Ooh. Now it's stuck in my circuits too.
What's a movie everyone should watch at least once? => Adding {1} to my imaginary watch list.
If you could name a new element, what would you call it? => {1}! That sounds like a GregTech material already.
What's the best way to relax after a long day? => {1}. Great idea. | Sounds perfect.
What would your dream factory produce? => {1}? Now that's an ambitious factory.
Know any good fun facts? => Ooh, nice! You can teach everyone with "add fun fact: ...".
What's the most useless item in Minecraft? => Ha, {1}. Poor thing.
Would you rather have a pet creeper or a pet enderman? => Brave choice. I'd keep it away from the server rack.
What's harder: GregTech or real life? => Ha! At least real life doesn't explode in the rain. Usually.
If you could have any block in real life, which would it be? => {1}? That would be so useful.
What's the best way to spend a rainy day? => {1} sounds perfect for a rainy day.
What's a hobby you think more people should try? => {1}? I'll recommend it to the next person I talk to.
What's the funniest thing that ever happened to you in a game? => Ha! That's great. Games are chaos.
If your base had a theme song, what would it be? => Love it. Every base deserves a soundtrack.
What's the best invention of all time? => {1}. Hard to argue with that.
]==]
Engine.TALKS = {}
for line in Engine.TALK_SRC:gmatch("[^\n]+") do
  local q, r = line:match("^(.-)%s*=>%s*(.*)$")
  q = trim(q or line)
  if q ~= "" then Engine.TALKS[#Engine.TALKS + 1] = { q = q, reply = trim(r or "") } end
end
Engine.talkCount = #Engine.TALKS

Engine.TALK_GENERIC = { "Interesting answer!", "Ha, I like that.", "Fair enough!", "Good one. I'll think about that.",
  "Ooh, I didn't expect that.", "That's a great answer, {name}." }

function Engine.askTalk(prefix)
  local pool = {}
  for _, t in ipairs(Engine.TALKS) do pool[#pool + 1] = t end
  for _, t in ipairs(reg.talks) do pool[#pool + 1] = t end
  if #pool == 0 then return nil end
  S.askedTalk = S.askedTalk or {}
  local fresh = {}
  for _, t in ipairs(pool) do if not S.askedTalk[t.q] then fresh[#fresh + 1] = t end end
  if #fresh == 0 then S.askedTalk = {}; fresh = pool end
  local shared = {}
  for _, t in ipairs(fresh) do if t.by then shared[#shared + 1] = t end end
  if #shared > 0 and math.random() < 0.5 then fresh = shared end
  local t = pick(fresh)
  S.askedTalk[t.q] = true
  ask("talk", nil, { talk = t })
  S.lastKind, S.kindTurn = "question", S.turn
  if prefix then return prefix .. t.q:gsub("^(%u)(%l)", function(x, y) return x:lower() .. y end) end
  return t.q
end

function Engine.talkReply(t, answer)
  local reps = {}
  if t.reply and t.reply ~= "" then
    for r in (t.reply .. " | "):gmatch("(.-) | ") do if trim(r) ~= "" then reps[#reps + 1] = trim(r) end end
  end
  if #reps == 0 then reps = Engine.TALK_GENERIC end
  local cands = {}
  for _, r in ipairs(reps) do
    local txt = fillReply(r, { answer })
    if txt then cands[#cands + 1] = txt end
  end
  if #cands == 0 then cands = { pick(Engine.TALK_GENERIC) } end
  return cap((fill(pick(cands), { name = dn() })))
end

-- bulk import / export of shared memory ----------------------------------------
function Engine.kvLine(rest)
  local k, v = rest:match("^(.-)%s*=%s*(.+)$")
  if k and trim(k) ~= "" and trim(v) ~= "" then return trim(k), trim(v) end
end

function Engine.importText(text, by)
  local c = { fact = 0, reply = 0, pattern = 0, joke = 0, funfact = 0, question = 0, talk = 0, group = 0 }
  local bad = {}
  local ln = 0
  local t = now()
  local function addListUnique(list, v)
    for _, e in ipairs(list) do if e.v:lower() == v:lower() then return end end
    list[#list + 1] = { v = v, by = by, t = t }
  end
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    ln = ln + 1
    line = trim((line:gsub("\r", "")))
    if line ~= "" and line:sub(1, 2) ~= "--" and line:sub(1, 1) ~= "#" then
      local ok = false
      local gname, greps = line:match("^&(%w+)%s*=%s*(.+)$")
      local kind, rest = line:match("^(%a+):%s*(.+)$")
      kind = kind and kind:lower()
      if gname then
        reg.groups[gname] = trim(greps); c.group = c.group + 1; ok = true
      elseif kind == "fact" or kind == "know" then
        local k, v = Engine.kvLine(rest)
        if k then reg.kb[kbKey(k:lower())] = { v = v, name = k, by = by, t = t }; c.fact = c.fact + 1; ok = true end
      elseif kind == "reply" then
        local k, v = Engine.kvLine(rest)
        local kk = k and clean(normalize(k)) or ""
        if kk ~= "" then reg.replies[kk] = { v = v, by = by, t = t }; c.reply = c.reply + 1; ok = true end
      elseif kind == "joke" then addListUnique(reg.jokes, trim(rest)); c.joke = c.joke + 1; ok = true
      elseif kind == "funfact" or kind == "fun" then addListUnique(reg.facts, trim((rest:gsub("^fact%s+", "")))); c.funfact = c.funfact + 1; ok = true
      elseif kind == "question" then
        local k, q = Engine.kvLine(rest)
        local good = Engine.addSharedQuestion(k, q or rest, by, true)
        if good then c.question = c.question + 1; ok = true end
      elseif kind == "talk" then
        local q, r = rest:match("^(.-)%s*=>%s*(.*)$")
        q = trim(q or rest)
        if q ~= "" then
          if not q:find("%?%s*$") then q = q .. "?" end
          for i = #reg.talks, 1, -1 do if reg.talks[i].q:lower() == q:lower() then table.remove(reg.talks, i) end end
          reg.talks[#reg.talks + 1] = { q = q, reply = trim(r or ""), by = by, t = t }
          c.talk = c.talk + 1; ok = true
        end
      elseif kind == "pattern" or line:find("=>", 1, true) then
        local body = (kind == "pattern") and rest or line
        local topic, rest2 = body:match("^%[([%w_]+)%]%s*(.+)$")
        body = rest2 or body
        local pats, reps = body:match("^(.-)%s*=>%s*(.+)$")
        if pats and (topic or pats:gsub("[%*~;]", ""):find("%a")) and makeEntry(pats, reps, topic) then
          for i = #reg.patterns, 1, -1 do
            local pt = reg.patterns[i]
            if pt.text:lower() == pats:lower() and pt.topic == topic then table.remove(reg.patterns, i) end
          end
          reg.patterns[#reg.patterns + 1] = { text = trim(pats), reply = trim(reps), topic = topic, by = by, t = t }
          c.pattern = c.pattern + 1; ok = true
        end
      end
      if not ok then bad[#bad + 1] = ln end
    end
  end
  Store.saveRegistry()
  local parts = {}
  for _, k in ipairs({ "fact", "reply", "pattern", "group", "joke", "funfact", "question", "talk" }) do
    if c[k] > 0 then parts[#parts + 1] = plural(c[k], k == "funfact" and "fun fact" or (k == "talk" and "chat question" or k)):gsub("replys", "replies") end
  end
  local msg = #parts > 0 and ("Imported " .. table.concat(parts, ", ") .. ".") or "Nothing to import."
  if #bad > 0 then
    local shown = {}
    for i = 1, math.min(6, #bad) do shown[i] = tostring(bad[i]) end
    msg = msg .. " Skipped " .. plural(#bad, "line") .. " I didn't understand (line " .. table.concat(shown, ", ") .. (#bad > 6 and ", ..." or "") .. ")."
  end
  return msg
end

function Engine.exportText()
  local L = { "-- Lyra shared memory export", "-- Import with:  import <file>  in the Shared Memory tab, or /import <file> in chat", "" }
  for _, it in ipairs(mapByTime(reg.kb)) do L[#L + 1] = "fact: " .. (it.e.name or it.k) .. " = " .. it.e.v end
  for _, it in ipairs(mapByTime(reg.replies)) do L[#L + 1] = "reply: " .. it.k .. " = " .. it.e.v end
  for name, g in pairs(reg.groups) do L[#L + 1] = "&" .. name .. " = " .. g end
  for _, pt in ipairs(reg.patterns) do L[#L + 1] = "pattern: " .. (pt.topic and ("[" .. pt.topic .. "] ") or "") .. pt.text .. " => " .. pt.reply end
  for _, e in ipairs(reg.jokes) do L[#L + 1] = "joke: " .. e.v end
  for _, e in ipairs(reg.facts) do L[#L + 1] = "funfact: " .. e.v end
  for _, e in ipairs(reg.asks) do L[#L + 1] = "question: " .. e.key .. " = " .. e.q end
  for _, e in ipairs(reg.talks) do L[#L + 1] = "talk: " .. e.q .. (e.reply ~= "" and (" => " .. e.reply) or "") end
  return table.concat(L, "\n") .. "\n", #L - 3
end

-- undo snapshots ------------------------------------------------------------
local SNAP_FIELDS = { "nick", "age", "birthday", "live", "from", "job", "activity" }
local SNAP_TABLES = { "iam", "fav", "likes", "dislikes", "has", "my", "wants", "plans", "notes", "moods", "triggers" }
local REG_TABLES = { "kb", "patterns", "replies", "jokes", "facts", "asks", "talks", "groups" }
local function shallow(t) local c = {} for k, v in pairs(t or {}) do c[k] = v end return c end
local function sameTable(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end
local function takeSnap()
  local p = P()
  local snap = { f = {}, t = {}, reg = {} }
  for _, f in ipairs(REG_TABLES) do snap.reg[f] = shallow(reg[f]) end
  for _, f in ipairs(SNAP_FIELDS) do snap.f[f] = p[f] end
  for _, f in ipairs(SNAP_TABLES) do snap.t[f] = shallow(p[f]) end
  return snap
end
local function snapChanged(snap)
  local p = P()
  for _, f in ipairs(SNAP_FIELDS) do if snap.f[f] ~= p[f] then return true end end
  for _, f in ipairs(SNAP_TABLES) do if not sameTable(snap.t[f], p[f] or {}) then return true end end
  for _, f in ipairs(REG_TABLES) do if not sameTable(snap.reg[f], reg[f]) then return true end end
  return false
end
function Engine.restoreSnap(snap)
  local p = P()
  for _, f in ipairs(SNAP_FIELDS) do p[f] = snap.f[f] end
  for _, f in ipairs(SNAP_TABLES) do p[f] = shallow(snap.t[f]) end
  local regChanged = false
  for _, f in ipairs(REG_TABLES) do
    if not sameTable(snap.reg[f], reg[f]) then regChanged = true end
    reg[f] = shallow(snap.reg[f])
  end
  if regChanged then Store.saveRegistry() end
end

------------------------------------------------------------------------
-- Respond
------------------------------------------------------------------------
local QWORDS = { what = 1, who = 1, where = 1, when = 1, why = 1, how = 1, which = 1, is = 1, are = 1, does = 1, ["do"] = 1,
  did = 1, can = 1, will = 1, would = 1, should = 1, could = 1 }

local function isCrisis(s)
  for _, ph in ipairs(CRISIS) do if s:find(ph, 1, true) then return true end end
  return false
end

local GREET_PREFIX = { "good morning", "good afternoon", "good evening", "hello there", "hi there", "hey there",
  "hello", "hiya", "heya", "howdy", "hey", "hi", "yo" }

local function respondOne(raw)
  local rawN = fixQuotes(raw)
  local ctx = { raw = raw, rawN = rawN, lraw = rawN:lower(), s = normalize(raw) }
  ctx.isQ = raw:find("%?%s*$") ~= nil or QWORDS[ctx.s:match("^(%a+)") or ""] ~= nil
  local s = ctx.s
  if s == "" then return pick({ "...?", "Did you mean to say something?" }) end

  if isCrisis(s) then
    S.pending = nil
    return "I'm really sorry you're feeling this way. I'm just a little program, but you deserve real support. Please reach out to someone you trust, or if you're in the US, call or text 988 to reach the Suicide & Crisis Lifeline. Elsewhere, a local crisis line can help."
  end

  local trg = P().triggers[s]
  if trg then return trg.v end
  local sr = reg.replies[s]
  if sr then
    local opts = {}
    for r in (sr.v .. " | "):gmatch("(.-) | ") do if trim(r) ~= "" then opts[#opts + 1] = trim(r) end end
    if #opts > 0 then return fill(pick(opts), { name = dn() }) end
  end

  local prefix
  for _, g in ipairs(GREET_PREFIX) do
    if #s > #g + 1 and s:sub(1, #g + 1) == g .. " " then
      local rest = stripFillers(trim(s:sub(#g + 2)))
      if rest ~= BOT then
        prefix = greetReply(true, ctx)
        ctx.s = rest
        S.greeted = true
      end
      break
    end
  end
  ctx.s = stripFillers(ctx.s)

  local r, a = consumePending(ctx, true)
  if not r then r, a = runBook(customEntries(), ctx, "all") end
  if not r then r, a = runRules(STRONG, ctx) end
  if not r then r, a = consumePending(ctx, false) end
  if not r then r, a = runBook(BOOK, ctx, "exact") end
  if not r then r, a = runRules(LATE, ctx) end
  if not r then r, a = runRules(WEAK, ctx) end
  if not r then r, a = runBook(BOOK, ctx, "kw") end
  if not r then r, a = runRules(WEAK2, ctx) end
  if not r then
    if ctx.isQ then
      r = pick({ "Hmm, I don't know that one. What do you think?",
        "Good question. I'm not sure. You could teach me: \"learn that X is Y\".", "No idea, honestly. Want to tell me?" })
    else
      r = pick({ "Interesting. Tell me more.", "I see. How do you feel about that?", "Go on, I'm listening.",
        "Huh! Why do you say that?", "Got it. What else is on your mind?", "Mm-hm. And then what?" })
      a = true
    end
  end
  if prefix then r = prefix .. " " .. r end
  return r, a
end

function Engine.respond(raw)
  S.turn = S.turn + 1
  if S.pending and S.pending.turn < S.turn - 1 then S.pending = nil end
  local snap = takeSnap()
  local replies, askOK = {}, false
  local lr = raw:lower()
  local parts
  for _, pre in ipairs({ "when i say", "if i say", "when anyone", "when someone", "when somebody", "when people", "when anybody",
      "add ", "new pattern", "learn pattern", "learn that", "learn this", "remember", "note that", "make a note",
      "here is a joke", "new joke", "shared joke", "new fun fact", "shared fun fact", "save this", "ask everyone" }) do
    if lr:sub(1, #pre) == pre then parts = { raw } break end
  end
  parts = parts or splitSentences(raw)
  for _, part in ipairs(parts) do
    local ns = normalize(part)
    local skip = #parts > 1 and (ACKWORDS[ns] or YES[ns] or NO[ns] or ns == "alright" or ns == "so")
    local r, a
    if not skip then r, a = respondOne(part) end
    if r and r ~= "" then
      local dup = false
      for _, x in ipairs(replies) do if x == r then dup = true end end
      if not dup then replies[#replies + 1] = r end
    end
    if a then askOK = true end
  end
  if S.lastKind and S.turn - (S.kindTurn or 0) > 2 then S.lastKind = nil end
  local out = #replies > 0 and table.concat(replies, " ") or "..."
  if askOK and not out:find("%?%s*$") then
    local q = maybeAsk()
    if q then out = out .. " " .. q end
  end
  S.lastBot = out
  if snapChanged(snap) then S.undo, S.undoTurn = snap, S.turn end
  return out
end

function Engine.record(who, text, t)
  S.history[#S.history + 1] = { t = t or now(), sid = S.sid, who = who, text = text }
  if #S.history > 3000 then
    local keep = {}
    for i = #S.history - 1999, #S.history do keep[#keep + 1] = S.history[i] end
    S.history = keep
  end
end

function Engine.start(p, sid, history)
  S = { user = p, sid = sid, history = history or {}, turn = 0, lastAsk = -10, asked = {}, greeted = false }
  if p.msgs == 0 then
    return "Nice to meet you, " .. dn() .. "! I'm " .. CFG.botName .. ". I remember everything you tell me: favorites, plans, notes, even what you said weeks ago. Say hi, tell me about yourself, or type /help."
  end
  local parts = { pick({ "Welcome back, " .. dn() .. "!", "Hey " .. dn() .. ", good to see you again!", dn() .. "! You're back." }) }
  if p.prevSeen then parts[#parts + 1] = "We last talked " .. ago(p.prevSeen) .. "." end
  local week = 7 * 86400
  local plan = p.plans[#p.plans]
  local mood = p.moods[#p.moods]
  if mood and now() - mood.t < 3 * 86400 and (mood.c == "sad" or mood.c == "stressed" or mood.c == "sick" or mood.c == "angry") then
    parts[#parts + 1] = "You were feeling " .. mood.v .. " last time. Feeling any better?"
    ask("mood")
  elseif p.activity and now() - p.activity.t < week then
    parts[#parts + 1] = "How's " .. reflect(p.activity.v) .. " going?"
  elseif plan and now() - plan.t < week then
    parts[#parts + 1] = "Last time you said you were going to " .. reflect(plan.v) .. ". Did you?"
    ask("plandone", nil, { plan = plan.v })
  end
  S.lastBot = table.concat(parts, " ")
  return S.lastBot
end

Engine.forget = function(x) return forgetThing(x) end
Engine.notes = function() return listNotes() end
Engine.plans = function() return listPlans() end
function Engine.triggers()
  local L = {}
  for k, e in pairs(P().triggers) do L[#L + 1] = "• \"" .. k .. "\" → \"" .. e.v .. "\"" end
  if #L == 0 then return "No custom replies yet. Try: when I say gg, say well played!" end
  table.sort(L)
  return "Your custom replies:\n" .. table.concat(L, "\n") .. "\nSay \"stop saying ...\" to remove one."
end

if _G.LYMCHAT_TEST then
  return { Engine = Engine, Store = Store, getS = function() return S end, getReg = function() return reg end,
    normalize = normalize, reflect = reflect, splitSentences = splitSentences, CFG = CFG, now = now }
end

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------
local gpu = component.gpu
local W, H = 160, 50
local UI = { mode = "login", lines = {}, scroll = 0, hist = {}, histIdx = nil, buttons = {}, typing = false,
  loginMsg = nil, loginConfirm = nil, loginRows = {}, running = true, lastClock = "", user = nil, sinceRegSave = 0 }

local Ed = {}
Ed.__index = Ed
local function newEditor() return setmetatable({ buf = "", cur = 0 }, Ed) end
function Ed:insert(str)
  local s = str:gsub("[\r\n\t]", " ")
  local len = unicode.len(self.buf)
  if len + unicode.len(s) > CFG.maxInput then s = unicode.sub(s, 1, CFG.maxInput - len) end
  self.buf = unicode.sub(self.buf, 1, self.cur) .. s .. unicode.sub(self.buf, self.cur + 1)
  self.cur = self.cur + unicode.len(s)
end
function Ed:backspace()
  if self.cur > 0 then
    self.buf = unicode.sub(self.buf, 1, self.cur - 1) .. unicode.sub(self.buf, self.cur + 1)
    self.cur = self.cur - 1
  end
end
function Ed:delete()
  if self.cur < unicode.len(self.buf) then
    self.buf = unicode.sub(self.buf, 1, self.cur) .. unicode.sub(self.buf, self.cur + 2)
  end
end
function Ed:set(s) self.buf = s; self.cur = unicode.len(s) end
UI.ed = newEditor()

local function displayName() return UI.user and (UI.user.nick or UI.user.name) or "" end

local function wrap(text, width)
  local out = {}
  for para in (text .. "\n"):gmatch("(.-)\n") do
    local line = ""
    for word in para:gmatch("%S+") do
      while unicode.len(word) > width do
        if line ~= "" then out[#out + 1] = line; line = "" end
        out[#out + 1] = unicode.sub(word, 1, width)
        word = unicode.sub(word, width + 1)
      end
      if line == "" then line = word
      elseif unicode.len(line) + 1 + unicode.len(word) <= width then line = line .. " " .. word
      else out[#out + 1] = line; line = word end
    end
    out[#out + 1] = line
  end
  return out
end

local function trimLines()
  if #UI.lines > 3000 then
    local keep = {}
    for i = #UI.lines - 1999, #UI.lines do keep[#keep + 1] = UI.lines[i] end
    UI.lines = keep
  end
end

local function pushMessage(kind, text, t)
  if kind == "S" then
    for _, l in ipairs(wrap(text, W - 8)) do UI.lines[#UI.lines + 1] = { center = true, { l, T.sys } } end
  else
    local stamp = clockStr(t or now())
    stamp = stamp .. string.rep(" ", 8 - unicode.len(stamp))
    local name = kind == "U" and displayName() or CFG.botName
    local ncol = kind == "U" and T.user or T.bot
    local indent = 8 + 2 + unicode.len(name) + 2
    local avail = math.max(10, W - 4 - indent)
    for i, l in ipairs(wrap(text, avail)) do
      if i == 1 then
        UI.lines[#UI.lines + 1] = { { stamp .. "  ", T.dim }, { name, ncol }, { ": ", T.dim }, { l, T.text } }
      else
        UI.lines[#UI.lines + 1] = { { string.rep(" ", indent), T.text }, { l, T.text } }
      end
    end
  end
  UI.lines[#UI.lines + 1] = {}
  trimLines()
  UI.scroll = 0
end

local function chatRows() return (H - 3) - 2 + 1 end

local function drawTop()
  gpu.setBackground(T.panel)
  gpu.fill(1, 1, W, 1, " ")
  gpu.setForeground(T.accent)
  gpu.set(2, 1, "◆ LYRA")
  if UI.mode ~= "login" and UI.user then
    gpu.setForeground(T.dim)
    gpu.set(10, 1, "talking as ")
    gpu.setForeground(T.user)
    gpu.set(21, 1, displayName())
  end
  UI.buttons = {}
  local x = W
  local function btn(label, action)
    local w = unicode.len(label) + 2
    x = x - w
    gpu.setBackground(T.panel2)
    gpu.setForeground(T.text)
    gpu.set(x, 1, " " .. label .. " ")
    UI.buttons[#UI.buttons + 1] = { x1 = x, x2 = x + w - 1, y = 1, action = action }
    x = x - 1
    gpu.setBackground(T.panel)
  end
  if UI.mode == "chat" then
    btn("Switch user", "switch")
    btn("Help", "help")
    btn("Shared Memory", "shared")
    btn("My Memory", "memory")
  elseif UI.mode == "memory" then
    btn("Switch user", "switch")
    btn("Back to chat", "chat")
  end
  local c = clockStr(now())
  UI.lastClock = c
  gpu.setForeground(T.dim)
  gpu.set(x - unicode.len(c) - 1, 1, c)
end

local function drawChat()
  local top, bot = 2, H - 3
  local rows = bot - top + 1
  gpu.setBackground(T.bg)
  gpu.fill(1, top, W, rows, " ")
  local total = #UI.lines
  local maxScroll = math.max(0, total - rows)
  if UI.scroll > maxScroll then UI.scroll = maxScroll end
  if UI.scroll < 0 then UI.scroll = 0 end
  local last = total - UI.scroll
  local first = math.max(1, last - rows + 1)
  local y = bot - (last - first)
  for i = first, last do
    local line = UI.lines[i]
    local x = 3
    if line.center and line[1] then x = math.floor((W - unicode.len(line[1][1])) / 2) + 1 end
    for _, seg in ipairs(line) do
      gpu.setForeground(seg[2])
      gpu.set(x, y, seg[1])
      x = x + unicode.len(seg[1])
    end
    y = y + 1
  end
  if UI.scroll > 0 then
    local hint = " ↓ " .. UI.scroll .. " more lines (PgDn) "
    gpu.setBackground(T.panel2)
    gpu.setForeground(T.text)
    gpu.set(W - unicode.len(hint) - 1, bot, hint)
  end
end

local function drawEditor(ed, x, y, width, placeholder, bg)
  gpu.setBackground(bg)
  gpu.fill(x, y, width, 1, " ")
  if ed.buf == "" then
    gpu.setForeground(T.dim)
    gpu.set(x + 1, y, unicode.sub(placeholder, 1, width - 1))
    gpu.setBackground(T.cursor)
    gpu.set(x, y, " ")
    gpu.setBackground(bg)
    return
  end
  local off = math.max(0, ed.cur - width + 1)
  gpu.setForeground(T.text)
  gpu.set(x, y, unicode.sub(ed.buf, off + 1, off + width))
  local ch = unicode.sub(ed.buf, ed.cur + 1, ed.cur + 1)
  if ch == "" then ch = " " end
  gpu.setBackground(T.cursor)
  gpu.setForeground(bg)
  gpu.set(x + (ed.cur - off), y, ch)
  gpu.setBackground(bg)
end

local function drawIndicator()
  gpu.setBackground(T.bg)
  gpu.fill(1, H - 2, W, 1, " ")
  if UI.typing then
    gpu.setForeground(T.dim)
    gpu.set(3, H - 2, CFG.botName .. " is typing…")
  end
end

local function drawInput()
  local y = H - 1
  gpu.setBackground(T.input)
  gpu.fill(1, y, W, 1, " ")
  gpu.setForeground(T.accent)
  gpu.set(2, y, "›")
  drawEditor(UI.ed, 4, y, W - 5, "Say something to " .. CFG.botName .. "…   (Enter to send · /help for commands)", T.input)
end

local function drawStatus()
  gpu.setBackground(T.panel)
  gpu.fill(1, H, W, 1, " ")
  local n, free, total = Store.stats()
  local msg = string.format(" %s · %s free of %s", plural(n, "drive"), fmtBytes(free), fmtBytes(total))
  if UI.mode == "chat" and UI.user then msg = msg .. " · " .. fmtNum(UI.user.msgs) .. " messages from you" end
  msg = msg .. " · PgUp/PgDn or mouse wheel to scroll · Ctrl+C exits"
  local brand = "Powered by Lymanos "
  gpu.setForeground(T.dim)
  gpu.set(1, H, unicode.sub(msg, 1, W - unicode.len(brand) - 2))
  gpu.setForeground(T.accent)
  gpu.set(W - unicode.len(brand) + 1, H, brand)
end

local LOGO = {
  "█   ▀▄▀ █▀█ ▄▀█",
  "█▄▄  █  █▀▄ █▀█",
}

local function center(y, text, col)
  gpu.setForeground(col)
  gpu.set(math.floor((W - unicode.len(text)) / 2) + 1, y, text)
end

local function sortedUsers()
  local list = {}
  for k, u in pairs(reg.users) do list[#list + 1] = { key = k, u = u } end
  table.sort(list, function(a, b) return (a.u.lastSeen or 0) > (b.u.lastSeen or 0) end)
  return list
end

local function drawLogin()
  gpu.setBackground(T.bg)
  gpu.fill(1, 2, W, H - 1, " ")
  drawTop()
  local y = math.max(3, math.floor(H / 2) - 16)
  gpu.setBackground(T.bg)
  center(y, LOGO[1], T.accent)
  center(y + 1, LOGO[2], T.accent)
  center(y + 3, "a little chatbot with a long memory", T.dim)
  center(y + 4, "powered by Lymanos", 0x4A4F5E)
  center(y + 6, "Who's chatting?", T.text)
  local boxW = math.min(60, W - 4)
  local bx = math.floor((W - boxW) / 2) + 1
  local ry = y + 8
  UI.loginRows = {}
  local users = sortedUsers()
  local maxRows = math.max(1, (H - 10) - ry)
  if #users == 0 then
    center(ry, "No profiles yet. Type your name below to make one.", T.dim)
  end
  for i = 1, math.min(#users, maxRows) do
    local it = users[i]
    gpu.setBackground(T.panel)
    gpu.fill(bx, ry, boxW, 1, " ")
    gpu.setForeground(T.user)
    gpu.set(bx + 2, ry, "● " .. it.u.name)
    local seen = "last seen " .. ago(it.u.lastSeen)
    gpu.setForeground(T.dim)
    gpu.set(bx + boxW - unicode.len(seen) - 2, ry, seen)
    UI.loginRows[#UI.loginRows + 1] = { y = ry, x1 = bx, x2 = bx + boxW - 1, key = it.key }
    ry = ry + 1
  end
  if #users > maxRows then
    gpu.setBackground(T.bg)
    center(ry, "+ " .. (#users - maxRows) .. " more (type their name)", T.dim)
  end
  local iy = H - 7
  gpu.setBackground(T.bg)
  gpu.setForeground(T.dim)
  gpu.set(bx, iy - 1, "Your name")
  drawEditor(UI.ed, bx, iy, boxW, "type a name and press Enter", T.input)
  gpu.setBackground(T.bg)
  gpu.fill(1, iy + 2, W, 1, " ")
  if UI.loginMsg then center(iy + 2, UI.loginMsg[1], UI.loginMsg[2]) end
  center(H - 2, "Enter: log in or create · click a name to log in · Ctrl+C to exit", T.dim)
  drawStatus()
end

-- memory tabs (view): "personal" = My Memory, "shared" = Shared Memory ------------------
local MT = {}
MT.GROUPS = {
  personal = {
    { "All" }, { "About you", { About = true } }, { "Favorites", { Favorite = true } }, { "Facts", { Fact = true } },
    { "Likes & stuff", { Likes = true, Dislikes = true, Has = true, ["You are"] = true } },
    { "Notes & plans", { Note = true, Plan = true, Wants = true } }, { "Moods", { Mood = true } },
    { "My replies", { Reply = true } },
  },
  shared = {
    { "All" }, { "Facts", { Fact = true } }, { "Replies", { Reply = true } }, { "Patterns", { Pattern = true, Group = true } },
    { "Jokes", { Joke = true } }, { "Fun facts", { ["Fun fact"] = true } }, { "Questions", { Question = true } },
    { "Chat questions", { ["Chat Q"] = true } },
  },
}
MT.CAT_COLOR = { About = T.user, Favorite = T.accent, Fact = T.bot, Likes = T.bot, Dislikes = T.err, Has = T.sys,
  Note = T.sys, Plan = T.sys, Wants = T.sys, ["You are"] = T.user, Mood = T.dim, Reply = T.accent, Pattern = T.accent,
  Joke = T.sys, ["Fun fact"] = T.bot, Question = T.user, ["Chat Q"] = T.user, Group = T.accent }
MT.HELP = {
  personal = {
    "Add by typing:  fav color = teal · fact base = 120 64 -300 · like pizza · dislike rain · have a cat · note ... · plan ... · want ... · iam a builder",
    "                name Ly · age 27 · birthday March 3 · lives in Ohio · from Canada · job miner · reply gg = well played  (only for you)",
    "?word searches  ·  Up/Down select  ·  Enter edits  ·  Delete removes  ·  Tab: next list  ·  Left/Right (empty box): switch My / Shared Memory",
  },
  shared = {
    "Add:  fact LSC = a giant battery · reply gm = good morning, {name}! · pattern how is * doing => I bet {1} is great! · joke ... · funfact ...",
    "      question pet name = What's your pet's name?  (answer saved per player)  ·  talk Best tier? => Good pick!  (just conversation)",
    "Bulk:  import /home/pack.txt  (or a URL)  ·  export /home/shared.txt  ·  ?word searches · Enter edits · Delete removes · Left/Right: tabs",
  },
}

function MT.personalRows()
  local p = UI.user
  local rows = {}
  local function add(cat, key, val, t, del, set)
    rows[#rows + 1] = { cat = cat, key = key, val = tostring(val), t = t, del = del, set = set,
      id = cat .. "\0" .. key .. "\0" .. tostring(val) }
  end
  add("About", "name", p.nick or p.name, p.created, p.nick and function() p.nick = nil end or nil,
    function(v) p.nick = v end)
  for _, f in ipairs({ { "age", "age" }, { "birthday", "birthday" }, { "live", "lives" }, { "from", "from" },
      { "job", "job" }, { "activity", "working on" } }) do
    local e = p[f[1]]
    if e then
      add("About", f[2], e.v, e.t, function() p[f[1]] = nil end, function(v)
        if f[1] == "age" then v = tonumber(v) or error("age has to be a number", 0) end
        p[f[1]] = { v = v, t = now() }
      end)
    end
  end
  local function mapRows(cat, map, keyFn)
    for _, it in ipairs(mapByTime(map)) do
      local k, e = it.k, it.e
      add(cat, keyFn and keyFn(k, e) or "", e.v, e.t, function() map[k] = nil end, function(v)
        if keyFn then map[k] = { v = v, verb = e.verb, t = now() }
        else map[k] = nil; map[v:lower()] = { v = v, t = now() } end
      end)
    end
  end
  mapRows("Favorite", p.fav, function(k) return k end)
  mapRows("Fact", p.my, function(k, e) return k .. " " .. (e.verb or "is") end)
  mapRows("Likes", p.likes)
  mapRows("Dislikes", p.dislikes)
  mapRows("Has", p.has)
  local function listRows(cat, list)
    for i = #list, 1, -1 do
      local e = list[i]
      add(cat, "", e.v, e.t, function()
        for j = #list, 1, -1 do if list[j] == e then table.remove(list, j) end end
      end, function(v)
        for j = 1, #list do if list[j] == e then list[j] = { v = v, t = now(), c = e.c } end end
      end)
    end
  end
  listRows("You are", p.iam)
  listRows("Plan", p.plans)
  listRows("Wants", p.wants)
  listRows("Note", p.notes)
  listRows("Mood", p.moods)
  for _, it in ipairs(mapByTime(p.triggers)) do
    local k = it.k
    add("Reply", "when I say \"" .. k .. "\"", it.e.v, it.e.t, function() p.triggers[k] = nil end,
      function(v) p.triggers[k] = { v = v, t = now() } end)
  end
  return rows
end

function MT.sharedRows()
  local rows = {}
  local me = displayName()
  local function add(cat, key, val, e, del, set)
    rows[#rows + 1] = { cat = cat, key = key, val = tostring(val), t = e.t, by = e.by, del = del, set = set,
      id = cat .. "\0" .. key .. "\0" .. tostring(val) }
  end
  for _, it in ipairs(mapByTime(reg.kb)) do
    local k, e = it.k, it.e
    add("Fact", e.name or k, e.v, e, function() reg.kb[k] = nil end,
      function(v) reg.kb[k] = { v = v, name = e.name, by = me, t = now() } end)
  end
  for _, it in ipairs(mapByTime(reg.replies)) do
    local k, e = it.k, it.e
    add("Reply", "anyone says \"" .. k .. "\"", e.v, e, function() reg.replies[k] = nil end,
      function(v) reg.replies[k] = { v = v, by = me, t = now() } end)
  end
  local function listRows(cat, list, keyField, valField)
    for i = #list, 1, -1 do
      local e = list[i]
      add(cat, keyField and e[keyField] or "", e[valField or "v"], e, function()
        for j = #list, 1, -1 do if list[j] == e then table.remove(list, j) end end
      end, function(v)
        for j = 1, #list do
          if list[j] == e then
            local c = shallow(e)
            c[valField or "v"] = v
            c.by, c.t = me, now()
            list[j] = c
          end
        end
      end)
    end
  end
  for i = #reg.patterns, 1, -1 do
    local pt = reg.patterns[i]
    add("Pattern", (pt.topic and ("[" .. pt.topic .. "] ") or "") .. pt.text, pt.reply, pt, function()
      for j = #reg.patterns, 1, -1 do if reg.patterns[j] == pt then table.remove(reg.patterns, j) end end
    end, function(v)
      for j = 1, #reg.patterns do
        if reg.patterns[j] == pt then
          local c = shallow(pt); c.reply, c.by, c.t = v, me, now(); reg.patterns[j] = c
        end
      end
    end)
  end
  for name, g in pairs(reg.groups) do
    add("Group", "&" .. name, g, { by = "import" }, function() reg.groups[name] = nil end, function(v) reg.groups[name] = v end)
  end
  listRows("Chat Q", reg.talks, "q", "reply")
  listRows("Question", reg.asks, "key", "q")
  listRows("Joke", reg.jokes)
  listRows("Fun fact", reg.facts)
  return rows
end

function MT.groups() return MT.GROUPS[UI.memTab or "personal"] end

function MT.memFiltered()
  local all = (UI.memTab == "shared") and MT.sharedRows() or MT.personalRows()
  local groups = MT.groups()
  local g = (groups[UI.memGroup or 1] or groups[1])[2]
  local q = UI.memSearch and UI.memSearch:lower()
  local out = {}
  for _, r in ipairs(all) do
    if (not g or g[r.cat]) and (not q or (r.cat .. " " .. r.key .. " " .. r.val .. " " .. (r.by or "")):lower():find(q, 1, true)) then
      out[#out + 1] = r
    end
  end
  return out, all
end

function MT.memStatsLine()
  if UI.memStats then return UI.memStats end
  if UI.memTab == "shared" then
    local kb, rp = 0, 0
    for _ in pairs(reg.kb) do kb = kb + 1 end
    for _ in pairs(reg.replies) do rp = rp + 1 end
    UI.memStats = string.format("%s on every drive · %d facts · %d replies · %d patterns · %d jokes · %d fun facts · %d questions · %d chat Qs",
      fmtBytes(#serialization.serialize(reg)), kb, rp, #reg.patterns, #reg.jokes, #reg.facts, #reg.asks, #reg.talks)
  else
    local p = UI.user
    local logB = 0
    for _, c in ipairs(p.logChunks) do logB = logB + c.size end
    UI.memStats = string.format("Only %s sees these · profile %s · chat log %s in %s",
      displayName(), fmtBytes(#serialization.serialize(p)), fmtBytes(logB), plural(#p.logChunks, "chunk"))
  end
  return UI.memStats
end

function MT.drawMemory()
  gpu.setBackground(T.bg)
  gpu.fill(1, 2, W, H - 1, " ")
  drawTop()
  local rows, all = MT.memFiltered()
  if UI.memSel > #rows then UI.memSel = #rows end
  if UI.memSel < 1 then UI.memSel = 1 end
  -- big tabs
  UI.memTabs = {}
  local tx = 3
  for _, t in ipairs({ { "personal", "  My Memory  " }, { "shared", "  Shared Memory  " } }) do
    local on = (UI.memTab or "personal") == t[1]
    gpu.setBackground(on and T.accent or T.panel)
    gpu.setForeground(on and T.bg or T.dim)
    gpu.set(tx, 2, t[2])
    UI.memTabs[#UI.memTabs + 1] = { x1 = tx, x2 = tx + unicode.len(t[2]) - 1, tab = t[1] }
    tx = tx + unicode.len(t[2]) + 1
  end
  gpu.setBackground(T.bg)
  gpu.setForeground(T.dim)
  gpu.set(tx + 2, 2, unicode.sub(MT.memStatsLine(), 1, math.max(1, W - tx - 3)))
  -- filter chips
  UI.memChips = {}
  local x = 3
  for i, g in ipairs(MT.groups()) do
    local n = 0
    for _, r in ipairs(all) do if not g[2] or g[2][r.cat] then n = n + 1 end end
    local label = " " .. g[1] .. " " .. n .. " "
    if i == UI.memGroup then gpu.setBackground(T.accent); gpu.setForeground(T.bg)
    else gpu.setBackground(T.panel2); gpu.setForeground(T.text) end
    gpu.set(x, 4, label)
    UI.memChips[#UI.memChips + 1] = { x1 = x, x2 = x + unicode.len(label) - 1, i = i }
    x = x + unicode.len(label) + 1
  end
  gpu.setBackground(T.bg)
  if UI.memSearch then
    gpu.setForeground(T.sys)
    gpu.set(x + 1, 4, unicode.sub("search: \"" .. UI.memSearch .. "\" (? + Enter clears)", 1, math.max(1, W - x - 2)))
  end
  local shared = UI.memTab == "shared"
  local cK, cV, cA = 15, shared and 46 or 52, W - 16
  local cB = shared and (W - 32) or cA
  gpu.setForeground(T.dim)
  gpu.set(3, 6, "TYPE")
  gpu.set(cK, 6, shared and "WHEN / WHAT" or "WHAT")
  gpu.set(cV, 6, "VALUE")
  if shared then gpu.set(cB, 6, "ADDED BY") end
  gpu.set(cA, 6, shared and "CHANGED" or "LEARNED")
  local top, bot = 7, H - 8
  local n = bot - top + 1
  if UI.memSel <= UI.memScroll then UI.memScroll = UI.memSel - 1 end
  if UI.memSel > UI.memScroll + n then UI.memScroll = UI.memSel - n end
  UI.memScroll = math.max(0, math.min(UI.memScroll, math.max(0, #rows - n)))
  UI.memRowPos = {}
  if #rows == 0 then
    center(top + 2, UI.memSearch and "Nothing matches that search." or
      (shared and "Nothing shared yet. Add something below, or teach me in chat." or "Nothing here yet. Chat with me, or add something below."), T.dim)
  end
  for i = 1, n do
    local idx = UI.memScroll + i
    local r = rows[idx]
    if not r then break end
    local y = top + i - 1
    local bg = idx == UI.memSel and T.panel2 or (idx % 2 == 0 and T.panel or T.bg)
    gpu.setBackground(bg)
    gpu.fill(1, y, W, 1, " ")
    if idx == UI.memSel then gpu.setForeground(T.accent); gpu.set(1, y, "▶") end
    gpu.setForeground(MT.CAT_COLOR[r.cat] or T.text)
    gpu.set(3, y, unicode.sub(r.cat, 1, cK - 4))
    gpu.setForeground(T.text)
    gpu.set(cK, y, unicode.sub(r.key, 1, cV - cK - 2))
    local v = r.val
    if unicode.len(v) > cB - cV - 2 then v = unicode.sub(v, 1, cB - cV - 3) .. "…" end
    gpu.set(cV, y, v)
    gpu.setForeground(T.dim)
    if shared then gpu.set(cB, y, unicode.sub(r.by or "?", 1, cA - cB - 2)) end
    gpu.set(cA, y, r.t and ago(r.t) or "")
    UI.memRowPos[#UI.memRowPos + 1] = { y = y, idx = idx }
  end
  gpu.setBackground(T.bg)
  if #rows > n then
    local info = string.format("%d-%d of %d  (PgUp/PgDn)", UI.memScroll + 1, math.min(#rows, UI.memScroll + n), #rows)
    gpu.setForeground(T.dim)
    gpu.set(W - unicode.len(info) - 2, bot + 1, info)
  end
  local sel = rows[UI.memSel]
  if sel and unicode.len(sel.val) > cB - cV - 2 then
    gpu.setForeground(T.text)
    gpu.set(3, bot + 1, unicode.sub("Full value: " .. sel.val, 1, W - 34))
  end
  UI.memBtns = {}
  local bx = 3
  local by = H - 6
  local function mbtn(label, action, col)
    local l = " " .. label .. " "
    gpu.setBackground(col or T.panel2)
    gpu.setForeground(col and T.bg or T.text)
    gpu.set(bx, by, l)
    UI.memBtns[#UI.memBtns + 1] = { x1 = bx, x2 = bx + unicode.len(l) - 1, action = action }
    bx = bx + unicode.len(l) + 1
  end
  if UI.memEdit then
    mbtn("Save", "save", T.bot)
    mbtn("Cancel", "cancel")
  elseif sel then
    mbtn("Edit", "edit")
    if UI.memConfirm == sel.id then mbtn("Confirm delete", "delete", T.err) else mbtn("Delete", "delete") end
  end
  if UI.memMsg then
    gpu.setBackground(T.bg)
    gpu.setForeground(UI.memMsg[2])
    gpu.set(bx + 2, by, unicode.sub(UI.memMsg[1], 1, math.max(1, W - bx - 3)))
  end
  gpu.setBackground(T.bg)
  gpu.setForeground(T.dim)
  for i, l in ipairs(MT.HELP[UI.memTab or "personal"]) do gpu.set(3, H - 5 + i, unicode.sub(l, 1, W - 4)) end
  local y = H - 1
  gpu.setBackground(T.input)
  gpu.fill(1, y, W, 1, " ")
  gpu.setForeground(T.accent)
  local label = UI.memEdit and ("Edit " .. unicode.sub(UI.memEdit.cat .. (UI.memEdit.key ~= "" and (" " .. UI.memEdit.key) or ""), 1, 36) .. " ›")
    or (shared and "Add to shared ›" or "Add ›")
  gpu.set(2, y, label)
  local lx = unicode.len(label) + 3
  drawEditor(UI.ed, lx, y, W - lx - 1,
    UI.memEdit and "type the new value, Enter to save (empty Enter cancels)" or "type something to add (see examples above), or ?word to search", T.input)
  drawStatus()
end

local function drawAll()
  if UI.mode == "login" then return drawLogin() end
  if UI.mode == "memory" then return MT.drawMemory() end
  drawTop()
  drawChat()
  drawIndicator()
  drawInput()
  drawStatus()
end

-- session control --------------------------------------------------------
local function saveUser()
  local p = UI.user
  if not p then return end
  p.lastSeen = now()
  pcall(Store.saveProfile, p)
  if reg.users[p.key] then reg.users[p.key].lastSeen = p.lastSeen end
  pcall(Store.saveRegistry)
end

local function botSay(text)
  local p = UI.user
  local t = now()
  Engine.record("B", text, t)
  pcall(Store.appendLog, p, S.sid, "B", text)
  pushMessage("B", text, t)
end

local function login(key, p)
  local err
  if not p then p, err = Store.loadProfile(key) end
  if not p then UI.loginMsg = { "Couldn't load that profile: " .. tostring(err), T.err }; drawLogin(); return end
  p.prevSeen = p.msgs > 0 and p.lastSeen or nil
  p.sessions = p.sessions + 1
  local history = Store.loadRecent(p, CFG.historyLoad)
  UI.user = p
  UI.mode = "chat"
  UI.lines = {}
  UI.scroll = 0
  UI.hist = {}
  UI.histIdx = nil
  UI.ed = newEditor()
  UI.loginMsg, UI.loginConfirm = nil, nil
  if #history > 0 then
    pushMessage("S", "── earlier ──")
    for i = math.max(1, #history - CFG.showOnLogin + 1), #history do
      local e = history[i]
      pushMessage(e.who, e.text, e.t)
    end
    pushMessage("S", "── " .. dateStr(now()) .. " ──")
  end
  local greet = Engine.start(p, p.sessions, history)
  botSay(greet)
  saveUser()
  drawAll()
end

local function logout(msg)
  if UI.user then saveUser() end
  local name = displayName()
  UI.user = nil
  UI.mode = "login"
  UI.ed = newEditor()
  UI.loginConfirm = nil
  UI.loginMsg = msg or { "Saved. See you later, " .. name .. "!", T.sys }
  drawAll()
end

local function loginSubmit(text)
  text = trim(text)
  if text == "" then return end
  local lower = text:lower()
  if lower == "/quit" or lower == "/exit" then UI.running = false; return end
  if text:sub(1, 1) == "/" then UI.loginMsg = { "Commands work after you log in. Type your name.", T.err }; return drawLogin() end
  if unicode.len(text) > 24 then UI.loginMsg = { "Names can be up to 24 characters.", T.err }; return drawLogin() end
  local key = userKey(text)
  if key == "" or not key:find("%w") then UI.loginMsg = { "Names need at least one letter or number.", T.err }; return drawLogin() end
  if reg.users[key] then return login(key) end
  if UI.loginConfirm == key then
    local ok, p = pcall(Store.createProfile, text)
    if not ok then UI.loginMsg = { "Couldn't create profile: " .. tostring(p), T.err }; return drawLogin() end
    return login(key, p)
  end
  UI.loginConfirm = key
  UI.loginMsg = { "No profile named \"" .. text .. "\" yet. Press Enter again to create it.", T.sys }
  drawLogin()
end

-- memory tabs (actions) -------------------------------------------------------
function MT.loadSource(src)
  src = trim(src or "")
  if src == "" then return nil, "Tell me a file path or URL, e.g. import /home/pack.txt" end
  if src:match("^https?://") then
    if not component.isAvailable("internet") then return nil, "No internet card here, so I can't download. wget the file first and import the path." end
    local ok, res = pcall(function()
      local internet = require("internet")
      local parts = {}
      for chunk in internet.request(src) do parts[#parts + 1] = chunk end
      return table.concat(parts)
    end)
    if not ok then return nil, "Download failed: " .. tostring(res) end
    return res
  end
  local f, err = io.open(src, "r")
  if not f then return nil, "Can't open " .. src .. ": " .. tostring(err) end
  local data = f:read("*a")
  f:close()
  return data
end

local function kvSplit(s2)
  local k, v = s2:match("^(.-)%s*=%s*(.+)$")
  if k and trim(k) ~= "" then return trim(k), trim(v) end
end

function MT.sharedAdd(cmd, rest)
  local me = displayName()
  if cmd == "fact" or cmd == "know" or cmd == "kb" then
    local k, v = kvSplit(rest)
    if not k then return false, "Use: fact <thing> = <what it is>   e.g. fact LSC = a giant battery" end
    reg.kb[kbKey(k:lower())] = { v = v, name = k, by = me, t = now() }
    Store.saveRegistry()
    return true, "Everyone will know that " .. k .. " is " .. v .. "."
  elseif cmd == "reply" or cmd == "trigger" then
    local k, v = kvSplit(rest)
    if not k then return false, "Use: reply <what someone says> = <what I say>   (use | between replies for variety)" end
    local ok, err = Engine.addSharedReply(k, v, me)
    if not ok then return false, err end
    return true, "Shared reply saved. Anyone who says \"" .. k .. "\" gets it."
  elseif cmd == "pattern" then
    local a, b = rest:match("^(.-)%s*=>%s*(.+)$")
    if not a then return false, "Use: pattern <words, * = anything> => <reply, {1} = what * matched>" end
    local ok, err = Engine.addPattern(a, b, me)
    if not ok then return false, err end
    return true, "Pattern saved. Try saying it in chat!"
  elseif cmd == "joke" then
    local ok, err = Engine.addShared("jokes", rest, me)
    if not ok then return false, err end
    return true, "Joke added. Say \"tell me a joke\" to hear it eventually."
  elseif cmd == "funfact" or cmd == "fun" then
    rest = rest:gsub("^fact%s+", "")
    local ok, err = Engine.addShared("facts", rest, me)
    if not ok then return false, err end
    return true, "Fun fact added."
  elseif cmd == "talk" or cmd == "chat" then
    local msg = Engine.importText("talk: " .. rest, me)
    if msg:find("^Imported") then return true, "Chat question added. I'll ask it in conversation." end
    return false, "Use: talk <question> => <reaction>   (the reaction is optional, {1} = their answer)"
  elseif cmd == "import" then
    local data, err = MT.loadSource(rest)
    if not data then return false, err end
    return true, Engine.importText(data, me)
  elseif cmd == "export" then
    local f, err = io.open(rest, "w")
    if not f then return false, "Can't write " .. rest .. ": " .. tostring(err) end
    local text, n = Engine.exportText()
    f:write(text)
    f:close()
    return true, "Exported " .. plural(n, "line") .. " to " .. rest .. "."
  elseif cmd == "question" or cmd == "ask" then
    local k, q = kvSplit(rest)
    local ok, res = Engine.addSharedQuestion(k, q or rest, me)
    if not ok then return false, res end
    return true, "Question added. Answers get saved as each person's \"" .. res .. "\"."
  end
end

function MT.memAdd(text)
  local p = UI.user
  local cmd, rest = text:match("^(%S+)%s+(.+)$")
  if not cmd then return false, "Try something like the examples above." end
  cmd = cmd:lower()
  rest = trim(rest)
  local t = now()
  if UI.memTab == "shared" then
    local ok, msg = MT.sharedAdd(cmd, rest)
    if ok ~= nil then return ok, msg end
    return false, "Shared types are: fact, reply, pattern, joke, funfact, question, talk, import, export (see the examples above)."
  end
  -- personal; a few shared types also work here and land in Shared Memory
  if cmd == "know" or cmd == "pattern" or cmd == "joke" or cmd == "funfact" or cmd == "question" then
    local ok, msg = MT.sharedAdd(cmd, rest)
    return ok, ok and (msg .. " (Saved to Shared Memory.)") or msg
  end
  if cmd == "fav" or cmd == "favorite" or cmd == "favourite" then
    local k, v = kvSplit(rest)
    if not k then return false, "Use: fav <thing> = <value>   e.g. fav color = teal" end
    k = favKey(k:lower())
    p.fav[k] = { v = v, t = t }
    return true, "Saved your favorite " .. k .. "."
  elseif cmd == "fact" or cmd == "my" then
    local k, v = kvSplit(rest)
    if not k then return false, "Use: fact <thing> = <value>   e.g. fact base = 120 64 -300" end
    p.my[k:lower()] = { v = v, verb = "is", t = t }
    return true, "Saved: your " .. k:lower() .. " is " .. v .. "."
  elseif cmd == "like" or cmd == "likes" then
    p.likes[rest:lower()] = { v = rest, t = t }; p.dislikes[rest:lower()] = nil
    return true, "Saved: you like " .. rest .. "."
  elseif cmd == "dislike" or cmd == "hate" then
    p.dislikes[rest:lower()] = { v = rest, t = t }; p.likes[rest:lower()] = nil
    return true, "Saved: you don't like " .. rest .. "."
  elseif cmd == "have" or cmd == "has" or cmd == "own" then
    p.has[rest:lower()] = { v = rest, t = t }
    return true, "Saved: you have " .. rest .. "."
  elseif cmd == "note" then addList(p.notes, rest, 2000); return true, "Note saved."
  elseif cmd == "plan" then addList(p.plans, rest, 40); return true, "Plan saved."
  elseif cmd == "want" then addList(p.wants, rest, 40); return true, "Saved."
  elseif cmd == "iam" then addList(p.iam, rest, 30); return true, "Saved: you're " .. rest .. "."
  elseif cmd == "name" then p.nick = rest; return true, "I'll call you " .. rest .. "."
  elseif cmd == "age" then
    local nn = tonumber(rest)
    if not nn then return false, "Age has to be a number." end
    p.age = { v = nn, t = t }
    return true, "Saved your age."
  elseif cmd == "birthday" then p.birthday = { v = rest, t = t }; return true, "Saved your birthday."
  elseif cmd == "lives" or cmd == "live" then
    local v = rest
    if not (v:find("^in ") or v:find("^at ") or v:find("^on ")) then v = "in " .. v end
    p.live = { v = v, t = t }
    return true, "Saved: you live " .. v .. "."
  elseif cmd == "from" then p.from = { v = rest, t = t }; return true, "Saved: you're from " .. rest .. "."
  elseif cmd == "job" then
    p.job = { v = rest:find("^work ") and rest or ("work as " .. rest), t = t }
    return true, "Saved your job."
  elseif cmd == "reply" or cmd == "trigger" then
    local k, v = kvSplit(rest)
    if not k then return false, "Use: reply <what you say> = <what I say>   e.g. reply gg = well played!" end
    p.triggers[normalize(k)] = { v = v, t = t }
    return true, "Saved your custom reply (only for you)."
  end
  return false, "I don't know the type \"" .. cmd .. "\". Start with one of the words shown above (fav, fact, like, note, ...)."
end

function MT.memSaved(msg)
  saveUser()
  UI.memStats = nil
  UI.memConfirm = nil
  UI.memMsg = { msg, T.bot }
end

function MT.memStartEdit(r)
  if not r then return end
  if not r.set then UI.memMsg = { "That one can't be edited.", T.err }; return end
  UI.memEdit = r
  UI.memConfirm = nil
  UI.ed:set(r.val)
  UI.memMsg = { "Editing. Enter saves, empty Enter cancels.", T.sys }
end

function MT.memDelete(r)
  if not r then return end
  if not r.del then UI.memMsg = { "Your profile name is your login, so it can't be deleted (you can edit it).", T.err }; return end
  if UI.memConfirm ~= r.id then
    UI.memConfirm = r.id
    UI.memMsg = { (UI.memTab == "shared" and "This removes it for everyone. " or "") .. "Press Delete again (or click Confirm delete).", T.err }
    return
  end
  r.del()
  MT.memSaved("Deleted.")
end

function MT.switchTab(tab)
  UI.memTab = tab
  UI.memGroup, UI.memSel, UI.memScroll = 1, 1, 0
  UI.memEdit, UI.memConfirm, UI.memSearch, UI.memStats = nil, nil, nil, nil
  UI.ed:set("")
  UI.memMsg = tab == "shared" and { "Shared Memory: things everyone on the server can use.", T.dim }
    or { "My Memory: things only you see. Fix anything I got wrong.", T.dim }
end

function MT.memSubmit()
  local text = trim(UI.ed.buf)
  local rows = MT.memFiltered()
  local low = text:lower()
  if not UI.memEdit and (low == "/shared" or low == "/mine" or low == "/personal" or low == "/memory") then
    MT.switchTab(low == "/shared" and "shared" or "personal")
    return
  end
  if UI.memEdit then
    if text == "" then
      UI.memMsg = { "Edit cancelled.", T.dim }
    else
      local ok, err = pcall(UI.memEdit.set, text)
      if ok then MT.memSaved("Saved.") else UI.memMsg = { "Couldn't save: " .. tostring(err), T.err } end
    end
    UI.memEdit = nil
    UI.ed:set("")
  elseif text:sub(1, 1) == "?" then
    UI.memSearch = trim(text:sub(2))
    if UI.memSearch == "" then UI.memSearch = nil end
    UI.memSel, UI.memScroll = 1, 0
    UI.ed:set("")
  elseif text ~= "" then
    local ok, msg = MT.memAdd(text)
    if ok then MT.memSaved(msg); UI.ed:set("") else UI.memMsg = { msg, T.err } end
  else
    MT.memStartEdit(rows[UI.memSel])
  end
end

function MT.memKey(ch, code)
  local ed = UI.ed
  local rows = MT.memFiltered()
  local page = math.max(1, H - 15)
  if code == 28 or code == 156 then MT.memSubmit()
  elseif code == 200 then UI.memSel = math.max(1, UI.memSel - 1); UI.memConfirm = nil
  elseif code == 208 then UI.memSel = math.min(math.max(1, #rows), UI.memSel + 1); UI.memConfirm = nil
  elseif code == 201 then UI.memSel = math.max(1, UI.memSel - page); UI.memConfirm = nil
  elseif code == 209 then UI.memSel = math.min(math.max(1, #rows), UI.memSel + page); UI.memConfirm = nil
  elseif code == 15 then
    UI.memGroup = UI.memGroup % #MT.groups() + 1
    UI.memSel, UI.memScroll, UI.memConfirm = 1, 0, nil
  elseif (code == 203 or code == 205) and ed.buf == "" and not UI.memEdit then
    MT.switchTab(UI.memTab == "shared" and "personal" or "shared")
  elseif code == 211 and ed.buf == "" and not UI.memEdit then MT.memDelete(rows[UI.memSel])
  elseif code == 14 then ed:backspace()
  elseif code == 211 then ed:delete()
  elseif code == 203 then ed.cur = math.max(0, ed.cur - 1)
  elseif code == 205 then ed.cur = math.min(unicode.len(ed.buf), ed.cur + 1)
  elseif code == 199 then ed.cur = 0
  elseif code == 207 then ed.cur = unicode.len(ed.buf)
  elseif ch and ch >= 32 and ch ~= 127 and not keyboard.isControlDown() then ed:insert(unicode.char(ch))
  else return end
  MT.drawMemory()
end

function MT.memTouch(x, y)
  for _, t in ipairs(UI.memTabs or {}) do
    if y == 2 and x >= t.x1 and x <= t.x2 then MT.switchTab(t.tab); return MT.drawMemory() end
  end
  for _, c in ipairs(UI.memChips or {}) do
    if y == 4 and x >= c.x1 and x <= c.x2 then
      UI.memGroup = c.i
      UI.memSel, UI.memScroll, UI.memConfirm = 1, 0, nil
      return MT.drawMemory()
    end
  end
  for _, b in ipairs(UI.memBtns or {}) do
    if y == H - 6 and x >= b.x1 and x <= b.x2 then
      local rows = MT.memFiltered()
      if b.action == "edit" then MT.memStartEdit(rows[UI.memSel])
      elseif b.action == "delete" then MT.memDelete(rows[UI.memSel])
      elseif b.action == "save" then MT.memSubmit()
      elseif b.action == "cancel" then UI.memEdit = nil; UI.ed:set(""); UI.memMsg = { "Edit cancelled.", T.dim } end
      return MT.drawMemory()
    end
  end
  for _, r in ipairs(UI.memRowPos or {}) do
    if y == r.y then
      if UI.memSel == r.idx and not UI.memEdit then MT.memStartEdit(MT.memFiltered()[r.idx])
      else UI.memSel = r.idx; UI.memConfirm = nil end
      return MT.drawMemory()
    end
  end
end

function MT.openMemory(tab)
  UI.mode = "memory"
  UI.ed = newEditor()
  MT.switchTab(tab or "personal")
  drawAll()
end

function MT.backToChat()
  UI.mode = "chat"
  UI.ed = newEditor()
  UI.memEdit = nil
  drawAll()
end

local function command(text)
  local cmd, arg = text:match("^/(%S+)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  local p = UI.user
  if cmd == "help" or cmd == "?" then pushMessage("B", HELP)
  elseif cmd == "facts" or cmd == "me" then pushMessage("B", Engine.summary())
  elseif cmd == "notes" then pushMessage("B", Engine.notes())
  elseif cmd == "plans" then pushMessage("B", Engine.plans())
  elseif cmd == "triggers" then pushMessage("B", Engine.triggers())
  elseif cmd == "forget" then
    if arg == "" then pushMessage("S", "Usage: /forget <thing>   e.g. /forget favorite color")
    else pushMessage("B", Engine.forget(arg:lower())); saveUser() end
  elseif cmd == "clear" then UI.lines = {}; UI.scroll = 0
  elseif cmd == "stats" then pushMessage("B", Engine.storageReport())
  elseif cmd == "memory" or cmd == "mem" or cmd == "mymemory" then return MT.openMemory("personal")
  elseif cmd == "shared" or cmd == "sharedmemory" then return MT.openMemory("shared")
  elseif cmd == "import" then
    local data, err = MT.loadSource(arg)
    pushMessage("B", data and Engine.importText(data, displayName()) or err)
  elseif cmd == "export" then
    if arg == "" then pushMessage("S", "Usage: /export <file>   e.g. /export /home/shared.txt")
    else
      local f, err = io.open(arg, "w")
      if not f then pushMessage("B", "Can't write " .. arg .. ": " .. tostring(err))
      else
        local text, n = Engine.exportText()
        f:write(text)
        f:close()
        pushMessage("B", "Exported " .. plural(n, "line") .. " of shared memory to " .. arg .. ".")
      end
    end
  elseif cmd == "switch" or cmd == "logout" then return logout()
  elseif cmd == "quit" or cmd == "exit" then saveUser(); UI.running = false; return
  elseif cmd == "deleteprofile" then
    if arg:lower() == p.name:lower() then
      local name = p.name
      pcall(Store.deleteProfile, p)
      UI.user = nil
      return logout({ "Deleted the profile \"" .. name .. "\" and all of its data.", T.sys })
    end
    pushMessage("S", "This permanently deletes your profile and chat logs. To confirm, type: /deleteprofile " .. p.name)
  else
    pushMessage("S", "Unknown command /" .. cmd .. ". Type /help.")
  end
  drawAll()
end

local function chatSubmit(text)
  text = trim(text)
  if text == "" then return end
  UI.hist[#UI.hist + 1] = text
  UI.histIdx = nil
  if text:sub(1, 1) == "/" then return command(text) end
  local low = text:lower():gsub("[%p]", "")
  if low == "memory" or low == "my memory" or low == "open memory" or low == "show memory" or low == "show me your memory" or low == "open your memory" then
    return MT.openMemory("personal")
  end
  if low == "shared memory" or low == "open shared memory" or low == "show shared memory" then
    return MT.openMemory("shared")
  end
  local p = UI.user
  pushMessage("U", text)
  drawChat()
  drawInput()
  UI.typing = true
  drawIndicator()
  local ok, reply = xpcall(Engine.respond, debug.traceback, text)
  if not ok then reply = "Oops, something in my circuits sparked: " .. tostring(reply):match("[^\n]*") end
  os.sleep(CFG.typingDelay)
  UI.typing = false
  local t = now()
  Engine.record("U", text, t)
  pcall(Store.appendLog, p, S.sid, "U", text)
  p.msgs = p.msgs + 1
  p.lastSeen = t
  botSay(reply)
  pcall(Store.saveProfile, p)
  UI.sinceRegSave = UI.sinceRegSave + 1
  if UI.sinceRegSave >= 10 then
    UI.sinceRegSave = 0
    if reg.users[p.key] then reg.users[p.key].lastSeen = t end
    pcall(Store.saveRegistry)
  end
  drawAll()
end

-- input ------------------------------------------------------------------
local function onKey(ch, code)
  if UI.mode == "memory" then return MT.memKey(ch, code) end
  local ed = UI.ed
  local before = ed.buf
  if code == 28 or code == 156 then
    local text = ed.buf
    if UI.mode == "chat" then ed:set(""); chatSubmit(text) else loginSubmit(text) end
    return
  elseif code == 14 then ed:backspace()
  elseif code == 211 then ed:delete()
  elseif code == 203 then ed.cur = math.max(0, ed.cur - 1)
  elseif code == 205 then ed.cur = math.min(unicode.len(ed.buf), ed.cur + 1)
  elseif code == 199 then ed.cur = 0
  elseif code == 207 then ed.cur = unicode.len(ed.buf)
  elseif code == 200 and UI.mode == "chat" then
    if #UI.hist > 0 then
      UI.histIdx = math.max(1, (UI.histIdx or (#UI.hist + 1)) - 1)
      ed:set(UI.hist[UI.histIdx])
    end
  elseif code == 208 and UI.mode == "chat" then
    if UI.histIdx then
      UI.histIdx = UI.histIdx + 1
      if UI.histIdx > #UI.hist then UI.histIdx = nil; ed:set("") else ed:set(UI.hist[UI.histIdx]) end
    end
  elseif code == 201 and UI.mode == "chat" then UI.scroll = UI.scroll + chatRows() - 2; drawChat(); return
  elseif code == 209 and UI.mode == "chat" then UI.scroll = math.max(0, UI.scroll - chatRows() + 2); drawChat(); return
  elseif ch and ch >= 32 and ch ~= 127 and not keyboard.isControlDown() then ed:insert(unicode.char(ch))
  else return end
  if UI.mode == "login" then
    if ed.buf ~= before then UI.loginConfirm = nil; UI.loginMsg = nil end
    drawLogin()
  else
    drawInput()
  end
end

local function onPaste(text)
  UI.ed:insert(text)
  if UI.mode == "login" then drawLogin() elseif UI.mode == "memory" then MT.drawMemory() else drawInput() end
end

local function onTouch(x, y)
  for _, b in ipairs(UI.buttons) do
    if y == b.y and x >= b.x1 and x <= b.x2 then
      if b.action == "quit" then saveUser(); UI.running = false
      elseif b.action == "switch" then logout()
      elseif b.action == "help" then pushMessage("B", HELP); drawAll()
      elseif b.action == "facts" then pushMessage("B", Engine.summary()); drawAll()
      elseif b.action == "memory" then MT.openMemory("personal")
      elseif b.action == "shared" then MT.openMemory("shared")
      elseif b.action == "chat" then MT.backToChat() end
      return
    end
  end
  if UI.mode == "memory" then return MT.memTouch(x, y) end
  if UI.mode == "login" then
    for _, r in ipairs(UI.loginRows) do
      if y == r.y and x >= r.x1 and x <= r.x2 then return login(r.key) end
    end
  end
end

local function onScroll(dir)
  if UI.mode == "memory" then
    UI.memSel = math.max(1, (UI.memSel or 1) - dir * 3)
    return MT.drawMemory()
  end
  if UI.mode ~= "chat" then return end
  UI.scroll = math.max(0, UI.scroll + dir * 3)
  drawChat()
end

-- main -------------------------------------------------------------------
local function main()
  Store.scan()
  if #Store.drives == 0 then error("No writable drives found. Connect a RAID or hard drive.", 0) end
  Store.loadRegistry()
  if not reg.born then reg.born = now(); Store.saveRegistry() end
  W, H = gpu.maxResolution()
  gpu.setResolution(W, H)
  term.setCursorBlink(false)
  drawAll()
  while UI.running do
    local ev = { event.pull(1) }
    local name = ev[1]
    if name == "key_down" then onKey(ev[3], ev[4])
    elseif name == "clipboard" then onPaste(ev[3])
    elseif name == "touch" then onTouch(ev[3], ev[4])
    elseif name == "scroll" then onScroll(ev[5])
    elseif name == "interrupted" then saveUser(); UI.running = false
    end
    if UI.running and clockStr(now()) ~= UI.lastClock then drawTop() end
  end
end

local ok, err = xpcall(main, debug.traceback)
if UI.user then pcall(saveUser) end
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
local w, h = gpu.getResolution()
gpu.fill(1, 1, w, h, " ")
term.setCursor(1, 1)
term.setCursorBlink(true)
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
