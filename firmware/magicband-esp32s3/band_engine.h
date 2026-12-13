// band_engine.h: the MagicBand+ E9 light engine in C++, for the ESP32-S3 (and the host tests).
//
// Line-for-line port of ios/MagicMaker/Core/BandEngine.swift, the behavioural model of the band's
// own light engine rebuilt from its application firmware (firmware/61.gbl run under emulation).
// Spec: docs/BAND_ENGINE.md. The Swift model is checked frame-for-frame against the band firmware
// on 8,241 effects (ios/BandFrameCheck/vectors.txt.gz); this port is checked against the same
// vectors by test/host (make -C firmware/magicband-esp32s3/test/host test).
//
// Given the value bytes of an E9 record it builds what the band plays:
//   main  30 frames of `step` ms, looped `repeats` times,
//   fade  9 or 10 frames ramping the last image to black,
// or reports that the band ignores the body.
//
// Numeric rules (needed for bit exactness): float32 wherever the band uses its FPU, one rounding
// for fused multiply-adds (fma32, done exactly in software so the chip's float library can't
// differ), double where the band uses double maths, truncating and saturating float->int
// conversions, explicitly wrapping 8/32/64-bit integer arithmetic. The compiler must not fuse
// a*b+c on its own (the ESP32-S3 FPU has madd.s), hence fp-contract=off below.
//
// Every render builds a fresh machine: no shared mutable state apart from the read-only tables.
// Order of evaluation matters (the PRNG is consumed by operand reads), so every expression with
// more than one side-effecting read is split into statements in the Swift order.

#pragma once
#pragma GCC optimize("fp-contract=off")

#include <math.h>
#include <stdint.h>
#include <string.h>

namespace mb {

/// One LED colour exactly as the band's frames store it (linear 8-bit, green-corrected).
struct RGB8 {
    uint8_t r, g, b;
};

/// One frame: the band's five LEDs (LED0 centre core, LED1..4 the corners clockwise from
/// top-right) held for durationMs.
struct Frame {
    int durationMs;
    RGB8 leds[5];
};

/// Everything the band plays for one received effect, in order.
struct Timeline {
    int preDelayMs;     // dark wait before the effect starts ((body[0] & 0x3F) * 20 ms)
    int repeats;        // how many times the 30-frame main loop plays
    Frame main[30];
    int fadeCount;      // 9 or 10
    Frame fade[10];

    int mainMs() const {
        int t = 0;
        for (int i = 0; i < 30; i++) t += main[i].durationMs > 0 ? main[i].durationMs : 0;
        return t;
    }
    int fadeMs() const {
        int t = 0;
        for (int i = 0; i < fadeCount; i++) t += fade[i].durationMs > 0 ? fade[i].durationMs : 0;
        return t;
    }
    int totalMs() const { return preDelayMs + mainMs() * repeats + fadeMs(); }

    /// The five LEDs `ms` after the effect was received; *ended is set once the fade is over
    /// (the band goes dark). Same rule as BandTimeline.leds(atMs:) in the app.
    void ledsAt(int ms, RGB8 out[5], bool* ended) const {
        static const RGB8 dark = {0, 0, 0};
        *ended = false;
        for (int i = 0; i < 5; i++) out[i] = dark;
        if (ms < preDelayMs) return;
        int t = ms - preDelayMs;
        const int loop = mainMs();
        if (loop > 0 && t < loop * repeats) {
            int r = t % loop;
            for (int i = 0; i < 30; i++) {
                if (main[i].durationMs <= 0) continue;
                if (r < main[i].durationMs) {
                    memcpy(out, main[i].leds, sizeof(main[i].leds));
                    return;
                }
                r -= main[i].durationMs;
            }
            memcpy(out, main[29].leds, sizeof(main[29].leds));
            return;
        }
        t -= loop * repeats;
        for (int i = 0; i < fadeCount; i++) {
            if (fade[i].durationMs <= 0) continue;
            if (t < fade[i].durationMs) {
                memcpy(out, fade[i].leds, sizeof(fade[i].leds));
                return;
            }
            t -= fade[i].durationMs;
        }
        *ended = true;
    }
};

namespace detail {

// ---------------------------------------------------------------------------------------------
// Workspace layout (the band's own addresses, so that pointers stored in it keep working)

namespace L {
static const uint32_t ramLo = 0x20013C00u;
static const uint32_t ramHi = 0x20014040u;
static const uint32_t prog = 0x20013CA2u;       // received program: [len] + bytes (22-byte slot)
static const uint32_t loadTime = 0x20013CB8u;
static const uint32_t outFrame = 0x20013CBCu;   // corrected 5-LED frame (15 bytes)
static const uint32_t now = 0x20013CCCu;        // simulated clock (ms)
static const uint32_t curProg = 0x20013CD0u;
static const uint32_t twkLevel = 0x20013DFCu;   // 5 x float twinkle/shimmer level
static const uint32_t twkState = 0x20013E10u;   // 5 x byte twinkle state
static const uint32_t rotPos = 0x20013E15u;
static const uint32_t resDepth = 0x20013E16u;   // colour-source recursion depth
static const uint32_t waitCount = 0x20013E17u;  // continuation wait (steps) / 0xFE,0xFF = condition
static const uint32_t cont = 0x20013E18u;       // 20-byte copy of the waiting program
static const uint32_t contPC = 0x20013E2Cu;
static const uint32_t curHandler = 0x20013E30u; // identity of the handler being executed
static const uint32_t tRot = 0x20013E34u;
static const uint32_t tGen = 0x20013E38u;       // oscillator / sequence time base
static const uint32_t tStep = 0x20013E3Cu;      // time of the last motion step
static const uint32_t pre = 0x20013E40u;        // pre-arrangement frame copy (15 bytes)
static const uint32_t shuf = 0x20013E4Fu;       // 5-entry LED arrangement table
static const uint32_t arrange = 0x20013E54u;    // 0 none, 1 rotate, 2 shuffle
static const uint32_t flags = 0x20013E55u;      // b0 resume now, b1 param overflow, b2 colour overflow, b3 error frame
static const uint32_t args = 0x20013E56u;       // 8 macro argument bytes
static const uint32_t subStep = 0x20013E5Eu;
static const uint32_t p = 0x20013E5Fu;          // parameter file P[0..0x66]
static const uint32_t userMacros = 0x20013EC6u; // 15 x 20-byte user macro slots
static const uint32_t pDepth = 0x20013FF2u;     // parameter recursion depth
static const uint32_t stage = 0x20013FF3u;      // working 5-LED frame (15 bytes)
static const uint32_t gradA = 0x20014004u;      // gradient descriptors {count u8, data ptr u32, kind s8}
static const uint32_t gradB = 0x20014010u;
static const uint32_t gradC = 0x2001401Cu;
static const uint32_t tapTime = 0x20014028u;

// Read-only table area.
static const uint32_t romMacros = 0x000BE59Cu;
static const uint32_t romPalette = 0x000BE827u;
static const uint32_t romGrads = 0x000BE884u;      // 36 descriptors, 12 bytes each
static const uint32_t romDefaultGrad = 0x000BEA34u; // the 30-colour palette as a gradient
static const uint32_t romEnd = 0x000BEA40u;
static const int romMacroCount = 0x3A;
}  // namespace L

// ---------------------------------------------------------------------------------------------
// Constant tables (identical to BandEngine.swift's Tables)

static const char* const kPaletteHex =
    "64c8ff4489ff1050fd2800ff0000ffb74dffd799ff6009e3af00fff361f3c336c3c10bc1ff00e8ff00c8ff"
    "000aff8205ffa020ff8c05ffff00ff6400ff3200ff000000ffff32ffc800c87800ff006eff00e6e6ffffffff000000";

static const char* const kGreenCurveHex = "00010102030507090c1014181d232930373f47505a646f7a8693a0aebdccdced";

// Built-in macros: [id][len][bytes...], stored back to back (ids 0x80..0xB9).
static const char* const kMacrosHex =
    "80092c2d50025988c048a2 8107500259880c48a2 8209d4100a0b0b0b0b5064 8309785038d04cb8d039fa "
    "840578d1150d0f 850578d1150c0e 8606d10efffe4885 87064896d10effff 8809d04df0d13d060b48a0 "
    "8909d04df0d13d060b48a1 8a07553d3e41424647 8b07523d3e4bd037f0 8c085042d037f2d04107 "
    "8d095047d0460758f44883 8e06513d3ed037f0 8f085804488c5801488d 90080f525d48a5516566 "
    "910b4896d00e8b504758044898 92070d0efc58044898 9308a05b04885500489d 9408533234352ec02ef7 "
    "9508533234352ec02efd 9609d04df4d146060b48a0 9709d04df4d146060b48a1 98085042d037f2d04108 "
    "990925a0d13dc680d037f0 9a08a0d13d8680d037f0 9b09489cd04514d1150c0e 9c0e264884d04505d04ff259060f48a3 "
    "9d05d037e848a4 9e0c53510a2829d138e8fad04ce8 9f075b0210e32a489e a00877d4150c0c0c0c0c "
    "a10877d4150d0d0d0d0d a208a0520b2a52d037eb a309513d3e514142514647 a40553510a2829 "
    "a50bd4101010101010d1651704 a6054896514e0e a7054897514e0e a80848a5d1150c01500e "
    "a90848a5d1150d01500e aa0948a5d1150c0e510e0f ab09d00c04545324252627 ac0b504e4897d00e80224d00ff "
    "ad0a50105011501250135014 ae07516566581248ad af07516566581348ad b00b4897d00e80d04708d04e14 "
    "b1020ef5 b2020ef9 b3020ee4 b4020ef6 b5020eed b6020ef2 b7020ee8 b8020ef4 b9020efc";

// Built-in gradients (palette indices), selector 0x80|k, and where each list sits.
static const char* const kGradientsHex =
    "15141219170408 0a05060e 040214 151d0d1d041d191d141d 0f131011 1514121916040d 151c04 191c15 0c17 "
    "08070605 140d15 151612 15041d1d 1c161d1d 0d151d1d 14040d 151904 0d1604 0d1215 0d1412 0d0613 0e0314 "
    "121408 031606 080d04 161904 040106 140d 0e12 0d12 1404 150d 0416 0815 0d03 1708";
static const uint32_t kGradientAt[36] = {
    0xbe807, 0xbe7c6, 0xbe81d, 0xbe7ca, 0xbe7b4, 0xbe7f7, 0xbe817, 0xbe7d4, 0xbe7f5, 0xbe803, 0xbe7f0,
    0xbe812, 0xbe80e, 0xbe820, 0xbe7e2, 0xbe7eb, 0xbe81a, 0xbe7d7, 0xbe7e6, 0xbe7df, 0xbe7dc, 0xbe7b8,
    0xbe824, 0xbe7c3, 0xbe7fe, 0xbe7c0, 0xbe7bd, 0xbe7f3, 0xbe7bb, 0xbe7e9, 0xbe7ee, 0xbe815, 0xbe7b2,
    0xbe801, 0xbe7da, 0xbe7b0};

// Handler identity of each opcode family (see BandEngine.swift Tables.handlerTag).
static const uint32_t kHandlersA[21] = {0x5ea31, 0x5d6b9, 0x5daff, 0, 0, 0, 0x5db15, 0, 0, 0x5e311, 0x5db35,
                                        0x5e305, 0x5e379, 0x5e395, 0x5d0f1, 0x5d129, 0x5ce19, 0x5cf1d,
                                        0x5e2a1, 0x5e865, 0x5cf85};  // ops 00..14
static const uint32_t kHandlersB[11] = {0x5cef9, 0x5d1a5, 0x5ebb5, 0x5ebb5, 0x5e2a1, 0x5e31d, 0x5e7d1,
                                        0x5dac9, 0x5ce41, 0x5cf47, 0x5ea31};  // ops 20..34, pairs
static const uint32_t kHandlersC[9] = {0x5ceb5, 0x5e7a9, 0x5ea31, 0x5d625, 0, 0x5e385, 0x5cf37, 0x5ce59,
                                       0x5ce59};  // ops 50..DF, rows

static inline uint32_t handlerTag(int op) {
    if (op <= 0x14) return kHandlersA[op];
    if (op >= 0x20 && op <= 0x34) return kHandlersB[(op - 0x20) >> 1];
    if (op >= 0x50 && op <= 0xDF) return kHandlersC[(op - 0x50) >> 4];
    return 0;
}

/// Handler identity -> representative opcode of the family it implements (-1: not a handler).
static inline int family(uint32_t tag) {
    switch (tag) {
        case 0x5ea31: return 0x00;
        case 0x5d6b9: return 0x01;
        case 0x5daff: return 0x02;
        case 0x5db15: return 0x06;
        case 0x5e311: return 0x09;
        case 0x5db35: return 0x0A;
        case 0x5e305: return 0x0B;
        case 0x5e379: return 0x0C;
        case 0x5e395: return 0x0D;
        case 0x5d0f1: return 0x0E;
        case 0x5d129: return 0x0F;
        case 0x5ce19: return 0x10;
        case 0x5cf1d: return 0x11;
        case 0x5e2a1: return 0x12;
        case 0x5e865: return 0x13;
        case 0x5cf85: return 0x14;
        case 0x5cef9: return 0x20;
        case 0x5d1a5: return 0x22;
        case 0x5ebb5: return 0x24;
        case 0x5e31d: return 0x2A;
        case 0x5e7d1: return 0x2C;
        case 0x5dac9: return 0x2E;
        case 0x5ce41: return 0x30;
        case 0x5cf47: return 0x32;
        case 0x5ceb5: return 0x50;
        case 0x5e7a9: return 0x60;
        case 0x5d625: return 0x80;
        case 0x5e385: return 0xA0;
        case 0x5cf37: return 0xB0;
        case 0x5ce59: return 0xC0;
        default: return -1;
    }
}

/// Parameter defaults written by loadDefaults (index, value), in order.
static const uint8_t kDefaults[][2] = {
    {0x0e, 0x80}, {0x0f, 0x80}, {0x3d, 6},    {0x4f, 0xf0}, {0x4d, 0xf0}, {0x39, 0x7f}, {0x38, 0x7f},
    {0x37, 0x7f}, {0x3e, 10},   {0x40, 0x7f}, {0x44, 0x7f}, {0x47, 10},   {0x49, 0x7f}, {0x51, 10},
    {0x53, 10},   {0x41, 5},    {0x45, 0x20}, {0x06, 0x28}, {0x07, 0x2a}, {0x09, 0x28}, {0x0a, 0x10},
    {0x64, 0},    {0x4b, 0x40}, {0x3f, 0},    {0x42, 0x14}, {0x43, 0},    {0x46, 2},    {0x48, 0},
    {0x4a, 0x40}, {0x52, 0x14}, {0x54, 0x14}, {0x08, 0x24}, {0x0b, 0x10}, {0x0c, 4},    {0x35, 0x0f}};

static inline float bitsToFloat(uint32_t u) {
    float f;
    memcpy(&f, &u, 4);
    return f;
}
static inline uint32_t floatToBits(float f) {
    uint32_t u;
    memcpy(&u, &f, 4);
    return u;
}

static inline int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/// Parse hex digits (anything else skipped) into out; returns the byte count.
static inline int parseHex(const char* s, uint8_t* out, int cap) {
    int n = 0, hi = -1;
    for (; *s; s++) {
        int v = hexNibble(*s);
        if (v < 0) continue;
        if (hi < 0) {
            hi = v;
        } else {
            if (n < cap) out[n] = (uint8_t)(hi << 4 | v);
            n++;
            hi = -1;
        }
    }
    return n;
}

/// The read-only tables, built once.
struct Tables {
    uint8_t palette[90];
    uint8_t greenCurve[32];
    uint8_t rom[L::romEnd - L::romMacros];

    Tables() {
        memset(rom, 0, sizeof(rom));
        parseHex(kPaletteHex, palette, sizeof(palette));
        parseHex(kGreenCurveHex, greenCurve, sizeof(greenCurve));
        uint8_t buf[700];
        int n = parseHex(kMacrosHex, buf, sizeof(buf));
        put(L::romMacros, buf, n);
        // Gradients: one list per space-separated word.
        const char* s = kGradientsHex;
        int k = 0;
        while (*s && k < 36) {
            while (*s == ' ') s++;
            if (!*s) break;
            char word[64];
            int w = 0;
            while (*s && *s != ' ' && w < 63) word[w++] = *s++;
            word[w] = 0;
            uint8_t g[32];
            int gn = parseHex(word, g, sizeof(g));
            put(kGradientAt[k], g, gn);
            uint8_t desc[12];
            le32(desc, (uint32_t)gn);
            le32(desc + 4, kGradientAt[k]);
            le32(desc + 8, 0x80u + (uint32_t)k);
            descs[k][0] = 0;  // filled after the palette, as the Swift builder does
            memcpy(descs[k], desc, 12);
            k++;
        }
        put(L::romPalette, palette, 90);
        for (int i = 0; i < k; i++) put(L::romGrads + 12u * (uint32_t)i, descs[i], 12);
        uint8_t def[12];
        le32(def, 30);
        le32(def + 4, L::romPalette);
        le32(def + 8, 0);
        put(L::romDefaultGrad, def, 12);
    }

  private:
    uint8_t descs[36][12];
    void put(uint32_t a, const uint8_t* bytes, int n) {
        for (int i = 0; i < n; i++) {
            uint32_t o = a - L::romMacros + (uint32_t)i;
            if (o < sizeof(rom)) rom[o] = bytes[i];
        }
    }
    static void le32(uint8_t* d, uint32_t v) {
        for (int i = 0; i < 4; i++) d[i] = (uint8_t)(v >> (8 * i));
    }
};

static inline const Tables& tables() {
    static const Tables t;
    return t;
}

// ---------------------------------------------------------------------------------------------
// Numeric helpers

/// float/double -> uint32, toward zero, saturating (NaN and negatives -> 0).
static inline uint32_t f2u(double x) {
    if (isnan(x) || x <= 0) return 0;
    if (x >= 4294967296.0) return 0xFFFFFFFFu;
    return (uint32_t)x;
}
static inline uint32_t f2uf(float x) { return f2u((double)x); }

/// float/double -> int32, toward zero, saturating (NaN -> 0).
static inline int32_t f2s(double x) {
    if (isnan(x)) return 0;
    if (x >= 2147483648.0) return INT32_MAX;
    if (x <= -2147483648.0) return INT32_MIN;
    return (int32_t)x;
}
static inline int32_t f2sf(float x) { return f2s((double)x); }

/// double -> uint32 (the library conversion).
static inline uint32_t d2u(double x) {
    if (isnan(x) || x < 0) return 0;
    if (x >= 4294967296.0) return 0xFFFFFFFFu;
    return (uint32_t)x;
}

/// a + b*c rounded once to float32, computed exactly in double precision: b*c is exact in a double
/// (24+24 bits), the sum is rounded to odd (Boldo-Melquiond), and the final double->float rounding
/// then equals the single correctly rounded result. Independent of any libm fmaf.
static inline float fmaExact(float a, float b, float c) {
    double prod = (double)b * (double)c;
    double s = prod + (double)a;
    if (!isfinite(s) || !isfinite(prod) || !isfinite((double)a)) return (float)s;
    double bb = s - prod;
    double err = (prod - (s - bb)) + ((double)a - bb);
    if (err != 0.0) {
        uint64_t u;
        memcpy(&u, &s, 8);
        if ((u & 1u) == 0) s = nextafter(s, err > 0 ? INFINITY : -INFINITY);
    }
    return (float)s;
}

/// a + b*c with a single float32 rounding. An exact zero comes out as +0.
static inline float fma32(float a, float b, float c) {
    if (a == 0 && ((b == 0 && isfinite(c)) || (c == 0 && isfinite(b)))) return 0.0f;
    return fmaExact(a, b, c);
}

static inline int sx16(int64_t v) { return (int)(int16_t)(uint16_t)(uint64_t)v; }
static inline int sx8(int64_t v) { return (int)(int8_t)(uint8_t)(uint64_t)v; }

/// Clamp to [0, 1]; NaN passes through.
static inline float clamp01(float t) { return t > 1.0f ? 1.0f : (t < 0.0f ? 0.0f : t); }

struct RGB {
    int r, g, b;
    RGB scaled(int s) const { return RGB{(r * s) >> 8, (g * s) >> 8, (b * s) >> 8}; }
};
static const RGB kBlack = {0, 0, 0};
static const RGB kRed = {0xFF, 0, 0};

// ---------------------------------------------------------------------------------------------
// The machine

class Machine {
  public:
    Machine() {
        memset(ram_, 0, sizeof(ram_));
        engineInit();
    }

    // Memory ---------------------------------------------------------------------------------

    static inline uint32_t addr(uint32_t base, int64_t off) { return base + (uint32_t)(uint64_t)off; }

    inline int rd(uint32_t a) const {
        if (a >= L::ramLo && a < L::ramHi) return ram_[a - L::ramLo];
        if (a >= L::romMacros && a < L::romEnd) return tables().rom[a - L::romMacros];
        return 0;
    }
    inline void wr(uint32_t a, int64_t v) {
        if (a >= L::ramLo && a < L::ramHi) ram_[a - L::ramLo] = (uint8_t)(uint64_t)v;
    }
    uint32_t rd32(uint32_t a) const {
        return (uint32_t)rd(a) | (uint32_t)rd(a + 1) << 8 | (uint32_t)rd(a + 2) << 16 | (uint32_t)rd(a + 3) << 24;
    }
    void wr32(uint32_t a, uint32_t v) {
        for (uint32_t i = 0; i < 4; i++) wr(a + i, (v >> (8 * i)) & 0xFF);
    }

    /// Write the program into its slot and run it once; false when the band ignores it.
    bool load(const uint8_t* prog, int n) {
        wr32(L::loadTime, 0);
        wr(L::prog, (rd(L::prog) & 0xE0) | (n & 0x1F));
        for (int i = 0; i < n; i++) wr(L::prog + 1 + (uint32_t)i, prog[i]);  // may overrun the slot
        wr32(L::curProg, L::prog);
        wr32(L::now, rd32(L::loadTime));
        if ((rd(L::prog) & 0x1F) == 0) return false;
        resetEngine();
        int r = run(L::prog, 0);
        wr32(L::curProg, 0);
        return (((uint32_t)r >> 7) & 1) == 0;
    }

    /// One output frame at the current clock.
    void tick() {
        setFlags(flags() & ~8);
        const int per = p(1);
        int steps = per != 0 ? (int)(((now() - rd32(L::tStep)) / (uint32_t)per) & 0xFF) : 1;
        int lim = steps < 10 ? steps : 10;
        for (int s = 0; s < lim; s++) {
            wr32(L::tStep, now());
            motionStep();
        }
        const int mask = param(0x31);
        const int bright = operand(p(0x37));
        int pos = 0;
        for (int i = 0; i < 5; i++) {
            RGB c = resolve(p(0x10 + i), pos);
            stageSet(i, c);
            if ((mask >> (i + 1)) & 1) pos = (pos + 1) & 0xFF;
        }
        if (flags() & 8) {
            stageSet(0, kRed);
            commit();
            return;
        }
        arrange(rd(L::arrange));
        int m = param(0x31) >> 1;
        for (int i = 0; i < 5; i++) {
            stageSet(i, stageGet(i).scaled((m & 1) ? bright : 0));
            m >>= 1;
        }
        commit();
    }

    /// The output frame as five LEDs, each byte scaled by ramp (1.0 = as is).
    void outputLeds(double ramp, RGB8 out[5]) const {
        uint8_t v[15];
        for (int i = 0; i < 15; i++) {
            int x = rd(L::outFrame + (uint32_t)i);
            v[i] = ramp == 1.0 ? (uint8_t)x : (uint8_t)(d2u((double)x * ramp) & 0xFF);
        }
        for (int i = 0; i < 5; i++) out[i] = RGB8{v[3 * i], v[3 * i + 1], v[3 * i + 2]};
    }

  private:
    uint8_t ram_[L::ramHi - L::ramLo];
    float osc_[3] = {0, 0, 0};  // last oscillator outputs (random-walk memory)
    uint64_t rng_ = 1;          // newlib rand() state

    // Guards that keep pathological programs (self-recursive user macros, tail-call cycles) from
    // exhausting the stack or looping forever.
    int runDepth_ = 0;
    int opsLeft_ = 0;
    static const int kMaxRunDepth = 64;
    static const int kOpBudget = 200000;

    inline int p(int64_t i) const { return rd(addr(L::p, i)); }
    inline void setp(int64_t i, int64_t v) { wr(addr(L::p, i), v); }
    inline uint32_t now() const { return rd32(L::now); }
    inline int flags() const { return rd(L::flags); }
    inline void setFlags(int v) { wr(L::flags, v); }
    float rdf(uint32_t a) const { return bitsToFloat(rd32(a)); }
    void wrf(uint32_t a, float v) { wr32(a, floatToBits(v)); }

    // PRNG (newlib rand: 64-bit LCG, 31-bit output) -----------------------------------------

    uint32_t rand_() {
        rng_ = rng_ * 0x5851F42D4C957F2DULL + 1ULL;
        return (uint32_t)(rng_ >> 32) & 0x7FFFFFFFu;
    }
    void srand_(int64_t s) { rng_ = (uint64_t)(uint32_t)(uint64_t)s; }
    /// rand() % m (m == 0 -> rand()). The result is < 2^31.
    int rmod(int64_t mIn) {
        uint32_t m = (uint32_t)(uint64_t)mIn;
        uint32_t r = rand_();
        return (int)(m == 0 ? r : r % m);
    }

    // Boot / reset -----------------------------------------------------------------------------

    void engineInit() {
        for (uint32_t i = 0; i < 300; i++) wr(L::userMacros + i, 0xFF);
        for (int i = 0; i < 0x67; i++) setp(i, 0);
        setp(1, 100);
        srand_(rand_());
        wr(L::subStep, 0);
        setFlags(flags() & ~0x0E);
        wr(L::pDepth, 0);
        wr(L::resDepth, 0);
        setp(3, rmod(256));
        for (int i = 0x1A; i < 0x31; i++) setp(i, 0);
        // gradient descriptors: C = 3 RGB triples (user), A/B = 5 palette indices each
        wr(L::gradC, 3);
        wr32(L::gradC + 4, L::p + 0x1F);
        wr(L::gradC + 8, 0x7F);
        wr(L::gradA, 5);
        wr32(L::gradA + 4, L::p + 0x1A);
        wr(L::gradA + 8, 0xFF);
        wr(L::gradB, 5);
        wr32(L::gradB + 4, L::p + 0x1F);
        wr(L::gradB + 8, 0xFE);
        for (int i = 0; i < 5; i++) {
            setp(0x1A + i, 0x1D);
            setp(0x1F + i, 0x1D);
        }
        resetEngine();
    }

    /// Set the step counter and align the step/oscillator clocks so that `steps` steps have elapsed.
    void restartClock(int steps) {
        setp(0, steps);
        uint32_t n = now();
        int64_t back = (int64_t)p(1) * steps;
        uint32_t t = (uint32_t)back < n ? n - (uint32_t)back : n;
        wr32(L::tStep, t);
        wr32(L::tGen, t);
        wr32(L::tRot, n);
        wr(L::rotPos, 0);
    }

    void resetEngine() {
        osc_[0] = osc_[1] = osc_[2] = 0.5f;
        for (int i = 0; i < 5; i++) {
            wrf(L::twkLevel + 4u * (uint32_t)i, 0.0f);
            wr(L::twkState + (uint32_t)i, 0);
        }
        wr(L::waitCount, 0);
        setFlags(flags() & ~5);
        wr(L::resDepth, 0);
        wr(L::pDepth, 0);
        restartClock(0);
        for (uint32_t i = 0; i < 8; i++) wr(L::args + i, 0x0C);
        setp(0x36, 0x20);
        setp(0x4E, 0);
        setp(0x50, 0);
        setp(0x66, 3);
        setp(0x65, 0);
        setp(0x32, 0);
        setp(0x4C, 0);
        loadDefaults();
    }

    void resetColours() {
        wr(L::arrange, 0);
        for (int i = 0; i < 5; i++) wr(L::shuf + (uint32_t)i, i);
        setp(0x31, 0xFC);  // mask -> constant 0xFF (all LEDs)
        for (int i = 0; i < 5; i++) {
            setp(0x10 + i, 5);
            setp(0x15 + i, i);
        }
        for (int i = 0; i < 15; i++) setp(0x55 + i, 0);
    }

    void loadDefaults() {
        resetColours();
        for (unsigned k = 0; k < sizeof(kDefaults) / sizeof(kDefaults[0]); k++) setp(kDefaults[k][0], kDefaults[k][1]);
    }

    // Colour slots -----------------------------------------------------------------------------

    /// Store a colour (already halved) in slot idx and point LED idx at it.
    void setSlot(int idx, int r, int g, int b) {
        if (idx > 4) return;
        setp(0x10 + idx, idx + 5);
        setp((3 * idx + 0x55) & 0xFF, r);
        setp((3 * idx + 0x56) & 0xFF, g);
        setp((3 * idx + 0x57) & 0xFF, b);
    }
    void setSlotFull(int idx, int r, int g, int b) { setSlot(idx, r >> 1, g >> 1, b >> 1); }
    void setSlotPalette(int idx, int colour) {
        int c = colour;
        if (c == 0x1E) return;  // per-device colour: unavailable -> unchanged
        if (c == 0x1F) c = rmod(0x1C) & 0xFF;
        if (c > 0x1D) return;
        const uint8_t* pal = tables().palette;
        setSlotFull(idx, pal[3 * c], pal[3 * c + 1], pal[3 * c + 2]);
    }

    // Parameters -------------------------------------------------------------------------------

    /// Operand byte: bit 7 -> parameter (x & 0x7F), else the literal x*2.
    int operand(int x) {
        if (x & 0x80) return param(x & 0x7F);
        return (x << 1) & 0xFE;
    }

    /// Operand of P[i], evaluated again when non-zero, 1 when zero.
    int operandNZ(int i) {
        if (operand(p(i)) == 0) return 1;
        return operand(p(i));
    }

    void setParam(int i, int value) {
        int v = value & 0xFF;
        if (i <= 0x30)
            setp(i, v);
        else if (i <= 0x66)
            setp(i, v == 1 ? 0xFB : (v == 0xFF ? 0xFC : v >> 1));
    }

    int param(int i) {
        int fl = flags();
        if (fl & 2) return 0;
        int d = rd(L::pDepth);
        if (d > 8) setFlags(fl | 0x0A);
        wr(L::pDepth, d + 1);
        int v = 0;
        if (i >= 0x68 && i <= 0x6F) {
            v = sequenceValue(i);
        } else if (i >= 0x70 && i <= 0x75) {
            v = oscillatorValue(i);
        } else if (i == 0x76) {
            v = rmod(256) & 0xFF;
            setp(4, v);
        } else if (i == 0x77 || i == 0x7D) {
            v = distanceValue(i);
        } else if (i == 0x78) {
            v = arithmeticValue();
        } else if (i == 0x79) {
            v = operand(p(0x4C)) == 0 ? 0xFF : 0;
        } else if (i == 0x7A) {
            v = ~operand(p(0x4C));
        } else if (i == 0x7B) {
            v = 1;
        } else if (i == 0x7C) {
            v = 0xFF;
        } else if (i <= 0x30) {
            v = p(i);
        } else if (i <= 0x66) {
            v = operand(p(i));
        } else {
            v = 0;
        }
        d = (rd(L::pDepth) - 1) & 0xFF;
        wr(L::pDepth, d);
        fl = flags();
        if ((fl & 2) && d == 0) setFlags(fl & ~2);
        return v & 0xFF;
    }

    bool seqBit(uint32_t base, int64_t idx) const { return (rd(addr(base, idx >> 3)) & (0x80 >> (idx & 7))) != 0; }

    /// 0x68..0x6F: time-indexed bit (0x68-6B) / byte (0x6C-6F) sequences; odd ids interpolate.
    int sequenceValue(int i) {
        const int k = (i - 0x68) >> 1;
        const uint32_t n0 = now();
        const int p1 = p(1);
        const int mul = operand(p(0x51 + k));
        const int per = p1 * mul;
        if (per == 0) return 0;
        const int ctl = p(0x0A + k), n = ctl & 0x7F;
        if (n == 0) return 0;
        const uint32_t dt = n0 - rd32(L::tGen);
        const uint32_t per32 = (uint32_t)per;
        const uint32_t ph = ((ctl & 0x80) && dt > per32 - 1) ? per32 - 1 : dt % per32;
        const float f = ((float)ph / (float)per) * (float)n;
        const int pos = f2sf(f);
        const uint32_t base = addr(L::p, p(6 + k));
        const int cur = i <= 0x6B ? (seqBit(base, pos & 0xFFFF) ? 0xFF : 0) : rd(addr(base, pos));
        if ((i & 1) == 0) return cur;
        if ((ctl & 0x80) && pos == n - 1) return cur;
        const float frac = f - (float)pos;
        const int64_t nx = ((int64_t)pos + 1) % n;
        const int nv = i <= 0x6B ? (seqBit(base, nx & 0xFF) ? 0xFF : 0) : rd(addr(base, nx & 0xFF));
        return (int)(f2uf(fma32((float)cur, (float)(nv - cur), frac)) & 0xFF);
    }

    /// The band's sine: a rational approximation over a 4096-step circle.
    float sine(int64_t arg) const {
        static const float A = bitsToFloat(0x37eec494u);
        static const float B = bitsToFloat(0x4358d502u);
        static const float C = bitsToFloat(0x318a8958u);
        static const float D = bitsToFloat(0xbb49af4bu);
        int x = sx16(arg);
        bool neg = false;
        if (x > 0x800) {
            x = sx16(x - 0x800);
            neg = true;
        }
        if (x > 0x400) x = sx16(0x800 - x);
        const float s = (float)x;
        const float den = fma32(B, s, s * A);
        const float r = fma32((s - C) / den, s, D);
        return neg ? -r : r;
    }

    /// 0x70..0x75: three oscillators (0x70/71, 0x72/73, 0x74/75); 0x71/0x73 give the raw phase.
    int oscillatorValue(int i) {
        int g, b;
        if ((i & 0xFE) == 0x72) {
            g = 1;
            b = 4;
        } else if ((i & 0xFE) == 0x74) {
            g = 2;
            b = 9;
        } else {
            g = 0;
            b = 0;
        }
        const int mode = p(0x3D + b);
        const int m = operand(p(0x3E + b));
        const int mul = (mode & 0x20) ? 1 : p(1);
        const int per = (m * mul) & 0xFFFF;
        const uint32_t dt = now() - rd32(L::tGen);
        float ph = (float)dt / (float)per;
        if (b != 0) {
            const int off = operand(p(0x41 + b));
            ph = (float)((double)off / 255.0 + (double)ph);
        }
        const int32_t cycles = f2sf(ph);
        if (mode & 0x80) {
            if (!(ph < 1.0f)) ph = 1.0f;  // one-shot: clamp
        } else {
            ph = ph - (float)f2sf(ph);  // repeating: fractional part
        }
        if (mode & 0x10) {  // duty cycle
            const int dop = operand(p(0x4B));
            const float duty = (float)((double)(dop + 1) / 257.0);
            if (ph > duty) {
                ph = (float)(((double)(ph - duty) / (1.0 - (double)duty)) * 0.5 + 0.5);
            } else {
                ph = ph / (duty + duty);
            }
        }
        if (mode & 0x40) ph = 1.0f - ph;  // invert
        if ((i & 0xFD) == 0x71) return (int)(d2u((double)ph * 255.0) & 0xFF);
        switch ((mode & 0xF) - 2) {
            case 0:
            case 3: {  // sine / cosine
                if ((mode & 0xF) - 2 == 3) {
                    ph = ph + 0.25f;
                    if (ph > 1.0f) ph = ph - 1.0f;
                }
                const float s = sine(f2s((double)ph * 4096.0));
                ph = (float)((double)s * 0.5 + 0.5);
                break;
            }
            case 2:  // half-scale sine
                ph = sine(f2s((double)ph * 2048.0));
                break;
            case 4:  // saw
                break;
            case 5:  // square
                ph = ph < 0.5f ? 1.0f : 0.0f;
                break;
            case 6: {  // random-slot pulse
                const int mm = operandNZ(0x3E + b);
                const int p3 = param(3);
                const int v = (int)(f2uf((float)mm * ph) & 0xFF);
                ph = v == (p3 >> 4) % mm ? 1.0f : 0.0f;
                break;
            }
            case 7: {  // triangle
                const double d = ph < 0.5f ? (double)ph : 1.0 - (double)ph;
                ph = (float)(d + d);
                break;
            }
            case 8: {  // smooth noise (reseeds the PRNG)
                const int lo = cycles & 0xFF;
                srand_((int64_t)p(3) + lo);
                const int a = sx16(rmod(1000));
                srand_((int64_t)p(3) + ((lo + 1) & 0xFF));
                const int c = sx16(rmod(1000));
                ph = fma32((float)a, (float)(c - a), ph) / 1000.0f;
                break;
            }
            case 9: {  // random walk
                const float stepw = (float)((double)(0xFF - p(0x3E + b)) / 255.0 * 0.05);
                const float dirn = rmod(100) <= 0x45 ? -1.0f : 1.0f;
                ph = fma32(osc_[g], dirn, stepw);
                if (ph > 1.0f)
                    ph = 1.0f;
                else if (ph < 0.0f)
                    ph = 0.0f;
                break;
            }
            default:
                ph = 0.0f;
        }
        const int lo = operand(p(0x3F + b));
        const int hi = operand(p(0x40 + b));
        const int out = (int)(f2uf(fma32((float)lo, (float)(hi - lo), ph)) & 0xFF);
        osc_[g] = ph;
        return out;
    }

    /// 0x77 / 0x7D: distance falloff of P32 against P34 over width P35 (linear / sine shaped).
    int distanceValue(int i) {
        int w = sx16(operand(p(0x35)));
        const int a = operand(p(0x32));
        const int c = operand(p(0x34));
        if (w == 0) w = 1;
        const int d = a > c ? a - c : c - a;
        const int r = d <= w ? w - d : 0;
        const float q = (float)r / (float)w;
        if (i == 0x77) return (int)(f2uf(q * 255.0f) & 0xFF);
        return (int)(f2uf(sine(f2s((double)q * 1024.0)) * 255.0f) & 0xFF);
    }

    /// 0x78: arithmetic on P3B, P3C selected by P3A.
    int arithmeticValue() {
        const int a = operand(p(0x3B));
        const int c = operand(p(0x3C));
        const int c1 = c > 1 ? c : 1;
        int r;
        switch (p(0x3A) & 0xF) {
            case 0: r = sx16(a * c); break;
            case 2: r = sx16(a / c1); break;
            case 4: r = sx16(a + c); break;
            case 6: r = sx16(a - c); if (r < 0) r = 0; break;
            case 8: r = sx16(a % c1); break;
            case 10: r = sx16((a * c) >> 8); break;
            case 12: r = a > c ? a : c; break;
            case 14: r = a < c ? a : c; break;
            default: r = 0;
        }
        if (r >= 0xFF) r = 0xFF;
        return r & 0xFF;
    }

    // Colour sources (per LED) -----------------------------------------------------------------

    /// a -> b by t (clamped to [0, 1], NaN kept), one fused multiply-add per channel.
    static RGB lerp(const RGB& a, const RGB& b, float tIn) {
        const float t = clamp01(tIn);
        RGB o;
        o.r = (int)(f2uf(fma32((float)a.r, (float)(b.r - a.r), t)) & 0xFF);
        o.g = (int)(f2uf(fma32((float)a.g, (float)(b.g - a.g), t)) & 0xFF);
        o.b = (int)(f2uf(fma32((float)a.b, (float)(b.b - a.b), t)) & 0xFF);
        return o;
    }

    RGB rgbAt(uint32_t a) const { return RGB{rd(a), rd(a + 1), rd(a + 2)}; }

    /// Address of gradient entry i (index wrapped by the count, as the step lookup does).
    uint32_t gradEntry(uint32_t desc, int64_t index) const {
        const int n = rd(desc);
        const uint32_t data = rd32(desc + 4);
        const int kind = sx8(rd(desc + 8));
        int64_t i = index;
        if (n != 0) i %= n;
        i &= 0xFF;
        if (kind < 0) return addr(L::romPalette, 3 * rd(addr(data, i)));
        return addr(data, 3 * i);
    }

    /// Address of gradient entry i, no wrapping (smooth lookup).
    uint32_t gradEntryRaw(uint32_t desc, int64_t i) const {
        const uint32_t data = rd32(desc + 4);
        const int kind = sx8(rd(desc + 8));
        if (kind < 0) return addr(L::romPalette, 3 * rd(addr(data, i)));
        return addr(data, 3 * i);
    }

    RGB gradient(uint32_t desc, int x, bool smooth) const {
        const int n = rd(desc);
        if (!smooth) return rgbAt(gradEntry(desc, (n * x) >> 8));
        const float s = ((float)n * (float)x) * 0.00390625f;
        int64_t i = f2sf(s);
        const float frac = s - (float)i;
        if (n != 0) i = i % n;
        const int64_t j = n != 0 ? (i + 1) % n : 0;
        const uint32_t a = gradEntryRaw(desc, i), b = gradEntryRaw(desc, j);
        RGB o;
        int* outs[3] = {&o.r, &o.g, &o.b};
        for (uint32_t k = 0; k < 3; k++) {
            const int xa = rd(a + k), ya = rd(b + k);
            *outs[k] = (int)(f2uf(fma32((float)xa, (float)(ya - xa), frac)) & 0xFF);
        }
        return o;
    }

    static uint32_t gradDescriptor(int sel) {
        if (sel == 0x7F) return L::gradC;
        if (sel == 0xFF) return L::gradA;
        if (sel == 0xFE) return L::gradB;
        if (sel & 0x80) {
            const int k = sel & 0x7F;
            return L::romGrads + (uint32_t)(12 * (k < 0x24 ? k : 0));
        }
        return L::romDefaultGrad;
    }

    /// Colour of source s for the LED at mask position pos, with the recursion guard.
    RGB resolve(int s, int pos) {
        int fl = flags();
        if (fl & 4) return kRed;
        int d = rd(L::resDepth);
        if (d > 9) setFlags(fl | 0x0C);
        wr(L::resDepth, d + 1);
        RGB c = source(s, pos);
        d = (rd(L::resDepth) - 1) & 0xFF;
        wr(L::resDepth, d);
        fl = flags();
        if ((fl & 4) && d == 0) setFlags(fl & ~4);
        return c;
    }

    RGB source(int s, int pos) {
        if (s <= 4) {  // colour slot
            const int o = (3 * s + 0x55) & 0xFF;
            const int r = operand(p(o));
            const int g = operand(p(o + 1));
            const int b = operand(p(o + 2));
            return RGB{r, g, b};
        }
        if (s <= 9) {  // indirect, scaled by P38 / P39
            const RGB c = resolve(p((s + 0x10) & 0xFF), pos);
            const int sc = operand(p(s == 5 ? 0x38 : 0x39));
            return c.scaled(sc);
        }
        if (s <= 0x0B) {  // blend of sources 5 and 6 along the strip
            const RGB a = resolve(5, pos);
            const RGB b = resolve(6, pos);
            const int t0 = operand(p(0x64));
            const int t1 = operand(p(0x65));
            int t = (t0 + t1 * pos) & 0xFF;
            if (s == 0x0B) t = ~t & 0xFF;
            return lerp(a, b, (float)t / 255.0f);
        }
        if (s <= 0x0F) {  // gradients
            const bool hi = s > 0x0D;
            const int base = operand(p(hi ? 0x4F : 0x4D));
            const int step = operand(p(hi ? 0x50 : 0x4E));
            const int x = (step * pos + base) & 0xFF;
            return gradient(gradDescriptor(p(hi ? 0x0F : 0x0E)), x, (s & 1) != 0);
        }
        if (s == 0x10) {  // chase: one lit slot out of g
            const RGB a = resolve(5, pos);
            const RGB b = resolve(6, pos);
            const int g = operandNZ(0x66);
            const int per = (p(1) * g) & 0xFFFF;
            const float x = (float)(now() - rd32(L::tGen)) / (float)per;
            const float frac = x - (float)f2sf(x);
            const int off = operand(p(0x65));
            const int p3 = param(3);
            const int cur = (int)(f2uf((float)g * frac) & 0xFF);
            const int want = (((off >> 4) * pos + p3) & 0xFF) % g;
            const float t = cur == want ? 255.0f : 0.0f;
            return lerp(b, a, t / 255.0f);
        }
        if (s == 0x11) return kBlack;
        if (s == 0x12) return twinkle(pos);
        if (s == 0x13) return shimmer(pos);
        return kRed;
    }

    RGB twinkle(int pos) {
        const int g = operandNZ(0x66);
        const double d = ((double)g / 255.0 + 1.0) * 0.5;
        const float decay = d > 1.0 ? 1.0f : (float)d;
        const int chance = operandNZ(0x65);
        const uint32_t stAddr = addr(L::twkState, pos), lvlAddr = addr(L::twkLevel, 4 * (int64_t)pos);
        const int st = rd(stAddr);
        if ((double)rdf(lvlAddr) < 0.05 && st == 0) {
            if (rmod(0x80) < chance) {
                wr(stAddr, 0xFF);
                wrf(lvlAddr, 1.0f);
            }
        } else {
            const int c = (st - 1) & 0xFF;
            if (c <= 0xFD) wr(stAddr, c);
        }
        const RGB col = resolve((pos + 5) & 0xFF, pos);
        const float lvl = rdf(lvlAddr);
        float t = 0.0f;
        if ((double)lvl > 0.05) {
            const float nl = lvl * decay;
            wrf(lvlAddr, nl);
            if ((double)nl < 0.05) wr(stAddr, 5);
            t = lvl;
        }
        return lerp(kBlack, col, t);
    }

    RGB shimmer(int pos) {
        const RGB a = resolve(5, pos);
        const RGB b = resolve(6, pos);
        const int g = operandNZ(0x66);
        const float amp = (float)((double)(0xFF - g) / 255.0 * 0.1);
        const int r = rmod(0xFF);
        const int th = operandNZ(0x65);
        const float dirn = r < th ? -1.0f : 1.0f;
        const uint32_t stAddr = addr(L::twkState, pos), lvlAddr = addr(L::twkLevel, 4 * (int64_t)pos);
        if (rd(stAddr) == 0) {
            const int fb = operand(p(0x65));
            const int rr = rmod(50);
            const int64_t v = (int64_t)rr - 25 + fb;
            wrf(lvlAddr, (float)((double)(uint32_t)(uint64_t)v / 255.0));  // unsigned on purpose
            wr(stAddr, 1);
        }
        const float t = clamp01(fma32(1.0f, dirn, amp) * rdf(lvlAddr));
        wrf(lvlAddr, t);
        return lerp(b, a, t);
    }

    // Frame output -----------------------------------------------------------------------------

    RGB stageGet(int i) const { return rgbAt(L::stage + 3u * (uint32_t)i); }
    void stageSet(int i, const RGB& c) {
        const uint32_t a = L::stage + 3u * (uint32_t)i;
        wr(a, c.r);
        wr(a + 1, c.g);
        wr(a + 2, c.b);
    }

    /// Copy STAGE to PRE and write the corrected output frame (bright bytes saturate, green curve).
    void commit() {
        for (uint32_t i = 0; i < 15; i++) wr(L::pre + i, rd(L::stage + i));
        for (uint32_t i = 0; i < 15; i++) {
            int v = rd(L::pre + i);
            if (v > 0xF9) v = 0xFF;
            if (i % 3 == 1 && v != 0xFF) v = tables().greenCurve[v >> 3];
            wr(L::outFrame + i, v);
        }
    }

    void arrange(int mode) {
        const int h = param(0x36);
        const int hold = h > 0x40 ? (param(0x36) * 2) & 0xFFFF : 0x80;
        commit();
        const uint32_t n = now();
        int off = 0;
        if (mode == 1) {  // rotate
            if ((n - rd32(L::tRot)) > (uint32_t)hold) {
                wr32(L::tRot, n);
                wr(L::rotPos, (rd(L::rotPos) + 1) % 5);
            }
            off = rd(L::rotPos);
        } else if (mode == 2) {  // shuffle
            if (n == 0 || (n - rd32(L::tRot)) > (uint32_t)hold) {
                wr32(L::tRot, n);
                for (uint32_t i = 0; i < 5; i++) wr(L::shuf + i, rmod(5));
            }
        }
        for (int i = 0; i < 5; i++) {
            const int src = rd(L::shuf + (uint32_t)((i + off) % 5)) % 5;
            stageSet(i, rgbAt(L::pre + 3u * (uint32_t)src));
        }
    }

    void motionStep() {
        const int c = (rd(L::subStep) + 1) & 0xFF;
        if (c > 9) {
            wr(L::subStep, 0);
            setp(2, p(2) + 1);
        } else {
            wr(L::subStep, c);
        }
        setp(0, p(0) + 1);
        setp(4, rmod(256));
        serviceWait();
    }

    /// Advance a pending continuation by one motion step, resuming it when it is due.
    void serviceWait() {
        const int c = rd(L::waitCount);
        if (c == 0) return;
        if ((flags() & 1) == 0) {
            if (c > 0xFD) {
                if (opCondition(addr(L::cont + 1, rd(L::contPC))) == -1) return;
            } else {
                const int n = (c - 1) & 0xFF;
                wr(L::waitCount, n);
                if (n != 0) return;
                resume();
                return;
            }
        }
        if (rd(L::waitCount) == 0xFF) wr(L::contPC, 0);
        resume();
    }

    void resume() {
        setFlags(flags() & ~1);
        wr(L::waitCount, 0);
        (void)run(L::cont, rd(L::contPC));
    }

    // Interpreter ------------------------------------------------------------------------------

    /// Run the program at prog ([len] + bytes) from pc. Returns 0 (finished/stopped),
    /// -2 (aborted through a null program) or -3 (run aborted).
    int run(uint32_t prog, int pc) {
        if (runDepth_ == 0) opsLeft_ = kOpBudget;
        if (runDepth_ >= kMaxRunDepth) return -3;
        runDepth_++;
        uint32_t cur = prog;
        int r = interpret(cur, pc);
        runDepth_--;
        return r;
    }

    /// The dispatch loop. cur is the current program pointer; a macro tail call replaces it.
    int interpret(uint32_t& cur, int startPC) {
        int pc = startPC;
        while (true) {
            if (cur == 0) return -2;
            const int n = rd(cur) & 0x1F;
            if (pc >= n) return 0;
            if (--opsLeft_ < 0) return -3;
            const uint32_t at = addr(cur + 1, pc);
            const int op = rd(at);
            const uint32_t h = handlerTag(op);
            wr32(L::curHandler, h);
            bool have = false;
            int r = 0;
            const int fam = family(h);
            if (fam >= 0) {
                r = execute(fam, at);
                have = rd32(L::curHandler) != 0;
            }
            int res;
            if (have) {
                res = r;
            } else if ((op & 0xF0) == 0xF0 || (op & 0xFE) == 0x44 || (op & 0xFE) == 0x46) {
                res = opWait(cur, pc);
            } else if ((op & 0xF8) == 0x48) {
                res = opMacro(at, cur);
            } else {
                res = 0;
            }
            if (res == 0) res = -1;
            if (res == -3) return -3;
            const int b = res & 0xFF;
            if (b == 0 || b == 0xFF) {
                pc = cur != 0 ? (rd(cur) & 0x1F) : 0;  // stop
            } else if (res == -2) {
                pc = 0;  // restart (tail call)
            } else {
                pc = (pc + b) & 0xFF;
            }
        }
    }

    /// 44/45 wait n steps, 46/47 wait for a condition, Fx wait x steps: arm the continuation, stop.
    int opWait(uint32_t prog, int pc) {
        const uint32_t at = addr(prog + 1, pc);
        const int op = rd(at);
        int npc;
        if ((op & 0xFE) == 0x44) {
            wr(L::waitCount, operand(rd(at + 1)));
            npc = (op & 1) ? 0 : pc + 2;
        } else if ((op & 0xFE) == 0x46) {
            if ((rd(at + 1) & 0xF0) != 0x80) return -1;
            wr(L::waitCount, op | 0xFE);
            npc = pc + 1;
        } else {
            wr(L::waitCount, op & 0xF);
            npc = pc + 1;
        }
        uint8_t snap[20];
        for (uint32_t i = 0; i < 20; i++) snap[i] = (uint8_t)rd(prog + i);
        for (uint32_t i = 0; i < 20; i++) wr(L::cont + i, snap[i]);
        wr(L::contPC, npc);
        setFlags(flags() & ~1);
        return -1;
    }

    /// Address of macro mid (user slots first, then the built-in table), 0 when unknown.
    uint32_t findMacro(int mid) const {
        if (mid == 0xFF) return 0;
        for (int k = 0; k < 15; k++) {
            const uint32_t a = L::userMacros + (uint32_t)(20 * k + 1);
            if (rd(a) == mid) return a;
        }
        uint32_t a = L::romMacros;
        for (int k = 0; k < L::romMacroCount; k++) {
            if (rd(a) == mid) return a;
            a = addr(a, (rd(a + 1) & 0x1F) + 2);
        }
        return 0;
    }

    /// 48/4A call macro: tail position jumps into it, otherwise it runs nested.
    int opMacro(uint32_t at, uint32_t& cur) {
        const int op = rd(at), mid = rd(at + 1);
        const int size = (op & 2) ? 3 : 2;
        const uint32_t m = findMacro(mid);
        if (op & 1) return -1;
        if (mid == 0xFD) {
            cur = 0;
            return -2;
        }
        if (m == 0) return -3;
        const int64_t end = (int64_t)cur + (int64_t)(rd(cur) & 0x1F) + 1;
        if (end - (int64_t)at == (int64_t)size) {
            cur = m + 1;
            return -2;
        }
        if (run(m + 1, 0) == -2) {
            cur = 0;
            return -2;
        }
        return sx8(size);
    }

    /// 8x compare: bit 3 set = continue when true, clear = continue when false; otherwise stop.
    int opCondition(uint32_t at) {
        const int op = rd(at), kind = op & 7;
        const int third = kind == 4 ? operand(rd(at + 3)) : 0;
        const int x = operand(rd(at + 1));
        const int y = operand(rd(at + 2));
        int size = 3;
        bool c;
        switch (kind) {
            case 0: c = x == y; break;
            case 1: c = x < y; break;
            case 2: c = (x & y) != 0; break;
            case 3: c = (x | y) != 0; break;
            case 4: c = x <= y && y <= third; size = 4; break;
            default: c = false;
        }
        if (op & 8) return c ? size : -1;
        return c ? -1 : size;
    }

    inline int A(uint32_t at, int k) const { return rd(addr(at, k)); }

    /// Band-specific 32-bit identity word; zero in the reference environment.
    static uint32_t deviceWord() { return 0; }

    /// Run handler family fam on the instruction at at. The handler decodes the opcode byte as it
    /// is in memory now (it differs from the dispatch byte only for an instruction that lives in
    /// the current-handler word).
    int execute(int fam, uint32_t at) {
        const int op = A(at, 0);
        switch (fam) {
            case 0x00:
                return opMisc(op, at);
            case 0x01: {  // seed the PRNG, P3 = rand() % 255
                const int x = A(at, 1);
                if (x == 0)
                    srand_(rand_());
                else if (x == 0xFF)
                    srand_(deviceWord());
                else
                    srand_(operand(x));
                setp(3, rmod(0xFF));
                return 2;
            }
            case 0x02: {
                const int v = param(A(at, 2));
                setParam(A(at, 1), v);
                return 3;
            }
            case 0x06:
                if (A(at, 1) <= 0x67) {
                    const int v = param(A(at, 1));
                    setParam(A(at, 1), ((v + A(at, 2)) >> 1) & 0xFF);
                }
                return 3;
            case 0x09:
                restartClock(0);
                return 1;
            case 0x0A: {  // pick one of n values
                const int ctl = A(at, 2);
                const int n = (ctl & 0xF) < 8 ? (ctl & 0xF) : 8;
                if (A(at, 1) <= 0x66 && (ctl & 0xF) != 0) {
                    int k;
                    if (ctl & 0x80)
                        k = p(3) % n;
                    else if (ctl & 0x40)
                        k = param(0x32) % n;
                    else
                        k = rmod(n);
                    setParam(A(at, 1), A(at, 3 + (k & 0xFF)));
                }
                return n + 3;
            }
            case 0x0B:
                restartClock(A(at, 1));
                return 2;
            case 0x0C:
                setp(1, 100);
                restartClock(A(at, 1));
                return 2;
            case 0xA0:
                setp(1, 100);
                restartClock(op & 0xF);
                return 1;
            case 0x0D:
                randomClock();
                return 1;
            case 0x0E: {  // one palette colour
                const int x = A(at, 1), f = x >> 5;
                if (f == 7) {
                    setp(0x17, 5);
                    setSlotPalette(0, x & 0x1F);
                } else {
                    const int idx = f % 5;
                    setp(0x10 + idx, idx + 5);
                    setSlotPalette(idx, x & 0x1F);
                }
                return 2;
            }
            case 0x0F: {  // per-LED palette colours
                const int f = A(at, 1) >> 5;
                for (int i = 0; i < 5; i++) {
                    setp(0x10 + i, f == 2 ? (i == 0 ? 5 : 6) : i + 5);
                    if (f > i) setSlotPalette(i, A(at, 1 + i) & 0x1F);
                }
                return f + 1;
            }
            case 0x10:
                for (int i = 0; i < 5; i++) wr(L::shuf + (uint32_t)i, A(at, 1 + i) % 5);
                return 6;
            case 0x11:
                return 2;  // haptics only
            case 0xB0:
                return 1;  // haptics only
            case 0x14:
                storeUserMacro(at);
                return -3;
            case 0x12:
                return opGradient(op, at);
            case 0x13:  // five 2-bit-per-channel colours
                resetColours();
                for (int i = 0; i < 5; i++) {
                    const int x = A(at, 1 + i);
                    setSlotFull(i, ((x >> 4) & 3) * 85, ((x >> 2) & 3) * 85, (x & 3) * 85);
                }
                return 6;
            case 0x20:
                if (op == 0x20)
                    setFlags(flags() | 1);
                else
                    wr(L::waitCount, 0);
                return 1;
            case 0x22: {  // random parameter value in [lo, hi]
                const int tgt = A(at, 1);
                if (tgt <= 0x66) {
                    const int lo = A(at, 2);
                    const uint32_t span = (uint32_t)(int64_t)(A(at, 3) + 1 - lo);
                    int v = (lo + rmod(span)) & 0xFF;
                    if (op == 0x23 && A(at, 4) != 0) v = ((v / A(at, 4)) * A(at, 4)) & 0xFF;
                    setParam(tgt, v);
                }
                return op == 0x23 ? 5 : 4;
            }
            case 0x24:
                return opSnapshot(op, at);
            case 0x2A: {  // tap tempo
                const int x = A(at, 1), cnt = (p(0x2E) + 1) & 0xFF;
                setp(0x2E, cnt);
                if (x == cnt) {
                    const uint32_t dt = now() - rd32(L::tapTime);
                    if (dt <= 0xFF) {
                        setp(1, dt);
                        if (op == 0x2A) restartClock(x);
                    }
                }
                setp(0x2E, x);
                wr32(L::tapTime, now());
                return 2;
            }
            case 0x2C:
                if (op != 0x2D) {  // save STAGE into P23..31
                    for (int i = 0; i < 15; i++) wr(addr(L::p, 0x23 + i), rd(L::stage + (uint32_t)i));
                    return 1;
                }
                resetColours();  // restore slots + STAGE from it
                for (int i = 0; i < 5; i++) {
                    const RGB c = rgbAt(addr(L::p, 0x23 + 3 * i));
                    stageSet(i, c);
                    setSlot(i, c.r >> 1, c.g >> 1, c.b >> 1);
                }
                return 1;
            case 0x2E: {  // add signed delta (2F saturates)
                const int d = sx8(A(at, 2));
                const int pv = param(A(at, 1));
                int v = sx16(pv + d);
                if (op == 0x2F) {
                    if (d < 0 && v < 0)
                        v = 0;
                    else if (v >= 0xFF)
                        v = 0xFF;
                }
                setParam(A(at, 1), v & 0xFF);
                return 3;
            }
            case 0x30:
                wr(L::arrange, op == 0x30 ? 1 : 2);
                return 1;
            case 0x32: {  // continue only on a matching device word
                uint32_t dev = deviceWord();
                uint32_t want;
                if (op == 0x33) {
                    want = (uint32_t)(A(at, 1) << 8 | A(at, 2));
                    dev &= 0xFFFF;
                } else {
                    want = (uint32_t)A(at, 1) << 24 | (uint32_t)A(at, 2) << 16 | (uint32_t)A(at, 3) << 8 |
                           (uint32_t)A(at, 4);
                }
                if (dev != want) return -1;
                return op == 0x33 ? 3 : 5;
            }
            case 0x50: {  // macro arguments in / out
                const int n = op & 7;
                int i = 0;
                while (true) {
                    const int x = A(at, 1 + i);
                    if (A(at, 0) & 8)
                        wr(L::args + (uint32_t)i, x);
                    else
                        setp(x, rd(L::args + (uint32_t)i));
                    i++;
                    if (n == i - 1 || i == 8) break;
                }
                return sx8(i + 1);
            }
            case 0x60:  // one primary colour in slot 0 or 1
                resetColours();
                setSlot((op >> 3) & 1, (op & 4) ? 0x7F : 0, (op & 2) ? 0x7F : 0, (op & 1) ? 0x7F : 0);
                return 1;
            case 0x80:
                return opCondition(at);
            case 0xC0: {  // Dx: P[i+j] = v_j; Cx: P[P[i+j]] = v_j
                const int n = op & 0xF;
                int dst = A(at, 1);
                if (dst + n + 1 <= 0x67) {
                    int src = 2;
                    for (int j = 0; j < n + 1; j++) {
                        if (A(at, 0) & 0x10) {
                            setp(dst, A(at, src));
                            dst++;
                            src++;
                        } else {
                            const int ptr = p(dst);
                            if (ptr > 0x66) continue;
                            setp(ptr, A(at, src));
                            dst++;
                            src++;
                        }
                    }
                }
                return n + 3;
            }
            default:
                return 0;
        }
    }

    int opMisc(int op, uint32_t at) {
        switch (op) {
            case 0x7A: setp(0x31, rd(at + 1)); return 2;
            case 0x7B: setp(0x36, rd(at + 1)); return 2;
            case 0x71: setp(0x37, 0x7F); break;
            case 0x72: setp(0x37, 0); break;
            case 0x73: setp(0x38, 0x7F); break;
            case 0x74: setp(0x38, 0); break;
            case 0x75: setp(0x39, 0x7F); break;
            case 0x76: setp(0x39, 0); break;
            case 0x77:
            case 0x78:
            case 0x79: {
                static const int lay[3][5] = {{5, 6, 7, 8, 9}, {5, 6, 6, 6, 6}, {0x11, 6, 5, 5, 6}};
                for (int i = 0; i < 5; i++) setp(0x10 + i, lay[op - 0x77][i]);
                setp(0x38, 0x7F);
                setp(0x39, 0x7F);
                break;
            }
            case 0x7C:
                resetEngine();
                randomClock();
                break;
            default:
                break;
        }
        return 1;
    }

    void randomClock() {
        const int v = rmod(0xFF) & 0xFF;
        setp(1, 100);
        restartClock(v);
        const int j = rmod(5000);
        const uint32_t t = rd32(L::tStep) - (uint32_t)j;
        wr32(L::tStep, t);
        wr32(L::tGen, t);
    }

    /// 14: store a user macro (key, id, 17 program bytes) in a free or matching slot.
    void storeUserMacro(uint32_t at) {
        const int b2 = rd(at + 2);
        if ((b2 & 0x60) == 0) return;
        const int key = rd(at + 1) & 0x3F, mid = b2 & 0x7F;
        uint32_t slot = 0;
        for (int k = 0; k < 15; k++) {
            const uint32_t s = L::userMacros + (uint32_t)(20 * k);
            if (rd(s) != 0xFF && rd(s) != key) {
                for (uint32_t i = 0; i < 20; i++) wr(s + i, 0xFF);
            }
            if (slot == 0 && rd(s) == 0xFF) slot = s;
            if (rd(s + 1) == mid) slot = s;
        }
        if (slot == 0) return;
        wr(slot, key);
        wr(slot + 1, mid);
        wr(slot + 2, 0x11);
        uint8_t src[17];
        for (uint32_t i = 0; i < 17; i++) src[i] = (uint8_t)rd(at + 3 + i);
        for (uint32_t i = 0; i < 17; i++) wr(slot + 3 + i, src[i]);
    }

    /// 12 / 28 / 29: load gradient data.
    int opGradient(int op, uint32_t at) {
        const int n = rd(at + 1) & 0xF;
        if (op == 0x29) {  // A or B: palette indices
            if (1 <= n && n <= 5) {
                const uint32_t d = (rd(at + 1) & 0x10) ? L::gradB : L::gradA;
                wr(d, n);
                copyBytes(at, n, rd32(d + 4));
            }
            return n + 2;
        }
        if (op == 0x28) {  // C: RGB triples
            if (3 <= n && n <= 9) {
                wr(L::gradC, n / 3);
                copyBytes(at, n, rd32(L::gradC + 4));
            }
            return n + 2;
        }
        if (op != 0x12) return -1;
        if (1 <= n && n <= 3) {  // C from up to 3 palette colours
            const uint32_t ptr = rd32(L::gradC + 4);
            for (int i = 0; i < n; i++) {
                const int c = rd(at + 2 + (uint32_t)i);
                if (c <= 0x1D) {
                    for (int k = 0; k < 3; k++) wr(ptr + (uint32_t)(3 * i + k), tables().palette[3 * c + k]);
                }
            }
            wr(L::gradC, n);
        }
        return sx8(n + 2);
    }

    void copyBytes(uint32_t at, int count, uint32_t ptr) {
        uint8_t src[16];
        for (int i = 0; i < count; i++) src[i] = (uint8_t)rd(at + 2 + (uint32_t)i);
        for (int i = 0; i < count; i++) wr(ptr + (uint32_t)i, src[i]);
    }

    /// 24 / 25 / 26 / 27: reset variants.
    int opSnapshot(int op, uint32_t at) {
        switch (op) {
            case 0x25: {  // freeze the current frame into the slots
                const int mask = param(0x31);
                resetEngine();
                for (int i = 0; i < 5; i++) {
                    const RGB c = stageGet(i);
                    setSlot(i, c.r >> 1, c.g >> 1, c.b >> 1);
                    setp(0x10 + i, ((mask >> (i + 1)) & 1) ? i : 0x11);
                }
                break;
            }
            case 0x24:
                resetEngine();
                setp(0x10, 5);
                setp(0x55, 0);
                setp(0x56, 0);
                setp(0x57, 0);
                break;
            case 0x26:
                loadDefaults();
                setp(0x10, 5);
                setp(0x55, 0);
                setp(0x56, 0);
                setp(0x57, 0);
                break;
            case 0x27:
                if (rd(at + 1) == 6 && rd(at + 2) == 4 && rd(at + 3) == 0x86) engineInit();
                break;
            default:
                break;
        }
        return 1;
    }
};

}  // namespace detail

/// Build what the band plays for an E9 record's value bytes. Returns false when the band ignores
/// the body. `out` is large (about 640 bytes): keep it off small task stacks.
inline bool render(const uint8_t* body, int len, Timeline* out) {
    using namespace detail;
    static const int stepUnitsMs[4] = {50, 100, 250, 500};
    static const int holdUnitsMs[4] = {0, 500, 1000, 2000};
    if (len < 2) return false;
    const int b0 = body[0], b1 = body[1];
    const uint8_t* program = body + 2;
    const int plen = len - 2;
    if (plen <= 0 || plen > 28) return false;

    int step = b1 == 0 ? 100 : stepUnitsMs[b1 >> 6];
    if (step < 20) step = 20;
    if (step > 1000) step = 1000;
    const int fadeMs = b1 == 0 ? 0 : holdUnitsMs[(b1 >> 4) & 3];
    int head = holdUnitsMs[b0 >> 6];

    Machine* m = new Machine();
    if (!m->load(program, plen)) {
        delete m;
        return false;
    }
    for (int k = 0; k < 30; k++) {
        m->wr32(L::now, (uint32_t)(k * step));
        m->tick();
        out->main[k].durationMs = step;
        m->outputLeds(1.0, out->main[k].leds);
    }
    // Fade-out. Without a hold the animation keeps running while it ramps down.
    int t = 30 * step;
    const bool black = fadeMs == 0 && head == 0;
    if (black) head = 20;
    const bool cut = fadeMs == 0;  // no fade time: first frame holds, the rest are dark
    const int n = head != 0 ? 9 : 10;
    const int unit = (int)d2u((double)fadeMs / (double)n);
    for (int k = 0; k < n; k++) {
        if (head == 0) {
            m->wr32(L::now, (uint32_t)t);
            m->tick();
        }
        double ramp = 1.0 - (double)k / (double)(n - 1);
        if (cut && k != 0) ramp = 0.0;
        Frame& f = out->fade[k];
        if (black) {
            memset(f.leds, 0, sizeof(f.leds));
        } else {
            m->outputLeds(ramp, f.leds);
        }
        int dur;
        if (1 <= head && head <= 4999 && k == 0)
            dur = head;
        else
            dur = k >= n - 1 ? 200 : unit;
        f.durationMs = dur;
        t += dur;
    }
    delete m;
    out->fadeCount = n;
    out->preDelayMs = (b0 & 0x3F) * 20;
    out->repeats = b1 == 0 ? 1 : ((b1 & 0x0F) > 1 ? (b1 & 0x0F) : 1);
    return true;
}

}  // namespace mb
