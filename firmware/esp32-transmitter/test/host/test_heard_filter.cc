// Host tests for heard_filter.h: which heard packets the 2.1 hub scanner adds to the hub. The cases
// follow the Android app's MagicClassifier.isLibraryNoise / isShowControl.
#include <cstdio>
#include <string>
#include <vector>

#include "../../heard_filter.h"

static int g_checks = 0, g_failures = 0;
#define CHECK(x)                                                     \
  do {                                                               \
    g_checks++;                                                      \
    if (!(x)) {                                                      \
      g_failures++;                                                  \
      std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x);      \
    }                                                                \
  } while (0)

static std::vector<uint8_t> hx(const std::string& h) {
  std::vector<uint8_t> b;
  for (size_t i = 0; i + 1 < h.size(); i += 2) b.push_back((uint8_t)std::stoul(h.substr(i, 2), nullptr, 16));
  return b;
}
static bool learn(const std::string& h) {
  const std::vector<uint8_t> b = hx(h);
  return hfShouldLearn(b.data(), b.size());
}

int main() {
  // Noise: guest band telemetry, rolling band IDs, bare pings.
  CHECK(!learn("8301C0112233445566"));
  CHECK(!learn("83010F11AABBCCDDEE"));
  CHECK(!learn("8301CC03000100"));
  CHECK(!learn("8301CC0300010A"));
  // A ping carrying an effect (wake ping + E9, e.g. Lightning) is show control.
  CHECK(learn("8301CC03000100E100E905112233440F"));
  // E9 effect records, with or without a channel marker in front.
  CHECK(learn("8301E9050E0102030405"));
  CHECK(learn("8301E100E9060E010203040506"));
  // A cut-short final E9 record with a body still counts; with no body it does not.
  CHECK(learn("8301E90C0E0102"));
  CHECK(!learn("8301E90C"));
  // Starlight / New Wand framing (CF 9B legacy, CF 0B), byte-aligned.
  CHECK(learn("8301CF9B0102030405060708090A0B"));
  CHECK(learn("8301CF0B0102030405060708090A0B"));
  // Odd-aligned CF9B in the hex text is not a CF 9B byte pair.
  CHECK(!learn("8301EA0C9B01"));
  // Park beacon families without E9 / CF are not show control.
  CHECK(!learn("8301EA0401020304"));
  CHECK(!learn("8301E40401020304"));
  // A CF 9B record ends the chain walk: an E9 after it is part of its body.
  {
    const std::vector<uint8_t> b = hx("8301CF9BE90501020304");
    CHECK(!hfHasEffect(b.data(), b.size()));
    CHECK(hfIsShowControl(b.data(), b.size()));
  }
  // Not Disney, too short, too long.
  CHECK(!learn("4C000215"));
  CHECK(!learn("8301"));
  CHECK(!learn(std::string("8301E91B") + std::string(54, '1')));  // 31 bytes
  CHECK(!hfShouldLearn(nullptr, 0));
  if (g_failures) {
    std::fprintf(stderr, "test_heard_filter: %d of %d checks FAILED\n", g_failures, g_checks);
    return 1;
  }
  std::printf("test_heard_filter: all %d checks passed\n", g_checks);
  return 0;
}
