--[[
  lanternreef.lua  -  LANTERN REEF, a fish-breeding game (GTNH / OpenComputers)

  Your fish are living paper lanterns. Every one has a mood. Raise them, keep
  them happy, pair two up in the Nursery and see what hatches: 32 species, some
  of which only turn up for the right two parents.

  MOUSE
    click a fish          collect its sparks (or pet it) and see how it is doing
    FEED, then the water  drop food
    everything else       the buttons on the right
  KEYS
    F feed   C collect all   S shop   N nursery   A almanac   R requests
    V ruin dive   D decorate   B neighbors   O options   1-5 switch cove
    Backspace or Q closes a window.   Ctrl+C saves and exits.

  Up to 4 players, each with their own reef. Reefs keep going while the game is
  closed (up to 12 hours): eggs warm, fish grow and earn. Nobody ever dies.
  Saves: /home/lanternreef/  (the previous save is kept as .bak)

  Needs: tier 3 GPU + tier 3 screen (160x50), keyboard touching the screen,
  1 MB of free memory or more. Sound uses a Computronics Beep Card if there is
  one, otherwise short computer beeps. Options turns it off.
]]

---------------------------------------------------------------- CONFIG
local CONFIG = {
  DIR = "/home/lanternreef",
  FRAME = 0.1,               -- seconds per picture; 0.15 or 0.2 is lighter on the server
  AUTOSAVE = 60,             -- seconds
  OFFLINE_HOURS = 12,        -- how much time away counts
  SPEED = 1,                 -- 2 = eggs, growth and earnings run twice as fast
}

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local serialization = require("serialization")
local unicode = require("unicode")
local term = require("term")
local floor, ceil, max, min, abs = math.floor, math.ceil, math.max, math.min, math.abs
local sin, cos, sqrt, pi, random = math.sin, math.cos, math.sqrt, math.pi, math.random
local atan2 = math.atan2 or math.atan
local gpu = component.gpu

local W, H = 160, 50         -- screen, in characters
local VW, VH = 142, 92       -- the cove picture, in pixels (a pixel is half a character)
local VR = 46                -- the same in rows; rows 47-50 are the info strip

-- fixed colors of the windows (kept in the GPU's own palette)
local C = { panel = 0x17142B, card = 0x292447, line = 0x5B4F8F, cream = 0xFFF0D2,
  dim = 0x9992C0, gold = 0xFFB640, moon = 0x99DBFF, good = 0x66DB80, bad = 0xFF6D40, black = 0x000000, ink = 0x17142B }

---------------------------------------------------------------- COLORS
local function rgb(c) return floor(c / 65536), floor(c / 256) % 256, c % 256 end
local function mix(a, b, t)
  if t <= 0 then return a elseif t >= 1 then return b end
  local r1, g1, b1 = rgb(a); local r2, g2, b2 = rgb(b)
  return floor(r1 + (r2 - r1) * t + .5) * 65536 + floor(g1 + (g2 - g1) * t + .5) * 256 + floor(b1 + (b2 - b1) * t + .5)
end
-- nearest color the screen can show without the 16 palette slots
local qcache, qn = {}, 0
local function q(c)
  local v = qcache[c]
  if v then return v end
  local r, g, b = rgb(c)
  r, g, b = floor(r * 5 / 255 + .5), floor(g * 7 / 255 + .5), floor(b * 4 / 255 + .5)
  v = floor(r * 255 / 5 + .5) * 65536 + floor(g * 255 / 7 + .5) * 256 + floor(b * 255 / 4 + .5)
  if qn > 4000 then qcache, qn = {}, 0 end
  qcache[c] = v; qn = qn + 1
  return v
end

---------------------------------------------------------------- SCREEN
-- px holds one color per pixel (160 x 100), tc/tf a character on top of it.
-- flush() sends only what changed.
local px, bg = {}, {}
local tc, tf, hc, hk = {}, {}, {}, {}
local lo, hi = {}, {}
local HALF = unicode.char(0x2580)
local FG = 16777216
local vbuf

for i = 1, W * H * 2 do px[i] = 0 end
for i = 1, W * H do hc[i] = false; hk[i] = -1; tc[i] = false; tf[i] = 0 end

local function touchRows(x1, x2, r1, r2)
  if x1 < 1 then x1 = 1 end
  if x2 > W then x2 = W end
  for r = max(1, r1), min(H, r2) do
    if not lo[r] or x1 < lo[r] then lo[r] = x1 end
    if not hi[r] or x2 > hi[r] then hi[r] = x2 end
  end
end

local function cellAt(x, y)
  local i = (y - 1) * W + x
  local p = (y * 2 - 2) * W + x
  local a = px[p]
  local c = tc[i]
  if c then return c, tf[i] * FG + a end
  local b = px[p + W]
  if a == b then return " ", a end
  return HALF, a * FG + b
end

local RX, RY, RS, RF, RB, RO = {}, {}, {}, {}, {}, {}
local function byColor(a, b)
  if RB[a] ~= RB[b] then return RB[a] < RB[b] end
  if RF[a] ~= RF[b] then return RF[a] < RF[b] end
  return a < b
end

local function collect(full)
  local n = 0
  for y = 1, H do
    local a, b = lo[y], hi[y]
    if full then a, b = 1, W end
    if a then
      lo[y], hi[y] = nil, nil
      local base, x = (y - 1) * W, a
      while x <= b do
        local c, k = cellAt(x, y)
        local i = base + x
        if full or c ~= hc[i] or k ~= hk[i] then
          local back, fore = k % FG, c ~= " " and floor(k / FG) or nil
          local parts, m, x0 = {}, 0, x
          repeat
            m = m + 1; parts[m] = c
            hc[i], hk[i] = c, k
            x = x + 1
            if x > b then break end
            c, k = cellAt(x, y)
            i = base + x
            if not full and c == hc[i] and k == hk[i] then break end
            if k % FG ~= back then break end
            if c ~= " " then
              local f = floor(k / FG)
              if fore and f ~= fore then break end
              fore = f
            end
          until false
          n = n + 1
          RX[n], RY[n], RS[n], RF[n], RB[n], RO[n] = x0, y, table.concat(parts), fore or -1, back, n
        else x = x + 1 end
      end
    end
  end
  for i = #RO, n + 1, -1 do RO[i] = nil end
  return n
end

local function emit(n)                        -- returns what it cost of the GPU's budget
  local cf, cb
  local cost = n / 256
  for j = 1, n do
    local i = RO[j]
    if RB[i] ~= cb then cb = RB[i]; gpu.setBackground(cb); cost = cost + 1 / 128 end
    if RF[i] >= 0 and RF[i] ~= cf then cf = RF[i]; gpu.setForeground(cf); cost = cost + 1 / 128 end
    gpu.set(RX[i], RY[i], RS[i])
  end
  return cost
end

-- Video memory always holds the same picture as the screen, and drawing there is
-- free. Small changes are then repeated on the screen, big ones copied in one go.
local wantFull = true
local function flush()
  local n = collect(wantFull)
  if n == 0 then return end
  table.sort(RO, byColor)
  if vbuf then
    gpu.setActiveBuffer(vbuf)
    local cost = emit(n)
    gpu.setActiveBuffer(0)
    if wantFull or cost > 1.2 then gpu.bitblt(0, 1, 1, W, H, vbuf, 1, 1) else emit(n) end
  else emit(n) end
  wantFull = false
end

local function setPalette(tones)
  local list = { C.panel, C.card, C.line, C.dim }
  for i = 1, 12 do list[4 + i] = tones[i] end
  for pass = 1, vbuf and 2 or 1 do
    if vbuf then gpu.setActiveBuffer(pass == 1 and vbuf or 0) end
    for i = 1, 16 do gpu.setPaletteColor(i - 1, list[i]) end
  end
  wantFull = true
end

-- drawing in characters: rectangles, text
local function rect(x, y, w, h, c)
  for r = y, y + h - 1 do
    local i, p = (r - 1) * W, (r * 2 - 2) * W
    for xx = x, x + w - 1 do tc[i + xx] = false; px[p + xx] = c; px[p + W + xx] = c end
  end
  touchRows(x, x + w - 1, y, y + h - 1)
end
local function text(x, y, s, c)
  local i = (y - 1) * W + x
  local n = 0
  for ch in s:gmatch("[\0-\127\194-\244][\128-\191]*") do
    if x + n > W then break end
    tc[i + n] = ch ~= " " and ch or false; tf[i + n] = c
    n = n + 1
  end
  touchRows(x, x + n - 1, y, y)
  return x + n
end
local function center(x, w, y, s, c) return text(x + max(0, floor((w - #s) / 2)), y, s, c) end
local function pset(x, y, c)
  px[(y - 1) * W + x] = c
  touchRows(x, x, floor((y + 1) / 2), floor((y + 1) / 2))
end
-- a card with its corners taken off
local function card(x, y, w, h, c, back)
  rect(x, y, w, h, c)
  back = back or C.panel
  pset(x, y * 2 - 1, back); pset(x + w - 1, y * 2 - 1, back)
  pset(x, (y + h - 1) * 2, back); pset(x + w - 1, (y + h - 1) * 2, back)
end

---------------------------------------------------------------- PIXEL FONT
local FONT = {}
for ch, rows in ([[
A .#./#.#/###/#.#/#.#
B ##./#.#/##./#.#/##.
C .##/#../#../#../.##
D ##./#.#/#.#/#.#/##.
E ###/#../##./#../###
F ###/#../##./#../#..
G .##/#../#.#/#.#/.##
H #.#/#.#/###/#.#/#.#
I ###/.#./.#./.#./###
J ..#/..#/..#/#.#/.#.
K #.#/#.#/##./#.#/#.#
L #../#../#../#../###
M #...#/##.##/#.#.#/#...#/#...#
N #..#/##.#/#.##/#..#/#..#
O ###/#.#/#.#/#.#/###
P ###/#.#/###/#../#..
Q ###/#.#/#.#/###/..#
R ##./#.#/##./#.#/#.#
S .##/#../.#./..#/##.
T ###/.#./.#./.#./.#.
U #.#/#.#/#.#/#.#/###
V #.#/#.#/#.#/#.#/.#.
W #...#/#...#/#.#.#/##.##/#...#
X #.#/#.#/.#./#.#/#.#
Y #.#/#.#/.#./.#./.#.
Z ###/..#/.#./#../###
]]):gmatch("(%S) (%S+)") do
  local g = {}
  for r in rows:gmatch("[^/]+") do g[#g + 1] = r end
  FONT[ch] = g
end
local function bigW(s, k)
  local w = 0
  for c in s:gmatch(".") do w = w + ((FONT[c] and #FONT[c][1] or 2) + 1) * k end
  return w - k
end
local function big(x, y, s, k, c1, c2)         -- pixel coordinates, k = size
  for c in s:gmatch(".") do
    local g = FONT[c]
    if g then
      for r = 1, 5 do
        local col = q(mix(c1, c2 or c1, (r - 1) / 4))
        for i = 1, #g[1] do
          if g[r]:byte(i) == 35 then
            for dy = 0, k - 1 do for dx = 0, k - 1 do
              pset(x + (i - 1) * k + dx, y + (r - 1) * k + dy, col)
            end end
          end
        end
      end
    end
    x = x + ((g and #g[1] or 2) + 1) * k
  end
end

---------------------------------------------------------------- SPRITES
-- A sprite is a w x h picture: s[(y-1)*w + x] = color, nil = see-through.
local function canvas(w, h) return { w = w, h = h } end
local function dot(s, x, y, c)
  x, y = floor(x + .5), floor(y + .5)
  if x >= 1 and y >= 1 and x <= s.w and y <= s.h then s[(y - 1) * s.w + x] = c end
end
local function box(s, x, y, w, h, c) for yy = y, y + h - 1 do for xx = x, x + w - 1 do dot(s, xx, yy, c) end end end
local function line(s, x1, y1, x2, y2, c)
  local n = max(1, ceil(max(abs(x2 - x1), abs(y2 - y1))))
  for i = 0, n do dot(s, x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n, c) end
end
-- an ellipse lit from its middle; c2 = edge color
local function oval(s, cx, cy, a, b, c, c2)
  for y = floor(cy - b), ceil(cy + b) do for x = floor(cx - a), ceil(cx + a) do
    local r = ((x - cx) / a) ^ 2 + ((y - cy) / b) ^ 2
    if r <= 1 then dot(s, x, y, c2 and q(mix(c, c2, r)) or c) end
  end end
end
local function ring(s, cx, cy, a, b, t, c)
  for y = floor(cy - b), ceil(cy + b) do for x = floor(cx - a), ceil(cx + a) do
    local r = sqrt(((x - cx) / a) ^ 2 + ((y - cy) / b) ^ 2)
    if r <= 1 and r > 1 - t then dot(s, x, y, c) end
  end end
end
local function outline(s, c)
  local add = {}
  for y = 1, s.h do for x = 1, s.w do
    local i = (y - 1) * s.w + x
    if not s[i] and ((x > 1 and s[i - 1]) or (x < s.w and s[i + 1]) or s[i - s.w] or s[i + s.w]) then add[#add + 1] = i end
  end end
  for _, i in ipairs(add) do s[i] = c end
end

-- draws a sprite into px (or another picture), clipped to x1..x2, y1..y2
local function blit(s, x, y, flip, x2, y2, to)
  x, y, x2, y2, to = floor(x), floor(y), x2 or W, y2 or H * 2, to or px
  local w = s.w
  for r = max(1, 2 - y), min(s.h, y2 - y + 1) do
    local base, o = (r - 1) * w, (y + r - 2) * W + x - 1
    for i = max(1, 2 - x), min(w, x2 - x + 1) do
      local c = flip and s[base + w + 1 - i] or not flip and s[base + i]
      if c then to[o + i] = c end
    end
  end
  if to == px then touchRows(max(1, x), min(x2, x + w - 1), floor((y + 1) / 2), floor((min(y2, y + s.h - 1) + 1) / 2)) end
end

---------------------------------------------------------------- MOODS + SPECIES
local MOODS = {
  { id = "Sunny",  c = 0xFFB640, toy = "hoop" },
  { id = "Stormy", c = 0x9980FF, toy = "drum" },
  { id = "Dreamy", c = 0x66DBFF, toy = "chime" },
  { id = "Clever", c = 0x66DB80, toy = "cogs" },
  { id = "Bold",   c = 0xFF6D40, toy = "swirl" },
  { id = "Shy",    c = 0xFF92BF, toy = "jar" },
}
-- name, moods, tier, shape, colors (paper, pattern, trim), pattern, tail, crest
local SP = {
  { "Dawnwick",      {1},   1, "round", 0xFFB640, 0xFFDB80, 0xCC4900, "plain",  "tassel", "loop"  },
  { "Grumblefuse",   {2},   1, "box",   0x6649BF, 0x3324BF, 0xFFDB40, "zig",    "fork",   "spark" },
  { "Lullapod",      {3},   1, "drop",  0x66B6FF, 0xCCFFFF, 0x3349BF, "wave",   "ribbon", "moon"  },
  { "Inkwit",        {4},   1, "bell",  0x33B680, 0x006D40, 0xFFFFBF, "grid",   "fan",    "quill" },
  { "Flarejack",     {5},   1, "dia",   0xFF4900, 0xFFB600, 0x660000, "stripe", "fork",   "horn"  },
  { "Hushlet",       {6},   1, "round", 0xFF92BF, 0xFFDBFF, 0x994980, "spots",  "fan",    "leaf"  },
  { "Thundergiggle", {1,2}, 2, "box",   0xFFDB40, 0x6649BF, 0x332480, "zig",    "tassel", "spark" },
  { "Honeydoze",     {1,3}, 2, "drop",  0xFFB680, 0x66DBFF, 0x996D40, "wave",   "tassel", "moon"  },
  { "Brightquill",   {1,4}, 2, "bell",  0xCCDB40, 0xFFFFBF, 0x336D00, "grid",   "ribbon", "quill" },
  { "Paradewing",    {1,5}, 2, "dia",   0xFF6D40, 0xFFFFBF, 0xCC0040, "stripe", "fan",    "loop"  },
  { "Blushbeam",     {1,6}, 2, "round", 0xFFB6BF, 0xFFDB40, 0xCC4980, "rays",   "ribbon", "leaf"  },
  { "Fogmutter",     {2,3}, 2, "drop",  0x9992BF, 0x6692BF, 0x333340, "wave",   "fork",   "tuft"  },
  { "Sparkplot",     {2,4}, 2, "bell",  0x3349BF, 0x66FF80, 0x002440, "grid",   "fork",   "spark" },
  { "Rumblehorn",    {2,5}, 2, "box",   0xCC2440, 0x660040, 0xFFDBBF, "zig",    "fan",    "horn"  },
  { "Sulkshade",     {2,6}, 2, "long",  0x996DBF, 0x330040, 0xFF92BF, "spots",  "ribbon", "tuft"  },
  { "Starledger",    {3,4}, 2, "long",  0x3392BF, 0xFFFF80, 0x002480, "stars",  "fan",    "quill" },
  { "Moonleaper",    {3,5}, 2, "dia",   0x99DBFF, 0xFF6D40, 0x3349BF, "stripe", "ribbon", "moon"  },
  { "Mistwhisper",   {3,6}, 2, "drop",  0xCCDBFF, 0xFF92FF, 0x6692BF, "spots",  "tassel", "leaf"  },
  { "Gadgetgill",    {4,5}, 2, "box",   0xCC9240, 0x33DB80, 0x664900, "grid",   "fork",   "horn"  },
  { "Nookreader",    {4,6}, 2, "bell",  0xCC9280, 0xFFFFBF, 0x662440, "rays",   "tassel", "quill" },
  { "Quiverknight",  {5,6}, 2, "long",  0xCCDBBF, 0xFF4940, 0x666D80, "stripe", "fork",   "tuft"  },
  { "Festivane",     {1,5}, 3, "dia",   0xFF2480, 0x33FFBF, 0xFFDB00, "stripe", "tassel", "crown" },
  { "Stormglass",    {2,4}, 3, "box",   0x00B6BF, 0xCCFFFF, 0x332480, "zig",    "ribbon", "horn"  },
  { "Veilseer",      {3,6}, 3, "bell",  0x9949FF, 0xFFDBFF, 0x330080, "stars",  "ribbon", "moon"  },
  { "Quillmoth",     {1,4}, 3, "round", 0xFFFFBF, 0x996D40, 0x336D40, "rays",   "fan",    "quill" },
  { "Cometkite",     {3,5}, 3, "long",  0x3324BF, 0xFFB640, 0x66FFFF, "stars",  "tassel", "loop"  },
  { "Rosewisp",      {1,6}, 3, "drop",  0xFF4980, 0xFFDBBF, 0x660040, "rays",   "fan",    "leaf"  },
  { "Gloamguard",    {5,6}, 3, "box",   0x336D80, 0xFF9240, 0x000040, "spots",  "fork",   "crown" },
  { "Emperor Wick",  {1,2}, 4, "round", 0xFFDB00, 0xFF2400, 0x660080, "rays",   "tassel", "crown" },
  { "Night Archivist",{3,4},4, "bell",  0x002480, 0x99DBFF, 0xFFDB80, "stars",  "fan",    "crown" },
  { "Tidewarden",    {5,2}, 4, "long",  0x00DBBF, 0x0024BF, 0xFFFFFF, "wave",   "fork",   "crown" },
  { "Last Lantern",  {6,3}, 4, "drop",  0xFFFFFF, 0xFFB6FF, 0xFFB600, "stars",  "ribbon", "crown" },
}
for i, s in ipairs(SP) do
  SP[i] = { name = s[1], moods = s[2], tier = s[3], shape = s[4], c1 = s[5], c2 = s[6], c3 = s[7], pat = s[8], tail = s[9], crest = s[10] }
end
local BYNAME = {}
for i, s in ipairs(SP) do BYNAME[s.name] = i end
-- special pairs, tried before the ordinary mood mixing
local RECIPES = {}
for _, r in ipairs({
  { "Festivane", "Paradewing", "Thundergiggle" }, { "Stormglass", "Rumblehorn", "Sparkplot" },
  { "Veilseer", "Starledger", "Mistwhisper" }, { "Quillmoth", "Brightquill", "Nookreader" },
  { "Cometkite", "Moonleaper", "Gadgetgill" }, { "Rosewisp", "Blushbeam", "Honeydoze" },
  { "Gloamguard", "Quiverknight", "Sulkshade" }, { "Emperor Wick", "Festivane", "Stormglass" },
  { "Night Archivist", "Quillmoth", "Veilseer" }, { "Tidewarden", "Gloamguard", "Cometkite" },
  { "Last Lantern", "Rosewisp", "Veilseer" },
}) do
  local k, a, b = BYNAME[r[1]], BYNAME[r[2]], BYNAME[r[3]]
  RECIPES[#RECIPES + 1] = { out = k, a = a, b = b }
  SP[k].from = { a, b }
end
local MIX = {}                               -- MIX[mood][mood] = species
for i = 1, 21 do
  local m = SP[i].moods
  local a, b = m[1], m[2] or m[1]
  MIX[a] = MIX[a] or {}; MIX[b] = MIX[b] or {}
  MIX[a][b], MIX[b][a] = i, i
end
local PRICE = { 50, 60, 150, 400, 900, 1600 }     -- the six plain species in the shop
local LEVEL = { 1, 1, 2, 3, 5, 7 }
local TIER = {                                    -- sparks a minute, seconds to hatch / to grow up
  { rate = 6,   egg = 90,   grow = 180,  value = 40,   xp = 15,  name = "Common" },
  { rate = 16,  egg = 300,  grow = 480,  value = 160,  xp = 40,  name = "Mixed" },
  { rate = 45,  egg = 1200, grow = 1200, value = 900,  xp = 140, name = "Rare" },
  { rate = 120, egg = 3000, grow = 2700, value = 5000, xp = 500, name = "Legend" },
}

---------------------------------------------------------------- FISH ART
-- Every lantern is computed: folded paper lit from inside, ribs, a pattern,
-- a tail, a crest, and an eye that shows its mood. Four pictures per swim cycle.
local SIZE = { .5, .64, 1 }
local cache, cacheN = {}, 0

local function hue(c) local r, g, b = rgb(c); return b * 65536 + r * 256 + g end     -- shimmer colors

local function shapeR(shape, x, y)           -- < 1 = inside the body
  if shape == "round" then return x * x + y * y
  elseif shape == "box" then return abs(x) ^ 4 + abs(y) ^ 4
  elseif shape == "dia" then return abs(x) ^ 1.35 + abs(y) ^ 1.35
  elseif shape == "drop" then y = y / (.8 + .22 * x); return x * x + y * y
  elseif shape == "bell" then x = x / (.82 + .2 * y); return abs(x) ^ 2.6 + abs(y) ^ 2.6
  else return abs(x) ^ 2.3 + abs(y) ^ 2.3 end
end

local function drawFish(sp, k, f, shim, dark)
  local s = canvas(floor(42 * k + .5), floor(30 * k + .5))
  local a, b = 11.5 * k, 9 * k
  if sp.shape == "long" then a, b = 13.5 * k, 7 * k elseif sp.shape == "dia" then a, b = 12.5 * k, 10.5 * k end
  local cx, cy = s.w - a - 2.5 * k, s.h / 2 + 1.5 * k
  local c1, c2, c3 = sp.c1, sp.c2, sp.c3
  if shim then c1, c2, c3 = hue(c1), hue(c2), hue(c3) end
  local ph = f * pi / 2
  local tx = cx - a * .9

  -- tail
  local len = 13 * k
  if sp.tail == "tassel" then
    for j = -2, 2 do for i = 0, len do
      dot(s, tx - i, cy + j * (1 + i * .13) * k + sin(ph - i * .35 / k) * i * .13, q(mix(c3, c2, (i / len + abs(j) * .2) % 1)))
    end end
  elseif sp.tail == "ribbon" then
    for j = -1, 1, 2 do for i = 0, len do
      local y = cy + j * (1 + i * .22) * 1.1 + sin(ph - i * .45 / k + j) * 1.6 * k
      dot(s, tx - i, y, q(c2)); dot(s, tx - i, y + 1, q(mix(c1, c3, i / len)))
    end end
  else
    for i = 0, len * .85 do
      local half = sp.tail == "fan" and (1 + i * .62) or (1 + i * .8)
      local sway = sin(ph - i * .2 / k) * i * .16
      for y = -half, half do
        if sp.tail == "fan" or abs(y) > (i - 3 * k) * .75 then
          dot(s, tx - i, cy + y + sway, q((floor(y * 1.2 / k + 50) % 3 == 0) and c3 or mix(c1, c2, i / len)))
        end
      end
    end
  end

  -- crest, on top of the body
  local top = cy - b
  local bob = sin(ph) * .6
  if sp.crest == "loop" then ring(s, cx, top - 1.5 * k, 3 * k, 3 * k, .4, q(c3))
  elseif sp.crest == "spark" then
    for i = -1, 1 do line(s, cx + i * 3 * k, top + 2, cx + i * 4.5 * k + bob, top - 3.5 * k + abs(i), q(c3)) end
  elseif sp.crest == "moon" then
    ring(s, cx, top - 2 * k, 3.4 * k, 3 * k, 1, q(c3)); oval(s, cx + 1.6 * k, top - 2.8 * k, 2.6 * k, 2.4 * k, nil)
  elseif sp.crest == "quill" then
    for i = 0, 6 * k do dot(s, cx - i * .8 + bob, top + 1 - i * .8, q(c3)); dot(s, cx - i * .8 - 1 + bob, top + 1 - i * .8, q(c2)) end
  elseif sp.crest == "horn" then
    for i = 0, 5 * k do for w = 0, (5 * k - i) * .7 do dot(s, cx + 2 * k + w * .5 + i * .5, top + 2 - i, q(mix(c3, c2, i / 5))) end end
  elseif sp.crest == "leaf" then
    for j = -1, 1, 2 do oval(s, cx + j * 2.6 * k, top - .8 * k + bob * j * .5, 2.7 * k, 1.5 * k, c2, c3) end
  elseif sp.crest == "tuft" then
    for i = -3, 3 do line(s, cx + i * k, top + 2, cx + i * 1.5 * k - 2 * k + bob, top - 3 * k + abs(i) * .6, q(i % 2 == 0 and c3 or c1)) end
  elseif sp.crest == "crown" then
    for i = -2, 2 do line(s, cx + i * 1.8 * k, top + 1, cx + i * 2.1 * k, top - (i % 2 == 0 and 4 or 2) * k, q(0xFFDB00)) end
    box(s, floor(cx - 4 * k), floor(top), floor(8 * k), 1, q(0xFFB600))
  end

  -- body
  for y = floor(cy - b * 1.2), ceil(cy + b * 1.2) do for x = floor(cx - a * 1.2), ceil(cx + a * 1.2) do
    local u, v = (x - cx) / a, (y - cy) / b
    local r = shapeR(sp.shape, u, v)
    if r <= 1 then
      local c = c1
      local p = sp.pat
      if p == "stripe" then if floor((u + 1) * 3.4 + abs(v) * .8) % 2 == 0 then c = c2 end
      elseif p == "zig" then if abs(v * 2.2 + abs((u * 2.6) % 2 - 1) - .5) < .38 then c = c2 end
      elseif p == "wave" then if sin(v * 6 + sin(u * 4) * 1.3) > .45 then c = c2 end
      elseif p == "grid" then if floor(x - cx + 40) % 4 == 0 and floor(y - cy + 40) % 2 == 0 then c = c2 end
      elseif p == "spots" then if sin(u * 6.5 + 1) * sin(v * 5.5 + .6) > .42 then c = c2 end
      elseif p == "rays" then if sin(atan2(v, u - .2) * 8) > .35 and r > .18 then c = c2 end
      elseif p == "stars" then if (floor(x - cx + 60) * 7 + floor(y - cy + 60) * 11) % 17 == 0 then c = c2 end end
      -- light inside, shade at the rim, ribs of the paper folds
      local lit = 1 - (u + .1) ^ 2 * .9 - (v - .1) ^ 2 * .9
      if lit > .55 then c = mix(c, 0xFFFFDF, (lit - .55) * .85) else c = mix(c, mix(c3, 0x000020, .3), (.55 - lit) * .62) end
      local m = u / sqrt(max(.05, 1.12 - v * v))
      if k > .6 and abs((m * 2.4 + 10) % 1 - .5) < .1 then c = mix(c, c3, .3) end
      dot(s, x, y, q(c))
    end
  end end
  -- wooden caps, top and bottom, and the little fin
  local cw = floor(a * .42)
  box(s, floor(cx - cw), floor(cy - b * .98), cw * 2 + 1, max(1, floor(1.6 * k)), q(c3))
  box(s, floor(cx - cw), floor(cy + b * .92), cw * 2 + 1, max(1, floor(1.6 * k)), q(c3))
  for i = 0, 4 * k do
    dot(s, cx - 1.5 * k - i, cy + 2 * k + i * (.5 + sin(ph) * .4), q(c3))
    dot(s, cx - 1.5 * k - i, cy + 3 * k + i * (.5 + sin(ph) * .4), q(c2))
  end

  -- the eye
  local mood, second = sp.moods[1], sp.moods[2]
  local ex, ey, er = cx + a * .45, cy - b * .14, 3.1 * k
  oval(s, ex, ey, er, er, 0xFFFFFF)
  local ink = 0x000040
  if k > .7 then
    oval(s, ex + .8 * k, ey + (mood == 6 and 1 or .2) * k, 1.7 * k, 1.9 * k, ink)
    dot(s, ex + 1.3 * k, ey - .9 * k, 0xFFFFFF)
  else box(s, floor(ex + .5), floor(ey), k > .6 and 2 or 1, 2, ink) end
  local lid = q(mix(c1, c3, .55))
  if mood == 2 then for i = -3, 3 do line(s, ex + i * k, ey - 3.6 * k, ex + i * k, ey + (-2.6 + i * .5) * k, lid) end
  elseif mood == 3 then box(s, floor(ex - er), floor(ey - er), ceil(er * 2) + 1, floor(er) , lid)
  elseif mood == 4 then ring(s, ex, ey, er + 1.3, er + 1.3, .3, q(0xFFDB40)); line(s, ex, ey + er + 1, ex - 2 * k, cy + b * .7, q(0xFFDB40))
  elseif mood == 5 then line(s, ex - 3 * k, ey - 3.4 * k, ex + 3 * k, ey - 4.6 * k, ink); line(s, ex - 3 * k, ey - 4.2 * k, ex + 3 * k, ey - 5.2 * k, ink)
  elseif mood == 1 then for i = -3, 3 do dot(s, ex + i * k, ey - (4.4 - abs(i) * .4) * k, lid) end end
  if mood == 6 or second == 6 then box(s, floor(ex - 1), floor(ey + er + 1), max(2, floor(3 * k)), 1, q(0xFF6D80)) end
  -- mouth
  local mx, my = cx + a * .72, cy + b * .42
  if mood == 2 then line(s, mx - 2 * k, my + 1, mx, my, ink); dot(s, mx + 1, my + 1, ink)
  elseif mood == 6 then dot(s, mx, my, ink)
  else line(s, mx - 2 * k, my, mx - k, my + 1, ink); line(s, mx - k, my + 1, mx + k, my, ink) end
  outline(s, q(mix(c3, 0x000020, .72)))
  if dark then for i = 1, s.w * s.h do if s[i] then s[i] = C.line end end end
  return s
end

local function fishSprite(sp, stage, f, shim, dark)
  local key = sp * 100 + stage * 10 + f + (shim and 10000 or 0) + (dark and 20000 or 0)
  local s = cache[key]
  if not s then
    if cacheN > 110 then cache, cacheN = {}, 0 end
    s = drawFish(SP[sp], SIZE[stage], f, shim, dark)
    cache[key] = s; cacheN = cacheN + 1
  end
  return s
end

local function eggArt(sp, t)                 -- a folded paper bud that opens as it warms
  local s = canvas(22, 22)
  local c1, c2 = SP[sp].c1, SP[sp].c3
  oval(s, 11, 12, 7.5, 8.5, mix(0xCCB6BF, 0xFFFFDF, t), 0x996D80)
  for i = -2, 2 do for y = 4, 20 do
    local e = 1 - ((y - 12) / 8.5) ^ 2
    if e > 0 then dot(s, 11 + i * 3 * sqrt(e), y, q(mix(0x996D80, c1, t))) end
  end end
  if t > .5 then oval(s, 11, 13, 3 * t, 4 * t, 0xFFFFBF, c1) end
  line(s, 11, 1, 11, 4, q(c2)); line(s, 11, 4, 14, 2, q(0x33B640))
  outline(s, q(0x332440))
  return s
end

---------------------------------------------------------------- DECORATIONS + TOYS
-- draw(s, f): f counts up while animated. hang = from the surface.
local ITEMS = {
  { id = "reeds", name = "Paper Reeds", price = 40, lv = 1, w = 14, h = 30, n = 6, charm = 2, draw = function(s, f)
    for j = 0, 3 do for y = 0, 27 - j * 4 do
      local x = 3 + j * 3 + sin(y * .16 + f * pi / 3 + j) * y * .07
      dot(s, x, 30 - y, q(mix(0x006D40, 0x99DB80, y / 28))); dot(s, x + 1, 30 - y, q(0x004940))
      if y % 6 == 5 then dot(s, x - 1, 30 - y, 0xFFDB80); dot(s, x + 2, 29 - y, 0xFFDB80) end
    end end end },
  { id = "stone", name = "Stone Lamp", price = 90, lv = 1, w = 17, h = 25, n = 4, charm = 3, draw = function(s, f)
    local g, d = q(0x666D80), q(0x333340)
    box(s, 4, 23, 11, 3, d); box(s, 7, 15, 5, 8, g); box(s, 4, 13, 11, 2, d); box(s, 5, 7, 9, 6, g)
    box(s, 7, 8, 5, 4, f % 2 == 0 and 0xFFDB40 or 0xFFB640); dot(s, 9, 9 + f % 2, 0xFFFFFF)
    for i = 0, 4 do box(s, 1 + i * 2, 6 - i, 17 - i * 4, 1, i == 0 and d or g) end end },
  { id = "fan", name = "Coral Fan", price = 70, lv = 1, w = 26, h = 22, n = 1, charm = 2, draw = function(s)
    for i = -5, 5 do for r = 0, 18 do
      local t = i * .2
      dot(s, 13 + sin(t) * r + sin(r * .9 + i) * .6, 21 - cos(t) * r, q(mix(0x660040, 0xFF6D80, r / 18)))
      if r > 8 and r % 3 == 0 then dot(s, 14 + sin(t) * r, 21 - cos(t) * r, 0xFFB6BF) end
    end end end },
  { id = "bell", name = "Drowned Bell", price = 160, lv = 2, w = 20, h = 18, n = 1, charm = 4, draw = function(s)
    for y = 0, 14 do local w = 4 + (y / 14) ^ 2 * 5
      for x = -w, w do dot(s, 10 + x + y * .15, 3 + y, q(mix(0xCC9240, 0x334940, (x + w) / (2 * w) * .8 + (y % 5 == 0 and .3 or 0)))) end end
    ring(s, 9, 2, 3, 2.4, .5, q(0x664900)); box(s, 1, 17, 20, 1, q(0x334940)) end },
  { id = "crystal", name = "Tide Crystals", price = 260, lv = 3, w = 22, h = 24, n = 4, charm = 5, draw = function(s, f)
    for j, p in ipairs({ { 5, 13, -.25 }, { 11, 22, 0 }, { 17, 16, .25 } }) do
      for y = 0, p[2] do local w = min(3, (p[2] - y) * .7)
        for x = -w, w do dot(s, p[1] + x + y * p[3], 24 - y, q(mix(x < 0 and 0x99DBFF or 0x3349BF, 0xFFFFFF, (y + f * 6 + j * 4) % 24 < 3 and .7 or 0))) end end
    end end },
  { id = "tea", name = "Tea Pavilion", price = 420, lv = 4, w = 34, h = 32, n = 2, charm = 6, draw = function(s, f)
    local wood, red = q(0x663340), q(0xCC2440)
    box(s, 4, 30, 27, 3, q(0x333340)); for _, x in ipairs({ 7, 13, 21, 27 }) do box(s, x, 17, 2, 13, wood) end
    box(s, 9, 20, 18, 6, f == 0 and 0xFFB640 or 0xFFDB80); for x = 9, 26, 3 do box(s, x, 20, 1, 6, wood) end
    for t = 0, 1 do local y0 = 16 - t * 8
      for i = 0, 5 do local w = 16 - t * 5 - i * 2; box(s, 18 - w, y0 - i, w * 2 - 1, 1, i == 0 and q(0xFFB640) or red) end
      dot(s, 2 + t * 5, y0 - 1, red); dot(s, 33 - t * 5, y0 - 1, red) end
    box(s, 17, 1, 2, 4, q(0xFFB640)) end },
  { id = "wheel", name = "Current Wheel", price = 600, lv = 5, w = 28, h = 30, n = 6, charm = 7, draw = function(s, f)
    ring(s, 14, 14, 12.5, 12.5, .17, q(0x996D40)); ring(s, 14, 14, 7, 7, .2, q(0x664900))
    for i = 0, 5 do local t = (i + f / 6) * pi / 3
      line(s, 14, 14, 14 + cos(t) * 12, 14 + sin(t) * 12, q(0xCC9240))
      box(s, floor(12.5 + cos(t) * 12), floor(13 + sin(t) * 12), 3, 3, q(0xCC4940)) end
    line(s, 14, 14, 7, 30, q(0x664940)); line(s, 14, 14, 21, 30, q(0x664940)); oval(s, 14, 14, 2, 2, 0xFFDB80) end },
  { id = "crab", name = "Clockwork Crab", price = 850, lv = 6, w = 24, h = 14, n = 4, charm = 8, draw = function(s, f)
    local up = f % 2
    for i = -1, 1, 2 do
      line(s, 12 + i * 5, 9, 12 + i * 9, 6 - up, q(0xCC9240)); oval(s, 12 + i * 9.5, 4 - up, 2.2, 2.2, 0xFFB640)
      for j = 0, 2 do line(s, 12 + i * (3 + j * 2), 10, 12 + i * (5 + j * 2), 14 - (j + f) % 2, q(0x664900)) end
      line(s, 12 + i * 2, 5, 12 + i * 2, 3, q(0x664900)); dot(s, 12 + i * 2, 2, 0x66FFBF)
    end
    oval(s, 12, 9, 6.5, 4, 0xFFB680, 0x994900); ring(s, 12, 9, 2.4, 2.4, .5, q(0x664900)); dot(s, 12 + f % 2, 9 - floor(f / 2), 0xFFFFBF) end },
  { id = "gate", name = "Moon Gate", price = 1200, lv = 8, w = 36, h = 36, n = 1, charm = 9, draw = function(s)
    ring(s, 18, 18, 17, 17, .26, q(0x9992BF)); ring(s, 18, 18, 17, 17, .07, q(0x666D80))
    for i = 0, 11 do dot(s, 18 + cos(i * pi / 6) * 14.5, 18 + sin(i * pi / 6) * 14.5, 0xFFFFBF) end
    box(s, 5, 33, 27, 4, q(0x666D80)); box(s, 5, 33, 27, 1, q(0x9992BF)) end },
  { id = "garland", name = "Lantern Garland", price = 300, lv = 3, w = 44, h = 18, n = 4, charm = 5, hang = true, draw = function(s, f)
    for x = 1, 44 do dot(s, x, 2 + sin(x / 44 * pi) * 5, q(0x664940)) end
    for i = 0, 3 do local x, c = 6 + i * 11, ({ 0xFF6D40, 0xFFDB40, 0x66DBBF, 0xFF92BF })[i + 1]
      local y = 8 + sin(x / 44 * pi) * 4 + (f == i and 1 or 0)
      oval(s, x, y, 3.6, 3.4, 0xFFFFBF, c); box(s, x - 1, floor(y - 4), 3, 1, q(0x662440)); line(s, x, y + 4, x, y + 6, q(c)) end end },
  { id = "scope", name = "Star Scope", price = 1800, lv = 9, w = 26, h = 26, n = 1, charm = 10, draw = function(s)
    line(s, 13, 14, 6, 26, q(0x664940)); line(s, 13, 14, 20, 26, q(0x664940)); line(s, 13, 14, 13, 26, q(0x996D40))
    for i = 0, 18 do local w = i > 12 and 2.6 or 1.7
      for d = -w, w do dot(s, 4 + i + d * .5, 18 - i * .8 + d, q(d < 0 and 0xFFDB80 or 0xCC9240)) end end
    oval(s, 23, 4, 1.6, 2.6, 0x99FFFF) end },
  { id = "vent", name = "Bubble Vent", price = 220, lv = 2, w = 18, h = 11, n = 1, charm = 4, bubbles = true, draw = function(s)
    for y = 0, 9 do local w = 3 + y * .6; for x = -w, w do dot(s, 9 + x, 2 + y, q(mix(0x9992BF, 0x332440, (x + w) / (2 * w)))) end end
    box(s, 7, 2, 5, 1, 0x000040) end },
  -- toys: one favorite for each mood
  { id = "hoop", name = "Ribbon Hoop", price = 80, lv = 1, w = 20, h = 24, n = 4, charm = 1, toy = 1, draw = function(s, f)
    ring(s, 10, 9, 8, 8, .24, 0xFFB640); for i = 0, 7 do dot(s, 10 + cos(i * pi / 4 + f * .2) * 7.2, 9 + sin(i * pi / 4 + f * .2) * 7.2, 0xFFFFFF) end
    line(s, 10, 17, 10, 24, q(0x996D40)); for i = 0, 6 do dot(s, 11 + i, 17 + sin(i + f * 1.6) * 1.3, q(0xFF4940)) end end },
  { id = "drum", name = "Thunder Drum", price = 80, lv = 1, w = 20, h = 18, n = 2, charm = 1, toy = 2, draw = function(s, f)
    box(s, 3, 6, 15, 10, q(0x6649BF)); for i = 0, 6 do line(s, 3 + i * 2, 7 + i % 2 * 7, 5 + i * 2, 14 - i % 2 * 7, 0xFFDB40) end
    oval(s, 10, 5, 8, 3, 0xFFFFDF, 0xCCB6BF); box(s, 3, 16, 15, 1, q(0x330080)); line(s, 13, 4 - f, 18, 1 - f, q(0x996D40)) end },
  { id = "chime", name = "Sleepy Chime", price = 120, lv = 2, w = 18, h = 24, n = 4, charm = 1, toy = 3, hang = true, draw = function(s, f)
    line(s, 9, 1, 9, 4, q(0x9992BF)); box(s, 2, 5, 15, 2, q(0x3349BF))
    for i = 0, 4 do local x = 3 + i * 3 + ((f + i) % 4 == 0 and 1 or 0); box(s, x, 7, 1, 7 + (i * 5) % 8, i % 2 == 0 and 0x99DBFF or 0xCCFFFF) end end },
  { id = "cogs", name = "Cog Puzzle", price = 200, lv = 3, w = 24, h = 22, n = 4, charm = 1, toy = 4, draw = function(s, f)
    for j, p in ipairs({ { 8, 14, 6, 0x33B680 }, { 17, 7, 5, 0xFFB640 } }) do
      for i = 0, 7 do local t = i * pi / 4 + (j == 1 and f or -f) * .2; oval(s, p[1] + cos(t) * p[3], p[2] + sin(t) * p[3], 1.4, 1.4, q(p[4])) end
      oval(s, p[1], p[2], p[3], p[3], p[4], mix(p[4], 0x000040, .5)); oval(s, p[1], p[2], 1.5, 1.5, 0x000040)
    end box(s, 4, 21, 16, 2, q(0x664940)) end },
  { id = "swirl", name = "Rapids Ring", price = 350, lv = 5, w = 24, h = 24, n = 4, charm = 1, toy = 5, draw = function(s, f)
    ring(s, 12, 11, 11, 11, .2, q(0xCC2400))
    for i = 0, 26 do local t, r = i * .42 + f * pi / 2, i * .3; dot(s, 12 + cos(t) * r, 11 + sin(t) * r, i % 3 == 0 and 0xFFFFFF or 0x66DBFF) end
    box(s, 8, 22, 9, 3, q(0x660000)) end },
  { id = "jar", name = "Peek-in Jar", price = 500, lv = 7, w = 22, h = 20, n = 6, charm = 1, toy = 6, draw = function(s, f)
    oval(s, 11, 12, 10, 8, 0xFFB6BF, 0x994980); oval(s, 11, 11, 5, 4.5, 0x330040); box(s, 6, 3, 11, 2, q(0xCC92BF))
    if f > 1 then dot(s, 9, 11, 0xFFFFBF); dot(s, 13, 11, 0xFFFFBF) end end },
}
local IT = {}
for _, it in ipairs(ITEMS) do IT[it.id] = it end
local artCache = {}
local function itemArt(id, f)
  local it = IT[id]
  f = floor(f) % it.n
  local key = id .. f
  if not artCache[key] then
    local s = canvas(it.w, it.h)
    it.draw(s, f)
    artCache[key] = s
  end
  return artCache[key]
end

---------------------------------------------------------------- BACKDROPS
-- 12 tones each: 1-8 water from top to bottom, 9-10 far shapes, 11-12 the floor
local function ramp(...)
  local st, out = { ... }, {}
  for i = 1, 8 do
    local t = (i - 1) / 7 * (#st - 1)
    local k = min(#st - 1, floor(t) + 1)
    out[i] = mix(st[k], st[k + 1], t - k + 1)
  end
  return out
end
local THEMES = {
  { id = "dusk", name = "Dusk Lagoon", price = 0, lv = 1, water = { 0xD9694F, 0x8A3F6B, 0x3B2A63, 0x1B1C4A }, rest = { 0x2A2052, 0x151238, 0x4A3A66, 0x2F2549 } },
  { id = "roots", name = "Mangrove Hall", price = 400, lv = 2, water = { 0x8FB56A, 0x2F7A62, 0x15504F, 0x0B2F38 }, rest = { 0x113F42, 0x08242C, 0x3B4A35, 0x232F26 } },
  { id = "ice", name = "Aurora Shelf", price = 900, lv = 4, water = { 0x0C1C40, 0x123A66, 0x1D5F8C, 0x3C8DB0 }, rest = { 0x2E7AA0, 0x174A73, 0xB9D8E8, 0x7FA9C6 } },
  { id = "books", name = "Sunken Library", price = 1500, lv = 5, water = { 0x5F7F86, 0x33545F, 0x203844, 0x14232E }, rest = { 0x2B4450, 0x0E1922, 0x6B5A45, 0x43382D } },
  { id = "vents", name = "Ember Vents", price = 2500, lv = 7, water = { 0x100B1E, 0x2A1026, 0x571A26, 0xA83A1E }, rest = { 0x3A1020, 0x1A0812, 0x34222A, 0x1F1319 } },
  { id = "feast", name = "Paper Festival", price = 4000, lv = 9, water = { 0x1A1140, 0x3A1C66, 0x6A2F80, 0x9A4A86 }, rest = { 0x4A2470, 0x251048, 0x7A5A8C, 0x503A66 } },
}
local TH = {}
for _, t in ipairs(THEMES) do
  TH[t.id] = t
  t.tones = ramp(table.unpack(t.water))
  for i = 1, 4 do t.tones[8 + i] = t.rest[i] end
end
local function floorY(x) return floor(80 + sin(x * .045 + 1) * 3 + sin(x * .11) * 1.4) end

local function paintTheme(id)                -- the still picture behind everything
  local t = TH[id]
  local P = t.tones
  local function set(x, y, c) x, y = floor(x), floor(y); if x >= 1 and x <= VW and y >= 1 and y <= VH then bg[(y - 1) * W + x] = c end end
  for y = 1, VH do for x = 1, VW do
    local v = (y / 84) * 8 + sin(x * .06 + y * .05) * .35 + sin(x * .021) * .3
    set(x, y, P[max(1, min(8, floor(v) + 1))])
  end end
  local far, near = P[9], P[10]
  local function column(x, y1, w, c) for y = y1, VH do for i = 0, w - 1 do set(x + i, y, c) end end end
  if id == "dusk" then
    for y = -9, 9 do for x = -9, 9 do if x * x + y * y < 82 then set(104 + x + (y % 3 == 0 and 1 or 0), 11 + y, x * x + y * y < 50 and 0xFFDB80 or 0xFFB680) end end end
    for x = 1, VW do column(x, floor(60 + sin(x * .05) * 8 + sin(x * .13) * 3), 1, far) end
    for x = 1, VW do column(x, floor(71 + sin(x * .08 + 2) * 6), 1, near) end
    for _, x in ipairs({ 18, 26, 34, 42 }) do column(x, 30, 2, far) end          -- old pier
    for x = 14, 48 do set(x, 29, far); set(x, 30, far) end
  elseif id == "roots" then
    for i = 0, 8 do local x0 = i * 18
      for y = 1, 84 do local x = x0 + sin(y * .06 + i * 2) * 7 + y * .06 * (i % 2 == 0 and 1 or -1)
        for w = 0, (i % 3 == 0 and 5 or 2) do set(x + w, y, i % 3 == 0 and near or far) end end end
  elseif id == "ice" then
    for x = 1, VW do local y0 = 14 + sin(x * .05) * 6 + sin(x * .13) * 2
      for y = 0, 13 do if (x + floor(y / 3)) % 3 ~= 0 then set(x, y0 + y, q(mix(0x66FFBF, 0x336DBF, y / 13))) end end end
    for i = 0, 11 do local x, h = i * 13 + 4, 14 + (i * 7) % 20
      for y = 0, h do local w = (h - y) * .22; for d = -w, w do set(x + d, 84 - y, d < 0 and P[11] or far) end end end
  elseif id == "books" then
    for i = 0, 3 do local x0 = 3 + i * 36
      column(x0, 14, 3, near); column(x0 + 29, 14, 3, near)
      for x = 0, 31 do local y = 14 - sin(x / 31 * pi) * 9; for d = 0, 2 do set(x0 + x, y + d, near) end end
      for r = 0, 4 do local y = 26 + r * 12
        for x = 3, 28 do set(x0 + x, y + 9, near)
          local h = 5 + (x * 7 + r * 5 + i) % 4
          if (x * 3 + r + i) % 7 > 1 then for d = 0, h - 1 do set(x0 + x, y + 8 - d, (x + r) % 5 == 0 and q(0x664940) or (x + r) % 3 == 0 and q(0x336D80) or far) end end end end end
  elseif id == "vents" then
    for i, p in ipairs({ { 24, 34 }, { 74, 48 }, { 122, 30 } }) do
      for y = p[2], 84 do local w = 3 + (y - p[2]) * .42
        for d = -w, w do set(p[1] + d, y, (abs(d + sin(y * .4) * 2) < 1.2) and (y % 7 < 4 and 0xFF6D00 or 0xCC2400) or d < 0 and far or near) end end
      for d = -3, 3 do set(p[1] + d, p[2], 0xFFDB40) end end
  else
    for s = 0, 2 do for x = 1, VW do set(x, 8 + s * 15 + sin(x * .045 + s * 2) * 5, near) end
      for i = 0, 7 do local x = 8 + i * 18 + s * 6
        local y = 8 + s * 15 + sin(x * .045 + s * 2) * 5
        local c = ({ 0xFFB640, 0xFF6D80, 0x66DBBF })[(i + s) % 3 + 1]
        for dy = 1, 6 do for dx = -2, 2 do if not (abs(dx) == 2 and (dy == 1 or dy == 6)) then set(x + dx, y + dy, abs(dx) < 1 and 0xFFFFBF or c) end end end end end
    for x = 1, VW do column(x, floor(66 + sin(x * .07) * 5 + (x % 26 < 13 and 4 or 0)), 1, near) end
  end
  for x = 1, VW do local y0 = floorY(x)                    -- the floor: flat river stones
    for y = y0, VH do
      local row = floor((y - y0) / 4)
      local edge = (y - y0) % 4 == 3 or (x + row * 5) % 11 == 0
      set(x, y, (y == y0 or not edge) and P[11] or P[12])
    end end
end

---------------------------------------------------------------- GAME STATE
local G = { mode = "title", tool = nil, sel = nil, msg = "", msgAt = 0, t = 0, fps = 0 }
local S                                       -- the loaded reef
local slot
local actors, flakes, bubbles, motes = {}, {}, {}, {}
local buttons = {}

-- the server's real clock (a freshly written file is stamped with it)
local clockBase, clockUp
local function now()
  local up = computer.uptime()
  if not clockUp or up - clockUp > 120 then
    local f = io.open("/tmp/.lanternreef", "w")
    if f then
      f:write("t"); f:close()
      local v = fs.lastModified("/tmp/.lanternreef")
      if v and v > 1e11 then v = v / 1000 end
      if v and v > 1e9 then clockBase, clockUp = v, up end
    end
    if not clockUp then clockBase, clockUp = os.time() / 72, up end     -- no clock: game time
  end
  return clockBase + up - clockUp
end

local function sound(...)
  if S and S.mute then return end
  local card = component.list("beep")()
  local freq = { ... }
  if card then
    for i, f in ipairs(freq) do pcall(component.invoke, card, "beep", { [f] = .06 + i * .05 }) end
  else pcall(computer.beep, freq[#freq], .05) end
end

local function path(n, ext) return CONFIG.DIR .. "/reef" .. n .. (ext or ".dat") end
local function readSlot(n)
  for _, p in ipairs({ path(n), path(n, ".bak") }) do
    local f = io.open(p, "r")
    if f then
      local d = f:read("*a"); f:close()
      local ok, t = pcall(serialization.unserialize, d)
      if ok and type(t) == "table" and t.fish and t.coves then return t end
    end
  end
end
local function writeSlot(n, t)
  if not fs.exists(CONFIG.DIR) then fs.makeDirectory(CONFIG.DIR) end
  local f = io.open(path(n, ".tmp"), "w")
  if not f then return false end
  local ok = f:write(serialization.serialize(t))
  f:close()
  if not ok then fs.remove(path(n, ".tmp")); return false end
  if fs.exists(path(n)) then fs.remove(path(n, ".bak")); fs.rename(path(n), path(n, ".bak")) end
  fs.rename(path(n, ".tmp"), path(n))
  return true
end
local function save()
  if not S or G.visit then return end
  S.saved = now()
  if not writeSlot(slot, S) then G.msg, G.msgAt = "The reef could not be saved - is the disk full?", computer.uptime() end
end

local drawRail, drawStrip, openPanel, drawPanel, enterCove
local function say(s) G.msg, G.msgAt = s, computer.uptime(); if G.mode == "cove" then drawStrip() end end
local function comma(n)
  local s, k = string.format("%d", floor(n)), nil
  repeat s, k = s:gsub("^(%d+)(%d%d%d)", "%1,%2") until k == 0
  return s
end
local function short(t)
  t = max(0, ceil(t))
  if t >= 3600 then return string.format("%dh %02dm", floor(t / 3600), floor(t % 3600 / 60)) end
  return string.format("%d:%02d", floor(t / 60), t % 60)
end

local function need(l) return floor(50 * l ^ 1.55) end
local note
local function addXP(n)
  S.xp = S.xp + n
  while S.xp >= need(S.level) do
    S.xp = S.xp - need(S.level)
    S.level = S.level + 1
    S.moon = S.moon + 2
    S.sparks = S.sparks + 50 * S.level
    say("LEVEL " .. S.level .. "!  +2 moonbits, +" .. 50 * S.level .. " sparks. New things may be in the shop.")
    sound(660, 880, 1320)
  end
end

local function stageOf(f)
  local g = TIER[SP[f.sp].tier].grow
  return f.grow >= g and 3 or f.grow >= g * .4 and 2 or 1
end
local function inCove(c)
  local l = {}
  for _, f in ipairs(S.fish) do if f.cove == c then l[#l + 1] = f end end
  return l
end
local function room()                         -- the current cove if there is space, else any
  if S.coves[S.cove].cap > #inCove(S.cove) then return S.cove end
  for i, c in ipairs(S.coves) do if c.cap > #inCove(i) then return i end end
end
local function rateOf(f) return TIER[SP[f.sp].tier].rate * (f.shim and 2 or 1) end
local function moodText(sp)
  local m = SP[sp].moods
  return MOODS[m[1]].id .. (m[2] and " + " .. MOODS[m[2]].id or "")
end
local function loves(f, id)
  for _, m in ipairs(SP[f.sp].moods) do if IT[id].toy == m then return true end end
end

local function newFish(sp, shim, cove, grown)
  S.nextId = S.nextId + 1
  local f = { id = S.nextId, sp = sp, shim = shim or nil, cove = cove, name = SP[sp].name, full = 70, happy = 60, purse = 0,
    grow = grown and TIER[SP[sp].tier].grow or 0 }
  S.fish[#S.fish + 1] = f
  if not S.seen[sp] then
    S.seen[sp] = true
    addXP(TIER[SP[sp].tier].xp * 2)
    if SP[sp].tier > 1 then S.moon = S.moon + SP[sp].tier - 1 end
  end
  if shim then S.shimmers = (S.shimmers or 0) + 1 end
  return f
end

-- everything that happens by itself, dt seconds of it
local function pass(dt)
  dt = dt * CONFIG.SPEED
  local mood = {}
  for i, c in ipairs(S.coves) do
    local charm, toys = 0, {}
    for _, d in ipairs(c.decor) do charm = charm + IT[d.id].charm; if IT[d.id].toy then toys[IT[d.id].toy] = true end end
    mood[i] = { min(20, charm), toys }
  end
  for _, f in ipairs(S.fish) do
    local m = mood[f.cove]
    local sp = SP[f.sp]
    f.full = max(0, f.full - dt / 180)                        -- 5 hours from full to empty
    f.grow = f.grow + dt * (f.full > 0 and 1 or .25)
    local want = 30 + m[1] + f.full * .25
    for _, k in ipairs(sp.moods) do if m[2][k] then want = want + 25 / #sp.moods end end
    want = min(100, want)
    local step = dt / 12
    f.happy = f.happy < want and min(want, f.happy + step) or max(want, f.happy - step / 3)
    local r = rateOf(f)
    local st = stageOf(f)
    if st > 1 then f.purse = min(r * 120, f.purse + r * dt / 60 * (.3 + .7 * f.happy / 100) * (st == 3 and 1 or .5)) end
  end
  for _, e in ipairs(S.eggs) do e.left = max(0, e.left - dt) end
  S.dives = min(3, S.dives + dt / 1200)
end

---------------------------------------------------------------- REQUESTS
-- the first ones teach the game, after that they are made up as you go
local LESSONS = {
  { "feed", 5, "Get 5 pieces of food eaten (FEED, then click the water)", 60, 20 },
  { "collect", 40, "Collect 40 sparks (click a glowing fish)", 60, 20 },
  { "place", 1, "Buy a Ribbon Hoop and place it (SHOP, then DECORATE)", 120, 25 },
  { "pair", 1, "Pair two grown fish in the NURSERY", 80, 30 },
  { "hatch", 1, "Open your first egg when it is warm", 150, 40 },
  { "relic", 3, "Find 3 relics on a RUIN DIVE", 200, 40 },
}
local function makeRequest()
  if S.lesson <= #LESSONS then
    local l = LESSONS[S.lesson]
    S.lesson = S.lesson + 1
    return { ev = l[1], n = l[2], have = 0, text = l[3], sparks = l[4], xp = l[5], moon = 1 }
  end
  local L = S.level
  local used = {}
  for _, r in ipairs(S.req) do used[r.ev] = true end
  local kinds = {
    function() local n = 10 + 2 * L; return { ev = "feed", n = n, text = "Get " .. n .. " pieces of food eaten" } end,
    function() local n = 100 * L * L; return { ev = "collect", n = n, text = "Collect " .. comma(n) .. " sparks" } end,
    function() local n = random(2, 3); return { ev = "hatch", n = n, text = "Open " .. n .. " eggs" } end,
    function() local n = random(4, 8); return { ev = "relic", n = n, text = "Find " .. n .. " relics in the ruins" } end,
    function() local n = random(5, 12); return { ev = "pet", n = n, text = "Pet your fish " .. n .. " times" } end,
    function() local n = random(6, 10); return { ev = "play", n = n, text = "Have fish play with a favorite toy " .. n .. " times" } end,
    function() local m = random(1, 6); return { ev = "mood" .. m, n = 1, text = "Hatch a fish with a " .. MOODS[m].id .. " side", big = true } end,
  }
  local r
  for _ = 1, 20 do r = kinds[random(#kinds)](); if not used[r.ev] then break end end
  r.have, r.sparks, r.xp, r.moon = 0, floor(60 * L ^ 1.3) * (r.big and 2 or 1), 18 + 9 * L, (r.big or random() < .35) and 1 or 0
  return r
end
note = function(ev, n)
  for _, r in ipairs(S.req) do
    if r.ev == ev and r.have < r.n then
      r.have = min(r.n, r.have + (n or 1))
      if r.have >= r.n then say("Request done: " .. r.text .. ".  Claim it under REQUESTS."); sound(880, 1100); if G.mode == "cove" then drawRail() end end
    end
  end
end
local function doneRequests() local n = 0; for _, r in ipairs(S.req) do if r.have >= r.n then n = n + 1 end end; return n end

---------------------------------------------------------------- REEFS
local RELICS = { "Glass Compass", "Jade Whistle", "Tin Soldier", "Moth Brooch", "Broken Sextant", "Silver Thimble",
  "Clay Fox", "Pocket Dial", "Coral Comb", "Opal Button", "Bronze Key", "Star Chart" }

local function newReef(name)
  S = { name = name, sparks = 250, moon = 5, xp = 0, level = 1, fish = {}, seen = {}, eggs = {}, nests = 1, inv = {},
    themes = { dusk = true }, coves = { { bg = "dusk", cap = 6, decor = {} } }, cove = 1, nextId = 0,
    req = {}, lesson = 1, dives = 3, relics = {}, gifts = {}, saved = now() }
  newFish(1, false, 1, true); newFish(2, false, 1, true)
  S.xp, S.level, S.moon, S.sparks = 0, 1, 5, 250
  S.coves[1].decor = { { id = "reeds", x = 22 }, { id = "stone", x = 112 } }
  for i = 1, 3 do S.req[i] = makeRequest() end
end

local function wake(n)                        -- load a reef and catch up on the time away
  slot, S = n, readSlot(n)
  local away = max(0, min(CONFIG.OFFLINE_HOURS * 3600, now() - (S.saved or now())))
  for _ = 1, floor(away / 300) do pass(300) end
  pass(away % 300)
  if away > 120 then
    local n2 = 0
    for _, f in ipairs(S.fish) do n2 = n2 + f.purse end
    G.msg = "Welcome back, " .. S.name .. ". The reef glowed on for " .. short(away) .. "; " .. comma(n2) .. " sparks are waiting."
  else G.msg = "Welcome back, " .. S.name .. "." end
  G.msgAt = computer.uptime()
end

---------------------------------------------------------------- THE COVE, LIVE
local rects = {}                              -- pixels to put back before the next picture
local function restore()
  for i = 1, #rects, 4 do
    local x1, y1, x2, y2 = rects[i], rects[i + 1], rects[i + 2], rects[i + 3]
    for y = y1, y2 do local o = (y - 1) * W; for x = o + x1, o + x2 do px[x] = bg[x] end end
    touchRows(x1, x2, floor((y1 + 1) / 2), floor((y2 + 1) / 2))
  end
  for i = #rects, 1, -1 do rects[i] = nil end
end
local function own(x, y, w, h)
  local x2, y2 = min(VW, x + w - 1), min(VH, y + h - 1)
  x, y = max(1, x), max(1, y)
  if x > x2 or y > y2 then return end
  local n = #rects
  rects[n + 1], rects[n + 2], rects[n + 3], rects[n + 4] = x, y, x2, y2
end
local function show(s, x, y, flip)
  x, y = floor(x), floor(y)
  own(x, y, s.w, s.h)
  blit(s, x, y, flip, VW, VH)
end
local function spot(x, y, c)
  x, y = floor(x), floor(y)
  if x >= 1 and x <= VW and y >= 1 and y <= VH then
    own(x, y, 1, 1)
    px[(y - 1) * W + x] = c
    local r = floor((y + 1) / 2)
    touchRows(x, x, r, r)
  end
end

local function view() return G.visit or S end
local function decorPos(d)
  local it = IT[d.id]
  local x = max(1, min(VW - it.w + 1, d.x))
  if it.hang then return x, 1 end
  return x, floorY(x + floor(it.w / 2)) - it.h + 4
end

local function actorFor(f)
  return { f = f, x = random(30, 110), y = random(25, 62), tx = random(30, 110), ty = random(25, 60), flip = random() < .5, v = 0, wait = 0, ph = random() * 4 }
end

enterCove = function(i)
  local R = view()
  if not G.visit then S.cove = i end
  G.at = i
  local c = R.coves[i]
  setPalette(TH[c.bg].tones)
  paintTheme(c.bg)
  for d = 1, #c.decor do if IT[c.decor[d].id].n == 1 then
    local x, y = decorPos(c.decor[d])
    blit(itemArt(c.decor[d].id, 0), x, y, false, VW, VH, bg)
  end end
  for k = #rects, 1, -1 do rects[k] = nil end
  for y = 1, VH do local o = (y - 1) * W; for x = o + 1, o + VW do px[x] = bg[x] end end
  for y = 1, VR do local o = (y - 1) * W; for x = o + 1, o + VW do tc[x] = false end end
  touchRows(1, VW, 1, VR)
  local old = {}
  for _, a in ipairs(actors) do old[a.f] = a end
  actors, flakes, bubbles, motes = {}, {}, {}, {}
  for _, f in ipairs(R.fish) do if f.cove == i then actors[#actors + 1] = old[f] or actorFor(f) end end
  for k = 1, 9 do motes[k] = { x = random(1, VW), y = random(8, 74), p = random() * 6 } end
  G.mode = "cove"
  buttons = {}
  drawRail(); drawStrip()
end

local function eat(a, k)
  table.remove(flakes, k)
  local f = a.f
  f.full = min(100, f.full + 12)
  f.happy = min(100, f.happy + 2)
  f.grow = f.grow + 4
  a.pop = { "+", .8 }
  addXP(1); note("feed")
  if G.sel == f then drawStrip() end
end

local function moveFish(a, dt)
  local f = a.f
  local st = G.visit and 3 or stageOf(f)
  local w, h = 42 * SIZE[st], 30 * SIZE[st]
  local speed = 9 + (SP[f.sp].moods[1] == 5 and 5 or 0) - (SP[f.sp].moods[1] == 3 and 3 or 0)
  -- food first
  local near, best
  if f.full < 97 and not G.visit then
    for k, fl in ipairs(flakes) do
      local d = (fl.x - a.x) ^ 2 + (fl.y - a.y) ^ 2
      if not best or d < best then near, best = k, d end
    end
  end
  if near then
    a.tx, a.ty, a.wait, a.toy, speed = flakes[near].x, flakes[near].y, 0, nil, 26
    if best < (6 * SIZE[st] + 5) ^ 2 then eat(a, near) end
  elseif a.wait > 0 then
    a.wait = a.wait - dt
    if a.toy and a.wait <= 0 then
      if not G.visit then
        f.happy = min(100, f.happy + 3); note("play")
      end
      a.pop, a.toy = { "note", 1.2 }, nil
    end
    speed = 0
  end
  local dx, dy = a.tx - a.x, a.ty - a.y
  local d = sqrt(dx * dx + dy * dy)
  if d < 3 and a.wait <= 0 and not near then
    local toy
    if a.goal then a.wait, a.toy, a.goal = 2.5, a.goal, nil
    else
      for _, t in ipairs(view().coves[G.at].decor) do if IT[t.id].toy and loves(f, t.id) and random() < .3 then toy = t end end
      if toy then
        local x, y = decorPos(toy)
        a.tx, a.ty, a.goal = x + IT[toy.id].w / 2 + random(-4, 4), y + IT[toy.id].h * .45, toy.id
        a.ty = max(16, min(68, a.ty))
      else
        a.tx, a.ty = random(floor(w / 2), VW - floor(w / 2)), random(16, 68)
        if random() < .35 then a.wait = random() * 2.5 end
      end
    end
  elseif speed > 0 and d > 0 then
    a.v = a.v + (speed - a.v) * min(1, dt * 2.5)
    a.x, a.y = a.x + dx / d * min(d, a.v * dt), a.y + dy / d * min(d, a.v * dt * .7)
    if abs(dx) > 2 then a.flip = dx < 0 end
  else a.v = a.v * .8 end
  a.ph = (a.ph + dt * (2 + a.v * .16)) % 4
  a.w, a.h = w, h
end

local GLOW = canvas(5, 5)
oval(GLOW, 3, 3, 2.4, 2.4, 0xFFFFBF, 0xFFB640)
local NOTE = canvas(5, 6)
box(NOTE, 4, 1, 1, 5, 0xFFFFFF); box(NOTE, 2, 5, 2, 2, 0xFFFFFF); box(NOTE, 5, 1, 1, 2, 0xFFFFFF)
local PLUS = canvas(3, 3)
box(PLUS, 1, 2, 3, 1, 0x66FF80); box(PLUS, 2, 1, 1, 3, 0x66FF80)

local function frame(dt)
  G.t = G.t + dt
  restore()
  local t = G.t
  local cove = view().coves[G.at]
  for k, m in ipairs(motes) do                       -- drifting plankton
    m.x = (m.x + dt * 1.2) % VW
    if floor(t * .7 + m.p) % 4 ~= 0 then spot(m.x, m.y + sin(t * .4 + m.p) * 3, k % 3 == 0 and 0xFFFFBF or 0x99DBBF) end
  end
  for _, d in ipairs(cove.decor) do
    local it = IT[d.id]
    if it.n > 1 then local x, y = decorPos(d); show(itemArt(d.id, t * 2.5), x, y) end
    if it.bubbles and random() < dt * 1.6 then local x, y = decorPos(d); bubbles[#bubbles + 1] = { x = x + 8 + random(-1, 1), y = y } end
  end
  if random() < dt * .25 then bubbles[#bubbles + 1] = { x = random(10, VW - 10), y = 80 } end
  for k = #bubbles, 1, -1 do
    local b = bubbles[k]
    b.y = b.y - dt * 11
    if b.y < 2 then table.remove(bubbles, k) else
      local x, y = b.x + sin(b.y * .3) * 1.5, b.y
      spot(x, y, 0xCCFFFF); spot(x + 1, y + 1, 0x6692BF)
    end
  end
  for k = #flakes, 1, -1 do
    local fl = flakes[k]
    fl.y = fl.y + dt * 5; fl.x = fl.x + sin(t * 3 + fl.p) * .25
    if fl.y > 84 then table.remove(flakes, k) else spot(fl.x, fl.y, 0xFFB640); spot(fl.x + 1, fl.y, 0xCC6D00) end
  end
  for _, a in ipairs(actors) do
    moveFish(a, dt)
    local f = a.f
    local st = G.visit and 3 or stageOf(f)
    local s = fishSprite(f.sp, st, floor(a.ph) % 4, f.shim)
    local x, y = a.x - s.w / 2, a.y - s.h / 2 + sin(t * 1.3 + f.id) * 1.4
    show(s, x, y, a.flip)
    if f.shim and floor(t * 3 + f.id) % 3 == 0 then spot(x + (t * 37 + f.id * 11) % s.w, y + (t * 23) % s.h, 0xFFFFFF) end
    if a.pop then
      show(a.pop[1] == "+" and PLUS or NOTE, a.x, y - 6 + a.pop[2] * 3)
      a.pop[2] = a.pop[2] - dt
      if a.pop[2] <= 0 then a.pop = nil end
    elseif not G.visit and f.purse >= rateOf(f) * 1.5 then show(GLOW, a.x - 2, y - 5 + sin(t * 2 + f.id)) end
    if G.sel == f then
      for i = 0, 3 do spot(a.x - 3 + i * 2, y + s.h + 1, 0xFFFFFF) end
    end
  end
  if G.place then                                    -- the piece being placed follows the last click
    show(itemArt(G.place.id, t * 2.5), decorPos(G.place))
  end
end

---------------------------------------------------------------- RAIL + STRIP
local RX0 = VW + 1
local function button(x, y, w, h, fn) buttons[#buttons + 1] = { x, y, w, h, fn } end
local function bar(x, y, w, v, c, back)
  rect(x, y, w, 1, back or C.panel)
  local n = floor(w * max(0, min(1, v)) + .5)
  if n > 0 then rect(x, y, n, 1, c) end
end
local function push(x, y, w, label, fn, c, fg)       -- a one-row button
  rect(x, y, w, 1, c or C.line)
  center(x, w, y, label, fg or C.cream)
  button(x, y, w, 1, fn)
end

local function collectFrom(f)
  local n = floor(f.purse)
  if n < 1 then return 0 end
  f.purse = f.purse - n
  S.sparks = S.sparks + n
  note("collect", n)
  return n
end
local function collectAll()
  local n = 0
  for _, f in ipairs(S.fish) do n = n + collectFrom(f) end
  if n > 0 then addXP(min(20, ceil(n / 60))); sound(990, 1320); say("Collected " .. comma(n) .. " sparks from every cove.")
  else say("Nothing to collect yet.") end
  drawRail()
end

local MENU = {
  { "F", "FEED", function() G.tool = G.tool ~= "feed" and "feed" or nil; G.place = nil; say(G.tool and "Click the water to drop food. 2 sparks a pinch." or ""); drawRail() end, "feed" },
  { "C", "COLLECT", collectAll },
  { "S", "SHOP", function() openPanel("shop") end },
  { "N", "NURSERY", function() openPanel("nursery") end },
  { "A", "ALMANAC", function() openPanel("almanac") end },
  { "R", "REQUESTS", function() openPanel("requests") end },
  { "V", "RUIN DIVE", function() openPanel("dive") end },
  { "D", "DECORATE", function() G.tool = G.tool ~= "decor" and "decor" or nil; G.place = nil; G.page = 1; drawRail(); drawStrip() end, "decor" },
  { "B", "NEIGHBORS", function() openPanel("friends") end },
  { "O", "OPTIONS", function() openPanel("options") end },
}
local COVES = { { 1, 0 }, { 3, 500 }, { 5, 2500 }, { 8, 9000 }, { 11, 30000 } }

local function goCove(i)
  if S.coves[i] then G.sel, G.place, G.tool = nil, nil, nil; return enterCove(i) end
  local c = COVES[i]
  if i > #S.coves + 1 then return say("Open cove " .. #S.coves + 1 .. " first.") end
  if S.level < c[1] then return say("Cove " .. i .. " opens at level " .. c[1] .. ".") end
  if S.sparks < c[2] then return say("Opening cove " .. i .. " costs " .. comma(c[2]) .. " sparks.") end
  S.sparks = S.sparks - c[2]
  S.coves[i] = { bg = "dusk", cap = 6, decor = {} }
  addXP(60); sound(660, 990)
  enterCove(i); say("A new cove! Decorate it and move some fish in.")
end

drawRail = function()
  for i = #buttons, 1, -1 do if buttons[i][1] >= RX0 then table.remove(buttons, i) end end
  rect(RX0, 1, 18, H, C.panel)
  local x = RX0 + 1
  if G.visit then
    text(x, 2, "VISITING", C.dim); text(x, 3, G.visit.name:sub(1, 16), C.gold)
    text(x, 5, "Level " .. G.visit.level, C.cream)
    for i = 1, #G.visit.coves do push(x, 6 + i * 2, 16, "Cove " .. i, function() enterCove(i) end, i == G.at and C.gold or C.card, i == G.at and C.ink or C.cream) end
    push(x, 20, 16, "LEAVE A GIFT", function() G.gift() end, C.line)
    push(x, 23, 16, "GO HOME", function() G.visit = nil; actors = {}; enterCove(S.cove) end, C.gold, C.ink)
    return
  end
  text(x, 2, S.name:sub(1, 16), C.cream)
  text(x, 3, "Level " .. S.level, C.gold)
  bar(x, 4, 16, S.xp / need(S.level), C.gold, C.card)
  text(x, 6, "*", C.gold); text(x + 2, 6, comma(S.sparks) .. (S.sparks < 1e6 and " sparks" or ""), C.cream)
  text(x, 7, "o", C.moon); text(x + 2, 7, S.moon .. " moonbits", C.cream)
  text(x, 9, "COVE", C.dim)
  for i = 1, 5 do
    local on, open = i == S.cove, S.coves[i]
    rect(x + (i - 1) * 3 + 1, 10, 2, 1, on and C.gold or open and C.line or C.card)
    text(x + (i - 1) * 3 + 1, 10, tostring(i), on and C.ink or open and C.cream or C.dim)
    button(x + (i - 1) * 3, 10, 3, 1, function() goCove(i) end)
  end
  text(x, 11, #inCove(S.cove) .. " of " .. S.coves[S.cove].cap .. " fish", C.dim)
  local ready = 0
  for _, e in ipairs(S.eggs) do if e.left <= 0 then ready = ready + 1 end end
  for i, m in ipairs(MENU) do
    local y = 13 + (i - 1) * 3
    local on = m[4] and G.tool == m[4]
    card(x, y, 16, 2, on and C.gold or C.card)
    text(x + 1, y, m[1], on and C.ink or C.gold); text(x + 3, y, m[2], on and C.ink or C.cream)
    local sub, col = "", C.dim
    if m[2] == "NURSERY" then sub = ready > 0 and "egg is ready!" or #S.eggs .. "/" .. S.nests .. " nests"; col = ready > 0 and C.good or col
    elseif m[2] == "REQUESTS" then local n = doneRequests(); sub = n > 0 and n .. " to claim!" or ""; col = C.good
    elseif m[2] == "RUIN DIVE" then sub = floor(S.dives) .. " of 3 ready"
    elseif m[2] == "ALMANAC" then local n = 0; for _ in pairs(S.seen) do n = n + 1 end; sub = n .. " of " .. #SP end
    text(x + 3, y + 1, sub, on and C.ink or col)
    button(x, y, 16, 2, m[3])
  end
  text(x, 45, "LANTERN REEF", C.line)
end

local function takeUp(k)
  local d = table.remove(S.coves[S.cove].decor, k)
  S.inv[d.id] = (S.inv[d.id] or 0) + 1
  enterCove(S.cove)
end

drawStrip = function()
  for i = #buttons, 1, -1 do if buttons[i][1] < RX0 and buttons[i][2] >= VR + 1 then table.remove(buttons, i) end end
  rect(1, VR + 1, VW, 4, C.panel)
  if G.visit then
    text(3, 48, G.msg ~= "" and G.msg or "Take a look around " .. G.visit.name .. "'s reef.", C.cream); return
  end
  if G.tool == "decor" then
    text(2, 47, G.place and "Click where it should go. Click the same spot again to set it down." or "Pick a piece, or click one in the cove to take it back.", C.cream)
    local owned, th = {}, {}
    for _, it in ipairs(ITEMS) do if (S.inv[it.id] or 0) > 0 then owned[#owned + 1] = it end end
    local x = 2
    if #owned == 0 then text(2, 48, "Nothing in storage. The shop sells decorations and toys.", C.dim) end
    for i = (G.page - 1) * 6 + 1, min(#owned, G.page * 6) do
      local it = owned[i]
      local on = G.place and G.place.id == it.id
      push(x, 48, 20, it.name:sub(1, 15) .. " x" .. S.inv[it.id], function()
        G.place = { id = it.id, x = 60 }; drawStrip() end, on and C.gold or C.card, on and C.ink or C.cream)
      x = x + 21
    end
    if #owned > 6 then push(x, 48, 8, "MORE", function() G.page = G.page * 6 >= #owned and 1 or G.page + 1; drawStrip() end) end
    text(2, 50, "BACKDROP", C.dim)
    x = 12
    for _, t in ipairs(THEMES) do if S.themes[t.id] then
      local on = S.coves[S.cove].bg == t.id
      push(x, 50, 18, t.name, function() S.coves[S.cove].bg = t.id; enterCove(S.cove) end, on and C.gold or C.card, on and C.ink or C.cream)
      x = x + 19
    end end
    return
  end
  local f = G.sel
  if f then
    local sp = SP[f.sp]
    local st = stageOf(f)
    text(2, 47, f.name, C.gold)
    text(24, 47, (f.shim and "Shimmering " or "") .. sp.name, C.cream)
    text(2, 48, moodText(f.sp) .. "  -  " .. TIER[sp.tier].name, C.dim)
    local toys = {}
    for _, m in ipairs(sp.moods) do toys[#toys + 1] = IT[MOODS[m].toy].name end
    text(2, 49, "Loves: " .. table.concat(toys, ", "), C.dim)
    text(56, 47, "Fed", C.cream); bar(64, 47, 24, f.full / 100, C.good, C.card)
    text(56, 48, "Happy", C.cream); bar(64, 48, 24, f.happy / 100, 0xFF92BF, C.card)
    local g = TIER[sp.tier].grow
    text(56, 49, "Grown", C.cream); bar(64, 49, 24, f.grow / g, C.moon, C.card)
    text(90, 49, st == 3 and "adult" or short((g - f.grow) / CONFIG.SPEED), C.dim)
    text(90, 47, floor(f.full) .. "%", C.dim); text(90, 48, floor(f.happy) .. "%", C.dim)
    push(100, 47, 18, "RENAME", function() G.ask = { "New name", f.name, function(s) f.name = s; drawStrip() end, 20 }; drawStrip() end)
    push(120, 47, 21, "MOVE TO NEXT COVE", function()
      for k = 1, #S.coves do
        local c = (f.cove + k - 1) % #S.coves + 1
        if c ~= f.cove and S.coves[c].cap > #inCove(c) then f.cove = c; G.sel = nil; enterCove(S.cove); return say(f.name .. " moved to cove " .. c .. ".") end
      end
      say("There is no other cove with room.")
    end)
    local v = floor(TIER[sp.tier].value * (f.shim and 3 or 1) * (st == 3 and 1 or .5))
    push(120, 49, 21, G.sure == f and "SURE? CLICK AGAIN" or "SET FREE (+" .. comma(v) .. ")", function()
      if G.sure ~= f then G.sure = f; return drawStrip() end
      if #S.fish <= 2 then G.sure = nil; return say("Keep at least two fish.") end
      for i, o in ipairs(S.fish) do if o == f then table.remove(S.fish, i) break end end
      S.sparks = S.sparks + v; G.sel, G.sure = nil, nil
      enterCove(S.cove); say(f.name .. " swims off to the open sea. +" .. comma(v) .. " sparks.")
    end, G.sure == f and 0xCC2440 or C.line)
    push(100, 49, 18, "CLOSE", function() G.sel, G.sure = nil, nil; drawStrip() end, C.card)
  end
  if G.ask then
    rect(1, 50, VW, 1, C.card); text(2, 50, G.ask[1] .. ": " .. G.ask[2] .. "_    (Enter to save)", C.gold)
  elseif computer.uptime() - G.msgAt < 9 then text(2, f and 50 or 48, G.msg:sub(1, VW - 3), C.gold)
  elseif not f then text(2, 48, "Click a fish to collect its sparks and see how it is doing.", C.dim) end
end

---------------------------------------------------------------- PANELS
local P = { page = 1, tab = 1 }
local PANELS = {}
openPanel = function(name)
  G.mode, G.panel, G.tool, G.place, G.ask, G.sure = "panel", name, nil, nil, nil, nil
  P.page, P.pick, P.note = 1, {}, ""
  drawPanel()
end
local function closePanel() G.panel = nil; enterCove(S.cove) end
local function tell(s) P.note = s; drawPanel() end
drawPanel = function()
  buttons = {}
  drawRail()
  rect(1, 1, VW, H, C.panel)
  push(VW - 11, 2, 10, "CLOSE", closePanel, C.gold, C.ink)
  PANELS[G.panel]()
  if P.note ~= "" then text(3, 50, P.note:sub(1, VW - 4), C.gold) end
end
local function title(s, sub) big(3, 3, s, 2, C.gold, 0xFF6D40); text(4 + bigW(s, 2) + 3, 6, sub, C.dim) end
local function pager(n, per)
  local pages = max(1, ceil(n / per))
  P.page = min(P.page, pages)
  if pages > 1 then
    push(56, 49, 8, "<", function() P.page = P.page > 1 and P.page - 1 or pages; drawPanel() end)
    center(64, 14, 49, "page " .. P.page .. " of " .. pages, C.dim)
    push(78, 49, 8, ">", function() P.page = P.page < pages and P.page + 1 or 1; drawPanel() end)
  end
  return (P.page - 1) * per + 1, min(n, P.page * per)
end

local function buyFish(i)
  if S.level < LEVEL[i] then return tell("That one comes at level " .. LEVEL[i] .. ".") end
  if S.sparks < PRICE[i] then return tell("Not enough sparks.") end
  local c = room()
  if not c then return tell("Every cove is full. Make room, or widen a cove on the last page.") end
  S.sparks = S.sparks - PRICE[i]
  newFish(i, false, c)
  addXP(10); sound(880); tell(SP[i].name .. " is on its way to cove " .. c .. ".")
end

function PANELS.shop()
  title("SHOP", "Click something to buy it.")
  for i, n in ipairs({ "FISH", "DECORATIONS", "TOYS", "BACKDROPS", "UPGRADES" }) do
    push(3 + (i - 1) * 20, 8, 18, n, function() P.tab, P.page, P.note = i, 1, ""; drawPanel() end, P.tab == i and C.gold or C.card, P.tab == i and C.ink or C.cream)
  end
  local function shelf(k, w, h, cols, name, info, price, lv, moon, fn)
    local x, y = 3 + (k - 1) % cols * (w + 1), 10 + floor((k - 1) / cols) * (h + 1)
    card(x, y, w, h, C.card)
    text(x + 2, y + h - 3, name, C.cream); text(x + 2, y + h - 2, info, C.dim)
    local ok = S.level >= lv
    text(x + 2, y + h - 1, not ok and "Level " .. lv or type(price) == "string" and price or (moon and "o " or "* ") .. comma(price), not ok and C.bad or moon and C.moon or C.gold)
    button(x, y, w, h, fn)
    return x, y
  end
  if P.tab == 1 then
    for i = 1, 6 do
      local x, y = shelf(i, 44, 18, 3, SP[i].name, moodText(i) .. "  -  loves the " .. IT[MOODS[i].toy].name, PRICE[i], LEVEL[i], false, function() buyFish(i) end)
      blit(fishSprite(i, 3, 0), x + 1, y * 2 - 1)
    end
  elseif P.tab == 2 or P.tab == 3 then
    local l = {}
    for _, it in ipairs(ITEMS) do if (it.toy ~= nil) == (P.tab == 3) then l[#l + 1] = it end end
    local a, b = pager(#l, 6)
    for i = a, b do
      local it = l[i]
      local have = S.inv[it.id] or 0
      local x, y = shelf(i - a + 1, 44, 18, 3, it.name, it.toy and "Favorite of " .. MOODS[it.toy].id .. " fish" or "Charm +" .. it.charm .. (it.n > 1 and ", moves" or ""), it.price, it.lv, false, function()
        if S.level < it.lv then return tell("That comes at level " .. it.lv .. ".") end
        if S.sparks < it.price then return tell("Not enough sparks.") end
        S.sparks = S.sparks - it.price
        S.inv[it.id] = have + 1
        addXP(8); sound(880); tell(it.name .. " bought. Place it with DECORATE.")
      end)
      if have > 0 then text(x + 34, y + 17, have .. " stored", C.good) end
      blit(itemArt(it.id, 0), x + floor((44 - it.w) / 2), y * 2 + max(0, floor((29 - it.h) / 2)), false, W, (y + 14) * 2)
    end
  elseif P.tab == 4 then
    for i, t in ipairs(THEMES) do
      local x, y = shelf(i, 44, 18, 3, t.name, "For any cove, as often as you like", S.themes[t.id] and "Yours" or t.price, t.lv, false, function()
        if S.themes[t.id] then return tell("You have it. Hang it up with DECORATE.") end
        if S.level < t.lv then return tell("That comes at level " .. t.lv .. ".") end
        if S.sparks < t.price then return tell("Not enough sparks.") end
        S.sparks = S.sparks - t.price
        S.themes[t.id] = true
        addXP(25); sound(880); tell(t.name .. " bought. Hang it up with DECORATE.")
      end)
      for py = 0, 25 do for xx = 0, 39 do
        local v = py / 26 * 8 + sin(xx * .2) * .5
        local c = py > 21 + sin(xx * .15) * 2 and t.rest[3] or t.tones[max(1, min(8, floor(v) + 1))]
        pset(x + 2 + xx, y * 2 + 1 + py, q(c))
      end end
    end
  else
    local cv = S.coves[S.cove]
    local nestCost, capCost = ({ 8, 20, 45 })[S.nests], ({ [6] = 1200, [8] = 6000 })[cv.cap]
    local L = {
      { "Another nest", "One more egg at a time (" .. S.nests .. " of 4)", nestCost or "All built", true, function()
        if not nestCost then return end
        if S.moon < nestCost then return tell("Not enough moonbits. Requests, levels and dives give them.") end
        S.moon = S.moon - nestCost; S.nests = S.nests + 1; sound(880); tell("The nursery has " .. S.nests .. " nests now.")
      end },
      { "Widen cove " .. S.cove, "Room for 2 more fish (now " .. cv.cap .. ")", capCost or "Full size", false, function()
        if not capCost then return end
        if S.sparks < capCost then return tell("Not enough sparks.") end
        S.sparks = S.sparks - capCost; cv.cap = cv.cap + 2; sound(880); tell("Cove " .. S.cove .. " holds " .. cv.cap .. " fish now.")
      end },
      { "Trade a moonbit", "1 moonbit for " .. 100 * S.level .. " sparks", 1, true, function()
        if S.moon < 1 then return tell("No moonbits left.") end
        S.moon = S.moon - 1; S.sparks = S.sparks + 100 * S.level; sound(880); tell("Traded.")
      end },
      { "Dive lamp oil", "One more ruin dive right away", 2, true, function()
        if S.moon < 2 then return tell("Not enough moonbits.") end
        if S.dives >= 3 then return tell("The lamps are full already.") end
        S.moon = S.moon - 2; S.dives = min(3, S.dives + 1); sound(880); tell("Lamp filled.")
      end },
    }
    for i, u in ipairs(L) do shelf(i, 66, 6, 2, u[1], u[2], u[3], 1, u[4], u[5]) end
  end
end

-- what two parents can give
local function breed(a, b)
  local h = (a.happy + b.happy) / 2
  for _, r in ipairs(RECIPES) do
    if (r.a == a.sp and r.b == b.sp) or (r.a == b.sp and r.b == a.sp) then
      if random() < .2 + max(0, h - 60) / 100 then return r.out end
    end
  end
  local ma, mb = SP[a.sp].moods, SP[b.sp].moods
  local x, y = ma[random(#ma)], mb[random(#mb)]
  if x == y and random() < .5 then y = mb[random(#mb)] end
  return MIX[x][y]
end
local function pairCost(a, b) return 25 * max(SP[a.sp].tier, SP[b.sp].tier) ^ 2 end

function PANELS.nursery()
  title("NURSERY", "Two happy, grown fish make an egg. Happy parents find rare species.")
  local w = 34
  for i = 1, 4 do
    local x = 3 + (i - 1) * (w + 1)
    card(x, 8, w, 14, C.card)
    local e = S.eggs[i]
    if i > S.nests then center(x, w, 14, "Nest " .. i .. " - in the shop", C.dim)
    elseif not e then center(x, w, 14, "Empty nest", C.dim)
    else
      local t = 1 - e.left / e.total
      blit(eggArt(e.sp, t), x + 6, 16)
      if e.left <= 0 then
        push(x + 2, 20, w - 4, "OPEN THE EGG", function()
          local c = room()
          if not c then return tell("Every cove is full. Make room first.") end
          table.remove(S.eggs, i)
          local fresh = not S.seen[e.sp]
          local f = newFish(e.sp, e.shim, c)
          addXP(TIER[SP[e.sp].tier].xp)
          note("hatch"); for _, m in ipairs(SP[e.sp].moods) do note("mood" .. m) end
          sound(660, 880, 1100, 1320)
          P.show = { f, fresh }
          tell((fresh and "NEW SPECIES: " or "It's a ") .. (e.shim and "shimmering " or "") .. f.name .. "!  It went to cove " .. c .. ".")
          save()
        end, C.good, C.ink)
      else
        text(x + 2, 9, "Warming  " .. short(e.left / CONFIG.SPEED), C.cream)
        bar(x + 2, 19, w - 4, t, C.gold)
        local cost = ceil(e.left / 300)
        push(x + 2, 20, w - 4, "FINISH NOW  (" .. cost .. " moonbit" .. (cost > 1 and "s" or "") .. ")", function()
          if S.moon < cost then return tell("Not enough moonbits.") end
          S.moon = S.moon - cost; e.left = 0; tell("The egg is ready.")
        end)
      end
    end
  end
  local a, b = P.pick[1], P.pick[2]
  local x = text(3, 24, "PARENTS  ", C.dim)
  x = text(x, 24, a and a.name or "(pick one below)", a and C.gold or C.dim)
  x = text(x, 24, "   and   ", C.dim)
  text(x, 24, b and b.name or "(pick another)", b and C.gold or C.dim)
  if a and b then
    local cost = pairCost(a, b)
    push(104, 24, 36, "MAKE AN EGG  (" .. comma(cost) .. " sparks)", function()
      if #S.eggs >= S.nests then return tell("Every nest is taken.") end
      if S.sparks < cost then return tell("Not enough sparks.") end
      if a.happy < 40 or b.happy < 40 then return tell((a.happy < 40 and a or b).name .. " is not in the mood. Feed it and give it a favorite toy (40% happy needed).") end
      S.sparks = S.sparks - cost
      local sp = breed(a, b)
      local t = TIER[SP[sp].tier].egg
      S.eggs[#S.eggs + 1] = { sp = sp, shim = random() < .05 or nil, left = t, total = t }
      a.happy, b.happy = a.happy - 12, b.happy - 12
      P.pick, P.show = {}, nil
      addXP(10); note("pair"); sound(660, 880); tell("An egg! Will it be something new?")
      save()
    end, C.good, C.ink)
  end
  local l = {}
  for _, f in ipairs(S.fish) do if stageOf(f) == 3 then l[#l + 1] = f end end
  if P.show then
    local f = P.show[1]
    card(3, 26, 138, 22, C.card)
    if P.show[2] then big(60, 57, "NEW FISH", 2, C.gold, 0xFF6D40) end
    blit(fishSprite(f.sp, 3, 0, f.shim), 10, 57)
    text(60, 37, f.name .. (f.shim and "  (shimmering: earns double)" or ""), C.cream)
    text(60, 39, moodText(f.sp) .. "  -  " .. TIER[SP[f.sp].tier].name .. "  -  up to " .. rateOf(f) .. " sparks a minute", C.dim)
    push(60, 43, 20, "WONDERFUL", function() P.show = nil; tell("") end, C.gold, C.ink)
    return
  end
  if #l == 0 then text(3, 28, "No grown fish yet.", C.dim) end
  local from, to = pager(#l, 10)
  for i = from, to do
    local f, k = l[i], i - from
    local cx, cy = 3 + k % 5 * 28, 26 + floor(k / 5) * 11
    local on = f == a or f == b
    card(cx, cy, 27, 10, on and C.line or C.card)
    blit(fishSprite(f.sp, 2, 0, f.shim), cx, cy * 2 - 3, false, cx + 26, (cy + 7) * 2)
    text(cx + 1, cy + 8, f.name:sub(1, 18), on and C.gold or C.cream)
    text(cx + 22, cy + 8, floor(f.happy) .. "%", f.happy < 40 and C.bad or C.good)
    text(cx + 1, cy + 9, moodText(f.sp), C.dim)
    button(cx, cy, 27, 10, function()
      if f == a then P.pick = { b } elseif f == b then P.pick = { a }
      elseif a then P.pick = { a, f } else P.pick = { f } end
      P.note = ""; drawPanel()
    end)
  end
end

function PANELS.almanac()
  local n = 0
  for _ in pairs(S.seen) do n = n + 1 end
  title("ALMANAC", n .. " of " .. #SP .. " species found" .. (S.shimmers and ", " .. S.shimmers .. " shimmering" or "") .. ". Every new one gives XP and moonbits.")
  local a, b = pager(#SP, 15)
  for i = a, b do
    local k, sp = i - a, SP[i]
    local x, y = 3 + k % 5 * 28, 8 + floor(k / 5) * 14
    local seen = S.seen[i]
    card(x, y, 27, 13, C.card)
    blit(fishSprite(i, 2, 0, false, not seen), x, y * 2 - 1, false, x + 26, (y + 9) * 2)
    text(x + 1, y + 10, seen and sp.name or "?????", seen and C.cream or C.dim)
    text(x + 21, y + 10, ("*"):rep(sp.tier), C.gold)
    text(x + 1, y + 11, (seen or not sp.from) and moodText(i) or "A special pair", C.dim)
    local hint = i <= 6 and "Shop, level " .. LEVEL[i] or "Mix the two moods"
    if sp.from then
      local p, r = sp.from[1], sp.from[2]
      hint = (S.seen[p] and SP[p].name:sub(1, 13) or "???") .. "+" .. (S.seen[r] and SP[r].name:sub(1, 12) or "???")
    end
    text(x + 1, y + 12, hint, C.moon)
  end
end

function PANELS.requests()
  title("REQUESTS", "Notes the harbor folk drop in the water.")
  for i, r in ipairs(S.req) do
    local y = 9 + (i - 1) * 8
    card(3, y, 138, 7, C.card)
    text(6, y + 1, r.text, C.cream)
    bar(6, y + 3, 70, r.have / r.n, r.have >= r.n and C.good or C.gold)
    text(79, y + 3, comma(r.have) .. " / " .. comma(r.n), C.dim)
    text(6, y + 5, "Reward:  " .. comma(r.sparks) .. " sparks,  " .. r.xp .. " XP" .. (r.moon > 0 and ",  " .. r.moon .. " moonbit" or ""), C.gold)
    if r.have >= r.n then
      push(112, y + 3, 24, "CLAIM", function()
        S.sparks, S.moon = S.sparks + r.sparks, S.moon + r.moon
        table.remove(S.req, i); S.req[#S.req + 1] = makeRequest()
        P.note = ""; addXP(r.xp); sound(880, 1320); drawPanel()
      end, C.good, C.ink)
    elseif S.lesson > #LESSONS then
      push(112, y + 3, 24, "SWAP (1 moonbit)", function()
        if S.moon < 1 then return tell("No moonbits left.") end
        S.moon = S.moon - 1; table.remove(S.req, i); table.insert(S.req, i, makeRequest()); drawPanel()
      end)
    end
  end
  text(3, 34, "RELICS FROM THE RUINS", C.dim)
  text(28, 34, "a full set of 12 gives 10 moonbits, then a new set begins", C.dim)
  for i, n in ipairs(RELICS) do
    local x, y = 3 + (i - 1) % 4 * 35, 36 + floor((i - 1) / 4) * 4
    card(x, y, 34, 3, C.card)
    text(x + 2, y + 1, S.relics[i] and n or "?", S.relics[i] and C.cream or C.dim)
    if S.relics[i] then text(x + 28, y + 1, "x" .. S.relics[i], C.gold) end
  end
end

-- the ruins: every dug spot tells how far the nearest relic is
local DW, DH = 9, 6
local HEAT = { 0xFF2400, 0xFF9200, 0xCCB640, 0x3392BF, 0x3349BF, 0x332480 }
function PANELS.dive()
  title("RUIN DIVE", "The number is how many steps away the closest buried relic is.")
  local D = P.dive
  if not D then
    card(3, 9, 138, 12, C.card)
    text(6, 11, "Your lamp lasts 14 digs. Four relics are hidden in every ruin.", C.cream)
    text(6, 13, "A step goes up, down, left or right. Finding all four gives a moonbit.", C.dim)
    text(6, 15, "Dives ready: " .. floor(S.dives) .. " of 3" .. (S.dives < 3 and "    next in " .. short((1 - S.dives % 1) * 1200 / CONFIG.SPEED) or ""), C.gold)
    push(6, 18, 30, "DIVE", function()
      if S.dives < 1 then return tell("The lamps are still being filled.") end
      S.dives = S.dives - 1
      D = { left = 14, got = 0, at = {}, open = {} }
      local n = 0
      while n < 4 do local k = random(DW * DH); if not D.at[k] then D.at[k] = random(#RELICS); n = n + 1 end end
      P.dive = D; P.note = ""; drawPanel()
    end, C.good, C.ink)
    return
  end
  text(3, 8, "Digs left: " .. D.left, C.cream); text(24, 8, "Relics: " .. D.got .. " of 4", C.gold)
  local over = D.left <= 0 or D.got >= 4
  for k = 1, DW * DH do
    local cx, cy = (k - 1) % DW, floor((k - 1) / DW)
    local x, y = 3 + cx * 15, 10 + cy * 6
    local o = D.open[k]
    if o == "relic" or (over and D.at[k]) then
      card(x, y, 14, 5, o and C.gold or C.line)
      local n = RELICS[D.at[k]]
      local w1, w2 = n:match("(%S+) (%S+)")
      center(x, 14, y + 1, w1, o and C.ink or C.cream); center(x, 14, y + 2, w2, o and C.ink or C.cream)
    elseif o then card(x, y, 14, 5, q(HEAT[min(6, o)])); center(x, 14, y + 2, tostring(o), C.cream)
    else
      card(x, y, 14, 5, C.card)
      for i = 1, 9 do pset(x + 1 + (i * 37 + k * 13) % 12, y * 2 + (i * 23 + k * 7) % 8, C.line) end
      if not over then button(x, y, 14, 5, function()
        D.left = D.left - 1
        if D.at[k] then
          local r = D.at[k]
          D.open[k] = "relic"; D.got = D.got + 1
          S.relics[r] = (S.relics[r] or 0) + 1
          local v = 25 * S.level + random(5, 25)
          S.sparks = S.sparks + v
          addXP(8); note("relic"); sound(880, 1320)
          P.note = "Found: " .. RELICS[r] .. "!  +" .. v .. " sparks"
          if D.got == 4 then S.moon = S.moon + 1; P.note = P.note .. "   The ruin is clear: +1 moonbit" end
          local all = true
          for i = 1, #RELICS do if not S.relics[i] then all = false end end
          if all then
            for i = 1, #RELICS do S.relics[i] = S.relics[i] > 1 and S.relics[i] - 1 or nil end
            S.moon = S.moon + 10; P.note = "A complete set of relics!  +10 moonbits"
          end
          for j, v2 in pairs(D.open) do if v2 ~= "relic" then D.open[j] = 0 end end       -- distances changed
        else D.open[k] = 0; sound(330) end
        for j, v2 in pairs(D.open) do if v2 ~= "relic" then
          local best = 99
          for m in pairs(D.at) do if D.open[m] ~= "relic" then
            best = min(best, abs((m - 1) % DW - (j - 1) % DW) + abs(floor((m - 1) / DW) - floor((j - 1) / DW)))
          end end
          D.open[j] = best
        end end
        drawPanel()
      end) end
    end
  end
  if over then push(56, 47, 30, "BACK TO THE SURFACE", function() P.dive = nil; P.note = ""; drawPanel() end, C.good, C.ink) end
end

function PANELS.friends()
  title("NEIGHBORS", "The other reefs on this computer. One gift a day to each.")
  local k = 0
  for i = 1, 4 do if i ~= slot then
    local r = readSlot(i)
    if r then
      local y = 9 + k * 7
      card(3, y, 138, 6, C.card)
      text(6, y + 1, r.name .. "'s reef", C.gold)
      local n = 0
      for _ in pairs(r.seen) do n = n + 1 end
      text(6, y + 3, "Level " .. r.level .. "   " .. #r.fish .. " fish   " .. n .. " of " .. #SP .. " species", C.cream)
      push(112, y + 2, 24, "VISIT", function()
        save()
        G.panel, G.visit, G.sel, G.msg, actors = nil, r, nil, "", {}
        G.gift = function()
          local day = floor(now() / 86400)
          if S.gifts[r.name] == day then G.msg = "You already left a gift today."; return drawStrip() end
          r.sparks, r.moon = r.sparks + 40 * r.level, r.moon + 1
          r.mail = r.mail or {}
          r.mail[#r.mail + 1] = S.name
          if not writeSlot(i, r) then G.msg = "The gift could not be delivered - is the disk full?"; return drawStrip() end
          S.gifts[r.name] = day
          local v = G.visit; G.visit = nil; addXP(20); save(); G.visit = v
          sound(880, 1320); G.msg = "You left " .. 40 * r.level .. " sparks and a moonbit for " .. r.name .. ".  +20 XP"; drawStrip()
        end
        enterCove(1)
      end, C.gold, C.ink)
      k = k + 1
    end
  end end
  if k == 0 then text(3, 10, "Nobody else has a reef here yet. A second player can start one from the title screen.", C.dim) end
end

function PANELS.options()
  title("OPTIONS", "")
  local function row(y, a, b, fn) text(3, y, a, C.cream); push(40, y, 24, b, fn) end
  row(10, "Sound", S.mute and "OFF" or "ON", function() S.mute = not S.mute; drawPanel() end)
  row(13, "Save the reef", "SAVE NOW", function() P.note = "Saved."; save(); tell(P.note) end)
  row(16, "Another player", "TITLE SCREEN", function() save(); S = nil; G.panel = nil; G.toTitle() end)
  row(19, "Stop playing", "SAVE AND EXIT", function() G.quit = true end)
  text(3, 24, "Free memory: " .. floor(computer.freeMemory() / 1024) .. " KB", C.dim)
  text(3, 26, "The reef saves itself every minute and when you leave.", C.dim)
end

---------------------------------------------------------------- TITLE
local T = {}
G.toTitle = function()
  G.mode, G.sel, G.visit, G.tool, G.place, G.ask = "title", nil, nil, nil, nil, nil
  T.reefs, T.naming, T.del = {}, nil, nil
  for i = 1, 4 do
    local r = readSlot(i)
    T.reefs[i] = r and { r.name, r.level, #r.fish } or false
  end
  T.draw()
end
T.draw = function()
  buttons = {}
  local th = TH.feast
  setPalette(th.tones)
  paintTheme("feast")
  for y = 1, H * 2 do for x = 1, W do
    local sy = min(VH, y)
    px[(y - 1) * W + x] = bg[(sy - 1) * W + (x <= VW and x or 2 * VW - x)]
  end end
  for i = 1, W * H do tc[i] = false end
  touchRows(1, W, 1, H)
  big(40, 10, "LANTERN", 3, 0x330040, 0x330040); big(39, 9, "LANTERN", 3, 0xFFFFBF, 0xFFB640)
  big(57, 29, "REEF", 3, 0x330040, 0x330040); big(56, 28, "REEF", 3, 0xFFB6BF, 0xFF6D40)
  for i, p in ipairs({ { 29, 5, 14, 2 }, { 24, 129, 12, 2 }, { 27, 4, 52, 3 }, { 26, 114, 50, 3 } }) do blit(fishSprite(p[1], p[4], i % 4), p[2], p[3], i % 2 == 0) end
  for i = 1, 4 do
    local r, y = T.reefs[i], 25 + (i - 1) * 5
    card(48, y, 64, 4, C.panel, th.tones[7])
    if T.naming == i then
      text(51, y + 1, "Your name: " .. T.name .. "_", C.gold); text(51, y + 2, "Enter to begin, Backspace on an empty name to go back", C.dim)
    elseif r then
      text(51, y + 1, r[1] .. "'s reef", C.gold); text(51, y + 2, "Level " .. r[2] .. ", " .. r[3] .. " fish", C.cream)
      push(98, y + 1, 12, T.del == i and "REALLY?" or "ERASE", function()
        if T.del ~= i then T.del = i; return T.draw() end
        fs.remove(path(i)); fs.remove(path(i, ".bak")); G.toTitle()
      end, T.del == i and 0xCC2440 or C.card)
      button(48, y, 64, 4, function()
        wake(i)
        G.sel, actors = nil, {}
        if S.mail then
          G.msg = "Gifts were left by: " .. table.concat(S.mail, ", ") .. ".  " .. G.msg; S.mail = nil
        end
        enterCove(S.cove)
      end)
    else
      center(48, 64, y + 1, "Start a new reef", C.cream)
      button(48, y, 64, 4, function() T.naming, T.name = i, ""; T.draw() end)
    end
  end
  text(58, 48, "Q quits", C.cream)
end

---------------------------------------------------------------- INPUT
local function clickCove(x, y)                     -- y in pixels
  if G.visit then return end
  if G.tool == "feed" then
    if S.sparks < 2 then return say("No sparks for food. Collect some first.") end
    if #flakes > 24 then return end
    S.sparks = S.sparks - 2
    for _ = 1, 4 do flakes[#flakes + 1] = { x = x + random(-6, 6), y = max(3, min(70, y + random(-3, 3))), p = random() * 6 } end
    return drawRail()
  elseif G.tool == "decor" then
    local decor = S.coves[S.cove].decor
    if G.place then
      local it = IT[G.place.id]
      local nx = max(1, min(VW - it.w + 1, x - floor(it.w / 2)))
      if G.place.moved and abs(nx - G.place.x) <= 3 then
        if #decor >= 14 then return say("A cove holds 14 pieces.") end
        decor[#decor + 1] = { id = G.place.id, x = G.place.x }
        S.inv[G.place.id] = S.inv[G.place.id] - 1
        if S.inv[G.place.id] <= 0 then S.inv[G.place.id] = nil end
        G.place = nil
        note("place"); sound(660); return enterCove(S.cove)
      end
      G.place.x, G.place.moved = nx, true
      return
    end
    for k = #decor, 1, -1 do
      local dx, dy = decorPos(decor[k])
      local it = IT[decor[k].id]
      if x >= dx and x < dx + it.w and y >= dy and y < dy + it.h then return takeUp(k) end
    end
    return
  end
  for i = #actors, 1, -1 do
    local a = actors[i]
    if a.w and abs(x - a.x) < a.w * .45 and abs(y - a.y) < a.h * .5 then
      local f = a.f
      G.sel, G.sure = f, nil
      local n = collectFrom(f)
      if n >= 1 then sound(990); addXP(1); say("+" .. comma(n) .. " sparks from " .. f.name .. ".")
      elseif G.t - (a.pet or -99) > 10 then
        a.pet = G.t; a.pop = { "note", 1.2 }
        f.happy = min(100, f.happy + 3); note("pet"); say(f.name .. " likes that.")
      else drawStrip() end
      return drawRail()
    end
  end
  if G.sel then G.sel = nil; drawStrip() end
end

local function touch(x, y)
  for i = 1, #buttons do
    local b = buttons[i]
    if x >= b[1] and x < b[1] + b[3] and y >= b[2] and y < b[2] + b[4] then
      if G.ask then G.ask = nil end
      return b[5]()
    end
  end
  if G.mode == "cove" and x <= VW and y <= VR then clickCove(x, y * 2 - 1) end
end

local function key(ch, code)
  local c = ch > 32 and ch < 127 and string.char(ch) or ch == 32 and " " or nil
  if G.mode == "title" then
    if T.naming then
      if ch == 13 then
        local s = T.name:gsub("^%s+", ""):gsub("%s+$", "")
        if s ~= "" then slot = T.naming; newReef(s); actors = {}; save(); G.sel = nil; enterCove(1); say("Welcome, " .. s .. "! REQUESTS shows you around. Start with FEED.") end
        return
      elseif ch == 8 then if T.name == "" then T.naming = nil else T.name = T.name:sub(1, -2) end
      elseif c and #T.name < 14 then T.name = T.name .. c end
      return T.draw()
    end
    if c and c:lower() == "q" then G.quit = true end
    return
  end
  if G.ask then
    local a = G.ask
    if ch == 13 then G.ask = nil; local s = a[2]:gsub("^%s+", ""):gsub("%s+$", ""); if s ~= "" then a[3](s) else drawStrip() end; return
    elseif ch == 8 then a[2] = a[2]:sub(1, -2)
    elseif c and #a[2] < a[4] then a[2] = a[2] .. c end
    return drawStrip()
  end
  if G.visit then if ch == 8 or c == "q" then G.visit = nil; actors = {}; enterCove(S.cove) end; return end
  if ch == 8 or c == "q" or c == "Q" then
    if G.mode == "panel" then closePanel()
    else G.tool, G.place, G.sel = nil, nil, nil; drawRail(); drawStrip() end
    return
  end
  if not c then return end
  local n = tonumber(c)
  if n and n >= 1 and n <= 5 then if G.mode == "panel" then G.panel = nil; G.mode = "cove"; enterCove(S.cove) end; return goCove(n) end
  for _, m in ipairs(MENU) do
    if m[1] == c:upper() then
      if G.mode == "panel" and (m[4] or m[2] == "COLLECT") then closePanel() end
      return m[3]()
    end
  end
end

---------------------------------------------------------------- MAIN
local oldW, oldH = gpu.getResolution()
local oldDepth = gpu.getDepth()
local oldPal = {}

local function main()
  local mw, mh = gpu.maxResolution()
  if mw < W or mh < H or gpu.maxDepth() < 8 then error("Lantern Reef needs a tier 3 GPU and a tier 3 screen.", 0) end
  gpu.setResolution(W, H)
  gpu.setDepth(8)
  for i = 0, 15 do oldPal[i] = gpu.getPaletteColor(i) end
  if gpu.allocateBuffer then
    local ok, b = pcall(gpu.allocateBuffer, W, H)
    if ok and b then vbuf = b end
  end
  math.randomseed(floor(now()) % 2147483647)
  G.toTitle()
  local last, lastSec, lastSave = computer.uptime(), computer.uptime(), computer.uptime()
  local nextFrame = last
  while not G.quit do
    flush()
    local up = computer.uptime()
    local ev = { event.pull(max(0, G.mode == "cove" and nextFrame - up or .5)) }
    while ev[1] do
      if ev[1] == "interrupted" then return end
      if ev[1] == "touch" then touch(floor(ev[3]), floor(ev[4]))
      elseif ev[1] == "key_down" then key(ev[3] or 0, ev[4]) end
      if G.quit then return end
      ev = { event.pull(0) }
      if computer.uptime() - up > .3 then break end
    end
    if ev[1] == "interrupted" then return end
    up = computer.uptime()
    if S then
      if up - lastSec >= 1 then
        local before = #S.eggs > 0 and S.eggs[1].left or 0
        pass(min(60, up - lastSec))
        lastSec = up
        if G.mode == "cove" and not G.visit then drawRail(); drawStrip()
        elseif G.mode == "panel" and (G.panel == "nursery" and #S.eggs > 0 and before > 0 and not P.show) then drawPanel() end
      end
      if up - lastSave >= CONFIG.AUTOSAVE then lastSave = up; save() end
    else lastSec, lastSave = up, up end
    if G.mode == "cove" and up >= nextFrame then
      frame(min(.4, up - last))
      last = up
      nextFrame = up + CONFIG.FRAME
    elseif G.mode ~= "cove" then last = up end
  end
end

local ok, err = xpcall(main, function(e)
  return type(e) == "string" and not e:find("needs a tier 3") and debug.traceback(e) or e
end)
if S then G.visit = nil; pcall(save) end
if vbuf then pcall(gpu.setActiveBuffer, 0); pcall(gpu.freeBuffer, vbuf) end
for i, c in pairs(oldPal) do pcall(gpu.setPaletteColor, i, c) end
gpu.setDepth(oldDepth)
gpu.setResolution(oldW, oldH)
gpu.setForeground(0xFFFFFF)
gpu.setBackground(0x000000)
term.clear()
if not ok and not tostring(err):find("interrupted") then io.stderr:write(tostring(err) .. "\n") end
