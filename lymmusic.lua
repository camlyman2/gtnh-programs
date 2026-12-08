--[[
  lymmusic.lua - Music player for GTNH / OpenComputers
  Plays real songs from Computronics cassette tapes (DFPWM audio).

  HOW IT WORKS
    * Every music tape keeps a small table of contents in its first 8 KB:
      each song's title, artist, where it starts on the tape and how long
      it is. The rest of the tape is the songs, one after another.
    * Songs are downloaded with the Internet Card STRAIGHT onto a tape
      (nothing goes on the hard drive), from a direct link to a .dfpwm
      file - a GitHub "Raw" link.
    * Any number of Tape Drives can be connected (touching the computer
      or on its cable network). Playlists can mix songs from different
      tapes; each song plays from whichever drive holds its tape. The
      sound comes out of that Tape Drive.

  TABS
    NOW PLAYING  current song, progress bar (click it to jump), controls,
                 shuffle / repeat / volume, up next
    LIBRARY      every drive and its tape: play songs, add them to a
                 playlist, delete songs, rename / compact / wipe tapes
    PLAYLISTS    make, rename, delete and reorder playlists
    UPLOAD       pick a tape, paste a link, type a title -> UPLOAD

  MAKING A SONG FILE (on your real PC)
    ffmpeg -i song.mp3 -ac 1 -ar 32768 -f dfpwm song.dfpwm
    Put song.dfpwm in a GitHub repo, open it there, click "Raw",
    copy that link. (A normal github.com/.../blob/... link is fixed
    automatically.)

  NEEDS: Computronics Tape Drive(s) + cassettes, Internet Card (uploads
         only), tier 2+ GPU and screen (tier 3 recommended)

  Run with:  lymmusic     (saved as /home/bin/lymmusic.lua)
  Quit with: Q            Switch tabs: click them, or the Tab key
  Keys:      Space play/pause, Left/Right prev/next, +/- volume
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
  saveFile = "/home/lymmusic.cfg",   -- playlists, volume, shuffle, repeat

  headerSize     = 8192,   -- bytes at the start of each tape for its song list
  bytesPerSecond = 4096,   -- DFPWM at 32768 Hz with the tape at normal speed

  tickInterval  = 0.05,    -- seconds between player checks
  frameInterval = 0.25,    -- seconds between screen updates
  scanInterval  = 2,       -- seconds between checks for swapped tapes
  endMargin     = 0.05,    -- stop this many seconds before a song's end so
                           -- the start of the next song doesn't leak in

  uploadChunk         = 16384,  -- bytes read from the internet per call
  uploadChunksPerTick = 16,
  connectTimeout      = 30,     -- seconds
  compactChunk        = 32768,
  compactChunksPerTick = 4,

  stopOnExit = true,       -- stop the music when the program quits
  visualizer = true,       -- bouncing bars on NOW PLAYING (just for looks)

  resolution = { 120, 40 },  -- tier 3; a tier 2 screen uses 80 x 25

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
    fieldBg    = 0x1F3F5F,
    selBg      = 0x24406A,
    btn        = 0x3A4058,
    btnGo      = 0x2ECC71,
    btnStop    = 0x8A2A2A,
    btnBlue    = 0x1F5FBF,
    visLow     = 0x00B7FF,
    visMid     = 0xC080FF,
    visHigh    = 0xFF5090,
  },
}

----------------------------------------------------------------
-- HELPERS
----------------------------------------------------------------
local C = config.colors
local gpu = component.gpu
local W, H = 120, 40
local HDR, BPS = config.headerSize, config.bytesPerSecond
local MAGIC = "LYMMUSIC1\n"

math.randomseed(math.floor((os.time() or 0) + computer.uptime() * 1000))

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function newId() return string.format("%04x%04x", math.random(0, 0xffff), math.random(0, 0xffff)) end

local function fmtSecs(s)
  s = math.max(0, math.floor(s or 0))
  if s >= 3600 then
    return string.format("%d:%02d:%02d", math.floor(s / 3600), math.floor(s % 3600 / 60), s % 60)
  end
  return string.format("%d:%02d", math.floor(s / 60), s % 60)
end
local function fmtTime(bytes) return fmtSecs((bytes or 0) / BPS) end   -- audio bytes -> m:ss

local function fmtMB(bytes)
  bytes = bytes or 0
  if bytes >= 1048576 then return string.format("%.2f MB", bytes / 1048576) end
  return string.format("%.0f KB", bytes / 1024)
end

local function fmtUptime(s)
  s = math.floor(s)
  return string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor((s % 3600) / 60), s % 60)
end

-- safe component call: nil if the method is missing or errors
local function call(p, m, ...)
  if not p then return nil end
  local okI, f = pcall(function() return p[m] end)
  if not okI or not f then return nil end
  local ok, r = pcall(f, ...)
  if ok then return r end
  return nil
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
local function visColor(t)
  if t < 0.5 then return mix(C.visLow, C.visMid, t / 0.5) end
  return mix(C.visMid, C.visHigh, (t - 0.5) / 0.5)
end

----------------------------------------------------------------
-- SAVED SETTINGS
----------------------------------------------------------------
-- playlist = { name=, items={ entry, ... } }
-- entry    = { tape=<tape id>, track=<song id>, title=, artist=, len= }
local S = {
  volume     = 1.0,
  shuffle    = false,
  repeatMode = "all",   -- "all" / "one" / "off"
  playlists  = {},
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
  if f then
    local txt = f:read("*a")
    f:close()
    local ok, t = pcall(serialization.unserialize, txt)
    if ok and type(t) == "table" then
      for k, v in pairs(t) do S[k] = v end
    end
  end
  S.volume = clamp(tonumber(S.volume) or 1, 0, 1)
  if S.repeatMode ~= "all" and S.repeatMode ~= "one" and S.repeatMode ~= "off" then S.repeatMode = "all" end
  if type(S.playlists) ~= "table" then S.playlists = {} end
  for i = #S.playlists, 1, -1 do
    local pl = S.playlists[i]
    if type(pl) ~= "table" then table.remove(S.playlists, i)
    else
      pl.name = tostring(pl.name or "Playlist")
      if type(pl.items) ~= "table" then pl.items = {} end
    end
  end
end
loadSettings()

----------------------------------------------------------------
-- STATUS LINE
----------------------------------------------------------------
local status = { text = "", color = C.dim }
local function say(text, color)
  status.text = "[" .. fmtUptime(computer.uptime()) .. "] " .. tostring(text)
  status.color = color or C.text
end

----------------------------------------------------------------
-- TAPE DRIVES + TABLE OF CONTENTS
----------------------------------------------------------------
-- drive = { addr=, proxy=, ready=, label=, size=, sig=,
--           toc=  (music tape) { v=1, id=, tracks={ {id,title,artist,start,len} } }
--           blank=true (empty tape) / foreign=true (other data), err= }
local drives, byAddr = {}, {}
local J = nil            -- the running tape job (upload or compact), one at a time
local failJob            -- defined with the jobs

local function busy(d) return J ~= nil and J.d == d end

-- move the tape to an exact byte position
local function gotoPos(p, pos)
  pos = math.max(0, math.floor(pos))
  local cur = call(p, "getPosition")
  if type(cur) == "number" then
    if cur ~= pos then pcall(p.seek, pos - cur) end
    return
  end
  -- no getPosition: rewind all the way, then go forward
  local size = call(p, "getSize") or 0
  pcall(p.seek, -(size + 1))
  if pos > 0 then pcall(p.seek, pos) end
end

local function sortTracks(toc)
  table.sort(toc.tracks, function(a, b) return a.start < b.start end)
end

local function dataEnd(toc)          -- first byte after the last song
  local e = HDR
  for _, t in ipairs(toc.tracks) do e = math.max(e, t.start + t.len) end
  return e
end

local function usedBytes(toc)
  local n = 0
  for _, t in ipairs(toc.tracks) do n = n + t.len end
  return n
end

local function freeBytes(d)
  if d.blank then return math.max(0, (d.size or 0) - HDR) end
  if not d.toc or not d.size then return 0 end
  return math.max(0, d.size - dataEnd(d.toc))
end

local function gapBytes(d)           -- space left behind by deleted songs
  if not d.toc then return 0 end
  return dataEnd(d.toc) - HDR - usedBytes(d.toc)
end

local function writeTOC(d, toc)
  local s = MAGIC .. serialization.serialize(toc) .. "\0"
  if #s > HDR then return false, "this tape's song list is full (too many songs or very long names)" end
  gotoPos(d.proxy, 0)
  local ok, err = pcall(d.proxy.write, s)
  if not ok then return false, "tape write failed: " .. tostring(err) end
  d.toc, d.blank, d.foreign, d.err = toc, false, false, nil
  return true
end

local function sigOf(d)
  if not call(d.proxy, "isReady") then return "empty" end
  return tostring(call(d.proxy, "getLabel")) .. "|" .. tostring(call(d.proxy, "getSize"))
end

-- read a drive's tape: its label, size and table of contents
local function loadDrive(d)
  local p = d.proxy
  d.toc, d.blank, d.foreign, d.err = nil, false, false, nil
  d.ready = call(p, "isReady") and true or false
  d.label = d.ready and (call(p, "getLabel") or "") or nil
  d.size  = d.ready and (call(p, "getSize") or 0) or nil
  d.sig   = sigOf(d)
  if not d.ready then return end
  gotoPos(p, 0)
  local ok, raw = pcall(p.read, HDR)
  if not ok or type(raw) ~= "string" then d.err = "could not read the tape"; return end
  if raw:sub(1, #MAGIC) == MAGIC then
    local body = raw:sub(#MAGIC + 1)
    local z = body:find("\0", 1, true)
    if z then body = body:sub(1, z - 1) end
    local ok2, t = pcall(serialization.unserialize, body)
    if ok2 and type(t) == "table" and type(t.tracks) == "table" and t.id then
      sortTracks(t)
      d.toc = t
      return
    end
    d.foreign, d.err = true, "song list damaged - WIPE the tape to reuse it"
    return
  end
  if raw:find("[^\0]") then d.foreign = true else d.blank = true end
end

local function driveIndex(d)
  for i, x in ipairs(drives) do if x == d then return i end end
  return 0
end

local function tapeName(d)
  if not d or not d.ready then return "(no tape)" end
  local l = trim(d.label)
  if l == "" then l = "Unnamed tape" end
  return l
end

local function driveName(d) return "Drive " .. driveIndex(d) .. ": " .. tapeName(d) end

local function findTape(id)
  if not id then return nil end
  for _, d in ipairs(drives) do
    if d.toc and d.toc.id == id then return d end
  end
  return nil
end

-- entry -> drive, song (nil if its tape isn't in a drive)
local function findTrack(e)
  if not e then return nil end
  local d = findTape(e.tape)
  if not d then return nil end
  for _, t in ipairs(d.toc.tracks) do
    if t.id == e.track then return d, t end
  end
  return d, nil
end

local function entryFor(d, t)
  return { tape = d.toc.id, track = t.id, title = t.title, artist = t.artist, len = t.len }
end

----------------------------------------------------------------
-- PLAYER
----------------------------------------------------------------
-- queue = list of entries, order = play order (indexes into queue),
-- oi = position in order of the current song
local P = {
  state = "stopped",      -- "playing" / "paused" / "stopped"
  queue = {}, order = {}, oi = 0,
  source = "", sourceRef = nil,
  drive = nil, track = nil,
  offset = 0,             -- bytes into the song (when paused / at start)
  startedAt = 0,
}

local function curEntry() return P.queue[P.order[P.oi] or 0] end

-- bytes played into the current song
local function curOffset()
  if not P.track then return 0 end
  if P.state ~= "playing" then return P.offset end
  local pos = call(P.drive.proxy, "getPosition")
  if type(pos) == "number" then return pos - P.track.start end
  -- no getPosition: estimate from time (uptime counts game ticks, like the tape)
  return P.offset + (computer.uptime() - P.startedAt) * BPS
end

local function stopDrive()
  if P.drive then call(P.drive.proxy, "stop") end
end

local function stopPlayer(why)
  stopDrive()
  P.state, P.offset = "stopped", 0
  if why then say(why, C.warn) end
end

local function startTrack(d, t, offset)
  if busy(d) then return false, tapeName(d) .. " is busy (" .. J.kind .. ")" end
  if P.drive and P.drive ~= d then stopDrive() end
  local p = d.proxy
  call(p, "stop")
  offset = clamp(math.floor(offset or 0), 0, t.len)
  gotoPos(p, t.start + offset)
  call(p, "setSpeed", 1.0)
  call(p, "setVolume", S.volume)
  call(p, "play")
  P.drive, P.track, P.offset = d, t, offset
  P.startedAt, P.state = computer.uptime(), "playing"
  return true
end

local function buildOrder(first)
  local n = #P.queue
  P.order = {}
  if S.shuffle then
    local rest = {}
    for i = 1, n do if i ~= first then rest[#rest + 1] = i end end
    for i = #rest, 2, -1 do
      local j = math.random(1, i)
      rest[i], rest[j] = rest[j], rest[i]
    end
    if first then P.order[1] = first end
    for _, i in ipairs(rest) do P.order[#P.order + 1] = i end
    P.oi = 1
  else
    for i = 1, n do P.order[i] = i end
    P.oi = first or 1
  end
end

-- play the song at position oi in the play order; songs whose tape
-- isn't in a drive are skipped (in direction dir)
local function playAt(oi, dir)
  dir = dir or 1
  local n = #P.order
  if n == 0 then stopPlayer(); return false end
  for _ = 1, n do
    oi = ((oi - 1) % n) + 1
    local d, t = findTrack(P.queue[P.order[oi]])
    if d and t then
      local ok, err = startTrack(d, t, 0)
      if ok then P.oi = oi; return true end
      say(err, C.bad)
    end
    oi = oi + dir
  end
  stopPlayer("None of these songs' tapes are in a drive")
  return false
end

local function advance(dir, auto)
  if #P.order == 0 then stopPlayer(); return end
  if auto and S.repeatMode == "one" then playAt(P.oi, 1); return end
  local ni = P.oi + dir
  if ni > #P.order then
    if auto and S.repeatMode == "off" then
      stopPlayer("Finished " .. P.source)
      P.oi = 1
      return
    end
    if S.shuffle then buildOrder(nil) end   -- fresh shuffle every time round
    ni = 1
  elseif ni < 1 then
    ni = #P.order
  end
  playAt(ni, dir)
end

local function playQueue(entries, first, source, ref)
  if #entries == 0 then say("Nothing to play", C.warn); return end
  local q = {}
  for i, e in ipairs(entries) do q[i] = e end   -- copy: editing a playlist won't break the queue
  P.queue, P.source, P.sourceRef = q, source, ref
  buildOrder(first)
  playAt(P.oi, 1)
end

local function togglePlay()
  if P.state == "playing" then
    P.offset = clamp(curOffset(), 0, P.track.len)
    stopDrive()
    P.state = "paused"
  elseif P.state == "paused" then
    local d, t = findTrack(curEntry())
    if d and t then
      local ok, err = startTrack(d, t, P.offset)
      if not ok then say(err, C.bad) end
    else
      playAt(P.oi, 1)
    end
  elseif #P.order > 0 then
    playAt(P.oi > 0 and P.oi or 1, 1)
  else
    say("Pick a song in LIBRARY, or a playlist in PLAYLISTS", C.warn)
  end
end

local function prevTrack()
  if P.state ~= "stopped" and P.track and curOffset() > 3 * BPS then
    local ok, err = startTrack(P.drive, P.track, 0)
    if not ok then say(err, C.bad) end
  else
    advance(-1, false)
  end
end

local function seekFrac(f)
  local e = curEntry()
  if not e then return end
  local d, t = findTrack(e)
  if not (d and t) then say("That song's tape isn't in a drive", C.warn); return end
  local off = math.floor(clamp(f, 0, 1) * t.len)
  if P.state == "paused" then
    P.drive, P.track, P.offset = d, t, off
  else
    local ok, err = startTrack(d, t, off)
    if not ok then say(err, C.bad) end
  end
end

local function setVol(v)
  S.volume = clamp(math.floor(v * 20 + 0.5) / 20, 0, 1)
  if P.drive then call(P.drive.proxy, "setVolume", S.volume) end
  save()
end

local function toggleShuffle()
  S.shuffle = not S.shuffle
  save()
  if #P.queue > 0 then buildOrder(P.order[P.oi]) end
end

local function cycleRepeat()
  S.repeatMode = ({ all = "one", one = "off", off = "all" })[S.repeatMode] or "all"
  save()
end

local function tickPlayer()
  if P.state ~= "playing" then return end
  local p = P.drive.proxy
  if not call(p, "isReady") then
    stopPlayer("The tape was taken out of the drive")
    P.drive.sig = nil
    return
  end
  local off = curOffset()
  if off >= P.track.len - config.endMargin * BPS then
    call(p, "stop")
    advance(1, true)
    return
  end
  -- stopped from the drive's own GUI, or ran off the end of the tape?
  if computer.uptime() - P.startedAt > 1 and call(p, "getState") == "STOPPED" then
    if call(p, "isEnd") then
      advance(1, true)
    else
      P.offset = clamp(off, 0, P.track.len)
      P.state = "paused"
      say("Stopped from the drive - press PLAY to carry on", C.warn)
    end
  end
end

-- pause the music on drive d while fn() moves its tape, then carry on
local function withTape(d, fn)
  local resume = (P.drive == d and P.state == "playing")
  local off = resume and curOffset() or 0
  if resume then stopDrive() end
  fn()
  if resume then
    local dd, t = findTrack(curEntry())
    if dd == d and t then startTrack(d, t, off) else P.state = "stopped" end
  end
end

----------------------------------------------------------------
-- DRIVE SCANNING
----------------------------------------------------------------
local lastScan = -math.huge

local function scanDrives(force)
  lastScan = computer.uptime()
  local seen = {}
  for addr in component.list("tape_drive") do
    seen[addr] = true
    if not byAddr[addr] then
      local d = { addr = addr, proxy = component.proxy(addr) }
      byAddr[addr] = d
      drives[#drives + 1] = d
    end
  end
  for i = #drives, 1, -1 do
    local d = drives[i]
    if not seen[d.addr] then
      if P.drive == d then stopPlayer("A tape drive was disconnected"); P.drive, P.track = nil, nil end
      if busy(d) then failJob("the tape drive was disconnected") end
      byAddr[d.addr] = nil
      table.remove(drives, i)
    end
  end
  table.sort(drives, function(a, b) return a.addr < b.addr end)
  for _, d in ipairs(drives) do
    -- reading a tape's song list moves the tape, so never while it plays or works
    if not busy(d) and not (P.drive == d and P.state == "playing") then
      if force or sigOf(d) ~= d.sig then loadDrive(d) end
    end
  end
end

----------------------------------------------------------------
-- PLAYLISTS + LIBRARY ACTIONS
----------------------------------------------------------------
local function removeFromPlaylists(tapeId, trackId)   -- trackId nil = whole tape
  for _, pl in ipairs(S.playlists) do
    for i = #pl.items, 1, -1 do
      local e = pl.items[i]
      if e.tape == tapeId and (trackId == nil or e.track == trackId) then table.remove(pl.items, i) end
    end
  end
  save()
end

local function addToPlaylist(pl, d, t)
  pl.items[#pl.items + 1] = entryFor(d, t)
  save()
  say("Added '" .. t.title .. "' to " .. pl.name, C.good)
end

local function playTape(d, idx)
  local list = {}
  for i, t in ipairs(d.toc.tracks) do list[i] = entryFor(d, t) end
  playQueue(list, idx, "tape " .. tapeName(d), d)
end

local function deleteTrack(d, idx)
  local t = d.toc.tracks[idx]
  if not t then return end
  table.remove(d.toc.tracks, idx)
  local ok, err = writeTOC(d, d.toc)
  if not ok then
    table.insert(d.toc.tracks, idx, t)
    say(err, C.bad)
    return
  end
  removeFromPlaylists(d.toc.id, t.id)
  say("Deleted '" .. t.title .. "'" .. (gapBytes(d) > 0 and " - COMPACT the tape to reuse its space" or ""), C.warn)
end

local function wipeTape(d)
  local oldId = d.toc and d.toc.id
  if P.drive == d and P.state ~= "stopped" then stopPlayer() end
  local ok, err = writeTOC(d, { v = 1, id = newId(), tracks = {} })
  if not ok then say(err, C.bad); return end
  if oldId then removeFromPlaylists(oldId) end
  say("Wiped " .. tapeName(d) .. " - ready for new songs", C.warn)
end

local function renameTape(d, name)
  name = trim(name)
  if name == "" then name = "Music Tape" end
  call(d.proxy, "setLabel", name)
  d.label = name
  d.sig = sigOf(d)
  say("Renamed the tape to " .. name, C.good)
end

----------------------------------------------------------------
-- JOBS: UPLOAD + COMPACT
----------------------------------------------------------------
local U = { url = "", title = "", artist = "", target = nil, msg = nil, msgColor = C.dim }

failJob = function(why)
  if not J then return end
  if J.req then pcall(J.req.close) end
  local kind = J.kind
  J = nil
  local m = (kind == "upload" and "Upload failed: " or "Compact stopped: ") .. why
  if kind == "upload" then U.msg, U.msgColor = m, C.bad end
  say(m, C.bad)
  computer.beep(400, 0.2)
end

local function cancelJob()
  if not J then return end
  if J.req then pcall(J.req.close) end
  local kind = J.kind
  J = nil
  if kind == "upload" then U.msg, U.msgColor = "Upload cancelled - nothing was added to the tape", C.warn end
  say(kind .. " cancelled", C.warn)
end

local function uploadTargets()
  local t = {}
  for _, d in ipairs(drives) do
    if d.ready and (d.toc or d.blank) then t[#t + 1] = d end
  end
  return t
end

local function uploadTarget()
  local list = uploadTargets()
  for _, d in ipairs(list) do if d == U.target then return d end end
  U.target = list[1]
  return U.target
end

local function cycleTarget(dir)
  local list = uploadTargets()
  if #list == 0 then return end
  local cur = 1
  for i, d in ipairs(list) do if d == uploadTarget() then cur = i end end
  U.target = list[(cur - 1 + dir) % #list + 1]
end

-- github.com/U/R/blob/branch/file -> raw.githubusercontent.com/U/R/branch/file
local function fixUrl(url)
  url = trim(url)
  local repo, rest = url:match("^https?://github%.com/([^/]+/[^/]+)/blob/(.+)$")
  if repo then
    rest = rest:gsub("%?.*$", "")
    return "https://raw.githubusercontent.com/" .. repo .. "/" .. rest, true
  end
  return url, false
end

local function titleFromUrl(url)
  local path = url:gsub("[?#].*$", "")
  local name = path:match("([^/]+)$") or ""
  name = name:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  name = name:gsub("%.[Dd][Ff][Pp][Ww][Mm]$", ""):gsub("[_]", " ")
  return trim(name)
end

local function looksLikeWebPage(chunk)
  local s = chunk:sub(1, 64):lower():gsub("^%s+", "")
  return s:find("^<!doctype") or s:find("^<html") or s:find("^<%?xml") or s:find("^<head") or s:find("^<body")
end

local function contentLength(headers)
  if type(headers) ~= "table" then return nil end
  for k, v in pairs(headers) do
    if tostring(k):lower() == "content-length" then
      if type(v) == "table" then v = v[1] end
      return tonumber(v)
    end
  end
  return nil
end

local function startUpload()
  if J then U.msg, U.msgColor = "Wait - a " .. J.kind .. " is already running", C.warn; return end
  local inet = component.isAvailable("internet") and component.internet or nil
  if not inet then U.msg, U.msgColor = "No Internet Card in this computer", C.bad; return end
  if call(inet, "isHttpEnabled") == false then
    U.msg, U.msgColor = "HTTP is turned off on this server's Internet Cards", C.bad
    return
  end
  local url, fixed = fixUrl(U.url)
  if not url:match("^https?://") then
    U.msg, U.msgColor = "Paste the Raw link to the .dfpwm file first (it starts with https://)", C.bad
    return
  end
  U.url = url
  local title = trim(U.title)
  if title == "" then title = titleFromUrl(url) end
  if title == "" then title = "Untitled" end
  local d = uploadTarget()
  if not d then U.msg, U.msgColor = "No tape to upload to - put a tape in a Tape Drive", C.bad; return end
  if P.drive == d and P.state ~= "stopped" then stopPlayer("Music stopped - uploading onto that tape") end
  if d.blank then
    local ok, err = writeTOC(d, { v = 1, id = newId(), tracks = {} })
    if not ok then U.msg, U.msgColor = err, C.bad; return end
    if trim(d.label) == "" then renameTape(d, "Music Tape") end
  end
  local start = dataEnd(d.toc)
  local free = d.size - start
  if free < BPS then
    U.msg, U.msgColor = "That tape is full - pick another tape, or delete songs + COMPACT in LIBRARY", C.bad
    return
  end
  local ok, req = pcall(inet.request, url, nil, { ["User-Agent"] = "lymmusic (OpenComputers)" })
  if not ok or not req then ok, req = pcall(inet.request, url) end
  if not ok or not req then
    U.msg, U.msgColor = "Could not start the download: " .. tostring(req), C.bad
    return
  end
  J = { kind = "upload", d = d, req = req, stage = "connect", t0 = computer.uptime(),
        start = start, free = free, written = 0, total = nil,
        title = title, artist = trim(U.artist) }
  U.msg, U.msgColor = (fixed and "Fixed the GitHub link to its Raw version. " or "") .. "Connecting...", C.accent
end

local function finishUpload()
  pcall(J.req.close)
  local j = J
  if j.written < BPS / 4 then failJob("the download was empty"); return end
  local t = { id = newId(), title = j.title, artist = j.artist, start = j.start, len = j.written }
  local toc = j.d.toc
  toc.tracks[#toc.tracks + 1] = t
  local ok, err = writeTOC(j.d, toc)
  if not ok then table.remove(toc.tracks); failJob(err); return end
  sortTracks(toc)
  gotoPos(j.d.proxy, 0)
  J = nil
  U.msg, U.msgColor = "Done! '" .. t.title .. "' (" .. fmtTime(t.len) .. ") is on " .. tapeName(j.d) ..
    " - " .. fmtTime(freeBytes(j.d)) .. " free", C.good
  say("Uploaded '" .. t.title .. "' to " .. driveName(j.d), C.good)
  U.url, U.title, U.artist = "", "", ""
  computer.beep(1200, 0.1)
end

local function stepUpload()
  local now = computer.uptime()
  if J.stage == "connect" then
    local ok, res, err = pcall(J.req.finishConnect)
    if not ok then failJob("could not connect (" .. tostring(res) .. ")")
    elseif res then J.stage = "headers"
    elseif res == nil then failJob("could not connect (" .. tostring(err) .. ")")
    elseif now - J.t0 > config.connectTimeout then failJob("timed out connecting") end
    return
  end

  if J.stage == "headers" then
    local ok, code, message, headers = pcall(J.req.response)
    if ok and code then
      if code < 200 or code >= 300 then
        failJob("the server answered " .. tostring(code) .. " " .. tostring(message or "") ..
          (code == 404 and " - check the link" or ""))
        return
      end
      J.total = contentLength(headers)
      if J.total and J.total > J.free then
        failJob("the song is " .. fmtTime(J.total) .. " (" .. fmtMB(J.total) .. ") but the tape only has " ..
          fmtTime(J.free) .. " free")
        return
      end
    elseif now - J.t0 < config.connectTimeout then
      return                                -- no answer yet, keep waiting
    end
    gotoPos(J.d.proxy, J.start)
    J.stage = "receive"
    U.msg, U.msgColor = "Downloading onto " .. tapeName(J.d) .. "...", C.accent
    return
  end

  -- receive: internet -> tape, chunk by chunk
  for _ = 1, config.uploadChunksPerTick do
    local ok, chunk, err = pcall(J.req.read, config.uploadChunk)
    if not ok then failJob("the download broke off (" .. tostring(chunk) .. ")"); return end
    if chunk == nil then
      if err then failJob("the download broke off (" .. tostring(err) .. ")") else finishUpload() end
      return
    end
    if #chunk == 0 then return end         -- nothing arrived yet
    if J.written == 0 and looksLikeWebPage(chunk) then
      failJob("that link gives a web page, not the song - use the Raw link")
      return
    end
    if J.written + #chunk > J.free then
      failJob("the tape filled up - the song is longer than the free space (" .. fmtTime(J.free) .. ")")
      return
    end
    local okW, e = pcall(J.d.proxy.write, chunk)
    if not okW then failJob("tape write failed (" .. tostring(e) .. ")"); return end
    J.written = J.written + #chunk
  end
end

local function startCompact(d)
  if J then say("Wait - a " .. J.kind .. " is already running", C.warn); return end
  if not d.toc then return end
  if gapBytes(d) <= 0 then say(tapeName(d) .. " has no gaps - nothing to compact", C.dim); return end
  if P.drive == d and P.state ~= "stopped" then stopPlayer("Music stopped - compacting that tape") end
  sortTracks(d.toc)
  local moves, cursor, total = {}, HDR, 0
  for _, t in ipairs(d.toc.tracks) do
    if t.start > cursor then
      moves[#moves + 1] = { t = t, src = t.start, dst = cursor, done = 0 }
      total = total + t.len
    end
    cursor = cursor + t.len
  end
  J = { kind = "compact", d = d, moves = moves, mi = 1, copied = 0, total = total }
  say("Compacting " .. tapeName(d) .. " - don't take the tape out", C.accent)
end

-- slide each song back to close the gaps. Copying front to back is safe
-- even when a song overlaps its new place, because it only ever moves back.
local function stepCompact()
  local p = J.d.proxy
  for _ = 1, config.compactChunksPerTick do
    local m = J.moves[J.mi]
    if not m then
      gotoPos(p, 0)
      say("Compacted " .. tapeName(J.d) .. " - " .. fmtTime(freeBytes(J.d)) .. " free now", C.good)
      J = nil
      return
    end
    local n = math.min(config.compactChunk, m.t.len - m.done)
    gotoPos(p, m.src + m.done)
    local ok, data = pcall(p.read, n)
    if not ok or type(data) ~= "string" or #data == 0 then failJob("could not read the tape"); return end
    gotoPos(p, m.dst + m.done)
    local okW, e = pcall(p.write, data)
    if not okW then failJob("tape write failed (" .. tostring(e) .. ")"); return end
    m.done = m.done + #data
    J.copied = J.copied + #data
    if m.done >= m.t.len then
      m.t.start = m.dst
      local okT, err = writeTOC(J.d, J.d.toc)
      if not okT then failJob(err); return end
      J.mi = J.mi + 1
    end
  end
end

----------------------------------------------------------------
-- SCREEN: buffered rows (only rows that changed are redrawn)
----------------------------------------------------------------
local curBg, curFg
local function setBg(c) if c ~= curBg then gpu.setBackground(c); curBg = c end end
local function setFg(c) if c ~= curFg then gpu.setForeground(c); curFg = c end end

local frameRows, lastSig = {}, {}
local spans = { { 2, 118 } }        -- the parts of rows 4..H-3 this tab draws into

local function fit(text, width)
  text = tostring(text or "")
  if width <= 0 then return "" end
  local len = unicode.len(text)
  if len > width then return unicode.sub(text, 1, width) end
  return text .. string.rep(" ", width - len)
end

local function put(x, y, text, fg, bg)
  local r = frameRows[y]
  if not r then r = {}; frameRows[y] = r end
  r[#r + 1] = { x, tostring(text), fg or C.text, bg or C.background }
end

local function field(x, y, width, text, fg, bg) put(x, y, fit(text, width), fg, bg) end

local function flush()
  for y = 1, H do
    if y <= 2 or (y >= 4 and y <= H - 3) or y >= H - 1 then
      local r = frameRows[y]
      local parts = {}
      if r then
        for i, s in ipairs(r) do parts[i] = s[1] .. "\1" .. s[2] .. "\1" .. s[3] .. "\1" .. s[4] end
      end
      local sig = table.concat(parts, "\2")
      if sig ~= lastSig[y] then
        lastSig[y] = sig
        setBg(y == 1 and C.accent or C.background)
        if y <= 2 or y >= H - 1 then gpu.fill(1, y, W, 1, " ")
        else for _, s in ipairs(spans) do gpu.fill(s[1], y, s[2], 1, " ") end end
        for _, s in ipairs(r or {}) do
          setBg(s[4]); setFg(s[3])
          gpu.set(s[1], y, s[2])
        end
      end
    end
  end
  frameRows = {}
end

local function panel(x, y, w, h, title)
  setBg(C.background); setFg(C.border)
  gpu.fill(x, y, w, h, " ")
  gpu.set(x, y, "┌" .. string.rep("─", w - 2) .. "┐")
  gpu.set(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘")
  gpu.fill(x, y + 1, 1, h - 2, "│")
  gpu.fill(x + w - 1, y + 1, 1, h - 2, "│")
  if title then setFg(C.accent); gpu.set(x + 2, y, " " .. title .. " ") end
end

-- clickable areas, rebuilt every frame
local hits, scrollZones = {}, {}
local function onClick(x, y, w, h, fn) hits[#hits + 1] = { x, y, w, h, fn } end
local function inside(tx, ty, x, y, w, h) return tx >= x and tx < x + w and ty >= y and ty < y + h end

-- button; fn = nil/false draws it greyed out. Returns the x after it.
local function button(x, y, w, text, fg, bg, fn, h)
  h = h or 1
  if not fn then fg, bg = C.dim, C.barBg end
  local pad = math.max(0, math.floor((w - unicode.len(text)) / 2))
  for i = 0, h - 1 do
    put(x, y + i, fit(i == math.floor(h / 2) and (string.rep(" ", pad) .. text) or "", w), fg, bg)
  end
  if fn then onClick(x, y, w, h, fn) end
  return x + w + 1
end

local function bar(x, y, w, frac, color)
  local n = math.floor(clamp(frac or 0, 0, 1) * w + 0.5)
  if n > 0 then put(x, y, string.rep("█", n), color, C.barBg) end
  if n < w then put(x + n, y, string.rep(" ", w - n), C.text, C.barBg) end
end

----------------------------------------------------------------
-- UI STATE + TEXT INPUT
----------------------------------------------------------------
local ui = {
  tab = "player",
  input = nil,           -- { target=, key=, max=, onEnter= } while typing
  libDrive = nil, libTrack = 1,
  plSel = 1, plItem = 1, addTo = 1,
  rename = nil,
  scroll = {},
  confirm = nil,         -- { key=, at= } for "click again to confirm"
}

-- fresh = the old text is "selected": the first key or paste replaces it
local function focusInput(target, key, maxLen, onEnter)
  ui.input = { target = target, key = key, max = maxLen or 60, onEnter = onEnter,
               fresh = tostring(target[key] or "") ~= "" }
end

local function inputBox(x, y, w, target, key, maxLen, onEnter, placeholder)
  local v = tostring(target[key] or "")
  local focused = ui.input and ui.input.target == target and ui.input.key == key
  if focused and ui.input.fresh then
    local s = v
    if unicode.len(s) > w - 1 then s = "…" .. unicode.sub(s, -(w - 2)) end
    put(x, y, s, 0x000000, 0xFFFFFF)
    field(x + unicode.len(s), y, w - unicode.len(s), "_", 0x000000, C.accent)
  elseif focused then
    local s = v .. "_"
    if unicode.len(s) > w then s = "…" .. unicode.sub(s, -(w - 1)) end
    field(x, y, w, s, 0x000000, C.accent)
  elseif v == "" and placeholder then
    field(x, y, w, placeholder, C.dim, C.fieldBg)
  else
    local s = v
    if unicode.len(s) > w then s = unicode.sub(s, 1, w - 1) .. "…" end
    field(x, y, w, s, 0xFFFFFF, C.fieldBg)
  end
  onClick(x, y, w, 1, function() focusInput(target, key, maxLen, onEnter) end)
end

local function confirmed(key)
  local now = computer.uptime()
  if ui.confirm and ui.confirm.key == key and now - ui.confirm.at < 4 then ui.confirm = nil; return true end
  ui.confirm = { key = key, at = now }
  return false
end

local function confirming(key)
  return ui.confirm and ui.confirm.key == key and computer.uptime() - ui.confirm.at < 4
end

-- scrolling list: rows visible items of height ih
local function list(id, x, y, w, rows, count, drawRow, onPick, ih)
  ih = ih or 1
  local off = clamp(ui.scroll[id] or 0, 0, math.max(0, count - rows))
  ui.scroll[id] = off
  for r = 1, rows do
    local i = off + r
    local ry = y + (r - 1) * ih
    if i <= count then
      drawRow(i, x, ry, w)
      onClick(x, ry, w, ih, function() onPick(i) end)
    else
      for k = 0, ih - 1 do field(x, ry + k, w, "") end
    end
  end
  if count > rows then
    put(x + w - 1, y, off > 0 and "▲" or " ", C.accent)
    put(x + w - 1, y + rows * ih - 1, off + rows < count and "▼" or " ", C.accent)
  end
  scrollZones[#scrollZones + 1] = { x, y, w, rows * ih, id }
end

local function libWidth() return clamp(math.floor(W * 0.36), 30, 46) end

----------------------------------------------------------------
-- TAB: NOW PLAYING
----------------------------------------------------------------
local VIS = {}

local function renderVis(x, y, w, rows, playing)
  local cols = math.floor(w / 3)
  for c = 1, cols do
    local v = VIS[c] or 0
    if playing then v = v * 0.35 + math.random() * 0.65 else v = v * 0.5 end
    VIS[c] = v
  end
  for r = 1, rows do
    local level = rows - r + 1                     -- 1 = bottom row
    local s = {}
    for c = 1, cols do
      s[c] = (VIS[c] * rows + 0.3 >= level) and "██ " or "   "
    end
    field(x, y + r - 1, w, table.concat(s), visColor((level - 0.5) / rows))
  end
end

local function renderPlayer()
  local x, w = 3, W - 4
  local e = curEntry()
  local playing = P.state == "playing"

  local stTxt, stC = "■ STOPPED", C.dim
  if playing then stTxt, stC = "▶ PLAYING", C.good
  elseif P.state == "paused" then stTxt, stC = "▌▌ PAUSED", C.warn end
  field(x, 4, w, stTxt, stC)
  if e then
    field(x, 5, w, "♪ " .. tostring(e.title), 0xFFFFFF)
    field(x, 6, w, (e.artist and e.artist ~= "") and ("  " .. e.artist) or "", C.dim)
    local where = (P.drive and P.state ~= "stopped") and ("   •   " .. driveName(P.drive)) or ""
    field(x, 7, w, "From " .. P.source .. "   •   song " .. P.oi .. " of " .. #P.order .. where, C.dim)
  else
    field(x, 5, w, "Nothing playing", 0xFFFFFF)
    field(x, 6, w, "  Pick a song in LIBRARY, or a playlist in PLAYLISTS", C.dim)
    field(x, 7, w, "")
  end

  local visH = H >= 35 and 6 or 2
  if config.visualizer then renderVis(x, 9, w, visH, playing) end

  local yb = 9 + visH + 1
  local len = e and e.len or 0
  local off = (P.state ~= "stopped") and curOffset() or 0
  local bw = w - 18
  bar(x, yb, bw, len > 0 and off / len or 0, playing and C.accent or C.dim)
  field(x + bw + 2, yb, 16, fmtTime(off) .. " / " .. fmtTime(len), C.text)
  if e then onClick(x, yb, bw, 1, function(tx) seekFrac((tx - x) / math.max(1, bw - 1)) end) end
  field(x, yb + 1, w, e and "click the bar to jump" or "", C.dim)

  local bh = H >= 35 and 3 or 1
  local yc = yb + 3
  local bx = x
  local has = #P.order > 0
  bx = button(bx, yc, 12, "◀◀ PREV", 0xFFFFFF, C.btn, has and prevTrack, bh)
  bx = button(bx, yc, 14, playing and "▌▌ PAUSE" or "▶ PLAY", 0x001A0A, C.btnGo, togglePlay, bh)
  bx = button(bx, yc, 12, "■ STOP", 0xFFFFFF, C.btnStop, P.state ~= "stopped" and function() stopPlayer() end, bh)
  bx = button(bx, yc, 12, "NEXT ▶▶", 0xFFFFFF, C.btn, has and function() advance(1, false) end, bh)
  field(bx, yc, x + w - bx, "")

  local ym = yc + bh + 1
  bx = x
  bx = button(bx, ym, 16, "SHUFFLE: " .. (S.shuffle and "ON" or "OFF"),
    S.shuffle and 0x001A0A or 0xFFFFFF, S.shuffle and C.good or C.btn, toggleShuffle)
  bx = button(bx, ym, 16, "REPEAT: " .. S.repeatMode:upper(),
    S.repeatMode ~= "off" and 0x001A0A or 0xFFFFFF, S.repeatMode ~= "off" and C.good or C.btn, cycleRepeat)
  bx = button(bx, ym, 5, "-", 0xFFFFFF, C.btnBlue, function() setVol(S.volume - 0.1) end)
  field(bx, ym, 10, " VOL " .. math.floor(S.volume * 100 + 0.5) .. "%", C.text)
  bx = button(bx + 11, ym, 5, "+", 0xFFFFFF, C.btnBlue, function() setVol(S.volume + 0.1) end)
  field(bx, ym, x + w - bx, "")

  local yu = ym + 2
  field(x, yu, w, "UP NEXT", C.accent)
  local rows = H - 3 - yu
  local nextCount = math.max(0, #P.order - P.oi)
  list("upnext", x, yu + 1, w, rows, nextCount, function(i, lx, ly, lw)
    local q = P.queue[P.order[P.oi + i]]
    local _, t = findTrack(q)
    local name = tostring(q.title) .. ((q.artist and q.artist ~= "") and ("  -  " .. q.artist) or "")
    if not t then name = name .. "   (tape not in a drive)" end
    field(lx, ly, lw, fit(string.format("%3d. ", i), 6) .. fit(name, lw - 14) .. fit(fmtTime(q.len), 8),
      t and C.text or C.dim)
  end, function(i) playAt(P.oi + i, 1) end)
  if nextCount == 0 and rows > 0 then
    local msg = ""
    if e then msg = S.repeatMode == "all" and "  (back to the start after this song)" or "  (nothing after this song)" end
    field(x, yu + 1, w, msg, C.dim)
  end
end

----------------------------------------------------------------
-- TAB: LIBRARY
----------------------------------------------------------------
local function selectedDrive()
  for _, d in ipairs(drives) do if d == ui.libDrive then return d end end
  ui.libDrive = drives[1]
  return ui.libDrive
end

local function driveInfo(d)
  if busy(d) then
    if J.kind == "upload" then return "⇩ uploading - " .. fmtTime(J.written) .. " so far", C.accent end
    return "⇆ compacting " .. math.floor(J.copied / math.max(1, J.total) * 100) .. "%", C.accent
  end
  if not d.ready then return "no tape in it", C.dim end
  if d.blank then return "blank - " .. fmtTime(freeBytes(d)) .. " free", C.good end
  if not d.toc then return d.err or "not a music tape (WIPE to use)", C.warn end
  local n = #d.toc.tracks
  local s = n .. " song" .. (n == 1 and "" or "s") .. " • " .. fmtTime(freeBytes(d)) .. " free"
  if P.drive == d and P.state == "playing" then return "▶ " .. s, C.good end
  return s, C.dim
end

local function renderLibrary()
  local LW = libWidth()
  local lx, lw = 3, LW - 4
  local sel = selectedDrive()

  -- left: drives
  local rows = math.floor((H - 9) / 2)
  list("tapes", lx, 4, lw, rows, #drives, function(i, x, y, w)
    local d = drives[i]
    local bg = (d == sel) and C.selBg or C.background
    field(x, y, w, "Drive " .. i .. ": " .. tapeName(d), d == sel and 0xFFFFFF or C.text, bg)
    local info, ic = driveInfo(d)
    field(x, y + 1, w, "  " .. info, ic, bg)
  end, function(i)
    ui.libDrive, ui.libTrack, ui.scroll.songs = drives[i], 1, 0
  end, 2)
  if #drives == 0 then
    field(lx, 4, lw, "No Tape Drives found.", C.bad)
    field(lx, 5, lw, "Put one next to this", C.dim)
    field(lx, 6, lw, "computer or on its cables.", C.dim)
  end

  local by1, by2 = H - 4, H - 3
  local half = math.floor((lw - 1) / 2)
  if ui.input and ui.rename and ui.input.target == ui.rename then
    field(lx, by1, 6, "Name:", C.text)
    inputBox(lx + 6, by1, lw - 6, ui.rename, "name", 40, function() renameTape(ui.rename.d, ui.rename.name) end)
    field(lx, by2, lw, "Enter = save, Esc = cancel", C.dim)
  else
    local can = sel and sel.ready and not busy(sel)
    button(lx, by1, half, "RENAME", 0xFFFFFF, C.btnBlue, can and function()
      ui.rename = { d = sel, name = sel.label or "" }
      focusInput(ui.rename, "name", 40, function() renameTape(ui.rename.d, ui.rename.name) end)
    end)
    button(lx + half + 1, by1, half, "COMPACT", 0xFFFFFF, C.btnBlue,
      can and sel.toc and gapBytes(sel) > 0 and function() startCompact(sel) end)
    local wk = sel and ("wipe:" .. sel.addr)
    button(lx, by2, half, confirming(wk) and "SURE? CLICK" or "WIPE TAPE", 0xFFFFFF, C.btnStop,
      can and function() if confirmed(wk) then wipeTape(sel) end end)
    button(lx + half + 1, by2, half, "RESCAN", 0xFFFFFF, C.btn, function()
      scanDrives(true)
      say("Rescanned - " .. #drives .. " tape drive(s)", C.text)
    end)
  end

  -- right: songs on the selected tape
  local rx, rw = LW + 3, W - LW - 4
  if not sel then
    for y = 4, H - 3 do field(rx, y, rw, "") end
    return
  end
  local toc = sel.toc
  field(rx, 4, rw, "Drive " .. driveIndex(sel) .. ": " .. tapeName(sel) ..
    (sel.size and ("   (" .. fmtTime(sel.size - HDR) .. " tape)") or ""), C.accent)
  if toc then
    local gaps = gapBytes(sel)
    field(rx, 5, rw, "Used " .. fmtTime(usedBytes(toc)) .. "  •  Free " .. fmtTime(freeBytes(sel)) ..
      (gaps > 0 and ("  •  Gaps " .. fmtTime(gaps) .. " (COMPACT to reuse)") or ""), gaps > 0 and C.warn or C.dim)
  else
    local info, ic = driveInfo(sel)
    field(rx, 5, rw, info, ic)
  end
  local tw = math.floor((rw - 12) * 0.58)
  local aw = rw - 12 - tw
  field(rx, 6, rw, fit("  #", 5) .. fit("TITLE", tw) .. fit("ARTIST", aw) .. "LENGTH", C.accent)

  local tracks = toc and toc.tracks or {}
  ui.libTrack = clamp(ui.libTrack, 1, math.max(1, #tracks))
  local rows2 = H - 6 - 7 + 1
  list("songs", rx, 7, rw, rows2, #tracks, function(i, x, y, w)
    local t = tracks[i]
    local isCur = P.state ~= "stopped" and P.drive == sel and P.track and P.track.id == t.id
    local bg = (i == ui.libTrack) and C.selBg or C.background
    local prefix = isCur and (P.state == "playing" and "  ▶" or " ▌▌") or string.format("%3d", i)
    field(x, y, w, fit(prefix, 5) .. fit(t.title, tw) .. fit(t.artist or "", aw) .. fit(fmtTime(t.len), 7),
      isCur and C.good or C.text, bg)
  end, function(i) ui.libTrack = i end)
  if #tracks == 0 then
    if sel.blank or toc then
      field(rx, 7, rw, "No songs yet - go to the UPLOAD tab to add some.", C.dim)
    elseif sel.ready then
      field(rx, 7, rw, "This tape has other data on it.", C.warn)
      field(rx, 8, rw, "WIPE TAPE turns it into a music tape (erases it).", C.dim)
    else
      field(rx, 7, rw, "Put a cassette in this drive.", C.dim)
    end
  end

  local t = tracks[ui.libTrack]
  local bx = button(rx, H - 4, 14, "▶ PLAY", 0x001A0A, C.btnGo, t and function() playTape(sel, ui.libTrack) end)
  local dk = (sel and t) and ("del:" .. sel.addr .. ":" .. t.id)
  bx = button(bx, H - 4, 14, confirming(dk) and "SURE? CLICK" or "DELETE SONG", 0xFFFFFF, C.btnStop,
    t and not busy(sel) and function()
      if confirmed(dk) then
        local idx = ui.libTrack
        withTape(sel, function() deleteTrack(sel, idx) end)
      end
    end)
  field(bx, H - 4, rx + rw - bx, "")

  local np = #S.playlists
  ui.addTo = clamp(ui.addTo, 1, math.max(1, np))
  local pl = S.playlists[ui.addTo]
  local nw = rw - 26
  field(rx, H - 3, 8, "Add to:", C.text)
  button(rx + 8, H - 3, 3, "◀", 0xFFFFFF, C.btn, np > 1 and function() ui.addTo = (ui.addTo - 2) % np + 1 end)
  field(rx + 12, H - 3, nw, pl and (" " .. pl.name) or " (no playlists - make one in PLAYLISTS)",
    pl and 0xFFFFFF or C.dim, C.fieldBg)
  button(rx + 13 + nw, H - 3, 3, "▶", 0xFFFFFF, C.btn, np > 1 and function() ui.addTo = ui.addTo % np + 1 end)
  button(rx + 17 + nw, H - 3, 9, "+ ADD", 0xFFFFFF, C.btnBlue, (t and pl) and function() addToPlaylist(pl, sel, t) end)
end

----------------------------------------------------------------
-- TAB: PLAYLISTS
----------------------------------------------------------------
local function renamePlaylistDone(pl)
  return function()
    pl.name = trim(pl.name)
    if pl.name == "" then pl.name = "Playlist" end
    save()
  end
end

local function renderPlaylists()
  local LW = libWidth()
  local lx, lw = 3, LW - 4
  local n = #S.playlists
  ui.plSel = clamp(ui.plSel, 1, math.max(1, n))
  local pl = S.playlists[ui.plSel]

  -- left: playlists
  local rows = H - 6 - 4 + 1
  list("pls", lx, 4, lw, rows, n, function(i, x, y, w)
    local p = S.playlists[i]
    local bg = (i == ui.plSel) and C.selBg or C.background
    local mark = (P.sourceRef == p and P.state == "playing") and "▶ " or "  "
    field(x, y, w, fit(mark .. p.name, w - 6) .. fit(tostring(#p.items), 6),
      P.sourceRef == p and C.good or C.text, bg)
  end, function(i) ui.plSel, ui.plItem, ui.scroll.plitems = i, 1, 0 end)
  if n == 0 then
    field(lx, 4, lw, "No playlists yet.", C.dim)
    field(lx, 5, lw, "Click + NEW to make one.", C.dim)
  end

  local half = math.floor((lw - 1) / 2)
  if ui.input and pl and ui.input.target == pl and ui.input.key == "name" then
    field(lx, H - 4, 6, "Name:", C.text)
    inputBox(lx + 6, H - 4, lw - 6, pl, "name", 30, renamePlaylistDone(pl))
    field(lx, H - 3, lw, "Enter = save, Esc = done", C.dim)
  else
    button(lx, H - 4, half, "+ NEW", 0xFFFFFF, C.btnBlue, function()
      local p = { name = "Playlist " .. (#S.playlists + 1), items = {} }
      S.playlists[#S.playlists + 1] = p
      ui.plSel, ui.plItem = #S.playlists, 1
      save()
      focusInput(p, "name", 30, renamePlaylistDone(p))
    end)
    button(lx + half + 1, H - 4, half, "RENAME", 0xFFFFFF, C.btnBlue,
      pl and function() focusInput(pl, "name", 30, renamePlaylistDone(pl)) end)
    local dk = pl and ("delpl:" .. tostring(pl))
    button(lx, H - 3, half, confirming(dk) and "SURE? CLICK" or "DELETE", 0xFFFFFF, C.btnStop,
      pl and function()
        if confirmed(dk) then
          table.remove(S.playlists, ui.plSel)
          save()
          say("Deleted playlist " .. pl.name, C.warn)
        end
      end)
    field(lx + half + 1, H - 3, half, "")
  end

  -- right: songs in the playlist
  local rx, rw = LW + 3, W - LW - 4
  if not pl then
    for y = 4, H - 3 do field(rx, y, rw, "") end
    return
  end
  local total, missing = 0, 0
  for _, e in ipairs(pl.items) do
    total = total + (e.len or 0)
    local _, t = findTrack(e)
    if not t then missing = missing + 1 end
  end
  field(rx, 4, rw, pl.name, C.accent)
  field(rx, 5, rw, #pl.items .. " songs  •  " .. fmtTime(total) ..
    (missing > 0 and ("  •  " .. missing .. " on tapes not in a drive") or ""), missing > 0 and C.warn or C.dim)
  local tw = math.floor((rw - 12) * 0.58)
  local aw = rw - 12 - tw
  field(rx, 6, rw, fit("  #", 5) .. fit("TITLE", tw) .. fit("ARTIST", aw) .. "LENGTH", C.accent)

  ui.plItem = clamp(ui.plItem, 1, math.max(1, #pl.items))
  local rows2 = H - 6 - 7 + 1
  list("plitems", rx, 7, rw, rows2, #pl.items, function(i, x, y, w)
    local e = pl.items[i]
    local _, t = findTrack(e)
    local bg = (i == ui.plItem) and C.selBg or C.background
    field(x, y, w, fit(string.format("%3d", i) .. (t and " " or "✗"), 5) .. fit(e.title, tw) ..
      fit(e.artist or "", aw) .. fit(fmtTime(e.len), 7), t and C.text or C.dim, bg)
  end, function(i) ui.plItem = i end)
  if #pl.items == 0 then
    field(rx, 7, rw, "Empty - add songs from the LIBRARY tab (Add to: ... + ADD).", C.dim)
  end

  local has = #pl.items > 0
  local bx = button(rx, H - 4, 14, "▶ PLAY ALL", 0x001A0A, C.btnGo,
    has and function() playQueue(pl.items, nil, "playlist " .. pl.name, pl) end)
  bx = button(bx, H - 4, 16, "▶ FROM HERE", 0x001A0A, C.btnGo,
    has and function() playQueue(pl.items, ui.plItem, "playlist " .. pl.name, pl) end)
  field(bx, H - 4, rx + rw - bx, "")
  local i = ui.plItem
  bx = button(rx, H - 3, 8, "▲ UP", 0xFFFFFF, C.btn, has and i > 1 and function()
    pl.items[i], pl.items[i - 1] = pl.items[i - 1], pl.items[i]
    ui.plItem = i - 1
    save()
  end)
  bx = button(bx, H - 3, 8, "▼ DOWN", 0xFFFFFF, C.btn, has and i < #pl.items and function()
    pl.items[i], pl.items[i + 1] = pl.items[i + 1], pl.items[i]
    ui.plItem = i + 1
    save()
  end)
  bx = button(bx, H - 3, 10, "REMOVE", 0xFFFFFF, C.btnStop, has and function()
    table.remove(pl.items, i)
    save()
  end)
  field(bx, H - 3, rx + rw - bx, "")
end

----------------------------------------------------------------
-- TAB: UPLOAD
----------------------------------------------------------------
local function renderUpload()
  local x, w = 3, W - 4
  local targets = uploadTargets()
  local d = uploadTarget()
  local uploading = J and J.kind == "upload"

  field(x, 4, 7, "Tape:", C.text)
  button(x + 7, 4, 3, "◀", 0xFFFFFF, C.btn, #targets > 1 and not uploading and function() cycleTarget(-1) end)
  local nw = w - 15
  local txt
  if d then
    local n = d.toc and #d.toc.tracks or 0
    txt = " " .. driveName(d) .. "  -  " .. (d.blank and "blank" or (n .. " song" .. (n == 1 and "" or "s"))) ..
      ", " .. fmtTime(freeBytes(d)) .. " (" .. fmtMB(freeBytes(d)) .. ") free"
  else
    txt = " no usable tape - put a cassette in a Tape Drive (WIPE other tapes in LIBRARY)"
  end
  field(x + 11, 4, nw, txt, d and 0xFFFFFF or C.bad, C.fieldBg)
  button(x + 12 + nw, 4, 3, "▶", 0xFFFFFF, C.btn, #targets > 1 and not uploading and function() cycleTarget(1) end)

  field(x, 6, w, "Link to the .dfpwm file (the GitHub Raw link):", C.text)
  inputBox(x, 7, w, U, "url", 500, function()
    U.url = (fixUrl(U.url))
    focusInput(U, "title", 60, function() focusInput(U, "artist", 60, startUpload) end)
  end, " click here, then paste the link (middle-click / Shift+Insert)")
  field(x, 9, 8, "Title:", C.text)
  local auto = titleFromUrl((fixUrl(U.url)))
  inputBox(x + 8, 9, w - 8, U, "title", 60, function() focusInput(U, "artist", 60, startUpload) end,
    auto ~= "" and (" (blank = " .. auto .. ")") or " (blank = use the file name)")
  field(x, 10, 8, "Artist:", C.text)
  inputBox(x + 8, 10, w - 8, U, "artist", 60, startUpload, " (optional)")

  local bx
  if uploading then
    bx = button(x, 12, 18, "■ CANCEL", 0xFFFFFF, C.btnStop, cancelJob)
  else
    bx = button(x, 12, 18, "⇩ UPLOAD", 0x001A0A, C.btnGo, d and not J and startUpload)
  end
  field(bx, 12, x + w - bx, (J and not uploading) and "  (wait for the compact to finish)" or "", C.dim)

  if uploading then
    local frac = J.total and J.total > 0 and (J.written / J.total) or nil
    if frac then
      bar(x, 14, w, frac, C.accent)
    else
      -- size unknown: show how much of the tape's free space is used
      bar(x, 14, w, J.written / math.max(1, J.free), C.accent)
    end
    local s
    if J.stage == "connect" then s = "Connecting to the server..."
    elseif J.stage == "headers" then s = "Waiting for the server..."
    else
      s = fmtMB(J.written) .. (J.total and (" of " .. fmtMB(J.total) .. "  (" ..
        math.floor(J.written / J.total * 100) .. "%)") or "") .. "   •   " .. fmtTime(J.written) .. " of music so far"
    end
    field(x, 15, w, s, C.text)
  else
    field(x, 14, w, "")
    field(x, 15, w, "")
  end
  field(x, 16, w, U.msg or "", U.msgColor)

  local help = {
    { "HOW TO MAKE A SONG FILE (on your real PC):", C.accent },
    { " 1. ffmpeg -i song.mp3 -ac 1 -ar 32768 -f dfpwm song.dfpwm", C.text },
    { " 2. Put song.dfpwm in a GitHub repo, open it there, click Raw, copy that link", C.text },
    { " 3. Paste it above, give it a title, click UPLOAD (Enter moves to the next box)", C.text },
    { " 1 minute of music is about 240 KB. A 16-minute tape holds about 15:58.", C.dim },
  }
  for k = 0, (H - 3) - 18 do
    local hl = help[k + 1]
    field(x, 18 + k, w, hl and hl[1] or "", hl and hl[2] or C.dim)
  end
end

----------------------------------------------------------------
-- HEADER, TABS, FOOTER
----------------------------------------------------------------
local TABS = {
  { id = "player",    label = "  NOW PLAYING  " },
  { id = "library",   label = "  LIBRARY  " },
  { id = "playlists", label = "  PLAYLISTS  " },
  { id = "upload",    label = "  UPLOAD  " },
}

local function drawStatic()
  curBg, curFg = nil, nil
  lastSig = {}
  setBg(C.background)
  gpu.fill(1, 1, W, H, " ")
  local LW = libWidth()
  if ui.tab == "player" then
    panel(1, 3, W, H - 4, "NOW PLAYING")
    spans = { { 2, W - 2 } }
  elseif ui.tab == "library" then
    panel(1, 3, LW, H - 4, "TAPE DRIVES")
    panel(LW + 1, 3, W - LW, H - 4, "SONGS ON THIS TAPE")
    spans = { { 2, LW - 2 }, { LW + 2, W - LW - 2 } }
  elseif ui.tab == "playlists" then
    panel(1, 3, LW, H - 4, "PLAYLISTS")
    panel(LW + 1, 3, W - LW, H - 4, "SONGS IN THIS PLAYLIST")
    spans = { { 2, LW - 2 }, { LW + 2, W - LW - 2 } }
  else
    panel(1, 3, W, H - 4, "UPLOAD A SONG")
    spans = { { 2, W - 2 } }
  end
end

local function switchTab(id)
  if ui.tab == id then return end
  ui.tab, ui.input, ui.confirm = id, nil, nil
  drawStatic()
end

local function renderTop()
  put(1, 1, " ♪ LYMANOS MUSIC ", 0xFFFFFF, C.accent)
  local txt = ""
  if J and J.kind == "upload" then txt = "⇩ uploading " .. fmtTime(J.written)
  elseif J then txt = "⇆ compacting " .. math.floor(J.copied / math.max(1, J.total) * 100) .. "%" end
  local e = curEntry()
  if P.state ~= "stopped" and e then
    local s = (P.state == "playing" and "▶ " or "▌▌ ") .. tostring(e.title) .. "  " ..
      fmtTime(curOffset()) .. " / " .. fmtTime(e.len)
    txt = (txt ~= "" and (txt .. "   |   ") or "") .. s
  end
  local x0 = 20
  local ww = W - x0
  local len = unicode.len(txt)
  if len > ww - 1 then txt = unicode.sub(txt, 1, ww - 2) .. "…"; len = unicode.len(txt) end
  put(x0, 1, string.rep(" ", math.max(0, ww - len)) .. txt .. " ", 0xFFFFFF, C.accent)

  local x = 2
  for _, t in ipairs(TABS) do
    local active = ui.tab == t.id
    local l = unicode.len(t.label)
    put(x, 2, t.label, active and 0xFFFFFF or C.dim, active and C.accent or C.barBg)
    local id = t.id
    onClick(x, 2, l, 1, function() switchTab(id) end)
    x = x + l + 1
  end

  field(2, H - 1, W - 2, status.text, status.color)
  local help
  if ui.input then
    help = " typing: Enter = done  |  Esc = stop typing  |  Backspace = delete  |  middle-click / Shift+Insert = paste  |  white text gets replaced"
  else
    help = " Q quit  |  Tab switch tabs  |  Space play/pause  |  ←/→ prev/next  |  +/- volume  |  scroll wheel scrolls lists"
  end
  field(2, H, W - 2, help, C.dim)
end

local function render()
  hits, scrollZones = {}, {}
  renderTop()
  if ui.tab == "player" then renderPlayer()
  elseif ui.tab == "library" then renderLibrary()
  elseif ui.tab == "playlists" then renderPlaylists()
  else renderUpload() end
  flush()
end

----------------------------------------------------------------
-- INPUT
----------------------------------------------------------------
local function click(tx, ty)
  ui.input = nil              -- clicking anywhere stops typing (a box click starts it again)
  for i = #hits, 1, -1 do
    local h = hits[i]
    if inside(tx, ty, h[1], h[2], h[3], h[4]) then
      h[5](tx, ty)
      return
    end
  end
end

local function scrollAt(tx, ty, dir)
  for _, z in ipairs(scrollZones) do
    if inside(tx, ty, z[1], z[2], z[3], z[4]) then
      ui.scroll[z[5]] = (ui.scroll[z[5]] or 0) - (dir or 0)
      return
    end
  end
end

local function typeText(text)
  local inp = ui.input
  if not inp then return end
  text = tostring(text or ""):gsub("[\r\n]", "")
  if inp.fresh then inp.target[inp.key] = ""; inp.fresh = false end
  local v = tostring(inp.target[inp.key] or "")
  local room = inp.max - unicode.len(v)
  if room > 0 then inp.target[inp.key] = v .. unicode.sub(text, 1, room) end
end

-- returns false to quit
local function handleKey(ch, code)
  local inp = ui.input
  if inp then
    local v = tostring(inp.target[inp.key] or "")
    if code == 28 or code == 156 then
      ui.input = nil
      if inp.onEnter then inp.onEnter() end
    elseif code == 1 or code == 15 then
      ui.input = nil
    elseif code == 14 then
      inp.fresh = false
      inp.target[inp.key] = unicode.sub(v, 1, -2)
    elseif ch and ch >= 32 and ch ~= 127 then
      typeText(unicode.char(ch))
    end
    return true
  end
  if ch == 113 or ch == 81 then return false end
  if code == 15 then
    for i, t in ipairs(TABS) do
      if t.id == ui.tab then switchTab(TABS[i % #TABS + 1].id); break end
    end
  elseif code == 57 then togglePlay()
  elseif code == 203 then prevTrack()
  elseif code == 205 then if #P.order > 0 then advance(1, false) end
  elseif ch == 43 or ch == 61 then setVol(S.volume + 0.05)
  elseif ch == 45 then setVol(S.volume - 0.05)
  end
  return true
end

----------------------------------------------------------------
-- MAIN LOOP
----------------------------------------------------------------
local function run()
  local maxW, maxH = gpu.maxResolution()
  W = math.min(config.resolution[1], maxW)
  H = math.min(config.resolution[2], maxH)
  if W < 80 or H < 25 then error("lymmusic needs at least a tier 2 GPU and screen (80 x 25)") end
  gpu.setResolution(W, H)
  term.setCursorBlink(false)
  scanDrives(true)
  say("Started - " .. #drives .. " tape drive(s) found", C.text)
  drawStatic()

  local lastRender = -math.huge
  while true do
    local ev, a, b, c, d = event.pull(config.tickInterval)
    local dirty = false
    if ev == "key_down" then
      if not handleKey(b, c) then break end
      dirty = true
    elseif ev == "clipboard" then
      typeText(b)
      dirty = true
    elseif ev == "touch" and a == gpu.getScreen() then
      click(math.floor(b), math.floor(c))
      dirty = true
    elseif ev == "scroll" and a == gpu.getScreen() then
      scrollAt(math.floor(b), math.floor(c), d)
      dirty = true
    elseif (ev == "component_added" or ev == "component_removed") and b == "tape_drive" then
      scanDrives(false)
      dirty = true
    end

    tickPlayer()
    if J then
      local ok, err = pcall(J.kind == "upload" and stepUpload or stepCompact)
      if not ok then failJob("error: " .. tostring(err)) end
    end
    if computer.uptime() - lastScan >= config.scanInterval then scanDrives(false) end

    local now = computer.uptime()
    if dirty or now - lastRender >= config.frameInterval then
      render()
      lastRender = now
    end
  end
end

local ok, err = pcall(run)

if J and J.req then pcall(J.req.close) end
if config.stopOnExit then stopDrive() end

pcall(function()
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  gpu.setResolution(gpu.maxResolution())
  term.clear()
end)

if not ok and not tostring(err):find("interrupted") then
  io.stderr:write("lymmusic crashed: " .. tostring(err) .. "\n")
end
