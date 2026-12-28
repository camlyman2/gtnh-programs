--[[
  lymchess.lua  -  Lymanos Chess: play against an engine that thinks on
  several OpenComputers servers at once.

  One file, several ways to run it:
    lymchess            HEAD server: the game on its screen. It sends the
                        thinking to the worker servers and plays their answer.
    lymchess worker     THINKING server: waits for work from the head (and
                        from the Lymanos Arcade), searches the moves it is
                        given, sends back scores.
    lymchess bench      speed test for this computer (positions per second)
    lymchess install    start "lymchess worker" when this server boots
  The Lymanos Arcade also loads this file (from /home/lymchess.lua) to run
  the same game in its game room - copy it to the Arcade computer too.

  Network: a thinking server listens on every network card it has and
  answers through the card the request came in on. Give the thinking
  servers a wireless card (next to the wired one in the rack) and both the
  head (wired) and the Arcade (wireless) can use them - at the same time.

  Setup (4 servers, e.g. in one Server Rack):
    * every server: a network card (wired or wireless). In a rack, connect
      every server's network card to the same side of the rack (one no block
      touches) so they talk inside the rack.
    * best: CPUs set to Lua 5.3 (shift + right-click the CPU), as much RAM
      as fits - the engine uses free RAM to remember positions.
    * copy lymchess.lua to /home on all four.
    * on each thinking server run "lymchess worker" (see the end of this
      comment for starting it automatically), then run "lymchess" on the head.
    The head finds the thinking servers by itself (port 4060) and shows them
    at the top right. With no thinking server online the head thinks alone.

  IMPORTANT: the head, the Arcade and every thinking server need the same
  version of this file. One with an older version is not used, and the top
  line of the game says so.

  How the work is split: the head lists every legal move and hands them out
  one at a time. Each thinking server looks at its move as far ahead as the
  time allows and answers "this move is worth X". The first (most likely)
  move is searched first to get a score to beat; the others are then only
  checked against that score, which is much faster. Search depth goes up
  one step at a time until the time for the move runs out. While you think,
  the thinking servers already work on the answer to the move they expect
  from you (CONFIG.PONDER); play that move and the engine is ahead.

  Start a thinking server automatically: on that server run
      lymchess install
  (adds "lymchess worker" to /home/.shrc, so it starts when the server boots).

  Files: /home/lymchess_game.dat (the game in progress, on the head)
  Exit: the Quit button or Ctrl+C.
]]

local ARGS = { ... }
local PROTO = 2                -- version of the messages between head and thinking servers
local MODE = tostring(ARGS[1] or ""):lower()

local CONFIG = {
  PORT = 4060,                 -- the same on the head and every thinking server
  LEVEL = 4,                   -- starting level (1-6), changed in the game
  SAVE_FILE = "/home/lymchess_game.dat",
  WORKER_RAM = 0.55,           -- part of a thinking server's free RAM used to remember positions
  HEAD_RAM = 0.25,             -- the same for the head (used when it thinks alone)
  WORKER_TIMEOUT = 8,          -- seconds without a word from a busy thinking server = gone
  BOOK = true,                 -- play known opening moves instantly
  PONDER = true,               -- think ahead on the thinking servers while it's the player's turn (Medium and up)
  PONDER_MAX = 60,             -- ... for at most this many seconds a turn (then the servers rest)
}

-- levels: name, seconds per move, deepest search, randomness (centipawns)
local LEVELS = {
  { "Beginner", 1, 1, 150 },
  { "Easy", 2, 2, 60 },
  { "Medium", 4, 5, 0 },
  { "Hard", 8, 64, 0 },
  { "Expert", 15, 64, 0 },
  { "Maximum", 30, 64, 0 },
}

local component     = require("component")
local computer      = require("computer")
local event         = require("event")
local serialization = require("serialization")
local unicode       = require("unicode")


---------------------------------------------------------------- ENGINE
-- Board: 120 squares (10 x 12). The 8x8 board sits inside a border of
-- "off board" squares, so moves running off the edge stop by themselves.
--   a8 = 21 ... h8 = 28,   a1 = 91 ... h1 = 98
-- Pieces: 0 empty, 7 off board, white 1-6 (P N B R Q K), black 9-14.
-- Move = from + to*128 + promotion*16384 + kind*131072
--   kind 1 en passant, 2 castling, 3 pawn double step
-- Plain Lua 5.2 / 5.3 arithmetic only (no bit operators), so any CPU works.
local floor, max, min, abs = math.floor, math.max, math.min, math.abs

local B = {}
local side, ep, cast, half = 0, 0, 0, 0
local hash, mg, eg, phase = 0, 0, 0, 0
local kingSq = { [0] = 95, [1] = 25 }
local cnt = {}
for p = 0, 15 do cnt[p] = 0 end
local hist, hp = {}, 0                  -- position hashes: the game so far + the search line
local TWO48 = 2 ^ 48

local SQ64, IDX = {}, {}
for i = 0, 63 do
  local m = 21 + floor(i / 8) * 10 + i % 8
  SQ64[i + 1] = m
  IDX[m] = i
end
local function sqName(m)
  local i = IDX[m]
  return string.char(97 + i % 8) .. tostring(8 - floor(i / 8))
end
local function sqFrom(name)
  local f, r = name:byte(1) - 97, tonumber(name:sub(2, 2))
  if not r or f < 0 or f > 7 or r < 1 or r > 8 then return nil end
  return 21 + (8 - r) * 10 + f
end

-- same "random" keys on every computer (fixed seed), so hashes match everywhere
local seed = 20251209
local function rnd() seed = (seed * 16807) % 2147483647; return seed end
local function key() return (rnd() % 131071) * 2147483648 + rnd() end     -- below 2^48
local ZP, ZC, ZE = {}, {}, {}
for p = 1, 14 do for s = 21, 98 do ZP[p * 128 + s] = key() end end
local ZS = key()
for c = 0, 15 do ZC[c] = key() end
for s = 0, 119 do ZE[s] = key() end

-- castling rights: 1 white short, 2 white long, 4 black short, 8 black long
local ANDT = {}
for a = 0, 15 do for b = 0, 15 do
  local r, bit = 0, 1
  for _ = 1, 4 do
    if floor(a / bit) % 2 == 1 and floor(b / bit) % 2 == 1 then r = r + bit end
    bit = bit * 2
  end
  ANDT[a * 16 + b] = r
end end
local CMASK = {}
for s = 0, 119 do CMASK[s] = 15 end
CMASK[95], CMASK[98], CMASK[91] = 12, 14, 13
CMASK[25], CMASK[28], CMASK[21] = 3, 11, 7
local function hasRight(bit) return floor(cast / bit) % 2 == 1 end

-- piece values and square tables (white's view, a8 first)
local VAL = { 100, 320, 330, 500, 900, 0 }
local VAL_EG = { 120, 300, 320, 530, 940, 0 }
local PHW = { 0, 1, 1, 2, 4, 0 }
local PST = {
  { 0,0,0,0,0,0,0,0, 50,50,50,50,50,50,50,50, 10,10,20,30,30,20,10,10, 5,5,10,25,25,10,5,5,
    0,0,0,20,20,0,0,0, 5,-5,-10,0,0,-10,-5,5, 5,10,10,-20,-20,10,10,5, 0,0,0,0,0,0,0,0 },
  { -50,-40,-30,-30,-30,-30,-40,-50, -40,-20,0,0,0,0,-20,-40, -30,0,10,15,15,10,0,-30, -30,5,15,20,20,15,5,-30,
    -30,0,15,20,20,15,0,-30, -30,5,10,15,15,10,5,-30, -40,-20,0,5,5,0,-20,-40, -50,-40,-30,-30,-30,-30,-40,-50 },
  { -20,-10,-10,-10,-10,-10,-10,-20, -10,0,0,0,0,0,0,-10, -10,0,5,10,10,5,0,-10, -10,5,5,10,10,5,5,-10,
    -10,0,10,10,10,10,0,-10, -10,10,10,10,10,10,10,-10, -10,5,0,0,0,0,5,-10, -20,-10,-10,-10,-10,-10,-10,-20 },
  { 0,0,0,0,0,0,0,0, 5,10,10,10,10,10,10,5, -5,0,0,0,0,0,0,-5, -5,0,0,0,0,0,0,-5,
    -5,0,0,0,0,0,0,-5, -5,0,0,0,0,0,0,-5, -5,0,0,0,0,0,0,-5, 0,0,0,5,5,0,0,0 },
  { -20,-10,-10,-5,-5,-10,-10,-20, -10,0,0,0,0,0,0,-10, -10,0,5,5,5,5,0,-10, -5,0,5,5,5,5,0,-5,
    0,0,5,5,5,5,0,-5, -10,5,5,5,5,5,0,-10, -10,0,5,0,0,0,0,-10, -20,-10,-10,-5,-5,-10,-10,-20 },
  { -30,-40,-40,-50,-50,-40,-40,-30, -30,-40,-40,-50,-50,-40,-40,-30, -30,-40,-40,-50,-50,-40,-40,-30,
    -30,-40,-40,-50,-50,-40,-40,-30, -20,-30,-30,-40,-40,-30,-30,-20, -10,-20,-20,-20,-20,-20,-20,-10,
    20,20,0,0,0,0,20,20, 20,30,10,0,0,10,30,20 },
}
local KING_EG = { -50,-40,-30,-20,-20,-30,-40,-50, -30,-20,-10,0,0,-10,-20,-30, -30,-10,20,30,30,20,-10,-30,
  -30,-10,30,40,40,30,-10,-30, -30,-10,30,40,40,30,-10,-30, -30,-10,20,30,30,20,-10,-30,
  -30,-30,0,0,0,0,-30,-30, -50,-30,-30,-30,-30,-30,-30,-50 }
local PAWN_EG_RANK = { 0, 90, 60, 40, 25, 10, 0, 0 }     -- by row from the 8th rank: far pawns are worth more late

local MGT, EGT, PH = {}, {}, {}
for p = 0, 15 do PH[p] = 0 end
for t = 1, 6 do
  for i = 0, 63 do
    local mi = (7 - floor(i / 8)) * 8 + i % 8              -- the same square seen from black
    local eW = t == 6 and KING_EG[i + 1] or PST[t][i + 1]
    local eB = t == 6 and KING_EG[mi + 1] or PST[t][mi + 1]
    if t == 1 then eW = PST[1][i + 1] + PAWN_EG_RANK[floor(i / 8) + 1]; eB = PST[1][mi + 1] + PAWN_EG_RANK[floor(mi / 8) + 1] end
    local s = SQ64[i + 1]
    MGT[t * 128 + s] = VAL[t] + PST[t][i + 1]
    EGT[t * 128 + s] = VAL_EG[t] + eW
    MGT[(t + 8) * 128 + s] = -(VAL[t] + PST[t][mi + 1])
    EGT[(t + 8) * 128 + s] = -(VAL_EG[t] + eB)
  end
  PH[t], PH[t + 8] = PHW[t], PHW[t]
end
-- distance of each square from the center (pushing a lone king to the edge)
local CDIST = {}
for i = 0, 63 do
  local f, r = i % 8, floor(i / 8)
  CDIST[SQ64[i + 1]] = max(3 - f, f - 4) + max(3 - r, r - 4)
end

local KN = { -21, -19, -12, -8, 8, 12, 19, 21 }
local KG = { -11, -10, -9, -1, 1, 9, 10, 11 }
local RD = { -10, -1, 1, 10 }
local BD = { -11, -9, 9, 11 }
local QD = { -11, -10, -9, -1, 1, 9, 10, 11 }
local SLIDE = { [3] = BD, [4] = RD, [5] = QD }

local function clearBoard()
  for s = 0, 119 do B[s] = 7 end
  for i = 1, 64 do B[SQ64[i]] = 0 end
  for p = 0, 15 do cnt[p] = 0 end
  side, ep, cast, half, hash, mg, eg, phase, hp = 0, 0, 0, 0, 0, 0, 0, 0, 0
end
local function put(s, p)
  B[s] = p
  cnt[p] = cnt[p] + 1
  hash = (hash + ZP[p * 128 + s]) % TWO48
  mg, eg, phase = mg + MGT[p * 128 + s], eg + EGT[p * 128 + s], phase + PH[p]
  if p == 6 then kingSq[0] = s elseif p == 14 then kingSq[1] = s end
end

local LETTER = { p = 1, n = 2, b = 3, r = 4, q = 5, k = 6 }
local function setFEN(fen)
  clearBoard()
  local parts = {}
  for w in fen:gmatch("%S+") do parts[#parts + 1] = w end
  local row, col = 0, 0
  for c in parts[1]:gmatch(".") do
    if c == "/" then row, col = row + 1, 0
    elseif c:match("%d") then col = col + tonumber(c)
    else
      local t = LETTER[c:lower()]
      put(21 + row * 10 + col, t + (c:match("%l") and 8 or 0))
      col = col + 1
    end
  end
  side = (parts[2] == "b") and 1 or 0
  local cr = parts[3] or "-"
  cast = (cr:find("K") and 1 or 0) + (cr:find("Q") and 2 or 0) + (cr:find("k") and 4 or 0) + (cr:find("q") and 8 or 0)
  ep = (parts[4] and parts[4] ~= "-") and sqFrom(parts[4]) or 0
  half = tonumber(parts[5] or "0") or 0
  hash = (hash + ZC[cast]) % TWO48
  if ep ~= 0 then hash = (hash + ZE[ep]) % TWO48 end
  if side == 1 then hash = (hash + ZS) % TWO48 end
  hp = 1; hist[1] = hash
end
local START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

---------------------------------------------------------------- attacks
local function attacked(sq, by)
  local b = B
  if by == 0 then
    if b[sq + 9] == 1 or b[sq + 11] == 1 then return true end
    for i = 1, 8 do if b[sq + KN[i]] == 2 then return true end end
    for i = 1, 8 do if b[sq + KG[i]] == 6 then return true end end
    for i = 1, 4 do
      local d = RD[i]; local s = sq + d; local p = b[s]
      while p == 0 do s = s + d; p = b[s] end
      if p == 4 or p == 5 then return true end
    end
    for i = 1, 4 do
      local d = BD[i]; local s = sq + d; local p = b[s]
      while p == 0 do s = s + d; p = b[s] end
      if p == 3 or p == 5 then return true end
    end
  else
    if b[sq - 9] == 9 or b[sq - 11] == 9 then return true end
    for i = 1, 8 do if b[sq + KN[i]] == 10 then return true end end
    for i = 1, 8 do if b[sq + KG[i]] == 14 then return true end end
    for i = 1, 4 do
      local d = RD[i]; local s = sq + d; local p = b[s]
      while p == 0 do s = s + d; p = b[s] end
      if p == 12 or p == 13 then return true end
    end
    for i = 1, 4 do
      local d = BD[i]; local s = sq + d; local p = b[s]
      while p == 0 do s = s + d; p = b[s] end
      if p == 11 or p == 13 then return true end
    end
  end
  return false
end
local function inCheck() return attacked(kingSq[side], 1 - side) end

---------------------------------------------------------------- make / unmake
local sp = 0
local Upc, Ucap, Ucsq, Ucast, Uep, Uhalf, Uhash, Umg, Ueg, Uph, Umove = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local unmake

local function make(m)
  local from = m % 128
  local to = floor(m / 128) % 128
  local promo = floor(m / 16384) % 8
  local kind = floor(m / 131072)
  local p = B[from]
  local cap, csq = B[to], to
  sp = sp + 1
  Upc[sp], Ucast[sp], Uep[sp], Uhalf[sp], Uhash[sp], Umg[sp], Ueg[sp], Uph[sp], Umove[sp] =
    p, cast, ep, half, hash, mg, eg, phase, m
  local h, g1, g2 = hash, mg, eg
  local k = p * 128 + from
  h = h - ZP[k]; g1 = g1 - MGT[k]; g2 = g2 - EGT[k]
  B[from] = 0
  if kind == 1 then
    csq = to + (side == 0 and 10 or -10)
    cap = B[csq]; B[csq] = 0
  end
  if cap ~= 0 then
    k = cap * 128 + csq
    h = h - ZP[k]; g1 = g1 - MGT[k]; g2 = g2 - EGT[k]
    phase = phase - PH[cap]; cnt[cap] = cnt[cap] - 1
  end
  local np = p
  if promo > 0 then
    np = promo + (side == 1 and 8 or 0)
    cnt[p] = cnt[p] - 1; cnt[np] = cnt[np] + 1; phase = phase + PH[np]
  end
  k = np * 128 + to
  h = h + ZP[k]; g1 = g1 + MGT[k]; g2 = g2 + EGT[k]
  B[to] = np
  Ucap[sp], Ucsq[sp] = cap, csq
  if kind == 2 then
    local rf, rt
    if to == 97 then rf, rt = 98, 96 elseif to == 93 then rf, rt = 91, 94
    elseif to == 27 then rf, rt = 28, 26 else rf, rt = 21, 24 end
    local r = B[rf]
    k = r * 128 + rf; h = h - ZP[k]; g1 = g1 - MGT[k]; g2 = g2 - EGT[k]
    k = r * 128 + rt; h = h + ZP[k]; g1 = g1 + MGT[k]; g2 = g2 + EGT[k]
    B[rf] = 0; B[rt] = r
  end
  if p == 6 then kingSq[0] = to elseif p == 14 then kingSq[1] = to end
  if ep ~= 0 then h = h - ZE[ep] end
  if kind == 3 then ep = floor((from + to) / 2); h = h + ZE[ep] else ep = 0 end
  local nc = ANDT[ANDT[cast * 16 + CMASK[from]] * 16 + CMASK[to]]
  if nc ~= cast then h = h - ZC[cast] + ZC[nc]; cast = nc end
  if cap ~= 0 or p == 1 or p == 9 then half = 0 else half = half + 1 end
  if side == 0 then h = h + ZS; side = 1 else h = h - ZS; side = 0 end
  h = h % TWO48
  hash, mg, eg = h, g1, g2
  hp = hp + 1; hist[hp] = h
  if attacked(kingSq[1 - side], side) then unmake(); return false end
  return true
end

unmake = function()
  local m = Umove[sp]
  local from = m % 128
  local to = floor(m / 128) % 128
  local promo = floor(m / 16384) % 8
  local kind = floor(m / 131072)
  local p = Upc[sp]
  side = 1 - side
  B[to] = 0
  B[from] = p
  local cap, csq = Ucap[sp], Ucsq[sp]
  if cap ~= 0 then B[csq] = cap; cnt[cap] = cnt[cap] + 1 end
  if promo > 0 then
    local np = promo + (side == 1 and 8 or 0)
    cnt[np] = cnt[np] - 1; cnt[p] = cnt[p] + 1
  end
  if kind == 2 then
    local rf, rt
    if to == 97 then rf, rt = 98, 96 elseif to == 93 then rf, rt = 91, 94
    elseif to == 27 then rf, rt = 28, 26 else rf, rt = 21, 24 end
    B[rf] = B[rt]; B[rt] = 0
  end
  if p == 6 then kingSq[0] = from elseif p == 14 then kingSq[1] = from end
  cast, ep, half, hash, mg, eg, phase = Ucast[sp], Uep[sp], Uhalf[sp], Uhash[sp], Umg[sp], Ueg[sp], Uph[sp]
  hp = hp - 1
  sp = sp - 1
end

local function makeNull()
  sp = sp + 1
  Upc[sp], Ucast[sp], Uep[sp], Uhalf[sp], Uhash[sp], Umg[sp], Ueg[sp], Uph[sp], Umove[sp] =
    0, cast, ep, half, hash, mg, eg, phase, 0
  local h = hash
  if ep ~= 0 then h = h - ZE[ep]; ep = 0 end
  if side == 0 then h = h + ZS; side = 1 else h = h - ZS; side = 0 end
  hash = h % TWO48
  half = half + 1
  hp = hp + 1; hist[hp] = hash
end
local function unmakeNull()
  side = 1 - side
  cast, ep, half, hash, mg, eg, phase = Ucast[sp], Uep[sp], Uhalf[sp], Uhash[sp], Umg[sp], Ueg[sp], Uph[sp]
  hp = hp - 1
  sp = sp - 1
end

---------------------------------------------------------------- move generation
local MV, MS = {}, {}             -- move list (all plies share it) and order scores
local ENEMY = { [0] = {}, [1] = {} }
for p = 0, 15 do
  ENEMY[0][p] = p >= 9 and p <= 14
  ENEMY[1][p] = p >= 1 and p <= 6
end

-- adds the moves of the side to move after index n; returns the new end
local function gen(n, capsOnly)
  local b, me = B, side
  local en = ENEMY[me]
  local base = me * 8
  local fwd = me == 0 and -10 or 10
  for i = 1, 64 do
    local sq = SQ64[i]
    local p = b[sq] - base
    if p >= 1 and p <= 6 then
      if p == 1 then
        local t = sq + fwd
        local lastRow = (me == 0 and t <= 28) or (me == 1 and t >= 91)
        for d = -1, 1, 2 do
          local c = t + d
          local v = b[c]
          if en[v] then
            local sc = 100000 + VAL[v % 8] * 16 - 1
            if lastRow then
              for pr = 5, 2, -1 do n = n + 1; MV[n] = sq + c * 128 + pr * 16384; MS[n] = sc + (pr == 5 and 9000 or 0) end
            else n = n + 1; MV[n] = sq + c * 128; MS[n] = sc end
          elseif c == ep and ep ~= 0 then
            n = n + 1; MV[n] = sq + c * 128 + 131072; MS[n] = 100000 + 1600 - 1
          end
        end
        if b[t] == 0 then
          if lastRow then
            for pr = 5, 2, -1 do
              if pr == 5 or not capsOnly then n = n + 1; MV[n] = sq + t * 128 + pr * 16384; MS[n] = pr == 5 and 95000 or 0 end
            end
          elseif not capsOnly then
            n = n + 1; MV[n] = sq + t * 128; MS[n] = 0
            local start = (me == 0 and sq >= 81 and sq <= 88) or (me == 1 and sq >= 31 and sq <= 38)
            if start and b[t + fwd] == 0 then n = n + 1; MV[n] = sq + (t + fwd) * 128 + 3 * 131072; MS[n] = 0 end
          end
        end
      elseif p == 2 or p == 6 then
        local dirs = p == 2 and KN or KG
        for j = 1, 8 do
          local t = sq + dirs[j]
          local v = b[t]
          if v == 0 then
            if not capsOnly then n = n + 1; MV[n] = sq + t * 128; MS[n] = 0 end
          elseif en[v] then
            n = n + 1; MV[n] = sq + t * 128; MS[n] = 100000 + VAL[v % 8] * 16 - p
          end
        end
      else
        local dirs = SLIDE[p]
        for j = 1, #dirs do
          local d = dirs[j]
          local t = sq + d
          local v = b[t]
          while v == 0 do
            if not capsOnly then n = n + 1; MV[n] = sq + t * 128; MS[n] = 0 end
            t = t + d; v = b[t]
          end
          if en[v] then n = n + 1; MV[n] = sq + t * 128; MS[n] = 100000 + VAL[v % 8] * 16 - p end
        end
      end
    end
  end
  if not capsOnly then
    if me == 0 then
      if hasRight(1) and b[96] == 0 and b[97] == 0 and not attacked(95, 1) and not attacked(96, 1) then
        n = n + 1; MV[n] = 95 + 97 * 128 + 2 * 131072; MS[n] = 0
      end
      if hasRight(2) and b[94] == 0 and b[93] == 0 and b[92] == 0 and not attacked(95, 1) and not attacked(94, 1) then
        n = n + 1; MV[n] = 95 + 93 * 128 + 2 * 131072; MS[n] = 0
      end
    else
      if hasRight(4) and b[26] == 0 and b[27] == 0 and not attacked(25, 0) and not attacked(26, 0) then
        n = n + 1; MV[n] = 25 + 27 * 128 + 2 * 131072; MS[n] = 0
      end
      if hasRight(8) and b[24] == 0 and b[23] == 0 and b[22] == 0 and not attacked(25, 0) and not attacked(24, 0) then
        n = n + 1; MV[n] = 25 + 23 * 128 + 2 * 131072; MS[n] = 0
      end
    end
  end
  return n
end

local PROMO_CH = { [2] = "n", [3] = "b", [4] = "r", [5] = "q" }
local function uci(m)
  local promo = floor(m / 16384) % 8
  return sqName(m % 128) .. sqName(floor(m / 128) % 128) .. (PROMO_CH[promo] or "")
end

-- every legal move of the side to move (uses the end of the move list)
local LBASE = 30000
local function legalMoves()
  local out = {}
  local n = gen(LBASE, false)
  for i = LBASE + 1, n do
    local m = MV[i]
    if make(m) then unmake(); out[#out + 1] = m end
  end
  return out
end
local function findUci(u)
  for _, m in ipairs(legalMoves()) do if uci(m) == u then return m end end
end

---------------------------------------------------------------- evaluation
local function evaluate()
  local ph = phase > 24 and 24 or phase
  local s = (mg * ph + eg * (24 - ph)) / 24
  local pawns = cnt[1] + cnt[9]
  local heavy = cnt[4] + cnt[12] + cnt[5] + cnt[13]
  if pawns == 0 and heavy == 0 and cnt[2] + cnt[3] + cnt[10] + cnt[11] <= 1 then return 0 end   -- can't mate
  if cnt[3] >= 2 then s = s + 30 end
  if cnt[11] >= 2 then s = s - 30 end
  -- winning a pawnless ending: drive the lone king to the edge, bring ours closer
  if pawns == 0 and abs(s) > 300 then
    local win = s > 0 and 0 or 1
    local wk, lk = kingSq[win], kingSq[1 - win]
    local d = abs(floor(wk / 10) - floor(lk / 10)) + abs(wk % 10 - lk % 10)
    local bonus = CDIST[lk] * 10 + (14 - d) * 4
    s = s + (win == 0 and bonus or -bonus)
  end
  s = floor(s)
  if side == 0 then return s + 10 end
  return -s + 10
end

---------------------------------------------------------------- search
local INF, MATE = 32000, 30000
local MAXPLY = 64
local BASE = {}                 -- where each ply's moves start in MV
local KILL1, KILL2, HIST = {}, {}, {}
for i = 0, 15 * 128 do HIST[i] = 0 end
-- old move-order statistics count less and less (a thinking server runs for days)
local function fadeHistory() for i = 0, 15 * 128 do HIST[i] = floor(HIST[i] / 4) end end
local nodes, stopFlag = 0, false
local poll = function() end     -- set by the head / worker: lets the computer breathe, reads "stop"

-- position memory (transposition table): key + packed data per entry
local TK, TD, TTN = {}, {}, 1
local function ttSize(entries)
  local n = 1
  while n * 2 <= entries do n = n * 2 end
  TTN = n
  TK, TD = {}, {}
  for i = 1, n do TK[i] = -1; TD[i] = 0 end        -- filled up front: a plain array costs the least RAM
end
local function ttClear() for i = 1, TTN do TK[i] = -1 end end

local function qs(alpha, beta, ply)
  nodes = nodes + 1
  if nodes % 1024 == 0 then poll() end
  if stopFlag then return 0 end
  local stand = evaluate()
  if stand >= beta then return stand end
  if stand > alpha then alpha = stand end
  if ply >= MAXPLY then return stand end
  local n0 = BASE[ply]
  local n = gen(n0, true)
  BASE[ply + 1] = n
  for i = n0 + 1, n do
    local bi, bs = i, MS[i]
    for j = i + 1, n do if MS[j] > bs then bi, bs = j, MS[j] end end
    local m = MV[bi]
    MV[bi], MS[bi] = MV[i], MS[i]
    MV[i], MS[i] = m, bs
    -- a capture that can't bring the score near alpha isn't worth looking at
    local v = B[floor(m / 128) % 128]
    local gain = (v ~= 0 and VAL[v % 8] or 100) + (floor(m / 16384) % 8 > 0 and 800 or 0)
    if stand + gain + 200 >= alpha then
      if make(m) then
        local s = -qs(-beta, -alpha, ply + 1)
        unmake()
        if stopFlag then return 0 end
        if s > alpha then
          if s >= beta then return s end
          alpha = s
        end
      end
    end
  end
  return alpha
end

local function search(depth, alpha, beta, ply, canNull)
  if ply > 0 then
    if half >= 100 then return 0 end
    local i, lim = hp - 2, hp - half
    while i >= lim and i >= 1 do
      if hist[i] == hash then return 0 end
      i = i - 2
    end
  end
  local check = attacked(kingSq[side], 1 - side)
  if check then depth = depth + 1 end
  if depth <= 0 then return qs(alpha, beta, ply) end
  nodes = nodes + 1
  if nodes % 1024 == 0 then poll() end
  if stopFlag then return 0 end
  if ply >= MAXPLY then return evaluate() end
  local pv = beta - alpha > 1
  -- position memory
  local ti = hash % TTN + 1
  local ttMove = 0
  if TK[ti] == hash then
    local d = TD[ti]
    ttMove = d % 2097152
    local rest = floor(d / 2097152)
    local tdep = rest % 64
    rest = floor(rest / 64)
    local tflag = rest % 4
    local tsc = floor(rest / 4) - 40000
    if tdep >= depth and ply > 0 and not pv then
      if tsc > MATE - 1000 then tsc = tsc - ply elseif tsc < -MATE + 1000 then tsc = tsc + ply end
      if tflag == 0 or (tflag == 1 and tsc >= beta) or (tflag == 2 and tsc <= alpha) then return tsc end
    end
  end
  -- null move: if passing still beats beta, this position is good enough
  if canNull and not check and not pv and depth >= 3 then
    local np = side == 0 and (cnt[2] + cnt[3] + cnt[4] + cnt[5]) or (cnt[10] + cnt[11] + cnt[12] + cnt[13])
    if np > 0 and evaluate() >= beta then
      BASE[ply + 1] = BASE[ply]
      makeNull()
      local s = -search(depth - 1 - (depth > 6 and 3 or 2), -beta, -beta + 1, ply + 1, false)
      unmakeNull()
      if stopFlag then return 0 end
      if s >= beta then return s >= MATE - 1000 and beta or s end
    end
  end
  local n0 = BASE[ply]
  local n = gen(n0, false)
  BASE[ply + 1] = n
  local k1, k2 = KILL1[ply], KILL2[ply]
  for i = n0 + 1, n do
    local m = MV[i]
    if m == ttMove then MS[i] = 2000000
    elseif MS[i] == 0 then
      if m == k1 then MS[i] = 80000
      elseif m == k2 then MS[i] = 79000
      else MS[i] = HIST[B[m % 128] * 128 + floor(m / 128) % 128] end
    end
  end
  local best, bestMove, legal, oldAlpha = -INF, 0, 0, alpha
  for i = n0 + 1, n do
    local bi, bs = i, MS[i]
    for j = i + 1, n do if MS[j] > bs then bi, bs = j, MS[j] end end
    local m = MV[bi]
    MV[bi], MS[bi] = MV[i], MS[i]
    MV[i], MS[i] = m, bs
    local to = floor(m / 128) % 128
    local quiet = B[to] == 0 and floor(m / 16384) % 8 == 0 and floor(m / 131072) ~= 1
    local mover = B[m % 128]
    if make(m) then
      legal = legal + 1
      local s
      if legal == 1 then
        s = -search(depth - 1, -beta, -alpha, ply + 1, true)
      else
        local r = 0
        if depth >= 3 and legal > 3 and quiet and not check and bs < 79000 then
          r = (legal > 8 and depth >= 5) and 2 or 1
          if attacked(kingSq[side], 1 - side) then r = 0 end         -- the move gives check
        end
        s = -search(depth - 1 - r, -alpha - 1, -alpha, ply + 1, true)
        if s > alpha and r > 0 then s = -search(depth - 1, -alpha - 1, -alpha, ply + 1, true) end
        if s > alpha and s < beta then s = -search(depth - 1, -beta, -alpha, ply + 1, true) end
      end
      unmake()
      if stopFlag then return 0 end
      if s > best then
        best, bestMove = s, m
        if s > alpha then
          alpha = s
          if s >= beta then
            if quiet then
              if KILL1[ply] ~= m then KILL2[ply] = KILL1[ply]; KILL1[ply] = m end
              local hi = mover * 128 + to
              HIST[hi] = min(70000, HIST[hi] + depth * depth)
            end
            break
          end
        end
      end
    end
  end
  if legal == 0 then return check and (-MATE + ply) or 0 end
  local flag = best >= beta and 1 or (best > oldAlpha and 0 or 2)
  local sc = best
  if sc > MATE - 1000 then sc = sc + ply elseif sc < -MATE + 1000 then sc = sc - ply end
  TK[ti] = hash
  TD[ti] = bestMove + 2097152 * (min(depth, 63) + 64 * (flag + 4 * (sc + 40000)))
  return best
end

-- best line from the position memory (for showing what the engine expects)
local function pvLine(maxLen)
  local out, made = {}, 0
  for _ = 1, maxLen do
    local ti = hash % TTN + 1
    if TK[ti] ~= hash then break end
    local m = TD[ti] % 2097152
    if m == 0 then break end
    local ok = false
    for _, lm in ipairs(legalMoves()) do if lm == m then ok = true end end
    if not ok or not make(m) then break end
    made = made + 1
    out[#out + 1] = uci(m)
  end
  for _ = 1, made do unmake() end
  return out
end

-- one root move searched to `depth` inside the window (a, b): the thinking servers' job
local function searchMove(m, depth, a, b)
  nodes, stopFlag = 0, false
  BASE[1] = 0
  if not make(m) then return nil end
  local s = -search(depth - 1, -b, -a, 1, true)
  local line = pvLine(8)
  unmake()
  if stopFlag then return nil end
  table.insert(line, 1, uci(m))
  return s, line
end

-- whole-position search on one computer (when no thinking server answers).
-- exact: every move gets its real score (else only the best does - the
-- others are only shown to be no better). Afterwards `moves` is in order,
-- best first. Stopped halfway it returns nil, nil, and the best move so far
-- with its score (nil if not even the first move was finished).
local function searchRoot(depth, moves, scores, exact)
  BASE[1] = 0
  local alpha, best, bestM = -INF, -INF, nil
  for i, m in ipairs(moves) do
    if make(m) then
      local s, better
      if i == 1 or exact then s = -search(depth - 1, -INF, exact and INF or -alpha, 1, true)
      else
        s = -search(depth - 1, -alpha - 1, -alpha, 1, true)
        if s > alpha and not stopFlag then
          better = s                                     -- beats the best; now its real score
          s = -search(depth - 1, -INF, -alpha, 1, true)
        end
      end
      unmake()
      if stopFlag then
        if better then return nil, nil, m, better end
        return nil, nil, not exact and bestM or nil, best
      end
      scores[m] = s
      if s > best then best, bestM = s, m end
      if s > alpha then alpha = s end
    end
  end
  table.sort(moves, function(a, b)
    if a == bestM then return true elseif b == bestM then return false end
    return (scores[a] or -1e9) > (scores[b] or -1e9)
  end)
  return bestM, best
end

local function perft(d)
  if d == 0 then return 1 end
  local n0 = BASE[d] or 0
  local n = gen(n0, false)
  BASE[d - 1] = n
  local total = 0
  for i = n0 + 1, n do
    if make(MV[i]) then total = total + perft(d - 1); unmake() end
  end
  return total
end


---------------------------------------------------------------- GAME RULES
-- (on top of the engine: move names, game end, the opening book)
local PIECE_CH = { "", "N", "B", "R", "Q", "K" }

-- the game position from the start + a list of moves ("e2e4", "e7e8q" ...)
local function replay(list)
  setFEN(START)
  sp = 0
  for i, u in ipairs(list) do
    local m = findUci(u)
    if not m or not make(m) then return false, i end
  end
  return true
end

-- standard move name (Nf3, exd5, O-O, e8=Q+, Rad1#) of a legal move
local function san(m)
  local from, to = m % 128, floor(m / 128) % 128
  local promo, kind = floor(m / 16384) % 8, floor(m / 131072)
  local p = B[from] % 8
  local s
  if kind == 2 then
    s = (to % 10 == 7) and "O-O" or "O-O-O"
  else
    local cap = B[to] ~= 0 or kind == 1
    if p == 1 then
      s = (cap and (sqName(from):sub(1, 1) .. "x") or "") .. sqName(to) .. (promo > 0 and ("=" .. PIECE_CH[promo]) or "")
    else
      local other, sameFile, sameRank = false, false, false
      for _, o in ipairs(legalMoves()) do
        local of = o % 128
        if o ~= m and floor(o / 128) % 128 == to and B[of] == B[from] then
          other = true
          if of % 10 == from % 10 then sameFile = true end
          if floor(of / 10) == floor(from / 10) then sameRank = true end
        end
      end
      local dis = ""
      if other then
        if not sameFile then dis = sqName(from):sub(1, 1)
        elseif not sameRank then dis = sqName(from):sub(2, 2)
        else dis = sqName(from) end
      end
      s = PIECE_CH[p] .. dis .. (cap and "x" or "") .. sqName(to)
    end
  end
  if make(m) then
    if inCheck() then s = s .. (#legalMoves() == 0 and "#" or "+") end
    unmake()
  end
  return s
end

-- nil while the game goes on, else "mate", "stalemate", "fifty", "repetition", "material"
local function gameStatus()
  if #legalMoves() == 0 then return inCheck() and "mate" or "stalemate" end
  if half >= 100 then return "fifty" end
  local c = 0
  for i = hp, max(1, hp - half), -2 do if hist[i] == hash then c = c + 1 end end
  if c >= 3 then return "repetition" end
  local pawns, heavy = cnt[1] + cnt[9], cnt[4] + cnt[12] + cnt[5] + cnt[13]
  if pawns == 0 and heavy == 0 and cnt[2] + cnt[3] + cnt[10] + cnt[11] <= 1 then return "material" end
  return nil
end

-- known opening lines: played instantly while the game follows one
local BOOK = {
  "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7 f1e1 b7b5 a4b3 d7d6 c2c3 e8g8",
  "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6 d2d3 d7d6 e1g1 e8g8",
  "e2e4 e7e5 g1f3 b8c6 d2d4 e5d4 f3d4 g8f6 d4c6 b7c6 e4e5 d8e7",
  "e2e4 e7e5 g1f3 g8f6 f3e5 d7d6 e5f3 f6e4 d2d4 d6d5 f1d3",
  "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6 c1e3 e7e5",
  "e2e4 c7c5 g1f3 b8c6 d2d4 c5d4 f3d4 g8f6 b1c3 e7e5 d4b5 d7d6",
  "e2e4 c7c5 g1f3 e7e6 d2d4 c5d4 f3d4 b8c6 b1c3 d8c7",
  "e2e4 c7c5 b1c3 b8c6 g2g3 g7g6 f1g2 f8g7 d2d3 d7d6",
  "e2e4 e7e6 d2d4 d7d5 b1c3 g8f6 c1g5 f8e7 e4e5 f6d7 g5e7 d8e7",
  "e2e4 e7e6 d2d4 d7d5 e4e5 c7c5 c2c3 b8c6 g1f3 d8b6",
  "e2e4 c7c6 d2d4 d7d5 b1c3 d5e4 c3e4 c8f5 e4g3 f5g6 h2h4 h7h6",
  "e2e4 c7c6 d2d4 d7d5 e4e5 c8f5 g1f3 e7e6 f1e2 c6c5",
  "e2e4 d7d5 e4d5 d8d5 b1c3 d5a5 d2d4 g8f6 g1f3 c8f5",
  "e2e4 g7g6 d2d4 f8g7 b1c3 d7d6 g1f3 g8f6",
  "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 f8e7 e2e3 e8g8 g1f3 b8d7",
  "d2d4 d7d5 c2c4 c7c6 g1f3 g8f6 b1c3 d5c4 a2a4 c8f5",
  "d2d4 d7d5 c2c4 d5c4 g1f3 g8f6 e2e3 e7e6 f1c4 c7c5 e1g1 a7a6",
  "d2d4 g8f6 c2c4 g7g6 b1c3 f8g7 e2e4 d7d6 g1f3 e8g8 f1e2 e7e5",
  "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4 e2e3 e8g8 f1d3 d7d5 g1f3 c7c5",
  "d2d4 g8f6 c2c4 e7e6 g1f3 b7b6 g2g3 c8b7 f1g2 f8e7 e1g1 e8g8",
  "d2d4 g8f6 g1f3 d7d5 c1f4 c7c5 e2e3 b8c6 c2c3 d8b6",
  "c2c4 e7e5 b1c3 g8f6 g1f3 b8c6 g2g3 d7d5 c4d5 f6d5",
  "c2c4 g8f6 b1c3 e7e6 e2e4 d7d5 e4e5 d5d4",
  "g1f3 d7d5 g2g3 g8f6 f1g2 g7g6 e1g1 f8g7 d2d3 e8g8",
  "d2d4 f7f5 g2g3 g8f6 f1g2 e7e6 g1f3 f8e7 e1g1 e8g8",
}
local function bookMove(moves)
  local played = table.concat(moves, " ")
  local cands = {}
  for _, line in ipairs(BOOK) do
    local list = {}
    for u in line:gmatch("%S+") do list[#list + 1] = u end
    if #list > #moves and table.concat(list, " ", 1, #moves) == played then cands[#cands + 1] = list[#moves + 1] end
  end
  if #cands == 0 then return nil end
  return cands[math.random(#cands)]
end

local function findModem()
  for addr in component.list("modem") do
    local m = component.proxy(addr)
    if m.isWireless and m.isWireless() then return m end
  end
  local a = component.list("modem")()
  return a and component.proxy(a) or nil
end

local function ttFromRam(share)
  local entries = floor(computer.freeMemory() * share / 48)
  ttSize(max(1024, entries))
  return TTN
end


---------------------------------------------------------------- THINKING SERVER
-- Messages on CONFIG.PORT, all starting with "LCHESS":
--   head -> all     PING                        who is there?
--   worker -> head  HELLO, entries, busy, PROTO, computer    I'm a thinking server
--   head -> worker  JOB, id, pos, game moves, root moves, "depth alpha beta ahead"
--                   (one or more root moves, all searched with the same window;
--                   ahead = 1: thinking ahead on the player's time, real moves go first)
--   A message can have at most 8 parts (OpenComputers' maxNetworkPacketParts),
--   "LCHESS" included - more and the network card refuses to send it.
--   worker -> head  INFO, id, nodes             still working (once a second)
--   worker -> head  RES, id, scores, nodes, lines   (a score, "stop" or "bad" per root move;
--                                                   lines: the expected line of each, ";" between)
--   head -> all     STOP, pos                   drop the work for that position
--   head -> worker  CANCEL, id                  drop that job (no longer needed)
-- A thinking server listens on every network card it has (wired and wireless)
-- and answers through the card the request came in on, so one set of
-- thinking servers can serve the head server and the Lymanos Arcade at once.
local function runWorker()
  local cards, byAddr = {}, {}
  for addr in component.list("modem") do
    local m = component.proxy(addr)
    cards[#cards + 1] = m
    byAddr[m.address or addr] = m
    pcall(m.open, CONFIG.PORT)
  end
  if #cards == 0 then io.stderr:write("lymchess worker: no network card found.\n"); return end
  local entries = ttFromRam(CONFIG.WORKER_RAM)
  local function say(s) pcall(print, s) end
  local function send(to, via, ...)
    local m = byAddr[via] or cards[1]
    pcall(m.send, to, CONFIG.PORT, "LCHESS", ...)
  end
  local me = tostring(computer.address and computer.address() or ""):sub(1, 8)
  local queue, cur, posId = {}, nil, nil
  local quit = false
  local lastYield, lastInfo = os.clock(), 0
  local doneJobs, doneNodes = 0, 0

  local function hello(to, via)
    if to then send(to, via, "HELLO", entries, cur and 1 or 0, PROTO, me)
    else for _, m in ipairs(cards) do pcall(m.broadcast, CONFIG.PORT, "LCHESS", "HELLO", entries, 0, PROTO, me) end end
  end
  local function handle(ev)
    if ev[1] == "interrupted" then quit = true; stopFlag = true; return end
    if ev[1] ~= "modem_message" or ev[4] ~= CONFIG.PORT or ev[6] ~= "LCHESS" then return end
    local via, from, kind = ev[2], ev[3], ev[7]
    if kind == "PING" then hello(from, via)
    elseif kind == "CANCEL" then
      if cur and ev[8] == cur.id and from == cur.from then stopFlag = true; cur.cancel = true end
      for i = #queue, 1, -1 do
        if queue[i].id == ev[8] and queue[i].from == from then send(queue[i].from, queue[i].via, "RES", queue[i].id, "stop", 0, ""); table.remove(queue, i) end
      end
    elseif kind == "STOP" then
      if cur and ev[8] == cur.pos then stopFlag = true; cur.cancel = true end
      for i = #queue, 1, -1 do
        if queue[i].pos == ev[8] then send(queue[i].from, queue[i].via, "RES", queue[i].id, "stop", 0, ""); table.remove(queue, i) end
      end
    elseif kind == "JOB" then
      local n = {}
      for x in tostring(ev[12] or ""):gmatch("%S+") do n[#n + 1] = tonumber(x) end
      if #n < 4 then send(from, via, "HELLO", entries, 0, PROTO, me); return end     -- not a message of this version
      queue[#queue + 1] = { from = from, via = via, id = ev[8], pos = ev[9], moves = ev[10], move = ev[11],
                            depth = n[1], a = n[2], b = n[3], ahead = n[4] == 1 }
      -- a real move never waits for another game's thinking ahead
      if n[4] ~= 1 and cur and cur.ahead and cur.from ~= from then stopFlag = true; cur.cancel = true end
    end
  end
  -- while searching: every ~0.3 s of work, pause for an instant, read messages
  -- (a STOP from the head) and tell the head we're still alive
  poll = function()
    local c = os.clock()
    if c - lastYield < 0.3 then return end
    lastYield = c
    while true do
      local ev = table.pack(computer.pullSignal(0))
      if ev.n == 0 or ev[1] == nil then break end
      handle(ev)
    end
    local up = computer.uptime()
    if cur then
      if up - lastInfo >= 1 then
        lastInfo = up
        send(cur.from, cur.via, "INFO", cur.id, nodes)
        for _, q in ipairs(queue) do send(q.from, q.via, "INFO", q.id, 0) end    -- waiting its turn, not gone
      end
      if up - cur.start > 180 then stopFlag = true end          -- the head went away
    end
  end

  say(string.format("Lymanos Chess thinking server  -  port %d, remembers %d positions", CONFIG.PORT, entries))
  say("Waiting for the head server. Ctrl+C to stop.")
  hello()
  while not quit do
    if #queue == 0 then
      local ev = table.pack(event.pull(5))
      if ev[1] then handle(ev) end
    else
      local pick = 1
      for i, q in ipairs(queue) do if not q.ahead then pick = i; break end end
      local j = table.remove(queue, pick)
      local ok = true
      if j.pos ~= posId then
        local list = {}
        for u in tostring(j.moves or ""):gmatch("%S+") do list[#list + 1] = u end
        ok = replay(list)
        posId = ok and j.pos or nil
        fadeHistory()
      end
      cur = { id = j.id, from = j.from, via = j.via, pos = j.pos, ahead = j.ahead, start = computer.uptime() }
      lastYield, lastInfo = os.clock(), computer.uptime()
      local scores, lines, total = {}, {}, 0
      for u in tostring(j.move or ""):gmatch("%S+") do
        local m = ok and not cur.cancel and findUci(u)
        local s, line
        if m then s, line = searchMove(m, j.depth, j.a, j.b); total = total + nodes end
        if not ok or (not m and not cur.cancel) then scores[#scores + 1] = "bad"
        elseif s then scores[#scores + 1] = tostring(s)
        else scores[#scores + 1] = "stop" end
        lines[#lines + 1] = table.concat(line or {}, " ")
      end
      cur = nil
      doneJobs, doneNodes = doneJobs + 1, doneNodes + total
      send(j.from, j.via, "RES", j.id, table.concat(scores, " "), total, table.concat(lines, ";"))
      if doneJobs == 1 then say("First job done - the head server is using this server.") end
      if doneJobs % 50 == 0 then say(string.format("%d jobs done, %d positions looked at", doneJobs, doneNodes)) end
    end
  end
  say("Thinking server stopped.")
end

---------------------------------------------------------------- SPEED TEST
local function runBench()
  print("Lymanos Chess speed test")
  setFEN(START); BASE[4] = 0
  local t = os.clock()
  local n = perft(4)
  print(string.format("Move check (perft 4 = 197281): %d %s, %.1f s", n, n == 197281 and "OK" or "WRONG", os.clock() - t))
  ttFromRam(0.3)
  setFEN("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
  local last = os.clock()
  poll = function()
    if os.clock() - last > 0.5 then last = os.clock(); computer.pullSignal(0) end
  end
  local moves, scores = legalMoves(), {}
  nodes = 0
  t = os.clock()
  for depth = 1, 30 do
    local m, s = searchRoot(depth, moves, scores)
    local el = os.clock() - t
    print(string.format("depth %2d  best %s  score %d  %d positions  %.1f s", depth, uci(m), s, nodes, el))
    if el > 10 then break end
  end
  local el = os.clock() - t
  print(string.format("Speed: about %d positions per second on this computer.", floor(nodes / max(0.01, el))))
end

local function install()
  local path = "/home/.shrc"
  local f = io.open(path, "r")
  local s = f and f:read("*a") or ""
  if f then f:close() end
  if s:find("lymchess", 1, true) and s:find("worker", 1, true) then
    print("Already set: this server starts the thinking server when it boots.") return
  end
  local me = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
  if me == "" or me:sub(1, 1) ~= "/" then me = "/home/lymchess.lua" end
  f = io.open(path, "a")
  if not f then print("Couldn't write " .. path) return end
  f:write("\n" .. me .. " worker\n")
  f:close()
  print("Done: \"lymchess worker\" was added to " .. path .. ". Restart the server to try it.")
end


---------------------------------------------------------------- THE GAME SCREEN
-- makeChess(env) builds the chess screen: the board, the engine panel and the
-- coordinator that hands the thinking out to the thinking servers. The head
-- server runs it full screen; the Lymanos Arcade loads this file
-- (lymchess module) and runs the same screen in its game room.
--   env.gpu        screen buffer: set, fill, cell, flush, invalidate, setForeground, setBackground
--   env.rgpu       the real GPU (its 16 palette colors become the board and piece colors)
--   env.modems     network cards (CONFIG.PORT gets opened on each)
--   env.saveFile   where the game in progress is kept
--   env.player     the player's name
--   env.arcade     true inside the Arcade (Quit = back to the Arcade)
--   env.onResult(info)  a finished game; returns a line for the game-over window (optional)
--   env.profile()  lines for the Profile window (optional)
--   env.onQuit()   the player left
--   env.ttShare    part of free RAM the position memory may use
--   env.workers    thinking servers already heard from (addr -> { last, via })
local function makeChess(env)
  local gpu, rgpu = env.gpu, env.rgpu
  local W, H = 160, 50
  local HALF = unicode.char(0x2580)
  local modems = env.modems or {}
  for _, m in ipairs(modems) do pcall(m.open, CONFIG.PORT) end
  ttFromRam(env.ttShare or CONFIG.HEAD_RAM)

  -- the GPU's 16 palette colors: the board and the pieces show exactly these
  local P = {
    light = 0xEAE9D2, dark = 0x4B7399,
    wO = 0x333333, wF = 0xFAFAFA, wS = 0xC9CED4,
    bO = 0x1C1C1C, bF = 0x666666, bS = 0x4A4A4A, bH = 0x8A8A8A,
    lastL = 0xF2F09A, lastD = 0xA0B481, dotL = 0xC9C7AF, dotD = 0x3B5E80, check = 0xE0604F,
    bg = 0x2B2926, card = 0x3A3834,
  }
  local PALETTE = { P.light, P.dark, P.wO, P.wF, P.wS, P.bO, P.bF, P.bS, P.bH,
                    P.lastL, P.lastD, P.dotL, P.dotD, P.check, P.bg, P.card }
  local C = { text = 0xEDEDED, dim = 0x9A9A9A, gold = 0xF0C040, green = 0x5FA83A, red = 0xC83C3C,
              btn = 0x4E4B47, white = 0xF0F0F0, black = 0x141414, blue = 0x4A90D9 }

  ------------------------------------------------------------ drawing kit
  -- colors are set on every call (no cache): inside the Arcade other code
  -- shares the same screen buffer
  local function text(x, y, s, f, b)
    if b then gpu.setBackground(b) end
    if f then gpu.setForeground(f) end
    gpu.set(x, y, s)
  end
  local function fill(x, y, w, h, c) if w > 0 and h > 0 then gpu.setBackground(c); gpu.fill(x, y, w, h, " ") end end
  local function fit(s, w, align)
    s = tostring(s)
    local len = unicode.len(s)
    if len > w then return unicode.sub(s, 1, w) end
    if align == "right" then return string.rep(" ", w - len) .. s end
    if align == "center" then
      local l = floor((w - len) / 2)
      return string.rep(" ", l) .. s .. string.rep(" ", w - len - l)
    end
    return s .. string.rep(" ", w - len)
  end
  local function textW(x, y, w, s, f, b, align) text(x, y, fit(s, w, align), f, b) end
  local regions = {}
  local function region(list, x, y, w, h, fn) list[#list + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
  local function btn(list, x, y, w, label, fn, col, fcol)
    fill(x, y, w, 3, col or C.btn)
    textW(x, y + 1, w, label, fcol or C.text, col or C.btn, "center")
    if fn then region(list, x, y, w, 3, fn) end
  end
  local function hit(list, x, y)
    for i = #list, 1, -1 do
      local r = list[i]
      if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.fn(x, y); return true end
    end
    return false
  end

  ------------------------------------------------------------ pieces: 12 x 12 pixel pictures
  -- o = outline, x = body; the body's right edge is shaded and its left edge
  -- lit by the code below. Two pixels per character (half blocks), so a
  -- square is 12 characters by 6 rows.
  local ART = {
    { "............", "............", ".....oo.....", "....oxxo....", "....oxxo....", ".....oo.....",
      "....oxxo....", "....oxxo....", "...oxxxxo...", "..oxxxxxxo..", "..oooooooo..", "............" },   -- pawn
    { "............", ".....o.o....", "....oxoxo...", "...oxxxxxo..", "..oxoxxxxxo.", ".oxxxxxxxxo.",
      ".oxxoooxxxo.", "..oo..oxxxo.", "......oxxo..", "....ooxxxxo.", "...oxxxxxxo.", "...oooooooo." },   -- knight
    { "............", ".....oo.....", "....oxxo....", "...oxxoxo...", "...oxoxxo...", "...oxxxxo...",
      "....oxxo....", "...oooooo...", "....oxxo....", "...oxxxxo...", "..oxxxxxxo..", "..oooooooo.." },   -- bishop
    { "............", "..ooo..ooo..", "..oxooooxo..", "..oxxxxxxo..", "..oooooooo..", "...oxxxxo...",
      "...oxxxxo...", "...oxxxxo...", "..oooooooo..", "..oxxxxxxo..", ".oooooooooo.", "............" },   -- rook
    { ".o...oo...o.", ".oo.oxxo.oo.", ".oxooxxooxo.", ".oxxxxxxxxo.", "..oxxxxxxo..", "..oooooooo..",
      "...oxxxxo...", "....oxxo....", "...oxxxxo...", "..oxxxxxxo..", ".oxxxxxxxxo.", ".oooooooooo." },   -- queen
    { ".....oo.....", "....oooo....", ".....oo.....", "..oooooooo..", ".oxxxooxxxo.", ".oxxxxxxxxo.",
      "..oxxxxxxo..", "...oooooo...", "....oxxo....", "...oxxxxo...", "..oxxxxxxo..", "..oooooooo.." },   -- king
  }
  local SPR = {}            -- SPR[type][pixel] = 1 outline, 2 body, 3 shade, 4 light
  for t = 1, 6 do
    local m = {}
    for y = 1, 12 do
      local row = ART[t][y]
      for x = 1, 12 do
        local c = row:sub(x, x)
        if c == "o" then m[(y - 1) * 12 + x] = 1
        elseif c == "x" then
          local r, l = row:sub(x + 1, x + 1), x > 1 and row:sub(x - 1, x - 1) or "."
          m[(y - 1) * 12 + x] = (r == "o" or r == "." or r == "") and 3 or (l == "o" and 4 or 2)
        end
      end
    end
    SPR[t] = m
  end
  local PCOL = { [0] = { P.wO, P.wF, P.wS, P.wF }, [1] = { P.bO, P.bF, P.bS, P.bH } }

  -- palette: saved when the game opens, put back when it closes
  local savedPal
  local function usePalette()
    if not savedPal then
      savedPal = {}
      for i = 0, 15 do local ok, c = pcall(rgpu.getPaletteColor, i); savedPal[i] = ok and c or nil end
    end
    for i = 0, 15 do pcall(rgpu.setPaletteColor, i, PALETTE[i + 1]) end
    if gpu.invalidate then gpu.invalidate() end
  end
  local function restorePalette()
    if not savedPal then return end
    for i = 0, 15 do if savedPal[i] then pcall(rgpu.setPaletteColor, i, savedPal[i]) end end
    savedPal = nil
    if gpu.invalidate then gpu.invalidate() end
  end

  ------------------------------------------------------------ the game
  local game = { moves = {}, sans = {}, color = 0, level = CONFIG.LEVEL, flipped = false, result = nil }
  local S = { sel = nil, targets = {}, msg = nil, msgCol = nil, scroll = 0, last = nil, open = false, deferred = {} }
  local M                           -- open window over the board: { reg, draw, esc, enter }
  local workers = env.workers or {}
  local T = nil                     -- the engine's current think
  local ahead = nil                 -- thinking ahead on the player's time (same fields as T; never both)
  local jobSeq, posSeq = 0, 0
  local finishGame, openGameOver    -- forward

  local function save()
    local f = io.open(env.saveFile, "w")
    if f then
      f:write(serialization.serialize({ v = 2, moves = game.moves, color = game.color, level = game.level, flipped = game.flipped,
        resigned = game.resigned, abandoned = game.abandoned, recorded = game.recorded }))
      f:close()
    end
  end
  local RESULT = { mate = "Checkmate", stalemate = "Stalemate - draw", fifty = "Draw by the 50-move rule",
                   repetition = "Draw by threefold repetition", material = "Draw - not enough pieces to mate" }
  local function setResult()
    if game.resigned then
      game.result = game.color == 0 and "0-1" or "1-0"
      game.reason = game.abandoned and "abandoned" or "forfeit"
      game.resultText = game.abandoned and "Game abandoned - the engine wins." or "You forfeited - the engine wins."
      return
    end
    local st = gameStatus()
    game.reason = st
    if not st then game.result = nil; return end
    if st == "mate" then
      local winner = 1 - side
      game.result = (winner == 0 and "1-0" or "0-1")
      game.resultText = "Checkmate - " .. (winner == game.color and "you win!" or "the engine wins.")
    else
      game.result, game.resultText = "1/2-1/2", RESULT[st]
    end
  end
  -- pieces taken so far, per side that took them (by piece type 1-5)
  local function noteCapture()
    local c = Ucap[sp]
    if c and c ~= 0 then
      local t = game.caps[1 - side]          -- side already switched: the mover is 1 - side
      t[c % 8] = (t[c % 8] or 0) + 1
    end
  end
  -- rebuild the position (and the move names) from the move list
  local function rebuild(list)
    setFEN(START)
    sp = 0
    local keep, sans = {}, {}
    game.caps = { [0] = {}, [1] = {} }
    for _, u in ipairs(list) do
      local m = findUci(u)
      if not m then break end
      sans[#sans + 1] = san(m)
      make(m)
      noteCapture()
      keep[#keep + 1] = u
    end
    game.moves, game.sans = keep, sans
    S.last = nil
    if #keep > 0 then
      local u = keep[#keep]
      S.last = { sqFrom(u:sub(1, 2)), sqFrom(u:sub(3, 4)) }
    end
    setResult()
  end
  local function load()
    game.color, game.level, game.flipped = 0, CONFIG.LEVEL, false
    game.resigned, game.abandoned, game.recorded = nil, nil, nil
    rebuild({})                                   -- a fresh game unless a saved one loads below
    local f = io.open(env.saveFile, "r")
    if not f then return false end
    local s = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, s)
    if ok and type(t) == "table" and type(t.moves) == "table" then
      game.color = t.color == 1 and 1 or 0
      game.level = math.max(1, math.min(#LEVELS, tonumber(t.level) or CONFIG.LEVEL))
      game.flipped = t.flipped == true
      game.resigned, game.abandoned, game.recorded = t.resigned == true or nil, t.abandoned == true or nil, t.recorded == true or nil
      rebuild(t.moves)
      return true
    end
    return false
  end
  local function say(m, col) S.msg, S.msgCol = m, col end

  ------------------------------------------------------------ scores
  local function scoreText(s)
    if not s then return "" end
    if abs(s) >= MATE - 200 then
      local n = floor((MATE - abs(s) + 1) / 2)
      return (s > 0 and "M" or "-M") .. n
    end
    return string.format("%+.2f", s / 100)
  end
  local function heard(w) return w and not w.dead and computer.uptime() - (w.last or -1e9) < 25 end
  local function alive(w) return heard(w) and w.ver == PROTO end
  local function workerList()
    local list = {}
    for addr, w in pairs(workers) do if alive(w) then list[#list + 1] = addr end end
    table.sort(list)
    return list
  end

  ------------------------------------------------------------ the board
  local BX, BY, SQW, SQH = 3, 2, 12, 6          -- board: columns 3-98, rows 2-49
  local PX, PW = 101, 58                         -- the panel: columns 101-158
  local CV = {}
  local function squareXY(sq)
    local i = IDX[sq]
    local f, r = i % 8, floor(i / 8)
    if game.flipped then f, r = 7 - f, 7 - r end
    return BX + f * SQW, BY + r * SQH, f, r
  end
  local function squareAt(x, y)
    x, y = floor(x), floor(y)
    if x < BX or x >= BX + 8 * SQW or y < BY or y >= BY + 8 * SQH then return nil end
    local f, r = floor((x - BX) / SQW), floor((y - BY) / SQH)
    if game.flipped then f, r = 7 - f, 7 - r end
    return SQ64[r * 8 + f + 1]
  end
  local function drawSquare(sq)
    local i = IDX[sq]
    local light = (i % 8 + floor(i / 8)) % 2 == 0
    local base = light and P.light or P.dark
    if (S.last and (sq == S.last[1] or sq == S.last[2])) or sq == S.sel then base = light and P.lastL or P.lastD end
    local p = B[sq]
    if (p == 6 or p == 14) and attacked(sq, p == 6 and 1 or 0) then base = P.check end
    for k = 1, 144 do CV[k] = base end
    if p ~= 0 then
      local cols = PCOL[p < 8 and 0 or 1]
      for k, code in pairs(SPR[p % 8]) do CV[k] = cols[code] end
    end
    if S.targets[sq] then
      local dot = light and P.dotL or P.dotD
      if p ~= 0 then             -- a capture: the four corners
        for _, k in ipairs({ 1, 2, 3, 13, 25, 10, 11, 12, 24, 36, 109, 121, 133, 134, 135, 120, 132, 142, 143, 144 }) do CV[k] = dot end
      else                       -- an empty square: a round dot in the middle
        for _, k in ipairs({ 54, 55, 65, 66, 67, 68, 77, 78, 79, 80, 90, 91 }) do CV[k] = dot end
      end
    end
    local x0, y0, f, r = squareXY(sq)
    for row = 0, 5 do
      local o = row * 24
      for x = 1, 12 do
        local t, b = CV[o + x], CV[o + 12 + x]
        if t == b then gpu.cell(x0 + x - 1, y0 + row, " ", t, t) else gpu.cell(x0 + x - 1, y0 + row, HALF, t, b) end
      end
    end
    -- coordinates in the corners, like a real board: ranks on the left file, files on the bottom rank
    local lab = light and P.dark or P.light
    if f == 0 then gpu.cell(x0, y0, tostring(game.flipped and r + 1 or 8 - r), lab, CV[1]) end
    if r == 7 then gpu.cell(x0 + 11, y0 + 5, string.char(97 + (game.flipped and 7 - f or f)), lab, CV[144]) end
  end
  local function drawBoard()
    for i = 1, 64 do drawSquare(SQ64[i]) end
  end

  ------------------------------------------------------------ the panel
  local function drawTop()
    fill(1, 1, W, 1, P.bg)
    text(BX, 1, "LYMANOS CHESS", C.gold, P.bg)
    local list = workerList()
    local s = #list == 0 and "no thinking servers - this computer thinks alone"
      or (#list .. " thinking server" .. (#list == 1 and "" or "s") .. " online")
    local old = 0
    for _, w in pairs(workers) do if heard(w) and w.ver and w.ver ~= PROTO then old = old + 1 end end
    if old > 0 then s = s .. "  ·  " .. old .. (old == 1 and " needs" or " need") .. " the new lymchess.lua" end
    local x = W - 2 - unicode.len(s) - 2 * math.max(1, #list)
    for i = 1, #list do text(x + (i - 1) * 2, 1, "●", C.green, P.bg) end
    if #list == 0 then text(x, 1, "●", C.dim, P.bg) end
    text(W - 2 - unicode.len(s), 1, s, old > 0 and C.red or C.dim, P.bg)
  end

  local function drawCard(y, h) fill(PX, y, PW, h, P.card) end
  local PTS = { 1, 3, 3, 5, 9 }
  local LET = { "P", "N", "B", "R", "Q" }
  local function material(color)
    local n = 0
    for t = 1, 5 do n = n + cnt[t + color * 8] * PTS[t] end
    return n
  end
  -- "Captured 4:  Q  B  N×2" on the left, "Material 31  +5" on the right
  local function drawCaptures(y, color)
    local t = game.caps and game.caps[color] or {}
    local total, parts = 0, {}
    for k = 5, 1, -1 do
      local n = t[k] or 0
      if n > 0 then
        total = total + n
        parts[#parts + 1] = LET[k] .. (n > 1 and ("×" .. n) or "")
      end
    end
    local s = total == 0 and "Captured: none" or ("Captured " .. total .. ":  " .. table.concat(parts, "  "))
    textW(PX + 4, y, 34, s, C.dim, P.card)
    local mine, theirs = material(color), material(1 - color)
    local d = mine - theirs
    local ds = d > 0 and ("  +" .. d) or ""
    textW(PX + 38, y, PW - 40 - unicode.len(ds), "Material " .. mine, C.dim, P.card, "right")
    if d > 0 then text(PX + PW - 2 - unicode.len(ds), y, ds, C.green, P.card) end
  end
  local function playerCard(y, color, name, right)
    drawCard(y, 4)
    text(PX + 2, y + 1, "●", color == 0 and C.white or C.black, P.card)
    textW(PX + 4, y + 1, 28, name, C.text, P.card)
    textW(PX + 32, y + 1, PW - 34, right, C.dim, P.card, "right")
    drawCaptures(y + 2, color)
  end
  local function drawPlayers()
    local lv = LEVELS[game.level]
    playerCard(2, 1 - game.color, "Lymanos Engine", lv[1] .. " · " .. lv[2] .. " s a move")
    playerCard(39, game.color, env.player or "You", "playing " .. (game.color == 0 and "White" or "Black"))
  end

  local function drawEval()
    fill(PX, 7, PW, 1, P.bg)
    local white = (T and T.completed and T.completed.white) or S.lastScore
    if not white then textW(PX, 7, PW, "evaluation appears once the engine has thought", C.dim, P.bg, "center"); return end
    local frac = 1 / (1 + 10 ^ (-white / 400))
    if abs(white) >= MATE - 200 then frac = white > 0 and 1 or 0 end
    local n = floor(frac * PW + 0.5)
    fill(PX, 7, n, 1, C.white)
    fill(PX + n, 7, PW - n, 1, C.black)
    local label = scoreText(white)
    if n >= PW / 2 then text(PX + 1, 7, label, C.black, C.white) else text(PX + PW - unicode.len(label) - 1, 7, label, C.white, C.black) end
  end

  local function drawServers(y, list)
    for i, a in ipairs(list) do
      if i > 3 then break end
      local w = workers[a]
      local s = w.busy and ((w.nodes or 0) > 0 and "searching  " .. w.nodes .. " positions" or "searching") or "idle"
      text(PX + 2, y + i, "●", w.busy and C.green or C.dim, P.card)
      textW(PX + 4, y + i, PW - 6, "server " .. a:sub(1, 4) .. "   " .. s, C.dim, P.card)
    end
  end
  local function drawEngine()
    local y0 = 9
    drawCard(y0, 8)
    local list = workerList()
    if not T then
      textW(PX + 2, y0, PW - 4, "Engine", C.gold, P.card)
      if game.result then textW(PX + 2, y0 + 2, PW - 4, "The game is over.", C.dim, P.card)
      elseif side == game.color then textW(PX + 2, y0 + 2, PW - 4, "Your move - click a piece, then where it goes.", C.text, P.card)
      else textW(PX + 2, y0 + 2, PW - 4, "Waiting.", C.dim, P.card) end
      if S.lastInfo then textW(PX + 2, y0 + 3, PW - 4, S.lastInfo, C.dim, P.card) end
      if ahead and not ahead.halted then
        textW(PX + 2, y0 + 4, PW - 4, "Thinking ahead on your time - depth " .. ahead.completed.depth, C.dim, P.card)
        drawServers(y0 + 4, list)
      end
      return
    end
    local el = computer.uptime() - T.start
    textW(PX + 2, y0, PW - 4, "Thinking...", C.gold, P.card)
    textW(PX + 24, y0, PW - 26, T.localMode and "on this computer" or (#list .. " thinking servers"), C.dim, P.card, "right")
    local bw = PW - 4
    local frac = math.min(1, el / math.max(0.1, T.budget))
    fill(PX + 2, y0 + 1, bw, 1, C.btn)
    fill(PX + 2, y0 + 1, floor(frac * bw + 0.5), 1, C.green)
    if T.bookMove then
      textW(PX + 2, y0 + 3, PW - 4, "Playing a known opening move.", C.text, P.card)
      return
    end
    local total = T.nodesDone
    for _, a in ipairs(list) do local w = workers[a]; if w.busy then total = total + (w.nodes or 0) end end
    local all = computer.uptime() - (T.t0 or T.start)
    local nps = all > 0.2 and total / all or 0
    textW(PX + 2, y0 + 3, PW - 4, string.format("Depth %d   %s positions   %s/s", T.completed and T.completed.depth or 0,
      tostring(total), nps >= 1000 and string.format("%.1fk", nps / 1000) or tostring(floor(nps))), C.text, P.card)
    if T.completed and T.completed.white then
      textW(PX + 2, y0 + 4, PW - 4, "Evaluation: " .. scoreText(T.completed.white) .. " for White", C.text, P.card)
    end
    drawServers(y0 + 4, list)
  end

  local MOVE_ROWS = 19
  local function drawMoves()
    local y0 = 18
    drawCard(y0, MOVE_ROWS + 1)
    textW(PX + 2, y0, 20, "Moves", C.gold, P.card)
    local pairs_ = math.ceil(#game.sans / 2)
    local first = math.max(1, pairs_ - MOVE_ROWS + 1 - S.scroll)
    for r = 1, MOVE_ROWS do
      local i = first + r - 1
      local y = y0 + r
      if i <= pairs_ then
        local wm, bm = game.sans[i * 2 - 1], game.sans[i * 2]
        local lastIdx = #game.sans
        textW(PX + 2, y, 5, i .. ".", C.dim, P.card)
        textW(PX + 7, y, 10, wm or "", (i * 2 - 1 == lastIdx) and C.gold or C.text, P.card)
        textW(PX + 18, y, 10, bm or "", (i * 2 == lastIdx) and C.gold or C.text, P.card)
      end
    end
    if game.result then
      -- "You forfeited - the engine wins." in two lines next to the moves
      local a, b = tostring(game.resultText or ""):match("^(.-)%s+%-%s+(.+)$")
      textW(PX + 30, y0 + 2, PW - 32, game.result, C.gold, P.card, "center")
      textW(PX + 30, y0 + 3, PW - 32, a or game.resultText or "", C.text, P.card, "center")
      textW(PX + 30, y0 + 4, PW - 32, b or "", C.text, P.card, "center")
    end
  end

  local function drawButtons()
    local y = 44
    btn(regions, PX, y, 13, "Undo", function() S.undo() end)
    if S.forfeitAsk and computer.uptime() < S.forfeitAsk then
      btn(regions, PX + 14, y, 15, "Sure? Forfeit", function() S.forfeit() end, C.red)
    else
      btn(regions, PX + 14, y, 15, "Forfeit", function()
        if game.result then return end
        S.forfeitAsk = computer.uptime() + 4; S.redraw = true
      end)
    end
    btn(regions, PX + 30, y, 13, "Flip", function() game.flipped = not game.flipped; save(); S.redraw = true end)
    btn(regions, PX + 44, y, 14, "≡ Menu", function() S.menu() end)
    fill(PX, 48, PW, 2, P.bg)
    local lv = LEVELS[game.level]
    textW(PX, 48, PW, "Level: " .. lv[1] .. " (" .. lv[2] .. " s a move)  ·  M opens the menu", C.dim, P.bg)
  end

  local function drawStatus()
    fill(1, 50, W, 1, P.bg)
    local m = S.msg or (game.result and game.resultText) or
      (T and "The engine is thinking." or (side == game.color and "Your move." or ""))
    textW(BX, 50, 96, m, S.msgCol or C.text, P.bg)
    textW(PX, 50, PW, "port " .. CONFIG.PORT .. (#modems > 0 and "" or "  (no network card)"), C.dim, P.bg, "right")
  end

  local function draw()
    regions = {}
    fill(1, 1, W, H, P.bg)
    drawTop()
    drawBoard()
    drawPlayers()
    drawEval()
    drawEngine()
    drawMoves()
    drawButtons()
    drawStatus()
    S.redraw = false
    if M and M.draw then M.draw() end
  end
  local function drawLive()        -- while thinking: only the parts that change
    drawTop(); drawEval(); drawEngine(); drawStatus()
    if M and M.draw then M.draw() end
  end

  ------------------------------------------------------------ windows over the board
  -- box(w, h, title) draws an empty window in the middle of the board; returns its corner
  local function box(w, h, title)
    local x, y = BX + floor((8 * SQW - w) / 2), BY + floor((8 * SQH - h) / 2)
    fill(x, y, w, h, P.card)
    text(x, y, "╔" .. string.rep("═", w - 2) .. "╗", C.gold, P.card)
    for r = y + 1, y + h - 2 do text(x, r, "║", C.gold, P.card); text(x + w - 1, r, "║", C.gold, P.card) end
    text(x, y + h - 1, "╚" .. string.rep("═", w - 2) .. "╝", C.gold, P.card)
    textW(x + 2, y, w - 4, " " .. title .. " ", C.gold, P.card, "center")
    return x, y
  end
  local function closeWindow() M = nil; S.redraw = true end
  -- a window with lines of text and a row of buttons { label, fn, color }
  local function window(title, lines, buttons, opts)
    opts = opts or {}
    local m = { reg = {} }
    m.draw = function()
      m.reg = {}
      local w = 50
      for _, l in ipairs(lines) do w = math.max(w, unicode.len(l) + 6) end
      local total = 0
      for _, b in ipairs(buttons) do total = total + math.max(12, unicode.len(b[1]) + 4) + 2 end
      w = math.min(92, math.max(w, total + 4))
      local h = #lines + 7
      local x, y = box(w, h, title)
      for i, l in ipairs(lines) do
        textW(x + 3, y + 1 + i, w - 6, l, i == 1 and C.text or C.dim, P.card, (not opts.left) and "center" or nil)
      end
      local bx = x + floor((w - total + 2) / 2)
      for _, b in ipairs(buttons) do
        local bw = math.max(12, unicode.len(b[1]) + 4)
        btn(m.reg, bx, y + h - 4, bw, b[1], function() M = nil; S.redraw = true; if b[2] then b[2]() end end, b[3])
        bx = bx + bw + 2
      end
    end
    m.esc = opts.esc or closeWindow
    M = m
    S.redraw = true
    return m
  end

  ------------------------------------------------------------ the engine's thinking (split across servers)
  -- returns true, or false and what the network card said
  local function send(to, ...)
    local w = workers[to]
    local card = modems[1]
    for _, m in ipairs(modems) do if w and m.address == w.via then card = m end end
    if not card then return false, "no network card" end
    local ok, r = pcall(card.send, to, CONFIG.PORT, "LCHESS", ...)
    if not ok or r == false then return false, tostring(r) end
    return true
  end
  local function bcast(...) for _, m in ipairs(modems) do pcall(m.broadcast, CONFIG.PORT, "LCHESS", ...) end end

  -- t below is a think: T (the engine's move) or ahead (on the player's time)
  local finishThink   -- forward
  local function describe(t, c)
    c.white = (t.side == 0) and c.score or -c.score
    return c
  end
  local function bestExact(t)
    local b, be = nil, nil
    for _, e in ipairs(t.entries) do if e.ex and (not b or e.ex > b) then b, be = e.ex, e end end
    return b, be
  end
  -- the time ran out in the middle of a depth: its results still count once the
  -- move that was best so far has been looked at again (as deep as the others)
  local function bestPartial(t)
    local first = t.entries[1]
    if not first or not first.ex then return nil end
    local b, be = bestExact(t)
    for _, e in ipairs(t.entries) do                       -- "better than the best", real score not known yet
      if not e.ex and e.lb and e.lb > b then b, be = e.lb, e end
    end
    return be, b
  end
  -- the next piece of work: which moves, and the score window to search them with.
  -- "Is it better than the best?" checks are cheap, so several go in one job
  -- (each job costs a network round trip).
  local function nextTask(t, nIdle)
    local bx = bestExact(t)
    local first = t.entries[1]
    if not first.ex and not first.job then return { first }, -INF, INF end
    local open, win = {}, bx or ((t.prevScore or 0) - 30)               -- a guess while the first move runs
    for i = 2, #t.entries do
      local e = t.entries[i]
      if not e.job and not e.ex and not (e.ub and e.ub <= win) then
        if e.lb and e.lb > win then return { e }, bx or (e.lb - 1), INF end   -- beats the best: find its real score
        open[#open + 1] = e
      end
    end
    if #open == 0 then return nil end
    local per = math.max(1, math.min(8, math.ceil(#open / math.max(1, nIdle) / 2)))
    local batch = {}
    for i = 1, math.min(per, #open) do batch[i] = open[i] end
    return batch, win, win + 1
  end
  local function pump()
    local t = T or ahead
    if not t or t.localMode or t.localPhase or t.bookMove or t.forced or t.done or t.halted then return end
    local idle = {}
    for _, addr in ipairs(workerList()) do if not workers[addr].busy then idle[#idle + 1] = addr end end
    for k, addr in ipairs(idle) do
      local w = workers[addr]
      local list, a, b = nextTask(t, #idle - k + 1)
      if not list then return end
      jobSeq = jobSeq + 1
      local us = {}
      for i, e in ipairs(list) do e.job = jobSeq; us[i] = e.u end
      -- 7 parts with "LCHESS" (the limit is 8)
      local ok, err = send(addr, "JOB", jobSeq, t.pos, t.movesStr, table.concat(us, " "),
        string.format("%d %d %d %d", t.depth, a, b, t == ahead and 1 or 0))
      if ok then
        t.jobs[jobSeq] = { list = list, a = a, b = b, depth = t.depth, w = addr }
        t.sent = true
        w.busy, w.nodes, w.last = jobSeq, 0, computer.uptime()
      else
        for _, e in ipairs(list) do e.job = nil end
        w.dead = true
        say("Couldn't send work to server " .. addr:sub(1, 4) .. ": " .. err, C.red)
      end
    end
  end
  -- the thinking servers drop the work for this position (and count as free again)
  local function releaseWorkers(t)
    if t and t.pos and t.sent then bcast("STOP", t.pos) end
    if t and t.entries then for _, e in ipairs(t.entries) do e.job = nil end; t.jobs = {} end
    for _, w in pairs(workers) do w.busy, w.nodes = nil, 0 end
  end
  local function depthDone(t)
    local bx, be = bestExact(t)
    if not bx then return end
    for _, e in ipairs(t.entries) do if not e.ex and not (e.ub and e.ub <= bx) then return end end
    t.completed = describe(t, { u = be.u, score = bx, depth = t.depth, reply = be.reply })
    t.prevScore = bx
    table.sort(t.entries, function(a, b)
      if a == b then return false elseif a == be then return true elseif b == be then return false end
      return (a.ex or a.ub or -INF) > (b.ex or b.ub or -INF)
    end)
    for _, e in ipairs(t.entries) do e.ex, e.ub, e.lb, e.job, e.reply = nil, nil, nil, nil, nil end
    for id, job in pairs(t.jobs) do send(job.w, "CANCEL", id) end        -- that work is no longer needed
    t.depth = t.depth + 1
    if t.depth > t.maxDepth or abs(bx) >= MATE - 200 then
      if t == T then finishThink() else t.done = true; releaseWorkers(t) end
    elseif t == T and computer.uptime() - t.start + (t.saved or 0) > 0.65 * LEVELS[game.level][2] then
      finishThink()
    end
  end
  local function onResult(from, id, res, n, lines)
    local w = workers[from]
    if w then
      if w.busy == id then w.busy, w.nodes = nil, 0 end
      w.last = computer.uptime()
    end
    local t = T or ahead
    local job = t and t.jobs[id]
    if not job then pump(); return end
    t.jobs[id] = nil
    t.nodesDone = t.nodesDone + (tonumber(n) or 0)
    local scores, exp = {}, {}
    for x in tostring(res or ""):gmatch("%S+") do scores[#scores + 1] = x end
    for x in (tostring(lines or "") .. ";"):gmatch("([^;]*);") do exp[#exp + 1] = x end
    if job.depth == t.depth then
      for i, e in ipairs(job.list) do
        if e.job == id then e.job = nil end
        local s = tonumber(scores[i])
        if s then
          if s <= job.a then e.ub = math.min(e.ub or INF, s)
          else
            if s >= job.b then e.lb = math.max(e.lb or -INF, s) else e.ex = s end
            e.reply = tostring(exp[i] or ""):match("^%S+ (%S+)")       -- the answer it expects
          end
        elseif scores[i] == "bad" then e.ex = -INF + 1 end
      end
      depthDone(t)
    end
    pump()
  end

  -- search on this computer: the whole move when no thinking server is online,
  -- and the first quick depths always (they take less time than a network trip).
  -- Messages for other programs that arrive meanwhile are kept and handed back after.
  local onNet   -- forward
  local function searchHere(maxDepth, timeShare)
    local lastY = os.clock()
    fadeHistory()
    poll = function()
      if os.clock() - lastY < 0.3 then return end
      lastY = os.clock()
      while true do
        local ev = table.pack(computer.pullSignal(0))
        if ev.n == 0 or ev[1] == nil then break end
        if ev[1] == "modem_message" and ev[4] == CONFIG.PORT and ev[6] == "LCHESS" then onNet(ev)
        else
          if ev[1] == "interrupted" then stopFlag = true end
          if #S.deferred < 40 then S.deferred[#S.deferred + 1] = ev end
        end
      end
      if T and computer.uptime() >= T.deadline and T.completed then stopFlag = true end
      drawLive(); gpu.flush()
    end
    local moves, scores = {}, {}
    for _, e in ipairs(T.entries) do moves[#moves + 1] = e.m end
    nodes, stopFlag = 0, false
    local reached = 0
    for depth = 1, maxDepth do
      local m, s, pm, ps = searchRoot(depth, moves, scores, depth == 1)
      T.nodesDone = T.nodesDone + nodes
      nodes = 0
      if not m then                                   -- out of time halfway: a better move found still counts
        if pm and T.completed and uci(pm) ~= T.completed.u then
          T.completed = describe(T, { u = uci(pm), score = ps, depth = T.completed.depth })
        end
        break
      end
      T.completed = describe(T, { u = uci(m), score = s, depth = depth })
      T.prevScore = s
      reached = depth
      if depth == 1 then for _, mm in ipairs(moves) do T.d1[uci(mm)] = scores[mm] end end
      if computer.uptime() - T.start > timeShare * T.budget or abs(s) >= MATE - 200 then break end
    end
    stopFlag = false
    -- keep the order for the next depths: best first
    local byM = {}
    for _, e in ipairs(T.entries) do byM[e.m] = e end
    local ordered = {}
    for i, m in ipairs(moves) do ordered[i] = byM[m] end
    T.entries = ordered
    -- give the events that arrived meanwhile back to whoever runs the screen
    for _, ev in ipairs(S.deferred) do pcall(computer.pushSignal, table.unpack(ev, 1, ev.n)) end
    S.deferred = {}
    return reached
  end
  local function thinkHere()
    T.localMode, T.jobs = true, {}
    drawLive(); gpu.flush()
    searchHere(T.maxDepth, 0.65)
    finishThink()
  end
  local playMove   -- forward
  local function startThink()
    local lv = LEVELS[game.level]
    local up = computer.uptime()
    local p = ahead
    ahead, S.aheadAt = nil, nil
    if p and p.movesStr == table.concat(game.moves, " ") then
      -- you played the expected move: carry on from what the servers already know
      T = p
      T.saved = (p.stopped or up) - p.t0
      T.start, T.budget = up, max(0.25 * lv[2], lv[2] - T.saved)
      if T.done then T.budget = 0.5 end
      T.deadline = up + T.budget
      T.halted, T.hit = nil, true
      pump()
      return
    elseif p then releaseWorkers(p) end
    local list = legalMoves()
    if #list == 0 then return end
    if CONFIG.BOOK and game.level >= 2 then
      local u = bookMove(game.moves)
      if u and findUci(u) then
        T = { bookMove = u, start = up, deadline = up + 0.8, budget = 0.8, nodesDone = 0, entries = {}, jobs = {}, d1 = {} }
        return
      end
    end
    posSeq = posSeq + 1
    T = { pos = posSeq .. "-" .. math.random(10000, 99999), movesStr = table.concat(game.moves, " "),
          start = up, deadline = up + lv[2], budget = lv[2], maxDepth = lv[3], rnd = lv[4],
          entries = {}, depth = 1, jobs = {}, nodesDone = 0, d1 = {}, side = side }
    for i, m in ipairs(list) do T.entries[i] = { m = m, u = uci(m) } end
    if #list == 1 then
      T.forced, T.completed, T.deadline = true, { u = uci(list[1]), depth = 0 }, up + 0.5
      return
    end
    if #workerList() == 0 then thinkHere(); return end
    -- the first depths here (a few milliseconds), then the deeper ones on the thinking servers
    T.localPhase = true
    drawLive(); gpu.flush()
    local reached = searchHere(math.min(4, T.maxDepth), 0.15)
    if not T then return end
    T.localPhase = false
    if reached >= T.maxDepth or (T.completed and T.completed.score and abs(T.completed.score) >= MATE - 200) then finishThink(); return end
    T.depth = reached + 1
    pump()
  end

  -- the player's turn: the thinking servers start on the position after the move
  -- the engine expects. Only when there are servers - this computer stays free
  -- for the player's clicks.
  local function startAhead()
    if not CONFIG.PONDER or game.level < 3 or T or ahead or game.result or side ~= game.color or #workerList() == 0 then return end
    local lv = LEVELS[game.level]
    poll = function() end
    local function quick(depths)                     -- a small search here: moves, best first
      local moves, scores, best = legalMoves(), {}, nil
      nodes, stopFlag = 0, false
      for d = 1, #moves > 0 and depths or 0 do local _, s = searchRoot(d, moves, scores, d == 1); best = s end
      return moves, best
    end
    local m = S.reply and findUci(S.reply)
    if not m then m = quick(3)[1] end
    if not m then return end
    local list = {}
    for i, u in ipairs(game.moves) do list[i] = u end
    list[#list + 1] = uci(m)
    if CONFIG.BOOK and bookMove(list) then return end   -- the answer is in the opening book
    if not make(m) then return end
    if not gameStatus() then
      local moves, best = quick(3)
      if #moves > 1 then
        local up = computer.uptime()
        posSeq = posSeq + 1
        ahead = { pos = posSeq .. "-" .. math.random(10000, 99999), movesStr = table.concat(list, " "), side = side,
              t0 = up, start = up, budget = lv[2], limit = up + CONFIG.PONDER_MAX, maxDepth = lv[3], rnd = lv[4],
              entries = {}, depth = 4, jobs = {}, nodesDone = nodes, d1 = {}, prevScore = best }
        for i, mm in ipairs(moves) do ahead.entries[i] = { m = mm, u = uci(mm) } end
        ahead.completed = describe(ahead, { u = uci(moves[1]), score = best, depth = 3 })
        if abs(best) >= MATE - 200 then ahead.done = true end
      end
    end
    unmake()
    pump()
  end

  local function cancelThink()
    releaseWorkers(T or ahead)
    T, ahead, S.aheadAt = nil, nil, nil
  end

  finishThink = function()
    if not T then return end
    local t = T
    if t.sent and not t.localMode and not t.done then
      local e, sc = bestPartial(t)
      if e and (not t.completed or e.u ~= t.completed.u) then
        t.completed = describe(t, { u = e.u, score = sc, depth = t.completed and t.completed.depth or t.depth, reply = e.reply })
      end
    end
    releaseWorkers(t)
    S.reply = t.completed and t.completed.reply
    local u = t.bookMove or (t.completed and t.completed.u)
    if not u then                                   -- nothing finished in time: the best guess so far
      local _, be = bestExact(t)
      u = be and be.u or t.entries[1].u
    end
    -- the easy levels sometimes pick a slightly worse move on purpose
    if t.rnd and t.rnd > 0 and t.d1[u] and abs(t.d1[u]) < MATE - 200 then
      local best, cands = t.d1[u], {}
      for mu, sc in pairs(t.d1) do if sc >= best - t.rnd then cands[#cands + 1] = mu end end
      if #cands > 0 then u = cands[math.random(#cands)] end
    end
    if t.completed and t.completed.white then
      S.lastScore = t.completed.white
      local el = computer.uptime() - t.start
      S.lastInfo = string.format("Last move: depth %d, %s positions, %.1f s%s", t.completed.depth, tostring(t.nodesDone), el,
        t.hit and " + yours" or "")
    elseif t.bookMove then
      S.lastInfo = "Last move: from the opening book"
    end
    T = nil
    playMove(u)
  end

  ------------------------------------------------------------ playing moves
  playMove = function(u)
    local m = findUci(u)
    if not m then return end
    local name = san(m)
    make(m)
    noteCapture()
    game.moves[#game.moves + 1] = u
    game.sans[#game.sans + 1] = name
    S.last = { m % 128, floor(m / 128) % 128 }
    S.sel, S.targets, S.scroll = nil, {}, 0
    S.msg = nil
    setResult()
    save()
    S.redraw = true
    if game.result then cancelThink(); finishGame()
    elseif side ~= game.color then startThink()
    else S.aheadAt = computer.uptime() + 0.2 end          -- once the engine's move is on the screen
  end

  -- the game just ended: count it once, then show the result
  finishGame = function()
    S.forfeitAsk = nil
    say(game.resultText, C.gold)
    local line
    if not game.recorded then
      game.recorded = true
      save()
      local res = game.result == "1/2-1/2" and "draw"
        or (((game.result == "1-0") == (game.color == 0)) and "win" or "loss")
      if env.onResult then
        local ok, l = pcall(env.onResult, { result = res, level = game.level, levelName = LEVELS[game.level][1],
          color = game.color, moves = math.ceil(#game.moves / 2), reason = game.reason, text = game.resultText })
        if ok then line = l end
      end
    end
    openGameOver(line)
  end

  local function startNew(color, level)
    cancelThink()
    if color == "r" then color = math.random(0, 1) end
    game.color, game.level, game.flipped = color, level, color == 1
    game.resigned, game.abandoned, game.recorded = nil, nil, nil
    rebuild({})
    S.sel, S.targets, S.lastScore, S.lastInfo = nil, {}, nil, nil
    M = nil
    say("New game - you play " .. (color == 0 and "White" or "Black") .. " against " .. LEVELS[level][1] .. ".", C.green)
    save()
    S.redraw = true
    if side ~= game.color then S.startAt = computer.uptime() + 0.5 end
  end

  function S.forfeit()
    S.forfeitAsk = nil
    if game.result then S.redraw = true; return end
    cancelThink()
    game.resigned = true
    setResult()
    S.sel, S.targets = nil, {}
    save()
    S.redraw = true
    finishGame()
  end

  function S.undo()
    if game.result then say("The game is over - start a new one from the menu.", C.dim); S.redraw = true; return end
    if game.color == 1 and #game.moves <= 1 then say("Nothing to take back yet.", C.dim); S.redraw = true; return end
    local thinking = T ~= nil
    cancelThink()
    local list = game.moves
    local n = #list
    if n == 0 then return end
    local cut = (thinking or side ~= game.color) and 1 or 2
    for _ = 1, math.min(cut, n) do table.remove(list) end
    rebuild(list)
    S.sel, S.targets = nil, {}
    say("Move taken back.", C.dim)
    save()
    S.redraw = true
    if not game.result and side ~= game.color then startThink() end
  end

  -- a game in progress where the player has moved: leaving it for a new one counts as a loss
  local function inProgress()
    if game.result then return false end
    local mine = 0
    for i = 1, #game.moves do if (i - 1) % 2 == game.color then mine = mine + 1 end end
    return mine > 0
  end

  ------------------------------------------------------------ windows
  local function newGameWindow()
    local c = { color = game.color == 0 and 0 or 1, level = game.level }
    local m = { reg = {} }
    local function go()
      if inProgress() then                       -- leaving a game you've moved in counts as a loss
        game.resigned, game.abandoned = true, true
        setResult(); finishGame()
      end
      startNew(c.color, c.level)
    end
    m.draw = function()
      m.reg = {}
      local w, h = 60, 19
      local x, y = box(w, h, "NEW GAME")
      local warn = inProgress()
      textW(x + 3, y + 2, w - 6, "Play as:", C.text, P.card)
      for i, o in ipairs({ { 0, "White" }, { 1, "Black" }, { "r", "Random" } }) do
        local on = c.color == o[1]
        btn(m.reg, x + 3 + (i - 1) * 18, y + 3, 16, o[2], function() c.color = o[1]; m.draw() end, on and C.green or C.btn)
      end
      textW(x + 3, y + 7, w - 6, "Engine level:", C.text, P.card)
      btn(m.reg, x + 3, y + 8, 6, "<", function() c.level = math.max(1, c.level - 1); m.draw() end)
      local lv = LEVELS[c.level]
      fill(x + 10, y + 8, 34, 3, C.btn)
      textW(x + 10, y + 9, 34, lv[1] .. "  (" .. lv[2] .. " s a move)", C.text, C.btn, "center")
      btn(m.reg, x + 45, y + 8, 6, ">", function() c.level = math.min(#LEVELS, c.level + 1); m.draw() end)
      textW(x + 3, y + 12, w - 6, warn and "Starting now counts the game in progress as a loss." or "", C.red, P.card)
      btn(m.reg, x + 3, y + 14, 26, "Start", go, C.green)
      btn(m.reg, x + 31, y + 14, 20, "Cancel", closeWindow)
    end
    m.esc = closeWindow
    m.enter = go
    M = m
    S.redraw = true
  end

  local function profileWindow()
    local lines = env.profile and select(2, pcall(env.profile)) or nil
    if type(lines) ~= "table" then lines = { "Profiles are kept by the Lymanos Arcade.", "" } end
    window("CHESS PROFILE", lines, { { "Close", nil } }, { left = true })
  end

  openGameOver = function(line)
    local res = game.result == "1/2-1/2" and "DRAW" or (((game.result == "1-0") == (game.color == 0)) and "YOU WIN!" or "THE ENGINE WINS")
    local lines = { game.resultText or "", game.result .. "   ·   " .. math.ceil(#game.moves / 2) .. " moves   ·   "
      .. LEVELS[game.level][1] .. " level" }
    if line and line ~= "" then lines[#lines + 1] = line end
    lines[#lines + 1] = ""
    local buttons = {
      { "New game", function() newGameWindow() end, C.green },
      { "Rematch", function() startNew(1 - game.color, game.level) end },
      { "Look at the board", nil },
    }
    if env.profile then buttons[#buttons + 1] = { "Profile", function() profileWindow() end } end
    window(res, lines, buttons)
  end

  function S.menu()
    local lv = LEVELS[game.level]
    window("MENU", { "Playing " .. (game.color == 0 and "White" or "Black") .. " against the " .. lv[1] .. " engine",
      #game.moves .. " half-moves played" .. (game.result and ("  ·  " .. game.result) or ""), "" }, {
      { "Resume", nil, C.green },
      { "New game", function() newGameWindow() end },
      env.profile and { "Profile", function() profileWindow() end } or { "Rules", function() S.rules() end },
      { env.arcade and "Quit to Arcade" or "Quit", function() S.leave() end, C.red },
    })
  end
  function S.rules()
    window("HOW TO PLAY", {
      "Click one of your pieces, then a highlighted square. Dots show where it can go.",
      "A pawn reaching the last rank asks which piece it becomes.",
      "Undo takes back your last move (and the engine's answer).",
      "Forfeit (click twice) gives up the game. Flip turns the board around.",
      "The engine thinks on this computer and on every thinking server online (port " .. CONFIG.PORT .. ").",
      "Quitting keeps the game: it continues where you left off next time.",
      "",
    }, { { "Back", function() S.menu() end } }, { left = true })
  end

  -- a pawn reaching the last rank: pick the new piece
  local function promoWindow(from, to)
    local m = { reg = {} }
    m.draw = function()
      m.reg = {}
      local w, h = 64, 14
      local x, y = box(w, h, "PROMOTE YOUR PAWN")
      local names = { { 5, "Queen" }, { 4, "Rook" }, { 3, "Bishop" }, { 2, "Knight" } }
      local cols = PCOL[game.color]
      for i, n in ipairs(names) do
        local sx, sy = x + 4 + (i - 1) * 15, y + 2
        local light = i % 2 == 1
        local base = light and P.light or P.dark
        for k = 1, 144 do CV[k] = base end
        for k, code in pairs(SPR[n[1]]) do CV[k] = cols[code] end
        for row = 0, 5 do
          local o = row * 24
          for xx = 1, 12 do
            local t, b = CV[o + xx], CV[o + 12 + xx]
            if t == b then gpu.cell(sx + xx - 1, sy + row, " ", t, t) else gpu.cell(sx + xx - 1, sy + row, HALF, t, b) end
          end
        end
        textW(sx, sy + 7, 12, n[2], C.text, P.card, "center")
        local pr = n[1]
        region(m.reg, sx, sy, 12, 8, function() M = nil; S.redraw = true; S.choosePromo(from, to, pr) end)
      end
      btn(m.reg, x + floor((w - 16) / 2), y + h - 4, 16, "Cancel", function() M = nil; S.sel, S.targets = nil, {}; S.redraw = true end)
    end
    m.esc = function() M = nil; S.sel, S.targets = nil, {}; S.redraw = true end
    M = m
    S.redraw = true
  end

  function S.choosePromo(from, to, pr)
    for _, m in ipairs(legalMoves()) do
      if m % 128 == from and floor(m / 128) % 128 == to and floor(m / 16384) % 8 == pr then playMove(uci(m)); return end
    end
  end

  local function clickBoard(sq)
    if game.result or T or side ~= game.color then return end
    local p = B[sq]
    local own = p ~= 0 and p ~= 7 and ((p < 8) == (game.color == 0))
    if S.sel and S.targets[sq] then
      local cands = {}
      for _, m in ipairs(legalMoves()) do
        if m % 128 == S.sel and floor(m / 128) % 128 == sq then cands[#cands + 1] = m end
      end
      if #cands > 1 then promoWindow(S.sel, sq); return end
      if #cands == 1 then playMove(uci(cands[1])) end
      return
    end
    if own and sq ~= S.sel then
      S.sel, S.targets = sq, {}
      for _, m in ipairs(legalMoves()) do
        if m % 128 == sq then S.targets[floor(m / 128) % 128] = true end
      end
    else
      S.sel, S.targets = nil, {}
    end
    S.redraw = true
  end

  ------------------------------------------------------------ network
  onNet = function(ev)
    local via, from, kind = ev[2], ev[3], ev[7]
    local up = computer.uptime()
    if kind == "HELLO" then
      local w = workers[from]
      local new = not alive(w)
      local id = ev[11]
      if id and id ~= "" then                         -- a server with two network cards answers twice: count it once
        for a, o in pairs(workers) do if a ~= from and o.id == id and heard(o) then return end end
      end
      if not w then w = {}; workers[from] = w end
      w.last, w.dead, w.entries, w.via, w.ver, w.id = up, false, ev[8], via, tonumber(ev[10]) or 1, id
      if new and S.open then drawTop(); pump() end
    elseif kind == "INFO" then
      local w = workers[from]
      if w and w.busy == ev[8] then w.nodes, w.last = tonumber(ev[9]) or w.nodes, up end
    elseif kind == "RES" then
      onResult(from, ev[8], ev[9], ev[10], ev[11])
    end
  end

  -- every pass of the main loop: the clock for the move, thinking servers that went quiet
  local lastPing, lastLive = 0, 0
  local function update()
    if not S.open then return end
    local up = computer.uptime()
    local t = T or ahead
    if t and not t.localMode then
      for addr, w in pairs(workers) do
        if w.busy and up - (w.last or 0) > CONFIG.WORKER_TIMEOUT then
          local job = t.jobs[w.busy]
          if job then for _, e in ipairs(job.list) do if e.job == w.busy then e.job = nil end end end
          t.jobs[w.busy] = nil
          w.busy, w.dead = nil, true
          say("Thinking server " .. addr:sub(1, 4) .. " stopped answering - its work went to the others.", C.red)
          pump()
        end
      end
    end
    if ahead and not ahead.halted and not ahead.done and up >= ahead.limit then
      releaseWorkers(ahead)                                     -- enough for one turn; kept in case it's played
      ahead.halted, ahead.stopped = true, up
      S.redraw = true
    elseif ahead and ahead.done and not ahead.stopped then ahead.stopped = up end
    if T and not T.localMode then
      if up >= T.deadline and (T.completed or T.bookMove or up >= T.deadline + T.budget) then
        -- the move it wanted to play just turned out worse: look for another a little longer (once)
        local first = T.sent and T.entries[1]
        local e, sc = nil, nil
        if first and first.ex then e, sc = bestPartial(T) end
        if e and not T.extended and T.prevScore and sc < T.prevScore - 40 then
          T.extended = true
          local more = 0.5 * LEVELS[game.level][2]
          T.deadline, T.budget = up + more, T.budget + more
        else finishThink() end
      elseif T.pos and not (T.done or T.forced or T.bookMove) and #workerList() == 0 then
        thinkHere()                                             -- every server is gone: finish it on this computer
      end
    end
    if S.aheadAt and up >= S.aheadAt then S.aheadAt = nil; startAhead() end
    if S.forfeitAsk and up >= S.forfeitAsk then S.forfeitAsk = nil; S.redraw = true end
    if S.startAt and up >= S.startAt and not M then
      S.startAt = nil
      if not T and not game.result and side ~= game.color then startThink() end
    end
    if up - lastPing >= 10 then lastPing = up; bcast("PING"); drawTop() end
    if S.redraw then draw()
    elseif T and up - lastLive >= 0.25 then lastLive = up; drawLive()
    elseif ahead and up - lastLive >= 1 then lastLive = up; drawEngine() end
  end

  local function input(name, a, b, c)
    if not S.open then return end
    if name == "touch" then
      local x, y = floor(a), floor(b)
      if M then hit(M.reg, x, y); return end
      if not hit(regions, x, y) then
        local sq = squareAt(x, y)
        if sq then clickBoard(sq) end
      end
    elseif name == "scroll" then
      if not M and a >= PX and b >= 18 and b <= 37 then
        local pairs_ = math.ceil(#game.sans / 2)
        S.scroll = math.max(0, math.min(math.max(0, pairs_ - MOVE_ROWS), S.scroll + c))
        S.redraw = true
      end
    elseif name == "key_down" then
      local code = b
      if M then
        if code == 50 and M.esc then M.esc()
        elseif (code == 28 or code == 156) and M.enter then M.enter() end
      elseif code == 50 then S.menu() end
    end
  end

  ------------------------------------------------------------ open / close
  local function start()
    S.open = true
    usePalette()
    local had = load()
    S.redraw = true
    bcast("PING")
    lastPing = computer.uptime()
    if game.result then
      say(game.resultText, C.gold)
    elseif not had then
      newGameWindow()
    elseif side ~= game.color then
      S.startAt = computer.uptime() + 1.5       -- give the thinking servers a moment to answer the PING
    end
    if had and not game.result then say("Welcome back - the game continues.", C.green) end
    draw()
  end
  function S.leave()
    cancelThink()
    save()
    S.open = false
    restorePalette()
    if env.onQuit then env.onQuit() end
  end
  local function cleanup()
    if S.open then cancelThink(); save() end
    S.open = false
    restorePalette()
  end

  return {
    start = start, update = update, input = input, net = onNet, cleanup = cleanup,
    drawFull = function() if S.open then draw() end end,
    active = function() return S.open end,
    busy = function() return S.open and (T ~= nil or S.startAt ~= nil) end,
    levels = LEVELS,
    -- for tests
    _game = function() return game end, _S = S, _think = function() return T, ahead end, _workers = workers,
  }
end

---------------------------------------------------------------- HEAD SERVER
local function runHead()
  local rgpu = component.gpu
  local gpu
  do
    local SW, SH = rgpu.getResolution()
    local P = 16777216                          -- colors packed as fg * P + bg
    local wc, wk, hc, hk = {}, {}, {}, {}       -- wanted / on screen: char, colors
    local lo, hi = {}, {}                       -- per row: columns touched since the last flush
    local cf, cb = 0xFFFFFF, 0x000000           -- colors the program has set
    local rf, rb                                -- colors the real GPU has
    local CH = "[\0-\127\194-\244][\128-\191]*" -- one UTF-8 character
    local function touch(y, a, b)
      if not lo[y] or a < lo[y] then lo[y] = a end
      if not hi[y] or b > hi[y] then hi[y] = b end
    end
    gpu = setmetatable({}, { __index = rgpu })
    function gpu.setForeground(c) local o = cf; cf = c; return o end
    function gpu.setBackground(c) local o = cb; cb = c; return o end
    function gpu.getForeground() return cf end
    function gpu.getBackground() return cb end
    function gpu.set(x, y, s, vertical)
      local k, i = cf * P + cb, 0
      if vertical then
        for ch in s:gmatch(CH) do
          local yy = y + i
          if yy >= 1 and yy <= SH and x >= 1 and x <= SW then
            local idx = (yy - 1) * SW + x
            wc[idx], wk[idx] = ch, k
            touch(yy, x, x)
          end
          i = i + 1
        end
      elseif y >= 1 and y <= SH then
        local base, first = (y - 1) * SW, nil
        for ch in s:gmatch(CH) do
          local xx = x + i
          if xx >= 1 and xx <= SW then wc[base + xx], wk[base + xx] = ch, k; first = first or xx end
          i = i + 1
        end
        if first then touch(y, first, min(SW, x + i - 1)) end
      end
      return true
    end
    -- one cell with explicit colors (the games draw thousands of these a frame:
    -- no pattern matching, no color state)
    function gpu.cell(x, y, ch, f, b)
      if x < 1 or x > SW or y < 1 or y > SH then return end
      local idx = (y - 1) * SW + x
      wc[idx], wk[idx] = ch, f * P + b
      if not lo[y] or x < lo[y] then lo[y] = x end
      if not hi[y] or x > hi[y] then hi[y] = x end
    end
    -- forget what is on the screen (after the palette changed): the next flush
    -- sends every cell again
    function gpu.invalidate()
      hc, hk = {}, {}
      for y = 1, SH do lo[y], hi[y] = 1, SW end
      rf, rb = nil, nil
    end
    function gpu.fill(x, y, w, h, ch)
      local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(1, y), min(SH, y + h - 1)
      if x1 > x2 or y1 > y2 then return true end
      local k = cf * P + cb
      ch = (ch or " "):match(CH) or " "
      for yy = y1, y2 do
        local base = (yy - 1) * SW
        for xx = x1, x2 do wc[base + xx], wk[base + xx] = ch, k end
        touch(yy, x1, x2)
      end
      return true
    end
    -- move a block of the screen (scrolling): the real GPU moves it in one call,
    -- and both copies of the screen move with it, so only new rows cost anything
    function gpu.copy(x, y, w, h, tx, ty)
      gpu.flush()                                -- the screen shows exactly what's wanted
      local ok = rgpu.copy(x, y, w, h, tx, ty)
      local x1, x2, y1, y2 = max(1, x), min(SW, x + w - 1), max(1, y), min(SH, y + h - 1)
      if x1 > x2 or y1 > y2 then return ok end
      local ys, ye, sy = y1, y2, 1
      if ty > 0 then ys, ye, sy = y2, y1, -1 end
      local xs, xe, sx = x1, x2, 1
      if tx > 0 then xs, xe, sx = x2, x1, -1 end
      for yy = ys, ye, sy do
        local dy = yy + ty
        if dy >= 1 and dy <= SH then
          local sb, db = (yy - 1) * SW, (dy - 1) * SW
          for xx = xs, xe, sx do
            local dx = xx + tx
            if dx >= 1 and dx <= SW then
              local a, b = sb + xx, db + dx
              wc[b], wk[b], hc[b], hk[b] = wc[a], wk[a], hc[a], hk[a]
            end
          end
        end
      end
      return ok
    end
    function gpu.setResolution(w, h)
      local ok = rgpu.setResolution(w, h)
      SW, SH = w, h
      wc, wk, hc, hk, lo, hi, rf, rb = {}, {}, {}, {}, {}, {}, nil, nil
      return ok
    end
    -- send what changed: runs of cells with the same colors become one gpu.set
    -- changed runs are collected first, then sent grouped by color: the GPU's
    -- setBackground / setForeground calls cost more than set, so each color
    -- pair is set once per flush instead of once per run
    local rx, ry, rs, rbg, rfg, ord = {}, {}, {}, {}, {}, {}
    local function byColor(a, b)
      if rbg[a] ~= rbg[b] then return rbg[a] < rbg[b] end
      return rfg[a] < rfg[b]
    end
    function gpu.flush()
      local n = 0
      for y = 1, SH do
        local a = lo[y]
        if a then
          local b = hi[y]
          lo[y], hi[y] = nil, nil
          local base, x = (y - 1) * SW, a
          while x <= b do
            local i = base + x
            local c, k = wc[i], wk[i]
            local hk0 = hk[i]
            if c ~= nil and (c ~= hc[i] or (k ~= hk0 and not (c == " " and hk0 and k % P == hk0 % P))) then
              local bgc = k % P
              local fgc = c ~= " " and (k - bgc) / P or nil
              local parts = { c }
              hc[i], hk[i] = c, k
              local x2 = x + 1
              while x2 <= b do
                local j = base + x2
                local cj, kj = wc[j], wk[j]
                if cj == nil or kj % P ~= bgc then break end
                if cj ~= " " then
                  local fj = (kj - bgc) / P
                  if fgc and fj ~= fgc then break end
                  fgc = fj
                end
                parts[#parts + 1] = cj
                hc[j], hk[j] = cj, kj
                x2 = x2 + 1
              end
              n = n + 1
              rx[n], ry[n], rs[n], rbg[n], rfg[n] = x, y, table.concat(parts), bgc, fgc or -1
              ord[n] = n
              x = x2
            else
              x = x + 1
            end
          end
        end
      end
      if n == 0 then return end
      for i = n + 1, #ord do ord[i] = nil end
      if n > 1 then table.sort(ord, byColor) end
      for k = 1, n do
        local i = ord[k]
        local bgc, fgc = rbg[i], rfg[i]
        if bgc ~= rb then rgpu.setBackground(bgc); rb = bgc end
        if fgc >= 0 and fgc ~= rf then rgpu.setForeground(fgc); rf = fgc end
        rgpu.set(rx[i], ry[i], rs[i])
        rs[i] = nil
      end
    end
  end

  local W, H = 160, 50
  local mw, mh = rgpu.maxResolution()
  if mw < W or mh < H then io.stderr:write("Lymanos Chess needs a tier 3 graphics card and screen (160x50).\n"); return end
  local oldW, oldH = rgpu.getResolution()
  gpu.setResolution(W, H)
  local cards = {}
  for addr in component.list("modem") do cards[#cards + 1] = component.proxy(addr) end
  local running = true
  local CH = makeChess({ gpu = gpu, rgpu = rgpu, modems = cards, saveFile = CONFIG.SAVE_FILE, player = "You",
                         ttShare = CONFIG.HEAD_RAM, onQuit = function() running = false end })
  math.randomseed(floor(computer.uptime() * 1000) + floor(os.clock() * 1000))
  CH.start()
  while running and CH.active() do
    CH.update()
    gpu.flush()
    local ev = table.pack(event.pull(CH.busy() and 0.05 or 0.5))
    local name = ev[1]
    if name == "interrupted" then running = false
    elseif name == "modem_message" then
      if ev[4] == CONFIG.PORT and ev[6] == "LCHESS" then CH.net(ev) end
    elseif name then CH.input(name, ev[3], ev[4], ev[5]) end
  end
  CH.cleanup()
  gpu.flush()
  gpu.setResolution(oldW, oldH)
  rgpu.setBackground(0x000000)
  rgpu.setForeground(0xFFFFFF)
  pcall(function() require("term").clear() end)
end

---------------------------------------------------------------- start
-- "module": the Lymanos Arcade loads this file to run the game in its game room
if MODE == "module" then return makeChess end
if MODE == "worker" then runWorker()
elseif MODE == "bench" then runBench()
elseif MODE == "install" then install()
else
  local ok, err = xpcall(runHead, debug.traceback)
  if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
end
