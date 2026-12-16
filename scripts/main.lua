-- Tetrispack game entry, laid out like Tetris for Windows 2.00: the level's
-- background tiled over the window, the score panel on the left, the
-- playfield in its gray frame, full rows blinking before they go.
-- The host calls game.update(dt), game.draw() and game.keypressed(key, repeat).
local Board = require("game.board")
local Versus = require("game.versus")
local pieces = require("game.pieces")
local skin = require("game.skin")
local layout = require("game.layout")
local input = require("ui.input")
local Panel = require("ui.panel")
local About = require("ui.about")
local Entry = require("ui.entry")
local scores = require("game.scores")
local settings = require("game.settings")
local jukebox = require("music.jukebox")

local W, H = layout.w, layout.h
-- On the Xbox 360, Exit ends the title and the console goes back to its
-- dashboard, or to the .xex set in tetrispack.ini (tp.exit_name names it);
-- the menu says which.
local toDashboard = tp.platform ~= nil and tp.platform():find("^Xbox 360") ~= nil
local exitTo = "Dashboard"
if toDashboard and tp.exit_name and tp.exit_name() ~= "" then exitTo = tp.exit_name():sub(1, 20) end
-- The original blinks full rows by inverting them on 10 passes (5 flashes).
local BLINK_PASSES, BLINK_STEP = 10, 0.06

game = {}

local state = "idle"        -- idle (before F2), play, pause, over
local board
local startLevel = 1        -- Skill > Starting Level
local startRows = 0         -- Skill > Starting Rows
local preview = false       -- Options > Piece Preview (off in the original until chosen)
local blink = nil           -- { pass = n, t = seconds } while rows clear
local popups = {}           -- open popups, the last one on top (ui/panel.lua)
local sfxVolume = 7         -- Options > Sound Effects, 0-10
local highscores = {}       -- the top ten (game/scores.lua)
local playerName, playerQuote = "", ""   -- the last ones entered in the Hall of Fame
local heardPlaced = 0       -- board.placed when we last played "place"
local resumeAfterMenu = false
-- Options > Players 2: a split-screen match (game/versus.lua).
local players = 1
local versusMode = "Score Race"   -- or "Battle"
local versusMinutes = 3
local versus = nil                -- the match, while Players is 2
local held = {}                   -- two players: [player][action] = held left / right, for repeats
-- Left / Right repeat while held in a two-player game (both players at once,
-- which the keyboard's own repeat can't do).
local REPEAT_DELAY, REPEAT_RATE = 0.17, 0.05

local function newBoard()
  if players == 2 then
    versus = Versus.new({ mode = versusMode, minutes = versusMinutes, level = startLevel, rows = startRows })
    for _, p in ipairs(versus.players) do p.blink, p.heard = nil, 0 end
    board = versus.players[1].board
  else
    versus = nil
    board = Board.new({ level = startLevel, rows = startRows })
  end
  held = { {}, {} }
  blink = nil
  heardPlaced = 0
end

-- A landing sound for every piece that has landed since we last looked
-- (dropped by the player or by gravity).
local function landed()
  if board.placed > heardPlaced then
    heardPlaced = board.placed
    tp.sfx("place")
  end
end

local function start()
  newBoard()
  state = "play"
end

local function pause(on)
  if on and state == "play" then state = "pause"
  elseif not on and state == "pause" then state = "play" end
end

local function push(p) popups[#popups + 1] = p end

-- Closes popup `p` (wherever it is in the stack); a game the menu paused
-- carries on once none are left.
local closeAll
local function close(p)
  for i = #popups, 1, -1 do
    if popups[i] == p then table.remove(popups, i); break end
  end
  if #popups == 0 then closeAll() end
end

-- The options, as saved between runs (game/settings.lua).
local function saveSettings()
  settings.save({
    start_level = startLevel, start_rows = startRows, preview = preview, sfx_volume = sfxVolume,
    music = jukebox.choice, music_style = jukebox.style, music_volume = jukebox.volume,
    bg_gradient = skin.gradient,
    players = players, versus_mode = versusMode, versus_minutes = versusMinutes,
    player_name = playerName, player_quote = playerQuote,
  })
end

local function oneOf(v, list)
  for _, x in ipairs(list) do if x == v then return v end end
end

local function loadSettings()
  local t = settings.load()
  local tenth = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }
  startLevel = oneOf(t.start_level, { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }) or startLevel
  startRows = oneOf(t.start_rows, { 0, 1, 3, 5, 7, 9 }) or startRows
  if type(t.preview) == "boolean" then preview = t.preview end
  if type(t.bg_gradient) == "boolean" then skin.gradient = t.bg_gradient end
  players = oneOf(t.players, { 1, 2 }) or players
  versusMode = oneOf(t.versus_mode, Versus.modes) or versusMode
  versusMinutes = oneOf(t.versus_minutes, Versus.minutes) or versusMinutes
  sfxVolume = oneOf(t.sfx_volume, tenth) or sfxVolume
  jukebox.choice = oneOf(t.music, jukebox.choices) or jukebox.choice
  jukebox.style = oneOf(t.music_style, jukebox.styleNames) or jukebox.style
  jukebox.volume = oneOf(t.music_volume, tenth) or jukebox.volume
  if type(t.player_name) == "string" then playerName = t.player_name end
  if type(t.player_quote) == "string" then playerQuote = t.player_quote end
end

-- Closes every popup; a game the menu paused carries on.
function closeAll()
  popups = {}
  if resumeAfterMenu then pause(false) end
  resumeAfterMenu = false
end

-- A message: lines of text, then choices (default just OK). choice(i) runs
-- after the popup closes.
local function message(title, lines, choices, choice, focus)
  local rows = {}
  for _, l in ipairs(lines) do rows[#rows + 1] = { text = l, center = not l:find("\t") } end
  rows[#rows + 1] = { text = "" }
  local first = #rows + 1
  for i, c in ipairs(choices or { "OK" }) do
    rows[#rows + 1] = { label = c, center = true, action = function()
      popups[#popups] = nil
      if choice then choice(i) end
    end }
  end
  push(Panel.new({ title = title, rows = rows, visible = #rows, width = 300,
                   focus = first + (focus or 1) - 1 }))
end

-- Before a game, a new setting shows at once (level, background, rows).
local function settingsChanged()
  if state == "idle" or state == "over" then newBoard(); state = "idle" end
end

local function running() return state == "play" or state == "pause" end

-- The original's About box, centred on the window.
local function openAbout()
  push(About.new({ x = math.floor((W - About.W) / 2), y = math.floor((H - About.H) / 2) }))
end

-- "Tetris Experts": the top ten as the original lays them out - the score,
-- the name, the cool quote. `rank` stands out (a new entry).
local function showScores(rank)
  local rows = {}
  for i = 1, scores.max do
    local e = highscores[i]
    rows[#rows + 1] = e and { cols = { e.score, e.name ~= "" and e.name or "-", e.quote }, hot = (i == rank) }
                        or { cols = { "", "-", "" } }
  end
  rows[#rows + 1] = { text = "" }
  local panel
  rows[#rows + 1] = { label = "OK", center = true, action = function() close(panel) end }
  rows[#rows + 1] = { label = "Clear High Scores", center = true, action = function()
      message("High Scores", { "Clear the high score table?" }, { "Yes", "No" }, function(i)
        if i == 1 then
          highscores = {}
          scores.save(highscores)
          close(panel)
          showScores()
        end
      end, 2)
    end }
  panel = Panel.new({ title = "Tetris Experts", rows = rows, visible = #rows, width = 600,
                      focus = scores.max + 2,
                      columns = { { x = 0, w = 70, right = true }, { x = 90, w = 220 }, { x = 324, w = 250 } } })
  push(panel)
end

-- A game is over: the sad sound, then the Hall of Fame if the score made
-- the table, else just "Game Over!".
local function gameOver()
  tp.sfx("game_over")
  if not scores.qualifies(highscores, board.score) then
    message("Tetris", { "Game Over!" })
    return
  end
  local score, level, lines = board.score, board.level, board.lines
  push(Entry.new({ name = playerName, quote = playerQuote, score = score, done = function(name, quote)
    playerName, playerQuote = name, quote
    saveSettings()
    local rank = scores.insert(highscores, { score = score, level = level, lines = lines, name = name, quote = quote })
    scores.save(highscores)
    showScores(rank)
  end }))
end

local function settingsPanel()
  return Panel.new({ title = "Tetris", width = 280, visible = 13, rows = {
    { header = "GAME" },
    { label = "New Game", action = function() closeAll(); start() end },
    { label = function() return (state == "pause" and not resumeAfterMenu) and "Resume" or "Pause" end,
      enabled = running,
      action = function()
        -- The menu paused the game: Pause keeps it paused, Resume carries on.
        local resume = state == "pause" and not resumeAfterMenu
        popups = {}
        resumeAfterMenu = false
        pause(not resume)
      end },
    { label = "High Scores", action = function() showScores() end },
    { label = toDashboard and ("Exit to " .. exitTo) or "Exit", action = function()
        local ask = exitTo == "Dashboard" and "Return to the dashboard?" or ("Go to " .. exitTo .. "?")
        message("Tetris", { toDashboard and ask or "End Tetris?" }, { "Yes", "No" },
                function(i) if i == 1 then tp.quit(0) end end, 2)
      end },
    { header = "SKILL" },
    { label = "Starting Level", values = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 },
      get = function() return startLevel end,
      set = function(v) startLevel = v; settingsChanged(); saveSettings() end },
    { label = "Starting Rows", values = { 0, 1, 3, 5, 7, 9 },
      get = function() return startRows end,
      set = function(v) startRows = v; settingsChanged(); saveSettings() end },
    { header = "OPTIONS" },
    { label = "Piece Preview", values = { "Off", "On" },
      get = function() return preview and "On" or "Off" end,
      set = function(v) preview = (v == "On"); saveSettings() end },
    { label = "Players", values = { 1, 2 }, get = function() return players end,
      set = function(v)
        -- A different number of players: a new game, waiting for F2.
        if v ~= players then players = v; newBoard(); state = "idle" end
        saveSettings()
      end },
    { label = "Versus Mode", values = Versus.modes, enabled = function() return players == 2 end,
      get = function() return versusMode end,
      set = function(v) versusMode = v; settingsChanged(); saveSettings() end },
    { label = "Time Limit", values = { "3 min", "5 min", "10 min" }, enabled = function() return players == 2 end,
      get = function() return versusMinutes .. " min" end,
      set = function(v) versusMinutes = tonumber(v:match("%d+")); settingsChanged(); saveSettings() end },
    { label = "Music", values = jukebox.choices,
      get = function() return jukebox.choice end,
      set = function(v) jukebox.choice = v; saveSettings() end },
    { label = "Music Style", values = jukebox.styleNames,
      get = function() return jukebox.style end,
      set = function(v) jukebox.style = v; saveSettings() end },
    { label = "Sound Effects", values = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 },
      get = function() return sfxVolume end,
      set = function(v) sfxVolume = v; tp.sfx_volume(v / 10); tp.sfx("rotate"); saveSettings() end },
    { label = "Music Volume", values = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 },
      get = function() return jukebox.volume end,
      set = function(v) jukebox.volume = v; saveSettings() end },
    -- New looks and features, beyond the original's. Off until chosen.
    { header = "ENHANCED" },
    { label = "Background Gradient", values = { "Off", "On" },
      get = function() return skin.gradient and "On" or "Off" end,
      set = function(v) skin.gradient = (v == "On"); saveSettings() end },
    { header = "HELP" },
    { label = "How to Play", action = function()
        message("How to Play", {
          "Move and turn the falling pieces",
          "to fill whole rows. Full rows flash",
          "and go; everything above drops.",
          "",
          "1 row 100   2 rows 200",
          "3 rows 400   4 rows 800",
          "plus 6 x level for each piece.",
          "It speeds up as you clear lines.",
        })
      end },
    { label = "Controls", action = function()
        message("Controls", {
          "Left / Right\tMove",
          "Up\tRotate",
          "Down, Space\tDrop",
          "End / Pg Down\tSlide to wall",
          "F2 / F3\tNew / Pause",
          "Esc, F12\tMenu",
          "Right click\tMenu",
          "",
          "Controller\t",
          "D-pad\tMove, Up rotates",
          "A / B\tRotate / Drop",
          "Start\tMenu",
        })
      end },
    { label = "Two Players", action = function()
        message("Two Players", {
          "Options > Players 2: split screen.",
          "Highest score when time's up wins;",
          "reach the top and you lose at once.",
          "Battle: clear 2 / 3 / 4 rows to send",
          "1 / 2 / 4 garbage rows across.",
          "",
          "Player 1\tW A S D, Q / E slide",
          "Player 2\tArrows, End / Pg Dn",
          "Controllers\tfirst / second",
          "F2, Return\tStart",
          "F3, Back\tPause",
        })
      end },
    { label = "About Tetris", action = openAbout },
    { label = "About Tetrispack", action = function()
        message("About", {
          "Tetrispack",
          "a port of Tetris for Windows 2.00",
          "(Microsoft Entertainment Pack),",
          "played from your own TETRIS.EXE.",
          "",
          "Original concept: Alexey Pajitnov",
          "Windows version: Dave Edson",
        })
      end },
  } })
end

local function openMenu()
  resumeAfterMenu = (state == "play")
  pause(true)
  popups = { settingsPanel() }
end

do
  tp.canvas(W, H)
  local ok, err = tp.has_data()
  if ok then
    local name, winver = tp.module()
    tp.log(("data: module %s (Windows %s), %d resources"):format(name, winver, #tp.resources()))
  else
    tp.log("no data: " .. err)
  end
  tp.title("Tetris for Windows")
  loadSettings()
  highscores = scores.load()
  tp.sfx_volume(sfxVolume / 10)
  newBoard()
  -- The intro: the About box over the waiting game, until OK.
  openAbout()
end

-- ---- two players ------------------------------------------------------------

-- The match is over: who won and why, then back to waiting for F2.
local function versusOver(result)
  state = "over"
  tp.sfx("game_over")
  local b1, b2 = versus.players[1].board, versus.players[2].board
  local title = result.winner and ("Player " .. result.winner .. " wins!") or "It's a draw!"
  local lines = { title, "" }
  if result.why == "topout" then
    if result.winner then
      lines[#lines + 1] = ("Player %d's blocks reached the top."):format(3 - result.winner)
    else
      lines[#lines + 1] = "Both reached the top at once."
    end
  else
    lines[#lines + 1] = "Time's up."
  end
  lines[#lines + 1] = ("Player 1: %d   Player 2: %d"):format(b1.score, b2.score)
  message("Two Players", lines)
end

-- One player's move (left / right also start repeating, until let go).
local function versusMove(i, a)
  local b = versus.players[i].board
  if b:busy() then return end
  if a == "left" then b:left()
  elseif a == "right" then b:right()
  elseif a == "rotate" then
    if b:rotate(1) then tp.sfx("rotate") end
  elseif a == "drop" then b:drop()
  elseif a == "slide_left" then b:slide(-1)
  elseif a == "slide_right" then b:slide(1)
  end
end

local function versusKey(key, rep)
  local a = input.action("versus", key)
  if a == "menu" then openMenu(); return end
  if a and rep then return end
  if a == "new" then start(); return end
  if a == "pause" then pause(state == "play"); return end
  if a == "start" and (state == "idle" or state == "over") then start(); return end
  if state ~= "play" then return end
  local i, pa = input.player(key)
  if not i then return end
  -- The host's own repeats are ignored: two players can't share them.
  if rep then return end
  versusMove(i, pa)
  if pa == "left" or pa == "right" then
    held[i][pa] = { key = key, t = -REPEAT_DELAY }
  end
end

function game.keyreleased(key)
  for i = 1, 2 do
    for a, h in pairs(held[i] or {}) do
      if h.key == key then held[i][a] = nil end
    end
  end
end

local function versusUpdate(dt)
  for i, p in ipairs(versus.players) do
    local b = p.board
    for a, h in pairs(held[i]) do
      h.t = h.t + dt
      while h.t >= REPEAT_RATE do
        h.t = h.t - REPEAT_RATE
        versusMove(i, a)
      end
    end
    if b.clearing and not p.blink then
      p.blink = { pass = BLINK_PASSES, t = 0 }
      tp.sfx(#b.clearing >= 3 and "clear_big" or "clear")
    end
    if p.blink then
      p.blink.t = p.blink.t + dt
      while p.blink and p.blink.t >= BLINK_STEP do
        p.blink.t = p.blink.t - BLINK_STEP
        p.blink.pass = p.blink.pass - 1
        if p.blink.pass <= 0 then
          p.blink = nil
          versus:cleared(i, b:collapse())
        end
      end
    else
      b:update(dt)
    end
    if b.placed > p.heard then
      p.heard = b.placed
      tp.sfx("place")
    end
  end
  local result = versus:update(dt)
  if result then versusOver(result) end
end

-- key: a key, controller or mouse name (ui/input.lua). Mouse clicks also
-- pass the canvas position under the pointer (nil outside the canvas).
function game.keypressed(key, rep, x, y)
  -- The top popup takes everything while one is open.
  if #popups > 0 then
    local top = popups[#popups]
    -- Popups that want keys as they are (text entry) or clicks where they land.
    for _, hook in ipairs({ "raw", "pointer" }) do
      if top[hook] then
        local r = top[hook](top, key, x, y)
        if r == "close" then close(top); return
        elseif r then return end
      end
    end
    local a = input.action("ui", key)
    if a == "menu" then closeAll(); return end
    if a and top:key(a) == "close" then close(top) end
    return
  end

  if players == 2 then versusKey(key, rep); return end
  local a = input.action("game", key)
  if a == "menu" then openMenu(); return end
  if rep and (a == "new" or a == "pause" or a == "preview" or a == "drop" or a == "start") then return end
  if a == "new" then start(); return end
  if a == "pause" then pause(state == "play"); return end
  if a == "preview" then preview = not preview; return end

  if state == "idle" or state == "over" then
    -- Skill > Starting Level from the keyboard: 1-9, 0 for 10.
    local n = tonumber(key)
    if n and #key == 1 then
      startLevel = (n == 0) and 10 or n
      settingsChanged()
    elseif a == "start" then
      start()
    end
    return
  end
  if state ~= "play" or board:busy() then return end
  if a == "left" then board:left()
  elseif a == "right" then board:right()
  elseif a == "rotate" then
    if board:rotate(1) then tp.sfx("rotate") end
  elseif a == "drop" then board:drop()
  elseif a == "slide_left" then board:slide(-1)
  elseif a == "slide_right" then board:slide(1)
  end
  landed()
end

function game.update(dt)
  -- Music follows the level's background; it holds while the game is paused
  -- (not while the menu is open, so settings can be heard) and stops at
  -- game over.
  local level = board.level
  if versus then level = math.max(versus.players[1].board.level, versus.players[2].board.level) end
  jukebox.update(level, state ~= "over")
  jukebox.pause(state == "pause" and #popups == 0)
  if state ~= "play" or #popups > 0 then return end
  if versus then versusUpdate(dt); return end
  if board.clearing and not blink then
    blink = { pass = BLINK_PASSES, t = 0 }
    -- A chime as the rows start to blink; a bigger one for three or more.
    tp.sfx(#board.clearing >= 3 and "clear_big" or "clear")
  end
  if blink then
    blink.t = blink.t + dt
    while blink and blink.t >= BLINK_STEP do
      blink.t = blink.t - BLINK_STEP
      blink.pass = blink.pass - 1
      if blink.pass <= 0 then
        blink = nil
        board:collapse()
      end
    end
  else
    board:update(dt)
  end
  landed()
  if board.over then
    state = "over"
    gameOver()
  end
end

local function color(name) return pieces.type[name] end

-- A well: board b in its frame at grid g (layout.grid, or a two-player
-- side's), its rows blinking with bl.
local function drawWell(b, bl, g)
  local board, blink = b, bl
  local wx, wy, ww, wh = layout.well_of(g)
  skin.frame(wx, wy, ww, wh, g.margin)
  tp.fill(wx, wy, ww, wh, 0, 0, 0)
  if state == "idle" then return end

  local inverted = {}
  if blink and blink.pass % 2 == 1 then
    for _, y in ipairs(board.clearing) do inverted[y] = true end
  end
  for y = 0, board.h - 1 do
    local inv = inverted[y]
    if inv then tp.fill(wx, wy + y * g.ch, board.w * g.cw, g.ch, 255, 255, 255) end
    for x = 0, board.w - 1 do
      local n = board.grid[y][x]
      if n then skin.block(color(n), wx + x * g.cw, wy + y * g.ch, g.cw, g.ch, inv) end
    end
  end
  if not board:busy() then
    local p = board.piece
    for _, c in ipairs(board:cells()) do
      local y = p.y + c.y
      if y >= 0 then skin.block(color(p.name), wx + (p.x + c.x) * g.cw, wy + y * g.ch, g.cw, g.ch) end
    end
  end
end

-- The next piece, centred in the box (x, y, w, h) at cw x ch cells.
local function drawNext(name, x, y, w, h, cw, ch)
  local cells = pieces.rotations[name][1]
  local minx, maxx, miny, maxy = 9, -9, 9, -9
  for _, c in ipairs(cells) do
    minx, maxx = math.min(minx, c.x), math.max(maxx, c.x)
    miny, maxy = math.min(miny, c.y), math.max(maxy, c.y)
  end
  local ox = x + math.floor((w - (maxx - minx + 1) * cw) / 2)
  local oy = y + math.floor((h - (maxy - miny + 1) * ch) / 2)
  tp.fill(ox, oy, (maxx - minx + 1) * cw, (maxy - miny + 1) * ch, 0, 0, 0)
  for _, c in ipairs(cells) do
    skin.block(color(name), ox + (c.x - minx) * cw, oy + (c.y - miny) * ch, cw, ch)
  end
end

local function centred(x, w, y, s, r, g, b, scale)
  scale = scale or 1
  tp.text(x + math.floor((w - tp.text_width(s, scale, "system")) / 2), y, s, scale, r, g, b, "system")
end

-- Two players: both wells, the clock, and a panel each between them.
local function drawVersus()
  local L = layout.versus
  for i, p in ipairs(versus.players) do drawWell(p.board, p.blink, L.grids[i]) end
  local c = L.clock
  skin.frame(c.x, c.y, c.w, c.h)
  centred(c.x, c.w, c.y + 6, versusMode, 0, 0, 0)
  local low = state == "play" and versus.time <= 30
  centred(c.x, c.w, c.y + 22, versus:clock(), low and 255 or 0, 0, low and 0 or 128, 2)
  for i, p in ipairs(versus.players) do
    local pn, b = L.panels[i], p.board
    skin.frame(pn.x, pn.y, pn.w, pn.h)
    centred(pn.x, pn.w, pn.y + 8, "Player " .. i, 0, 0, 0)
    local y = pn.y + 32
    for _, f in ipairs({ { "Score:", b.score }, { "Level:", b.level }, { "Lines:", b.lines } }) do
      tp.text(pn.x + 8, y, f[1], 1, 0, 0, 0, "system")
      tp.text(pn.x + 14, y + 16, tostring(f[2]), 1, 0, 0, 255, "system")
      y = y + 38
    end
    if versus:battle() then
      -- Rows waiting to rise on this side, in red.
      tp.text(pn.x + 8, y, "Incoming:", 1, 0, 0, 0, "system")
      tp.text(pn.x + 14, y + 16, tostring(b.garbage), 1, b.garbage > 0 and 220 or 0, 0, b.garbage > 0 and 0 or 255, "system")
    end
    local n = L.next
    local nx, ny = pn.x + math.floor((pn.w - n.w) / 2), pn.y + pn.h - n.h - 10
    skin.sunken(nx, ny, n.w, n.h)
    if preview and state ~= "idle" and not b.over then drawNext(b.next, nx, ny, n.w, n.h, n.cw, n.ch) end
  end
  if state == "pause" and #popups == 0 then
    for _, g in ipairs(L.grids) do
      local wx, wy, ww, wh = layout.well_of(g)
      centred(wx, ww, wy + math.floor(wh / 2) - 5, "Paused", 255, 255, 255)
    end
  elseif state == "idle" and #popups == 0 then
    for _, g in ipairs(L.grids) do
      local wx, wy, ww, wh = layout.well_of(g)
      centred(wx, ww, wy + math.floor(wh / 2) - 5, "Press F2", 255, 255, 255)
    end
  end
end

local function drawPanel()
  local p = layout.panel
  skin.frame(p.x, p.y, p.w, p.h)
  for _, l in ipairs(layout.labels) do
    tp.text(l.x, l.y, l.text, 1, 0, 0, 0, "system")
    tp.text(l.vx, l.vy, tostring(board[l.field]), 1, 0, 0, 255, "system")
  end
  local n = layout.next
  skin.sunken(n.x, n.y, n.w, n.h)
  if preview and state ~= "idle" and not board.over then
    drawNext(board.next, n.x, n.y, n.w, n.h, n.cw, n.ch)
  end
end

function game.draw()
  local level = board.level
  if versus then level = math.max(versus.players[1].board.level, versus.players[2].board.level) end
  skin.background(level, W, H)
  if versus then
    drawVersus()
    for _, p in ipairs(popups) do p:draw() end
    return
  end
  drawPanel()
  drawWell(board, blink, layout.grid)
  if state == "pause" and #popups == 0 then
    local wx, wy, ww, wh = layout.well()
    local s = "Paused"
    tp.text(wx + math.floor((ww - tp.text_width(s, 1, "system")) / 2), wy + math.floor(wh / 2) - 5, s, 1, 255, 255, 255, "system")
  end
  for _, p in ipairs(popups) do p:draw() end
end

-- Typed text (UTF-8) for a popup that takes it (the Hall of Fame).
function game.textinput(s)
  local top = popups[#popups]
  if top and top.text then top:text(s) end
end

-- For tests and screenshots: the current state.
function game.inspect()
  return { state = state, board = board, blink = blink, popups = popups, highscores = highscores, versus = versus }
end
