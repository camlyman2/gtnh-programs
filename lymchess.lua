--[[
  lymchess.lua  -  Lymanos Chess: play against an engine that thinks on
  several OpenComputers servers at once.

  One file, three ways to run it:
    lymchess            HEAD server: the game on its screen. It sends the
                        thinking to the worker servers and plays their answer.
    lymchess worker     THINKING server: waits for work from the head,
                        searches the moves it is given, sends back scores.
    lymchess bench      speed test for this computer (positions per second)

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

  How the work is split: the head lists every legal move and hands them out
  one at a time. Each thinking server looks at its move as far ahead as the
  time allows and answers "this move is worth X". The first (most likely)
  move is searched first to get a score to beat; the others are then only
  checked against that score, which is much faster. Search depth goes up
  one step at a time until the time for the move runs out.

  Start a thinking server automatically: on that server run
      lymchess install
  (adds "lymchess worker" to /home/.shrc, so it starts when the server boots).

  Files: /home/lymchess_game.dat (the game in progress, on the head)
  Exit: the Quit button or Ctrl+C.
]]

local ARGS = { ... }
local MODE = tostring(ARGS[1] or ""):lower()

local CONFIG = {
  PORT = 4060,                 -- the same on the head and every thinking server
  LEVEL = 4,                   -- starting level (1-6), changed in the game
  SAVE_FILE = "/home/lymchess_game.dat",
  WORKER_RAM = 0.55,           -- part of a thinking server's free RAM used to remember positions
  HEAD_RAM = 0.25,             -- the same for the head (used when it thinks alone)
  WORKER_TIMEOUT = 8,          -- seconds without a word from a busy thinking server = gone
  BOOK = true,                 -- play known opening moves instantly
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
-- best first.
local function searchRoot(depth, moves, scores, exact)
  BASE[1] = 0
  local alpha, best, bestM = -INF, -INF, nil
  for i, m in ipairs(moves) do
    if make(m) then
      local s
      if i == 1 or exact then s = -search(depth - 1, -INF, exact and INF or -alpha, 1, true)
      else
        s = -search(depth - 1, -alpha - 1, -alpha, 1, true)
        if s > alpha and not stopFlag then s = -search(depth - 1, -INF, -alpha, 1, true) end
      end
      unmake()
      if stopFlag then return nil end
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
--   worker -> head  HELLO, entries, busy        I'm a thinking server
--   head -> worker  JOB, id, pos, game moves, root moves, depth, alpha, beta
--                   (one or more root moves, all searched with the same window)
--   worker -> head  INFO, id, nodes             still working (once a second)
--   worker -> head  RES, id, scores, nodes, lines   (a score, "stop" or "bad" per root move;
--                                                   lines: the expected line of each, ";" between)
--   head -> all     STOP, pos                   drop the work for that position
--   head -> worker  CANCEL, id                  drop that job (no longer needed)
local function runWorker()
  local modem = findModem()
  if not modem then io.stderr:write("lymchess worker: no network card found.\n"); return end
  modem.open(CONFIG.PORT)
  local entries = ttFromRam(CONFIG.WORKER_RAM)
  local function say(s) pcall(print, s) end
  local function send(to, ...) pcall(modem.send, to, CONFIG.PORT, "LCHESS", ...) end
  local queue, cur, posId = {}, nil, nil
  local quit = false
  local lastYield, lastInfo = os.clock(), 0
  local doneJobs, doneNodes = 0, 0

  local function hello(to)
    if to then send(to, "HELLO", entries, cur and 1 or 0)
    else pcall(modem.broadcast, CONFIG.PORT, "LCHESS", "HELLO", entries, 0) end
  end
  local function handle(ev)
    if ev[1] == "interrupted" then quit = true; stopFlag = true; return end
    if ev[1] ~= "modem_message" or ev[4] ~= CONFIG.PORT or ev[6] ~= "LCHESS" then return end
    local from, kind = ev[3], ev[7]
    if kind == "PING" then hello(from)
    elseif kind == "CANCEL" then
      if cur and ev[8] == cur.id then stopFlag = true; cur.cancel = true end
      for i = #queue, 1, -1 do
        if queue[i].id == ev[8] then send(queue[i].from, "RES", queue[i].id, "stop", 0, ""); table.remove(queue, i) end
      end
    elseif kind == "STOP" then
      if cur and ev[8] == cur.pos then stopFlag = true; cur.cancel = true end
      for i = #queue, 1, -1 do
        if queue[i].pos == ev[8] then send(queue[i].from, "RES", queue[i].id, "stop", 0, ""); table.remove(queue, i) end
      end
    elseif kind == "JOB" then
      queue[#queue + 1] = { from = from, id = ev[8], pos = ev[9], moves = ev[10], move = ev[11],
                            depth = tonumber(ev[12]) or 1, a = tonumber(ev[13]) or -INF, b = tonumber(ev[14]) or INF }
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
      if up - lastInfo >= 1 then lastInfo = up; send(cur.from, "INFO", cur.id, nodes) end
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
      local j = table.remove(queue, 1)
      local ok = true
      if j.pos ~= posId then
        local list = {}
        for u in tostring(j.moves or ""):gmatch("%S+") do list[#list + 1] = u end
        ok = replay(list)
        posId = ok and j.pos or nil
      end
      cur = { id = j.id, from = j.from, pos = j.pos, start = computer.uptime() }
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
      send(j.from, "RES", j.id, table.concat(scores, " "), total, table.concat(lines, ";"))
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

---------------------------------------------------------------- HEAD SERVER
local function runHead()

  -- SCREEN BUFFER: every app draws into a copy of the screen kept in memory, and
  -- gpu.flush() (once per main-loop pass) sends only the cells that changed to
  -- the real GPU. The screen never shows a half-drawn frame - no flicker - and
  -- redrawing a whole window only costs the cells that actually changed.
  -- (~0.5 MB: two copies of the 160x50 screen.)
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
  local modem = findModem()
  if modem then modem.open(CONFIG.PORT) end
  ttFromRam(CONFIG.HEAD_RAM)

  local C = {
    top = 0x1E1E1E, bg = 0x2D2D2D, card = 0x3C3C3C, card2 = 0x4B4B4B, text = 0xF0F0F0, dim = 0x9C9C9C,
    green = 0x6DB33F, red = 0xD84040, gold = 0xF0C040, blue = 0x4A90D9, white = 0xFFFFFF, black = 0x000000,
    light = 0xEEEED2, dark = 0x769656, lastL = 0xF6F680, lastD = 0xBACA44, selL = 0xF7EC74, selD = 0xDAC34B,
    check = 0xE04848, hintL = 0xA8C8F0, hintD = 0x6890C8, dot = 0x2E4A22,
    wFill = 0xFFFFFF, wLine = 0x000000, bFill = 0x1A1A1A, bLine = 0x9A9A9A,
  }

  ------------------------------------------------------------ drawing kit
  local curFG, curBG
  local function fg(c) if c ~= curFG then gpu.setForeground(c); curFG = c end end
  local function bg(c) if c ~= curBG then gpu.setBackground(c); curBG = c end end
  local function text(x, y, s, f, b) if b then bg(b) end; if f then fg(f) end; gpu.set(x, y, s) end
  local function fill(x, y, w, h, c) if w > 0 and h > 0 then bg(c); gpu.fill(x, y, w, h, " ") end end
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
  local function region(x, y, w, h, fn) regions[#regions + 1] = { x = x, y = y, w = w, h = h, fn = fn } end
  local function btn(x, y, w, label, fn, col, fcol)
    fill(x, y, w, 3, col or C.card2)
    textW(x, y + 1, w, label, fcol or C.text, col or C.card2, "center")
    if fn then region(x, y, w, 3, fn) end
  end

  -- pieces: 10x10 pixel pictures drawn with half blocks (2 pixels per character)
  local HALF = unicode.char(0x2580)
  local SPR = {
    { "..........", "....xx....", "...xxxx...", "...xxxx...", "....xx....", "...xxxx...", "....xx....", "...xxxx...", "..xxxxxx..", ".........." },
    { "..........", "....x.....", "...xxxx...", "..xxxxxx..", ".xx.xxxx..", "....xxxx..", "...xxxxx..", "..xxxxxx..", ".xxxxxxxx.", ".........." },
    { "..........", "....xx....", "...x.xx...", "...xx.x...", "...xxxx...", "....xx....", "...xxxx...", "..xxxxxx..", ".xxxxxxxx.", ".........." },
    { "..........", "..x.xx.x..", "..xxxxxx..", "...xxxx...", "...xxxx...", "...xxxx...", "...xxxx...", "..xxxxxx..", ".xxxxxxxx.", ".........." },
    { "..........", ".x..xx..x.", ".xx.xx.xx.", "..xxxxxx..", "..xxxxxx..", "...xxxx...", "...xxxx...", "..xxxxxx..", ".xxxxxxxx.", ".........." },
    { "....xx....", "...xxxx...", "....xx....", "..xxxxxx..", ".xxxxxxxx.", "..xxxxxx..", "...xxxx...", "..xxxxxx..", ".xxxxxxxx.", ".........." },
  }
  local MASK = {}
  for t = 1, 6 do
    local body, line = {}, {}
    for y = 1, 10 do for x = 1, 10 do if SPR[t][y]:sub(x, x) == "x" then body[y * 16 + x] = true end end end
    for y = 1, 10 do for x = 1, 10 do
      local k = y * 16 + x
      if not body[k] and (body[k - 16] or body[k + 16] or body[k - 1] or body[k + 1]) then line[k] = true end
    end end
    MASK[t] = { body = body, line = line }
  end
  local CV = {}
  local function render(sx, sy)            -- the 10x10 picture in CV to the screen (10 x 5 characters)
    for r = 0, 4 do
      local x = 1
      while x <= 10 do
        local t, b = CV[(r * 2) * 10 + x], CV[(r * 2 + 1) * 10 + x]
        local x2 = x + 1
        while x2 <= 10 and CV[(r * 2) * 10 + x2] == t and CV[(r * 2 + 1) * 10 + x2] == b do x2 = x2 + 1 end
        if t == b then bg(t); gpu.set(sx + x - 1, sy + r, string.rep(" ", x2 - x))
        else bg(b); fg(t); gpu.set(sx + x - 1, sy + r, string.rep(HALF, x2 - x)) end
        x = x2
      end
    end
  end

  ------------------------------------------------------------ the game
  local game = { moves = {}, sans = {}, color = 0, level = CONFIG.LEVEL, flipped = false, result = nil }
  local S = { sel = nil, targets = {}, hint = nil, msg = nil, msgCol = nil, scroll = 0, chooser = nil, promo = nil,
              last = nil, running = true }
  local workers = {}
  local T = nil                     -- the engine's current think
  local jobSeq, posSeq = 0, 0

  local function save()
    local f = io.open(CONFIG.SAVE_FILE, "w")
    if f then
      f:write(serialization.serialize({ v = 1, moves = game.moves, color = game.color, level = game.level, flipped = game.flipped, resigned = game.resigned }))
      f:close()
    end
  end
  local RESULT = { mate = "Checkmate", stalemate = "Stalemate - draw", fifty = "Draw by the 50-move rule",
                   repetition = "Draw by threefold repetition", material = "Draw - not enough pieces to mate" }
  local function setResult()
    if game.resigned then
      game.result = game.color == 0 and "0-1" or "1-0"
      game.resultText = "You forfeited - the engine wins."
      return
    end
    local st = gameStatus()
    if not st then game.result = nil; return end
    if st == "mate" then
      local winner = 1 - side
      game.result = (winner == 0 and "1-0" or "0-1")
      game.resultText = "Checkmate - " .. (winner == game.color and "you win!" or "the engine wins.")
    else
      game.result, game.resultText = "1/2-1/2", RESULT[st]
    end
  end
  -- rebuild the position (and the move names) from the move list
  -- pieces taken so far, per side that took them (by piece type 1-5)
  function S.noteCapture()
    local c = Ucap[sp]
    if c and c ~= 0 then
      local t = game.caps[1 - side]          -- side already switched: the mover is 1 - side
      t[c % 8] = (t[c % 8] or 0) + 1
    end
  end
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
      S.noteCapture()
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
    rebuild({})                                   -- a fresh game unless a saved one loads below
    local f = io.open(CONFIG.SAVE_FILE, "r")
    if not f then return end
    local s = f:read("*a"); f:close()
    local ok, t = pcall(serialization.unserialize, s)
    if ok and type(t) == "table" and type(t.moves) == "table" then
      game.color = t.color == 1 and 1 or 0
      game.level = math.max(1, math.min(#LEVELS, tonumber(t.level) or CONFIG.LEVEL))
      game.flipped = t.flipped == true
      game.resigned = t.resigned == true
      rebuild(t.moves)
    end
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
  -- a line of uci moves from the current position, as move names
  local function sanLine(list, maxN)
    local out, made = {}, 0
    for i, u in ipairs(list or {}) do
      if i > maxN then break end
      local m = findUci(u)
      if not m then break end
      out[#out + 1] = san(m)
      make(m); made = made + 1
    end
    for _ = 1, made do unmake() end
    return table.concat(out, " ")
  end
  local function alive(w) return w and not w.dead and computer.uptime() - (w.last or -1e9) < 25 end
  local function workerList()
    local list = {}
    for addr, w in pairs(workers) do if alive(w) then list[#list + 1] = addr end end
    table.sort(list)
    return list
  end

  ------------------------------------------------------------ drawing
  local BX, BY, SW, SH = 6, 4, 10, 5
  local PX, PW = 90, 68
  local function squareXY(sq)
    local i = IDX[sq]
    local f, r = i % 8, floor(i / 8)
    if game.flipped then f, r = 7 - f, 7 - r end
    return BX + f * SW, BY + r * SH
  end
  local function squareAt(x, y)
    if x < BX or x >= BX + 8 * SW or y < BY or y >= BY + 8 * SH then return nil end
    local f, r = floor((x - BX) / SW), floor((y - BY) / SH)
    if game.flipped then f, r = 7 - f, 7 - r end
    return SQ64[r * 8 + f + 1]
  end
  local function drawSquare(sq)
    local i = IDX[sq]
    local light = (i % 8 + floor(i / 8)) % 2 == 0
    local base = light and C.light or C.dark
    if S.last and (sq == S.last[1] or sq == S.last[2]) then base = light and C.lastL or C.lastD end
    if S.hint and (sq == S.hint[1] or sq == S.hint[2]) then base = light and C.hintL or C.hintD end
    if sq == S.sel then base = light and C.selL or C.selD end
    local p = B[sq]
    if (p == 6 or p == 14) and attacked(sq, p == 6 and 1 or 0) then base = C.check end
    for k = 1, 100 do CV[k] = base end
    if p ~= 0 then
      local t, white = p % 8, p < 8
      local m = MASK[t]
      local lc, fc = white and C.wLine or C.bLine, white and C.wFill or C.bFill
      for k in pairs(m.line) do CV[(floor(k / 16) - 1) * 10 + k % 16] = lc end
      for k in pairs(m.body) do CV[(floor(k / 16) - 1) * 10 + k % 16] = fc end
    end
    if S.targets[sq] then
      if p ~= 0 then
        for _, xy in ipairs({ { 1, 1 }, { 2, 1 }, { 1, 2 }, { 10, 1 }, { 9, 1 }, { 10, 2 }, { 1, 10 }, { 2, 10 }, { 1, 9 }, { 10, 10 }, { 9, 10 }, { 10, 9 } }) do
          CV[(xy[2] - 1) * 10 + xy[1]] = C.dot
        end
      else
        for y = 5, 6 do for x = 5, 6 do CV[(y - 1) * 10 + x] = C.dot end end
      end
    end
    local x, y = squareXY(sq)
    render(x, y)
  end
  local function drawBoard()
    fill(BX - 3, BY - 1, 8 * SW + 6, 8 * SH + 3, C.bg)
    for i = 1, 64 do drawSquare(SQ64[i]) end
    for k = 0, 7 do
      local r = game.flipped and k + 1 or 8 - k
      text(BX - 2, BY + k * SH + 2, tostring(r), C.dim, C.bg)
      local f = game.flipped and 7 - k or k
      text(BX + k * SW + 4, BY + 8 * SH, string.char(97 + f), C.dim, C.bg)
    end
  end

  local function engineName() return "Lymanos Engine" end
  local function drawTop()
    fill(1, 1, W, 2, C.top)
    text(3, 1, "LYMANOS CHESS", C.gold, C.top)
    text(17, 1, "  vs. the Lymanos engine", C.dim, C.top)
    local list = workerList()
    local s = #list == 0 and "no thinking servers found" or (#list .. " thinking server" .. (#list == 1 and "" or "s") .. " online")
    local x = W - 2 - unicode.len(s) - 2 * math.max(1, #list)
    for i = 1, #list do text(x + (i - 1) * 2, 1, "●", C.green, C.top) end
    if #list == 0 then text(x, 1, "●", C.red, C.top) end
    textW(W - 2 - unicode.len(s), 1, unicode.len(s), s, C.dim, C.top)
  end

  local function drawCard(y, h) fill(PX, y, PW, h, C.card) end
  local PTS = { 1, 3, 3, 5, 9 }
  local LET = { "P", "N", "B", "R", "Q" }
  local function material(color)
    local n = 0
    for t = 1, 5 do n = n + cnt[t + color * 8] * PTS[t] end
    return n
  end
  -- "Captured 4: Q B N×2" on the left, "Material 31  +5" on the right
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
    textW(PX + 4, y, 44, s, C.dim, C.card)
    local mine, theirs = material(color), material(1 - color)
    local d = mine - theirs
    local ds = d > 0 and ("  +" .. d) or ""
    local ms = "Material " .. mine
    textW(PX + 48, y, PW - 50 - unicode.len(ds), ms, C.dim, C.card, "right")
    if d > 0 then text(PX + PW - 2 - unicode.len(ds), y, ds, C.green, C.card) end
  end
  local function drawPlayers()
    local lv = LEVELS[game.level]
    local engineColor = 1 - game.color
    drawCard(4, 3)
    text(PX + 2, 5, "●", engineColor == 0 and C.white or C.black, C.card)
    text(PX + 4, 5, engineName(), C.text, C.card)
    textW(PX + 30, 5, PW - 32, lv[1] .. " · " .. lv[2] .. " s a move", C.dim, C.card, "right")
    drawCaptures(6, engineColor)
    drawCard(38, 3)
    text(PX + 2, 39, "●", game.color == 0 and C.white or C.black, C.card)
    text(PX + 4, 39, "You", C.text, C.card)
    textW(PX + 30, 39, PW - 32, "playing " .. (game.color == 0 and "White" or "Black"), C.dim, C.card, "right")
    drawCaptures(40, game.color)
  end

  local function drawEval()
    local w = PW
    fill(PX, 8, w, 1, C.bg)
    local white = (T and T.completed and T.completed.white) or S.lastScore
    if not white then textW(PX, 8, w, "evaluation appears once the engine has thought", C.dim, C.bg, "center"); return end
    local frac = 1 / (1 + 10 ^ (-white / 400))
    if abs(white) >= MATE - 200 then frac = white > 0 and 1 or 0 end
    local n = floor(frac * w + 0.5)
    fill(PX, 8, n, 1, C.white)
    fill(PX + n, 8, w - n, 1, C.black)
    local label = scoreText(white)
    if n >= w / 2 then text(PX + 1, 8, label, C.black, C.white) else text(PX + w - unicode.len(label) - 1, 8, label, C.white, C.black) end
  end

  local function drawEngine()
    local y0 = 10
    drawCard(y0, 9)
    local list = workerList()
    if not T then
      textW(PX + 2, y0, PW - 4, "Engine", C.gold, C.card)
      if game.result then textW(PX + 2, y0 + 2, PW - 4, "The game is over.", C.dim, C.card)
      elseif side == game.color then textW(PX + 2, y0 + 2, PW - 4, "Your move - click a piece, then where it goes.", C.text, C.card)
      else textW(PX + 2, y0 + 2, PW - 4, "Waiting.", C.dim, C.card) end
      if S.lastInfo then
        textW(PX + 2, y0 + 4, PW - 4, S.lastInfo, C.dim, C.card)
      end
    else
      local up = computer.uptime()
      local el = up - T.start
      textW(PX + 2, y0, PW - 4, T.purpose == "hint" and "Finding a hint for you..." or "Thinking...", C.gold, C.card)
      textW(PX + 30, y0, PW - 32, T.localMode and "on this computer" or (#list .. " thinking servers"), C.dim, C.card, "right")
      local bw = PW - 4
      local frac = math.min(1, el / math.max(0.1, T.budget))
      fill(PX + 2, y0 + 1, bw, 1, C.card2)
      fill(PX + 2, y0 + 1, floor(frac * bw + 0.5), 1, C.green)
      if T.bookMove then
        textW(PX + 2, y0 + 3, PW - 4, "Playing a known opening move.", C.text, C.card)
      else
        local total = T.nodesDone
        for _, a in ipairs(list) do local w = workers[a]; if w.busy then total = total + (w.nodes or 0) end end
        local nps = el > 0.2 and total / el or 0
        textW(PX + 2, y0 + 3, PW - 4, string.format("Depth %d   %s positions   %s/s", T.completed and T.completed.depth or 0,
          tostring(total), nps >= 1000 and string.format("%.1fk", nps / 1000) or tostring(floor(nps))), C.text, C.card)
        if T.completed and T.completed.bestSan then
          textW(PX + 2, y0 + 4, PW - 4, "Evaluation: " .. scoreText(T.completed.white) .. " for White", C.text, C.card)
        end
        for i, a in ipairs(list) do
          if i > 3 then break end
          local w = workers[a]
          local s = w.busy and ("searching  " .. tostring(w.nodes or 0) .. " positions") or "idle"
          text(PX + 2, y0 + 5 + i, "●", w.busy and C.green or C.dim, C.card)
          textW(PX + 4, y0 + 5 + i, PW - 6, "server " .. a:sub(1, 4) .. "   " .. s, C.dim, C.card)
        end
      end
    end
  end

  local function drawMoves()
    local y0, rows = 20, 17
    drawCard(y0, rows + 1)
    if S.chooser then
      local c = S.chooser
      textW(PX + 2, y0, PW - 4, "New game", C.gold, C.card)
      textW(PX + 2, y0 + 2, PW - 4, "Play as:", C.text, C.card)
      local opts = { { "w", "White" }, { "b", "Black" }, { "r", "Random" } }
      for i, o in ipairs(opts) do
        local on = c.color == o[1]
        btn(PX + 2 + (i - 1) * 22, y0 + 3, 20, o[2], function() c.color = o[1]; S.redraw = true end, on and C.green or C.card2)
      end
      textW(PX + 2, y0 + 7, PW - 4, "Level:", C.text, C.card)
      btn(PX + 2, y0 + 8, 5, "<", function() c.level = math.max(1, c.level - 1); S.redraw = true end)
      local lv = LEVELS[c.level]
      fill(PX + 8, y0 + 8, 40, 3, C.card2)
      textW(PX + 8, y0 + 9, 40, lv[1] .. "  (" .. lv[2] .. " s a move)", C.text, C.card2, "center")
      btn(PX + 49, y0 + 8, 5, ">", function() c.level = math.min(#LEVELS, c.level + 1); S.redraw = true end)
      btn(PX + 2, y0 + 13, 30, "Start", function() S.startNew() end, C.green)
      btn(PX + 34, y0 + 13, 20, "Cancel", function() S.chooser = nil; S.redraw = true end)
      return
    end
    if S.promo then
      textW(PX + 2, y0, PW - 4, "Promote your pawn to:", C.gold, C.card)
      local names = { { 5, "Queen" }, { 4, "Rook" }, { 3, "Bishop" }, { 2, "Knight" } }
      for i, n in ipairs(names) do
        btn(PX + 2 + (i - 1) * 16, y0 + 2, 15, n[2], function() S.choosePromo(n[1]) end, i == 1 and C.green or C.card2)
      end
      btn(PX + 2, y0 + 6, 20, "Cancel", function() S.promo = nil; S.sel = nil; S.targets = {}; S.redraw = true end)
      return
    end
    textW(PX + 2, y0, PW - 4, "Moves", C.gold, C.card)
    local pairs_ = math.ceil(#game.sans / 2)
    local first = math.max(1, pairs_ - rows + 2 - S.scroll)
    for r = 1, rows - 1 do
      local i = first + r - 1
      local y = y0 + r
      if i <= pairs_ then
        local wm, bm = game.sans[i * 2 - 1], game.sans[i * 2]
        local lastIdx = #game.sans
        textW(PX + 2, y, 6, i .. ".", C.dim, C.card)
        textW(PX + 8, y, 14, wm or "", (i * 2 - 1 == lastIdx) and C.gold or C.text, C.card)
        textW(PX + 23, y, 14, bm or "", (i * 2 == lastIdx) and C.gold or C.text, C.card)
      end
    end
    if game.result then
      textW(PX + 40, y0 + 2, PW - 42, game.result, C.gold, C.card, "center")
      textW(PX + 40, y0 + 3, PW - 42, game.resultText or "", C.text, C.card, "center")
    end
  end

  local function drawButtons()
    local y = 42
    btn(PX, y, 16, "New game", function() S.chooser = { color = game.color == 0 and "w" or "b", level = game.level }; S.redraw = true end)
    btn(PX + 17, y, 16, "Undo", function() S.undo() end)
    if S.forfeitAsk and computer.uptime() < S.forfeitAsk then
      btn(PX + 34, y, 16, "Sure? Forfeit", function() S.forfeit() end, C.red)
    else
      btn(PX + 34, y, 16, "Forfeit", function()
        if game.result then return end
        S.forfeitAsk = computer.uptime() + 4; S.redraw = true
      end)
    end
    btn(PX + 51, y, 17, "Flip board", function() game.flipped = not game.flipped; save(); S.redraw = true end)
    fill(PX, 46, PW, 1, C.bg)
    text(PX, 46, "Level:", C.dim, C.bg)
    text(PX + 7, 46, " < ", C.text, C.card2)
    region(PX + 7, 46, 3, 1, function() game.level = math.max(1, game.level - 1); save(); S.redraw = true end)
    local lv = LEVELS[game.level]
    textW(PX + 10, 46, 26, lv[1] .. " (" .. lv[2] .. " s)", C.text, C.card, "center")
    text(PX + 36, 46, " > ", C.text, C.card2)
    region(PX + 36, 46, 3, 1, function() game.level = math.min(#LEVELS, game.level + 1); save(); S.redraw = true end)
    text(PX + PW - 8, 46, "  Quit  ", C.text, C.red)
    region(PX + PW - 8, 46, 8, 1, function() S.running = false end)
  end

  local function drawStatus()
    fill(1, 48, W, 3, C.top)
    local m = S.msg or (game.result and game.resultText) or
      (T and "The engine is thinking." or (side == game.color and "Your move." or ""))
    textW(3, 49, W - 40, m, S.msgCol or C.text, C.top)
    textW(W - 36, 49, 34, "port " .. CONFIG.PORT .. (modem and "" or "  (no network card!)"), C.dim, C.top, "right")
  end

  local function draw()
    regions = {}
    fill(1, 3, W, 45, C.bg)
    drawTop()
    drawBoard()
    drawPlayers()
    drawEval()
    drawEngine()
    drawMoves()
    drawButtons()
    drawStatus()
    S.redraw = false
  end
  local function drawLive()        -- while thinking: only the parts that change
    drawTop(); drawEval(); drawEngine(); drawStatus()
  end

  ------------------------------------------------------------ the engine's thinking (split across servers)
  local function send(to, ...) if modem then pcall(modem.send, to, CONFIG.PORT, "LCHESS", ...) end end
  local function bcast(...) if modem then pcall(modem.broadcast, CONFIG.PORT, "LCHESS", ...) end end

  local finishThink   -- forward
  -- names and score of a finished search depth, worked out while the board is at the start position
  local function describe(c)
    c.white = (side == 0) and c.score or -c.score
    c.bestSan = sanLine({ c.u }, 1)
    c.lineSan = sanLine(c.line or { c.u }, 6)
    return c
  end
  local function bestExact()
    local b, be = nil, nil
    for _, e in ipairs(T.entries) do if e.ex and (not b or e.ex > b) then b, be = e.ex, e end end
    return b, be
  end
  -- the next piece of work: which moves, and the score window to search them with.
  -- "Is it better than the best?" checks are cheap, so several go in one job
  -- (each job costs a network round trip).
  local function nextTask(nIdle)
    local bx = bestExact()
    local first = T.entries[1]
    if not first.ex and not first.job then return { first }, -INF, INF end
    local open, win = {}, nil
    for i = 2, #T.entries do
      local e = T.entries[i]
      if not e.job and not e.ex and not (bx and e.ub and e.ub <= bx) then
        if e.lb then return { e }, bx or (e.lb - 1), INF              -- beats the best: find its real score
        elseif bx then
          if not (e.ub and e.ub <= bx) then open[#open + 1] = e; win = bx end
        else
          local g = (T.prevScore or 0) - 30                           -- a guess while the first move runs
          if not (e.ub and e.ub <= g) then open[#open + 1] = e; win = g end
        end
      end
    end
    if #open == 0 then return nil end
    local per = math.max(1, math.min(8, math.ceil(#open / math.max(1, nIdle) / 2)))
    local batch = {}
    for i = 1, math.min(per, #open) do batch[i] = open[i] end
    return batch, win, win + 1
  end
  local function pump()
    if not T or T.localMode or T.localPhase or T.bookMove or T.forced then return end
    local idle = {}
    for _, addr in ipairs(workerList()) do if not workers[addr].busy then idle[#idle + 1] = addr end end
    for k, addr in ipairs(idle) do
      local w = workers[addr]
      local list, a, b = nextTask(#idle - k + 1)
      if not list then return end
      jobSeq = jobSeq + 1
      local us = {}
      for i, e in ipairs(list) do e.job = jobSeq; us[i] = e.u end
      T.jobs[jobSeq] = { list = list, a = a, b = b, depth = T.depth, w = addr }
      w.busy, w.nodes, w.last = jobSeq, 0, computer.uptime()
      w.cur = #list == 1 and sanLine({ list[1].u }, 1) or (#list .. " moves")
      send(addr, "JOB", jobSeq, T.pos, T.movesStr, table.concat(us, " "), T.depth, a, b)
    end
  end
  local function depthDone()
    local bx, be = bestExact()
    if not bx then return end
    for _, e in ipairs(T.entries) do if not e.ex and not (e.ub and e.ub <= bx) then return end end
    T.completed = describe({ u = be.u, score = bx, depth = T.depth, line = be.line })
    T.prevScore = bx
    table.sort(T.entries, function(a, b)
      if a == be then return true elseif b == be then return false end
      return (a.ex or a.ub or -INF) > (b.ex or b.ub or -INF)
    end)
    for _, e in ipairs(T.entries) do e.ex, e.ub, e.lb, e.line, e.job = nil, nil, nil, nil, nil end
    -- work still running for this depth is no longer needed
    for id, job in pairs(T.jobs) do send(job.w, "CANCEL", id) end
    T.depth = T.depth + 1
    local el = computer.uptime() - T.start
    if T.depth > T.maxDepth or el > 0.5 * T.budget or abs(bx) >= MATE - 200 then finishThink() end
  end
  local function onResult(from, id, res, n, lines)
    local w = workers[from]
    if w then
      if w.busy == id then w.busy, w.nodes = nil, 0 end
      w.last = computer.uptime()
    end
    local job = T and T.jobs[id]
    if not job then pump(); return end
    T.jobs[id] = nil
    T.nodesDone = T.nodesDone + (tonumber(n) or 0)
    local scores, ls = {}, {}
    for x in tostring(res or ""):gmatch("%S+") do scores[#scores + 1] = x end
    for x in (tostring(lines or "") .. ";"):gmatch("([^;]*);") do ls[#ls + 1] = x end
    for i, e in ipairs(job.list) do
      if e.job == id then e.job = nil end
      local s = tonumber(scores[i])
      if job.depth == T.depth then
        if s then
          if s <= job.a then e.ub = math.min(e.ub or INF, s)
          elseif s >= job.b then e.lb = math.max(e.lb or -INF, s)
          else
            e.ex = s
            local l = {}
            for u in tostring(ls[i] or ""):gmatch("%S+") do l[#l + 1] = u end
            e.line = l
          end
        elseif scores[i] == "bad" then e.ex = -INF + 1 end
      end
    end
    if job.depth == T.depth then depthDone() end
    if T then pump() end
  end

  -- search on this computer: the whole move when no thinking server is online,
  -- and the first quick depths always (they take less time than a network trip)
  local function searchHere(maxDepth, timeShare)
    local lastY = os.clock()
    local onNet_ = S.onNet
    poll = function()
      if os.clock() - lastY < 0.3 then return end
      lastY = os.clock()
      while true do
        local ev = table.pack(computer.pullSignal(0))
        if ev.n == 0 or ev[1] == nil then break end
        if ev[1] == "interrupted" then stopFlag = true; S.running = false end
        if ev[1] == "modem_message" and ev[4] == CONFIG.PORT and ev[6] == "LCHESS" then onNet_(ev) end
      end
      if computer.uptime() >= T.deadline and T.completed then stopFlag = true end
      drawLive(); gpu.flush()
    end
    local moves, scores = {}, {}
    for _, e in ipairs(T.entries) do moves[#moves + 1] = e.m end
    nodes, stopFlag = 0, false
    local reached = 0
    for depth = 1, maxDepth do
      local m, s = searchRoot(depth, moves, scores, depth == 1)
      T.nodesDone = T.nodesDone + nodes
      nodes = 0
      if not m then break end
      make(m)
      local line = pvLine(6)
      unmake()
      table.insert(line, 1, uci(m))
      T.completed = describe({ u = uci(m), score = s, depth = depth, line = line })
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
    return reached
  end
  local function thinkHere()
    T.localMode = true
    drawLive(); gpu.flush()
    searchHere(T.maxDepth, 0.5)
    finishThink()
  end
  local playMove   -- forward
  local function startThink(purpose)
    local lv = LEVELS[game.level]
    local up = computer.uptime()
    local list = legalMoves()
    if #list == 0 then return end
    S.hint = nil
    if purpose == "move" and CONFIG.BOOK and game.level >= 2 then
      local u = bookMove(game.moves)
      if u and findUci(u) then
        T = { purpose = purpose, bookMove = u, start = up, deadline = up + 0.8, budget = 0.8, nodesDone = 0, entries = {}, jobs = {}, d1 = {} }
        return
      end
    end
    posSeq = posSeq + 1
    T = { purpose = purpose, pos = posSeq .. "-" .. math.random(10000, 99999), movesStr = table.concat(game.moves, " "),
          start = up, deadline = up + lv[2], budget = lv[2], maxDepth = lv[3], rnd = lv[4],
          entries = {}, depth = 1, jobs = {}, nodesDone = 0, d1 = {} }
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
    T.localPhase = false
    if not T then return end
    if reached >= T.maxDepth or (T.completed and abs(T.completed.score) >= MATE - 200) then finishThink(); return end
    T.depth = reached + 1
    pump()
  end

  local function cancelThink()
    if T and T.pos and not T.localMode then bcast("STOP", T.pos) end
    T = nil
  end

  finishThink = function()
    if not T then return end
    local t = T
    if t.pos and not t.localMode then bcast("STOP", t.pos) end
    local u = t.bookMove or (t.completed and t.completed.u)
    if not u then                                   -- nothing finished in time: the best guess so far
      local bx, be = bestExact()
      u = be and be.u or t.entries[1].u
    end
    -- the easy levels sometimes pick a slightly worse move on purpose
    if t.rnd and t.rnd > 0 and t.purpose == "move" and t.d1[u] and abs(t.d1[u]) < MATE - 200 then
      local best, cands = t.d1[u], {}
      for mu, sc in pairs(t.d1) do if sc >= best - t.rnd then cands[#cands + 1] = mu end end
      if #cands > 0 then u = cands[math.random(#cands)] end
    end
    if t.completed and t.completed.score then
      S.lastScore = t.completed.white
      local el = computer.uptime() - t.start
      S.lastInfo = string.format("Last move: depth %d, %s positions in %.1f s", t.completed.depth, tostring(t.nodesDone), el)
      S.lastLine = t.completed.lineSan
    elseif t.bookMove then
      S.lastInfo, S.lastLine = "Last move: from the opening book", nil
    end
    T = nil
    if t.purpose == "move" then playMove(u)
    else
      local m = findUci(u)
      if m then
        S.hint = { m % 128, floor(m / 128) % 128 }
        say("Hint: " .. san(m) .. "  (" .. scoreText(S.lastScore) .. " for White)", C.blue)
      end
      S.redraw = true
    end
  end

  ------------------------------------------------------------ playing moves
  playMove = function(u)
    local m = findUci(u)
    if not m then return end
    local name = san(m)
    make(m)
    S.noteCapture()
    game.moves[#game.moves + 1] = u
    game.sans[#game.sans + 1] = name
    S.last = { m % 128, floor(m / 128) % 128 }
    S.sel, S.targets, S.hint, S.scroll = nil, {}, nil, 0
    S.msg = nil
    setResult()
    save()
    S.redraw = true
    if game.result then say(game.resultText, C.gold)
    elseif side ~= game.color then startThink("move") end
  end

  function S.startNew()
    local c = S.chooser
    cancelThink()
    local color = c.color == "w" and 0 or (c.color == "b" and 1 or math.random(0, 1))
    game.color, game.level, game.flipped = color, c.level, color == 1
    game.resigned = nil
    rebuild({})
    S.chooser, S.sel, S.targets, S.hint, S.lastScore, S.lastInfo, S.lastLine = nil, nil, {}, nil, nil, nil, nil
    say("New game - you play " .. (color == 0 and "White." or "Black."), C.green)
    save()
    S.redraw = true
    if side ~= game.color then startThink("move") end
  end

  function S.forfeit()
    S.forfeitAsk = nil
    if game.result then S.redraw = true; return end
    cancelThink()
    game.resigned = true
    setResult()
    S.sel, S.targets, S.promo = nil, {}, nil
    say(game.resultText, C.gold)
    save()
    S.redraw = true
  end

  function S.undo()
    if game.resigned then say("You forfeited this game - press New game to play again.", C.dim); S.redraw = true; return end
    if game.color == 1 and #game.moves <= 1 then say("Nothing to take back yet.", C.dim); S.redraw = true; return end
    local thinking = T ~= nil and T.purpose == "move"
    cancelThink()
    local list = game.moves
    local n = #list
    if n == 0 then return end
    local cut = (thinking or side ~= game.color) and 1 or 2
    for _ = 1, math.min(cut, n) do table.remove(list) end
    rebuild(list)
    S.sel, S.targets, S.hint = nil, {}, nil
    say("Move taken back.", C.dim)
    save()
    S.redraw = true
    if not game.result and side ~= game.color then startThink("move") end
  end

  function S.askHint()
    if T or game.result or side ~= game.color then return end
    say("Looking for a good move for you...", C.blue)
    startThink("hint")
    S.redraw = true
  end

  function S.choosePromo(pr)
    local p = S.promo
    S.promo = nil
    for _, m in ipairs(legalMoves()) do
      if m % 128 == p.from and floor(m / 128) % 128 == p.to and floor(m / 16384) % 8 == pr then playMove(uci(m)); return end
    end
  end

  local function clickBoard(sq)
    if game.result or T or side ~= game.color or S.chooser or S.promo then return end
    local p = B[sq]
    local own = p ~= 0 and p ~= 7 and ((p < 8) == (game.color == 0))
    if S.sel and S.targets[sq] then
      local cands = {}
      for _, m in ipairs(legalMoves()) do
        if m % 128 == S.sel and floor(m / 128) % 128 == sq then cands[#cands + 1] = m end
      end
      if #cands > 1 then S.promo = { from = S.sel, to = sq }; S.redraw = true; return end
      if #cands == 1 then playMove(uci(cands[1])) end
      return
    end
    if own then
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
  local function onNet(ev)
    if not S.running then return end
    local from, kind = ev[3], ev[7]
    local up = computer.uptime()
    if kind == "HELLO" then
      local w = workers[from]
      local new = not alive(w)
      if not w then w = {}; workers[from] = w end
      w.last, w.dead, w.entries = up, false, ev[8]
      if new then drawTop(); pump() end
    elseif kind == "INFO" then
      local w = workers[from]
      if w and w.busy == ev[8] then w.nodes, w.last = tonumber(ev[9]) or w.nodes, up end
    elseif kind == "RES" then
      onResult(from, ev[8], ev[9], ev[10], ev[11])
    end
  end

  -- once in a while: the clock for the move, thinking servers that went quiet
  local function tick()
    local up = computer.uptime()
    if T and not T.localMode then
      for addr, w in pairs(workers) do
        if w.busy and up - (w.last or 0) > CONFIG.WORKER_TIMEOUT then
          local job = T.jobs[w.busy]
          if job then for _, e in ipairs(job.list) do if e.job == w.busy then e.job = nil end end end
          T.jobs[w.busy] = nil
          w.busy, w.dead = nil, true
          say("Thinking server " .. addr:sub(1, 4) .. " stopped answering - its work went to the others.", C.red)
          pump()
        end
      end
      if up >= T.deadline and (T.completed or T.bookMove or up >= T.deadline + T.budget) then finishThink() end
    end
  end

  S.onNet = onNet

  ------------------------------------------------------------ main loop
  math.randomseed(floor(computer.uptime() * 1000) + floor(os.clock() * 1000))
  load()
  draw()
  bcast("PING")
  -- the engine moves first: give the thinking servers a moment to answer the PING
  if not game.result and side ~= game.color then S.startAt = computer.uptime() + 1.5 end
  local lastPing, lastLive = computer.uptime(), 0
  while S.running do
    if S.redraw then draw() end
    gpu.flush()
    local ev = table.pack(event.pull(T and 0.1 or 0.5))
    local name = ev[1]
    if name == "interrupted" then S.running = false
    elseif name == "touch" then
      local x, y = ev[3], ev[4]
      local hit = false
      for i = #regions, 1, -1 do
        local r = regions[i]
        if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.fn(x, y); hit = true; break end
      end
      if not hit then
        local sq = squareAt(x, y)
        if sq then clickBoard(sq) end
      end
    elseif name == "scroll" then
      if ev[3] >= PX and ev[4] >= 20 and ev[4] <= 37 then
        local pairs_ = math.ceil(#game.sans / 2)
        S.scroll = math.max(0, math.min(math.max(0, pairs_ - 16), S.scroll + ev[5]))
        S.redraw = true
      end
    elseif name == "key_down" then
      if ev[4] == 1 then S.sel, S.targets, S.chooser, S.promo = nil, {}, nil, nil; S.redraw = true end
    elseif name == "modem_message" and ev[4] == CONFIG.PORT and ev[6] == "LCHESS" then
      onNet(ev)
    end
    tick()
    local up = computer.uptime()
    if S.forfeitAsk and up >= S.forfeitAsk then S.forfeitAsk = nil; S.redraw = true end
    if S.startAt and up >= S.startAt then
      S.startAt = nil
      if not T and not game.result and side ~= game.color then startThink("move") end
    end
    if T and up - lastLive >= 0.25 and not S.redraw then lastLive = up; drawLive() end
    if up - lastPing >= 10 then
      lastPing = up
      bcast("PING")
      drawTop()
    end
  end
  cancelThink()
  save()
  gpu.flush()
  gpu.setResolution(oldW, oldH)
  rgpu.setBackground(0x000000)
  rgpu.setForeground(0xFFFFFF)
  pcall(function() require("term").clear() end)
end

---------------------------------------------------------------- start
if MODE == "worker" then runWorker()
elseif MODE == "bench" then runBench()
elseif MODE == "install" then install()
else
  local ok, err = xpcall(runHead, debug.traceback)
  if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
end
