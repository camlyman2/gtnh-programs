--[[
  lymnotepad.lua  -  Notepad for Lymanos

  Put this file on the Lymanos computer as /home/lymnotepad.lua (or change
  NOTEPAD_FILE in lymanos.lua's CONFIG). Lymanos loads it when you open
  Notepad and lets it go again when you close Notepad, so it uses no memory
  while closed. Don't run it by itself.

  New documents go in a "Documents" folder on the drive you pick:
    main drive   /home/Documents/
    other drives /mnt/xxx/Documents/   (a RAID counts as one drive)
  File > Open / Save As can use any folder on any drive.
  Recent list + options: /home/lymnotepad.dat (NOTEPAD_DATA)
]]
return function(A)
local K, text, fill, textW, bevel, button = A.K, A.text, A.fill, A.textW, A.bevel, A.button
local unicode, filesystem, computer, component, ser = A.unicode, A.filesystem, A.computer, A.component, A.serialization
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local kb = require("keyboard")
local WX, WY, WW, WH = A.WX, A.WY, A.WW, A.WH
local C = A.config or {}
local TABW = C.tab or 4
local UTF8 = "[\0-\127\194-\244][\128-\191]*"
local HUGE = math.huge
local FIELD_BG = 0xFFFFC0

------------------------------------------------------------------ options
local opts = { wrap = false, status = true, recent = {}, drive = nil }
do
  local f = io.open(C.optsFile or "/home/lymnotepad.dat", "r")
  if f then
    local s = f:read("*a"); f:close()
    local ok, t = pcall(ser.unserialize, s or "")
    if ok and type(t) == "table" then for k, v in pairs(t) do opts[k] = v end end
  end
  if type(opts.recent) ~= "table" then opts.recent = {} end
end
local function saveOpts()
  local f = io.open(C.optsFile or "/home/lymnotepad.dat", "w")
  if f then f:write(ser.serialize(opts)); f:close() end
end

------------------------------------------------------------------ text helpers
-- plain ASCII lines (most of them) use the fast string functions
local function ascii(s) return not s:find("[\128-\255]") end
local function ulen(s) if ascii(s) then return #s end return unicode.len(s) end
local function usub(s, i, j) if ascii(s) then return s:sub(i, j) end return unicode.sub(s, i, j) end
local function chars(s) local t = {}; for c in s:gmatch(UTF8) do t[#t + 1] = c end; return t end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- tabs become spaces, a Windows line end goes, other control characters become spaces
local function clean(s)
  s = s:gsub("\r$", "")
  if s:find("\t", 1, true) then
    local out, col = {}, 0
    for c in s:gmatch(UTF8) do
      if c == "\t" then
        local n = TABW - col % TABW
        out[#out + 1] = string.rep(" ", n); col = col + n
      else out[#out + 1] = c; col = col + 1 end
    end
    s = table.concat(out)
  end
  return (s:gsub("[\0-\31\127]", " "))
end

local function split(str)
  local t, s = {}, 1
  while true do
    local e = str:find("\n", s, true)
    if not e then t[#t + 1] = str:sub(s); return t end
    t[#t + 1] = str:sub(s, e - 1); s = e + 1
  end
end

local function normalize(s)
  local parts = split((s:gsub("\r\n", "\n"):gsub("\r", "\n")))
  for i, p in ipairs(parts) do parts[i] = clean(p) end
  return table.concat(parts, "\n")
end

local function fsize(n)
  n = n or 0
  if n >= 1048576 then return string.format("%.1f MB", n / 1048576) end
  if n >= 1024 then return string.format("%.1f KB", n / 1024) end
  return string.format("%d B", floor(n))
end

local function fdate(t)
  if not t or t < 1e9 then return "--" end
  local e = A.toEastern(t)
  local h, ap = A.h12(e)
  return string.format("%d/%d/%04d %d:%02d %s", e.month, e.day, e.year, h, e.min, ap)
end

local function baseName(p) return p:match("([^/]+)/?$") or p end
local function dirOf(p) return p:match("^(.*/)") or "/" end

-- long jobs (opening / saving a big file): let the computer breathe now and
-- then so OpenComputers doesn't stop the program for running too long.
-- The signal taken out is put straight back.
local lastBreath = 0
local function breathe()
  local t = os.clock()
  if t - lastBreath < 1 then return end
  lastBreath = t
  local ev = table.pack(computer.pullSignal(0))
  if ev.n > 0 and ev[1] ~= nil then computer.pushSignal(table.unpack(ev, 1, ev.n)) end
end

------------------------------------------------------------------ drives
local drives = {}
local function scanDrives()
  local info = {}
  pcall(function() info = computer.getDeviceInfo() or {} end)
  local byAddr, list = {}, {}
  for proxy, path in filesystem.mounts() do
    local a = proxy.address
    local ok, t = pcall(component.type, a)
    if ok and t == "filesystem" then
      local d = byAddr[a]
      if not d then d = { address = a, proxy = proxy, paths = {} }; byAddr[a] = d; list[#list + 1] = d end
      d.paths[#d.paths + 1] = path
    end
  end
  drives = {}
  for _, d in ipairs(list) do
    local ro, label = false, nil
    pcall(function() ro = d.proxy.isReadOnly() end)
    pcall(function() label = d.proxy.getLabel() end)
    local tmp, root, mnt = label == "tmpfs", nil, nil
    for _, p in ipairs(d.paths) do
      local q = p:gsub("/$", "")
      if q == "/tmp" then tmp = true end
      if q == "" then root = "/" end
      if q:find("^/mnt/") then mnt = q .. "/" end
    end
    if not ro and not tmp then
      d.root = root or mnt or (d.paths[1]:gsub("/$", "") .. "/")
      d.main = d.root == "/"
      d.docs = d.main and "/home/Documents/" or (d.root .. "Documents/")
      local inf = info[d.address] or {}
      local desc = (tostring(inf.description or "") .. " " .. tostring(inf.product or "") .. " " .. tostring(inf.class or "")):lower()
      d.raid = desc:find("raid") ~= nil
      d.label = label
      d.name = (label and label ~= "") and label or (d.main and "Main drive" or ("Drive " .. d.address:sub(1, 3)))
      d.kind = d.raid and "RAID" or (d.main and "main drive" or "hard drive")
      local okT, total = pcall(d.proxy.spaceTotal)
      local okU, used = pcall(d.proxy.spaceUsed)
      d.total = okT and total or 0
      d.used = okU and used or 0
      d.free = max(0, d.total - d.used)
      drives[#drives + 1] = d
    end
  end
  table.sort(drives, function(a, b)
    if a.main ~= b.main then return a.main end
    return a.root < b.root
  end)
end

local function driveOf(path)
  local best
  for _, d in ipairs(drives) do
    if path:sub(1, #d.root) == d.root and (not best or #d.root > #best.root) then best = d end
  end
  return best
end

local function addRecent(path)
  for i = #opts.recent, 1, -1 do if opts.recent[i] == path then table.remove(opts.recent, i) end end
  table.insert(opts.recent, 1, path)
  while #opts.recent > 15 do table.remove(opts.recent) end
  saveOpts()
end
local function removeRecent(path)
  for i = #opts.recent, 1, -1 do if opts.recent[i] == path then table.remove(opts.recent, i) end end
  saveOpts()
end

------------------------------------------------------------------ document
local D = nil                    -- open document { path, name, dirty }
local L = { "" }                 -- its lines
local cl, cc = 1, 0              -- cursor: line, column (0 = before the first character)
local al, ac = nil, nil          -- selection anchor (nil = nothing selected)
local tl, ts, lx = 1, 1, 0       -- top line + wrap row shown first, columns scrolled left
local wantX = nil                -- column kept while moving up / down
local undo, redo, undoBytes = {}, {}, 0
local UNDO_MAX = (C.undoKB or 48) * 1024
local clip = ""
local segCache = {}
local needTitle = false
local view = "home"              -- "home" (document list) | "edit"
local msg = nil                  -- status bar message
local modal = nil                -- open Notepad dialog
local reg, mreg, listReg = {}, {}, {}
local dragging = false
local lastClick = { t = 0, l = 0, c = 0 }

local function edited()
  segCache = {}
  if D and not D.dirty then D.dirty = true; needTitle = true end
end

local function insertText(l, c, str)
  local s = L[l]
  local before, after = usub(s, 1, c), usub(s, c + 1)
  local parts = split(str)
  if #parts == 1 then L[l] = before .. str .. after; return l, c + ulen(str) end
  local k, n = #parts - 1, #L
  for i = n, l + 1, -1 do L[i + k] = L[i] end
  L[l] = before .. parts[1]
  for j = 2, #parts do L[l + j - 1] = parts[j] end
  local last = l + k
  local lc = ulen(L[last])
  L[last] = L[last] .. after
  return last, lc
end

local function getText(l1, c1, l2, c2)
  if l1 == l2 then return usub(L[l1], c1 + 1, c2) end
  local t = { usub(L[l1], c1 + 1) }
  for i = l1 + 1, l2 - 1 do t[#t + 1] = L[i] end
  t[#t + 1] = usub(L[l2], 1, c2)
  return table.concat(t, "\n")
end

local function deleteRange(l1, c1, l2, c2)
  local removed = getText(l1, c1, l2, c2)
  if l1 == l2 then
    local s = L[l1]
    L[l1] = usub(s, 1, c1) .. usub(s, c2 + 1)
  else
    L[l1] = usub(L[l1], 1, c1) .. usub(L[l2], c2 + 1)
    local k, n = l2 - l1, #L
    for i = l1 + 1, n - k do L[i] = L[i + k] end
    for i = n - k + 1, n do L[i] = nil end
  end
  return removed
end

local function endPos(l, c, str)
  local parts = split(str)
  if #parts == 1 then return l, c + ulen(str) end
  return l + #parts - 1, ulen(parts[#parts])
end

-- undo: { op = "ins"|"del", l, c, (l2, c2), text, join = undo together with the one before }
local function trimUndo()
  while #undo > 0 and (#undo > 400 or undoBytes > UNDO_MAX) do
    repeat
      local o = table.remove(undo, 1)
      undoBytes = undoBytes - #o.text
    until not (undo[1] and undo[1].join)       -- a group always goes as a whole
  end
end
local function record(r, noTrim)
  undo[#undo + 1] = r
  undoBytes = undoBytes + #r.text
  redo = {}
  if not noTrim then trimUndo() end
end
local function seal() local u = undo[#undo]; if u then u.typing = nil end end

local function hasSel() return al ~= nil and (al ~= cl or ac ~= cc) end
local function selRange()
  if not hasSel() then return nil end
  if al < cl or (al == cl and ac < cc) then return al, ac, cl, cc end
  return cl, cc, al, ac
end
local function span()
  if al then return min(cl, al), max(cl, al) end
  return cl, cl
end

local function deleteSel()
  local l1, c1, l2, c2 = selRange()
  al = nil
  if not l1 then return false end
  local t = deleteRange(l1, c1, l2, c2)
  record({ op = "del", l = l1, c = c1, text = t })
  cl, cc = l1, c1
  edited()
  return true
end

local function insert(str, typing)
  if str == "" then return end
  if computer.freeMemory() < 40000 then
    msg = "Memory is almost full - save your work and close other apps"
    return
  end
  local joined = deleteSel()
  local l, c = cl, cc
  local l2, c2 = insertText(l, c, str)
  local u = undo[#undo]
  if typing and not joined and u and u.typing == true and u.op == "ins" and u.l2 == l and u.c2 == c
     and not (str == " " and u.text:sub(-1) ~= " ") and #u.text < 200 then
    u.text = u.text .. str; u.l2, u.c2 = l2, c2
    undoBytes = undoBytes + #str; redo = {}
  else
    record({ op = "ins", l = l, c = c, l2 = l2, c2 = c2, text = str, typing = typing or nil, join = joined or nil })
  end
  cl, cc = l2, c2
  edited()
end

local function backspace()
  if hasSel() then deleteSel(); return end
  al = nil
  if cc == 0 and cl == 1 then return end
  local l1, c1
  if cc > 0 then l1, c1 = cl, cc - 1 else l1, c1 = cl - 1, ulen(L[cl - 1]) end
  local t = deleteRange(l1, c1, cl, cc)
  local u = undo[#undo]
  if u and u.typing == "bs" and u.l == cl and u.c == cc and t ~= "\n" and #u.text < 200 then
    u.text = t .. u.text; u.l, u.c = l1, c1
    undoBytes = undoBytes + #t; redo = {}
  else record({ op = "del", l = l1, c = c1, text = t, typing = "bs" }) end
  cl, cc = l1, c1
  edited()
end

local function delete()
  if hasSel() then deleteSel(); return end
  al = nil
  local l2, c2
  if cc < ulen(L[cl]) then l2, c2 = cl, cc + 1 elseif cl < #L then l2, c2 = cl + 1, 0 else return end
  local t = deleteRange(cl, cc, l2, c2)
  local u = undo[#undo]
  if u and u.typing == "del" and u.l == cl and u.c == cc and t ~= "\n" and #u.text < 200 then
    u.text = u.text .. t
    undoBytes = undoBytes + #t; redo = {}
  else record({ op = "del", l = cl, c = cc, text = t, typing = "del" }) end
  edited()
end

local function undoOne()
  local r = table.remove(undo)
  if not r then return false end
  undoBytes = undoBytes - #r.text
  if r.op == "ins" then deleteRange(r.l, r.c, r.l2, r.c2); cl, cc = r.l, r.c
  else cl, cc = insertText(r.l, r.c, r.text) end
  redo[#redo + 1] = r
  return r.join
end
local function doUndo()
  al = nil; seal()
  if #undo == 0 then msg = "Nothing to undo"; return end
  while undoOne() do end
  edited()
end
local function redoOne()
  local r = table.remove(redo)
  if not r then return end
  if r.op == "ins" then insertText(r.l, r.c, r.text); cl, cc = r.l2, r.c2
  else
    local l2, c2 = endPos(r.l, r.c, r.text)
    deleteRange(r.l, r.c, l2, c2); cl, cc = r.l, r.c
  end
  undo[#undo + 1] = r
  undoBytes = undoBytes + #r.text
end
local function doRedo()
  al = nil; seal()
  if #redo == 0 then msg = "Nothing to redo"; return end
  redoOne()
  while redo[#redo] and redo[#redo].join do redoOne() end
  edited()
end

------------------------------------------------------------------ layout
local TX, TY = WX + 2, WY + 3              -- first text cell
local TW = WW - 4                          -- text columns
local WRAPW = TW - 1                       -- wrapped rows leave room for the cursor
local SBX = WX + WW - 2                    -- vertical scrollbar
local function lastRow()
  local b = WY + WH - 2
  if opts.status then b = b - 1 end
  if not opts.wrap then b = b - 1 end      -- horizontal scrollbar
  return b
end
local function rows() return lastRow() - TY + 1 end

-- Word Wrap: the column where each screen row of a line starts
local ONE = { 0 }
local function segs(li)
  if not opts.wrap then return ONE end
  local c = segCache[li]
  if c then return c end
  local s = L[li]
  local n = ulen(s)
  if n <= WRAPW then segCache[li] = ONE; return ONE end
  local asc = ascii(s)
  local t = (not asc) and chars(s) or nil
  local function ch(i) if asc then return s:sub(i, i) end return t[i] end
  local out, a = { 0 }, 0
  while n - a > WRAPW do
    local p = nil
    for i = min(n, a + WRAPW + 1), a + 2, -1 do       -- break after the last space that fits
      if ch(i) == " " then p = i; break end
    end
    a = p or (a + WRAPW)
    out[#out + 1] = a
  end
  segCache[li] = out
  return out
end
local function segOf(li, c)
  local S = segs(li)
  local k = 1
  while S[k + 1] and S[k + 1] <= c do k = k + 1 end
  return k, S
end
local function nextRow(li, k)
  if k < #segs(li) then return li, k + 1 end
  if li < #L then return li + 1, 1 end
end
local function prevRow(li, k)
  if k > 1 then return li, k - 1 end
  if li > 1 then return li - 1, #segs(li - 1) end
end
local function before(l1, k1, l2, k2) return l1 < l2 or (l1 == l2 and k1 < k2) end
-- screen rows from one row to another, or nil if more than `limit`
local function rowsBetween(l1, k1, l2, k2, limit)
  local n, li, k = 0, l1, k1
  while not (li == l2 and k == k2) do
    n = n + 1
    if n > limit then return nil end
    li, k = nextRow(li, k)
    if not li then return nil end
  end
  return n
end

local function fixTop()
  if tl > #L then tl, ts = #L, 1 end
  if tl < 1 then tl, ts = 1, 1 end
  if ts > #segs(tl) then ts = #segs(tl) end
  if not opts.wrap then ts = 1 end
end

-- scroll so the cursor shows; true if the view moved
local function ensureVisible()
  fixTop()
  local moved = false
  local k = segOf(cl, cc)
  local th = rows()
  if before(cl, k, tl, ts) then tl, ts = cl, k; moved = true
  elseif not rowsBetween(tl, ts, cl, k, th - 1) then
    local li, kk = cl, k
    for _ = 1, th - 1 do
      local a, b = prevRow(li, kk)
      if not a then break end
      li, kk = a, b
    end
    tl, ts = li, kk; moved = true
  end
  if opts.wrap then
    if lx ~= 0 then lx = 0; moved = true end
  elseif cc < lx then lx = max(0, cc - 10); moved = true
  elseif cc - lx > TW - 1 then lx = cc - TW + 11; moved = true end
  return moved
end

local function scrollRows(n)
  fixTop()
  local th = rows()
  for _ = 1, abs(n) do
    if n > 0 then
      if rowsBetween(tl, ts, #L, #segs(#L), th - 1) then break end   -- the end already shows
      local a, b = nextRow(tl, ts)
      if not a then break end
      tl, ts = a, b
    else
      local a, b = prevRow(tl, ts)
      if not a then break end
      tl, ts = a, b
    end
  end
end

------------------------------------------------------------------ drawing: editor
local function region(x, y, w, h, fn) reg[#reg + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
local function mregion(x, y, w, h, fn) mreg[#mreg + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
local function hitList(list, x, y)
  for i = #list, 1, -1 do
    local r = list[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.fn(x, y); return true end
  end
  return false
end

local function title()
  local t = "Notepad"
  if view == "edit" and D then t = (D.dirty and "*" or "") .. D.name .. " - Notepad" end
  A.titleBar(WX + 1, WY + 1, WW - 2, "≡ " .. t, true)
  local bx = WX + WW - 12
  text(bx, WY + 1, " _ ", K.black, K.face)
  text(bx + 3, WY + 1, " □ ", K.black, K.face)
  text(bx + 7, WY + 1, " X ", K.black, K.face)
end

local function drawRow(y, li, k)
  if not li then fill(WX + 1, y, WW - 3, 1, K.white); return end
  local s = L[li]
  local S = segs(li)
  local a = opts.wrap and S[k] or lx
  local b = opts.wrap and (S[k + 1] or HUGE) or (lx + TW)
  local seg = usub(s, a + 1, min(b, a + TW))
  local n = ulen(seg)
  text(WX + 1, y, " ", K.black, K.white)
  textW(TX, y, TW, seg, K.black, K.white)
  local l1, c1, l2, c2 = selRange()
  if l1 and li >= l1 and li <= l2 then
    local f = (li == l1) and c1 or 0
    local t = (li == l2) and c2 or HUGE
    local fa, fb = max(f, a), min(t, a + n)
    if fb > fa then text(TX + fa - a, y, usub(seg, fa - a + 1, fb - a), K.white, K.navy) end
    if li < l2 then                                    -- the line break is selected too
      local e = ulen(s)
      if e >= a and e - a < TW and (not opts.wrap or k == #S) then text(TX + e - a, y, " ", K.white, K.navy) end
    end
  end
  if li == cl and not modal then
    local ck = segOf(cl, cc)
    if (opts.wrap and ck == k) or (not opts.wrap and cc >= lx and cc - lx < TW) then
      local chr = usub(s, cc + 1, cc + 1)
      text(TX + cc - a, y, chr == "" and " " or chr, K.white, K.black)
    end
  end
end

local function drawText()
  fixTop()
  local li, k = tl, ts
  for y = TY, lastRow() do
    drawRow(y, li, k)
    if li then li, k = nextRow(li, k) end
  end
end

local function drawLines(a, b)
  fixTop()
  local li, k = tl, ts
  for y = TY, lastRow() do
    if not li or li > b then return end
    if li >= a then drawRow(y, li, k) end
    li, k = nextRow(li, k)
  end
end

local function vbar()
  local y1, y2 = TY, lastRow()
  text(SBX, y1, "▲", K.black, K.face)
  text(SBX, y2, "▼", K.black, K.face)
  local h = y2 - y1 - 1
  if h < 1 then return end
  fill(SBX, y1 + 1, 1, h, K.track)
  local n, th = #L, rows()
  local size = max(1, min(h, floor(h * th / max(n, th) + 0.5)))
  local pos = n > 1 and floor((tl - 1) / (n - 1) * (h - size) + 0.5) or 0
  fill(SBX, y1 + 1 + pos, 1, size, K.sh)
end

local function hbar()
  if opts.wrap then return end
  local y = lastRow() + 1
  local x1, x2 = WX + 1, SBX - 1
  text(x1, y, "◄", K.black, K.face)
  text(x2, y, "►", K.black, K.face)
  local w = x2 - x1 - 1
  fill(x1 + 1, y, w, 1, K.track)
  local longest = 0
  for i = 1, #L do if #L[i] > longest then longest = #L[i] end end
  longest = max(longest, cc) + 1
  local size = max(2, min(w, floor(w * TW / max(longest, TW) + 0.5)))
  local room = max(1, longest - TW)
  local pos = floor(min(1, lx / room) * (w - size) + 0.5)
  fill(x1 + 1 + pos, y, size, 1, K.sh)
  text(SBX, y, " ", K.black, K.face)
end

local function drawStatus()
  if view ~= "edit" or not opts.status then return end
  local y = WY + WH - 2
  fill(WX + 1, y, WW - 2, 1, K.face)
  local d = D and driveOf(D.path)
  local left = msg or (D and (D.path .. (d and ("   (" .. d.name .. (d.raid and ", RAID" or "") .. ")") or ""))) or ""
  textW(WX + 2, y, WW - 72, left, msg and K.navy or K.black, K.face)
  local x = WX + WW - 69
  local parts = { { string.format("Ln %d, Col %d", cl, cc + 1), 20 }, { #L .. (#L == 1 and " line" or " lines"), 15 },
                  { opts.wrap and "Word Wrap" or "No Wrap", 12 }, { "UTF-8", 10 } }
  for _, p in ipairs(parts) do
    text(x, y, "│", K.sh, K.face)
    textW(x + 2, y, p[2] - 2, p[1], K.black, K.face)
    x = x + p[2]
  end
end

------------------------------------------------------------------ forward
local draw, openModal, closeModal, redrawModal, newModal, openBrowse, saveAs, renameModal
local findModal, gotoModal, loadDoc, saveDoc, goHome, requestClose, confirmDiscard

------------------------------------------------------------------ home screen
local home = { place = nil, items = {}, sel = nil, scroll = 0 }
local HX = WX + 36                         -- list box
local LROW0, LROWS = WY + 7, 30
local NAME_X, LOC_X, MOD_X, SIZE_X = HX + 2, HX + 43, HX + 76, HX + 95

local function listDir(dir, out)
  local ok, it = pcall(filesystem.list, dir)
  if not ok or not it then return end
  for name in it do
    if name:sub(-1) ~= "/" and not name:find("%.tmp$") then
      local p = dir .. name
      out[#out + 1] = { name = name, path = p, size = filesystem.size(p) or 0, mod = (filesystem.lastModified(p) or 0) / 1000 }
    end
  end
end

local function loadItems()
  local out = {}
  local p = home.place
  if p == "recent" then
    for _, path in ipairs(opts.recent) do
      if filesystem.exists(path) and not filesystem.isDirectory(path) then
        out[#out + 1] = { name = baseName(path), path = path, size = filesystem.size(path) or 0,
                          mod = (filesystem.lastModified(path) or 0) / 1000 }
      end
    end
  else
    for _, d in ipairs(drives) do
      if p == "all" or p == d.address then listDir(d.docs, out) end
    end
    table.sort(out, function(a, b) return a.mod > b.mod end)
  end
  for _, it in ipairs(out) do
    local d = driveOf(it.path)
    it.loc = (d and d.name or "?") .. "  " .. dirOf(it.path)
  end
  home.items, home.sel, home.scroll = out, nil, 0
end

local function placeTitle()
  if home.place == "recent" then return "Recent documents" end
  if home.place == "all" then return "All documents" end
  for _, d in ipairs(drives) do if d.address == home.place then return "Documents on " .. d.name end end
  return "Documents"
end

local function openItem(i)
  local it = home.items[i or home.sel or 0]
  if it and loadDoc(it.path) then draw() end
end

local function drawList()
  listReg = {}
  local x0, w = HX + 1, WW - 39
  fill(x0, WY + 6, w, 1, K.face)
  text(NAME_X, WY + 6, "Name", K.black, K.face)
  text(LOC_X, WY + 6, "Location", K.black, K.face)
  text(MOD_X, WY + 6, "Modified", K.black, K.face)
  textW(SIZE_X, WY + 6, 9, "Size", K.black, K.face, "right")
  for i = 1, LROWS do
    local y = LROW0 + i - 1
    local idx = home.scroll + i
    local it = home.items[idx]
    if it then
      local on = home.sel == idx
      local f, b = on and K.white or K.black, on and K.navy or K.white
      fill(x0, y, w, 1, b)
      textW(NAME_X, y, 40, it.name, f, b)
      textW(LOC_X, y, 32, it.loc, on and f or K.sh, b)
      textW(MOD_X, y, 18, fdate(it.mod), f, b)
      textW(SIZE_X, y, 9, fsize(it.size), f, b, "right")
      listReg[#listReg + 1] = { x = x0, y = y, w = w, h = 1, fn = function()
        local t = computer.uptime()
        if home.sel == idx and t - lastClick.t < 0.6 then lastClick.t = 0; openItem(idx); return end
        lastClick.t = t
        home.sel = idx
        drawList()
      end }
    else
      fill(x0, y, w, 1, K.white)
    end
  end
  if #home.items == 0 then
    local m1 = home.place == "recent" and "No recent documents yet." or "No documents here yet."
    textW(x0, LROW0 + 4, w, m1, K.sh, K.white, "center")
    textW(x0, LROW0 + 6, w, 'Click "New text document" to make one.', K.sh, K.white, "center")
  end
  local count = #home.items
  local right = count == 0 and "" or (count <= LROWS and (count .. (count == 1 and " document" or " documents"))
    or string.format("%d-%d of %d  (scroll)", home.scroll + 1, min(count, home.scroll + LROWS), count))
  textW(SBX - 30, WY + 4, 30, right, K.sh, K.face, "right")
end

local function drawPlaces()
  A.groupBox(WX + 2, WY + 12, 32, WH - 14, "Places")
  local function placeRow(y, key, label)
    local on = home.place == key
    textW(WX + 3, y, 30, " " .. label, on and K.white or K.black, on and K.navy or K.face)
    region(WX + 3, y, 30, 1, function() home.place = key; loadItems(); draw() end)
  end
  placeRow(WY + 14, "recent", "◆ Recent")
  placeRow(WY + 15, "all", "≡ All documents")
  text(WX + 4, WY + 17, "Drives", K.sh, K.face)
  local y = WY + 18
  for _, d in ipairs(drives) do
    if y + 1 > WY + WH - 4 then break end
    local on = home.place == d.address
    local f, b = on and K.white or K.black, on and K.navy or K.face
    textW(WX + 3, y, 30, " ■ " .. d.name .. (d.raid and "  [RAID]" or ""), f, b)
    fill(WX + 3, y + 1, 30, 1, b)
    local bw = 12
    local used = d.total > 0 and min(1, d.used / d.total) or 0
    fill(WX + 5, y + 1, bw, 1, K.white)
    local nfill = floor(used * bw + 0.5)
    if nfill > 0 then fill(WX + 5, y + 1, nfill, 1, used > 0.9 and K.red or K.navy) end
    textW(WX + 18, y + 1, 15, fsize(d.free) .. " free", on and K.white or K.sh, b)
    local addr = d.address
    region(WX + 3, y, 30, 2, function() home.place = addr; loadItems(); draw() end)
    y = y + 3
  end
end

local function homeDelete()
  local it = home.items[home.sel or 0]
  if not it then return end
  A.dialog("Delete Document", { 'Delete "' .. it.name .. '"?', "This can't be undone." }, {
    { "Yes", function()
        filesystem.remove(it.path); removeRecent(it.path)
        scanDrives(); loadItems()
      end },
    { "No" } })
end

local function homeMenus()
  fill(WX + 1, WY + 2, WW - 2, 1, K.face)
  text(WX + 2, WY + 2, " File ", K.black, K.face)
  text(WX + 8, WY + 2, " Help ", K.black, K.face)
  region(WX + 2, WY + 2, 6, 1, function()
    A.popupMenu(WX + 2, WY + 3, {
      { "New Text Document...", function() newModal() end },
      { "Open...", function() openBrowse() end },
      { "Refresh", function() scanDrives(); loadItems() end },
      { "-" },
      { "Exit Notepad", function() requestClose() end },
    })
  end)
end

local function drawHome()
  homeMenus()
  fill(WX + 1, WY + 3, WW - 2, WH - 5, K.face)
  button(reg, WX + 2, WY + 4, 32, "+  New text document", function() newModal() end)
  button(reg, WX + 2, WY + 8, 32, "Open other file...", function() openBrowse() end)
  drawPlaces()
  text(HX, WY + 4, placeTitle(), K.navy, K.face)
  bevel(HX, WY + 5, WW - 37, 33, "sunken", K.face, K.white)
  drawList()
  local by = WY + 38
  button(reg, HX, by, 12, "Open", function() openItem() end)
  button(reg, HX + 13, by, 13, "Rename...", function() renameModal() end)
  button(reg, HX + 27, by, 12, "Delete", function() homeDelete() end)
  if home.place == "recent" then
    button(reg, HX + 40, by, 22, "Remove from Recent", function()
      local it = home.items[home.sel or 0]
      if it then removeRecent(it.path); loadItems(); draw() end
    end)
  end
  button(reg, SBX - 12, by, 13, "Refresh", function() scanDrives(); loadItems(); draw() end)
  local y = WY + WH - 2
  fill(WX + 1, y, WW - 2, 1, K.face)
  textW(WX + 2, y, WW - 4, "New documents go in a Documents folder on the drive you pick.  Double-click a document to open it.", K.black, K.face)
end

------------------------------------------------------------------ dialogs (inside the Notepad window)
local function mframe(m)
  bevel(m.x, m.y, m.w, m.h, "raised", K.face, K.face)
  A.titleBar(m.x + 1, m.y + 1, m.w - 2, m.title, true)
  text(m.x + m.w - 4, m.y + 1, " X ", K.black, K.face)
  mregion(m.x + m.w - 4, m.y + 1, 3, 1, function() closeModal() end)
end

local function mbutton(m, x, y, w, label, fn)
  button(mreg, x, y, w, label, function()
    fn(m)
    if modal == m then redrawModal() end
  end)
end

local function mfield(m, f, x, y, w)
  local on = m.focus == f
  local v = f.value
  if on and f.fresh then textW(x, y, w, " " .. v, K.white, K.navy)
  elseif on then
    local s = v .. "_"
    if ulen(s) > w - 1 then s = usub(s, ulen(s) - w + 2) end
    textW(x, y, w, " " .. s, K.black, FIELD_BG)
  else textW(x, y, w, " " .. v, K.black, K.white) end
  mregion(x, y, w, 1, function() m.focus = f; redrawModal() end)
end

local function fieldKey(f, ch, code)
  if code == 14 then
    if f.fresh then f.value = "" else f.value = usub(f.value, 1, max(0, ulen(f.value) - 1)) end
    f.fresh = false
    return true
  end
  if ch and ch >= 32 and ch ~= 127 then
    local c = unicode.char(ch)
    if f.fresh then f.value = "" end
    f.fresh = false
    if ulen(f.value) < (f.max or 100) and (not f.filter or c:find(f.filter)) then f.value = f.value .. c end
    return true
  end
  return false
end

local function check(m, x, y, label, on, fn)
  text(x, y, (on and "[x] " or "[ ] ") .. label, K.black, K.face)
  mregion(x, y, ulen(label) + 4, 1, function() fn(); redrawModal() end)
end

local function center(m)
  m.x = WX + floor((WW - m.w) / 2)
  m.y = m.y or (WY + max(3, floor((WH - m.h) / 2)))
end

openModal = function(m)
  modal = m
  draw()
end
closeModal = function()
  modal, mreg = nil, {}
  draw()
end
redrawModal = function()
  if not modal then return end
  mreg = {}
  modal.draw(modal)
end

-- New Text Document: a name and the drive to keep it on
newModal = function()
  scanDrives()
  if #drives == 0 then
    A.dialog("Notepad", { "There is no drive Notepad can write to." }, { { "OK" } })
    return
  end
  local pick = 1
  for i, d in ipairs(drives) do if d.address == opts.drive then pick = i end end
  local m = { title = "New Text Document", w = 100, pick = pick }
  m.name = { value = "New Text Document", fresh = true, max = 60, filter = '^[^/\\:*?"<>|]' }
  m.fields, m.focus = { m.name }, m.name
  m.h = 14 + #drives * 2
  center(m)
  m.draw = function(m)
    mframe(m)
    local x, y = m.x + 3, m.y + 3
    text(x, y, "Name:", K.black, K.face)
    mfield(m, m.name, x + 10, y, 60)
    text(x + 72, y, ".txt is added if", K.sh, K.face)
    text(x + 72, y + 1, "you give no ending", K.sh, K.face)
    text(x, y + 3, "Save on:", K.black, K.face)
    for i, d in ipairs(drives) do
      local ry = y + 4 + (i - 1) * 2
      local on = m.pick == i
      fill(x + 1, ry, m.w - 8, 2, on and 0xD8E4F8 or K.face)
      text(x + 2, ry, (on and "(•) " or "( ) ") .. d.name, on and K.navy or K.black, on and 0xD8E4F8 or K.face)
      text(x + 34, ry, d.kind .. "   " .. fsize(d.free) .. " free of " .. fsize(d.total), K.black, on and 0xD8E4F8 or K.face)
      text(x + 6, ry + 1, "saved in " .. d.docs, K.sh, on and 0xD8E4F8 or K.face)
      mregion(x + 1, ry, m.w - 8, 2, function() m.pick = i; m.err = nil; redrawModal() end)
    end
    local by = m.y + m.h - 4
    if m.err then textW(x, by - 1, m.w - 6, m.err, K.red, K.face) end
    mbutton(m, m.x + m.w - 32, by, 14, "Create", function() m.ok(m) end)
    mbutton(m, m.x + m.w - 17, by, 14, "Cancel", function() closeModal() end)
  end
  m.key = function(m, ch, code)
    if code == 200 then m.pick = max(1, m.pick - 1); return true end
    if code == 208 then m.pick = min(#drives, m.pick + 1); return true end
  end
  m.ok = function(m)
    local name = trim(m.name.value)
    if name == "" then m.err = "Type a name for the document."; return end
    if not name:find("%.%w+$") then name = name .. ".txt" end
    local d = drives[m.pick]
    if d.free < 1024 then m.err = d.name .. " is full - pick another drive."; return end
    if not filesystem.exists(d.docs) then filesystem.makeDirectory(d.docs) end
    local path = d.docs .. name
    if filesystem.exists(path) then m.err = '"' .. name .. '" already exists on ' .. d.name .. "."; return end
    local f = io.open(path, "w")
    if not f then m.err = "Couldn't make the file on " .. d.name .. "."; return end
    f:close()
    opts.drive = d.address
    saveOpts()
    modal, mreg = nil, {}
    if loadDoc(path) then
      msg = "New document on " .. d.name .. " - " .. path
      draw()
    end
  end
  openModal(m)
end

renameModal = function()
  local it = home.items[home.sel or 0]
  if not it then return end
  local m = { title = "Rename", w = 70, h = 10 }
  m.name = { value = it.name, fresh = true, max = 60, filter = '^[^/\\:*?"<>|]' }
  m.fields, m.focus = { m.name }, m.name
  center(m)
  m.draw = function(m)
    mframe(m)
    text(m.x + 3, m.y + 3, "New name:", K.black, K.face)
    mfield(m, m.name, m.x + 14, m.y + 3, m.w - 18)
    if m.err then textW(m.x + 3, m.y + 5, m.w - 6, m.err, K.red, K.face) end
    mbutton(m, m.x + m.w - 32, m.y + 6, 14, "Rename", function() m.ok(m) end)
    mbutton(m, m.x + m.w - 17, m.y + 6, 14, "Cancel", function() closeModal() end)
  end
  m.ok = function(m)
    local name = trim(m.name.value)
    if name == "" then m.err = "Type a name."; return end
    local np = dirOf(it.path) .. name
    if np == it.path then closeModal(); return end
    if filesystem.exists(np) then m.err = '"' .. name .. '" already exists there.'; return end
    if not filesystem.rename(it.path, np) then m.err = "Couldn't rename the file."; return end
    for i, p in ipairs(opts.recent) do if p == it.path then opts.recent[i] = np end end
    saveOpts()
    loadItems()
    closeModal()
  end
  openModal(m)
end

-- Open / Save As: drives on the left, folders and files on the right
local function isRoot(dir)
  if dir == "/" then return true end
  for _, d in ipairs(drives) do if d.root == dir then return true end end
  return false
end
local function browseLoad(m)
  m.ents, m.sel, m.scroll = {}, nil, 0
  local dirs, files = {}, {}
  local ok, it = pcall(filesystem.list, m.dir)
  if ok and it then
    for name in it do
      if name:sub(-1) == "/" then dirs[#dirs + 1] = name:sub(1, -2)
      elseif not name:find("%.tmp$") then files[#files + 1] = name end
    end
  end
  local function cmp(a, b) return a:lower() < b:lower() end
  table.sort(dirs, cmp); table.sort(files, cmp)
  if not isRoot(m.dir) then m.ents[1] = { name = "..", up = true, dir = true } end
  for _, n in ipairs(dirs) do m.ents[#m.ents + 1] = { name = n, dir = true } end
  for _, n in ipairs(files) do m.ents[#m.ents + 1] = { name = n, size = filesystem.size(m.dir .. n) or 0 } end
end

local function browse(mode, dir, name)
  scanDrives()
  local m = { title = mode == "open" and "Open" or "Save As", mode = mode, w = 116, h = 36, y = WY + 3 }
  center(m)
  m.dir = (dir and filesystem.isDirectory(dir)) and dir or "/home/"
  m.name = { value = name or "", fresh = name ~= nil and name ~= "", max = 80, filter = '^[^/\\:*?"<>|]' }
  m.fields, m.focus = { m.name }, m.name
  m.LR = m.h - 13
  browseLoad(m)
  local function activate(m, i)
    local e = m.ents[i]
    if not e then return end
    if e.up then m.dir = m.dir:gsub("[^/]+/$", ""); browseLoad(m)
    elseif e.dir then m.dir = m.dir .. e.name .. "/"; browseLoad(m)
    else m.name.value, m.name.fresh = e.name, false; m.ok(m) end
  end
  m.draw = function(m)
    mframe(m)
    local x0, y0 = m.x, m.y
    text(x0 + 3, y0 + 3, "Drives", K.sh, K.face)
    local cur = driveOf(m.dir)
    local y = y0 + 4
    for _, d in ipairs(drives) do
      if y + 1 > y0 + m.h - 3 then break end
      local on = cur == d
      local f, b = on and K.white or K.black, on and K.navy or K.face
      textW(x0 + 2, y, 30, " ■ " .. d.name, f, b)
      textW(x0 + 2, y + 1, 30, "   " .. (d.raid and "RAID, " or "") .. fsize(d.free) .. " free", on and K.white or K.sh, b)
      mregion(x0 + 2, y, 30, 2, function()
        m.dir = filesystem.isDirectory(d.docs) and d.docs or d.root
        browseLoad(m); m.err = nil; redrawModal()
      end)
      y = y + 3
    end
    local lx0, lw = x0 + 34, m.w - 36
    textW(lx0, y0 + 3, lw, "Look in: " .. m.dir, K.black, K.face)
    bevel(lx0, y0 + 4, lw, m.LR + 2, "sunken", K.face, K.white)
    for i = 1, m.LR do
      local idx = m.scroll + i
      local e = m.ents[idx]
      local ry = y0 + 4 + i
      if e then
        local on = m.sel == idx
        local f, b = on and K.white or (e.dir and K.navy or K.black), on and K.navy or K.white
        fill(lx0 + 1, ry, lw - 2, 1, b)
        textW(lx0 + 2, ry, lw - 16, (e.dir and "▸ " or "  ") .. e.name .. ((e.dir and not e.up) and "/" or ""), f, b)
        if e.size then textW(lx0 + lw - 13, ry, 11, fsize(e.size), on and K.white or K.sh, b, "right") end
        mregion(lx0 + 1, ry, lw - 2, 1, function()
          local t = computer.uptime()
          if m.sel == idx and t - lastClick.t < 0.6 then lastClick.t = 0; activate(m, idx)
          else
            lastClick.t = t
            m.sel = idx
            if not e.dir then m.name.value, m.name.fresh = e.name, false end
          end
          if modal == m then redrawModal() end
        end)
      end
    end
    if #m.ents == 0 then textW(lx0 + 1, y0 + 6, lw - 2, "(empty folder)", K.sh, K.white, "center") end
    local fy = y0 + m.h - 7
    text(lx0, fy, "File name:", K.black, K.face)
    mfield(m, m.name, lx0 + 11, fy, lw - 11)
    if m.err then textW(lx0, fy + 2, lw - 34, m.err, K.red, K.face) end
    mbutton(m, x0 + m.w - 32, y0 + m.h - 4, 14, m.mode == "open" and "Open" or "Save", function() m.ok(m) end)
    mbutton(m, x0 + m.w - 17, y0 + m.h - 4, 14, "Cancel", function() closeModal() end)
  end
  m.key = function(m, ch, code)
    if code == 200 or code == 208 then
      local n = #m.ents
      if n == 0 then return true end
      m.sel = (code == 200) and max(1, (m.sel or 2) - 1) or min(n, (m.sel or 0) + 1)
      if m.sel <= m.scroll then m.scroll = m.sel - 1 end
      if m.sel > m.scroll + m.LR then m.scroll = m.sel - m.LR end
      local e = m.ents[m.sel]
      if e and not e.dir then m.name.value, m.name.fresh = e.name, false end
      return true
    end
  end
  m.scrollBy = function(m, d)
    m.scroll = max(0, min(max(0, #m.ents - m.LR), m.scroll + d))
  end
  m.ok = function(m)
    local name = trim(m.name.value)
    if name == "" then
      local e = m.ents[m.sel or 0]
      if e and e.dir then activate(m, m.sel) end
      return
    end
    local path = m.dir .. name
    if filesystem.isDirectory(path) then m.dir = path .. "/"; m.name.value = ""; browseLoad(m); return end
    if m.mode == "open" then
      if not filesystem.exists(path) then m.err = "There's no file called " .. name .. " here."; return end
      if loadDoc(path) then modal, mreg = nil, {}; draw() end
      return
    end
    if not name:find("%.%w+$") then name = name .. ".txt"; path = m.dir .. name end
    local function go()
      if saveDoc(path) then
        D.path, D.name, D.dirty = path, name, false
        addRecent(path)
        msg = "Saved as " .. path
        modal, mreg = nil, {}
        draw()
      end
    end
    if filesystem.exists(path) and path ~= D.path then
      A.dialog("Save As", { name .. " already exists.", "Do you want to replace it?" }, { { "Yes", go }, { "No" } })
    else go() end
  end
  openModal(m)
end

openBrowse = function()
  local dir = D and dirOf(D.path)
  if not dir then
    for _, d in ipairs(drives) do
      if d.address == home.place and filesystem.isDirectory(d.docs) then dir = d.docs end
    end
  end
  dir = dir or (filesystem.isDirectory("/home/Documents/") and "/home/Documents/") or "/home/"
  browse("open", dir)
end
saveAs = function() if D then browse("save", dirOf(D.path), D.name) end end

-- Find / Replace
local F = { what = "", with = "", case = false, wrap = true, up = false }
local function lineFor(i) local s = L[i]; if F.case then return s end return s:lower() end
local function colOf(i, p) local s = L[i]; if ascii(s) then return p - 1 end return ulen(s:sub(1, p - 1)) end
local function scan(i, from, to, last, nd)
  local s, b, found = lineFor(i), 1, nil
  while true do
    local p = s:find(nd, b, true)
    if not p then break end
    local col = colOf(i, p)
    if col > to then break end
    if col >= from then found = col; if not last then break end end
    b = p + 1
  end
  return found
end
local function findNext(up)
  if F.what == "" then return false end
  local nd = F.case and F.what or F.what:lower()
  local wl = ulen(F.what)
  local n = #L
  local l1, c1, l2, c2 = selRange()
  local function got(i, col) al, ac, cl, cc = i, col, i, col + wl; wantX = nil; return true end
  if not up then
    local sl, sc = l2 or cl, c2 or cc
    local col = scan(sl, sc, HUGE, false, nd)
    if col then return got(sl, col) end
    for i = sl + 1, n do
      col = scan(i, 0, HUGE, false, nd); if col then return got(i, col) end
      if i % 400 == 0 then breathe() end
    end
    if F.wrap then
      for i = 1, sl - 1 do col = scan(i, 0, HUGE, false, nd); if col then return got(i, col) end end
      col = scan(sl, 0, sc - 1, false, nd); if col then return got(sl, col) end
    end
  else
    local sl, sc = l1 or cl, c1 or cc
    local col = scan(sl, 0, sc - 1, true, nd)
    if col then return got(sl, col) end
    for i = sl - 1, 1, -1 do
      col = scan(i, 0, HUGE, true, nd); if col then return got(i, col) end
      if i % 400 == 0 then breathe() end
    end
    if F.wrap then
      for i = n, sl + 1, -1 do col = scan(i, 0, HUGE, true, nd); if col then return got(i, col) end end
      col = scan(sl, sc, HUGE, true, nd); if col then return got(sl, col) end
    end
  end
  return false
end
local function selMatches()
  local a, b, c, d = selRange()
  if not a or a ~= c then return false end
  local s = getText(a, b, c, d)
  if F.case then return s == F.what end
  return s:lower() == F.what:lower()
end
local function replaceAll()
  if F.what == "" then return 0 end
  local nd = F.case and F.what or F.what:lower()
  local count, first = 0, true
  for i = 1, #L do
    local s = L[i]
    local ls = F.case and s or s:lower()
    if ls:find(nd, 1, true) then
      local out, b = {}, 1
      while true do
        local p, e = ls:find(nd, b, true)
        if not p then break end
        out[#out + 1] = s:sub(b, p - 1); out[#out + 1] = F.with
        b = e + 1; count = count + 1
      end
      out[#out + 1] = s:sub(b)
      local ns = table.concat(out)
      record({ op = "del", l = i, c = 0, text = s, join = (not first) or nil }, true)
      record({ op = "ins", l = i, c = 0, l2 = i, c2 = ulen(ns), text = ns, join = true }, true)
      L[i] = ns
      first = false
    end
    if i % 300 == 0 then breathe() end
  end
  trimUndo()
  if count > 0 then al = nil; cl, cc = min(cl, #L), 0; edited() end
  return count
end

local function showFound(ok)
  if ok then ensureVisible() end
  drawText(); vbar(); hbar(); drawStatus()
  if needTitle then needTitle = false; title() end
  return ok
end

findModal = function(replace)
  if view ~= "edit" then return end
  local a, b, c, d = selRange()
  if a and a == c and d - b <= 60 then F.what = getText(a, b, c, d) end
  local m = { title = replace and "Replace" or "Find", w = 74, h = replace and 18 or 13, y = WY + 4, replace = replace }
  m.x = WX + WW - m.w - 3
  m.what = { value = F.what, fresh = F.what ~= "", max = 60 }
  m.with = { value = F.with, max = 60 }
  m.fields = replace and { m.what, m.with } or { m.what }
  m.focus = m.what
  local function sync(m) F.what, F.with = m.what.value, m.with.value end
  local function findBtn(m)
    sync(m)
    if F.what == "" then m.err = "Type what to find."; return end
    if showFound(findNext(F.up)) then m.err = nil else m.err = 'Can\'t find "' .. F.what .. '"' end
  end
  m.draw = function(m)
    mframe(m)
    local x, y = m.x + 3, m.y + 3
    text(x, y, "Find what:", K.black, K.face)
    mfield(m, m.what, x + 14, y, 36)
    local cy = y + 2
    if m.replace then
      text(x, y + 2, "Replace with:", K.black, K.face)
      mfield(m, m.with, x + 14, y + 2, 36)
      cy = y + 4
    end
    check(m, x, cy + 1, "Match case", F.case, function() F.case = not F.case end)
    check(m, x, cy + 2, "Wrap around", F.wrap, function() F.wrap = not F.wrap end)
    if not m.replace then
      text(x + 22, cy + 1, "Direction:", K.black, K.face)
      text(x + 33, cy + 1, F.up and "(•) Up" or "( ) Up", K.black, K.face)
      text(x + 33, cy + 2, F.up and "( ) Down" or "(•) Down", K.black, K.face)
      mregion(x + 33, cy + 1, 8, 1, function() F.up = true; redrawModal() end)
      mregion(x + 33, cy + 2, 8, 1, function() F.up = false; redrawModal() end)
    end
    if m.err then textW(x, m.y + m.h - 2, m.w - 22, m.err, K.red, K.face) end
    if m.info then textW(x, m.y + m.h - 2, m.w - 22, m.info, K.navy, K.face) end
    local bx = m.x + m.w - 17
    mbutton(m, bx, m.y + 3, 14, "Find Next", findBtn)
    if m.replace then
      mbutton(m, bx, m.y + 6, 14, "Replace", function(m)
        sync(m); m.info = nil
        if F.what == "" then m.err = "Type what to find."; return end
        if selMatches() then insert(F.with, false) end
        if showFound(findNext(F.up)) then m.err = nil else m.err = 'Can\'t find "' .. F.what .. '"'; showFound(false) end
      end)
      mbutton(m, bx, m.y + 9, 14, "Replace All", function(m)
        sync(m); m.err = nil
        local n = replaceAll()
        m.info = n == 0 and nil or (n .. (n == 1 and " replacement" or " replacements"))
        if n == 0 then m.err = 'Can\'t find "' .. F.what .. '"' end
        showFound(n > 0)
      end)
      mbutton(m, bx, m.y + 12, 14, "Cancel", function(m) sync(m); closeModal() end)
    else
      mbutton(m, bx, m.y + 7, 14, "Cancel", function(m) sync(m); closeModal() end)
    end
  end
  m.ok = findBtn
  m.cancel = sync
  openModal(m)
end

gotoModal = function()
  if view ~= "edit" then return end
  local m = { title = "Go To Line", w = 50, h = 10 }
  m.num = { value = tostring(cl), fresh = true, max = 7, filter = "^%d" }
  m.fields, m.focus = { m.num }, m.num
  center(m)
  m.draw = function(m)
    mframe(m)
    text(m.x + 3, m.y + 3, "Line number (1-" .. #L .. "):", K.black, K.face)
    mfield(m, m.num, m.x + 28, m.y + 3, 12)
    if m.err then textW(m.x + 3, m.y + 5, m.w - 6, m.err, K.red, K.face) end
    mbutton(m, m.x + m.w - 32, m.y + 6, 14, "Go To", function() m.ok(m) end)
    mbutton(m, m.x + m.w - 17, m.y + 6, 14, "Cancel", function() closeModal() end)
  end
  m.ok = function(m)
    local n = tonumber(m.num.value)
    if not n or n < 1 or n > #L then m.err = "The line number is beyond the total number of lines."; return end
    cl, cc, al, wantX = floor(n), 0, nil, nil
    modal, mreg = nil, {}
    ensureVisible()
    draw()
  end
  openModal(m)
end

local function modalKey(ch, code)
  local m = modal
  if code == 1 then if m.cancel then m.cancel(m) end; closeModal(); return end
  if code == 28 or code == 156 then m.ok(m); if modal == m then redrawModal() end; return end
  if code == 15 and m.fields and #m.fields > 1 then
    for i, f in ipairs(m.fields) do
      if f == m.focus then m.focus = m.fields[i % #m.fields + 1]; break end
    end
  elseif m.key and m.key(m, ch, code) then
  elseif m.focus and fieldKey(m.focus, ch, code) then m.err = nil
  else return end
  if modal == m then redrawModal() end
end

------------------------------------------------------------------ files
loadDoc = function(path)
  local size = filesystem.size(path) or 0
  local limit = (C.maxKB or 256) * 1024
  if filesystem.isDirectory(path) then return false end
  if size > limit then
    A.dialog("Notepad", { baseName(path) .. " is " .. fsize(size) .. ".",
      "Notepad opens files up to " .. fsize(limit) .. " (NOTEPAD_MAX_KB in CONFIG)." }, { { "OK" } })
    return false
  end
  if computer.freeMemory() < size * 3 + 98304 then
    A.dialog("Notepad", { "Not enough free memory to open " .. baseName(path) .. " (" .. fsize(size) .. ").",
      "Close other apps (Brokerage, Casino) and try again." }, { { "OK" } })
    return false
  end
  local f = io.open(path, "r")
  if not f then
    A.dialog("Notepad", { "Couldn't open " .. path .. "." }, { { "OK" } })
    return false
  end
  local lines, rest, changed = {}, "", false
  local ok, err = pcall(function()
    while true do
      local chunk = f:read(4096)
      if not chunk then break end
      chunk = rest .. chunk
      local s = 1
      while true do
        local e = chunk:find("\n", s, true)
        if not e then break end
        local raw = chunk:sub(s, e - 1)
        local c = clean(raw)
        if c ~= raw then changed = true end
        lines[#lines + 1] = c
        s = e + 1
      end
      rest = chunk:sub(s)
      if computer.freeMemory() < 49152 then error("Ran out of memory while opening the file.", 0) end
      breathe()
    end
  end)
  f:close()
  if not ok then
    lines = nil
    A.dialog("Notepad", { "Couldn't open " .. baseName(path) .. ":", tostring(err):sub(1, 80) }, { { "OK" } })
    return false
  end
  local c = clean(rest)
  if c ~= rest then changed = true end
  lines[#lines + 1] = c
  D = { path = path, name = baseName(path), dirty = false }
  L = lines
  cl, cc, al, ac = 1, 0, nil, nil
  tl, ts, lx, wantX = 1, 1, 0, nil
  undo, redo, undoBytes, segCache = {}, {}, 0, {}
  view = "edit"
  addRecent(path)
  scanDrives()
  msg = changed and "Tabs became spaces and Windows line ends were removed (saved that way)" or nil
  return true
end

-- write the document to `path` (default: its own file). The text goes to a
-- .tmp file first, so a full drive never leaves a half-written document.
saveDoc = function(path)
  if not D then return false end
  path = path or D.path
  scanDrives()
  local need = 0
  for i = 1, #L do need = need + #L[i] + 1 end
  local d = driveOf(path)
  if d and d.total > 0 and d.free < need + 1024 then
    A.dialog("Notepad", { "There isn't enough space on " .. d.name .. " to save " .. baseName(path) .. ".",
      "It needs " .. fsize(need) .. " and " .. fsize(d.free) .. " is free.",
      "Use File > Save As... to put it on another drive." }, { { "OK" } })
    return false
  end
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then
    A.dialog("Notepad", { "Couldn't write to " .. dirOf(path) }, { { "OK" } })
    return false
  end
  local ok, err = pcall(function()
    for i = 1, #L do
      local r, e = f:write(L[i])
      if not r then error(e or "write failed", 0) end
      if i < #L then f:write("\n") end
      if i % 500 == 0 then breathe() end
    end
  end)
  pcall(f.close, f)
  if not ok then
    filesystem.remove(tmp)
    A.dialog("Notepad", { "Couldn't save " .. baseName(path) .. ":", tostring(err):sub(1, 80) }, { { "OK" } })
    return false
  end
  if filesystem.exists(path) then filesystem.remove(path) end
  filesystem.rename(tmp, path)
  if path == D.path then D.dirty = false end
  needTitle = true
  msg = "Saved " .. path
  scanDrives()
  return true
end

-- on a crash or Ctrl+C: unsaved text goes to /home/Documents/<name> (recovered).txt
local function emergency()
  if not (D and D.dirty) then return end
  pcall(function()
    local dir = "/home/Documents/"
    if not filesystem.exists(dir) then filesystem.makeDirectory(dir) end
    local p = dir .. D.name:gsub("%.[^.]*$", "") .. " (recovered).txt"
    local f = io.open(p, "w")
    if f then
      for i = 1, #L do f:write(L[i]); if i < #L then f:write("\n") end end
      f:close()
      addRecent(p)
    end
  end)
end

confirmDiscard = function(thenFn)
  if not (D and D.dirty) then thenFn(); return end
  A.dialog("Notepad", { "Do you want to save changes to " .. D.name .. "?" }, {
    { "Save", function() if saveDoc() then thenFn() end end },
    { "Don't Save", function() thenFn() end },
    { "Cancel" } })
end

goHome = function()
  D, L = nil, { "" }
  undo, redo, undoBytes, segCache = {}, {}, 0, {}
  cl, cc, al = 1, 0, nil
  view, msg = "home", nil
  scanDrives()
  if not home.place then home.place = #opts.recent > 0 and "recent" or "all" end
  loadItems()
end

requestClose = function() confirmDiscard(function() A.close() end) end

------------------------------------------------------------------ editor commands
local function cmdCopy()
  local a, b, c, d = selRange()
  if not a then return false end
  clip = getText(a, b, c, d)
  return true
end
local function cmdCut() if cmdCopy() then deleteSel() end end
local function cmdPaste(str)
  str = str or clip
  if str == "" then return end
  insert(normalize(str), false)
end
local function cmdSelectAll() al, ac, cl, cc = 1, 0, #L, ulen(L[#L]) end
local function timeText()
  local t = A.now()
  if not A.clockOK() then return "" end
  local e = A.toEastern(t)
  local h, ap = A.h12(e)
  return string.format("%d:%02d %s %d/%d/%04d", h, e.min, ap, e.month, e.day, e.year)
end
local function toggleWrap()
  opts.wrap = not opts.wrap
  segCache, lx, ts = {}, 0, 1
  saveOpts()
  ensureVisible()
end

local function cmd(fn) return function() fn(); if view == "edit" then ensureVisible() end end end
local function pad(s, k) return s .. string.rep(" ", max(1, 22 - #s - #k)) .. k end
local function editItems()
  return {
    { pad("Undo", "Ctrl+Z"), cmd(doUndo) },
    { pad("Redo", "Ctrl+Y"), cmd(doRedo) },
    { "-" },
    { pad("Cut", "Ctrl+X"), cmd(cmdCut) },
    { pad("Copy", "Ctrl+C"), cmd(cmdCopy) },
    { pad("Paste", "Ctrl+V"), cmd(function() cmdPaste() end) },
    { pad("Delete", "Del"), cmd(delete) },
    { "-" },
    { pad("Find...", "Ctrl+F"), function() findModal(false) end },
    { pad("Find Next", "F3"), function() if F.what == "" then findModal(false) else findNext(F.up); ensureVisible() end end },
    { pad("Replace...", "Ctrl+H"), function() findModal(true) end },
    { pad("Go To...", "Ctrl+G"), function() gotoModal() end },
    { "-" },
    { pad("Select All", "Ctrl+A"), cmd(cmdSelectAll) },
    { pad("Time/Date", "F5"), cmd(function() insert(timeText(), false) end) },
  }
end

local function shortcuts()
  A.dialog("Notepad Keyboard Shortcuts", {
    "Ctrl+N new    Ctrl+O open    Ctrl+S save    Ctrl+Shift+S save as",
    "Ctrl+Z undo   Ctrl+Y redo    Ctrl+A select all",
    "Ctrl+X cut    Ctrl+C copy    Ctrl+V paste",
    "Ctrl+F find   F3 find next   Ctrl+H replace   Ctrl+G go to line",
    "F5 time/date  Shift+arrows select   Ctrl+arrows jump words",
    "Insert or middle-click pastes your real clipboard. Copy and Cut",
    "stay inside Lymanos (OpenComputers can't fill your clipboard).",
  }, { { "OK" } })
end
local function about()
  A.dialog("About Notepad", {
    "Notepad for Lymanos",
    "Loaded only while open: closing Notepad gives its memory back.",
    string.format("Free memory now: %d KB", floor(computer.freeMemory() / 1024)),
  }, { { "OK" } })
end

local function editMenus()
  fill(WX + 1, WY + 2, WW - 2, 1, K.face)
  local menus = {
    { "File", function(x) A.popupMenu(x, WY + 3, {
        { pad("New...", "Ctrl+N"), function() confirmDiscard(newModal) end },
        { pad("Open...", "Ctrl+O"), function() confirmDiscard(openBrowse) end },
        { pad("Save", "Ctrl+S"), function() saveDoc() end },
        { "Save As...", function() saveAs() end },
        { "-" },
        { "Close Document", function() confirmDiscard(goHome) end },
        { "Exit Notepad", function() requestClose() end } }) end },
    { "Edit", function(x) A.popupMenu(x, WY + 3, editItems()) end },
    { "Format", function(x) A.popupMenu(x, WY + 3, {
        { (opts.wrap and "√ " or "  ") .. "Word Wrap", toggleWrap } }) end },
    { "View", function(x) A.popupMenu(x, WY + 3, {
        { (opts.status and "√ " or "  ") .. "Status Bar", function() opts.status = not opts.status; saveOpts(); ensureVisible() end },
        { "-" },
        { "  Documents", function() confirmDiscard(goHome) end } }) end },
    { "Help", function(x) A.popupMenu(x, WY + 3, {
        { "Keyboard Shortcuts...", shortcuts },
        { "About Notepad", about } }) end },
  }
  local x = WX + 2
  for _, mn in ipairs(menus) do
    text(x, WY + 2, " " .. mn[1] .. " ", K.black, K.face)
    local mx, fn = x, mn[2]
    region(x, WY + 2, #mn[1] + 2, 1, function() fn(mx) end)
    x = x + #mn[1] + 2
  end
end

local function drawEditor()
  editMenus()
  drawText(); vbar(); hbar(); drawStatus()
  local y1, y2 = TY, lastRow()
  region(SBX, y1, 1, 1, function() scrollRows(-1); drawText(); vbar() end)
  region(SBX, y2, 1, 1, function() scrollRows(1); drawText(); vbar() end)
  region(SBX, y1 + 1, 1, y2 - y1 - 1, function(_, y)
    local frac = (y - y1 - 1) / max(1, y2 - y1 - 2)
    tl, ts = max(1, min(#L, floor(frac * (#L - 1) + 1.5))), 1
    drawText(); vbar()
  end)
  if not opts.wrap then
    local hy, x1, x2 = lastRow() + 1, WX + 1, SBX - 1
    region(x1, hy, 1, 1, function() lx = max(0, lx - 10); drawText(); hbar() end)
    region(x2, hy, 1, 1, function() lx = lx + 10; drawText(); hbar() end)
    region(x1 + 1, hy, x2 - x1 - 1, 1, function(x)
      local longest = 0
      for i = 1, #L do if #L[i] > longest then longest = #L[i] end end
      lx = max(0, floor((x - x1 - 1) / max(1, x2 - x1 - 2) * max(0, longest - TW + 10)))
      drawText(); hbar()
    end)
  end
end

draw = function()
  reg = {}
  bevel(WX, WY, WW, WH, "raised", K.desk, K.face)
  needTitle = false
  title()
  local bx = WX + WW - 12
  region(bx, WY + 1, 3, 1, function() A.minimize() end)
  region(bx + 7, WY + 1, 3, 1, function() requestClose() end)
  if view == "edit" then drawEditor() else drawHome() end
  if modal then mreg = {}; modal.draw(modal) end
end

-- after an action: redraw only what changed
local function after(oldA, oldB, structural)
  local moved = ensureVisible()
  if needTitle then needTitle = false; title() end
  if structural or moved then
    drawText(); vbar(); hbar()
  else
    local a, b = span()
    drawLines(min(a, oldA), max(b, oldB))
  end
  drawStatus()
end

------------------------------------------------------------------ editor input
local function isWord(c) return c ~= nil and (c:find("^[%w_]") ~= nil or #c > 1) end
local function wordLeft()
  if cc == 0 then if cl > 1 then cl = cl - 1; cc = ulen(L[cl]) end return end
  local t = chars(L[cl])
  local i = cc
  while i > 0 and not isWord(t[i]) do i = i - 1 end
  while i > 0 and isWord(t[i]) do i = i - 1 end
  cc = i
end
local function wordRight()
  local t = chars(L[cl])
  local n = #t
  if cc >= n then if cl < #L then cl, cc = cl + 1, 0 end return end
  local i = cc + 1
  while i <= n and isWord(t[i]) do i = i + 1 end
  while i <= n and not isWord(t[i]) do i = i + 1 end
  cc = i - 1
end
local function selectWord(li, c)
  local t = chars(L[li])
  local a, b = c, c
  if isWord(t[c + 1]) then
    while a > 0 and isWord(t[a]) do a = a - 1 end
    while b < #t and isWord(t[b + 1]) do b = b + 1 end
  elseif t[c + 1] then b = c + 1 end
  al, ac, cl, cc = li, a, li, b
end

local function vmove(dir, count)
  for _ = 1, count do
    local k, S = segOf(cl, cc)
    local x = wantX or (cc - S[k])
    wantX = x
    local li, kk
    if dir < 0 then li, kk = prevRow(cl, k) else li, kk = nextRow(cl, k) end
    if not li then
      if dir < 0 then cc = 0 else cc = ulen(L[cl]) end
      return
    end
    local S2 = segs(li)
    local a = S2[kk]
    local b = S2[kk + 1] and (S2[kk + 1] - 1) or ulen(L[li])
    cl, cc = li, min(a + x, b)
  end
end

local function startSel(shift)
  if shift then if not al then al, ac = cl, cc end else al = nil end
end

local function editKey(ch, code)
  local ctrl, shift = kb.isControlDown(), kb.isShiftDown()
  local n0 = #L
  local a0, b0 = span()
  local edit, structural, vertical = false, false, false
  msg = nil
  if ctrl and code == 49 then confirmDiscard(newModal); return
  elseif ctrl and code == 24 then confirmDiscard(openBrowse); return
  elseif ctrl and code == 31 then
    if shift then saveAs() else saveDoc(); needTitle = false; title(); drawStatus() end
    return
  elseif ctrl and code == 33 then findModal(false); return
  elseif ctrl and code == 35 then findModal(true); return
  elseif ctrl and code == 34 then gotoModal(); return
  elseif code == 61 then                                   -- F3
    if F.what == "" then findModal(false) return end
    if not findNext(F.up) then msg = 'Can\'t find "' .. F.what .. '"' end
  elseif ctrl and code == 30 then cmdSelectAll()
  elseif ctrl and code == 46 then if cmdCopy() then msg = "Copied" end
  elseif ctrl and code == 45 then cmdCut(); edit = true
  elseif ctrl and code == 47 then cmdPaste(); edit, structural = true, true
  elseif ctrl and code == 44 then doUndo(); edit, structural = true, true
  elseif ctrl and code == 21 then doRedo(); edit, structural = true, true
  elseif code == 63 then insert(timeText(), false); edit = true     -- F5
  elseif code == 203 then                                  -- left
    if not shift and hasSel() then local a, b = selRange(); cl, cc, al = a, b, nil
    else
      startSel(shift)
      if ctrl then wordLeft() elseif cc > 0 then cc = cc - 1 elseif cl > 1 then cl = cl - 1; cc = ulen(L[cl]) end
    end
  elseif code == 205 then                                  -- right
    if not shift and hasSel() then local _, _, c, d = selRange(); cl, cc, al = c, d, nil
    else
      startSel(shift)
      if ctrl then wordRight() elseif cc < ulen(L[cl]) then cc = cc + 1 elseif cl < #L then cl, cc = cl + 1, 0 end
    end
  elseif code == 200 or code == 208 then                   -- up / down
    startSel(shift); vmove(code == 200 and -1 or 1, 1); vertical = true
  elseif code == 201 or code == 209 then                   -- page up / down
    startSel(shift); vmove(code == 201 and -1 or 1, rows() - 1); vertical = true
  elseif code == 199 then                                  -- home
    startSel(shift)
    if ctrl then cl, cc = 1, 0 else local k, S = segOf(cl, cc); cc = S[k] end
  elseif code == 207 then                                  -- end
    startSel(shift)
    if ctrl then cl = #L; cc = ulen(L[cl])
    else local k, S = segOf(cl, cc); cc = S[k + 1] and (S[k + 1] - 1) or ulen(L[cl]) end
  elseif code == 28 or code == 156 then insert("\n", false); edit = true
  elseif code == 15 then insert(string.rep(" ", TABW - cc % TABW), false); edit = true
  elseif code == 14 then backspace(); edit = true
  elseif code == 211 then delete(); edit = true
  elseif code == 1 then al = nil
  elseif not ctrl and ch and ch >= 32 and ch ~= 127 then insert(unicode.char(ch), true); edit = true
  else return end
  if not edit then seal() end
  if not vertical then wantX = nil end
  after(a0, b0, structural or (edit and (#L ~= n0 or opts.wrap)))
end

-- screen cell -> text position
local function posAt(x, y)
  fixTop()
  local r = max(0, y - TY)
  local li, k, got = tl, ts, 0
  for _ = 1, r do
    local a, b = nextRow(li, k)
    if not a then break end
    li, k, got = a, b, got + 1
  end
  local S = segs(li)
  local lim = S[k + 1] and (S[k + 1] - 1) or ulen(L[li])
  if got < r then return li, ulen(L[li]) end              -- below the end of the text
  local a = opts.wrap and S[k] or lx
  return li, min(lim, a + max(0, x - TX))
end

local function editTouch(x, y, btn)
  if y < TY or y > lastRow() or x < WX + 1 or x >= SBX then return false end
  local li, c = posAt(x, y)
  local a0, b0 = span()
  if btn == 1 then                                         -- right click: Edit menu
    if not hasSel() then cl, cc, al = li, c, nil end
    A.popupMenu(min(x, WX + WW - 30), min(y, WY + WH - 18), editItems())
    return true
  end
  if kb.isShiftDown() then
    if not al then al, ac = cl, cc end
    cl, cc = li, c
  else
    local t = computer.uptime()
    if t - lastClick.t < 0.5 and lastClick.l == li and abs(lastClick.c - c) <= 1 then
      selectWord(li, c); lastClick.t = 0
    else
      cl, cc, al, ac = li, c, li, c
      lastClick = { t = t, l = li, c = c }
    end
  end
  dragging, wantX = true, nil
  seal()
  after(a0, b0, false)
  return true
end

------------------------------------------------------------------ public
local api = {}

function api.draw() draw() end

function api.touch(x, y, btn)
  local inside = x >= WX and x < WX + WW and y >= WY and y < WY + WH
  if modal then hitList(mreg, x, y); return inside end
  if hitList(reg, x, y) then return true end
  if view == "home" and hitList(listReg, x, y) then return true end
  if view == "edit" and editTouch(x, y, btn) then return true end
  return inside
end

function api.drag(x, y)
  if modal or view ~= "edit" or not dragging then return end
  local a0, b0 = span()
  local moved = false
  if y < TY then scrollRows(-1); y = TY; moved = true
  elseif y > lastRow() then scrollRows(1); y = lastRow(); moved = true end
  local li, c = posAt(x, y)
  if not al then al, ac = cl, cc end
  cl, cc = li, c
  after(a0, b0, moved)
end

function api.drop() dragging = false end

function api.scroll(x, y, dir)
  if modal then
    if modal.scrollBy then modal.scrollBy(modal, -dir * 3); redrawModal() end
    return
  end
  if view == "home" then
    if x >= HX and y >= LROW0 and y < LROW0 + LROWS then
      home.scroll = max(0, min(max(0, #home.items - LROWS), home.scroll - dir * 3))
      drawList()
    end
    return
  end
  if kb.isShiftDown() and not opts.wrap then lx = max(0, lx - dir * 8); drawText(); hbar(); return end
  scrollRows(-dir * 3)
  drawText(); vbar()
end

function api.key(ch, code)
  if modal then modalKey(ch, code); return end
  if view == "edit" then editKey(ch, code); return end
  -- home screen
  local ctrl = kb.isControlDown()
  if ctrl and code == 49 then newModal(); return end
  if ctrl and code == 24 then openBrowse(); return end
  local n = #home.items
  if n == 0 then return end
  if code == 200 then home.sel = max(1, (home.sel or 2) - 1)
  elseif code == 208 then home.sel = min(n, (home.sel or 0) + 1)
  elseif code == 28 or code == 156 then openItem(); return
  elseif code == 211 then homeDelete(); return
  else return end
  if home.sel <= home.scroll then home.scroll = home.sel - 1 end
  if home.sel > home.scroll + LROWS then home.scroll = home.sel - LROWS end
  drawList()
end

-- text from the player's real clipboard (Insert key / middle click)
function api.clipboard(s)
  if type(s) ~= "string" or s == "" then return end
  if modal then
    local f = modal.focus
    if f then
      local line = clean(split(s)[1] or "")
      if f.fresh then f.value = "" end
      f.fresh = false
      f.value = usub(f.value .. line, 1, f.max or 100)
      redrawModal()
    end
    return
  end
  if view ~= "edit" then return end
  local a0, b0 = span()
  cmdPaste(s)
  after(a0, b0, true)
end

function api.opened()
  if view == "home" then goHome() end
end

-- open a file from outside Notepad (Email: "Open in Notepad")
function api.openFile(path)
  confirmDiscard(function()
    if loadDoc(path) then modal, mreg = nil, {}; draw() end
  end)
end

function api.unsaved() return D ~= nil and D.dirty end
function api.docName() return D and D.name or "" end
function api.save() return saveDoc() end
api.emergency = emergency

goHome()
return api
end
