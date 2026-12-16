-- Raw inputs to actions, per context: keys (SDL key names, lower case),
-- controller buttons ("pad <button>" for the first controller, "pad2
-- <button>" for the second) and mouse buttons ("mouse right",
-- "mouse wheelup"). The game and its popups only ever see the actions, so the
-- same code runs with a keyboard, a controller (the Xbox 360 build: Start
-- opens the menu) or a mouse.
local input = {}

-- Anywhere, whatever is on screen.
input.global = {
  f12 = "menu", ["pad start"] = "menu", ["pad2 start"] = "menu", ["mouse right"] = "menu",
}

-- Popups (the settings menu and messages).
input.ui = {
  ["mouse wheelup"] = "up", ["mouse wheeldown"] = "down", ["mouse left"] = "accept",
  up = "up", ["keypad 8"] = "up", ["pad dpup"] = "up",
  down = "down", ["keypad 2"] = "down", ["pad dpdown"] = "down",
  left = "left", ["keypad 4"] = "left", ["pad dpleft"] = "left",
  right = "right", ["keypad 6"] = "right", ["pad dpright"] = "right",
  ["return"] = "accept", ["keypad enter"] = "accept", space = "accept", ["pad a"] = "accept",
  escape = "back", backspace = "back", ["pad b"] = "back",
}

-- Playing (the original's keys: numpad layout, Down drops, End / Page Down
-- slide to the wall).
input.game = {
  escape = "menu",
  f2 = "new", f3 = "pause", f5 = "preview", ["pad back"] = "pause",
  left = "left", ["keypad 4"] = "left", ["pad dpleft"] = "left",
  right = "right", ["keypad 6"] = "right", ["pad dpright"] = "right",
  up = "rotate", ["keypad 8"] = "rotate", ["keypad 5"] = "rotate", clear = "rotate",
  ["pad dpup"] = "rotate", ["pad a"] = "rotate",
  down = "drop", ["keypad 2"] = "drop", insert = "drop", ["keypad 0"] = "drop", space = "drop",
  ["pad dpdown"] = "drop", ["pad b"] = "drop",
  ["end"] = "slide_left", ["keypad 1"] = "slide_left", ["pad leftshoulder"] = "slide_left",
  pagedown = "slide_right", ["keypad 3"] = "slide_right", ["pad rightshoulder"] = "slide_right",
  ["return"] = "start",
}

-- Two players, split screen: these keys run the match (either controller's
-- Back pauses) ...
input.versus = {
  escape = "menu", f2 = "new", f3 = "pause", ["pad back"] = "pause", ["pad2 back"] = "pause",
  ["return"] = "start",
}
-- ... and each player has a side of the keyboard and a controller.
-- Player 1: W A S D (+ Q / E to slide), the first controller.
input.p1 = {
  a = "left", d = "right", w = "rotate", s = "drop", q = "slide_left", e = "slide_right",
  ["pad dpleft"] = "left", ["pad dpright"] = "right", ["pad dpup"] = "rotate", ["pad a"] = "rotate",
  ["pad dpdown"] = "drop", ["pad b"] = "drop",
  ["pad leftshoulder"] = "slide_left", ["pad rightshoulder"] = "slide_right",
}
-- Player 2: the arrows and the numeric keypad (End / Page Down slide), the
-- second controller.
input.p2 = {
  left = "left", ["keypad 4"] = "left", right = "right", ["keypad 6"] = "right",
  up = "rotate", ["keypad 8"] = "rotate", ["keypad 5"] = "rotate",
  down = "drop", ["keypad 2"] = "drop", ["keypad 0"] = "drop", insert = "drop",
  ["end"] = "slide_left", ["keypad 1"] = "slide_left", pagedown = "slide_right", ["keypad 3"] = "slide_right",
  ["pad2 dpleft"] = "left", ["pad2 dpright"] = "right", ["pad2 dpup"] = "rotate", ["pad2 a"] = "rotate",
  ["pad2 dpdown"] = "drop", ["pad2 b"] = "drop",
  ["pad2 leftshoulder"] = "slide_left", ["pad2 rightshoulder"] = "slide_right",
}

function input.action(context, key)
  -- Outside two-player games both controllers do the same.
  if context ~= "versus" and context ~= "p1" and context ~= "p2" and key:sub(1, 5) == "pad2 " then
    key = "pad " .. key:sub(6)
  end
  return input.global[key] or (input[context] or {})[key]
end

-- In a two-player game, the player (1 or 2) a key belongs to, and its action.
function input.player(key)
  if input.p1[key] then return 1, input.p1[key] end
  if input.p2[key] then return 2, input.p2[key] end
end

return input
