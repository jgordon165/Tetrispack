-- Two-player versus, split screen: the rules, with no drawing or input (so
-- the tests can drive it, as game/board.lua's). The port's own mode; the
-- original's Players option was never more than one.
--
-- Two modes, both against the clock (3, 5 or 10 minutes):
--   Score Race  the higher score when time runs out wins.
--   Battle      the same, and clearing 2, 3 or 4 rows at once sends 1, 2
--               or 4 rows of garbage to the other side. Rows sent first
--               cancel garbage waiting on your own side.
-- In both, a player whose blocks reach the top loses at once, and the other
-- wins while still playing.
local Board = require("game.board")

local Versus = {}
Versus.__index = Versus

Versus.modes = { "Score Race", "Battle" }
Versus.minutes = { 3, 5, 10 }
-- Garbage rows sent for 1, 2, 3, 4 rows cleared at once.
Versus.attack = { 0, 1, 2, 4 }

-- A random number source like math.random(n), from its own seed: each
-- player gets one from the same seed, so both are dealt the same pieces (and
-- the same starting rows) in the same order.
function Versus.dealer(seed)
  local state = seed % 2147483647
  if state <= 0 then state = state + 2147483646 end
  return function(n)
    state = state * 48271 % 2147483647    -- Park-Miller
    return state % n + 1
  end
end

-- opts: mode ("Score Race" | "Battle"), minutes, level, rows (both
-- players start alike), seed (default: random).
function Versus.new(opts)
  local v = setmetatable({}, Versus)
  v.mode = opts.mode or "Score Race"
  v.time = (opts.minutes or 3) * 60   -- seconds left
  v.players = {}
  local seed = opts.seed or math.random(1, 2147483646)
  for i = 1, 2 do
    local b = Board.new({ level = opts.level, rows = opts.rows, rng = Versus.dealer(seed) })
    v.players[i] = { board = b, sent = 0 }
  end
  v.result = nil                      -- { winner = 1 | 2 | nil (a draw), why = "topout" | "time" }
  return v
end

function Versus:battle() return self.mode == "Battle" end

-- Player i cleared n rows at once: in Battle, garbage for the other side
-- (less whatever was waiting on i's own).
function Versus:cleared(i, n)
  if not self:battle() then return 0 end
  local send = Versus.attack[math.min(n, #Versus.attack)] or 0
  local own = self.players[i].board
  local cancel = math.min(send, own.garbage)
  own.garbage = own.garbage - cancel
  send = send - cancel
  if send > 0 then
    local other = self.players[3 - i]
    other.board.garbage = other.board.garbage + send
    self.players[i].sent = self.players[i].sent + send
  end
  return send
end

-- The clock and the end of the match: call once a frame while playing.
-- Returns the result once there is one.
function Versus:update(dt)
  if self.result then return self.result end
  local a, b = self.players[1].board.over, self.players[2].board.over
  if a or b then
    -- Both topped out on the same frame: a draw.
    local winner = nil
    if not (a and b) then winner = a and 2 or 1 end
    self.result = { winner = winner, why = "topout" }
    return self.result
  end
  self.time = math.max(0, self.time - dt)
  if self.time <= 0 then
    local s1, s2 = self.players[1].board.score, self.players[2].board.score
    self.result = { winner = s1 > s2 and 1 or (s2 > s1 and 2 or nil), why = "time" }
  end
  return self.result
end

-- "4:59": the clock, rounded up so it reads 0:00 only at the end.
function Versus:clock()
  local s = math.ceil(self.time)
  return ("%d:%02d"):format(s // 60, s % 60)
end

return Versus
