// Tetrispack: C++ host for a port of Tetris from the Microsoft Entertainment
// Pack (1990, Windows 3.x). Owns the window and input, and runs the game
// logic written in Lua (scripts/). The original's art and text are read at
// runtime from the player's own TETRIS.EXE; nothing from it is compiled in
// or shipped.
//
// Usage: tetrispack --data <folder with TETRIS.EXE, or the file>
//                   [--scale N] [--scripts <dir>]
//                   [--frames N [--screenshot out.bmp]]   (headless testing)

#include "engine.h"
#include "input.h"
#include "lua_api.h"

extern "C" {
#include "lauxlib.h"
#include "lua.h"
#include "lualib.h"
}

#include <SDL.h>
#include <algorithm>
#include <vector>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <string>

namespace fs = std::filesystem;

// Case-insensitive: TETRIS.EXE, Tetris.exe, ...
static fs::path findFile(const fs::path& dir, const std::string& upperName) {
    std::error_code ec;
    for (const auto& ent : fs::directory_iterator(dir, ec)) {
        std::string n = ent.path().filename().string();
        for (auto& c : n) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
        if (n == upperName && ent.is_regular_file(ec)) return ent.path();
    }
    return {};
}

bool Engine::loadData() {
    std::error_code ec;
    fs::path p = dataArg;
    if (fs::is_directory(p, ec)) {
        // Case-insensitive: TETRIS.EXE, Tetris.exe, ... (also one level down,
        // e.g. an Entertainment Pack install folder holding WEP/).
        fs::path found = findFile(p, "TETRIS.EXE");
        if (found.empty())
            for (const auto& ent : fs::directory_iterator(p, ec))
                if (ent.is_directory(ec) && !(found = findFile(ent.path(), "TETRIS.EXE")).empty()) break;
        p = found;
    }
    if (p.empty() || !fs::is_regular_file(p, ec)) {
        dataError = "TETRIS.EXE not found in " + dataArg;
        return false;
    }
    try {
        exe = tp::NeFile::load(p.string());
        exePath = p.string();
    } catch (const std::exception& ex) {
        dataError = p.string() + ": " + ex.what();
        return false;
    }
    // The About box lives in a DLL the Entertainment Pack ships beside the
    // game; without it the intro shows the credits as plain text.
    if (const fs::path dll = findFile(p.parent_path().empty() ? fs::path(".") : p.parent_path(), "ABOUTTET.DLL"); !dll.empty()) {
        try {
            about = tp::NeFile::load(dll.string());
        } catch (const std::exception& ex) {
            std::fprintf(stderr, "%s: %s (skipping the About box art)\n", dll.string().c_str(), ex.what());
        }
    }
    // The original's high score table, to start ours from (read only).
    if (const fs::path h = findFile(p.parent_path().empty() ? fs::path(".") : p.parent_path(), "TETRIS.HST"); !h.empty()) {
        try {
            hst = tp::readFile(h.string());
        } catch (const std::exception&) {
        }
    }
    return true;
}

static bool callLua(lua_State* L, const char* fn, int nargs) {
    lua_getglobal(L, "game");
    if (!lua_istable(L, -1)) { lua_pop(L, 1 + nargs); return true; }
    lua_getfield(L, -1, fn);
    lua_remove(L, -2);
    if (!lua_isfunction(L, -1)) { lua_pop(L, 1 + nargs); return true; }
    lua_insert(L, -1 - nargs);
    if (lua_pcall(L, nargs, 0, 0) != LUA_OK) {
        std::fprintf(stderr, "lua error in game.%s: %s\n", fn, lua_tostring(L, -1));
        lua_pop(L, 1);
        return false;
    }
    return true;
}

static void addPackagePath(lua_State* L, const std::string& dir) {
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "path");
    std::string path = lua_tostring(L, -1);
    lua_pop(L, 1);
    path = dir + "/?.lua;" + dir + "/?/init.lua;" + path;
    lua_pushstring(L, path.c_str());
    lua_setfield(L, -2, "path");
    lua_pop(L, 1);
}

int main(int argc, char** argv) {
    Engine eng;
    std::string scripts;
    double scale = 1.5;  // the 640x440 client at 960x660, as the original looks maximized on a modern screen
    long maxFrames = -1;
    std::string shot;

    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        auto next = [&]() -> std::string { return i + 1 < argc ? argv[++i] : ""; };
        if      (a == "--data")    eng.dataArg = next();
        else if (a == "--scripts") scripts = next();
        else if (a == "--scale")   scale = std::max(1.0, std::atof(next().c_str()));
        else if (a == "--frames")  maxFrames = std::atol(next().c_str());
        else if (a == "--screenshot") shot = next();
        else if (a == "--help" || a == "-h") {
            std::printf("tetrispack --data <folder with your TETRIS.EXE, or the file> [--scale N]\n");
            return 0;
        }
    }
    if (scripts.empty()) {
        char* base = SDL_GetBasePath();
        scripts = (base ? std::string(base) : std::string("./")) + "scripts";
        SDL_free(base);
    }
    if (eng.dataArg.empty()) eng.dataArg = "data";
    if (!eng.loadData()) std::fprintf(stderr, "%s (playing without the original's art)\n", eng.dataError.c_str());

#ifdef _WIN32
    // The window's icon: the executable's own (src/tetrispack.rc).
    SDL_SetHint(SDL_HINT_WINDOWS_INTRESOURCE_ICON, "1");
    SDL_SetHint(SDL_HINT_WINDOWS_INTRESOURCE_ICON_SMALL, "1");
#endif
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_EVENTS) != 0) {
        std::fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    // Game controllers are optional (and how the Xbox 360 build will play).
    if (SDL_InitSubSystem(SDL_INIT_GAMECONTROLLER) != 0)
        std::fprintf(stderr, "controllers unavailable: %s\n", SDL_GetError());
    if (!eng.audio.open()) std::fprintf(stderr, "playing without sound\n");
    if (!eng.video.open("Tetris for Windows", 640, 440, scale)) { SDL_Quit(); return 1; }

    // Options and high scores persist, except in headless (test) runs.
    eng.storage.open(maxFrames < 0);
    // Typed text (names for the high score table) arrives as SDL_TEXTINPUT.
    SDL_StartTextInput();

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    registerLuaApi(L, &eng);
    if (const char* extra = std::getenv("TETRISPACK_SCRIPTS")) addPackagePath(L, extra);
    addPackagePath(L, scripts);
    const std::string mainLua = scripts + "/main.lua";
    if (luaL_dofile(L, mainLua.c_str()) != LUA_OK) {
        std::fprintf(stderr, "lua: %s\n", lua_tostring(L, -1));
        lua_close(L);
        SDL_Quit();
        return 1;
    }

    const bool headless = maxFrames >= 0;
    bool ok = true;
    std::vector<SDL_JoystickID> pads;   // open controllers, in the order they came
    Uint64 last = SDL_GetPerformanceCounter();
    for (long frame = 0; ok && !eng.quit && (!headless || frame < maxFrames); ++frame) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            if (ev.type == SDL_QUIT) eng.quit = true;
            else if (ev.type == SDL_KEYDOWN) {
                lua_pushstring(L, input::keyName(ev.key.keysym.sym).c_str());
                lua_pushboolean(L, ev.key.repeat != 0);
                ok = callLua(L, "keypressed", 2) && ok;
            } else if (ev.type == SDL_KEYUP) {
                // game.keyreleased(key): two players hold keys at once, and
                // the game repeats them itself (scripts/main.lua).
                lua_pushstring(L, input::keyName(ev.key.keysym.sym).c_str());
                ok = callLua(L, "keyreleased", 1) && ok;
            } else if (ev.type == SDL_TEXTINPUT) {
                // game.textinput(s): what was typed, as UTF-8 (layouts and
                // Shift already applied).
                lua_pushstring(L, ev.text.text);
                ok = callLua(L, "textinput", 1) && ok;
            } else if (ev.type == SDL_MOUSEBUTTONDOWN || ev.type == SDL_MOUSEBUTTONUP || ev.type == SDL_MOUSEWHEEL) {
                // "mouse left" / "mouse middle" / "mouse right", "mouse wheelup" / "mouse wheeldown",
                // and "mouse left up" when the left button is let go. Clicks
                // also pass the canvas pixel under the pointer (nil in the
                // letterbox), so popups can tell which button was clicked.
                const char* name = nullptr;
                if (ev.type == SDL_MOUSEWHEEL) name = ev.wheel.y > 0 ? "mouse wheelup" : ev.wheel.y < 0 ? "mouse wheeldown" : nullptr;
                else if (ev.type == SDL_MOUSEBUTTONUP) name = ev.button.button == SDL_BUTTON_LEFT ? "mouse left up" : nullptr;
                else if (ev.button.button == SDL_BUTTON_LEFT) name = "mouse left";
                else if (ev.button.button == SDL_BUTTON_MIDDLE) name = "mouse middle";
                else if (ev.button.button == SDL_BUTTON_RIGHT) name = "mouse right";
                if (name) {
                    lua_pushstring(L, name);
                    lua_pushboolean(L, 0);
                    int cx = 0, cy = 0;
                    if (ev.type != SDL_MOUSEWHEEL && eng.video.windowToCanvas(ev.button.x, ev.button.y, cx, cy)) {
                        lua_pushinteger(L, cx);
                        lua_pushinteger(L, cy);
                    } else {
                        lua_pushnil(L);
                        lua_pushnil(L);
                    }
                    ok = callLua(L, "keypressed", 4) && ok;
                }
            } else if (ev.type == SDL_CONTROLLERDEVICEADDED) {
                if (SDL_GameController* c = SDL_GameControllerOpen(ev.cdevice.which))
                    pads.push_back(SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(c)));
            } else if (ev.type == SDL_CONTROLLERDEVICEREMOVED) {
                pads.erase(std::remove(pads.begin(), pads.end(), ev.cdevice.which), pads.end());
            } else if (ev.type == SDL_CONTROLLERBUTTONDOWN || ev.type == SDL_CONTROLLERBUTTONUP) {
                // "pad start", "pad a", "pad dpup", ... (SDL's button names);
                // the second controller connected is "pad2 ...", player 2's.
                const char* b = SDL_GameControllerGetStringForButton(
                    static_cast<SDL_GameControllerButton>(ev.cbutton.button));
                const bool second = pads.size() > 1 && pads[1] == ev.cbutton.which;
                lua_pushstring(L, (std::string(second ? "pad2 " : "pad ") + (b ? b : "?")).c_str());
                if (ev.type == SDL_CONTROLLERBUTTONDOWN) {
                    lua_pushboolean(L, 0);
                    ok = callLua(L, "keypressed", 2) && ok;
                } else {
                    ok = callLua(L, "keyreleased", 1) && ok;
                }
            }
        }
        // Headless runs step a fixed 1/60 s so tests are deterministic.
        const Uint64 now = SDL_GetPerformanceCounter();
        double dt = headless ? 1.0 / 60.0 : double(now - last) / double(SDL_GetPerformanceFrequency());
        last = now;
        dt = std::min(dt, 0.1);
        lua_pushnumber(L, dt);
        ok = callLua(L, "update", 1) && ok;
        ok = callLua(L, "draw", 0) && ok;
        eng.video.compose();
        if (!shot.empty() && headless && frame == maxFrames - 1 && !eng.video.screenshot(shot))
            std::fprintf(stderr, "screenshot failed: %s\n", SDL_GetError());
        eng.video.present();
    }

    lua_close(L);
    SDL_Quit();
    if (!ok) return 1;
    return eng.exitCode;
}
