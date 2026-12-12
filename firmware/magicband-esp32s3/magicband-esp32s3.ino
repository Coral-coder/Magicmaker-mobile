// MagicBand on a strip: a Seeed Studio XIAO ESP32-S3 that listens for MagicBand+ broadcasts like a
// band does and plays the band's own light animation on an addressable LED strip.
//
// The light engine (band_engine.h) is a C++ port of the app's BandEngine, the behavioural rebuild
// of the band firmware 61.gbl, and gives the band's exact frames (checked on 8,241 effects). The
// receive rules (band_receive.h) are the band's: Disney company id, 5-bit record lengths, the 5 s
// repeat guard and the CC signal gate. strip_map.h spreads the five band LEDs over the strip.
//
// Settings live in flash and are changed over USB serial (115200 baud), type "help".
// Libraries: NimBLE-Arduino 1.4.3, Adafruit NeoPixel. Core: esp32 2.0.17.

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <Adafruit_NeoPixel.h>
#include <Preferences.h>

#include "band_engine.h"
#include "band_receive.h"
#include "strip_map.h"

#define MB_FIRMWARE_VERSION "1.0.0"

// ------------------------------------------------------------------------------------------------
// Settings

struct Settings {
    mb::StripSettings strip;
    int pin = 1;                 // GPIO1 = pin D0 on the XIAO ESP32-S3
    char colourOrder[5] = "grb"; // WS2812B order; "grbw" for RGBW strips such as SK6812
    int rssiOffset = 0;
    bool gate = true;
    bool log = true;
};
static Settings S;
static Preferences prefs;

static uint32_t neoType(const char* o) {
    if (!strcmp(o, "rgb")) return NEO_RGB + NEO_KHZ800;
    if (!strcmp(o, "rbg")) return NEO_RBG + NEO_KHZ800;
    if (!strcmp(o, "gbr")) return NEO_GBR + NEO_KHZ800;
    if (!strcmp(o, "brg")) return NEO_BRG + NEO_KHZ800;
    if (!strcmp(o, "bgr")) return NEO_BGR + NEO_KHZ800;
    if (!strcmp(o, "grbw")) return NEO_GRBW + NEO_KHZ800;
    if (!strcmp(o, "rgbw")) return NEO_RGBW + NEO_KHZ800;
    return NEO_GRB + NEO_KHZ800;
}

static void loadSettings() {
    prefs.begin("mbstrip", true);
    S.strip.count = prefs.getInt("count", S.strip.count);
    S.strip.brightness = prefs.getUChar("bright", S.strip.brightness);
    S.strip.budgetMa = prefs.getInt("ma", S.strip.budgetMa);
    S.strip.trueGreen = prefs.getBool("green", S.strip.trueGreen);
    size_t n = prefs.getBytes("order", S.strip.order, sizeof(S.strip.order));
    if (n >= 1 && n <= sizeof(S.strip.order)) S.strip.orderLen = (int)n;
    S.pin = prefs.getInt("pin", S.pin);
    String o = prefs.getString("colour", S.colourOrder);
    strncpy(S.colourOrder, o.c_str(), sizeof(S.colourOrder) - 1);
    S.rssiOffset = prefs.getInt("rssiofs", S.rssiOffset);
    S.gate = prefs.getBool("gate", S.gate);
    S.log = prefs.getBool("log", S.log);
    prefs.end();
    if (S.strip.count < 1) S.strip.count = 1;
    for (int i = 0; i < S.strip.orderLen; i++) S.strip.order[i] %= 5;
}

static void saveSettings() {
    prefs.begin("mbstrip", false);
    prefs.putInt("count", S.strip.count);
    prefs.putUChar("bright", S.strip.brightness);
    prefs.putInt("ma", S.strip.budgetMa);
    prefs.putBool("green", S.strip.trueGreen);
    prefs.putBytes("order", S.strip.order, S.strip.orderLen);
    prefs.putInt("pin", S.pin);
    prefs.putString("colour", S.colourOrder);
    prefs.putInt("rssiofs", S.rssiOffset);
    prefs.putBool("gate", S.gate);
    prefs.putBool("log", S.log);
    prefs.end();
}

// ------------------------------------------------------------------------------------------------
// Bluetooth: every Disney advertisement goes through a queue to loop()

struct Heard {
    uint8_t len;
    int8_t rssi;
    uint8_t data[31];
};
static QueueHandle_t heardQ;

class ScanCallbacks : public NimBLEAdvertisedDeviceCallbacks {
    void onResult(NimBLEAdvertisedDevice* d) override {
        std::string m = d->getManufacturerData();
        if (m.size() < 3 || (uint8_t)m[0] != 0x83 || (uint8_t)m[1] != 0x01) return;
        Heard h;
        h.len = (uint8_t)(m.size() < sizeof(h.data) ? m.size() : sizeof(h.data));
        memcpy(h.data, m.data(), h.len);
        h.rssi = (int8_t)d->getRSSI();
        xQueueSend(heardQ, &h, 0);
    }
};
static ScanCallbacks scanCallbacks;

static void scanEnded(NimBLEScanResults) {}

static void startScan() {
    NimBLEScan* scan = NimBLEDevice::getScan();
    scan->setAdvertisedDeviceCallbacks(&scanCallbacks, true);  // duplicates: every repeat counts
    scan->setActiveScan(false);
    scan->setInterval(100);
    scan->setWindow(100);  // listen all the time, like a band
    scan->setDuplicateFilter(false);
    scan->setMaxResults(0);  // report only, keep nothing
    scan->start(0, scanEnded, false);  // 0 = scan forever
}

// ------------------------------------------------------------------------------------------------
// Playback

static Adafruit_NeoPixel* strip = nullptr;
static uint8_t* rgbBuf = nullptr;
static mb::Receiver receiver;
static mb::Timeline timelines[2];
static int playing = -1;  // index into timelines, -1 = dark
static uint32_t startMs = 0;
static uint8_t playingKey[31];
static int playingKeyLen = 0;
static mb::RGB8 shown[5];
static bool shownValid = false;

static void pushFrame(const mb::RGB8 band[5]) {
    if (shownValid && !memcmp(shown, band, sizeof(shown))) return;
    memcpy(shown, band, sizeof(shown));
    shownValid = true;
    mb::mapFrame(band, S.strip, rgbBuf);
    for (int i = 0; i < S.strip.count; i++) strip->setPixelColor(i, rgbBuf[3 * i], rgbBuf[3 * i + 1], rgbBuf[3 * i + 2]);
    strip->show();
}

static void dark() {
    static const mb::RGB8 off[5] = {};
    pushFrame(off);
}

static void printHex(const uint8_t* b, int n) {
    for (int i = 0; i < n; i++) Serial.printf("%02X", b[i]);
}

/// Start an effect body; key identifies the packet it came in (for the repeat rule).
static bool startEffect(const uint8_t* body, int len, const uint8_t* key, int keyLen) {
    const int slot = playing == 0 ? 1 : 0;
    const uint32_t t0 = micros();
    if (!mb::render(body, len, &timelines[slot])) {
        if (S.log) Serial.println("  the band ignores this effect body");
        return false;
    }
    playing = slot;
    startMs = millis();
    memcpy(playingKey, key, keyLen);
    playingKeyLen = keyLen;
    if (S.log)
        Serial.printf("  playing: %d ms total (rendered in %lu us)\n", timelines[slot].totalMs(),
                      (unsigned long)(micros() - t0));
    return true;
}

static void handleHeard(const Heard& h) {
    const bool same = playing >= 0 && playingKeyLen == h.len && !memcmp(playingKey, h.data, h.len);
    if (same) return;  // the effect already playing keeps going
    mb::Received r = receiver.take(h.data, h.len, h.rssi, millis());
    if (r.kind != mb::Received::Effect) return;
    if (S.log) {
        Serial.print("heard ");
        printHex(h.data, h.len);
        Serial.printf(" at %d dBm (needs %d)\n", h.rssi, r.gateDbm);
    }
    startEffect(r.body, r.bodyLen, h.data, h.len);
}

static void servicePlayback() {
    if (playing < 0) return;
    mb::RGB8 leds[5];
    bool ended = false;
    timelines[playing].ledsAt((int)(millis() - startMs), leds, &ended);
    if (ended) {
        playing = -1;
        playingKeyLen = 0;
        dark();
        return;
    }
    pushFrame(leds);
}

// ------------------------------------------------------------------------------------------------
// Serial console

static void showSettings() {
    Serial.printf("MagicBand strip %s\n", MB_FIRMWARE_VERSION);
    Serial.printf("  leds %d   pin GPIO%d   colour %s\n", S.strip.count, S.pin, S.colourOrder);
    Serial.printf("  bright %d   ma %d   green %s\n", S.strip.brightness, S.strip.budgetMa,
                  S.strip.trueGreen ? "true" : "band");
    Serial.print("  order");
    for (int i = 0; i < S.strip.orderLen; i++) Serial.printf(" %d", S.strip.order[i]);
    Serial.printf("\n  gate %s   rssi-offset %d   log %s\n", S.gate ? "on" : "off", S.rssiOffset, S.log ? "on" : "off");
}

static void help() {
    Serial.println(
        "Commands (settings are saved at once):\n"
        "  show                 current settings\n"
        "  leds N               LEDs on the strip (restarts)\n"
        "  pin N                data GPIO (D0=1 D1=2 D2=3 D3=4 D4=5 D5=6 D6=43 D7=44 D8=7 D9=8 D10=9) (restarts)\n"
        "  colour grb|rgb|brg|bgr|rbg|gbr|grbw|rgbw   strip colour order (restarts)\n"
        "  bright 0-255         overall brightness\n"
        "  ma N                 current budget in mA, 0 = no limit\n"
        "  order 0 1 2 3 4      band LED for each equal segment (0 centre, 1-4 corners), up to 16\n"
        "  green true|band      true = colours as meant (default), band = the band's raw drive values\n"
        "  gate on|off          honour the packet's range gate\n"
        "  rssi-offset N        dB added to the measured signal before the gate\n"
        "  log on|off           print what is heard\n"
        "  play HEX             play an E9 effect body, e.g. play 002E0EF5B0\n"
        "  stop                 go dark\n"
        "  reboot");
}

static void command(char* line) {
    char* cmd = strtok(line, " \t");
    if (!cmd) return;
    char* arg = strtok(nullptr, " \t");
    bool restart = false;
    if (!strcmp(cmd, "help") || !strcmp(cmd, "?")) {
        help();
        return;
    } else if (!strcmp(cmd, "show")) {
    } else if (!strcmp(cmd, "leds") && arg) {
        int n = atoi(arg);
        if (n < 1 || n > 10000) {
            Serial.println("leds: 1 to 10000");
            return;
        }
        S.strip.count = n;
        restart = true;
    } else if (!strcmp(cmd, "pin") && arg) {
        S.pin = atoi(arg);
        restart = true;
    } else if (!strcmp(cmd, "colour") && arg) {
        strncpy(S.colourOrder, arg, sizeof(S.colourOrder) - 1);
        S.colourOrder[sizeof(S.colourOrder) - 1] = 0;
        restart = true;
    } else if (!strcmp(cmd, "bright") && arg) {
        int v = atoi(arg);
        S.strip.brightness = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
    } else if (!strcmp(cmd, "ma") && arg) {
        S.strip.budgetMa = atoi(arg) < 0 ? 0 : atoi(arg);
    } else if (!strcmp(cmd, "order") && arg) {
        int n = 0;
        for (char* a = arg; a && n < 16; a = strtok(nullptr, " \t")) {
            int v = atoi(a);
            if (v < 0 || v > 4) {
                Serial.println("order: band LEDs are 0 to 4");
                return;
            }
            S.strip.order[n++] = (uint8_t)v;
        }
        S.strip.orderLen = n;
    } else if (!strcmp(cmd, "green") && arg) {
        S.strip.trueGreen = strcmp(arg, "band") != 0;
    } else if (!strcmp(cmd, "gate") && arg) {
        S.gate = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "rssi-offset") && arg) {
        S.rssiOffset = atoi(arg);
    } else if (!strcmp(cmd, "log") && arg) {
        S.log = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "play") && arg) {
        uint8_t body[32];
        int n = mb::detail::parseHex(arg, body, sizeof(body));
        if (n < 3 || n > (int)sizeof(body)) {
            Serial.println("play: give the E9 body in hex (header byte, timing byte, program)");
            return;
        }
        playing = -1;
        startEffect(body, n, body, n > 31 ? 31 : n);
        return;
    } else if (!strcmp(cmd, "stop")) {
        playing = -1;
        playingKeyLen = 0;
        dark();
        return;
    } else if (!strcmp(cmd, "reboot")) {
        ESP.restart();
    } else {
        Serial.println("unknown command, type help");
        return;
    }
    receiver.honourGate = S.gate;
    receiver.rssiOffsetDb = S.rssiOffset;
    saveSettings();
    shownValid = false;
    showSettings();
    if (restart) {
        Serial.println("restarting to apply");
        delay(200);
        ESP.restart();
    }
}

static void serviceSerial() {
    static char line[160];
    static int n = 0;
    while (Serial.available()) {
        const int c = Serial.read();
        if (c == '\r' || c == '\n') {
            if (n > 0) {
                line[n] = 0;
                command(line);
                n = 0;
            }
        } else if (n < (int)sizeof(line) - 1) {
            line[n++] = (char)c;
        }
    }
}

// ------------------------------------------------------------------------------------------------

void setup() {
    Serial.begin(115200);
    loadSettings();
    receiver.honourGate = S.gate;
    receiver.rssiOffsetDb = S.rssiOffset;

    rgbBuf = (uint8_t*)malloc((size_t)S.strip.count * 3);
    strip = new Adafruit_NeoPixel(S.strip.count, S.pin, neoType(S.colourOrder));
    strip->begin();
    strip->clear();
    strip->show();
    if (!rgbBuf || strip->numPixels() != (uint16_t)S.strip.count) {
        Serial.println("not enough memory for that many LEDs; falling back to 60");
        S.strip.count = 60;
        free(rgbBuf);
        rgbBuf = (uint8_t*)malloc(60 * 3);
        strip->updateLength(60);
    }

    heardQ = xQueueCreate(16, sizeof(Heard));
    NimBLEDevice::init("");
    startScan();

    delay(300);
    showSettings();
    Serial.println("Listening for MagicBand+ effects. Type help for settings.");
}

void loop() {
    Heard h;
    while (xQueueReceive(heardQ, &h, 0) == pdTRUE) handleHeard(h);
    servicePlayback();
    serviceSerial();

    static uint32_t lastCheck = 0;
    if (millis() - lastCheck > 2000) {
        lastCheck = millis();
        if (!NimBLEDevice::getScan()->isScanning()) startScan();
    }
    delay(1);
}
