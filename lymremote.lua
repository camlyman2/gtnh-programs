--[[
  lymremote.lua  -  use your Lymanos from a second computer

  When you log in, Lymanos closes on the main computer and runs on this one, so
  clicks and typing are instant. The main computer is its hard drive and its
  network card: every file is read from there and saved there, and messages to the
  casino house, the Government and other players still leave from there. None of
  your data is saved on this computer, and there is never a second copy of it.
  When you disconnect, Lymanos opens on the main computer again.

  On the main computer (lymanos.lua 3.2.2 or newer):
    Settings > Remote: type a PIN and turn Remote access on.
  Here:
    run lymremote, click your Lymanos in the list, type the PIN, press Enter.
  To stop: Disconnect Remote in the ◆ menu.

  Needs: tier 3 GPU + tier 3 screen (160x50), a keyboard, a Wireless Network Card
  in range of the main computer, and as much memory as the main computer (Lymanos
  runs here). With an Internet Card this computer gets prices and odds by itself;
  without one the main computer passes them on (slower).
  Files it writes here: /home/lymremote.dat (the port) and /home/lymremote/ (the
  Lymanos program files, copied from the main computer and kept up to date).
]]
local PORT = 4050                        -- the same port as in Settings > Remote (can be changed on screen)
local FILE = "/home/lymremote.dat"
local PROGRAMS = "/home/lymremote/"

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local filesystem = require("filesystem")
local serial    = require("serialization")
local unicode   = require("unicode")
local term      = require("term")

local TAG = "LYMR"
local W, H = 160, 50
local floor, max, min = math.floor, math.max, math.min
local gpu = component.gpu
local wlan
for a in component.list("modem") do
  local m = component.proxy(a)
  if m.isWireless() then wlan = m; break end
end
if not wlan then io.stderr:write("No Wireless Network Card found.\n"); return end
local mw, mh = gpu.maxResolution()
if mw < W or mh < H then io.stderr:write("lymremote needs a tier 3 GPU and screen (160x50).\n"); return end

do
  local f = io.open(FILE, "r")
  if f then PORT = tonumber(f:read("*a") or "") or PORT; f:close() end
end
pcall(function() if wlan.getStrength() < 400 then wlan.setStrength(400) end end)
wlan.open(PORT)

------------------------------------------------------------------ drawing
local cf, cb                              -- colors the GPU has now
local function fg(c) if c ~= cf then gpu.setForeground(c); cf = c end end
local function bg(c) if c ~= cb then gpu.setBackground(c); cb = c end end
local function text(x, y, s, f, b) bg(b); fg(f); gpu.set(x, y, s) end
local function fill(x, y, w, h, c) bg(c); gpu.fill(x, y, w, h, " ") end
local function center(y, s, f, b) text(floor((W - unicode.len(s)) / 2) + 1, y, s, f, b) end

local regions = {}
local function region(x, y, w, h, fn) regions[#regions + 1] = { x, y, w, h, fn } end
local function button(x, y, w, s, fn, blue)
  local m = blue and 0x336DBF or 0xFFFFFF
  text(x + 1, y, ("▄"):rep(w - 2), blue and 0x3392FF or 0xFFFFFF, 0xE1E1E1)
  fill(x, y + 1, w, 1, m)
  text(x + floor((w - unicode.len(s)) / 2), y + 1, s, blue and 0xFFFFFF or 0x000000, m)
  text(x + 1, y + 2, ("▀"):rep(w - 2), blue and 0x336DBF or 0xD2D2D2, 0xE1E1E1)
  region(x, y, w, 3, fn)
end

------------------------------------------------------------------ state
local running = true
local found = {}                          -- { addr, system, player, at }
local pick = nil                          -- address of the chosen Lymanos
local pin, focus, portText = "", "pin", tostring(PORT)
local msg, msgBad = nil, false
local waiting, progress = nil, nil        -- what it is doing right now, loading bar 0..1
local lastFind = -99
local S = nil                             -- the session: { addr, token, L = link, ... }

local function send(to, ...) pcall(wlan.send, to, PORT, TAG, ...) end

------------------------------------------------------------------ connect window
local WX, WY, WW, WH = 45, 9, 72, 31
local connect                             -- below
local function draw()
  regions = {}
  local x, y = WX, WY
  fill(x, y, WW, 1, 0xF0F0F0)
  fill(x, y + 1, WW, 1, 0xE1E1E1)
  text(x + 2, y + 1, "●", 0xFF4940, 0xE1E1E1)
  region(x + 1, y, 4, 3, function() running = false end)
  center(y + 1, "Lymanos Remote", 0x2D2D2D, 0xE1E1E1)
  text(x, y + 2, ("▀"):rep(WW), 0xC3C3C3, 0xE1E1E1)
  fill(x, y + 3, WW, WH - 3, 0xE1E1E1)
  text(x + 4, y + 4, "Lymanos computers in range:", 0x3C3C3C, 0xE1E1E1)
  for i = 1, 6 do
    local f = found[i]
    local on = f and f[1] == pick
    local b = on and 0x336DBF or (i % 2 == 0 and 0xF0F0F0 or 0xFFFFFF)
    fill(x + 4, y + 4 + i, WW - 8, 1, b)
    if f then
      text(x + 6, y + 4 + i, unicode.sub(f[3] .. "  -  " .. f[2] .. "  (" .. f[1]:sub(1, 4) .. ")", 1, WW - 12), on and 0xFFFFFF or 0x000000, b)
      region(x + 4, y + 4 + i, WW - 8, 1, function() pick, focus, msg = f[1], "pin", nil end)
    elseif i == 1 then text(x + 6, y + 5, "Looking...", 0x696969, b) end
  end
  if #found == 0 then
    text(x + 4, y + 12, "Turn it on there first: Settings > Remote. The port must match.", 0x696969, 0xE1E1E1)
  end
  local function box(id, yy, label, value)
    text(x + 4, yy, label, 0x000000, 0xE1E1E1)
    local b = focus == id and 0xCCDBFF or 0xFFFFFF
    fill(x + 12, yy, 16, 1, b)
    text(x + 13, yy, value .. (focus == id and "_" or ""), 0x000000, b)
    region(x + 4, yy - 1, 24, 3, function() focus = id; if id == "port" then portText = "" end end)
  end
  box("pin", y + 15, "PIN:", ("•"):rep(#pin))
  box("port", y + 18, "Port:", portText)
  text(x + 30, y + 18, "press Enter after changing it", 0x696969, 0xE1E1E1)
  local m = waiting and waiting or msg
  if m then
    for i = 0, 1 do
      local part = unicode.sub(m, i * (WW - 8) + 1, (i + 1) * (WW - 8))
      if part ~= "" then text(x + 4, y + 21 + i, part, (msgBad and not waiting) and 0xCC2440 or 0x3C3C3C, 0xE1E1E1) end
    end
  end
  if progress then                                     -- loading bar
    fill(x + 4, y + 23, WW - 8, 1, 0xC3C3C3)
    fill(x + 4, y + 23, max(1, floor((WW - 8) * min(1, progress))), 1, 0x3392FF)
  end
  button(x + WW - 36, y + WH - 4, 14, "Quit", function() running = false end)
  button(x + WW - 20, y + WH - 4, 16, "Connect", function() connect() end, true)
end
local function backdrop()
  cf, cb = nil, nil
  for y = 1, H do
    fill(1, y, W, 1, y < 13 and 0x002480 or y < 26 and 0x0049BF or y < 39 and 0x336DBF or 0x336DFF)
  end
  fill(WX + 1, WY + WH, WW, 1, 0x1E1E1E)
  fill(WX + WW, WY + 1, 1, WH, 0x1E1E1E)
end
local function showConnect(m, bad)
  waiting, pin, focus = nil, "", "pin"
  msg, msgBad = m, bad
  found, lastFind = {}, -99
  backdrop()
  draw()
end

local function setPort()
  local p = tonumber(portText)
  if not p or p < 1 or p > 65535 then portText = tostring(PORT); msg, msgBad = "The port must be a number from 1 to 65535.", true; return end
  if p ~= PORT then
    pcall(wlan.close, PORT)
    PORT = p
    pcall(wlan.open, PORT)
    local f = io.open(FILE, "w")
    if f then f:write(tostring(PORT)); f:close() end
    found, pick, lastFind = {}, nil, -99
  end
  focus = "pin"
end

------------------------------------------------------------ THE LINE BETWEEN THE TWO COMPUTERS
-- (the same code is in lymanos.lua and lymremote.lua)
-- Messages (small tables) go through in order, each exactly once: every wireless
-- packet has a number and is sent again until the other side confirms it. Walls and
-- distance make wireless packets go missing, so a lost one is noticed quickly and
-- only that one is sent again; what came after it is kept meanwhile.
local function enc(v, o)                 -- adds the text of v to the list o (big strings are not copied)
  local t = type(v)
  if t == "string" then o[#o + 1] = "s" .. #v .. ":"; o[#o + 1] = v
  elseif t == "number" then
    o[#o + 1] = "d" .. (v == math.floor(v) and v > -1e15 and v < 1e15 and string.format("%d", v) or string.format("%.17g", v)) .. ";"
  elseif t == "boolean" then o[#o + 1] = v and "t" or "f"
  elseif t == "table" then
    o[#o + 1] = "{"
    for k, x in pairs(v) do enc(k, o); enc(x, o) end
    o[#o + 1] = "}"
  else o[#o + 1] = "n" end
end
local function dec(s, i)
  local c = s:sub(i, i)
  if c == "s" then
    local e = s:find(":", i, true)
    local n = tonumber(s:sub(i + 1, e - 1))
    return s:sub(e + 1, e + n), e + n + 1
  elseif c == "d" then
    local e = s:find(";", i, true)
    return tonumber(s:sub(i + 1, e - 1)), e + 1
  elseif c == "t" then return true, i + 1
  elseif c == "f" then return false, i + 1
  elseif c == "{" then
    local t = {}
    i = i + 1
    while s:sub(i, i) ~= "}" do
      local k, v
      k, i = dec(s, i)
      v, i = dec(s, i)
      t[k] = v
    end
    return t, i + 1
  end
  return nil, i + 1
end

local function newLink(raw)              -- raw(kind, ...) sends one packet
  local L = { heard = computer.uptime(), waiting = 0 }
  local out, off = {}, 1                 -- messages still to send (each a list of texts); place in the first text
  local un, seq, got = {}, 0, 0          -- packets not confirmed yet { number, text, send again at, wait }; numbers sent / received
  local early = {}                       -- packets that came before a missing one
  local quick = 0                        -- urgent messages at the front of out
  local begun, first = false, false      -- is out[1] partly sent; is it one of the urgent ones
  local inb, inN, need = {}, 0, nil
  local ackAt, ackN = nil, 0
  function L.push(msg, urgent)           -- urgent: goes before everything that hasn't started yet
    local b, n = { "" }, 0
    enc(msg, b)
    for i = 2, #b do n = n + #b[i] end
    b[1] = n .. ";"
    if n < 6000 then b = { table.concat(b) } end
    b.i = 1
    if urgent then
      quick = quick + 1
      table.insert(out, quick + (begun and not first and 1 or 0), b)
    else out[#out + 1] = b end
    L.waiting = L.waiting + n
  end
  function L.idle() return #out == 0 and #un == 0 end
  local function packet()
    local p, n = {}, 0
    while out[1] and n < 7000 do
      local m = out[1]
      if not begun then begun, first = true, quick > 0 end
      local piece = m[m.i]:sub(off, off + 6999 - n)
      p[#p + 1] = piece
      n = n + #piece
      off = off + #piece
      if off > #m[m.i] then
        m[m.i] = false                   -- sent: its memory can go
        m.i, off = m.i + 1, 1
        if not m[m.i] then
          table.remove(out, 1)
          if first then quick = quick - 1 end
          begun, first = false, false
        end
      end
    end
    L.waiting = max(0, L.waiting - n)
    return table.concat(p)
  end
  -- send what is due, at most n new packets (each one takes a game tick)
  function L.pump(n)
    local up = computer.uptime()
    for _, p in ipairs(un) do
      if up >= p[3] and n > 0 then
        raw("P", p[1], got, p[2])
        p[4] = min(2, p[4] * 1.25)       -- no answer at all: ask less and less often
        p[3] = computer.uptime() + p[4]
        ackAt, ackN = nil, 0
        n = n - 1
      end
    end
    while n > 0 and out[1] and #un < 8 do
      seq = seq + 1
      local p = { seq, packet(), 0, 0.4 }
      un[#un + 1] = p
      raw("P", seq, got, p[2])
      p[3] = computer.uptime() + p[4]
      ackAt, ackN = nil, 0
      n = n - 1
    end
    if ackAt and (computer.uptime() >= ackAt or ackN >= 4) then ackAt, ackN = nil, 0
      local have = {}                    -- what is here already although one before it is missing
      for k in pairs(early) do have[#have + 1] = k end
      raw("A", got, table.concat(have, ","))
    end
  end
  function L.busy() return ackAt ~= nil or un[1] ~= nil or out[1] ~= nil end
  local function confirmed(n)
    if type(n) ~= "number" then return end
    while un[1] and un[1][1] <= n do table.remove(un, 1) end
  end
  -- a packet came in; whole messages go to fn
  function L.recv(fn, kind, a, b, c)
    L.heard = computer.uptime()
    if kind == "A" then
      confirmed(a)
      if type(b) == "string" and b ~= "" then
        local top = 0
        for k in b:gmatch("%d+") do
          k = tonumber(k)
          top = max(top, k)
          for i = #un, 1, -1 do if un[i][1] == k then table.remove(un, i) end end
        end
        for _, p in ipairs(un) do        -- later ones arrived, this one didn't: again right away
          if p[1] < top and p[4] <= 0.4 then p[3], p[4] = 0, 0.41 end
        end
      end
      return
    end
    if kind == "Q" then ackAt = 0; return end          -- "are you there?"
    confirmed(b)
    if type(a) ~= "number" or type(c) ~= "string" then return end
    if a ~= got + 1 then
      if a > got and a <= got + 16 then early[a] = c end
      ackAt = 0
      return
    end
    ackN = ackN + 1
    ackAt = next(early) and 0 or ackAt or computer.uptime() + 0.1
    while c do
      got = got + 1
      inb[#inb + 1] = c
      inN = inN + #c
      c = early[got + 1]
      early[got + 1] = nil
    end
    while true do
      if need and inN < need then return end
      if not need and #inb == 0 then return end
      local s = table.concat(inb)
      if not need then
        local e = s:find(";", 1, true)
        if not e then inb = { s }; return end
        need = tonumber(s:sub(1, e - 1))
        s = s:sub(e + 1)
        inb, inN = { s }, #s
      end
      if inN < need then return end
      local msg = dec(s:sub(1, need), 1)
      s = s:sub(need + 1)
      inb, inN, need = s ~= "" and { s } or {}, #s, nil
      fn(msg)
    end
  end
  return L
end

------------------------------------------------------------------ talking to the main computer
-- S.inbox = key presses, clicks... that came in while something else was awaited
local function over(why) S.dead = why; error("REMOTE ENDED", 0) end

local lostBox
local function onMessage(m)
  local k = m[1]
  if k == "re" then
    if S.unwanted[m[2]] then S.unwanted[m[2]] = nil else S.answers[m[2]] = { m[3] } end
  elseif k == "net" then
    S.inbox[#S.inbox + 1] = table.pack("modem_message", S.addrOf, table.unpack(m, 2, m.n - 1))
  elseif k == "hello" then S.hello = m
  elseif k == "stop" then S.stop = true
  elseif k == "fail" then
    if m[2] ~= "" then S.failed[m[2]] = true end
    S.far.note = m[2] ~= "" and tostring(m[2]):match("[^/]*$") or tostring(m[3])
  elseif k == "again" then S.again[#S.again + 1] = m[2]
  elseif k == "webok" or k == "webd" or k == "webend" or k == "webx" then
    local w = S.web[m[2]]
    if w then
      if k == "webok" then w.on, w.code, w.msg, w.hd = true, m[3], m[4], m[5]
      elseif k == "webd" then w.parts[#w.parts + 1] = m[3]
      elseif k == "webend" then w.done = true; w.code = m[3] or w.code
      else w.err = m[3] end
    end
  end
end

-- waits up to t seconds for one signal; everything that isn't ours goes to the inbox
local function step(t, burst)
  S.L.pump(burst or 1)
  local ev = table.pack(event.pull(S.L.busy() and min(t, 0.05) or t))
  if ev[1] == "modem_message" then
    if ev[4] == PORT and ev[6] == TAG and ev[3] == S.addr then
      if ev[7] == "X" and ev[8] == S.token then S.gone = true
      elseif ev[7] == "OK" and not S.hello and ev[8] ~= S.token then      -- it also got a repeated login: that one counts
        S.token, S.gone = ev[8], nil
        S.L = newLink(function(kind, ...) send(S.addr, kind, S.token, ...) end)
      elseif ev[8] == S.token then S.L.recv(onMessage, ev[7], ev[9], ev[10], ev[11]) end
    end
  elseif ev[1] then S.inbox[#S.inbox + 1] = ev end
  local up = computer.uptime()
  if up - S.L.heard > 3 and up - S.asked > 1 then S.asked = up; send(S.addr, "Q", S.token) end
end

-- no answer for a while: everything waits, so nothing can be done that might not be saved
lostBox = function()
  local cells, x0, y0, w, h = {}, 46, 20, 70, 9
  for y = y0, y0 + h - 1 do for x = x0, x0 + w - 1 do cells[#cells + 1] = { x, y, gpu.get(x, y) } end end
  local of, ob = gpu.getForeground(), gpu.getBackground()
  cf, cb = nil, nil
  fill(x0, y0, w, h, 0xE1E1E1)
  center(y0 + 2, "Connection to the main computer lost - trying again...", 0x000000, 0xE1E1E1)
  center(y0 + 4, "Lymanos waits here and goes on when it is back.", 0x696969, 0xE1E1E1)
  center(y0 + 6, "To give up, press Q (the last few seconds may not be saved).", 0x696969, 0xE1E1E1)
  while computer.uptime() - S.L.heard > 3 and not S.gone do
    local n = #S.inbox
    step(0.25, 4)
    for i = #S.inbox, n + 1, -1 do                        -- clicks made meanwhile don't count
      local e = S.inbox[i]
      if e[1] == "key_down" and (e[3] == 113 or e[3] == 81) then S.quit = true end
      if e[1] ~= "modem_message" then table.remove(S.inbox, i) end
    end
    if S.quit then over("You left while the connection was down. Lymanos opens on the main computer within a minute.") end
  end
  for _, c in ipairs(cells) do gpu.setForeground(c[4]); gpu.setBackground(c[5]); gpu.set(c[1], c[2], c[3]) end
  gpu.setForeground(of); gpu.setBackground(ob)
  cf, cb = nil, nil
end
local function alive()
  if S.dead then error("REMOTE ENDED", 0) end
  if not S.gone and computer.uptime() - S.L.heard > 8 then lostBox() end
  if S.gone then over(S.byeSent and "" or "The main computer ended the session. Anything done after the connection dropped wasn't saved.") end
end

local function ask(what, p)
  if S.dead then return nil end
  S.id = S.id + 1
  local id = S.id
  S.L.push({ "ask", id, what, p })
  while not S.answers[id] do step(0.05, 8); alive() end
  local r = S.answers[id][1]
  S.answers[id] = nil
  return r
end

------------------------------------------------------------------ the main computer's drives
-- Lymanos gets these instead of this computer's own file system. What it writes is
-- collected and sent as one step each time it is done with a click, and the main
-- computer does all of a step or nothing. Only the part of a file that changed is sent.
-- a big file is read in pieces, so it is never in memory as a whole.
-- next piece = fn() (nil at the end, false if it can't be read); fn(true) = stop
local BIG = 48000                         -- from this size on
local function reader(p, total)
  local ids, from = {}, 0
  return function(stop)
    if stop then for _, id in ipairs(ids) do S.unwanted[id], S.answers[id] = not S.answers[id] or nil, nil end; ids, from = {}, total; return end
    while from < total and #ids < 4 do
      S.id = S.id + 1
      ids[#ids + 1] = S.id
      S.L.push({ "ask", S.id, "part", { p, from, 14000 } })
      from = from + 14000
    end
    local id = table.remove(ids, 1)
    if not id then return nil end
    while not S.answers[id] do step(0.05, 8); alive() end
    local c = S.answers[id][1]
    S.answers[id] = nil
    return c or false
  end
end
local function pieces(p, total, fn)
  local nextOne = reader(p, total)
  while true do
    local c = nextOne()
    if c == nil then return true elseif c == false then nextOne(true); return false end
    fn(c)
  end
end

local dirs, data, size                    -- folder -> entries; file -> text (in memory only); bytes of it
local used = {}                           -- file -> when it was last needed
local had = {}                            -- was it there before this step?
local batch, first, open                  -- this step's changes; what a file held before it; files to ask for again
local function norm(p)
  p = ("/" .. tostring(p)):gsub("//+", "/")
  if #p > 1 then p = p:gsub("/$", "") end
  return p
end
local function here(p) return p:find("^/tmp") or p:find("lymanos_clock", 1, true) end      -- the clock file stays on this computer
local function parent(p) local d, n = p:match("^(.*)/([^/]+)$"); return d == "" and "/" or d, n end
local function dirOf(d)
  if dirs[d] == nil then
    local r = ask("list", d == "/" and "/" or d .. "/")
    if not r then dirs[d] = false
    else
      local t = {}
      for _, e in ipairs(r) do t[e[1]] = { size = e[2], ms = e[3], dir = e[4] } end
      dirs[d] = t
    end
  end
  return dirs[d]
end
local function stat(p)
  if p == "/" then return { size = 0, ms = 0, dir = true } end
  local d, n = parent(p)
  local t = dirOf(d)
  return t and t[n] or nil
end
local function stamp()
  local f = io.open("/tmp/.lymremote_clock", "w")
  if f then f:write("t"); f:close(); return filesystem.lastModified("/tmp/.lymremote_clock") end
  return 0
end
local function keep(p, s)
  if data[p] then size = size - #data[p]; data[p] = nil end
  used[p] = computer.uptime()
  if not s or #s > BIG then return end
  if size + #s > 300000 or computer.freeMemory() < 150000 + #s then
    if #batch > 0 then return end
    for q, t in pairs(data) do             -- too much: forget what wasn't used for a while (it is read again when needed)
      if used[q] < computer.uptime() - 120 or size > 300000 then size = size - #t; data[q] = nil end
    end
  end
  data[p] = s
  size = size + #s
end
local function sendStep()
  if #batch == 0 then return end
  local ops = {}
  for _, o in ipairs(batch) do
    if o.spool then ops[#ops + 1] = { o.gone and "drop" or "file", o[2], o.spool, o.size }
    elseif not o.gone then
      local k, p, s = o[1], o[2], o[3]
      local was = k == "put" and o.was
      if was and #was > 0 then
        -- same start and same end as before? then only the middle travels
        local n, a, lo, b = min(#was, #s), 0, 0, 1024
        while b >= 1 do
          while a + b <= n and was:sub(a + 1, a + b) == s:sub(a + 1, a + b) do a = a + b end
          b = floor(b / 4)
        end
        b = 1024
        while b >= 1 do
          while a + lo + b <= n and was:sub(-lo - b, -lo - 1) == s:sub(-lo - b, -lo - 1) do lo = lo + b end
          b = floor(b / 4)
        end
        if a + lo > 40 and not S.failed[p] then ops[#ops + 1] = { "patch", p, a, lo, s:sub(a + 1, #s - lo), #was }
        else ops[#ops + 1] = { k, p, s } end
      else ops[#ops + 1] = { k, p, s } end
    end
  end
  for _, o in ipairs(ops) do if o[1] == "put" or o[1] == "file" then S.failed[o[2]] = nil end end
  batch, first, open, had = {}, {}, {}, {}
  if #ops > 0 then S.L.push({ "save", ops }) end
end
local function before(p)                   -- what the main computer has for this file
  if had[p] == nil then had[p] = stat(p) ~= nil end
  if first[p] == nil then first[p] = data[p] or false end
  return first[p]
end
local function setFile(p, s, spool, n1)  -- s = its text, or spool = the number it was sent under, n1 bytes
  local d, n = parent(p)
  local t = dirOf(d)
  if not t then return false end
  local was = before(p)
  for _, o in ipairs(batch) do if o[2] == p and (o[1] == "put" or o[1] == "del") then o.gone = true end end
  batch[#batch + 1] = { "put", p, s, was = s and was or nil, spool = spool, size = n1 }
  t[n] = { size = n1 or #s, ms = stamp(), dir = false }
  open[p] = true
  keep(p, s)
  return true
end
local function getFile(p)
  if data[p] then used[p] = computer.uptime(); return data[p] end
  if open[p] then sendStep() end           -- changed in this step and not in memory: hand it over first
  local st, t = stat(p), {}
  if not st or not pieces(p, st.size, function(c) t[#t + 1] = c end) then return nil end
  t = table.concat(t)
  keep(p, t)
  return t
end

local FS = {}
function FS.exists(p) p = norm(p); if here(p) then return filesystem.exists(p) end return stat(p) ~= nil end
function FS.isDirectory(p) p = norm(p); if here(p) then return filesystem.isDirectory(p) end local s = stat(p); return s ~= nil and s.dir end
function FS.size(p) p = norm(p); if here(p) then return filesystem.size(p) end local s = stat(p); return s and s.size or 0 end
function FS.lastModified(p) p = norm(p); if here(p) then return filesystem.lastModified(p) end local s = stat(p); return s and s.ms or 0 end
function FS.list(p)
  p = norm(p)
  if here(p) then return filesystem.list(p) end
  local t = dirOf(p)
  if not t then return nil, "no such file or directory: " .. p end
  local l, i = {}, 0
  for n, e in pairs(t) do l[#l + 1] = n .. (e.dir and "/" or "") end
  table.sort(l)
  return function() i = i + 1; return l[i] end
end
function FS.makeDirectory(p)
  p = norm(p)
  if stat(p) then return nil, "file or directory with that name already exists" end
  local d, n = parent(p)
  if not dirOf(d) then FS.makeDirectory(d) end
  dirs[d] = dirs[d] or {}
  dirs[d][n] = { size = 0, ms = stamp(), dir = true }
  dirs[p] = {}
  batch[#batch + 1] = { "dir", p }
  return true
end
function FS.remove(p)
  p = norm(p)
  if here(p) then return filesystem.remove(p) end
  if not stat(p) then return nil, "no such file or directory" end
  before(p)
  local was = false
  for _, o in ipairs(batch) do if o[2] == p and o[1] == "put" and not o.gone then o.gone = true end end
  batch[#batch + 1] = { "del", p }
  local d, n = parent(p)
  dirs[d][n], dirs[p] = nil, nil
  keep(p, nil)
  open[p] = true
  return true
end
function FS.rename(a, b)
  a, b = norm(a), norm(b)
  local st = stat(a)
  local d, n = parent(b)
  if not st or not dirOf(d) then return nil, "no such file or directory" end
  local put
  for _, o in ipairs(batch) do if o[2] == a and o[1] == "put" and not o.gone then put = o end end
  if put then
    -- "write a .tmp file, delete the old one, rename": the same as just writing the new text
    local was = before(b)
    for _, o in ipairs(batch) do if o[2] == b and (o[1] == "del" or o[1] == "put") then o.gone = true end end
    batch[#batch + 1] = { "put", b, put[3], was = put[3] and was or nil, spool = put.spool, size = put.size }
    put.gone, put.spool = true, nil
    if had[a] then batch[#batch + 1] = { "del", a } end
  else
    sendStep()
    batch[1] = { "ren", a, b }
    sendStep()
  end
  local s = data[a]
  local da, na = parent(a)
  dirs[da][na] = nil
  dirs[d][n] = st
  if st.dir then dirs[b], dirs[a] = nil, nil end
  keep(a, nil)
  keep(b, s)
  open[a], open[b] = true, true
  return true
end
local drives, drivesAt, driveOf = {}, -99, {}
local function loadDrives()
  if computer.uptime() - drivesAt < 8 then return end
  drives, driveOf = ask("mounts") or drives, {}
  drivesAt = computer.uptime()
  for _, m in ipairs(drives) do
    driveOf[m.a] = m
    m.proxy = { address = m.a, type = "filesystem", isReadOnly = function() return m.ro end, getLabel = function() return m.label end,
      spaceTotal = function() return m.total end, spaceUsed = function() return m.used end }
  end
end
function FS.mounts()
  loadDrives()
  local i = 0
  return function() i = i + 1; if drives[i] then return drives[i].proxy, drives[i].path end end
end
function FS.get(p)
  loadDrives()
  p = norm(p)
  local best
  for _, m in ipairs(drives) do
    local q = norm(m.path)
    if (q == "/" or p == q or p:sub(1, #q + 1) == q .. "/") and (not best or #q > #norm(best.path)) then best = m end
  end
  if best then return best.proxy, best.path end
end

-- a file opened by Lymanos: lives in memory, handed over when it is closed
local function openFile(p, mode)
  p, mode = norm(p), (mode or "r"):gsub("b", "")
  if here(p) then return io.open(p, mode) end
  local st = stat(p)
  if st and st.dir then return nil, p .. ": is a directory" end
  local f = {}
  if mode == "r" then
    if not st then return nil, p .. ": file not found" end
    local s, at, nextOne = nil, 1, nil
    if st.size > BIG and not data[p] then
      if open[p] then sendStep() end
      nextOne = reader(p, st.size)
      s = nextOne()
    else s = getFile(p) end
    if not s then return nil, p .. ": can't be read" end
    local function more()                    -- the next piece of a big file; false = there is none
      local c = nextOne and nextOne()
      if not c then nextOne = nil; return false end
      s, at = s:sub(at) .. c, 1
      return true
    end
    local function line(full)
      while not s:find("\n", at, true) and more() do end
      if at > #s then return nil end
      local e = s:find("\n", at, true)
      local l = s:sub(at, e and (full and e or e - 1) or #s)
      at = (e or #s) + 1
      return l
    end
    function f:read(what)
      if type(what) == "number" then
        while #s - at + 1 < what and more() do end
        if at > #s then return nil end
        local r = s:sub(at, at + what - 1); at = at + what; return r
      end
      what = tostring(what or "l"):gsub("^%*", "")
      if what:sub(1, 1) == "a" then
        local t = { s:sub(at) }
        s, at = "", 1
        while more() do t[#t + 1] = s; s = "" end
        return table.concat(t)
      end
      return line(what:sub(1, 1) == "L")
    end
    function f:lines() return function() return line() end end
    function f:close() if nextOne then nextOne(true); nextOne = nil end return true end
    function f:write() return nil, "opened for reading" end
    return f
  end
  if not dirOf((parent(p))) then return nil, p .. ": no such directory" end
  local parts, closed, held, total, spool = {}, false, 0, 0, nil
  -- a big file leaves while it is being written
  local function flush()
    if not spool then S.id = S.id + 1; spool = S.id end
    S.L.push({ "w", spool, table.concat(parts), p })
    parts, held = {}, 0
    while S.L.waiting > 60000 and (S.L.waiting > 150000 or computer.freeMemory() < 400000) do step(0.05, 8); alive() end
  end
  function f:write(...)
    if closed then return nil, "file is closed" end
    for i = 1, select("#", ...) do
      local x = tostring((select(i, ...)))
      parts[#parts + 1] = x
      held, total = held + #x, total + #x
    end
    if mode ~= "a" and held > (spool and 12000 or BIG) then flush() end
    return self
  end
  function f:read() return nil, "opened for writing" end
  function f:close()
    if closed then return nil, "file is closed" end
    closed = true
    if spool then
      if held > 0 then flush() end
      return setFile(p, nil, spool, total)
    end
    local s = table.concat(parts)
    parts = {}
    if mode == "a" and st then
      if data[p] and #data[p] + #s < BIG then setFile(p, data[p] .. s)
      else
        batch[#batch + 1] = { "add", p, s }
        keep(p, nil)
        local d, n = parent(p)
        dirs[d][n] = { size = st.size + #s, ms = stamp(), dir = false }
        open[p] = true
      end
    else setFile(p, s) end
    return true
  end
  return f
end

------------------------------------------------------------------ what Lymanos sees
local function pull(t)
  sendStep()
  while S.again[1] do                       -- the main computer wants a whole file, not just the change
    local p = table.remove(S.again, 1)
    if data[p] then S.L.push({ "save", { { "put", p, data[p] } } }) end
  end
  local till = computer.uptime() + (t or math.huge)
  while true do
    alive()
    if S.stop and not S.stopped then S.stopped = true; error("REMOTE STOP", 0) end
    local e = table.remove(S.inbox, 1)
    if e then return table.unpack(e, 1, e.n) end
    local left = till - computer.uptime()
    if left <= 0 and S.pulled then S.pulled = false; return nil end
    step(max(0, min(left, 0.5)))
    S.pulled = true
  end
end

local function world(hello)
  local function with(base, new) return setmetatable(new, { __index = base }) end
  local far = S.far
  local net = { address = hello.addr, type = "modem", isWireless = function() return true end, isWired = function() return false end,
    getStrength = function() return 400 end, setStrength = function(n) return n end, maxPacketSize = function() return 8192 end,
    open = function(p) S.L.push({ "open", p }); return true end, close = function(p) if p then S.L.push({ "close", p }) end return true end,
    isOpen = function() return true end,
    send = function(to, p, ...) sendStep(); S.L.push({ "send", to, p, n = 3 + select("#", ...), ... }); return true end,
    broadcast = function(p, ...) sendStep(); S.L.push({ "cast", p, n = 2 + select("#", ...), ... }); return true end }
  local web
  if not component.list("internet")() then
    -- no Internet Card here: the main computer fetches the page
    web = { address = "main-internet", type = "internet", isHttpEnabled = function() return true end, isTcpEnabled = function() return false end,
      request = function(url, post, headers)
        S.id = S.id + 1
        local id, w = S.id, { parts = {} }
        S.web[id] = w
        S.L.push({ "web", id, url, post, headers })
        return { finishConnect = function() if w.err then error(w.err, 0) end return w.on == true end,
          response = function() if w.on then return w.code, w.msg, w.hd end end,
          read = function()
            if w.parts[1] then return table.remove(w.parts, 1) end
            if w.err then error(w.err, 0) end
            if w.done then S.web[id] = nil; return nil end
            return ""
          end,
          close = function() if S.web[id] and not w.done then S.L.push({ "webend", id }) end S.web[id] = nil end }
      end }
  end
  local comp = with(component, {
    list = function(kind, exact)
      if kind == "modem" or (kind == "internet" and web) then
        local a, done = kind == "modem" and hello.addr or web.address, false
        return setmetatable({}, { __call = function() if not done then done = true; return a, kind end end })
      end
      return component.list(kind, exact)
    end,
    proxy = function(a)
      if a == hello.addr then return net elseif web and a == web.address then return web elseif driveOf[a] then return driveOf[a].proxy end
      return component.proxy(a)
    end,
    type = function(a) if driveOf[a] then return "filesystem" elseif a == hello.addr then return "modem" end return component.type(a) end,
  })
  local pc = with(computer, { getDeviceInfo = function()
    local t = {}
    for k, v in pairs(computer.getDeviceInfo() or {}) do t[k] = v end
    for a, m in pairs(driveOf) do t[a] = m.info end
    return t
  end })
  local mods = { component = comp, computer = pc, filesystem = with(filesystem, FS), event = with(event, { pull = pull }) }
  local env = with(_G, { LYMREMOTE = far, require = function(n) return mods[n] or require(n) end })
  env.io = with(io, { open = openFile, stderr = { write = function(_, ...) S.said = (S.said or "") .. table.concat({ ... }) end } })
  env.os = with(os, { sleep = function(t) local till = computer.uptime() + (t or 0); repeat step(max(0, min(0.05, till - computer.uptime()))) until computer.uptime() >= till end })
  env.loadfile = function(p)
    local name = S.programs[norm(p)]
    if not name then return nil, tostring(p) .. " is missing on the main computer" end
    return loadfile(PROGRAMS .. name, "t", env)
  end
  return env
end

------------------------------------------------------------------ a session
-- program files (not your data) are kept here so logging in is quick next time
local function getPrograms()
  local have = {}
  local f = io.open(PROGRAMS .. "versions", "r")
  if f then
    local ok, t = pcall(serial.unserialize, f:read("*a") or "")
    f:close()
    if ok and type(t) == "table" then have = t end
  end
  if not filesystem.exists(PROGRAMS) then filesystem.makeDirectory(PROGRAMS) end
  S.programs = {}
  local list = ask("programs") or {}
  for i, p in ipairs(list) do
    S.programs[norm(p[2])] = p[1]
    if have[p[1]] ~= p[3] or not filesystem.exists(PROGRAMS .. p[1]) then
      waiting, progress = "Getting the program from the main computer (only after an update)...", (i - 1) / #list; draw()
      local total, n, last = tonumber(p[3]:match("^%d+")), 0, 0
      have[p[1]] = nil
      local g = io.open(PROGRAMS .. p[1], "wb")
      local ok = g ~= nil
      if g then
        local got = pieces(p[2], total, function(c)
          if ok and not g:write(c) then ok = false end
          n = n + #c
          if n - last > 40000 then last = n; progress = (i - 1 + n / total) / #list; draw() end
        end)
        g:close()
        if not got then error("Couldn't read " .. p[2] .. " on the main computer.", 0) end
      end
      if not ok or filesystem.size(PROGRAMS .. p[1]) ~= total then
        error("Not enough room on this computer's drive for the Lymanos program (about 800 KB).", 0)
      end
      have[p[1]] = p[3]
      f = io.open(PROGRAMS .. "versions", "w")
      if f then f:write(serial.serialize(have)); f:close() end
    end
  end
  if not S.programs then error("", 0) end
end

-- ask for the files Lymanos reads at the start all together: one trip instead of twenty
local function prefetch()
  waiting, progress = "Opening your Lymanos...", 0.9; draw()
  local want = {}
  for n, e in pairs(dirOf("/home") or {}) do
    if not e.dir and e.size < 60000 and (n:find("^lymanos_.*%.dat$") and not n:find("archive") or n == "lymnotepad.dat") then want[#want + 1] = "/home/" .. n end
  end
  for n, e in pairs(dirOf("/home/mail") or {}) do
    if e.dir then
      local box = "/home/mail/" .. n
      for m, e2 in pairs(dirOf(box) or {}) do if m:find("%.dat$") and e2.size < 60000 then want[#want + 1] = box .. "/" .. m end end
    end
  end
  local ids = {}
  for _, p in ipairs(want) do S.id = S.id + 1; ids[S.id] = p; S.L.push({ "ask", S.id, "read", p }) end
  for id, p in pairs(ids) do
    while not S.answers[id] do step(0.05, 8); alive() end
    keep(p, S.answers[id][1])
    S.answers[id] = nil
  end
end

local function session(addr, token)
  S = { addr = addr, token = token, addrOf = addr, answers = {}, inbox = {}, again = {}, web = {}, unwanted = {}, failed = {}, id = 0, asked = 0, far = {} }
  S.L = newLink(function(kind, ...) send(addr, kind, S.token, ...) end)
  dirs, data, size, batch, first, open, had = {}, {}, 0, {}, {}, {}, {}
  drives, drivesAt, driveOf = {}, -99, {}
  local why, bad
  local ok, e = pcall(function()
    waiting, progress = "Lymanos is closing on the main computer...", 0.02; draw()
    while not S.hello do
      step(0.1)
      if S.gone or computer.uptime() - S.L.heard > 25 then error("The main computer didn't answer.", 0) end
    end
    S.addrOf = S.hello.addr
    if not S.hello.v then error("Put the newer lymanos.lua (3.2.2) on the main computer first.", 0) end
    if computer.totalMemory() < (S.hello.memory or 0) * 0.6 then
      S.far.note = "This computer has much less memory than the main one. If apps close, add memory."
    end
    getPrograms()
    prefetch()
    local env = world(S.hello)
    local fn, err = env.loadfile("/home/lymanos.lua")
    if not fn then for p, n in pairs(S.programs) do if n == "lymanos.lua" then fn, err = env.loadfile(p) end end end
    if not fn then error(tostring(err), 0) end
    S.inbox = {}
    fn()
    fn, env = nil, nil
  end)
  if not ok and not S.dead then why, bad = tostring(e), true end
  if S.said and not S.dead and not S.said:find("REMOTE STOP") then why, bad = "Lymanos stopped: " .. S.said, true end
  if S.stopped then why = "Someone took over at the main computer." end
  -- hand over the last changes, then say goodbye
  if not S.dead then
    ok, e = pcall(function()
      sendStep()
      for p in pairs(S.failed) do if data[p] then S.L.push({ "save", { { "put", p, data[p] } } }) end end   -- try once more
      S.byeSent = true
      S.L.push({ "bye" })
      local till = computer.uptime() + 20
      while not S.L.idle() and not S.gone and computer.uptime() < till do step(0.05, 8) end
      if not S.L.idle() and not S.gone then why, bad = "The connection dropped while leaving: the last few seconds may not be saved.", true end
    end)
    if not ok then why, bad = tostring(e), true end
  elseif S.dead ~= "" then why, bad = S.dead, true end
  S, dirs, data, batch, first, open = nil, nil, nil, nil, nil, nil
  progress = nil
  if why then why = why:gsub("%s+", " ") end
  gpu.setResolution(W, H)
  for _ = 1, 3 do os.sleep(0) end           -- let Lua clear out the old program
  showConnect(why or "Disconnected. Lymanos is open on the main computer again.", bad)
end

connect = function()
  if focus == "port" then setPort() end
  if not pick then msg, msgBad = "Click your Lymanos in the list first.", true; return end
  if #pin < 4 then msg, msgBad, focus = "Type the PIN (4 to 8 digits).", true, "pin"; return end
  msg, waiting = nil, "Connecting..."
  draw()
  -- wireless messages can get lost, so the login is repeated until there is an answer
  local up = computer.uptime()
  local till, nextTry, tries, heard = up + 20, up, 0, 0
  while computer.uptime() < till do
    if computer.uptime() >= nextTry then
      tries = tries + 1
      if tries == 4 then waiting = "Weak signal - still trying..."; draw() end
      send(pick, "LOGIN", pin)
      send(pick, "FIND")
      nextTry = computer.uptime() + 1.5
    end
    local ev = table.pack(event.pull(0.25, "modem_message"))
    if ev[1] and ev[4] == PORT and ev[6] == TAG and ev[3] == pick then
      if ev[7] == "OK" then session(pick, ev[8]); return
      elseif ev[7] == "NO" then waiting, pin = nil, ""; msg, msgBad = tostring(ev[8]), true; return
      elseif ev[7] == "HERE" then heard = heard + 1 end
    end
  end
  waiting = nil
  msgBad = true
  msg = heard == 0 and "No answer: out of range, or Lymanos isn't running there."
    or "It is in range (" .. heard .. " of " .. tries .. " heard) but the login gets no answer. Restart Lymanos there."
end

local function find()
  local up = computer.uptime()
  if up - lastFind < 3 then return end
  lastFind = up
  for i = #found, 1, -1 do
    if up - found[i][4] > 10 then if pick == found[i][1] then pick = nil end; table.remove(found, i); draw() end
  end
  pcall(wlan.broadcast, PORT, TAG, "FIND")
end

local function click(x, y)
  for i = #regions, 1, -1 do
    local r = regions[i]
    if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then
      r[5]()
      if running then draw() end
      return
    end
  end
end

local function main()
  gpu.setResolution(W, H)
  showConnect()
  while running do
    find()
    local ev = table.pack(event.pull(0.5))
    local name = ev[1]
    if name == "modem_message" and ev[4] == PORT and ev[6] == TAG and ev[7] == "HERE" then
      local known = false
      for _, f in ipairs(found) do if f[1] == ev[3] then f[2], f[3], f[4] = tostring(ev[8]), tostring(ev[9]), computer.uptime(); known = true end end
      if not known then
        found[#found + 1] = { ev[3], tostring(ev[8]), tostring(ev[9]), computer.uptime() }
        pick = pick or ev[3]
        draw()
      end
    elseif name == "touch" then click(ev[3], ev[4])
    elseif name == "interrupted" then running = false
    elseif name == "key_down" then
      local ch, code = ev[3] or 0, ev[4]
      if code == 28 or code == 156 then if focus == "port" then setPort() else connect() end
      elseif code == 15 then
        if focus == "port" then setPort() else focus, portText = "port", "" end
      elseif code == 14 then
        if focus == "pin" then pin = pin:sub(1, -2) else portText = portText:sub(1, -2) end
      elseif ch >= 48 and ch <= 57 then
        if focus == "pin" and #pin < 8 then pin = pin .. string.char(ch)
        elseif focus == "port" and #portText < 5 then portText = portText .. string.char(ch) end
      end
      draw()
    end
  end
end

local oldW, oldH = gpu.getResolution()
local ok, err = xpcall(main, debug.traceback)
pcall(wlan.close, PORT)
gpu.setResolution(oldW, oldH)
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
