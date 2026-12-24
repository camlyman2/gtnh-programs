--[[
  lymremote.lua  -  use your Lymanos from a second computer

  This program only shows the picture of your Lymanos and sends your clicks and
  keys to it. Everything runs on the main computer: your bank account, stocks,
  casino, email and documents stay there and nothing of them is saved here.

  On the main computer (lymanos.lua 3.1 or newer):
    Settings > Remote: type a PIN and turn Remote access on.
  Here:
    run lymremote, click your Lymanos in the list, type the PIN, press Enter.
  To stop: Disconnect Remote in the ◆ menu, or Ctrl+Alt+C.

  Needs: tier 3 GPU + tier 3 screen (160x50), a keyboard and a Wireless Network
  Card, in wireless range of the main computer. No Internet Card needed.
  The only file it writes is /home/lymremote.dat: the port number.
]]
local PORT = 4050                        -- the same port as in Settings > Remote (can be changed on screen)
local FILE = "/home/lymremote.dat"

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local kb        = require("keyboard")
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
local waiting = nil                       -- uptime of the login sent
local lastFind = -99
local S = nil                             -- the connection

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
  local m = waiting and "Connecting..." or msg
  if m then
    for i = 0, 1 do
      local part = unicode.sub(m, i * (WW - 8) + 1, (i + 1) * (WW - 8))
      if part ~= "" then text(x + 4, y + 21 + i, part, (msgBad and not waiting) and 0xCC2440 or 0x3C3C3C, 0xE1E1E1) end
    end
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
  S, waiting, pin, focus = nil, nil, "", "pin"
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

connect = function()
  if focus == "port" then setPort() end
  if not pick then msg, msgBad = "Click your Lymanos in the list first.", true; return end
  if #pin < 4 then msg, msgBad, focus = "Type the PIN (4 to 8 digits).", true, "pin"; return end
  msg, waiting = nil, computer.uptime()
  send(pick, "LOGIN", pin)
end

------------------------------------------------------------------ the picture
local function n2(s, i) local a, b = s:byte(i, i + 1); return a * 256 + b end
local function n3(s, i) local a, b, c = s:byte(i, i + 2); return a * 65536 + b * 256 + c end
local function paint(s)
  local i, n = 1, #s
  while i <= n do
    local op = s:sub(i, i)
    if op == "B" then bg(n3(s, i + 1)); i = i + 4
    elseif op == "F" then fg(n3(s, i + 1)); i = i + 4
    elseif op == "S" then
      local x, y = s:byte(i + 1, i + 2)
      local l = n2(s, i + 3)
      gpu.set(x, y, s:sub(i + 5, i + 4 + l))
      i = i + 5 + l
    elseif op == "R" then
      local x, y, times, l = s:byte(i + 1, i + 4)
      gpu.fill(x, y, times, 1, s:sub(i + 5, i + 4 + l))
      i = i + 5 + l
    elseif op == "C" then
      local x, y, w, h = s:byte(i + 1, i + 4)
      gpu.copy(x, y, w, h, n2(s, i + 5) - 1000, n2(s, i + 7) - 1000)
      i = i + 9
    else error("The two programs don't match: use the newest lymanos.lua and lymremote.lua.", 0) end
  end
end

------------------------------------------------------------------ connected
-- clicks and keys are numbered and kept until the main computer says it got them.
-- It never does the same number twice, so sending one again is safe
local function transmit(e)
  e.at = computer.uptime()
  send(S.addr, "E", S.token, S.gen, S.seq, e.n, e.data)
end
local function input(t)
  if #S.out >= 200 then return end                     -- the connection is stuck: don't pile up clicks
  t.c, t.s = kb.isControlDown() and true or nil, kb.isShiftDown() and true or nil
  S.n = S.n + 1
  local e = { n = S.n, data = serial.serialize(t) }
  S.out[#S.out + 1] = e
  if #S.out <= 8 then transmit(e) end
end
local function gotInput(n)
  if type(n) ~= "number" then return end
  local freed = false
  while S.out[1] and S.out[1].n <= n do table.remove(S.out, 1); freed = true end
  if freed then for i = 1, min(8, #S.out) do if not S.out[i].at then transmit(S.out[i]) end end end
end
local function flushDrag()
  local d = S.drag
  if d then S.drag, S.dragAt = nil, computer.uptime(); input(d) end
end

local function onPicture(last, gen, seq, evt, data)
  gotInput(evt)
  if gen < S.gen then return end
  if gen > S.gen then
    if seq ~= 1 then                                   -- the start is missing: ask for all of it
      if computer.uptime() - S.syncAt > 0.4 then S.syncAt = computer.uptime(); send(S.addr, "SYNC", S.token, gen, 0) end
      return
    end
    S.gen, S.seq = gen, 0
    cf, cb = nil, nil
  end
  if seq ~= S.seq + 1 then
    if seq > S.seq and computer.uptime() - S.syncAt > 0.4 then
      S.syncAt = computer.uptime()
      send(S.addr, "SYNC", S.token, S.gen, S.seq)
    elseif seq <= S.seq and last then send(S.addr, "ACK", S.token, S.gen, S.seq) end      -- had it: the answer got lost
    return
  end
  S.seq = seq
  paint(data)
  if last then S.pingAt = computer.uptime(); send(S.addr, "ACK", S.token, S.gen, S.seq) end
end

local function onMessage(from, kind, a, b, c, d, e)
  if kind == "HERE" and not S then
    for _, f in ipairs(found) do if f[1] == from then f[2], f[3], f[4] = tostring(a), tostring(b), computer.uptime(); return end end
    found[#found + 1] = { from, tostring(a), tostring(b), computer.uptime() }
    if not pick then pick = from end
    draw()
  elseif kind == "NO" and from == pick then
    if S and S.lost then showConnect(tostring(a), true)
    elseif waiting then waiting = nil; pin = ""; msg, msgBad = tostring(a), true; draw() end
  elseif kind == "OK" and from == pick and (waiting or (S and S.lost)) then
    if b ~= W or c ~= H then return end
    waiting, msg = nil, nil
    regions = {}
    S = { addr = from, token = a, gen = 0, seq = 0, n = 0, out = {}, heard = computer.uptime(), pingAt = computer.uptime(), syncAt = -9 }
  elseif S and from == S.addr and a == S.token then
    S.heard = computer.uptime()
    if kind == "D" or kind == "L" then onPicture(kind == "L", b, c, d, e)
    elseif kind == "EA" then gotInput(b)
    elseif kind == "BYE" then showConnect(b ~= "" and tostring(b) or "Disconnected.") end
  end
end

local function lost()
  -- clicks that weren't confirmed are dropped, never done later by surprise
  S.lost, S.retry, S.out, S.drag = true, 0, {}, nil
  cf, cb = nil, nil
  regions = {}
  fill(51, 20, 60, 9, 0xE1E1E1)
  center(22, "Connection lost - trying again...", 0x000000, 0xE1E1E1)
  center(23, "Your last click may not have arrived.", 0x696969, 0xE1E1E1)
  button(73, 25, 16, "Stop", function() showConnect("Stopped.") end)
end

local function tick()
  local up = computer.uptime()
  if S and not S.lost then
    if S.drag and up - (S.dragAt or 0) > 0.1 then flushDrag() end
    if S.out[1] and S.out[1].at and up - S.out[1].at > 0.8 then      -- not confirmed: send again
      for i = 1, min(8, #S.out) do transmit(S.out[i]) end
    end
    if up - S.pingAt >= 2 then S.pingAt = up; send(S.addr, "PING", S.token, S.gen, S.seq) end
    if up - S.heard > 8 then lost() end
  elseif S then
    if up - S.retry >= 3 then S.retry = up; send(S.addr, "LOGIN", pin) end
  else
    if waiting and up - waiting > 4 then
      waiting = nil
      msg, msgBad = "No answer. Is Lymanos running there, with Remote access on?", true
      draw()
    end
    if up - lastFind >= 3 then
      lastFind = up
      for i = #found, 1, -1 do
        if up - found[i][4] > 10 then if pick == found[i][1] then pick = nil end; table.remove(found, i); draw() end
      end
      pcall(wlan.broadcast, PORT, TAG, "FIND")
    end
  end
end

local function click(x, y)
  for i = #regions, 1, -1 do
    local r = regions[i]
    if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then
      r[5]()
      if running and not S then draw() end
      return
    end
  end
end

-- long pasted text goes in pieces, never cut inside a character
local function paste(s)
  while #s > 0 do
    local n = min(#s, 5000)
    while n < #s and n > 1 and (s:byte(n + 1) >= 128 and s:byte(n + 1) < 192 or s:sub(n, n) == "\r") do n = n - 1 end
    input({ "clipboard", s:sub(1, n) })
    s = s:sub(n + 1)
  end
end

local function main()
  gpu.setResolution(W, H)
  showConnect()
  while running do
    tick()
    local ev = table.pack(event.pull(S and (S.drag and 0.05 or 0.25) or 0.5))
    local name = ev[1]
    if name == "modem_message" then
      if ev[4] == PORT and ev[6] == TAG then onMessage(ev[3], ev[7], ev[8], ev[9], ev[10], ev[11], ev[12]) end
    elseif S and not S.lost then
      if name == "drag" then
        S.drag = { "drag", floor(ev[3]), floor(ev[4]), ev[5] }              -- only the newest position matters
        if computer.uptime() - (S.dragAt or 0) > 0.1 then flushDrag() end
      elseif name == "touch" or name == "drop" or name == "scroll" then
        flushDrag()
        input({ name, floor(ev[3]), floor(ev[4]), ev[5] })
      elseif name == "key_down" then flushDrag(); input({ name, ev[3], ev[4] })
      elseif name == "clipboard" and type(ev[3]) == "string" then flushDrag(); paste(ev[3]) end
    elseif name == "touch" then click(ev[3], ev[4])
    elseif name == "interrupted" then running = false
    elseif name == "key_down" and not S then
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
if S then send(S.addr, "BYE", S.token) end
pcall(wlan.close, PORT)
gpu.setResolution(oldW, oldH)
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
