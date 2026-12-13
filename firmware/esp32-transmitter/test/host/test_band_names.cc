// Host tests for band_names.h (the pager's packet names) and band_engine.h built beside it.
//
//   test_band_names [vectors.json]
//
// The labels are checked against the app's own parity vectors (ios/ParityCheck/vectors.json,
// generated from the Android core, which the iOS MagicClassifier mirrors): every packet the app
// classifies gets the same label and colours here, and every packet it does not, none.
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "../../band_engine.h"
#include "../../band_names.h"
#include "json_mini.hpp"

static int g_checks = 0, g_failures = 0;
#define CHECK(x)                                                     \
  do {                                                               \
    g_checks++;                                                      \
    if (!(x)) {                                                      \
      g_failures++;                                                  \
      std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x);      \
    }                                                                \
  } while (0)

static std::string clean(const std::string& h) {
  std::string out;
  for (char c : h) {
    if (c >= 'a' && c <= 'f') c = (char)(c - 'a' + 'A');
    if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F')) out += c;
  }
  return out;
}

static std::vector<uint8_t> hx(const std::string& h0) {
  const std::string h = clean(h0);
  std::vector<uint8_t> b;
  for (size_t i = 0; i + 1 < h.size(); i += 2) b.push_back((uint8_t)std::stoul(h.substr(i, 2), nullptr, 16));
  return b;
}

static std::string describe(const std::string& h, size_t n = 160) {
  const std::vector<uint8_t> b = hx(h);
  std::vector<char> out(n ? n : 1, 'x');
  bandDescribe(b.data(), (uint8_t)b.size(), out.data(), n);
  return n ? std::string(out.data()) : std::string();
}

static std::string upper(const std::string& s) {
  std::string o = s;
  for (char& c : o)
    if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
  return o;
}

static void testPalette() {
  // PresetCatalog.starlightColorNames, uppercased.
  static const char* want[32] = {
      "CYAN", "PURPLE", "BLUE", "MIDNIGHT BLUE", "BLUE", "BRIGHT PURPLE", "LAVENDER", "PURPLE",
      "PINK", "PINK", "PINK", "PINK", "PINK", "PINK", "PINK", "YELLOW ORANGE",
      "OFF YELLOW", "YELLOW", "LIME", "ORANGE", "RED ORANGE", "RED", "CYAN", "CYAN",
      "CYAN", "GREEN", "LIME GREEN", "WHITE", "WHITE", "OFF", "UNIQUE", "RANDOM"};
  for (int i = 0; i < 32; i++) {
    CHECK(std::strcmp(bandColorName((uint8_t)i), want[i]) == 0);
    CHECK(std::strcmp(bandColorName((uint8_t)(i | 0xE0)), want[i]) == 0);
    CHECK(upper(BN_COLOR_NAMES[i]) == want[i]);
  }
}

static void testE9Body() {
  const uint8_t* body = nullptr;
  uint8_t n = 0;
  std::vector<uint8_t> p = hx("8301E905002E0EF5B0");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 5 && body == p.data() + 4 && body[3] == 0xF5);
  // Wake ping + E1 repeat marker in front.
  p = hx("8301CC03000100E100E90600060F8F82B3");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 6 && body[3] == 0x8F && body[5] == 0xB3);
  // Every zero-length E0..E3 marker is stepped over.
  p = hx("8301E000E100E200E300E905002E0EF5B0");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 5 && body[3] == 0xF5);
  // The band reads the low 5 bits of the length byte: E9 25 is a 5-byte body.
  p = hx("8301E925002E0EF5B0");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 5);
  // The first E9 wins.
  p = hx("8301E100E905002E0EF5B0E905002E0EE2B0");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 5 && body[3] == 0xF5);
  // Rejects: not Disney, no E9, a truncated E9, a truncated record before it, a bare ping.
  p = hx("8401E905002E0EF5B0");
  CHECK(!bandE9Body(p.data(), (uint8_t)p.size(), &body, &n));
  p = hx("8301CC03000100");
  CHECK(!bandE9Body(p.data(), (uint8_t)p.size(), &body, &n));
  p = hx("8301E905002E0EF5");
  CHECK(!bandE9Body(p.data(), (uint8_t)p.size(), &body, &n));
  p = hx("8301CC05000100E905002E0EF5B0");  // CC 05 swallows E9 05; the rest is then cut short
  CHECK(!bandE9Body(p.data(), (uint8_t)p.size(), &body, &n));
  CHECK(!bandE9Body(p.data(), 1, &body, &n));
  CHECK(!bandE9Body(nullptr, 9, &body, &n));
  // Zero-length body: found, length 0.
  p = hx("8301E900");
  CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && n == 0);
}

static void testDescribe() {
  CHECK(describe("8301E905002E0EF5B0") == "SINGLE COLOR RED SINGLE COLOUR");
  CHECK(describe("8301CC03000100E100E90600060F8F82B3") ==
        "DUAL COLOR YELLOW ORANGE CENTRE BLUE CORNERS DUAL COLOUR");
  // Show blocks keep the app's name; body[3], body[4] are still palette slots (5D Off, 46 Lavender).
  CHECK(describe("8301CC03000100E100E90C000F0F5D465BF00532374895") == "LIGHTNING OFF LAVENDER COMPLEX ANIMATION");
  CHECK(describe("8301CC03000100E100E90C000F0F5D465BF005323748B0") == "RAINBOW FX OFF LAVENDER COMPLEX ANIMATION");
  CHECK(describe("8301CC03000100E911006F0F554258F44882D1460208D06500B3") ==
        "CROSS FADE RED BLUE TWO COLOUR FADE PULSE BURST");
  CHECK(describe("8301E100E90F00520EF17AEC5C021B151B1548ABB0") ==
        "ANIMATION E90F YELLOW CENTRE LIME GREEN CORNERS CANDLE FLICKER CENTRE PULSE");
  CHECK(describe("8301E100E909008F0FAFB5B9A2A1B3") ==
        "5 ZONE COLORS YELLOW ORANGE RED GREEN BLUE PURPLE 5 ZONE COLOURS");
  // Circle has no label colours; its seven pattern slots still name theirs.
  CHECK(describe("8301E90B0B0F0F5F5F40A5D14532B8") == "EFFECT CIRCLE RANDOM CYAN BRIGHT PURPLE YELLOW LIME CIRCLE SPIN");
  CHECK(describe("8301CC03000100E908000ED2557E2800B3") == "CUSTOM RGB COLOR CUSTOM RGB COLOUR");
  CHECK(describe("8301E903000102") == "SHOW CONTROL E903");
  CHECK(describe("8301CF0B00C42922EFD819F22A6215") == "STARLIGHT RED 15");
  CHECK(describe("8301CF0B00C020224EAC7807866F80") == "STARLIGHT CYAN 00 NEW WAND");
  CHECK(describe("CF0B00C42922EFD819F22A6215") == "STARLIGHT RED 15");  // no company id: as the app
  CHECK(describe("8301CC03000100") == "WAKE PING");
  CHECK(describe("8301E409010203040506070809E501AAEF0501A6001900") == "SHOW BURST GREEN");
  CHECK(describe("8301C00F0102030405").empty());
  CHECK(describe("8401E905002E0EF5B0").empty());
  // Names the app has but the vectors do not cover.
  CHECK(describe("8301E910" "000000000000" "15" "000000000000000000") == "COMET E910 RED");
  CHECK(describe("8301E911" "00000000" "55515BF00F10374894D13D0508") ==
        "SHOW PIRATE CANNON CYAN RED TWO COLOUR FADE PULSE BURST");
  CHECK(describe("8301E9130001020102030405060708090A0B0C0D0E0FB0").find("CORNER ALTERNATE E913 PURPLE CENTRE") == 0);
  CHECK(describe("8301E914000000000000000019000000000000000000") ==
        "REPEATING FADE E914 GREEN");
  CHECK(describe("8301E91200000F A2A2A4A4A2 30D037F4D2460064FCB3").find("ROTATING COLORS E912 BLUE") == 0);
  CHECK(describe("8301E91200000E A2A2A4A4A2 30D037F4D2460064FCB3").find("TWO COLOR TOGGLE E912 BLUE") == 0);
  CHECK(describe("8301E90C000F0FB1B9B5B1A2307B7DB0").find("ANIMATION 5 COLOR CYCLE") == 0);
  CHECK(describe("8301E90F00110EF562EC5C012814282A48ABB0") ==
        "CANDLE FLICKER E90F RED CENTRE BLUE CORNERS CANDLE FLICKER CENTRE PULSE");
  CHECK(describe("8301E90F00110EF562EC5C012814280248ABB0").find("CENTRE PULSE E90F RED CENTRE") == 0);
  CHECK(describe("8301EA0300") == "ANIMATION STYLE 03");
  CHECK(describe("8301EF0801020304050607FF") == "SCENE CUE EF08");
  CHECK(describe("8301E50100") == "SYNC CUE E501");

  // Cut to fit: whole words only, always NUL-terminated.
  CHECK(describe("8301E905002E0EF5B0", 17) == "SINGLE COLOR RED");
  CHECK(describe("8301E905002E0EF5B0", 16) == "SINGLE COLOR");
  CHECK(describe("8301E905002E0EF5B0", 1).empty());
  CHECK(describe("8301E905002E0EF5B0", 0).empty());
  for (size_t n = 1; n < 80; n++) {
    const std::string s = describe("8301CC03000100E100E90600060F8F82B3", n);
    CHECK(s.size() < n);
    CHECK(s.empty() || s.back() != ' ');
  }
}

static void testVectors(const std::string& path) {
  const jmini::Value doc = jmini::parseFile(path);
  const jmini::Value& packets = doc["packets"];
  int compared = 0, classified = 0;
  for (size_t i = 0; i < packets.size(); i++) {
    const jmini::Value& v = packets[i];
    const std::string h = clean(v["hex"].asStr());
    if (h.empty() || h.size() % 2 != 0 || h.size() > 2 * 255) continue;  // not whole bytes
    const std::vector<uint8_t> b = hx(h);
    char label[128], colors[128];
    const bool ok = bandLabel(b.data(), (uint8_t)b.size(), label, sizeof label, colors, sizeof colors);
    const jmini::Value* c = v.find("classify");
    const bool want = c && !c->isNull();
    compared++;
    if (want != ok) {
      g_checks++;
      g_failures++;
      std::fprintf(stderr, "FAIL %s: app %s, here %s (%s)\n", h.c_str(), want ? "classifies" : "does not",
                   ok ? "does" : "does not", label);
      continue;
    }
    if (!want) continue;
    classified++;
    const std::string wl = (*c)["label"].asStr(), wc = (*c)["colors"].asStr();
    g_checks++;
    if (wl != label || wc != colors) {
      g_failures++;
      std::fprintf(stderr, "FAIL %s:\n  want [%s] [%s]\n  got  [%s] [%s]\n", h.c_str(), wl.c_str(), wc.c_str(), label,
                   colors);
    }
    // The search words hold every colour word the app lists.
    char desc[200];
    bandDescribe(b.data(), (uint8_t)b.size(), desc, sizeof desc);
    for (int k = 0; k < 32; k++) {
      const std::string name = BN_COLOR_NAMES[k];
      if (wc.find(name) == std::string::npos) continue;
      g_checks++;
      if (!bnHasPhrase(desc, bandColorName((uint8_t)k)) && std::strstr(desc, bandColorName((uint8_t)k)) == nullptr) {
        g_failures++;
        std::fprintf(stderr, "FAIL %s: [%s] lacks %s\n", h.c_str(), desc, bandColorName((uint8_t)k));
      }
    }
    // A packet with an E9 effect: band_engine.h renders the body bandE9Body finds (or refuses it)
    // without fault, and the timeline answers ledsAt.
    const uint8_t* body = nullptr;
    uint8_t bodyLen = 0;
    if (bandE9Body(b.data(), (uint8_t)b.size(), &body, &bodyLen)) {
      static mb::Timeline t;
      if (mb::render(body, bodyLen, &t)) {
        mb::RGB8 leds[5];
        bool ended = false;
        t.ledsAt(t.preDelayMs, leds, &ended);
        g_checks++;
        if (ended && t.totalMs() > t.preDelayMs) g_failures++;
        t.ledsAt(t.totalMs() + 1, leds, &ended);
        CHECK(ended && leds[0].r == 0 && leds[0].g == 0 && leds[0].b == 0);
      }
    }
  }
  std::printf("band_names: %d parity packets compared, %d classified by the app\n", compared, classified);
  CHECK(compared > 700 && classified > 600);
}

int main(int argc, char** argv) {
  const std::string vectors = argc > 1 ? argv[1] : "../../../../ios/ParityCheck/vectors.json";
  testPalette();
  testE9Body();
  testDescribe();
  testVectors(vectors);
  // Red renders on the engine, end to end from the packet.
  {
    const std::vector<uint8_t> p = hx("8301E905002E0EF5B0");
    const uint8_t* body = nullptr;
    uint8_t n = 0;
    static mb::Timeline t;
    CHECK(bandE9Body(p.data(), (uint8_t)p.size(), &body, &n) && mb::render(body, n, &t));
    mb::RGB8 leds[5];
    bool ended = true;
    t.ledsAt(t.preDelayMs + 50, leds, &ended);
    CHECK(!ended && leds[0].r > 0 && leds[0].g == 0 && leds[0].b == 0);
  }
  std::printf("test_band_names: %d checks, %d failures\n", g_checks, g_failures);
  return g_failures == 0 ? 0 : 1;
}
