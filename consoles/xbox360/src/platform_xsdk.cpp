// The Xbox 360 platform layer on xsdk (openpak/x360-sdk), as Meguarace
// builds it: a normal title, tetrispack.xex, launched from the dashboard,
// Aurora or a file manager on a console that runs unsigned code. No
// Microsoft XDK; it builds on GitHub's Linux runners (.github/workflows,
// job "xbox360").
//
// The folder the .xex is in (game:/):
//   data/      your TETRIS.EXE (and ABOUTTET.DLL), copied there by you
//   scripts/   the game (the repository's scripts/)
//   sfx/       <name>.wav
// (no music folder: the songs are synthesized live, Super NES style)
//
// The picture: the canvas scaled into one of xsdk's three 1280x720 front
// buffers, in the tiled layout the display reads (each pixel stored B, G, R,
// A), flipped at vblank. The pad: XAM's input state, as the game's "pad ..."
// names. The sound: the kernel's render driver asks for 256 frames at a
// time, six channels of floats; a feeder thread synthesizes the music and
// mixes in the effects (mixer360.cpp) into a ring it reads from.
#include "host.h"
#include "exit360.h"
#include "mixer360.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <sys/stat.h>
#include <sys/times.h>
#include <ctime>

#include "xsdk/display.h"
#include "xsdk/gpu.h"
#include "xsdk/kernel.h"
#include "xsdk/log.h"
#include "xsdk/present.h"
#include "xsdk/thread.h"

// XAM's loader: ends this title and starts the .xex at `path` (a kernel
// path such as "\Device\Mass0\Aurora\default.xex"). Not in xsdk's imports;
// the stub comes from imports.txt (consoles/xbox360/CMakeLists.txt).
extern "C" void XamLoaderLaunchTitle(const char* path, uint32_t flags);

// In libxsdk.a (its private gpu_private.h): the byte offset of texel (x, y)
// in Xenos's tiled layout.
extern "C" uint32_t xsdk_tiled_2d(uint32_t x, uint32_t y, uint32_t pitch_texels, uint32_t bytes_per_texel_log2);

namespace {

const uint64_t kTimeBase = 49875000ull;   // xsdk src/time.c: the CPU's 3192 MHz over 64

uint64_t timeBase() {
    uint32_t upper, lower, check;
    do {
        __asm__ volatile("mftbu %0" : "=r"(upper));
        __asm__ volatile("mftb %0" : "=r"(lower));
        __asm__ volatile("mftbu %0" : "=r"(check));
    } while (upper != check);
    return (uint64_t(upper) << 32) | lower;
}

bool readWhole(const std::string& path, std::vector<uint8_t>& out) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    out.clear();
    static unsigned char buf[65536];
    size_t n;
    while ((n = std::fread(buf, 1, sizeof buf, f)) > 0) out.insert(out.end(), buf, buf + n);
    std::fclose(f);
    return true;
}

// ---- the picture --------------------------------------------------------------

class Screen {
public:
    Screen() : up_(false), tvW_(1280), tvH_(720), words_(0), cw_(0), ch_(0) {}

    bool init() {
        uint32_t w = 0, h = 0;
        if (!NT_SUCCESS(xsdk_gpu_open())) xsdk_log_write("gpu open failed");
        // Three buffers, each frame shown for one vblank at least.
        if (!NT_SUCCESS(xsdk_present_open(XSDK_DISPLAY_720P, 3, 1, &w, &h)) || !w || !h) {
            xsdk_log_write("display open failed");
            return false;
        }
        tvW_ = w;
        tvH_ = h;
        words_ = xsdk_gpu_resolve_bytes(tvW_, tvH_) / 4;
        staging_.assign(words_, 0);
        tile_.resize(size_t(tvW_) * tvH_);
        for (uint32_t y = 0; y < tvH_; ++y)
            for (uint32_t x = 0; x < tvW_; ++x) tile_[y * tvW_ + x] = xsdk_tiled_2d(x, y, tvW_, 2) >> 2;
        xsdk_log_write("display %ux%u", unsigned(tvW_), unsigned(tvH_));
        up_ = true;
        return true;
    }

    // The canvas, scaled to the TV's height with its aspect kept (nearest
    // neighbour), black at the sides.
    void present(const x360::Canvas& c) {
        if (!up_ || !c.pixels()) return;
        if (c.width() != cw_ || c.height() != ch_) layout(c.width(), c.height());
        const uint32_t* src = c.pixels();
        for (size_t y = 0; y < rowSrc_.size(); ++y) {
            const uint32_t* line = src + size_t(rowSrc_[y]) * cw_;
            const uint32_t* idx = &tile_[(oy_ + y) * tvW_ + ox_];
            for (size_t x = 0; x < colSrc_.size(); ++x)
                staging_[idx[x]] = __builtin_bswap32(line[colSrc_[x]] | 0xFF000000u);
        }
        uint32_t address = 0;
        if (!NT_SUCCESS(xsdk_present_begin(&address, 200))) return;
        // Write-combined memory: one pass of 32-bit stores, in order.
        volatile uint32_t* dst = xsdk_present_pixels(address);
        for (uint32_t i = 0; i < words_; ++i) dst[i] = staging_[i];
        __asm__ volatile("sync" ::: "memory");
        xsdk_present_end();
    }

private:
    void layout(int w, int h) {
        cw_ = w;
        ch_ = h;
        uint32_t dw = tvW_, dh = uint32_t(uint64_t(tvW_) * h / w);
        if (dh > tvH_) {
            dh = tvH_;
            dw = uint32_t(uint64_t(tvH_) * w / h);
        }
        ox_ = (tvW_ - dw) / 2;
        oy_ = (tvH_ - dh) / 2;
        colSrc_.resize(dw);
        rowSrc_.resize(dh);
        for (uint32_t x = 0; x < dw; ++x) colSrc_[x] = int(uint64_t(x) * w / dw);
        for (uint32_t y = 0; y < dh; ++y) rowSrc_[y] = int(uint64_t(y) * h / dh);
        const uint32_t black = __builtin_bswap32(0xFF000000u);
        for (size_t i = 0; i < staging_.size(); ++i) staging_[i] = black;
    }

    bool up_;
    uint32_t tvW_, tvH_, words_, ox_, oy_;
    int cw_, ch_;
    std::vector<uint32_t> staging_, tile_;
    std::vector<int> colSrc_, rowSrc_;
};

// ---- the sound ------------------------------------------------------------------

const int kOutRate = 48000;
enum { kDriverFrames = 256, kDriverChannels = 6, kRingFrames = 16384, kFillTo = 4800 };   // 0.1 s ahead

int16_t ring[kRingFrames * 2];
uint32_t ringRead, ringWrite;   // in frames, counting up
float* driverFrame;
uint32_t driver;

// The kernel's render driver, at interrupt time: the ring, or silence.
extern "C" void tetrispack_audio_callback(const uint32_t* context) {
    (void)context;
    const uint32_t d = __atomic_load_n(&driver, __ATOMIC_ACQUIRE);
    uint32_t r = __atomic_load_n(&ringRead, __ATOMIC_RELAXED);
    const uint32_t w = __atomic_load_n(&ringWrite, __ATOMIC_ACQUIRE);
    if (!d) return;
    for (int i = 0; i < kDriverFrames; ++i) {
        float l = 0, rr = 0;
        if (r != w) {
            const int16_t* s = &ring[(r % kRingFrames) * 2];
            l = float(s[0]) / 32768.0f;
            rr = float(s[1]) / 32768.0f;
            ++r;
        }
        driverFrame[0 * kDriverFrames + i] = l;    // front left
        driverFrame[1 * kDriverFrames + i] = rr;   // front right
        for (int c = 2; c < kDriverChannels; ++c) driverFrame[c * kDriverFrames + i] = 0;
    }
    __atomic_store_n(&ringRead, r, __ATOMIC_RELEASE);
    XAudioSubmitRenderDriverFrame(d, driverFrame);
}

// The mixer's lock, for the feeder thread and the game's.
struct CriticalSection : x360::Audio::Lock {
    CriticalSection() { RtlInitializeCriticalSection(&cs); }
    void lock() { RtlEnterCriticalSection(&cs); }
    void unlock() { RtlLeaveCriticalSection(&cs); }
    RTL_CRITICAL_SECTION cs;
};

class Xbox : public x360::Platform {
public:
    Xbox() : audio_(*this, kOutRate, &lock_), feeder_(0), running_(false) {}

    bool initAudio() {
        driverFrame = (float*)MmAllocatePhysicalMemoryEx(0, kDriverFrames * kDriverChannels * sizeof(float),
                                                         PAGE_READWRITE, 0, 0xFFFFFFFFu, 0);
        if (!driverFrame) { xsdk_log_write("audio: no memory"); return false; }
        std::memset(driverFrame, 0, kDriverFrames * kDriverChannels * sizeof(float));
        XAUDIO_RENDER_DRIVER_CLIENT client;
        client.callback = tetrispack_audio_callback;
        client.context = 0;
        uint32_t registered = 0;
        if (XAudioRegisterRenderDriverClient(&client, &registered) != ERROR_SUCCESS) {
            xsdk_log_write("audio: XAudioRegisterRenderDriverClient failed");
            return false;
        }
        __atomic_store_n(&driver, registered, __ATOMIC_RELEASE);
        // The feeder runs on hardware thread 2 (the game on 0), so a slow
        // frame doesn't starve the sound.
        running_ = true;
        if (!NT_SUCCESS(xsdk_thread_create_on(&feeder_, 256 * 1024, feederMain, this, 2))) {
            xsdk_log_write("audio: no feeder thread; mixing between frames");
            feeder_ = 0;
        }
        return true;
    }

    // Before the title ends: the feeder stops and the sound driver is given
    // back, so nothing is left running into the dashboard.
    void shutdown() {
        running_ = false;
        if (feeder_) {
            const int64_t halfSecond = -5000000;   // relative, in 100 ns
            NtWaitForSingleObjectEx(feeder_, USER_MODE, 0, &halfSecond);
            NtClose(feeder_);
            feeder_ = 0;
        }
        const uint32_t d = __atomic_exchange_n(&driver, 0u, __ATOMIC_ACQ_REL);
        if (d) XAudioUnregisterRenderDriverClient(d);
    }

    // Once a frame: the mixing, if there's no feeder thread to do it.
    void tick() {
        if (!feeder_) fill();
    }

    // Platform
    bool readFile(const std::string& path, std::vector<uint8_t>& out) { return readWhole(path, out); }
    bool fileExists(const std::string& path) {
        struct stat st;
        return stat(path.c_str(), &st) == 0;
    }
    char separator() { return '/'; }
    std::string root() { return "game:/"; }
    const char* name() { return "Xbox 360"; }
    uint32_t ticks() { return uint32_t(timeBase() / (kTimeBase / 1000)); }
    void log(const std::string& s) { xsdk_log_write("%s", s.c_str()); }
    std::string exitName() { return exit_.name; }

    // tetrispack.ini's [xbox360] exit setting, read once at the start.
    void loadExit() {
        std::vector<uint8_t> f;
        if (!readWhole(root() + "tetrispack.ini", f)) {
            xsdk_log_write("exit: no tetrispack.ini, so the dashboard");
            return;
        }
        exit_ = x360::parseExitConfig(std::string(f.begin(), f.end()), ExLoadedImageName ? ExLoadedImageName : "");
        if (!exit_.error.empty()) xsdk_log_write("exit: %s; the dashboard instead", exit_.error.c_str());
        else if (exit_.path.empty()) xsdk_log_write("exit: the dashboard");
        else xsdk_log_write("exit: %s", exit_.path.c_str());
    }
    const x360::ExitTarget& exitTarget() const { return exit_; }
    bool hasAudio() { return __atomic_load_n(&driver, __ATOMIC_ACQUIRE) != 0; }
    void playSong(std::shared_ptr<const music::Song> song, double fade) {
        if (hasAudio()) audio_.playSong(std::move(song), fade);
    }
    void stopMusic(double fade) { audio_.stopMusic(fade); }
    void pauseMusic(bool on) { audio_.pauseMusic(on); }
    void setMusicVolume(float v) { audio_.setMusicVolume(v); }
    double musicPosition() { return audio_.musicPosition(); }
    void playSfx(const std::string& name, float gain) {
        if (hasAudio()) audio_.playSfx(root() + "sfx/" + name + ".wav", gain);
    }
    void setSfxVolume(float v) { audio_.setSfxVolume(v); }

private:
    // Tops the ring up to kFillTo frames ahead of the driver.
    void fill() {
        int16_t chunk[512 * 2];
        for (;;) {
            const uint32_t w = __atomic_load_n(&ringWrite, __ATOMIC_RELAXED);
            const uint32_t r = __atomic_load_n(&ringRead, __ATOMIC_ACQUIRE);
            const uint32_t queued = w - r;
            if (queued >= kFillTo) return;
            uint32_t n = kFillTo - queued;
            if (n > 512) n = 512;
            audio_.mix(chunk, int(n));
            for (uint32_t i = 0; i < n; ++i) {
                int16_t* d = &ring[((w + i) % kRingFrames) * 2];
                d[0] = chunk[2 * i];
                d[1] = chunk[2 * i + 1];
            }
            __atomic_store_n(&ringWrite, w + n, __ATOMIC_RELEASE);
        }
    }

    static uint32_t feederMain(void* self) {
        Xbox* x = static_cast<Xbox*>(self);
        while (x->running_) {
            x->fill();
            xsdk_thread_sleep(2);
        }
        return 0;
    }

    CriticalSection lock_;
    x360::Audio audio_;
    x360::ExitTarget exit_;
    HANDLE feeder_;
    volatile bool running_;
};

// ---- the pad ------------------------------------------------------------------

// The pad's buttons as the game's input names (SDL's controller names, as on
// the PC: scripts/ui/input.lua). Left / Right on the D-pad or the left stick
// repeat while held, like a keyboard (Down drops, so it doesn't).
struct Button { uint16_t mask; const char* name; bool repeats; };
const Button kButtons[] = {
    { INPUT_GAMEPAD_DPAD_UP, "pad dpup", false }, { INPUT_GAMEPAD_DPAD_DOWN, "pad dpdown", false },
    { INPUT_GAMEPAD_DPAD_LEFT, "pad dpleft", true }, { INPUT_GAMEPAD_DPAD_RIGHT, "pad dpright", true },
    { INPUT_GAMEPAD_START, "pad start", false }, { INPUT_GAMEPAD_BACK, "pad back", false },
    { INPUT_GAMEPAD_LEFT_SHOULDER, "pad leftshoulder", false },
    { INPUT_GAMEPAD_RIGHT_SHOULDER, "pad rightshoulder", false },
    { INPUT_GAMEPAD_A, "pad a", false }, { INPUT_GAMEPAD_B, "pad b", false },
    { INPUT_GAMEPAD_X, "pad x", false }, { INPUT_GAMEPAD_Y, "pad y", false },
};
const int kButtonCount = sizeof(kButtons) / sizeof(kButtons[0]);
const uint32_t kRepeatDelay = 250, kRepeatRate = 50;   // ms

// One controller port's buttons, the left stick as a D-pad.
uint16_t padButtons(uint32_t port) {
    INPUT_STATE s;
    std::memset(&s, 0, sizeof s);
    if (XamInputGetState(port, 0, &s) != ERROR_SUCCESS) return 0;
    uint16_t b = s.gamepad.buttons;
    const int16_t dead = 16000;
    if (s.gamepad.thumb_lx < -dead) b |= INPUT_GAMEPAD_DPAD_LEFT;
    if (s.gamepad.thumb_lx > dead) b |= INPUT_GAMEPAD_DPAD_RIGHT;
    if (s.gamepad.thumb_ly > dead) b |= INPUT_GAMEPAD_DPAD_UP;
    if (s.gamepad.thumb_ly < -dead) b |= INPUT_GAMEPAD_DPAD_DOWN;
    return b;
}

// The game's two controllers: player 1 is port 1 (and 3, 4: any spare
// pad plays as player 1), player 2 is port 2, named "pad2 ..." (the game
// treats both alike outside two-player matches).
struct Pad {
    const char* prefix;
    uint16_t held;
    uint32_t since[16], lastRepeat[16];
};

// Sends one controller's presses, repeats (flagged) and releases.
bool pollPad(x360::Game& game, Pad& pad, uint16_t b, uint32_t t) {
    for (int i = 0; i < kButtonCount; ++i) {
        const Button& k = kButtons[i];
        const bool down = (b & k.mask) != 0, was = (pad.held & k.mask) != 0;
        // kButtons' names are "pad ..."; the second controller's "pad2 ...".
        const std::string name = std::string(pad.prefix) + (k.name + 4);
        if (down && !was) {
            pad.since[i] = pad.lastRepeat[i] = t;
            if (!game.key(name)) return false;
        } else if (down && k.repeats && t - pad.since[i] >= kRepeatDelay && t - pad.lastRepeat[i] >= kRepeatRate) {
            pad.lastRepeat[i] = t;
            if (!game.key(name, true)) return false;
        } else if (!down && was) {
            if (!game.keyReleased(name)) return false;
        }
    }
    pad.held = b;
    return true;
}

// Ends the title: the sound stopped and the screen black, then either
//  - the .xex set in tetrispack.ini, if it's there: the display and GPU are
//    handed back as xsdk's _exit does (src/exit.c), then XAM's loader
//    starts it; or
//  - newlib's exit, whose _exit closes the display and GPU and calls
//    XamLoaderTerminateTitle: the console's default dashboard (the stock
//    one, or Aurora / FreeStyle when DashLaunch makes it the default).
void endTitle(Screen& screen, Xbox& platform, x360::Canvas& c, int status) {
    platform.shutdown();
    c.clear(0, 0, 0);
    screen.present(c);
    const x360::ExitTarget& t = platform.exitTarget();
    if (!t.path.empty()) {
        struct stat st;
        if (stat(t.path.c_str(), &st) == 0) {
            xsdk_log_write("exit: launching %s", t.path.c_str());
            xsdk_present_close();
            xsdk_display_close();
            const NTSTATUS gpu = xsdk_gpu_close();
            xsdk_log_write("exit: display and GPU handed back (0x%08X)", (unsigned)gpu);
            // The log stays open across the launch: a launch that works ends
            // the title here, and one that comes back says so.
            XamLoaderLaunchTitle(t.path.c_str(), 0);
            xsdk_log_write("exit: XamLoaderLaunchTitle came back; ending the title instead");
            xsdk_log_close();
            XamLoaderTerminateTitle();
            for (;;) (void)xsdk_thread_sleep(1000);
        }
        xsdk_log_write("exit: %s isn't there; the dashboard instead", t.path.c_str());
    }
    xsdk_log_write("exit: back to the dashboard");
    std::exit(status);
}

// Shows a Lua error instead of the game, so a broken scripts/ folder says why.
void showError(Screen& screen, x360::Canvas& c, const std::string& msg) {
    xsdk_log_write("stopped: %s", msg.c_str());
    c.resize(640, 440);
    c.clear(0, 0, 128);
    c.text(16, 16, "Tetrispack stopped:", 1, 255, 255, 255, x360::Canvas::System);
    int y = 40;
    for (size_t p = 0; p < msg.size() && y < 420; p += 70, y += 16)
        c.text(16, y, msg.substr(p, 70), 1, 255, 255, 0, x360::Canvas::System);
    for (;;) screen.present(c);
}

}  // namespace

// What newlib asks of the system and xsdk leaves out: clock() wants
// times(), here the time base counted as processor time.
extern "C" clock_t times(struct tms* t) {
    const clock_t c = clock_t(timeBase() / (kTimeBase / CLOCKS_PER_SEC));
    if (t) {
        t->tms_utime = c;
        t->tms_stime = 0;
        t->tms_cutime = 0;
        t->tms_cstime = 0;
    }
    return c;
}

int main(int, char**) {
    // xsdk's start-up has opened the log already (game:/tetrispack.log, or the debugger).
    xsdk_log_write("Tetrispack for the Xbox 360 (xsdk)");
    Screen screen;
    if (!screen.init()) return 1;
    Xbox platform;
    platform.loadExit();
    platform.initAudio();
    x360::Game game(platform);
    if (!game.boot("data/", "scripts/")) showError(screen, game.canvas(), game.error());

    Pad pads[2] = { { "pad ", 0, { 0 }, { 0 } }, { "pad2 ", 0, { 0 }, { 0 } } };
    uint64_t last = timeBase();
    while (!game.quitRequested()) {
        const uint32_t t = platform.ticks();
        const uint16_t one = padButtons(0) | padButtons(2) | padButtons(3), two = padButtons(1);
        if (!pollPad(game, pads[0], one, t) || !pollPad(game, pads[1], two, t))
            showError(screen, game.canvas(), game.error());
        const uint64_t now = timeBase();
        double dt = double(now - last) / double(kTimeBase);
        last = now;
        if (dt > 0.1) dt = 0.1;
        if (!game.frame(dt)) showError(screen, game.canvas(), game.error());
        platform.tick();
        screen.present(game.canvas());   // waits for a front buffer: 60 frames a second
    }
    // Menu > Exit to Dashboard. Not a return from main: the game and the
    // platform stay alive (their destructors would run under the feeder).
    endTitle(screen, platform, game.canvas(), 0);
    return 0;
}
