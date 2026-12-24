--[[
  lymemail.lua  -  Email for Lymanos 3.0 (looks like an old Mac mail program)

  Put this file on the Lymanos computer as /home/lymemail.lua (EMAIL_FILE in
  lymanos.lua's CONFIG). Lymanos loads it when you open Email and lets it go
  when you close Email, so the window uses no memory while closed. Delivery
  keeps running inside lymanos.lua all the time (mail arrives with Email closed).

  Your address is your Lymanos name + @lymanos.com ("Cam Lyman" ->
  camlyman@lymanos.com). Mail is kept in /home/mail/<you>/ :
    index.dat   one line per email (folder, read, starred ...)
    <id>.msg    the email itself
    outbox.dat  mail still waiting to reach someone whose Lymanos is off
  Attachments: any text file (.txt from Notepad) up to MAIL_ATTACH_KB. The other
  user downloads it to the Documents folder of a drive they pick and can open it
  in their own Notepad.
]]
return function(A)
local K, text, fill, textW = A.K, A.text, A.fill, A.textW
local unicode, filesystem, computer, ser = A.unicode, A.filesystem, A.computer, A.serialization
local floor, max, min = math.floor, math.max, math.min
local kb = require("keyboard")
local M = A.mail
assert(A.geom, "this lymemail.lua needs Lymanos 3.0 - update lymanos.lua too")
local WX, WY, WW, WH = A.geom()        -- the window (it changes in full screen, see place)
local C = A.config or {}
local MAXB = (C.maxKB or 16) * 1024
local ATTB = (C.attachKB or 64) * 1024
local UTF8 = "[\0-\127\194-\244][\128-\191]*"
local MON = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- colors picked from the OpenComputers tier 3 palette so they show as they are
local P = {
  bg = 0xE1E1E1, card = 0xFFFFFF, read = 0xF0F0F0, nav = 0xCCDBFF,
  text = 0x1E1E1E, dim = 0x696969, line = 0xC3C3C3, search = 0xF0F0F0, blue = 0x336DBF,
  star = 0xFFB600, red = 0xCC2440, green = 0x33B640, sel = 0xCCDBFF, bar = 0xD2D2D2,
  chip = 0xE1E1E1, orange = 0xCC6D00, white = 0xFFFFFF, dot = 0x3392FF,
}
-- symbols: OpenComputers draws some of them two cells wide, which pushed the
-- next letter out of place. Each one is checked once; a wide one is swapped
-- for a plain one-cell symbol.
local function narrow(a, b)
  local ok, w = pcall(unicode.charWidth, a)
  if ok and w == 1 then return a end
  return b
end
local G = {
  star = narrow("★", "*"), unstar = narrow("☆", "*"), chk = narrow("☑", "▣"), unchk = narrow("☐", "□"),
  back = narrow("←", "<"), prev = narrow("‹", "<"), next = narrow("›", ">"),
  tl = narrow("╭", "┌"), tr = narrow("╮", "┐"), bl = narrow("╰", "└"), br = narrow("╯", "┘"),
}
local AVATAR = { 0x0049C0, 0x339200, 0xCC2400, 0x9924C0, 0xCC6D00, 0x006D80, 0x663FC0, 0xCC2480 }

------------------------------------------------------------------ text helpers
local function ascii(s) return not s:find("[\128-\255]") end
local function ulen(s) if ascii(s) then return #s end return unicode.len(s) end
local function usub(s, i, j) if ascii(s) then return s:sub(i, j) end return unicode.sub(s, i, j) end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function oneLine(s) return (tostring(s or ""):gsub("[%c]", " ")) end

local function split(str)
  local t, s = {}, 1
  while true do
    local e = str:find("\n", s, true)
    if not e then t[#t + 1] = str:sub(s); return t end
    t[#t + 1] = str:sub(s, e - 1); s = e + 1
  end
end

-- word wrap one line into pieces of at most w characters
local function wrapLine(s, w)
  local out = {}
  local n = ulen(s)
  if n <= w then out[1] = s; return out end
  local a = 0
  while n - a > w do
    local chunk = usub(s, a + 1, a + w + 1)
    local cut = nil
    for i = ulen(chunk), 2, -1 do
      if usub(chunk, i, i) == " " then cut = i; break end
    end
    if cut then out[#out + 1] = usub(s, a + 1, a + cut - 1); a = a + cut
    else out[#out + 1] = usub(s, a + 1, a + w); a = a + w end
  end
  out[#out + 1] = usub(s, a + 1)
  return out
end

local function fsize(n)
  if n >= 1048576 then return string.format("%.1f MB", n / 1048576) end
  if n >= 1024 then return string.format("%.1f KB", n / 1024) end
  return string.format("%d B", floor(n))
end

local function realTime(t) return t and t > 1e9 end
local function shortDate(t)
  if not realTime(t) then return "" end
  local e, n = A.toEastern(t), A.toEastern(A.now())
  if e.year == n.year and e.month == n.month and e.day == n.day then
    local h, ap = A.h12(e)
    return string.format("%d:%02d %s", h, e.min, ap)
  end
  if e.year == n.year then return MON[e.month] .. " " .. e.day end
  return string.format("%d/%d/%02d", e.month, e.day, e.year % 100)
end
local function fullDate(t)
  if not realTime(t) then return "" end
  local e = A.toEastern(t)
  local h, ap = A.h12(e)
  return string.format("%s %d, %d, %d:%02d %s", MON[e.month], e.day, e.year, h, e.min, ap)
end

------------------------------------------------------------------ people
local function me() return M.me() end
local function nameOf(addr)
  if addr == me() then return "me" end
  local d = M.directory()[addr]
  if d and d.n and d.n ~= "" then return d.n end
  return (addr:gsub("@.*$", ""))
end
local function online(addr)
  local d = M.directory()[addr]
  return d and d.s and A.now() - d.s < 180
end
local function avatarColor(s)
  local h = 0
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 1000003 end
  return AVATAR[h % #AVATAR + 1]
end
local function initial(name)
  local c = usub(tostring(name or "?"), 1, 1)
  return (c == "" and "?" or c):upper()
end
local function addrList(s)
  local out = {}
  for a in tostring(s or ""):gmatch("[^,%s]+") do out[#out + 1] = a end
  return out
end

------------------------------------------------------------------ mailbox
local idx, byKey = {}, {}
local function addH(h)
  if type(h) == "table" and h.k and not byKey[h.k] then idx[#idx + 1] = h; byKey[h.k] = h end
end
local function saveIndex()
  local dir = M.box()
  if not filesystem.exists(dir) then filesystem.makeDirectory(dir) end
  local tmp = dir .. "index.tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  for _, h in ipairs(idx) do f:write(ser.serialize(h) .. "\n") end
  f:close()
  filesystem.remove(dir .. "index.dat")
  filesystem.rename(tmp, dir .. "index.dat")
  return true
end
local function recount()
  local n = 0
  for _, h in ipairs(idx) do if h.f == "inbox" and not h.rd then n = n + 1 end end
  M.setUnread(n)
  return n
end
local function removeH(h)
  filesystem.remove(M.box() .. h.k .. ".msg")
  byKey[h.k] = nil
  for i = #idx, 1, -1 do if idx[i] == h then table.remove(idx, i); break end end
end
local boxBytes = 0
local function loadIndex()
  idx, byKey = {}, {}
  local f = io.open(M.box() .. "index.dat", "r")
  if f then
    for line in f:lines() do
      local ok, h = pcall(ser.unserialize, line)
      if ok then addH(h) end
    end
    f:close()
  end
  -- Trash empties itself after 30 days, like Gmail
  local nowT, purged = A.now(), false
  for i = #idx, 1, -1 do
    local h = idx[i]
    if h.f == "trash" and realTime(h.tt) and realTime(nowT) and nowT - h.tt > 30 * 86400 then removeH(h); purged = true end
  end
  if purged then saveIndex() end
  boxBytes = 0
  local ok, it = pcall(filesystem.list, M.box())
  if ok and it then for n in it do boxBytes = boxBytes + (filesystem.size(M.box() .. n) or 0) end end
  recount()
end

------------------------------------------------------------------ state
local view = "list"            -- "list" | "read"
local folder = "inbox"         -- inbox starred sent drafts all trash search
local query, qFocus = "", false
local rows, lscroll, cur = {}, 0, nil
local checked = {}
local reg, creg = {}, {}
local status = nil
local compose = nil
local R = { th = nil, msgs = {}, open = {}, body = {}, lines = {}, scroll = 0 }

local X0, X1, HY, NX, MX, MW, TY, LY, LROWS, SY    -- see place
local CX, CW, CY, CH                                -- compose window
local BW                                            -- columns of its text
local function place()
  WX, WY, WW, WH = A.geom()
  X0, X1 = WX + 1, WX + WW - 2
  HY = WY + 3                       -- header row (search)
  NX = WX + 2                       -- left: mailboxes
  MX = WX + 25                      -- the list / the email
  MW = X1 - MX + 1
  TY = WY + 4                       -- toolbar
  LY = WY + 6                       -- first list row
  LROWS = (WY + WH - 3) - LY + 1
  SY = WY + WH - 2                  -- status bar
  CX, CW, CY, CH = WX + WW - 75, 73, WY + 8, WH - 10
  BW = CW - 4
end
place()

local function region(list, x, y, w, h, fn) list[#list + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
local function hitList(list, x, y)
  for i = #list, 1, -1 do
    local r = list[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.fn(x, y); return true end
  end
  return false
end

local NAV = { { "inbox", "Inbox" }, { "starred", "Starred" }, { "sent", "Sent" }, { "drafts", "Drafts" },
              { "all", "All Mail" }, { "trash", "Trash" } }
local FOLDER_NAME = { inbox = "Inbox", starred = "Starred", sent = "Sent", drafts = "Drafts", all = "All Mail",
                      trash = "Trash", search = "Search results", archive = "Archived" }

local function matches(h)
  local q = query:lower()
  if q == "" then return true end
  for _, v in ipairs({ h.subj, h.fn, h.from, h.to, h.snip }) do
    if tostring(v or ""):lower():find(q, 1, true) then return true end
  end
  return false
end
local function inFolder(h)
  local f = h.f
  if folder == "inbox" then return f == "inbox"
  elseif folder == "starred" then return h.st and f ~= "trash"
  elseif folder == "sent" then return f == "sent"
  elseif folder == "drafts" then return f == "drafts"
  elseif folder == "trash" then return f == "trash"
  elseif folder == "all" then return f ~= "trash" and f ~= "drafts"
  elseif folder == "search" then return f ~= "trash" and matches(h) end
  return false
end

local function rebuild()
  local groups, order, counts = {}, {}, {}
  for _, h in ipairs(idx) do
    if h.f ~= "trash" and h.f ~= "drafts" then local th = h.th or h.k; counts[th] = (counts[th] or 0) + 1 end
  end
  for _, h in ipairs(idx) do
    if inFolder(h) then
      local key = folder == "drafts" and h.k or (h.th or h.k)
      local g = groups[key]
      if not g then g = { th = key, list = {} }; groups[key] = g; order[#order + 1] = g end
      g.list[#g.list + 1] = h
      if not g.top or (h.t or 0) >= (g.top.t or 0) then g.top = h end
      if h.f == "inbox" and not h.rd then g.unread = true end
      if h.st then g.star = true end
    end
  end
  for _, g in ipairs(order) do
    g.count = folder == "trash" and #g.list or (counts[g.th] or #g.list)
    local names, seen = {}, {}
    for _, h in ipairs(g.list) do
      local n = h.f == "sent" and "me" or (h.fn ~= "" and h.fn or nameOf(h.from or ""))
      if h.f == "drafts" then n = "Draft" end
      if not seen[n] then seen[n] = true; names[#names + 1] = n end
    end
    g.who = table.concat(names, ", ")
    if folder == "sent" then
      local to = addrList(g.top.to)
      g.who = "To: " .. (to[1] and nameOf(to[1]) or "(nobody)") .. (#to > 1 and (" +" .. (#to - 1)) or "")
    end
  end
  table.sort(order, function(a, b) return (a.top.t or 0) > (b.top.t or 0) end)
  rows = order
  lscroll = max(0, min(lscroll, max(0, #rows - LROWS)))
  if cur and cur > #rows then cur = #rows > 0 and #rows or nil end
end

------------------------------------------------------------------ forward
local draw, drawCompose, openCompose, openThread, buildRead, drawMain, openAttachPicker, openSavePicker, drawPicker

------------------------------------------------------------------ actions on threads
local function threadMsgs(th, includeTrash)
  local out = {}
  for _, h in ipairs(idx) do
    if (h.th or h.k) == th and h.f ~= "drafts" and (includeTrash or h.f ~= "trash") then out[#out + 1] = h end
  end
  return out
end
local function selection()
  local out = {}
  if view == "read" and R.th then out[1] = R.th; return out end
  for _, g in ipairs(rows) do if checked[g.th] then out[#out + 1] = g.th end end
  return out
end
local function changed(msg)
  saveIndex(); recount(); rebuild()
  checked = {}
  status = msg
end

local function trashH(h) if h.f ~= "trash" then h.pf, h.f, h.tt = h.f, "trash", A.now() end end
local function act(kind)
  local list = selection()
  if #list == 0 then return end
  local n = 0
  for _, th in ipairs(list) do
    if folder == "drafts" then
      local h = byKey[th]
      if h then removeH(h); n = n + 1 end
    else
      local msgs = threadMsgs(th, folder == "trash")
      for _, h in ipairs(msgs) do
        if kind == "archive" and h.f == "inbox" then h.f = "archive"; n = n + 1
        elseif kind == "inbox" and (h.f == "archive" or h.f == "trash") then
          local back = h.f == "trash" and h.pf or "inbox"
          if back ~= "inbox" and back ~= "sent" and back ~= "archive" then back = (h.from == me()) and "sent" or "inbox" end
          if back == "archive" then back = "inbox" end
          h.f, h.pf, h.tt = back, nil, nil; n = n + 1
        elseif kind == "delete" and folder ~= "trash" then trashH(h); n = n + 1
        elseif kind == "forever" and h.f == "trash" then removeH(h); n = n + 1
        elseif kind == "read" then h.rd = true
        elseif kind == "unread" and h.f == "inbox" then h.rd = nil end
      end
      if kind == "unread" or kind == "read" then n = n + 1 end
    end
  end
  local words = { archive = "archived", inbox = "moved to Inbox", delete = "moved to Trash", forever = "deleted forever",
                  read = "marked as read", unread = "marked as unread" }
  local what = #list == 1 and "Conversation" or (#list .. " conversations")
  if folder == "drafts" then what = #list == 1 and "Draft" or (#list .. " drafts"); words.delete = "discarded" end
  changed(what .. " " .. (words[kind] or "done") .. ".")
  if view == "read" and (kind ~= "read") then view, R.th = "list", nil end
end

local function toggleStar(g)
  local on = not g.star
  if on then g.top.st = true else for _, h in ipairs(threadMsgs(g.th, true)) do h.st = nil end end
  if folder == "drafts" then g.top.st = on or nil end
  changed()
end

------------------------------------------------------------------ compose
local function dirMatches(q)
  q = q:lower()
  local out = {}
  if q == "" then return out end
  for addr, d in pairs(M.directory()) do
    local name = tostring(d.n or ""):lower()
    if addr:find(q, 1, true) == 1 or name:find(q, 1, true) == 1 or name:find(" " .. q, 1, true) then
      out[#out + 1] = { addr = addr, name = d.n or addr }
    end
  end
  table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
  while #out > 6 do table.remove(out) end
  return out
end

-- typed text in the To box -> an address ("cam", "Cam Lyman" or "cam@lymanos.com")
local function resolve(s)
  s = trim(s)
  if s == "" then return nil end
  if s:find("@") then return s:lower() end
  local m = dirMatches(s)
  for _, e in ipairs(m) do
    if e.name:lower() == s:lower() or e.addr:gsub("@.*$", "") == s:lower() then return e.addr end
  end
  if #m == 1 then return m[1].addr end
  return M.addrOf(s)
end

local function commitTo(c)
  local a = resolve(c.toText)
  if a then
    for _, x in ipairs(c.to) do if x == a then a = nil; break end end
    if a then c.to[#c.to + 1] = a end
  end
  c.toText, c.sug, c.sugSel = "", {}, 1
end

local function hasContent(c)
  return #c.to > 0 or trim(c.toText) ~= "" or trim(c.subj) ~= "" or trim(table.concat(c.lines, "\n")) ~= "" or #c.att > 0
end

local function saveDraft(c)
  if not hasContent(c) then return false end
  commitTo(c)
  local m = { to = c.to, subj = c.subj, body = table.concat(c.lines, "\n"), th = c.th, re = c.re,
              from = me(), fromName = "me", t = A.now(), mid = c.draftKey, att = #c.att > 0 and c.att or nil }
  local key = c.draftKey or ("d" .. M.keyOf(floor(A.now()) .. "-" .. math.random(4096, 65535)))
  c.draftKey = key
  m.mid = key
  if not M.writeMsg(key, m) then return false end
  local h = M.header(m, "drafts", key, true)
  local old = byKey[key]
  if old then for k2, v in pairs(h) do old[k2] = v end else addH(h) end
  saveIndex()
  return true
end

local function closeCompose(keep)
  local c = compose
  if not c then return end
  if keep and saveDraft(c) then status = "Draft saved." end
  compose = nil
  rebuild()
end

local function discardCompose()
  local c = compose
  if c and c.draftKey and byKey[c.draftKey] then removeH(byKey[c.draftKey]); saveIndex() end
  compose = nil
  status = "Draft discarded."
  rebuild()
end

local function sendCompose()
  local c = compose
  commitTo(c)
  if #c.to == 0 then c.err = "Add at least one recipient."; return end
  for _, a in ipairs(c.to) do
    if not a:find("^[%w%._%-]+@[%w%.%-]+$") then c.err = "\"" .. a .. "\" isn't an email address."; return end
  end
  local body = table.concat(c.lines, "\n")
  if #body > MAXB then c.err = "This email is too long (" .. fsize(#body) .. ", the limit is " .. fsize(MAXB) .. ")."; return end
  local attBytes = 0
  for _, a in ipairs(c.att) do attBytes = attBytes + #a.data end
  if attBytes > ATTB then c.err = "Attachments are " .. fsize(attBytes) .. " - the limit is " .. fsize(ATTB) .. "."; return end
  local h, err = M.send({ to = c.to, subj = trim(c.subj) ~= "" and trim(c.subj) or "(no subject)", body = body, th = c.th, re = c.re,
                          att = #c.att > 0 and c.att or nil })
  if not h then c.err = err or "Couldn't send."; return end
  if c.draftKey and byKey[c.draftKey] then removeH(byKey[c.draftKey]) end
  saveIndex()
  compose = nil
  local waiting = #M.pendingFor(h.mid)
  status = waiting > 0 and "Message sent - waiting to reach " .. waiting .. (waiting == 1 and " person" or " people") .. "." or "Message sent."
  rebuild()
  if view == "read" then buildRead() end       -- show "waiting" in the open conversation
end

openCompose = function(init)
  init = init or {}
  if compose and hasContent(compose) then saveDraft(compose) end
  compose = { to = init.to or {}, toText = "", subj = init.subj or "", lines = split(init.body or ""),
              th = init.th, re = init.re, draftKey = init.draftKey, focus = init.focus or ((init.to and #init.to > 0) and "body" or "to"),
              cl = 1, cc = 0, scroll = 0, sug = {}, sugSel = 1, min = false, title = init.title or "New Message",
              att = init.att or {} }
  qFocus = false
end

-- wrapped rows of the compose body: { line, from, to }
local function bodyRows(c)
  local out = {}
  for li, s in ipairs(c.lines) do
    local n = ulen(s)
    if n <= BW - 1 then out[#out + 1] = { li, 0, n }
    else
      local a = 0
      while n - a > BW - 1 do
        local chunk = usub(s, a + 1, a + BW)
        local cut = nil
        for i = ulen(chunk), 2, -1 do if usub(chunk, i, i) == " " then cut = i; break end end
        local b = cut and (a + cut) or (a + BW - 1)
        out[#out + 1] = { li, a, b }
        a = b
      end
      out[#out + 1] = { li, a, n }
    end
  end
  return out
end
local function cursorRow(c, br)
  for r, row in ipairs(br) do
    local nxt = br[r + 1]
    if row[1] == c.cl and c.cc >= row[2] and (c.cc < row[3] or not (nxt and nxt[1] == c.cl)) then
      return r
    end
  end
  return #br
end

local function bodyInsert(c, str)
  local parts = split(str)
  local s = c.lines[c.cl]
  local before, after = usub(s, 1, c.cc), usub(s, c.cc + 1)
  if #parts == 1 then
    c.lines[c.cl] = before .. str .. after; c.cc = c.cc + ulen(str)
  else
    c.lines[c.cl] = before .. parts[1]
    for j = 2, #parts do table.insert(c.lines, c.cl + j - 1, parts[j]) end
    c.cl = c.cl + #parts - 1
    c.cc = ulen(c.lines[c.cl])
    c.lines[c.cl] = c.lines[c.cl] .. after
  end
end

local function composeKey(ch, code)
  local c = compose
  local ctrl = kb.isControlDown()
  c.err = nil
  if code == 1 then closeCompose(true); return "all" end
  if ctrl and (code == 28 or code == 156) then sendCompose(); return "all" end
  if code == 15 then                                                     -- Tab: next box
    if c.focus == "to" then commitTo(c); c.focus = "subj" elseif c.focus == "subj" then c.focus = "body" else c.focus = "to" end
    return
  end
  if c.focus == "to" then
    if code == 28 or code == 156 then
      local s = c.sug[c.sugSel]
      if s then c.toText = s.addr end
      if trim(c.toText) == "" then c.focus = "subj" else commitTo(c) end
    elseif code == 14 then
      if c.toText == "" then table.remove(c.to) else c.toText = usub(c.toText, 1, max(0, ulen(c.toText) - 1)) end
      c.sug, c.sugSel = dirMatches(c.toText), 1
    elseif code == 200 then c.sugSel = max(1, c.sugSel - 1)
    elseif code == 208 then c.sugSel = min(max(1, #c.sug), c.sugSel + 1)
    elseif ch and (ch == 44 or ch == 59) then commitTo(c)                 -- , or ;
    elseif ch and ch == 32 and c.toText:find("@") then commitTo(c)
    elseif ch and ch >= 32 and ch ~= 127 then
      if ulen(c.toText) < 60 then c.toText = c.toText .. unicode.char(ch) end
      c.sug, c.sugSel = dirMatches(c.toText), 1
    end
    return
  end
  if c.focus == "subj" then
    if code == 28 or code == 156 then c.focus = "body"
    elseif code == 14 then c.subj = usub(c.subj, 1, max(0, ulen(c.subj) - 1))
    elseif ch and ch >= 32 and ch ~= 127 and ulen(c.subj) < 140 then c.subj = c.subj .. unicode.char(ch) end
    return
  end
  -- message body
  local s = c.lines[c.cl]
  local br = bodyRows(c)
  local r = cursorRow(c, br)
  if code == 28 or code == 156 then bodyInsert(c, "\n"); c.wantX = nil
  elseif code == 14 then
    if c.cc > 0 then c.lines[c.cl] = usub(s, 1, c.cc - 1) .. usub(s, c.cc + 1); c.cc = c.cc - 1
    elseif c.cl > 1 then
      local p = c.lines[c.cl - 1]
      c.cc = ulen(p); c.lines[c.cl - 1] = p .. s; table.remove(c.lines, c.cl); c.cl = c.cl - 1
    end
    c.wantX = nil
  elseif code == 211 then
    if c.cc < ulen(s) then c.lines[c.cl] = usub(s, 1, c.cc) .. usub(s, c.cc + 2)
    elseif c.cl < #c.lines then c.lines[c.cl] = s .. c.lines[c.cl + 1]; table.remove(c.lines, c.cl + 1) end
  elseif code == 203 then
    if c.cc > 0 then c.cc = c.cc - 1 elseif c.cl > 1 then c.cl = c.cl - 1; c.cc = ulen(c.lines[c.cl]) end
    c.wantX = nil
  elseif code == 205 then
    if c.cc < ulen(s) then c.cc = c.cc + 1 elseif c.cl < #c.lines then c.cl, c.cc = c.cl + 1, 0 end
    c.wantX = nil
  elseif code == 200 or code == 208 or code == 201 or code == 209 then
    local step = (code == 200 and -1) or (code == 208 and 1) or (code == 201 and -10) or 10
    local x = c.wantX or (c.cc - br[r][2])
    c.wantX = x
    local t = max(1, min(#br, r + step))
    local row = br[t]
    local lim = (br[t + 1] and br[t + 1][1] == row[1]) and (row[3] - 1) or row[3]
    c.cl, c.cc = row[1], min(row[2] + x, max(row[2], lim))
  elseif code == 199 then c.cc = br[r][2]; c.wantX = nil
  elseif code == 207 then
    local row = br[r]
    c.cc = (br[r + 1] and br[r + 1][1] == row[1]) and (row[3] - 1) or row[3]; c.wantX = nil
  elseif ch and ch >= 32 and ch ~= 127 and not ctrl then
    if #table.concat(c.lines, "\n") < MAXB then bodyInsert(c, unicode.char(ch)) else c.err = "The email is at its size limit." end
    c.wantX = nil
  end
end

------------------------------------------------------------------ reading a conversation
openThread = function(g)
  if folder == "drafts" then
    local h = g.top
    local m = M.readMsg(h.k) or {}
    openCompose({ to = addrList(h.to), subj = m.subj or h.subj, body = m.body or "", th = m.th, re = m.re, draftKey = h.k, title = "Draft",
                  att = type(m.att) == "table" and m.att or nil })
    return
  end
  view, R.th, R.scroll, R.open, R.body = "read", g.th, 0, {}, {}
  local msgs = threadMsgs(g.th, folder == "trash")
  if folder == "trash" then
    local t = {}
    for _, h in ipairs(msgs) do if h.f == "trash" then t[#t + 1] = h end end
    msgs = t
  end
  table.sort(msgs, function(a, b) return (a.t or 0) < (b.t or 0) end)
  R.msgs = msgs
  local dirty = false
  for i, h in ipairs(msgs) do
    if i == #msgs or (h.f == "inbox" and not h.rd) then R.open[h.k] = true end
    if h.f == "inbox" and not h.rd then h.rd = true; dirty = true end
  end
  if dirty then saveIndex(); recount(); rebuild() end
  buildRead()
end

local function bodyOf(h)
  if not R.body[h.k] then
    local m = M.readMsg(h.k)
    R.body[h.k] = m or { body = "(This email's file is missing.)" }
  end
  return R.body[h.k]
end

local function reply(h, all)
  local m = bodyOf(h)
  local to = {}
  local function add(a) if a and a ~= me() then for _, x in ipairs(to) do if x == a then return end end; to[#to + 1] = a end end
  if h.from == me() then for _, a in ipairs(m.to or addrList(h.to)) do add(a) end else add(h.from) end
  if all then for _, a in ipairs(m.to or addrList(h.to)) do add(a) end end
  if #to == 0 then to = { me() } end
  local subj = h.subj:gsub("^[Rr][Ee]:%s*", "")
  local q = { "", "", "On " .. fullDate(h.t) .. " " .. (h.fn ~= "" and h.fn or nameOf(h.from)) .. " <" .. tostring(h.from) .. "> wrote:" }
  for _, l in ipairs(split(tostring(m.body or ""))) do q[#q + 1] = "> " .. l end
  openCompose({ to = to, subj = "Re: " .. subj, body = table.concat(q, "\n"), th = h.th, re = h.mid, focus = "body", title = "Reply" })
end
local function forward(h)
  local m = bodyOf(h)
  local subj = h.subj:gsub("^[Ff][Ww][Dd]?:%s*", "")
  local b = { "", "", "---------- Forwarded message ---------",
    "From: " .. (h.fn ~= "" and h.fn or nameOf(h.from)) .. " <" .. tostring(h.from) .. ">",
    "Date: " .. fullDate(h.t), "Subject: " .. h.subj, "To: " .. tostring(h.to), "", tostring(m.body or "") }
  openCompose({ subj = "Fwd: " .. subj, body = table.concat(b, "\n"), focus = "to", title = "Forward",
                att = type(m.att) == "table" and m.att or nil })
end

-- the conversation as a list of screen rows (built once, then scrolled)
buildRead = function()
  local L = {}
  local W2 = MW - 8
  local function row(segs, click, bgc) L[#L + 1] = { segs = segs or {}, click = click, bg = bgc } end
  local first = R.msgs[1]
  if not first then view = "list"; return end
  local label = FOLDER_NAME[first.f] or ""
  for _, h in ipairs(R.msgs) do if h.f == "inbox" then label = "Inbox" end end
  row({ { MX + 2, first.subj ~= "" and first.subj or "(no subject)", P.text }, { 0, " " .. label .. " ", P.dim, P.chip } })
  row()
  for i, h in ipairs(R.msgs) do
    local name = h.f == "sent" and "me" or (h.fn ~= "" and h.fn or nameOf(h.from or ""))
    local av = { MX + 2, " " .. initial(h.f == "sent" and A.playerName() or name) .. " ", P.white, avatarColor(h.from or "?") }
    local date = shortDate(h.t) .. (realTime(h.t) and ("  (" .. fullDate(h.t) .. ")") or "")
    local k = h.k
    if R.open[k] then
      row({ av, { MX + 6, name, P.text }, { 0, "  <" .. tostring(h.from) .. ">", P.dim }, { -1, date, P.dim } },
        i < #R.msgs and function() R.open[k] = nil; buildRead() end or nil)
      local to = {}
      for _, a in ipairs(addrList(h.to)) do to[#to + 1] = nameOf(a) end
      local segs = { { MX + 6, "to " .. table.concat(to, ", "), P.dim } }
      if h.f == "sent" then
        local wait = M.pendingFor(h.mid)
        if #wait == 0 then segs[#segs + 1] = { -1, "Delivered", P.green }
        else
          local w = {}
          for _, a in ipairs(wait) do w[#w + 1] = nameOf(a) end
          segs[#segs + 1] = { -1, "Waiting to reach " .. table.concat(w, ", ") .. " (their Lymanos is off)", P.orange }
        end
      end
      row(segs)
      row()
      for _, l in ipairs(split(tostring(bodyOf(h).body or ""))) do
        local col = l:find("^>") and P.dim or P.text
        for _, piece in ipairs(wrapLine(l, W2)) do row({ { MX + 6, piece, col } }) end
      end
      row()
      local atts = bodyOf(h).att
      if type(atts) == "table" and #atts > 0 then
        row({ { MX + 6, #atts .. (#atts == 1 and " attachment" or " attachments") .. "  -  click to download and open in Notepad", P.dim } })
        for _, a in ipairs(atts) do
          if type(a) == "table" and type(a.name) == "string" and type(a.data) == "string" then
            local att = a
            row({ { MX + 6, " " .. a.name .. " ", P.text, P.chip }, { 0, "  " .. fsize(#a.data), P.dim }, { 0, "     Download", P.blue } },
              function() openSavePicker(att) end)
          end
        end
        row()
      end
    else
      row({ av, { MX + 6, name, P.text }, { MX + 30, h.snip or "", P.dim }, { -1, shortDate(h.t), P.dim } },
        function() R.open[k] = true; buildRead() end, P.read)
    end
    row({ { MX + 1, string.rep("─", MW - 2), P.line } })
  end
  row()
  local last = R.msgs[#R.msgs]
  local many = #addrList(last.to) > 1
  local btns = { { "  Reply  ", function() reply(last, false) end } }
  if many then btns[#btns + 1] = { "  Reply all  ", function() reply(last, true) end } end
  btns[#btns + 1] = { "  Forward  ", function() forward(last) end }
  local x = MX + 6
  local top, midr, bot = {}, {}, {}
  local clicks = {}
  for _, b in ipairs(btns) do
    local w = ulen(b[1])
    top[#top + 1] = { x, G.tl .. string.rep("─", w) .. G.tr, P.dim }
    midr[#midr + 1] = { x, "│" .. b[1] .. "│", P.text }
    bot[#bot + 1] = { x, G.bl .. string.rep("─", w) .. G.br, P.dim }
    clicks[#clicks + 1] = { x, x + w + 1, b[2] }
    x = x + w + 4
  end
  local function btnClick(cx)
    for _, c in ipairs(clicks) do if cx >= c[1] and cx <= c[2] then c[3](); return end end
  end
  row(top, btnClick); row(midr, btnClick); row(bot, btnClick)
  R.lines = L
end

------------------------------------------------------------------ drawing
local function drawHeader()
  fill(X0, HY, WW - 2, 1, P.bg)
  local sx, sw = X1 - 43, 44
  local qs = query
  if qFocus then
    local s = qs .. "_"
    if ulen(s) > sw - 4 then s = usub(s, ulen(s) - sw + 5) end
    textW(sx, HY, sw, "  " .. s, P.text, P.nav)
  else
    textW(sx, HY, sw, "  " .. (qs ~= "" and qs or "Search mail"), qs ~= "" and P.text or P.dim, P.white)
  end
  if qs ~= "" then text(sx + sw - 3, HY, " x ", P.dim, P.card) end
  region(reg, sx, HY, sw - 3, 1, function() qFocus = true; draw() end)
  if qs ~= "" then
    region(reg, sx + sw - 3, HY, 3, 1, function()
      query, qFocus = "", false
      if folder == "search" then folder = "inbox" end
      view = "list"; rebuild(); draw()
    end)
  end
  text(MX, HY, " " .. initial(A.playerName()) .. " ", P.white, avatarColor(me()))
  textW(MX + 4, HY, 50, me(), P.dim, P.bg)
end

local function drawNav()
  local x, w = NX, MX - NX - 1
  fill(X0, HY, MX - X0, SY - HY, P.bg)
  A.button(reg, x, HY, w, "New Message", function() openCompose(); draw() end, true)
  text(x + 1, HY + 4, "MAILBOXES", P.dim, P.bg)
  local y = HY + 5
  local unread = M.unread()
  local drafts = 0
  for _, h in ipairs(idx) do if h.f == "drafts" then drafts = drafts + 1 end end
  for _, it in ipairs(NAV) do
    local key, label = it[1], it[2]
    local on = folder == key
    local b, f = on and P.blue or P.bg, on and P.white or P.text
    local n = (key == "inbox" and unread > 0 and tostring(unread)) or (key == "drafts" and drafts > 0 and tostring(drafts)) or ""
    textW(x, y, w, "  " .. label, f, b)
    if n ~= "" then textW(x + w - 7, y, 6, n, f, b, "right") end
    region(reg, x, y, w, 1, function()
      folder, view, R.th, lscroll, cur, checked = key, "list", nil, 0, nil, {}
      query, qFocus = "", false
      rebuild(); draw()
    end)
    y = y + 1
  end
  y = y + 1
  text(x + 1, y, "PEOPLE", P.dim, P.bg)
  y = y + 1
  local people = {}
  for addr, d in pairs(M.directory()) do if addr ~= me() then people[#people + 1] = { addr = addr, n = d.n or addr } end end
  table.sort(people, function(a, b) return a.n:lower() < b.n:lower() end)
  for _, p in ipairs(people) do
    if y > SY - 2 then break end
    local on = online(p.addr)
    text(x + 1, y, "●", on and P.green or P.line, P.bg)
    textW(x + 3, y, w - 4, p.n, P.text, P.bg)
    local addr = p.addr
    region(reg, x, y, w, 1, function() openCompose({ to = { addr } }); draw() end)
    y = y + 1
  end
  if #people == 0 and y <= SY - 2 then
    textW(x + 1, y, w - 1, "No one yet - other", P.dim, P.bg)
    textW(x + 1, y + 1, w - 1, "Lymanos users show", P.dim, P.bg)
    textW(x + 1, y + 2, w - 1, "up here by themselves.", P.dim, P.bg)
  end
end

local function tool(x, label, fn, col)
  if ulen(label) > 1 then label = " " .. label .. " " end       -- a little gray button
  text(x, TY, label, col or P.text, ulen(label) > 1 and P.chip or P.card)
  region(reg, x, TY, ulen(label), 1, fn)
  return x + ulen(label) + 1
end

local function drawListRows()
  for i = 1, LROWS do
    local y = LY + i - 1
    local gi = lscroll + i
    local g = rows[gi]
    if not g then fill(MX, y, MW, 1, i % 2 == 0 and P.read or P.card)
    else
      local h = g.top
      local b = checked[g.th] and P.sel or ((cur == gi) and P.nav) or (i % 2 == 0 and P.read or P.card)
      local fc = g.unread and P.text or P.dim
      fill(MX, y, MW, 1, b)
      text(MX + 1, y, checked[g.th] and G.chk or G.unchk, P.dim, b)
      text(MX + 3, y, g.star and G.star or G.unstar, g.star and P.star or P.line, b)
      if g.unread then text(MX + 5, y, "●", P.dot, b) end        -- not read yet
      local who = g.who .. (g.count > 1 and (" " .. g.count) or "")
      textW(MX + 7, y, 21, who, g.unread and P.text or P.dim, b)
      local dw = 10
      local subj = (h.f == "drafts" and "[Draft] " or "") .. (h.subj ~= "" and h.subj or "(no subject)")
      local sw = MW - 6 - 23 - dw - 2
      local hasAtt = false
      for _, hh in ipairs(g.list) do if hh.att then hasAtt = true end end
      if hasAtt then sw = sw - 7; text(X1 - dw - 7, y, " file ", P.text, P.chip) end
      local s = subj
      if ulen(s) < sw then
        local rest = " - " .. (h.snip or "")
        text(MX + 29, y, s, P.text, b)
        textW(MX + 29 + ulen(s), y, sw - ulen(s), rest, P.dim, b)
      else textW(MX + 29, y, sw, s, P.text, b) end
      textW(X1 - dw, y, dw - 1, shortDate(h.t), fc, b, "right")
      local th = g.th
      region(reg, MX, y, 2, 1, function() checked[th] = not checked[th] or nil; drawMain() end)
      region(reg, MX + 2, y, 3, 1, function() toggleStar(g); drawMain() end)
      region(reg, MX + 5, y, MW - 5, 1, function() cur = gi; openThread(g); draw() end)
    end
  end
  if #rows == 0 then
    local msg = (folder == "inbox" and "Your Inbox is empty.") or (folder == "search" and ("No emails match \"" .. query .. "\"."))
      or ("No conversations in " .. (FOLDER_NAME[folder] or folder) .. ".")
    textW(MX, LY + 3, MW, msg, P.dim, P.card, "center")
    if folder == "inbox" then textW(MX, LY + 5, MW, "Email from other Lymanos users lands here, even while Email is closed.", P.dim, P.card, "center") end
  end
end

local function drawToolbar()
  fill(MX, TY, MW, 2, P.card)
  text(MX, TY + 1, string.rep("─", MW), P.line, P.card)
  local x = MX + 1
  if view == "read" then
    x = tool(x, G.back .. " Back", function() view, R.th = "list", nil; rebuild(); draw() end, P.blue)
    if folder == "trash" then
      x = tool(x, "Move to Inbox", function() act("inbox"); draw() end)
      x = tool(x, "Delete forever", function() act("forever"); draw() end, P.red)
    else
      local inInbox = false
      for _, h in ipairs(R.msgs) do if h.f == "inbox" then inInbox = true end end
      if inInbox then x = tool(x, "Archive", function() act("archive"); draw() end)
      else x = tool(x, "Move to Inbox", function() act("inbox"); draw() end) end
      x = tool(x, "Delete", function() act("delete"); draw() end)
      x = tool(x, "Mark unread", function() act("unread"); draw() end)
    end
    local n = #R.lines
    local shown = LROWS
    if n > shown then
      textW(X1 - 24, TY, 24, string.format("%d-%d of %d lines", R.scroll + 1, min(n, R.scroll + shown), n), P.dim, P.card, "right")
    end
    return
  end
  local all = #rows > 0
  for _, g in ipairs(rows) do if not checked[g.th] then all = false end end
  x = tool(x, all and G.chk or G.unchk, function()
    if all then checked = {} else for _, g in ipairs(rows) do checked[g.th] = true end end
    drawMain()
  end, P.dim)
  x = tool(x, "Refresh", function() loadIndex(); rebuild(); status = "Refreshed."; draw() end, P.dim)
  local any = next(checked) ~= nil
  if any then
    if folder == "trash" then
      x = tool(x, "Move to Inbox", function() act("inbox"); draw() end)
      x = tool(x, "Delete forever", function() act("forever"); draw() end, P.red)
    elseif folder == "drafts" then
      x = tool(x, "Discard drafts", function() act("delete"); draw() end, P.red)
    else
      if folder == "inbox" then x = tool(x, "Archive", function() act("archive"); draw() end)
      elseif folder == "all" or folder == "search" or folder == "starred" then x = tool(x, "Move to Inbox", function() act("inbox"); draw() end) end
      x = tool(x, "Delete", function() act("delete"); draw() end)
      x = tool(x, "Mark read", function() act("read"); draw() end)
      x = tool(x, "Mark unread", function() act("unread"); draw() end)
    end
  elseif folder == "trash" and #rows > 0 then
    text(x, TY, "Emails in Trash are deleted after 30 days.", P.dim, P.card)
  end
  local n = #rows
  local range = n == 0 and "" or string.format("%d-%d of %d", lscroll + 1, min(n, lscroll + LROWS), n)
  textW(X1 - 22, TY, 16, range, P.dim, P.card, "right")
  text(X1 - 5, TY, G.prev, lscroll > 0 and P.text or P.line, P.card)
  text(X1 - 2, TY, G.next, lscroll + LROWS < n and P.text or P.line, P.card)
  region(reg, X1 - 6, TY, 3, 1, function() lscroll = max(0, lscroll - LROWS); drawMain() end)
  region(reg, X1 - 3, TY, 3, 1, function() lscroll = min(max(0, n - LROWS), lscroll + LROWS); drawMain() end)
end

local function drawRead()
  local L = R.lines
  R.scroll = max(0, min(R.scroll, max(0, #L - LROWS)))
  for i = 1, LROWS do
    local y = LY + i - 1
    local ln = L[R.scroll + i]
    local b = (ln and ln.bg) or P.card
    fill(MX, y, MW, 1, b)
    if ln then
      local px = nil
      for _, sg in ipairs(ln.segs) do
        local x = sg[1]
        if x == 0 then x = px or MX + 2 end
        if x == -1 then x = X1 - ulen(sg[2]) - 1 end
        local room = X1 - x
        if room > 0 then
          local s = sg[2]
          if ulen(s) > room then s = usub(s, 1, room) end
          text(x, y, s, sg[3], sg[4] or b)
          px = x + ulen(s)
        end
      end
      if ln.click then local fn = ln.click; region(reg, MX, y, MW, 1, function(cx) fn(cx); draw() end) end
    end
  end
end

local function drawStatus()
  fill(X0, SY, WW - 2, 1, K.face)
  local waiting = M.pendingCount()
  local left = status or (me() .. "   ·   " .. #idx .. (#idx == 1 and " email" or " emails") .. "   ·   mailbox " .. fsize(boxBytes))
  textW(X0 + 1, SY, WW - 40, left, status and K.navy or K.sh2, K.face)
  local right = waiting > 0 and (waiting .. " waiting to send") or "Everything sent"
  textW(X1 - 34, SY, 34, right, waiting > 0 and P.orange or K.sh2, K.face, "right")
end

drawMain = function()
  reg = {}
  drawHeader(); drawNav(); drawToolbar()
  if view == "read" then drawRead() else drawListRows() end
  drawStatus()
  drawCompose()
  drawPicker()
end

drawCompose = function()
  creg = {}
  local c = compose
  if not c then return end
  if c.min then
    local w = 40
    local x = X1 - w
    fill(x, SY - 1, w, 1, P.bar)
    text(x + 1, SY - 1, "●", 0xFF4940, P.bar)
    textW(x + 4, SY - 1, w - 6, c.title .. "  -  click to go on writing", P.text, P.bar)
    region(creg, x + 3, SY - 1, w - 3, 1, function() c.min = false; draw() end)
    region(creg, x, SY - 1, 3, 1, function() closeCompose(true); draw() end)
    return
  end
  local x0, y0 = CX, CY
  textW(x0, y0, CW, c.title, P.text, P.bar, "center")
  text(x0 + 2, y0, "●", 0xFF4940, P.bar)                -- close (keeps a draft)
  text(x0 + 4, y0, "●", 0xFFB640, P.bar)                -- to the bottom of the window
  region(creg, x0 + 4, y0, 2, 1, function() c.min = true; draw() end)
  region(creg, x0, y0, 4, 1, function() closeCompose(true); draw() end)
  fill(x0, y0 + 1, CW, CH - 1, P.card)
  -- left / right edges so the window stands out from the list behind it
  for yy = y0 + 1, y0 + CH - 1 do text(x0, yy, "│", P.line, P.card); text(x0 + CW - 1, yy, "│", P.line, P.card) end
  text(x0, y0 + CH - 1, "└" .. string.rep("─", CW - 2) .. "┘", P.line, P.card)
  -- To
  local y = y0 + 1
  text(x0 + 2, y, "To", P.dim, P.card)
  local x = x0 + 5
  local limit = x0 + CW - 3
  local hidden = 0
  for i, a in ipairs(c.to) do
    local label = " " .. nameOf(a) .. " x "
    if x + ulen(label) > limit - 12 then hidden = hidden + 1
    else
      text(x, y, label, P.text, P.chip)
      local idx2 = i
      region(creg, x, y, ulen(label), 1, function() table.remove(c.to, idx2); c.focus = "to"; drawCompose() end)
      x = x + ulen(label) + 1
    end
  end
  if hidden > 0 then text(x, y, "+" .. hidden, P.dim, P.card); x = x + #tostring(hidden) + 2 end
  local tt = c.toText .. (c.focus == "to" and "_" or "")
  textW(x, y, max(1, limit - x), tt, P.text, P.card)
  region(creg, x0 + 1, y, CW - 2, 1, function() c.focus = "to"; drawCompose() end)
  text(x0 + 1, y + 1, string.rep("─", CW - 2), P.line, P.card)
  -- Subject
  y = y + 2
  if c.subj == "" and c.focus ~= "subj" then textW(x0 + 2, y, CW - 4, "Subject", P.dim, P.card)
  else
    local s = c.subj .. (c.focus == "subj" and "_" or "")
    if ulen(s) > CW - 4 then s = usub(s, ulen(s) - CW + 5) end
    textW(x0 + 2, y, CW - 4, s, P.text, P.card)
  end
  region(creg, x0 + 1, y, CW - 2, 1, function() c.focus = "subj"; drawCompose() end)
  text(x0 + 1, y + 1, string.rep("─", CW - 2), P.line, P.card)
  -- body
  local by, bh = y + 2, CH - 9 - (#c.att > 0 and 1 or 0)
  local br = bodyRows(c)
  local r = cursorRow(c, br)
  if r <= c.scroll then c.scroll = r - 1 end
  if r > c.scroll + bh then c.scroll = r - bh end
  for i = 1, bh do
    local row = br[c.scroll + i]
    local yy = by + i - 1
    if row then
      local s = usub(c.lines[row[1]], row[2] + 1, row[3])
      local col = s:find("^>") and P.dim or P.text
      textW(x0 + 2, yy, CW - 4, s, col, P.card)
      if c.focus == "body" and c.scroll + i == r then
        local cx = c.cc - row[2]
        local ch = usub(c.lines[c.cl], c.cc + 1, c.cc + 1)
        text(x0 + 2 + cx, yy, ch == "" and " " or ch, P.white, P.text)
      end
    end
  end
  if #c.lines == 1 and c.lines[1] == "" and c.focus ~= "body" then text(x0 + 2, by, "Write your message...", P.dim, P.card) end
  region(creg, x0 + 1, by, CW - 2, bh, function(px, py)
    c.focus = "body"
    local row = br[c.scroll + (py - by) + 1]
    if row then
      local lim = (br[c.scroll + (py - by) + 2] and br[c.scroll + (py - by) + 2][1] == row[1]) and row[3] - 1 or row[3]
      c.cl, c.cc = row[1], max(row[2], min(lim, row[2] + px - (x0 + 2)))
    else c.cl = #c.lines; c.cc = ulen(c.lines[c.cl]) end
    c.wantX = nil
    drawCompose()
  end)
  -- attached files (click one to take it off)
  if #c.att > 0 then
    local ay, ax = by + bh, x0 + 2
    fill(x0 + 1, ay, CW - 2, 1, P.card)
    for i, a in ipairs(c.att) do
      local label = " " .. a.name .. "  " .. fsize(#a.data) .. "  x "
      if ax + ulen(label) > x0 + CW - 3 then text(ax, ay, "...", P.dim, P.card); break end
      text(ax, ay, label, P.text, P.chip)
      local idx3 = i
      region(creg, ax, ay, ulen(label), 1, function() table.remove(c.att, idx3); drawCompose() end)
      ax = ax + ulen(label) + 1
    end
  end
  -- bottom bar
  local yb = y0 + CH - 4
  fill(x0 + 1, yb, CW - 2, 3, K.face)
  A.button(creg, x0 + 2, yb, 12, "Send", function() sendCompose(); draw() end, true)
  A.button(creg, x0 + 15, yb, 16, "Attach File", function() openAttachPicker(); draw() end)
  if c.err then textW(x0 + 33, yb + 1, CW - 47, c.err, P.red, K.face)
  else textW(x0 + 33, yb + 1, CW - 47, "Ctrl+Enter sends", P.dim, K.face) end
  A.button(creg, x0 + CW - 14, yb, 12, "Discard", function() discardCompose(); draw() end)
  -- recipient suggestions under the To box
  if c.focus == "to" and #c.sug > 0 then
    local sx, sy, sw = x0 + 5, y0 + 2, CW - 10
    for i, s in ipairs(c.sug) do
      local on = i == c.sugSel
      local b = on and P.nav or P.card
      fill(sx, sy + i - 1, sw, 1, b)
      text(sx + 1, sy + i - 1, "●", online(s.addr) and P.green or P.line, b)
      textW(sx + 3, sy + i - 1, 24, s.name, P.text, b)
      textW(sx + 28, sy + i - 1, sw - 29, s.addr, P.dim, b)
      local a = s.addr
      region(creg, sx, sy + i - 1, sw, 1, function() c.toText = a; commitTo(c); drawCompose() end)
    end
    text(sx, sy + #c.sug, "└" .. string.rep("─", sw - 2) .. "┘", P.line, P.card)
  end
end

------------------------------------------------------------------ attach / download a file
-- one small dialog for both: pick a file to attach, or pick the drive a
-- downloaded attachment goes to (its Documents folder, like Notepad)
local picker = nil
local preg = {}
local DRV = {}
local function scanDrives()
  local info = {}
  pcall(function() info = computer.getDeviceInfo() or {} end)
  local byAddr, list = {}, {}
  for proxy, path in filesystem.mounts() do
    local a = proxy.address
    local ok, t = pcall(A.component.type, a)
    if ok and t == "filesystem" then
      local d = byAddr[a]
      if not d then d = { address = a, proxy = proxy, paths = {} }; byAddr[a] = d; list[#list + 1] = d end
      d.paths[#d.paths + 1] = path
    end
  end
  DRV = {}
  for _, d in ipairs(list) do
    local ro, label = false, nil
    pcall(function() ro = d.proxy.isReadOnly() end)
    pcall(function() label = d.proxy.getLabel() end)
    local tmp, root, mnt = label == "tmpfs", nil, nil
    for _, pth in ipairs(d.paths) do
      local q = pth:gsub("/$", "")
      if q == "/tmp" then tmp = true end
      if q == "" then root = "/" end
      if q:find("^/mnt/") then mnt = q .. "/" end
    end
    if not ro and not tmp then
      d.root = root or mnt or (d.paths[1]:gsub("/$", "") .. "/")
      d.main = d.root == "/"
      d.docs = d.main and "/home/Documents/" or (d.root .. "Documents/")
      local inf = info[d.address] or {}
      d.raid = (tostring(inf.description or "") .. " " .. tostring(inf.product or "")):lower():find("raid") ~= nil
      d.name = (label and label ~= "") and label or (d.main and "Main drive" or ("Drive " .. d.address:sub(1, 3)))
      local okT, total = pcall(d.proxy.spaceTotal)
      local okU, used = pcall(d.proxy.spaceUsed)
      d.total, d.free = okT and total or 0, max(0, (okT and total or 0) - (okU and used or 0))
      DRV[#DRV + 1] = d
    end
  end
  table.sort(DRV, function(a, b) if a.main ~= b.main then return a.main end return a.root < b.root end)
end
local function isRoot(dir)
  if dir == "/" then return true end
  for _, d in ipairs(DRV) do if d.root == dir then return true end end
  return false
end
local function pickLoad(p)
  p.ents, p.scroll, p.err = {}, 0, nil
  local dirs, files = {}, {}
  local ok, it = pcall(filesystem.list, p.dir)
  if ok and it then
    for name in it do
      if name:sub(-1) == "/" then dirs[#dirs + 1] = name:sub(1, -2)
      elseif not name:find("%.tmp$") then files[#files + 1] = name end
    end
  end
  local function cmp(a, b) return a:lower() < b:lower() end
  table.sort(dirs, cmp); table.sort(files, cmp)
  if not isRoot(p.dir) then p.ents[1] = { name = "..", up = true, dir = true } end
  for _, n in ipairs(dirs) do p.ents[#p.ents + 1] = { name = n, dir = true } end
  for _, n in ipairs(files) do p.ents[#p.ents + 1] = { name = n, size = filesystem.size(p.dir .. n) or 0 } end
end

openAttachPicker = function()
  if not compose then return end
  scanDrives()
  local start = filesystem.isDirectory("/home/Documents/") and "/home/Documents/" or "/home/"
  picker = { mode = "attach", dir = start }
  pickLoad(picker)
end
openSavePicker = function(att)
  scanDrives()
  picker = { mode = "save", att = att }
end

local function attachFile(path, name)
  local p, c = picker, compose
  local size = filesystem.size(path) or 0
  local total = size
  for _, a in ipairs(c.att) do total = total + #a.data end
  if total > ATTB then p.err = "Too big: attachments can be " .. fsize(ATTB) .. " in all (this file is " .. fsize(size) .. ")."; return end
  if computer.freeMemory() < size * 2 + 65536 then p.err = "Not enough free memory to attach " .. name .. "."; return end
  local f = io.open(path, "r")
  if not f then p.err = "Couldn't read " .. name .. "."; return end
  local data = f:read("*a") or ""
  f:close()
  c.att[#c.att + 1] = { name = name, data = data }
  picker = nil
end

local function saveAttachment(d)
  local p = picker
  local att = p.att
  if d.free < #att.data + 1024 then p.err = d.name .. " doesn't have room for it."; return end
  if not filesystem.exists(d.docs) then filesystem.makeDirectory(d.docs) end
  local base, ext = att.name:match("^(.-)(%.[^.]*)$")
  if not base or base == "" then base, ext = att.name, "" end
  local path, n = d.docs .. att.name, 1
  while filesystem.exists(path) do path = d.docs .. base .. " (" .. n .. ")" .. ext; n = n + 1 end
  local f = io.open(path, "w")
  if not f then p.err = "Couldn't write to " .. d.name .. "."; return end
  f:write(att.data)
  f:close()
  p.saved = path
end

drawPicker = function()
  preg = {}
  local p = picker
  if not p then return end
  local x0, y0, w = WX + floor((WW - 100) / 2), WY + 5, 100
  local h = p.mode == "attach" and 32 or (12 + #DRV * 2)
  A.sheet(x0, y0, w, h, p.mode == "attach" and "Attach a File" or ("Download " .. p.att.name), preg, function() picker = nil; draw() end)
  if p.mode == "attach" then
    text(x0 + 3, y0 + 3, "Drives", K.sh, K.face)
    local y = y0 + 4
    for _, d in ipairs(DRV) do
      if y + 1 > y0 + h - 3 then break end
      local on = p.dir:sub(1, #d.root) == d.root and (d.main or p.dir ~= "/")
      local fc, bc = on and K.white or K.black, on and K.navy or K.face
      textW(x0 + 2, y, 28, " " .. d.name .. (d.raid and "  [RAID]" or ""), fc, bc)
      textW(x0 + 2, y + 1, 28, "   " .. fsize(d.free) .. " free", on and K.white or K.sh, bc)
      region(preg, x0 + 2, y, 28, 2, function()
        p.dir = filesystem.isDirectory(d.docs) and d.docs or d.root
        pickLoad(p); drawPicker()
      end)
      y = y + 3
    end
    local lx, lw, rows = x0 + 32, w - 34, h - 10
    textW(lx, y0 + 3, lw, "Look in: " .. p.dir, K.black, K.face)
    A.bevel(lx, y0 + 4, lw, rows + 2, "sunken", K.face, K.white)
    for i = 1, rows do
      local e = p.ents[p.scroll + i]
      local ry = y0 + 4 + i
      if e then
        local isTxt = not e.dir and e.name:lower():find("%.txt$")
        textW(lx + 1, ry, lw - 14, (e.dir and " > " or "   ") .. e.name .. ((e.dir and not e.up) and "/" or ""),
          e.dir and K.navy or (isTxt and K.black or K.sh), K.white)
        if e.size then textW(lx + lw - 13, ry, 11, fsize(e.size), K.sh, K.white, "right") end
        region(preg, lx + 1, ry, lw - 2, 1, function()
          if e.up then p.dir = p.dir:gsub("[^/]+/$", ""); pickLoad(p)
          elseif e.dir then p.dir = p.dir .. e.name .. "/"; pickLoad(p)
          else attachFile(p.dir .. e.name, e.name) end
          draw()
        end)
      end
    end
    if #p.ents == 0 then textW(lx + 1, y0 + 6, lw - 2, "(empty folder)", K.sh, K.white, "center") end
    textW(lx, y0 + h - 4, lw - 16, p.err or ("Click a file to attach it (up to " .. fsize(ATTB) .. " in all). Notepad saves in Documents."),
      p.err and K.red or K.sh, K.face)
    A.button(preg, x0 + w - 16, y0 + h - 4, 14, "Cancel", function() picker = nil; draw() end)
    return
  end
  -- download: which drive?
  local x = x0 + 3
  if p.saved then
    text(x, y0 + 3, "Saved to:", K.black, K.face)
    textW(x, y0 + 4, w - 6, p.saved, K.navy, K.face)
    text(x, y0 + 6, "You can find it in Notepad under All documents.", K.sh, K.face)
    A.button(preg, x0 + w - 48, y0 + h - 4, 24, "Open in Notepad", function()
      local path = p.saved
      picker = nil
      if A.openInNotepad then A.openInNotepad(path) else draw() end
    end)
    A.button(preg, x0 + w - 22, y0 + h - 4, 14, "Close", function() picker = nil; draw() end)
    return
  end
  text(x, y0 + 3, p.att.name .. "  (" .. fsize(#p.att.data) .. ")  - save it in the Documents folder on:", K.black, K.face)
  for i, d in ipairs(DRV) do
    local ry = y0 + 4 + (i - 1) * 2
    fill(x, ry, w - 6, 2, K.face)
    text(x + 1, ry, "> " .. d.name .. (d.raid and "  [RAID]" or ""), K.navy, K.face)
    text(x + 36, ry, fsize(d.free) .. " free", K.black, K.face)
    text(x + 3, ry + 1, d.docs, K.sh, K.face)
    region(preg, x, ry, w - 6, 2, function() saveAttachment(d); draw() end)
  end
  if #DRV == 0 then text(x, y0 + 5, "There is no drive that can be written to.", K.red, K.face) end
  if p.err then textW(x, y0 + h - 3, w - 26, p.err, K.red, K.face) end
  A.button(preg, x0 + w - 16, y0 + h - 4, 14, "Cancel", function() picker = nil; draw() end)
end

draw = function()
  local unread = M.unread()
  A.frame((FOLDER_NAME[folder] or "Email") .. (unread > 0 and (" (" .. unread .. " new)") or "") .. "  -  " .. me())
  drawMain()
end

------------------------------------------------------------------ input
local function listKey(ch, code)
  local ctrl = kb.isControlDown()
  local c = ch and ch > 0 and ch < 128 and string.char(ch) or ""
  if view == "read" then
    local h = R.msgs[#R.msgs]
    if code == 200 then R.scroll = R.scroll - 1
    elseif code == 208 then R.scroll = R.scroll + 1
    elseif code == 201 then R.scroll = R.scroll - (LROWS - 2)
    elseif code == 209 then R.scroll = R.scroll + (LROWS - 2)
    elseif code == 1 or c == "u" or code == 14 then view, R.th = "list", nil; rebuild()
    elseif c == "r" and h then reply(h, false)
    elseif c == "a" and h then reply(h, true)
    elseif c == "f" and h then forward(h)
    elseif c == "e" then act(folder == "inbox" and "archive" or "inbox")
    elseif c == "#" or code == 211 then act("delete")
    elseif c == "c" then openCompose() else return end
    draw()
    return
  end
  local n = #rows
  if code == 200 or c == "k" then cur = max(1, (cur or 2) - 1)
  elseif code == 208 or c == "j" then cur = min(n, (cur or 0) + 1)
  elseif (code == 28 or code == 156 or c == "o") and cur and rows[cur] then openThread(rows[cur])
  elseif c == "x" and cur and rows[cur] then local th = rows[cur].th; checked[th] = not checked[th] or nil
  elseif c == "s" and cur and rows[cur] then toggleStar(rows[cur])
  elseif (c == "e" or c == "#" or code == 211) and cur and rows[cur] then
    if not next(checked) then checked[rows[cur].th] = true end
    act((c == "e") and (folder == "inbox" and "archive" or "inbox") or (folder == "trash" and "forever" or "delete"))
  elseif c == "c" then openCompose()
  elseif c == "/" then qFocus = true
  elseif ctrl and code == 30 then for _, g in ipairs(rows) do checked[g.th] = true end
  elseif code == 1 then checked = {}
  else return end
  if cur then
    if cur <= lscroll then lscroll = cur - 1 end
    if cur > lscroll + LROWS then lscroll = cur - LROWS end
  end
  draw()
end

local function searchKey(ch, code)
  if code == 1 then query, qFocus = "", false; if folder == "search" then folder = "inbox" end
  elseif code == 28 or code == 156 then qFocus = false
  elseif code == 14 then query = usub(query, 1, max(0, ulen(query) - 1))
  elseif ch and ch >= 32 and ch ~= 127 and ulen(query) < 40 then query = query .. unicode.char(ch)
  else return end
  if query ~= "" then folder = "search" elseif folder == "search" then folder = "inbox" end
  view, R.th, lscroll, cur, checked = "list", nil, 0, nil, {}
  rebuild(); draw()
end

------------------------------------------------------------------ public
local api = {}
function api.draw() draw() end
function api.opened()
  loadIndex()
  rebuild()
end
function api.touch(x, y, btn)
  local inside = x >= WX and x < WX + WW and y >= WY and y < WY + WH
  if not inside then return false end
  if picker then hitList(preg, x, y); return true end
  if compose then
    if hitList(creg, x, y) then return true end
    local inC = compose.min and (y == SY - 1 and x >= X1 - 40) or (not compose.min and x >= CX and x < CX + CW and y >= CY and y < CY + CH)
    if inC then return true end
  end
  local wasQ = qFocus
  qFocus = false
  if not hitList(reg, x, y) and wasQ then draw() end
  return true
end
function api.drag() end
function api.drop() end
function api.scroll(x, y, dir)
  if picker then
    if picker.ents then picker.scroll = max(0, min(max(0, #picker.ents - 22), picker.scroll - dir * 3)); drawPicker() end
    return
  end
  if compose and not compose.min and x >= CX and x < CX + CW and y >= CY and y < CY + CH then
    compose.scroll = max(0, compose.scroll - dir * 3); drawCompose(); return
  end
  if view == "read" then R.scroll = R.scroll - dir * 3; drawMain(); return end
  if x >= MX then lscroll = max(0, min(max(0, #rows - LROWS), lscroll - dir * 3)); drawMain() end
end
function api.key(ch, code)
  if picker then
    if code == 1 then picker = nil; draw() end
    return
  end
  if compose and not compose.min then
    local r = composeKey(ch, code)
    if r == "all" or not compose then draw() else drawCompose() end
    return
  end
  if qFocus then searchKey(ch, code); return end
  status = nil
  listKey(ch, code)
end
function api.clipboard(s)
  if type(s) ~= "string" or s == "" then return end
  s = s:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\t", "    ")
  if compose and not compose.min then
    local c = compose
    if c.focus == "body" then
      if #table.concat(c.lines, "\n") + #s > MAXB then c.err = "That's too much text for one email." else bodyInsert(c, s) end
    elseif c.focus == "subj" then c.subj = usub(c.subj .. oneLine(s), 1, 140)
    else c.toText = c.toText .. trim(oneLine(s)); c.sug, c.sugSel = dirMatches(c.toText), 1 end
    drawCompose()
  elseif qFocus then query = usub(query .. oneLine(s), 1, 40); folder = "search"; rebuild(); draw() end
end
-- told by lymanos.lua: "new" (arrived), "sent", "ack" (reached someone)
function api.onMail(what, h)
  if what == "new" or what == "sent" then addH(h); recount() end
  if view == "read" and R.th and h and (h.th == R.th) and what ~= "ack" then
    -- a new message in the conversation that's open: show it
    local g = { th = R.th }
    openThread(g)
  elseif view == "read" and what == "ack" then buildRead() end
  rebuild()
end
function api.menus()
  local function free(fn) return function() if picker then return { { "Close", function() picker = nil end } } end return fn() end end
  local function goTo(key) return function()
    folder, view, R.th, lscroll, cur, checked = key, "list", nil, 0, nil, {}
    query, qFocus = "", false
    rebuild()
  end end
  local boxes = {}
  for i, it in ipairs(NAV) do boxes[i] = { (folder == it[1] and "● " or "  ") .. it[2], goTo(it[1]) } end
  return {
    { "Email", free(function() return {
        { "New Message", function() openCompose() end },
        { "Check for New Email", function() loadIndex(); rebuild(); status = "Refreshed." end },
        { "-" },
        { "Close Email", function() closeCompose(true); A.close() end } } end) },
    { "Mailbox", free(function() return boxes end) },
  }
end
function api.requestClose() closeCompose(true); A.close() end      -- a half-written email stays in Drafts
-- the window became bigger or smaller (full screen)
function api.resize()
  picker = nil
  place()
  rebuild()
  if view == "read" then buildRead() end
end
function api.unsaved() return compose ~= nil and hasContent(compose) end
function api.emergency() if compose then saveDraft(compose) end end
function api.compose(addr) openCompose({ to = addr and { addr } or nil }) end
return api
end
