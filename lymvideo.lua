--[[
  lymvideo.lua  -  LYMVIDEO, a video player (GTNH / OpenComputers)

  Plays .lmv videos: 320x90 pixels in color on a tier 3 screen, with subtitles
  and a beeped soundtrack. Make your own from any video file with
  lymvideo_convert.py on your PC.

  Put videos in /home/videos (also found: /home, and videos on any other disk).
    lymvideo                  the list of videos
    lymvideo <file.lmv>       play one right away

  WHILE PLAYING     (mouse: the buttons, or click anywhere on the time bar)
    Space  play / pause        Left / Right  back / forward 10 seconds
    C      subtitles on / off  M  sound on / off     L  repeat on / off
    R      from the start      Q or Backspace  back to the list
  Clicking the picture pauses too.   Ctrl+C exits.

  Needs: tier 3 GPU + tier 3 screen (160x50), keyboard touching the screen,
  500 KB of free memory. Sound needs a Computronics Beep Card (the computer's
  own beep would stop the picture); without one the videos are silent.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  FOLDERS = { "/home/videos", "/home" },
  SETTINGS = "/home/lymvideo.cfg",
  MAX_LATE = 1.5,            -- seconds behind before the player gives up catching up and slows down instead
  LIGHT = false,             -- true = show at most 5 pictures a second (if the video lags players nearby)
}

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local unicode = require("unicode")
local term = require("term")
local shell = require("shell")
local floor, max, min = math.floor, math.max, math.min
local gpu = component.gpu

local W, H = 160, 50
local VH = 45                -- rows of picture; 46-47 subtitles, 48 time bar, 49-50 buttons
-- colors every tier 3 screen always has (videos change the other 16)
local C = { bg = 0x000000, panel = 0x332440, button = 0x664980, text = 0xFFFFBF, dim = 0x9992BF, gold = 0xFFB640, ink = 0x000000, bad = 0xFF6D40 }

---------------------------------------------------------------- PICTURE CODES
-- a picture is a list of runs: two colors and block characters, 4 pixels each
local CHAR = {}
for i, u in ipairs({ 0x20, 0x2598, 0x259D, 0x2580, 0x2596, 0x258C, 0x259E, 0x259B, 0x2597, 0x259A, 0x2590, 0x259C, 0x2584, 0x2599, 0x259F, 0x2588 }) do
  CHAR[string.char(96 + i)] = unicode.char(u)
end
local CUBE = {}
for r = 0, 5 do for g = 0, 7 do for b = 0, 4 do
  CUBE[16 + (r * 8 + g) * 5 + b] = floor(r * 255 / 5 + .5) * 65536 + floor(g * 255 / 7 + .5) * 256 + floor(b * 255 / 4 + .5)
end end end

---------------------------------------------------------------- VIDEO FILES
-- read straight from the disk in small pieces, never the whole file
local Video = {}
Video.__index = Video

local function open(path)
  local h, why = fs.open(path, "rb")
  if not h then return nil, why or "cannot open" end
  local v = setmetatable({ h = h, buf = "", path = path }, Video)
  if v:take(4) ~= "LMV1" then h:close(); return nil, "not a .lmv video" end
  local n = v:take(4)
  if not n then h:close(); return nil, "the file is cut short" end
  local a, b, c, d = n:byte(1, 4)
  n = ((a * 256 + b) * 256 + c) * 256 + d
  local head = v:take(n)
  if not head then h:close(); return nil, "the file is cut short" end
  v.base = 8 + n
  v.title, v.fps, v.frames, v.poster = fs.name(path), 10, 0, 0
  v.keys, v.subs, v.notes = {}, {}, {}
  for l in head:gmatch("[^\n]+") do
    local k, r = l:match("^(%S+) (.*)$")
    if k == "title" then v.title = r
    elseif k == "fps" or k == "frames" or k == "poster" then v[k] = tonumber(r)
    elseif k == "key" then
      local f, p, q = r:match("(%d+) (%d+) (%d+)")
      v.keys[#v.keys + 1] = { tonumber(f), tonumber(p), tonumber(q) }
    elseif k == "sub" then
      local s, e, t = r:match("(%S+) (%S+) (.*)")
      v.subs[#v.subs + 1] = { tonumber(s), tonumber(e), t }
    elseif k == "note" then
      local s, f, len = r:match("(%S+) (%S+) (%S+)")
      v.notes[#v.notes + 1] = { tonumber(s), tonumber(f), tonumber(len) }
    end
  end
  if v.frames < 1 or #v.keys < 1 then h:close(); return nil, "the video is empty" end
  v.seconds = v.frames / v.fps
  return v
end

function Video:take(n)                         -- the next n bytes
  if #self.buf < n then
    local parts, have = { self.buf }, #self.buf
    while have < n do
      local s = self.h:read(max(2048, min(8192, n - have)))
      if not s or s == "" then self.buf = table.concat(parts); return nil end
      parts[#parts + 1] = s; have = have + #s
    end
    self.buf = table.concat(parts)
  end
  local s = self.buf:sub(1, n)
  self.buf = self.buf:sub(n + 1)
  return s
end
function Video:jump(pos) self.buf = ""; self.h:seek("set", self.base + pos) end
function Video:record()                        -- one picture's changes
  local l = self:take(2)
  if not l then return nil end
  local a, b = l:byte(1, 2)
  return self:take(a * 256 + b)
end
function Video:close() pcall(self.h.close, self.h) end

---------------------------------------------------------------- DRAWING
-- Video memory holds the current picture, and drawing there is free. A picture
-- with few changes is also drawn on the screen directly; a big one is copied over whole.
local vbuf
local runs, nr = {}, 0        -- decoded: bg, fg, x, y, text, ...
local newPal

local function decode(r)
  nr, newPal = 0, nil
  local p = 2
  if r:byte(1) == 1 then
    newPal = {}
    for i = 0, 15 do
      local a, b, c = r:byte(2 + i * 3, 4 + i * 3)
      newPal[i] = a * 65536 + b * 256 + c
    end
    p = 50
  end
  local n, cost, lb, lf = #r, 0, nil, nil
  while p <= n do
    local b, f, k = r:byte(p, p + 2)
    p = p + 3
    if b ~= lb then cost = cost + 2; lb = b end
    if f ~= lf then cost = cost + 2; lf = f end
    cost = cost + k
    for _ = 1, k do
      local h, l, c = r:byte(p, p + 2)
      local kind = floor(h / 32)
      local at = (h % 32) * 256 + l
      local s
      if kind == 2 then s = CHAR[string.char(c)]; p = p + 3
      elseif kind == 1 then s = CHAR[r:sub(p + 3, p + 3)]:rep(c); p = p + 4
      else s = r:sub(p + 3, p + 2 + c):gsub(".", CHAR); p = p + 3 + c end
      runs[nr + 1], runs[nr + 2], runs[nr + 3], runs[nr + 4], runs[nr + 5] = b, f, at % W + 1, floor(at / W) + 1, s
      nr = nr + 5
    end
  end
  return cost / 256                            -- of the GPU's budget, if drawn on the screen
end

local function setPalette(p) for i = 0, 15 do gpu.setPaletteColor(i, p[i]) end end
local function emit()
  local lb, lf
  for i = 1, nr, 5 do
    local b, f = runs[i], runs[i + 1]
    if b ~= lb then lb = b; if b < 16 then gpu.setBackground(b, true) else gpu.setBackground(CUBE[b]) end end
    if f ~= lf then lf = f; if f < 16 then gpu.setForeground(f, true) else gpu.setForeground(CUBE[f]) end end
    gpu.set(runs[i + 2], runs[i + 3], runs[i + 4])
  end
end

local screenOld, screenPal = true, nil         -- the screen is behind video memory
local function present()
  if not screenOld then return end
  if vbuf then
    if screenPal then setPalette(screenPal); screenPal = nil end
    gpu.bitblt(0, 1, 1, W, VH, vbuf, 1, 1)
  end
  screenOld = false
end
-- show = this picture is wanted on the screen now (false while catching up)
local function draw(rec, show)
  local cost = decode(rec)
  if not vbuf then
    if newPal then setPalette(newPal) end
    emit(); screenOld = false
    return
  end
  gpu.setActiveBuffer(vbuf)
  if newPal then setPalette(newPal); screenPal = newPal; screenOld = true end
  emit()
  gpu.setActiveBuffer(0)
  if show and not screenOld and cost < .9 then emit()
  elseif nr > 0 then
    screenOld = true
    if show then present() end
  end
end

local function text(x, y, s, f, b) gpu.setForeground(f); gpu.setBackground(b); gpu.set(x, y, s) end
local function area(x, y, w, h, b) gpu.setBackground(b); gpu.fill(x, y, w, h, " ") end
local function clock(t) t = floor(t); return string.format("%d:%02d", floor(t / 60), t % 60) end

local buttons = {}
local function button(x, y, w, label, fn, on)
  area(x, y, w, 1, on and C.gold or C.button)
  text(x + floor((w - unicode.len(label)) / 2), y, label, on and C.ink or C.text, on and C.gold or C.button)
  buttons[#buttons + 1] = { x, y, w, fn }
end

---------------------------------------------------------------- SETTINGS
local set = { subs = true, sound = true, loop = false }
local function saveSettings()
  local f = io.open(CONFIG.SETTINGS, "w")
  if f then for k, v in pairs(set) do f:write(k, " ", tostring(v), "\n") end f:close() end
end
do
  local f = io.open(CONFIG.SETTINGS, "r")
  if f then
    for l in (f:read("*a") or ""):gmatch("[^\n]+") do
      local k, v = l:match("(%S+) (%S+)")
      if set[k] ~= nil then set[k] = v == "true" end
    end
    f:close()
  end
end

local card = component.list("beep")()

---------------------------------------------------------------- PLAYING
local quit = false

local function play(path)                      -- returns an error text, or nil
  local v, why = open(path)
  if not v then return why end
  local frame, playing, done = 0, true, false  -- frame = pictures shown so far
  local t0 = computer.uptime()                 -- when second 0 was, or would have been
  local subShown, barShown, noteAt = nil, nil, 1
  local ended, broken = false, nil
  local shownAt = 0
  v:jump(v.keys[1][2])

  local function now() return frame / v.fps end
  local function noteFrom(t) noteAt = 1; while v.notes[noteAt] and v.notes[noteAt][1] < t do noteAt = noteAt + 1 end end
  local function drawSubs()
    local t, s = now(), nil
    if set.subs then for _, q in ipairs(v.subs) do if t >= q[1] and t < q[2] then s = q[3] break end end end
    if s == subShown then return end
    subShown = s
    area(1, 46, W, 2, C.bg)
    if s then
      local n = unicode.len(s)
      if n <= 100 then text(floor((W - n) / 2) + 1, 46, s, C.text, C.bg)
      else                                       -- two lines, broken near the middle
        local cut = floor(n / 2)
        while cut < n and unicode.sub(s, cut, cut) ~= " " do cut = cut + 1 end
        local a, b = unicode.sub(unicode.sub(s, 1, cut - 1), 1, W), unicode.sub(unicode.sub(s, cut + 1), 1, W)
        text(floor((W - unicode.len(a)) / 2) + 1, 46, a, C.text, C.bg)
        text(floor((W - unicode.len(b)) / 2) + 1, 47, b, C.text, C.bg)
      end
    end
  end
  local function drawBar()
    local x = floor(140 * min(1, now() / v.seconds) + .5)
    local key = x * 100000 + floor(now())
    if key == barShown then return end
    barShown = key
    if x > 0 then area(11, 48, x, 1, C.gold) end
    if x < 140 then area(11 + x, 48, 140 - x, 1, C.panel) end
    text(2, 48, string.format("%6s", clock(now())), C.text, C.bg)
    text(153, 48, clock(v.seconds), C.dim, C.bg)
  end

  local controls
  local function pause(p)
    if ended then return end
    playing = p
    if playing then t0 = computer.uptime() - now() end
    controls()
  end
  local function seek(k)                       -- to one of the complete pictures, 5 seconds apart
    k = max(1, min(#v.keys, k))
    local key = v.keys[k]
    v:jump(key[3])
    local r = v:record()
    if not r then broken = "the file is cut short"; return end
    draw(r, true); present()
    -- that picture already holds the changes of picture key[1]: step over them
    v:jump(key[2]); v:record()
    frame = key[1] + 1
    ended = false
    t0 = computer.uptime() - now()
    noteFrom(now()); drawSubs(); drawBar(); controls()
  end
  local function keyAt(t) return floor(t / 5 + .001) + 1 end
  local function toggle(k) set[k] = not set[k]; saveSettings(); controls(); drawSubs() end
  local act = {
    play = function() if ended then playing = true; seek(1) else pause(not playing) end end,
    back = function() seek(keyAt(now()) - 2) end,
    on = function() seek(keyAt(now()) + 2) end,
    start = function() playing = true; seek(1) end,
    subs = function() toggle("subs") end,
    sound = function() toggle("sound") end,
    loop = function() toggle("loop") end,
    list = function() done = true end,
  }
  controls = function()
    buttons = {}
    button(2, 49, 12, (ended and "REPLAY") or (playing and "PAUSE") or "PLAY", act.play, not playing or ended)
    button(16, 49, 9, "<< 10s", act.back); button(26, 49, 9, "10s >>", act.on)
    button(37, 49, 10, "RESTART", act.start)
    button(50, 49, 19, set.subs and "[C] SUBTITLES ON" or "[C] SUBTITLES OFF", act.subs, set.subs)
    button(71, 49, 15, card and (set.sound and "SOUND ON" or "SOUND OFF") or "NO BEEP CARD", act.sound, card and set.sound)
    button(88, 49, 12, set.loop and "REPEAT ON" or "REPEAT OFF", act.loop, set.loop)
    button(148, 49, 12, "VIDEO LIST", act.list)
    text(102, 49, unicode.sub(v.title .. (" "):rep(44), 1, 44), C.gold, C.bg)
  end
  area(1, 1, W, H, C.bg)
  screenOld = true
  controls(); drawBar()

  while not done and not quit and not broken do
    local up = computer.uptime()
    if playing and not ended then
      local due = floor((up - t0) * v.fps + 1e-6) + 1        -- pictures that should have been shown by now
      if due > v.frames then due = v.frames end
      if due - frame > CONFIG.MAX_LATE * v.fps then           -- far behind: play on from here, slower
        t0 = up - now(); due = frame + 1
      end
      -- copying a picture takes a tick, so being one late is normal: skip only when further behind
      if v.fps > 10 and due - frame == 2 then due = frame + 1 end
      local gap = CONFIG.LIGHT and .2 or 0
      local n = 0
      while frame < due and not broken do
        n = n + 1
        local r = v:record()
        if not r then broken = "the file is cut short" break end
        draw(r, frame + 1 == due and up - shownAt >= gap - .01)
        frame = frame + 1
        if n >= 4 then break end                              -- keep answering the mouse
      end
      if n > 0 then
        if up - shownAt >= gap - .01 then present(); shownAt = up end
        drawSubs(); drawBar()
      end
      while v.notes[noteAt] and v.notes[noteAt][1] <= now() do
        local q = v.notes[noteAt]
        if set.sound and card and now() - q[1] < .5 then pcall(component.invoke, card, "beep", { [q[2]] = q[3] }) end
        noteAt = noteAt + 1
      end
      if frame >= v.frames then
        present()
        if set.loop then seek(1) else ended = true; controls() end
      end
    end
    local wait = .5
    if playing and not ended then wait = max(0, t0 + frame / v.fps - computer.uptime()) end
    local e = { event.pull(wait) }
    while e[1] do
      if e[1] == "interrupted" then quit = true
      elseif e[1] == "touch" then
        local x, y = floor(e[3]), floor(e[4])
        if y <= VH then act.play()
        elseif y == 48 and x >= 11 and x <= 150 then seek(floor((x - 11) / 140 * v.seconds / 5 + .5) + 1)
        else for _, b in ipairs(buttons) do if y == b[2] and x >= b[1] and x < b[1] + b[3] then b[4]() break end end end
      elseif e[1] == "key_down" then
        local ch, code = e[3] or 0, e[4]
        local c = ch > 0 and ch < 128 and string.char(ch):lower() or ""
        if c == " " then act.play() elseif c == "c" then act.subs() elseif c == "m" then act.sound()
        elseif c == "l" then act.loop() elseif c == "r" then act.start()
        elseif c == "q" or ch == 8 then done = true
        elseif code == 203 then act.back() elseif code == 205 then act.on() end
      end
      if done or quit then break end
      e = { event.pull(0) }
    end
  end
  v:close()
  return broken
end

---------------------------------------------------------------- THE LIST
local function findVideos()
  local out, seen = {}, {}
  local function look(dir)
    if not fs.isDirectory(dir) then return end
    for name in fs.list(dir) do
      if name:lower():match("%.lmv$") then
        local p = fs.concat(dir, name)
        if not seen[p] then
          seen[p] = true
          local v, why = open(p)
          out[#out + 1] = v and { path = p, title = v.title, seconds = v.seconds, fps = v.fps, subs = #v.subs > 0, size = fs.size(p) }
            or { path = p, title = name, bad = why, size = 0 }
          if v then v:close() end
        end
      end
    end
  end
  for _, d in ipairs(CONFIG.FOLDERS) do look(d) end
  if fs.isDirectory("/mnt") then
    for m in fs.list("/mnt") do look("/mnt/" .. m); look("/mnt/" .. m .. "/videos"); look("/mnt/" .. m .. "/home/videos") end
  end
  table.sort(out, function(a, b) return a.title:lower() < b.title:lower() end)
  return out
end

local function library()
  local list, sel, msg = findVideos(), 1, nil
  local function show()
    buttons = {}
    area(1, 1, W, H, C.bg)
    local q = list[sel]
    local v = q and not q.bad and open(q.path)
    if v then                                  -- a picture from the chosen video
      v:jump(v.keys[max(1, min(#v.keys, v.poster + 1))][3])
      local r = v:record()
      if r then screenOld = true; draw(r, true); present() end
      v:close()
    end
    area(1, 46, W, 5, C.bg)
    local rows = min(12, #list)
    local first = max(1, min(sel - 5, #list - 11))
    area(4, 3, 58, rows + 4, C.panel)
    text(6, 4, "LYMVIDEO", C.gold, C.panel)
    text(16, 4, #list .. (#list == 1 and " video" or " videos"), C.dim, C.panel)
    for i = first, min(#list, first + 11) do
      local e, y, on = list[i], 6 + i - first, i == sel
      area(5, y, 56, 1, on and C.gold or C.panel)
      text(6, y, unicode.sub(e.title, 1, 44), on and C.ink or C.text, on and C.gold or C.panel)
      if e.seconds then text(55, y, clock(e.seconds), on and C.ink or C.dim, on and C.gold or C.panel) end
      buttons[#buttons + 1] = { 5, y, 56, function() if sel == i then return "play" end sel = i; show() end }
    end
    if #list == 0 then
      area(4, 3, 100, 8, C.panel)
      text(6, 4, "LYMVIDEO", C.gold, C.panel)
      text(6, 6, "No videos yet. Put .lmv files in /home/videos, for example with", C.text, C.panel)
      text(6, 8, "wget <address of the video> /home/videos/movie.lmv", C.gold, C.panel)
    elseif q.bad then text(4, 47, q.path .. ": " .. q.bad, C.bad, C.bg)
    else
      text(4, 47, msg or string.format("%s  -  %s, %d pictures a second, %.1f MB%s", q.path, clock(q.seconds), q.fps, q.size / 1048576, q.subs and ", subtitles" or ""), msg and C.bad or C.dim, C.bg)
      button(4, 49, 20, "PLAY", function() return "play" end, true)
    end
    button(27, 49, 14, "LOOK AGAIN", function() list = findVideos(); sel = 1; show() end)
    button(148, 49, 12, "EXIT", function() quit = true end)
    msg = nil
  end
  show()
  while not quit do
    local e, r = { event.pull() }, nil
    if e[1] == "interrupted" then quit = true
    elseif e[1] == "touch" then
      local x, y = floor(e[3]), floor(e[4])
      for _, b in ipairs(buttons) do if y == b[2] and x >= b[1] and x < b[1] + b[3] then r = b[4]() break end end
    elseif e[1] == "key_down" then
      local ch, code = e[3] or 0, e[4]
      if ch == 13 or ch == 32 then r = "play"
      elseif ch == 113 or ch == 81 then quit = true
      elseif code == 200 and sel > 1 then sel = sel - 1; show()
      elseif code == 208 and sel < #list then sel = sel + 1; show() end
    end
    if r == "play" and list[sel] and not list[sel].bad then
      msg = play(list[sel].path)
      if not quit then show() end
    end
  end
end

---------------------------------------------------------------- MAIN
local args = { ... }
local oldW, oldH = gpu.getResolution()
local oldDepth = gpu.getDepth()
local oldPal = {}

local ok, err = xpcall(function()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H or gpu.maxDepth() < 8 then error("lymvideo needs a tier 3 GPU and a tier 3 screen.", 0) end
  gpu.setDepth(8)
  gpu.setResolution(W, H)
  for i = 0, 15 do oldPal[i] = gpu.getPaletteColor(i) end
  if gpu.allocateBuffer then
    local good, b = pcall(gpu.allocateBuffer, W, VH)
    if good and b then vbuf = b end
  end
  if not fs.exists(CONFIG.FOLDERS[1]) then fs.makeDirectory(CONFIG.FOLDERS[1]) end
  if args[1] then
    local why = play(shell.resolve(args[1]))
    if why then error(args[1] .. ": " .. why, 0) end
  else library() end
end, function(e)
  return type(e) == "string" and e:find("^/?[%w_/%.]+%.lua:%d") and debug.traceback(e) or e
end)
if vbuf then pcall(gpu.setActiveBuffer, 0); pcall(gpu.freeBuffer, vbuf) end
for i, c in pairs(oldPal) do pcall(gpu.setPaletteColor, i, c) end
gpu.setDepth(oldDepth)
gpu.setResolution(oldW, oldH)
gpu.setForeground(0xFFFFFF)
gpu.setBackground(0x000000)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
