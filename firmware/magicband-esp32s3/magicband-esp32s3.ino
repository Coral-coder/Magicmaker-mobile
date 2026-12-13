// MagicBand on a strip: a Seeed Studio XIAO ESP32-S3 that listens for MagicBand+ broadcasts like a
// band does and plays the band's own light animation on an addressable LED strip.
//
// The light engine (band_engine.h) is a C++ port of the app's BandEngine, the behavioural rebuild
// of the band firmware 61.gbl, and gives the band's exact frames (checked on 8,241 effects). The
// receive rules (band_receive.h) are the band's: Disney company id, 5-bit record lengths, the 5 s
// repeat guard and the CC signal gate. strip_map.h spreads the five band LEDs over the strip.
//
// Settings live in flash. They are changed from the Magic Maker app (Settings > LED strip) over
// Bluetooth, or over USB serial (115200 baud, type "help"); both take the same commands.
//
// Sleep (README): "off" listens all the time. "button", "timed" and "nrf" put the S3 in deep sleep
// after a quiet spell and wake it on a pin (a button, or the nRF52840 wake board that does the
// low-power listening), on a timer, or both. The nRF board also passes the packet that woke it
// over a UART line, so the first effect is not lost while the S3 starts.
//
// Libraries: NimBLE-Arduino 1.4.3, Adafruit NeoPixel. Core: esp32 2.0.17.

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <Adafruit_NeoPixel.h>
#include <Preferences.h>
#include <esp_sleep.h>
#include <driver/rtc_io.h>
#include <driver/gpio.h>

#include "band_engine.h"
#include "band_receive.h"
#include "strip_map.h"
#include "heard.h"
#include "settings_ble.h"
#include "looks.h"

#define MB_FIRMWARE_VERSION "1.3.0"

// ------------------------------------------------------------------------------------------------
// Settings

enum SleepMode : uint8_t { SLEEP_OFF = 0, SLEEP_BUTTON = 1, SLEEP_TIMED = 2, SLEEP_NRF = 3 };
static const char* const SLEEP_NAMES[] = {"off", "button", "timed", "nrf"};

struct Settings {
    mb::StripSettings strip;
    int pin = 1;                 // GPIO1 = pin D0 on the XIAO ESP32-S3
    char colourOrder[5] = "grb"; // WS2812B order; "grbw" for RGBW strips such as SK6812
    int rssiOffset = 0;
    bool gate = true;
    bool log = true;
    char name[13] = "MagicStrip";
    uint8_t sleep = SLEEP_OFF;
    int idleS = 60;              // awake this long after the last effect, link or command
    int everyS = 10;             // timed: wake this often
    int listenS = 2;             // timed: listen this long after a timer wake
    int wakePin = -1;            // button / nRF wake line (RTC GPIO 1-9 on the XIAO header)
    bool wakeHigh = true;        // wake when the pin goes high (nRF board) or low (button to GND)
    int powerPin = -1;           // strip power switch, -1 = none
    bool powerOnHigh = true;     // level that turns the strip on
    int uartPin = -1;            // RX of the line from the nRF board, -1 = none
    int buttonPin = 4;           // GPIO4 = pin D3: button to GND (internal pull-up), -1 = none
    int holdMs = 700;            // press this long = transmit; shorter = next look
};
static Settings S;
static Preferences prefs;
// What the strip shows when nothing is being received (saved), and what it shows right now (the
// button and "transmit" send this one).
static mb::Look defaultLook;
static mb::Look shownLook;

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

static bool validColourOrder(const char* o) {
    static const char* const ok[] = {"grb", "rgb", "brg", "bgr", "rbg", "gbr", "grbw", "rgbw"};
    for (const char* k : ok)
        if (!strcmp(o, k)) return true;
    return false;
}

/// GPIOs on the XIAO ESP32-S3 header: D0-D5 = 1-6, D6 = 43, D7 = 44, D8-D10 = 7-9.
static bool headerPin(int g) { return (g >= 1 && g <= 9) || g == 43 || g == 44; }
/// Pins that can wake the S3 from deep sleep (RTC GPIO) and are on the header: D0-D5, D8-D10.
static bool wakeCapable(int g) { return g >= 1 && g <= 9; }

static void loadSettings() {
    prefs.begin("mbstrip", true);
    S.strip.count = prefs.getInt("count", S.strip.count);
    S.strip.brightness = prefs.getUChar("bright", S.strip.brightness);
    S.strip.budgetMa = prefs.getInt("ma", S.strip.budgetMa);
    S.strip.trueGreen = prefs.getBool("green", S.strip.trueGreen);
    S.strip.split = prefs.getInt("split", S.strip.split);
    S.strip.flip = prefs.getBool("flip", S.strip.flip);
    size_t n = prefs.getBytes("order", S.strip.order, sizeof(S.strip.order));
    if (n >= 1 && n <= sizeof(S.strip.order)) S.strip.orderLen = (int)n;
    S.pin = prefs.getInt("pin", S.pin);
    String o = prefs.getString("colour", S.colourOrder);
    strncpy(S.colourOrder, o.c_str(), sizeof(S.colourOrder) - 1);
    S.rssiOffset = prefs.getInt("rssiofs", S.rssiOffset);
    S.gate = prefs.getBool("gate", S.gate);
    S.log = prefs.getBool("log", S.log);
    String nm = prefs.getString("name", S.name);
    strncpy(S.name, nm.c_str(), sizeof(S.name) - 1);
    S.sleep = prefs.getUChar("sleep", S.sleep);
    S.idleS = prefs.getInt("idle", S.idleS);
    S.everyS = prefs.getInt("every", S.everyS);
    S.listenS = prefs.getInt("listen", S.listenS);
    S.wakePin = prefs.getInt("wake", S.wakePin);
    S.wakeHigh = prefs.getBool("wakehigh", S.wakeHigh);
    S.powerPin = prefs.getInt("power", S.powerPin);
    S.powerOnHigh = prefs.getBool("powerhigh", S.powerOnHigh);
    S.uartPin = prefs.getInt("uart", S.uartPin);
    S.buttonPin = prefs.getInt("button", S.buttonPin);
    S.holdMs = prefs.getInt("hold", S.holdMs);
    {
        uint8_t b[31];
        const size_t n = prefs.isKey("deflook") ? prefs.getBytes("deflook", b, sizeof(b)) : 0;
        defaultLook = n ? mb::classify(b, (int)n) : mb::Look();
    }
    prefs.end();
    // A button on a pin another job already uses (settings from an older firmware) is dropped.
    if (S.buttonPin == S.pin || S.buttonPin == S.wakePin || S.buttonPin == S.powerPin || S.buttonPin == S.uartPin)
        S.buttonPin = -1;
    if (S.holdMs < 300 || S.holdMs > 3000) S.holdMs = 700;
    if (S.strip.count < 1) S.strip.count = 1;
    if (S.strip.split < 0 || S.strip.split >= S.strip.count) S.strip.split = 0;
    for (int i = 0; i < S.strip.orderLen; i++) S.strip.order[i] %= 5;
    if (S.sleep > SLEEP_NRF) S.sleep = SLEEP_OFF;
    if (!validColourOrder(S.colourOrder)) strcpy(S.colourOrder, "grb");
}

static void saveSettings() {
    prefs.begin("mbstrip", false);
    prefs.putInt("count", S.strip.count);
    prefs.putUChar("bright", S.strip.brightness);
    prefs.putInt("ma", S.strip.budgetMa);
    prefs.putBool("green", S.strip.trueGreen);
    prefs.putInt("split", S.strip.split);
    prefs.putBool("flip", S.strip.flip);
    prefs.putBytes("order", S.strip.order, S.strip.orderLen);
    prefs.putInt("pin", S.pin);
    prefs.putString("colour", S.colourOrder);
    prefs.putInt("rssiofs", S.rssiOffset);
    prefs.putBool("gate", S.gate);
    prefs.putBool("log", S.log);
    prefs.putString("name", S.name);
    prefs.putUChar("sleep", S.sleep);
    prefs.putInt("idle", S.idleS);
    prefs.putInt("every", S.everyS);
    prefs.putInt("listen", S.listenS);
    prefs.putInt("wake", S.wakePin);
    prefs.putBool("wakehigh", S.wakeHigh);
    prefs.putInt("power", S.powerPin);
    prefs.putBool("powerhigh", S.powerOnHigh);
    prefs.putInt("uart", S.uartPin);
    prefs.putInt("button", S.buttonPin);
    prefs.putInt("hold", S.holdMs);
    if (defaultLook.kind != mb::Look::NONE)
        prefs.putBytes("deflook", defaultLook.pkt, defaultLook.len);
    else if (prefs.isKey("deflook"))
        prefs.remove("deflook");
    prefs.end();
}

// ------------------------------------------------------------------------------------------------
// Activity and wake bookkeeping

static esp_sleep_wakeup_cause_t wakeCause = ESP_SLEEP_WAKEUP_UNDEFINED;
static uint32_t lastActivityMs = 0;
static bool activitySinceBoot = false;  // anything beyond the wake itself (timed mode listens briefly)

static void noteActivity() {
    lastActivityMs = millis();
    activitySinceBoot = true;
}

static const char* wakeCauseText() {
    switch (wakeCause) {
        case ESP_SLEEP_WAKEUP_EXT1: return "pin";
        case ESP_SLEEP_WAKEUP_TIMER: return "timer";
        default: return "power-on";
    }
}

static void configureWakePin() {
    if (S.wakePin >= 0) pinMode(S.wakePin, S.wakeHigh ? INPUT_PULLDOWN : INPUT_PULLUP);
}

// ------------------------------------------------------------------------------------------------
// Bluetooth: every Disney advertisement goes through a queue to loop(); app commands too

static QueueHandle_t heardQ;
static QueueHandle_t cmdQ;
static NimBLEServer* server = nullptr;
static NimBLECharacteristic* replyChr = nullptr;
static volatile bool linkChanged = false;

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
    scan->setWindow(80);  // 80% of the time: leaves the radio room to advertise the settings service
    scan->setDuplicateFilter(false);
    scan->setMaxResults(0);  // report only, keep nothing
    scan->start(0, scanEnded, false);  // 0 = scan forever
}

static size_t settingsText(char* buf, size_t cap);

/// The strip's normal advertising: its settings service (how the app finds it), name in the scan
/// response, the stack's default interval.
static void advertiseSettings() {
    NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
    adv->stop();
    NimBLEAdvertisementData ad;
    NimBLEAdvertisementData scan;
    ad.setFlags(0x06);
    ad.setCompleteServices(NimBLEUUID(STRIP_SERVICE_UUID));
    scan.setName(S.name);
    adv->setAdvertisementType(BLE_GAP_CONN_MODE_UND);
    adv->setAdvertisementData(ad);
    adv->setScanResponseData(scan);
    adv->setScanResponse(true);
    adv->setMinInterval(0);  // 0 = the stack's default
    adv->setMaxInterval(0);
    adv->start();
}

/// One over-the-air packet (manufacturer data, company id first) as the advert, at the
/// transmitter firmware's burst interval (20-30 ms). Connectable, as the transmitter's beacon is.
static void advertisePacket(const uint8_t* b, int n) {
    NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
    adv->stop();
    NimBLEAdvertisementData ad;
    NimBLEAdvertisementData scan;
    ad.setManufacturerData(std::string((const char*)b, (size_t)n));
    adv->setAdvertisementType(BLE_GAP_CONN_MODE_UND);
    adv->setAdvertisementData(ad);
    adv->setScanResponseData(scan);
    adv->setScanResponse(false);
    adv->setMinInterval(0x20);
    adv->setMaxInterval(0x30);
    adv->start();
}

class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer*) override { linkChanged = true; }
    void onDisconnect(NimBLEServer*) override { linkChanged = true; }
};

class SettingsReadCallbacks : public NimBLECharacteristicCallbacks {
    void onRead(NimBLECharacteristic* c) override {
        static char buf[512];
        const size_t n = settingsText(buf, sizeof(buf));
        c->setValue((const uint8_t*)buf, n);
    }
};

class CommandWriteCallbacks : public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* c) override {
        const NimBLEAttValue v = c->getValue();
        CmdLine line;
        size_t n = v.length() < sizeof(line.text) - 1 ? v.length() : sizeof(line.text) - 1;
        memcpy(line.text, v.data(), n);
        line.text[n] = 0;
        xQueueSend(cmdQ, &line, 0);
    }
};

static void startSettingsService() {
    server = NimBLEDevice::createServer();
    server->setCallbacks(new ServerCallbacks());
    server->advertiseOnDisconnect(true);
    NimBLEService* svc = server->createService(STRIP_SERVICE_UUID);
    NimBLECharacteristic* settings = svc->createCharacteristic(STRIP_SETTINGS_UUID, NIMBLE_PROPERTY::READ);
    settings->setCallbacks(new SettingsReadCallbacks());
    NimBLECharacteristic* cmd = svc->createCharacteristic(STRIP_COMMAND_UUID, NIMBLE_PROPERTY::WRITE);
    cmd->setCallbacks(new CommandWriteCallbacks());
    replyChr = svc->createCharacteristic(STRIP_REPLY_UUID, NIMBLE_PROPERTY::NOTIFY);
    svc->start();
    advertiseSettings();
}

static void sendReply(const char* text) {
    if (!replyChr || !server || server->getConnectedCount() == 0) return;
    size_t n = strlen(text);
    if (n > 180) n = 180;
    replyChr->setValue((const uint8_t*)text, n);
    replyChr->notify();
}

// ------------------------------------------------------------------------------------------------
// Strip power

static void stripPower(bool on) {
    if (S.powerPin < 0) return;
    gpio_hold_dis((gpio_num_t)S.powerPin);
    pinMode(S.powerPin, OUTPUT);
    digitalWrite(S.powerPin, (on == S.powerOnHigh) ? HIGH : LOW);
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

static void printHex(Print& out, const uint8_t* b, int n) {
    for (int i = 0; i < n; i++) out.printf("%02X", b[i]);
}

/// Start an effect body; key identifies the packet it came in (for the repeat rule).
static bool showingDefault = false;  // the effect playing is the default look
static bool heldDark = false;        // "stop": stay dark, default included, until something new

static bool startEffect(const uint8_t* body, int len, const uint8_t* key, int keyLen, Print& out,
                        bool activity = true) {
    const int slot = playing == 0 ? 1 : 0;
    const uint32_t t0 = micros();
    if (!mb::render(body, len, &timelines[slot])) {
        out.println("the band ignores this effect body");
        return false;
    }
    playing = slot;
    startMs = millis();
    memcpy(playingKey, key, keyLen);
    playingKeyLen = keyLen;
    if (activity) noteActivity();
    if (S.log)
        Serial.printf("  playing: %d ms total (rendered in %lu us)\n", timelines[slot].totalMs(),
                      (unsigned long)(micros() - t0));
    return true;
}

static bool showLook(const mb::Look& l, bool asDefault, Print& out);

static void handleHeard(const Heard& h) {
    const bool same = playing >= 0 && playingKeyLen == h.len && !memcmp(playingKey, h.data, h.len);
    if (same) return;  // the effect already playing keeps going
    mb::Received r = receiver.take(h.data, h.len, h.rssi, millis());
    if (r.kind != mb::Received::Effect) {
        // A Starlight wand colour: shown as its solid, as the button's cycle shows it.
        const mb::Look l = mb::classify(h.data, h.len);
        if (l.kind != mb::Look::STARLIGHT) return;
        if (S.log) {
            Serial.print("heard wand ");
            printHex(Serial, h.data, h.len);
            Serial.printf(" at %d dBm\n", h.rssi);
        }
        showLook(l, false, Serial);
        return;
    }
    if (S.log) {
        Serial.print("heard ");
        printHex(Serial, h.data, h.len);
        Serial.printf(" at %d dBm (needs %d)\n", h.rssi, r.gateDbm);
    }
    if (startEffect(r.body, r.bodyLen, h.data, h.len, Serial)) {
        shownLook = mb::classify(h.data, h.len);
        showingDefault = false;
        heldDark = false;
    }
}

/// Shows a look: plays its effect, or its wand colour as a solid. asDefault: the default look,
/// which repeats and does not keep the strip from sleeping.
static bool showLook(const mb::Look& l, bool asDefault, Print& out) {
    uint8_t body[32];
    const int n = mb::displayBody(l, body);
    if (n <= 0) return false;
    if (!startEffect(body, n, l.pkt, l.len, out, !asDefault)) return false;
    shownLook = l;
    showingDefault = asDefault;
    heldDark = false;
    return true;
}

static void servicePlayback() {
    if (playing < 0) {
        // Dark with a default look set (at start, after a blink): show the default.
        if (!heldDark && defaultLook.kind != mb::Look::NONE) showLook(defaultLook, true, Serial);
        return;
    }
    mb::RGB8 leds[5];
    bool ended = false;
    timelines[playing].ledsAt((int)(millis() - startMs), leds, &ended);
    if (ended) {
        const bool wasDefault = showingDefault;
        playing = -1;
        playingKeyLen = 0;
        showingDefault = false;
        if (!wasDefault) noteActivity();  // the idle time counts from the end of the effect
        // Nothing else playing: back to the default look, if there is one.
        if (!heldDark && defaultLook.kind != mb::Look::NONE && showLook(defaultLook, true, Serial)) return;
        dark();
        return;
    }
    pushFrame(leds);
}

/// Three short white flashes at low brightness, to tell which strip is which.
static void blink() {
    playing = -1;
    playingKeyLen = 0;
    for (int k = 0; k < 3; k++) {
        for (int i = 0; i < S.strip.count; i++) strip->setPixelColor(i, 40, 40, 40);
        strip->show();
        delay(150);
        strip->clear();
        strip->show();
        delay(150);
    }
    shownValid = false;
    dark();
}

// ------------------------------------------------------------------------------------------------
// Transmit: only on the button held or the app's "transmit", never in answer to a packet (the strip
// does not answer interrogation pings or anything else).

static uint8_t txPhase = 0;  // 0 idle, 1 wake ping, 2 the look's packet
static uint32_t txStartMs = 0, txLenMs = 0;
static mb::Look txLook;

static bool startTransmit(const mb::Look& l, Print& out) {
    if (l.kind == mb::Look::NONE) {
        out.println("nothing to transmit: nothing shown yet");
        return false;
    }
    txLook = l;
    txStartMs = millis();
    if (mb::wantsWake(l)) {
        advertisePacket(mb::kWakePing, sizeof(mb::kWakePing));
        txPhase = 1;
        txLenMs = mb::kWakeMs;
    } else {
        advertisePacket(l.pkt, l.len);
        txPhase = 2;
        txLenMs = mb::burstMs(l);
    }
    noteActivity();
    if (S.log) {
        Serial.print("transmitting ");
        for (int i = 0; i < l.len; i++) Serial.printf("%02X", l.pkt[i]);
        Serial.println();
    }
    return true;
}

static void serviceTransmit() {
    if (!txPhase || millis() - txStartMs < txLenMs) return;
    if (txPhase == 1) {
        advertisePacket(txLook.pkt, txLook.len);
        txPhase = 2;
        txStartMs = millis();
        txLenMs = mb::burstMs(txLook);
        return;
    }
    txPhase = 0;
    advertiseSettings();
    noteActivity();
}

// Button cycle: a short press shows the next look and makes it the default (saved a few seconds
// after the last press, to spare the flash); a press held for S.holdMs transmits what is showing.
static int cycleIndex = -1;
static uint32_t defaultSaveAt = 0;

static void stepCycle(int dir, Print& out) {
    if (cycleIndex < 0) {
        // Start from the look shown, if it is one of the cycle's.
        for (int i = 0; i < mb::kCycleCount && cycleIndex < 0; i++) {
            mb::Look c = mb::cycleLook(i);
            if (c.len == shownLook.len && !memcmp(c.pkt, shownLook.pkt, c.len)) cycleIndex = i;
        }
        if (cycleIndex < 0) cycleIndex = dir > 0 ? -1 : 0;
    }
    cycleIndex = ((cycleIndex + dir) % mb::kCycleCount + mb::kCycleCount) % mb::kCycleCount;
    char name[24];
    const mb::Look l = mb::cycleLook(cycleIndex, name, sizeof(name));
    defaultLook = l;
    showLook(l, true, out);
    noteActivity();
    defaultSaveAt = millis() + 3000;
    if (defaultSaveAt == 0) defaultSaveAt = 1;
    if (S.log) Serial.printf("look %d/%d: %s\n", cycleIndex + 1, mb::kCycleCount, name);
}

static void serviceButton() {
    if (S.buttonPin < 0) return;
    static bool lastRaw = false, down = false, holdFired = false;
    static uint32_t changedAt = 0, downAt = 0;
    const uint32_t now = millis();
    const bool raw = digitalRead(S.buttonPin) == LOW;  // to GND, internal pull-up
    if (raw != lastRaw) {
        lastRaw = raw;
        changedAt = now;
    }
    if (now - changedAt < 30) return;  // debounce
    if (raw != down) {
        down = raw;
        if (down) {
            downAt = now;
            holdFired = false;
            noteActivity();
        } else if (!holdFired) {
            stepCycle(1, Serial);
        }
    }
    if (down && !holdFired && now - downAt >= (uint32_t)S.holdMs) {
        holdFired = true;
        startTransmit(shownLook, Serial);
    }
}

static void saveSettings();

static void serviceDefaultSave() {
    if (defaultSaveAt && (int32_t)(millis() - defaultSaveAt) >= 0) {
        defaultSaveAt = 0;
        saveSettings();
    }
}

// ------------------------------------------------------------------------------------------------
// Settings text (the app reads it; "show" prints it)

static void lookHex(const mb::Look& l, char* out) {
    static const char d[] = "0123456789ABCDEF";
    if (l.kind == mb::Look::NONE) {
        strcpy(out, "none");
        return;
    }
    for (int i = 0; i < l.len; i++) {
        out[2 * i] = d[l.pkt[i] >> 4];
        out[2 * i + 1] = d[l.pkt[i] & 15];
    }
    out[2 * l.len] = 0;
}

static size_t settingsText(char* buf, size_t cap) {
    char order[64];
    char defHex[64], showHex[64];
    lookHex(defaultLook, defHex);
    lookHex(shownLook, showHex);
    int o = 0;
    for (int i = 0; i < S.strip.orderLen && o < (int)sizeof(order) - 3; i++)
        o += snprintf(order + o, sizeof(order) - o, i ? ",%d" : "%d", S.strip.order[i]);
    order[o] = 0;
    int n = snprintf(buf, cap,
                     "v=%s\nname=%s\nleds=%d\npin=%d\ncolour=%s\nbright=%d\nma=%d\ngreen=%s\norder=%s\n"
                     "gate=%s\nrssi=%d\nlog=%s\nsleep=%s\nidle=%d\nevery=%d\nlisten=%d\nwake=%d\n"
                     "wakelevel=%s\npower=%d\npoweron=%s\nuart=%d\nbutton=%d\nhold=%d\ndefault=%s\n"
                     "showing=%s\nwoke=%s\nup=%lu\nsplit=%d\nflip=%s\n",
                     MB_FIRMWARE_VERSION, S.name, S.strip.count, S.pin, S.colourOrder, S.strip.brightness,
                     S.strip.budgetMa, S.strip.trueGreen ? "true" : "band", order, S.gate ? "on" : "off",
                     S.rssiOffset, S.log ? "on" : "off", SLEEP_NAMES[S.sleep], S.idleS, S.everyS, S.listenS,
                     S.wakePin, S.wakeHigh ? "high" : "low", S.powerPin, S.powerOnHigh ? "high" : "low",
                     S.uartPin, S.buttonPin, S.holdMs, defHex, showHex, wakeCauseText(),
                     (unsigned long)(millis() / 1000), S.strip.split, S.strip.flip ? "on" : "off");
    if (n < 0) return 0;
    return (size_t)n < cap ? (size_t)n : cap - 1;
}

// ------------------------------------------------------------------------------------------------
// Commands (USB serial and the app)

static void help(Print& out) {
    out.println(
        "Commands (settings are saved at once):\n"
        "  show                 current settings\n"
        "  name TEXT            Bluetooth name, up to 12 characters (restarts)\n"
        "  leds N               LEDs on the strip (restarts)\n"
        "  split N              LEDs in the first section; the rest are the second (0 = one section)\n"
        "  flip on|off          the second section runs back the other way (folded strip)\n"
        "  pin N                data GPIO (D0=1 D1=2 D2=3 D3=4 D4=5 D5=6 D6=43 D7=44 D8=7 D9=8 D10=9) (restarts)\n"
        "  colour grb|rgb|brg|bgr|rbg|gbr|grbw|rgbw   strip colour order (restarts)\n"
        "  bright 0-255         overall brightness\n"
        "  ma N                 current budget in mA, 0 = no limit\n"
        "  order 0 1 2 3 4      band LED for each equal segment (0 centre, 1-4 corners), up to 16\n"
        "  green true|band      true = colours as meant (default), band = the band's raw drive values\n"
        "  gate on|off          honour the packet's range gate\n"
        "  rssi-offset N        dB added to the measured signal before the gate\n"
        "  log on|off           print what is heard\n"
        "  sleep off|button|timed|nrf   deep sleep when quiet (see README)\n"
        "  idle N               seconds awake after the last effect, link or command (10-3600)\n"
        "  every N              timed: wake every N seconds (5-3600)\n"
        "  listen N             timed: listen N seconds after a timer wake (1-60)\n"
        "  wake N|none          wake pin, GPIO 1-9 (D0-D5, D8-D10)\n"
        "  wake-level high|low  high for the nRF board, low for a button to GND\n"
        "  power N|none         strip power switch pin\n"
        "  power-on high|low    level that turns the strip on\n"
        "  uart N|none          RX pin of the line from the nRF board (restarts)\n"
        "  sleep-now            sleep at once (needs a sleep mode)\n"
        "  blink                flash the strip three times\n"
        "  play HEX             play an E9 effect body, e.g. play 002E0EF5B0\n"
        "  packet HEX           show a whole packet (band effect, Starlight or New Wand code), no gate\n"
        "  default HEX|none     look shown whenever nothing is received (a packet as above)\n"
        "  keep                 make what is showing the default\n"
        "  next / prev          next or previous look of the button cycle (becomes the default)\n"
        "  transmit             send what is showing over the air (as a held button does)\n"
        "  button N|none        button pin to GND: short press = next look, hold = transmit (restarts)\n"
        "  hold N               how long a press is held to transmit, 300-3000 ms\n"
        "  stop                 go dark\n"
        "  reboot");
}

static void showSettings(Print& out) {
    static char buf[512];
    settingsText(buf, sizeof(buf));
    out.print(buf);
}

/// Parses "none" or a number; false when it is neither.
static bool parsePin(const char* a, int* out) {
    if (!strcmp(a, "none") || !strcmp(a, "-1")) {
        *out = -1;
        return true;
    }
    char* end = nullptr;
    long v = strtol(a, &end, 10);
    if (!end || *end) return false;
    *out = (int)v;
    return true;
}

/// Whether another job already uses pin g (skip = the setting being changed).
static bool pinTaken(int g, const int* skip) {
    const int* used[] = {&S.pin, &S.wakePin, &S.powerPin, &S.uartPin, &S.buttonPin};
    for (const int* p : used)
        if (p != skip && *p == g) return true;
    return false;
}

static bool canSleep(Print& out);

static CmdResult command(char* line, Print& out) {
    char* cmd = strtok(line, " \t\r\n");
    if (!cmd) return CMD_DONE;
    char* arg = strtok(nullptr, " \t\r\n");
    CmdResult result = CMD_SAVED;
    if (!strcmp(cmd, "help") || !strcmp(cmd, "?")) {
        help(out);
        return CMD_DONE;
    } else if (!strcmp(cmd, "show")) {
        showSettings(out);
        return CMD_DONE;
    } else if (!strcmp(cmd, "name") && arg) {
        // The rest of the line, so a name can have spaces.
        char* rest = strtok(nullptr, "\r\n");
        char full[64];
        if (rest)
            snprintf(full, sizeof(full), "%s %s", arg, rest);
        else
            snprintf(full, sizeof(full), "%s", arg);
        if (strlen(full) > 12) {
            out.println("name: up to 12 characters");
            return CMD_BAD;
        }
        strcpy(S.name, full);
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "leds") && arg) {
        int n = atoi(arg);
        if (n < 1 || n > 10000) {
            out.println("leds: 1 to 10000");
            return CMD_BAD;
        }
        S.strip.count = n;
        if (S.strip.split >= n) S.strip.split = 0;
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "split") && arg) {
        int n = atoi(arg);
        if (n < 0 || n >= S.strip.count) {
            out.printf("split: 0 (one section) to %d, under the LED count\n", S.strip.count - 1);
            return CMD_BAD;
        }
        S.strip.split = n;
    } else if (!strcmp(cmd, "flip") && arg) {
        S.strip.flip = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "pin") && arg) {
        int g = atoi(arg);
        if (!headerPin(g)) {
            out.println("pin: a header pin, GPIO 1-9, 43 or 44");
            return CMD_BAD;
        }
        if (pinTaken(g, &S.pin)) {
            out.println("pin: that pin already has another job");
            return CMD_BAD;
        }
        S.pin = g;
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "colour") && arg) {
        if (!validColourOrder(arg)) {
            out.println("colour: grb, rgb, brg, bgr, rbg, gbr, grbw or rgbw");
            return CMD_BAD;
        }
        strcpy(S.colourOrder, arg);
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "bright") && arg) {
        int v = atoi(arg);
        S.strip.brightness = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
    } else if (!strcmp(cmd, "ma") && arg) {
        S.strip.budgetMa = atoi(arg) < 0 ? 0 : atoi(arg);
    } else if (!strcmp(cmd, "order") && arg) {
        uint8_t order[16];
        int n = 0;
        for (char* a = arg; a; a = strtok(nullptr, " \t,\r\n")) {
            int v = atoi(a);
            if (v < 0 || v > 4 || n >= 16) {
                out.println("order: up to 16 band LEDs, each 0 to 4");
                return CMD_BAD;
            }
            order[n++] = (uint8_t)v;
        }
        memcpy(S.strip.order, order, n);
        S.strip.orderLen = n;
    } else if (!strcmp(cmd, "green") && arg) {
        S.strip.trueGreen = strcmp(arg, "band") != 0;
    } else if (!strcmp(cmd, "gate") && arg) {
        S.gate = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "rssi-offset") && arg) {
        S.rssiOffset = atoi(arg);
    } else if (!strcmp(cmd, "log") && arg) {
        S.log = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "sleep") && arg) {
        int m = -1;
        for (int i = 0; i <= SLEEP_NRF; i++)
            if (!strcmp(arg, SLEEP_NAMES[i])) m = i;
        if (m < 0) {
            out.println("sleep: off, button, timed or nrf");
            return CMD_BAD;
        }
        S.sleep = (uint8_t)m;
        if (m == SLEEP_NRF) S.wakeHigh = true;
        if (m == SLEEP_BUTTON) S.wakeHigh = false;
        configureWakePin();
    } else if (!strcmp(cmd, "idle") && arg) {
        int v = atoi(arg);
        if (v < 10 || v > 3600) {
            out.println("idle: 10 to 3600 seconds");
            return CMD_BAD;
        }
        S.idleS = v;
    } else if (!strcmp(cmd, "every") && arg) {
        int v = atoi(arg);
        if (v < 5 || v > 3600) {
            out.println("every: 5 to 3600 seconds");
            return CMD_BAD;
        }
        S.everyS = v;
    } else if (!strcmp(cmd, "listen") && arg) {
        int v = atoi(arg);
        if (v < 1 || v > 60) {
            out.println("listen: 1 to 60 seconds");
            return CMD_BAD;
        }
        S.listenS = v;
    } else if (!strcmp(cmd, "wake") && arg) {
        int g;
        if (!parsePin(arg, &g) || (g != -1 && !wakeCapable(g))) {
            out.println("wake: none, or GPIO 1-9 (D0-D5, D8-D10); D6 and D7 cannot wake the chip");
            return CMD_BAD;
        }
        if (g != -1 && pinTaken(g, &S.wakePin)) {
            out.println("wake: that pin already has another job");
            return CMD_BAD;
        }
        if (S.wakePin >= 0 && S.wakePin != g) pinMode(S.wakePin, INPUT);
        S.wakePin = g;
        configureWakePin();
    } else if (!strcmp(cmd, "wake-level") && arg) {
        S.wakeHigh = strcmp(arg, "low") != 0;
        configureWakePin();
    } else if (!strcmp(cmd, "power") && arg) {
        int g;
        if (!parsePin(arg, &g) || (g != -1 && !headerPin(g))) {
            out.println("power: none, or a header pin, GPIO 1-9, 43 or 44");
            return CMD_BAD;
        }
        if (g != -1 && pinTaken(g, &S.powerPin)) {
            out.println("power: that pin already has another job");
            return CMD_BAD;
        }
        if (S.powerPin >= 0 && S.powerPin != g) {
            gpio_hold_dis((gpio_num_t)S.powerPin);
            pinMode(S.powerPin, INPUT);
        }
        S.powerPin = g;
        stripPower(true);
    } else if (!strcmp(cmd, "power-on") && arg) {
        S.powerOnHigh = strcmp(arg, "low") != 0;
        stripPower(true);
    } else if (!strcmp(cmd, "uart") && arg) {
        int g;
        if (!parsePin(arg, &g) || (g != -1 && !headerPin(g))) {
            out.println("uart: none, or a header pin, GPIO 1-9, 43 or 44");
            return CMD_BAD;
        }
        if (g != -1 && pinTaken(g, &S.uartPin)) {
            out.println("uart: that pin already has another job");
            return CMD_BAD;
        }
        S.uartPin = g;
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "sleep-now")) {
        if (!canSleep(out)) return CMD_BAD;
        return CMD_SLEEP;
    } else if (!strcmp(cmd, "blink")) {
        blink();
        return CMD_DONE;
    } else if (!strcmp(cmd, "play") && arg) {
        uint8_t body[32];
        int n = mb::detail::parseHex(arg, body, sizeof(body));
        if (n < 3 || n > (int)sizeof(body)) {
            out.println("play: give the E9 body in hex (header byte, timing byte, program)");
            return CMD_BAD;
        }
        playing = -1;
        if (!startEffect(body, n, body, n > 31 ? 31 : n, out)) return CMD_BAD;
        // As a packet, so a held button can send it: 83 01 E9 <len> <body>.
        if (n <= 27) {
            mb::Look l;
            l.kind = mb::Look::BAND;
            l.pkt[0] = 0x83;
            l.pkt[1] = 0x01;
            l.pkt[2] = 0xE9;
            l.pkt[3] = (uint8_t)n;
            memcpy(l.pkt + 4, body, n);
            l.len = (uint8_t)(n + 4);
            shownLook = l;
        }
        showingDefault = false;
        heldDark = false;
        return CMD_DONE;
    } else if (!strcmp(cmd, "packet") && arg) {
        // From the app: everything it sends goes here. A packet with no effect and no wand code (a
        // wake / interrogation ping, anything else) changes nothing.
        const mb::Look l = mb::classifyHex(arg);
        if (l.kind == mb::Look::NONE) return CMD_DONE;
        showLook(l, false, out);
        noteActivity();
        return CMD_DONE;
    } else if (!strcmp(cmd, "default") && arg) {
        if (!strcmp(arg, "none")) {
            defaultLook = mb::Look();
            if (showingDefault) {
                playing = -1;
                playingKeyLen = 0;
                showingDefault = false;
                dark();
            }
        } else {
            const mb::Look l = mb::classifyHex(arg);
            if (l.kind == mb::Look::NONE) {
                out.println("default: a band effect, Starlight or New Wand packet in hex, or none");
                return CMD_BAD;
            }
            defaultLook = l;
            if (playing < 0 || showingDefault) showLook(l, true, out);
        }
        cycleIndex = -1;
    } else if (!strcmp(cmd, "keep")) {
        if (shownLook.kind == mb::Look::NONE) {
            out.println("keep: nothing shown yet");
            return CMD_BAD;
        }
        defaultLook = shownLook;
        cycleIndex = -1;
    } else if (!strcmp(cmd, "next") || !strcmp(cmd, "prev")) {
        stepCycle(!strcmp(cmd, "next") ? 1 : -1, out);
        return CMD_DONE;
    } else if (!strcmp(cmd, "transmit")) {
        return startTransmit(shownLook, out) ? CMD_DONE : CMD_BAD;
    } else if (!strcmp(cmd, "button") && arg) {
        int g;
        if (!parsePin(arg, &g) || (g != -1 && !headerPin(g))) {
            out.println("button: none, or a header pin, GPIO 1-9, 43 or 44");
            return CMD_BAD;
        }
        if (g != -1 && pinTaken(g, &S.buttonPin)) {
            out.println("button: that pin already has another job");
            return CMD_BAD;
        }
        S.buttonPin = g;
        result = CMD_RESTART;
    } else if (!strcmp(cmd, "hold") && arg) {
        int v = atoi(arg);
        if (v < 300 || v > 3000) {
            out.println("hold: 300 to 3000 ms");
            return CMD_BAD;
        }
        S.holdMs = v;
    } else if (!strcmp(cmd, "stop")) {
        playing = -1;
        playingKeyLen = 0;
        showingDefault = false;
        heldDark = true;
        dark();
        return CMD_DONE;
    } else if (!strcmp(cmd, "reboot")) {
        return CMD_RESTART;
    } else {
        out.println("unknown command, type help");
        return CMD_BAD;
    }
    receiver.honourGate = S.gate;
    receiver.rssiOffsetDb = S.rssiOffset;
    saveSettings();
    shownValid = false;
    return result;
}

// ------------------------------------------------------------------------------------------------
// Sleep

/// Whether the settings let the chip sleep and wake again; says why not.
static bool canSleep(Print& out) {
    if (S.sleep == SLEEP_OFF) {
        out.println("sleep is off");
        return false;
    }
    if ((S.sleep == SLEEP_BUTTON || S.sleep == SLEEP_NRF) && S.wakePin < 0) {
        out.println("set a wake pin first");
        return false;
    }
    return true;
}

static bool wakePinActive() {
    if (S.wakePin < 0) return false;
    return digitalRead(S.wakePin) == (S.wakeHigh ? HIGH : LOW);
}

[[noreturn]] static void goToSleep() {
    Serial.println("sleeping");
    Serial.flush();
    playing = -1;
    strip->clear();
    strip->show();
    delay(5);
    // Data line low and held, so a switched-off strip is not fed through its data input.
    pinMode(S.pin, OUTPUT);
    digitalWrite(S.pin, LOW);
    gpio_hold_en((gpio_num_t)S.pin);
    if (S.powerPin >= 0) {
        stripPower(false);
        gpio_hold_en((gpio_num_t)S.powerPin);
    }
    gpio_deep_sleep_hold_en();

    esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);
    if (S.wakePin >= 0) {
        const gpio_num_t w = (gpio_num_t)S.wakePin;
        rtc_gpio_init(w);
        rtc_gpio_set_direction(w, RTC_GPIO_MODE_INPUT_ONLY);
        // An internal pull holds the idle level, so a button or an unpowered nRF board needs no
        // resistor.
        if (S.wakeHigh) {
            rtc_gpio_pullup_dis(w);
            rtc_gpio_pulldown_en(w);
        } else {
            rtc_gpio_pulldown_dis(w);
            rtc_gpio_pullup_en(w);
        }
        esp_sleep_pd_config(ESP_PD_DOMAIN_RTC_PERIPH, ESP_PD_OPTION_ON);  // keeps the pull on
        esp_sleep_enable_ext1_wakeup(1ULL << S.wakePin,
                                     S.wakeHigh ? ESP_EXT1_WAKEUP_ANY_HIGH : ESP_EXT1_WAKEUP_ALL_LOW);
    }
    if (S.sleep == SLEEP_TIMED) esp_sleep_enable_timer_wakeup((uint64_t)S.everyS * 1000000ULL);
    esp_deep_sleep_start();
    for (;;) {
    }
}

static void serviceSleep() {
    if (S.sleep == SLEEP_OFF) return;
    if (playing >= 0 && !showingDefault) return;
    if (txPhase) return;
    if (server && server->getConnectedCount() > 0) return;
    if ((S.sleep == SLEEP_BUTTON || S.sleep == SLEEP_NRF) && S.wakePin < 0) return;
    if (wakePinActive()) {
        lastActivityMs = millis();  // the nRF board still hears packets, or the button is held
        return;
    }
    const bool timerWake = wakeCause == ESP_SLEEP_WAKEUP_TIMER && !activitySinceBoot;
    const uint32_t awakeMs = (uint32_t)(timerWake ? S.listenS : S.idleS) * 1000UL;
    if (millis() - lastActivityMs < awakeMs) return;
    goToSleep();
}

// ------------------------------------------------------------------------------------------------
// Line from the nRF wake board: "P <rssi> <hex>" for a park packet, "A" for the app's wake call.

static HardwareSerial& nrfLine = Serial1;

static void handleNrfLine(char* line) {
    if (line[0] == 'A') {
        noteActivity();
        return;
    }
    if (line[0] != 'P') return;
    char* tok = strtok(line + 1, " \t");
    if (!tok) return;
    const int rssi = atoi(tok);
    char* hex = strtok(nullptr, " \t");
    if (!hex) return;
    Heard h;
    const int n = mb::detail::parseHex(hex, h.data, sizeof(h.data));
    if (n < 3 || n > (int)sizeof(h.data) || h.data[0] != 0x83 || h.data[1] != 0x01) return;
    h.len = (uint8_t)n;
    h.rssi = (int8_t)rssi;
    noteActivity();
    xQueueSend(heardQ, &h, 0);
}

static void serviceNrfLine() {
    if (S.uartPin < 0) return;
    static char line[96];
    static int n = 0;
    while (nrfLine.available()) {
        const int c = nrfLine.read();
        if (c == '\n' || c == '\r') {
            if (n > 0) {
                line[n] = 0;
                handleNrfLine(line);
                n = 0;
            }
        } else if (n < (int)sizeof(line) - 1) {
            line[n++] = (char)c;
        } else {
            n = 0;  // too long: drop it
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Command plumbing

/// Collects what a command prints, for the app's reply.
class TextSink : public Print {
public:
    char buf[200];
    size_t n = 0;
    TextSink() { buf[0] = 0; }
    size_t write(uint8_t c) override {
        if (n < sizeof(buf) - 1) buf[n++] = (char)c;
        buf[n] = 0;
        return 1;
    }
};

static void finishCommand(CmdResult r, Print& out) {
    if (r == CMD_SAVED && &out == &Serial) showSettings(out);
    if (r == CMD_RESTART) {
        out.println("restarting to apply");
        delay(300);
        ESP.restart();
    }
    if (r == CMD_SLEEP) {
        delay(300);
        goToSleep();
    }
}

static void serviceAppCommands() {
    CmdLine c;
    while (xQueueReceive(cmdQ, &c, 0) == pdTRUE) {
        noteActivity();
        if (S.log) Serial.printf("app: %s\n", c.text);
        TextSink sink;
        const CmdResult r = command(c.text, sink);
        // First line of what the command printed, or a plain answer.
        char* nl = strchr(sink.buf, '\n');
        if (nl) *nl = 0;
        if (nl && nl > sink.buf && nl[-1] == '\r') nl[-1] = 0;
        char reply[200];
        switch (r) {
            case CMD_BAD: snprintf(reply, sizeof(reply), "error: %s", sink.n ? sink.buf : "bad command"); break;
            case CMD_RESTART: snprintf(reply, sizeof(reply), "ok restarting"); break;
            case CMD_SLEEP: snprintf(reply, sizeof(reply), "ok sleeping"); break;
            default: snprintf(reply, sizeof(reply), "ok"); break;
        }
        sendReply(reply);
        finishCommand(r, Serial);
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
                noteActivity();
                finishCommand(command(line, Serial), Serial);
                n = 0;
            }
        } else if (n < (int)sizeof(line) - 1) {
            line[n++] = (char)c;
        }
    }
}

// ------------------------------------------------------------------------------------------------

void setup() {
    wakeCause = esp_sleep_get_wakeup_cause();
    Serial.begin(115200);
    loadSettings();
    receiver.honourGate = S.gate;
    receiver.rssiOffsetDb = S.rssiOffset;

    // Undo what sleep held, then power the strip.
    gpio_hold_dis((gpio_num_t)S.pin);
    if (S.wakePin >= 0) rtc_gpio_deinit((gpio_num_t)S.wakePin);
    stripPower(true);
    if (S.powerPin >= 0) delay(5);
    configureWakePin();
    if (S.buttonPin >= 0) pinMode(S.buttonPin, INPUT_PULLUP);

    heardQ = xQueueCreate(16, sizeof(Heard));
    cmdQ = xQueueCreate(4, sizeof(CmdLine));
    if (S.uartPin >= 0) nrfLine.begin(115200, SERIAL_8N1, S.uartPin, -1);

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

    NimBLEDevice::init(S.name);
    NimBLEDevice::setMTU(185);
    startSettingsService();
    startScan();
    lastActivityMs = millis();

    if (wakeCause == ESP_SLEEP_WAKEUP_UNDEFINED) {
        delay(300);
        showSettings(Serial);
        Serial.println("Listening for effects. Type help for settings.");
    }
}

void loop() {
    serviceNrfLine();
    Heard h;
    while (xQueueReceive(heardQ, &h, 0) == pdTRUE) handleHeard(h);
    servicePlayback();
    serviceButton();
    serviceTransmit();
    serviceDefaultSave();
    serviceAppCommands();
    serviceSerial();
    if (linkChanged) {
        linkChanged = false;
        noteActivity();
    }

    static uint32_t lastCheck = 0;
    if (millis() - lastCheck > 2000) {
        lastCheck = millis();
        if (!NimBLEDevice::getScan()->isScanning()) startScan();
        if (!txPhase && server && server->getConnectedCount() == 0 &&
            !NimBLEDevice::getAdvertising()->isAdvertising())
            advertiseSettings();
    }
    serviceSleep();
    delay(1);
}
