// MagicBand on a strip: an ESP32-S3 (4 MB flash or more) that listens for MagicBand+ broadcasts like
// a band does and plays the band's own light animation on an addressable LED strip.
//
// The light engine (band_engine.h) is a C++ port of the app's BandEngine, the behavioural rebuild
// of the band firmware 61.gbl, and gives the band's exact frames (checked on 8,241 effects). The
// receive rules (band_receive.h) are the band's: Disney company id, 5-bit record lengths, the 5 s
// repeat guard and the CC signal gate. strip_map.h spreads the five band LEDs over the strip.
//
// Settings live in flash. They are changed from the Magic Maker app (Settings > LED strip) over
// Bluetooth, or over USB serial (115200 baud, type "help"); both take the same commands.
//
// Sleep (README): "off" listens all the time. "listen" (2.1) keeps listening at low power: the
// chip light-sleeps between short scan windows and wakes for a packet, the app, the button or USB.
// It uses a 32.768 kHz crystal on XTAL_32K_P/N (GPIO15/16) when the board has one and the main
// crystal when it does not (checked at every start; "show" says which). "button", "timed" and "nrf"
// put the S3 in deep sleep after a quiet spell and wake it on a pin (a button, or the nRF52840 wake
// board that does the low-power listening), on a timer, or both. The nRF board also passes the
// packet that woke it over a UART line, so the first effect is not lost while the S3 starts.
//
// Heard patterns (2.1): with "learn on", the MagicBand show patterns it hears (heard_filter.h: show
// control, not noise) are kept in flash, up to 32, for the app to add to its library.
//
// Built with PlatformIO (platformio.ini): pioarduino, Arduino core 4 on ESP-IDF 6, its libraries
// rebuilt with power management and Bluetooth modem sleep on. Bluetooth is ESP-IDF's NimBLE host,
// called directly. Library: Adafruit NeoPixel.

#include <Arduino.h>
#include <Adafruit_NeoPixel.h>
#include <Preferences.h>
#include <esp_sleep.h>
#include <esp_pm.h>
#include <esp_bt.h>
#include <soc/rtc.h>
#include <driver/rtc_io.h>
#include <driver/gpio.h>
#if __has_include("esp32-hal-alloc-ble-mem.h")
// Tells the core this sketch uses Bluetooth, so it keeps the controller's memory.
#include "esp32-hal-alloc-ble-mem.h"
#endif
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

#include "band_engine.h"
#include "band_receive.h"
#include "strip_map.h"
#include "heard.h"
#include "settings_ble.h"
#include "looks.h"
#include "heard_store.h"

#define MB_FIRMWARE_VERSION "2.1.0"

// ------------------------------------------------------------------------------------------------
// Settings

enum SleepMode : uint8_t { SLEEP_OFF = 0, SLEEP_BUTTON = 1, SLEEP_TIMED = 2, SLEEP_NRF = 3, SLEEP_LISTEN = 4 };
static const char* const SLEEP_NAMES[] = {"off", "button", "timed", "nrf", "listen"};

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
    bool learn = false;          // keep the show patterns it hears (heard_store.h)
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
    S.learn = prefs.getBool("learn", S.learn);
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
    if (S.sleep > SLEEP_LISTEN) S.sleep = SLEEP_OFF;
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
    prefs.putBool("learn", S.learn);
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
static uint8_t txPhase = 0;  // transmit: 0 idle, 1 wake ping, 2 the look's packet

// Bluetooth: Espressif's NimBLE host, called directly (as Espressif's power_save example does), so
// the radio can sleep between scan windows in listen mode. Every Disney advertisement goes through
// a queue to loop(); app commands too. Every Bluetooth event wakes loop() (it waits for one when
// the strip is idle in listen mode).

static QueueHandle_t heardQ;
static QueueHandle_t cmdQ;
static TaskHandle_t loopTask = nullptr;
static volatile bool linkChanged = false;
static volatile bool bleSynced = false;
static uint8_t ownAddrType = 0;

static const int kMaxLinks = 4;
struct Link {
    uint16_t handle;
    bool notify;
};
static Link links[kMaxLinks];
static volatile int linkCount = 0;

static ble_uuid128_t svcUuid, settingsUuid, commandUuid, replyUuid;
static uint16_t replyValHandle = 0;

static void wakeLoop() {
    if (loopTask) xTaskNotifyGive(loopTask);
}

/// "3F040001-74B3-..." to NimBLE's form (the 16 bytes least significant first).
static void parseUuid128(const char* s, ble_uuid128_t* u) {
    uint8_t b[16];
    int n = 0;
    for (const char* p = s; *p && n < 32; p++) {
        int v;
        if (*p >= '0' && *p <= '9') v = *p - '0';
        else if (*p >= 'a' && *p <= 'f') v = *p - 'a' + 10;
        else if (*p >= 'A' && *p <= 'F') v = *p - 'A' + 10;
        else continue;
        if (n & 1) b[n / 2] = (uint8_t)(b[n / 2] << 4 | v);
        else b[n / 2] = (uint8_t)v;
        n++;
    }
    u->u.type = BLE_UUID_TYPE_128;
    for (int i = 0; i < 16; i++) u->value[i] = b[15 - i];
}

static void onDisc(const struct ble_gap_disc_desc& d) {
    // Manufacturer data (AD type 0xFF) that starts with the Disney company id 83 01.
    const uint8_t* p = d.data;
    int i = 0;
    while (i < d.length_data) {
        const int len = p[i];
        if (len == 0 || i + 1 + len > d.length_data) return;
        if (p[i + 1] == 0xFF && len >= 4 && p[i + 2] == 0x83 && p[i + 3] == 0x01) {
            Heard h;
            const int n = len - 1;
            h.len = (uint8_t)(n < (int)sizeof(h.data) ? n : (int)sizeof(h.data));
            memcpy(h.data, p + i + 2, h.len);
            h.rssi = d.rssi;
            xQueueSend(heardQ, &h, 0);
            wakeLoop();
            return;
        }
        i += 1 + len;
    }
}

static int gapEvent(struct ble_gap_event* e, void*) {
    switch (e->type) {
        case BLE_GAP_EVENT_DISC:
            onDisc(e->disc);
            return 0;
        case BLE_GAP_EVENT_CONNECT:
            if (e->connect.status == 0) {
                for (int i = 0; i < kMaxLinks; i++) {
                    if (links[i].handle == BLE_HS_CONN_HANDLE_NONE) {
                        links[i].handle = e->connect.conn_handle;
                        links[i].notify = false;
                        linkCount = linkCount + 1;
                        break;
                    }
                }
            }
            linkChanged = true;
            break;
        case BLE_GAP_EVENT_DISCONNECT:
            for (int i = 0; i < kMaxLinks; i++) {
                if (links[i].handle == e->disconnect.conn.conn_handle) {
                    links[i].handle = BLE_HS_CONN_HANDLE_NONE;
                    links[i].notify = false;
                    if (linkCount > 0) linkCount = linkCount - 1;
                }
            }
            linkChanged = true;
            break;
        case BLE_GAP_EVENT_SUBSCRIBE:
            if (e->subscribe.attr_handle == replyValHandle) {
                for (int i = 0; i < kMaxLinks; i++)
                    if (links[i].handle == e->subscribe.conn_handle) links[i].notify = e->subscribe.cur_notify;
            }
            break;
        default:
            break;
    }
    wakeLoop();
    return 0;
}

static size_t settingsText(char* buf, size_t cap);

static int settingsAccess(uint16_t, uint16_t, struct ble_gatt_access_ctxt* ctxt, void*) {
    if (ctxt->op != BLE_GATT_ACCESS_OP_READ_CHR) return BLE_ATT_ERR_UNLIKELY;
    // The stack reads past the first part (offset) itself, from the whole text appended here.
    static char buf[512];
    const size_t n = settingsText(buf, sizeof(buf));
    return os_mbuf_append(ctxt->om, buf, n) == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
}

static int commandAccess(uint16_t, uint16_t, struct ble_gatt_access_ctxt* ctxt, void*) {
    if (ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return BLE_ATT_ERR_UNLIKELY;
    CmdLine line;
    uint16_t n = 0;
    if (ble_hs_mbuf_to_flat(ctxt->om, line.text, sizeof(line.text) - 1, &n) != 0) n = 0;
    line.text[n] = 0;
    xQueueSend(cmdQ, &line, 0);
    wakeLoop();
    return 0;
}

static int replyAccess(uint16_t, uint16_t, struct ble_gatt_access_ctxt*, void*) {
    return BLE_ATT_ERR_READ_NOT_PERMITTED;  // notify only
}

static struct ble_gatt_chr_def stripChrs[4];
static struct ble_gatt_svc_def stripSvcs[2];

static void defineSettingsService() {
    parseUuid128(STRIP_SERVICE_UUID, &svcUuid);
    parseUuid128(STRIP_SETTINGS_UUID, &settingsUuid);
    parseUuid128(STRIP_COMMAND_UUID, &commandUuid);
    parseUuid128(STRIP_REPLY_UUID, &replyUuid);
    memset(stripChrs, 0, sizeof(stripChrs));
    memset(stripSvcs, 0, sizeof(stripSvcs));
    stripChrs[0].uuid = &settingsUuid.u;
    stripChrs[0].access_cb = settingsAccess;
    stripChrs[0].flags = BLE_GATT_CHR_F_READ;
    stripChrs[1].uuid = &commandUuid.u;
    stripChrs[1].access_cb = commandAccess;
    stripChrs[1].flags = BLE_GATT_CHR_F_WRITE;
    stripChrs[2].uuid = &replyUuid.u;
    stripChrs[2].access_cb = replyAccess;
    stripChrs[2].flags = BLE_GATT_CHR_F_NOTIFY;
    stripChrs[2].val_handle = &replyValHandle;
    stripSvcs[0].type = BLE_GATT_SVC_TYPE_PRIMARY;
    stripSvcs[0].uuid = &svcUuid.u;
    stripSvcs[0].characteristics = stripChrs;
}

static bool inListenMode();

/// The strip's normal advertising: its settings service (how the app finds it), name in the scan
/// response. The stack's default interval; every 500 ms in listen mode.
static void advertiseSettings() {
    if (!bleSynced) return;
    ble_gap_adv_stop();
    uint8_t ad[31];
    int n = 0;
    ad[n++] = 2;
    ad[n++] = 0x01;  // flags
    ad[n++] = 0x06;
    ad[n++] = 17;
    ad[n++] = 0x07;  // complete list of 128-bit service UUIDs
    memcpy(ad + n, svcUuid.value, 16);
    n += 16;
    uint8_t sr[31];
    const int nameLen = (int)strlen(S.name);
    sr[0] = (uint8_t)(nameLen + 1);
    sr[1] = 0x09;  // complete name
    memcpy(sr + 2, S.name, nameLen);
    ble_gap_adv_set_data(ad, n);
    ble_gap_adv_rsp_set_data(sr, nameLen + 2);
    struct ble_gap_adv_params p;
    memset(&p, 0, sizeof(p));
    p.conn_mode = BLE_GAP_CONN_MODE_UND;
    p.disc_mode = BLE_GAP_DISC_MODE_GEN;
    if (inListenMode()) p.itvl_min = p.itvl_max = 800;  // 0.625 ms units: 500 ms
    ble_gap_adv_start(ownAddrType, nullptr, BLE_HS_FOREVER, &p, gapEvent, nullptr);
}

/// One over-the-air packet (manufacturer data, company id first) as the advert, at the
/// transmitter firmware's burst interval (20-30 ms). Connectable, as the transmitter's beacon is.
static void advertisePacket(const uint8_t* b, int n) {
    if (!bleSynced) return;
    ble_gap_adv_stop();
    if (n > 29) n = 29;  // 31-byte advert: length, type, then the data
    uint8_t ad[31];
    ad[0] = (uint8_t)(n + 1);
    ad[1] = 0xFF;
    memcpy(ad + 2, b, n);
    static const uint8_t none[1] = {0};
    ble_gap_adv_set_data(ad, n + 2);
    ble_gap_adv_rsp_set_data(none, 0);
    struct ble_gap_adv_params p;
    memset(&p, 0, sizeof(p));
    p.conn_mode = BLE_GAP_CONN_MODE_UND;
    p.disc_mode = BLE_GAP_DISC_MODE_GEN;
    p.itvl_min = 0x20;
    p.itvl_max = 0x30;
    ble_gap_adv_start(ownAddrType, nullptr, BLE_HS_FOREVER, &p, gapEvent, nullptr);
}

/// Passive scan, every repeat reported. Normally 80 ms of every 100 ms (leaves the radio room to
/// advertise); in listen mode 30 ms of every 150 ms, so the radio sleeps most of the time.
static void startScan() {
    if (!bleSynced) return;
    struct ble_gap_disc_params p;
    memset(&p, 0, sizeof(p));
    p.passive = 1;
    p.filter_duplicates = 0;
    if (inListenMode()) {
        p.itvl = 240;
        p.window = 48;
    } else {
        p.itvl = 160;
        p.window = 128;
    }
    ble_gap_disc(ownAddrType, BLE_HS_FOREVER, &p, gapEvent, nullptr);
}

static void bleOnSync() {
    ble_hs_util_ensure_addr(0);
    ble_hs_id_infer_auto(0, &ownAddrType);
    bleSynced = true;
    wakeLoop();
}

static void bleOnReset(int) { bleSynced = false; }

static void bleHostTask(void*) {
    nimble_port_run();  // returns only when the stack is stopped
    nimble_port_freertos_deinit();
}

static bool startBluetooth() {
    for (int i = 0; i < kMaxLinks; i++) links[i] = {BLE_HS_CONN_HANDLE_NONE, false};
    if (nimble_port_init() != ESP_OK) return false;
    ble_hs_cfg.sync_cb = bleOnSync;
    ble_hs_cfg.reset_cb = bleOnReset;
    ble_svc_gap_init();
    ble_svc_gatt_init();
    defineSettingsService();
    if (ble_gatts_count_cfg(stripSvcs) != 0 || ble_gatts_add_svcs(stripSvcs) != 0) return false;
    ble_svc_gap_device_name_set(S.name);
    ble_att_set_preferred_mtu(185);
    nimble_port_freertos_init(bleHostTask);
    return true;
}

/// Keeps the scan and the settings advert running (after a link ends, a transmit, a stack reset).
static void serviceRadio() {
    if (!bleSynced) return;
    static uint32_t lastTry = 0;
    const uint32_t now = millis();
    if (now - lastTry < 250) return;
    lastTry = now;
    if (!ble_gap_disc_active()) startScan();
    if (!txPhase && linkCount == 0 && !ble_gap_adv_active()) advertiseSettings();
}

static void sendReply(const char* text) {
    if (!bleSynced || linkCount == 0) return;
    size_t n = strlen(text);
    if (n > 180) n = 180;
    for (int i = 0; i < kMaxLinks; i++) {
        if (links[i].handle == BLE_HS_CONN_HANDLE_NONE || !links[i].notify) continue;
        struct os_mbuf* om = ble_hs_mbuf_from_flat(text, (uint16_t)n);
        if (om) ble_gatts_notify_custom(links[i].handle, replyValHandle, om);
    }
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
// Listen mode, idle and dark: the data line is taken from the LED driver (RMT), which otherwise
// keeps the chip from light-sleeping, and held low; the strip power switch, if fitted, is off.
static bool stripParked = false;
static bool shownValid = false;

static void unparkStrip() {
    if (!stripParked) return;
    stripParked = false;
    stripPower(true);
    if (S.powerPin >= 0) delay(5);
    shownValid = false;  // the next frame is sent whatever it is
}

static void parkStrip() {
    if (stripParked) return;
    stripParked = true;
    pinMode(S.pin, OUTPUT);  // takes the pin from the RMT channel, which then closes
    digitalWrite(S.pin, LOW);
    stripPower(false);
}
static uint8_t* rgbBuf = nullptr;
static mb::Receiver receiver;
static mb::Timeline timelines[2];
static int playing = -1;  // index into timelines, -1 = dark
static uint32_t startMs = 0;
static uint8_t playingKey[31];
static int playingKeyLen = 0;
static mb::RGB8 shown[5];

static void pushFrame(const mb::RGB8 band[5]) {
    unparkStrip();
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
    unparkStrip();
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

static bool buttonDown = false;  // pressed, or bouncing (listen mode stays awake for it)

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
    buttonDown = raw || down;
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
// Heard patterns (learn on): kept in flash, saved 30 s after the last new one to spare the flash.

static mb::HeardStore heard;
static uint32_t heardSaveAt = 0;

static void loadHeard() {
    Preferences p;
    p.begin("mbheard", true);
    static uint8_t buf[sizeof(mb::HeardEntry) * mb::kHeardMax];
    const size_t n = p.isKey("list") ? p.getBytes("list", buf, sizeof(buf)) : 0;
    p.end();
    heard.load(buf, n);
}

static void saveHeard() {
    Preferences p;
    p.begin("mbheard", false);
    if (heard.count) p.putBytes("list", heard.blob(), heard.blobSize());
    else if (p.isKey("list")) p.remove("list");
    p.end();
}

static void learnHeard(const Heard& h) {
    if (!S.learn) return;
    if (heard.add(h.data, h.len, h.rssi) != 1) return;
    heardSaveAt = millis() + 30000;
    if (heardSaveAt == 0) heardSaveAt = 1;
    if (S.log) {
        Serial.printf("kept pattern %d: ", heard.count);
        printHex(Serial, h.data, h.len);
        Serial.println();
    }
}

static void serviceHeardSave() {
    if (heardSaveAt && (int32_t)(millis() - heardSaveAt) >= 0) {
        heardSaveAt = 0;
        saveHeard();
    }
}

// ------------------------------------------------------------------------------------------------
// Power: listen mode's light sleep, and which slow clocks the chip found

static bool pmOn = false;      // light sleep set up (listen mode)
static bool awakeHeld = false;
static esp_pm_lock_handle_t noSleepLock = nullptr, fastLock = nullptr;

static bool inListenMode() { return S.sleep == SLEEP_LISTEN; }

/// "yes" when the 32.768 kHz crystal started (the RTC runs on it), "no" when it fell back.
static const char* slowClockText() {
    return rtc_clk_slow_src_get() == SOC_RTC_SLOW_CLK_SRC_XTAL32K ? "yes" : "no";
}

static const char* btClockText() {
    switch (esp_bt_get_lpclk_src()) {
        case ESP_BT_SLEEP_CLOCK_MAIN_XTAL: return "main";
        case ESP_BT_SLEEP_CLOCK_EXT_32K_XTAL: return "32k";
        case ESP_BT_SLEEP_CLOCK_RTC_SLOW: return "rc";
        default: return "none";
    }
}

/// Listen mode only, before Bluetooth starts: full speed when busy, down to the crystal's speed
/// and light sleep when idle.
static void setupPower() {
    if (!inListenMode()) return;
#if CONFIG_PM_ENABLE
    esp_pm_config_t c;
    memset(&c, 0, sizeof(c));
    c.max_freq_mhz = getCpuFrequencyMhz();
    c.min_freq_mhz = (int)rtc_clk_xtal_freq_get();
#if CONFIG_FREERTOS_USE_TICKLESS_IDLE
    c.light_sleep_enable = true;
#endif
    if (esp_pm_configure(&c) != ESP_OK) return;
    if (esp_pm_lock_create(ESP_PM_NO_LIGHT_SLEEP, 0, "mbawake", &noSleepLock) != ESP_OK) return;
    if (esp_pm_lock_create(ESP_PM_CPU_FREQ_MAX, 0, "mbfast", &fastLock) != ESP_OK) return;
    pmOn = c.light_sleep_enable;
    esp_pm_lock_acquire(noSleepLock);
    esp_pm_lock_acquire(fastLock);
    awakeHeld = true;
#endif
}

static void holdAwake(bool on) {
    if (!pmOn || on == awakeHeld) return;
    awakeHeld = on;
    if (on) {
        esp_pm_lock_acquire(noSleepLock);
        esp_pm_lock_acquire(fastLock);
    } else {
        esp_pm_lock_release(fastLock);
        esp_pm_lock_release(noSleepLock);
    }
}

/// The button wakes the chip from light sleep while it is up.
static void armButtonWake() {
    if (!pmOn || S.buttonPin < 0) return;
    gpio_wakeup_enable((gpio_num_t)S.buttonPin, GPIO_INTR_LOW_LEVEL);
    esp_sleep_enable_gpio_wakeup();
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
                     "showing=%s\nwoke=%s\nup=%lu\nsplit=%d\nflip=%s\nlearn=%s\nheard=%d\nxtal=%s\n"
                     "btclk=%s\nlsleep=%s\n",
                     MB_FIRMWARE_VERSION, S.name, S.strip.count, S.pin, S.colourOrder, S.strip.brightness,
                     S.strip.budgetMa, S.strip.trueGreen ? "true" : "band", order, S.gate ? "on" : "off",
                     S.rssiOffset, S.log ? "on" : "off", SLEEP_NAMES[S.sleep], S.idleS, S.everyS, S.listenS,
                     S.wakePin, S.wakeHigh ? "high" : "low", S.powerPin, S.powerOnHigh ? "high" : "low",
                     S.uartPin, S.buttonPin, S.holdMs, defHex, showHex, wakeCauseText(),
                     (unsigned long)(millis() / 1000), S.strip.split, S.strip.flip ? "on" : "off",
                     S.learn ? "on" : "off", heard.count, slowClockText(), btClockText(), pmOn ? "on" : "off");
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
        "  sleep off|listen|button|timed|nrf   listen = low-power listening; others deep sleep (README)\n"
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
        "  learn on|off         keep the MagicBand show patterns it hears (up to 32)\n"
        "  heard                list the kept patterns; heard N = one of them; heard clear\n"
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
        for (int i = 0; i <= SLEEP_LISTEN; i++)
            if (!strcmp(arg, SLEEP_NAMES[i])) m = i;
        if (m < 0) {
            out.println("sleep: off, listen, button, timed or nrf");
            return CMD_BAD;
        }
        // Light sleep is set up as the strip starts, so going into or out of listen restarts it.
        if ((m == SLEEP_LISTEN) != (S.sleep == SLEEP_LISTEN)) result = CMD_RESTART;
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
    } else if (!strcmp(cmd, "learn") && arg) {
        S.learn = strcmp(arg, "off") != 0;
    } else if (!strcmp(cmd, "heard")) {
        if (!arg) {
            out.printf("ok %d kept\n", heard.count);
            for (int i = 0; i < heard.count && &out == &Serial; i++) {
                out.printf("  %2d  %4d dBm  ", i, heard.e[i].rssi);
                printHex(out, heard.e[i].data, heard.e[i].len);
                out.println();
            }
            return CMD_ANSWER;
        }
        if (!strcmp(arg, "clear")) {
            heard.clear();
            heardSaveAt = 0;
            saveHeard();
            return CMD_DONE;
        }
        char* end = nullptr;
        const long i = strtol(arg, &end, 10);
        if (!end || *end || i < 0 || i >= heard.count) {
            out.printf("heard: 0 to %d, or clear\n", heard.count - 1);
            return CMD_BAD;
        }
        out.printf("ok heard %d ", heard.e[i].rssi);
        printHex(out, heard.e[i].data, heard.e[i].len);
        out.println();
        return CMD_ANSWER;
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
    if (S.sleep == SLEEP_LISTEN) {
        out.println("listen mode light-sleeps by itself and never deep sleeps");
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
    if (S.sleep == SLEEP_OFF || S.sleep == SLEEP_LISTEN) return;
    if (playing >= 0 && !showingDefault) return;
    if (txPhase) return;
    if (linkCount > 0) return;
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
            case CMD_ANSWER: snprintf(reply, sizeof(reply), "%s", sink.n ? sink.buf : "ok"); break;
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

    loopTask = xTaskGetCurrentTaskHandle();
    loadHeard();
    setupPower();  // before Bluetooth starts, as in Espressif's power_save example
    const bool bleOk = startBluetooth();
    armButtonWake();
    lastActivityMs = millis();

    // What the chip found this start: the 32.768 kHz crystal or not, and what Bluetooth sleeps on.
    if (wakeCause == ESP_SLEEP_WAKEUP_UNDEFINED) delay(300);
    Serial.printf("MagicBand strip %s\n", MB_FIRMWARE_VERSION);
    if (!bleOk) Serial.println("Bluetooth did not start");
    Serial.printf("32.768 kHz crystal: %s; Bluetooth sleep clock: %s; light sleep: %s\n",
                  rtc_clk_slow_src_get() == SOC_RTC_SLOW_CLK_SRC_XTAL32K ? "found" : "not found (internal RC)",
                  btClockText(), pmOn ? "on (listen mode)" : "off");
    if (wakeCause == ESP_SLEEP_WAKEUP_UNDEFINED) {
        showSettings(Serial);
        Serial.println("Listening for effects. Type help for settings.");
    }
}

/// Listen mode: busy = anything that needs the chip awake and at full speed.
static bool listenBusy() {
    if (playing >= 0 || txPhase || buttonDown || linkCount > 0) return true;
#if ARDUINO_USB_MODE && ARDUINO_USB_CDC_ON_BOOT
    if (HWCDC::isPlugged()) return true;  // USB serial stops in light sleep
#endif
    if (millis() - lastActivityMs < 2000) return true;
    return uxQueueMessagesWaiting(heardQ) || uxQueueMessagesWaiting(cmdQ);
}

/// Listen mode: when idle and dark, let the chip light-sleep until Bluetooth, the button or a
/// short timer wakes loop(); otherwise run at full speed.
static void serviceListen() {
    if (listenBusy()) {
        holdAwake(true);
        delay(1);
        return;
    }
    parkStrip();
    holdAwake(false);
    // The button is read by polling, so wake often enough to see a short press.
    ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(S.buttonPin >= 0 ? 20 : 250));
    holdAwake(true);
}

void loop() {
    serviceNrfLine();
    Heard h;
    while (xQueueReceive(heardQ, &h, 0) == pdTRUE) {
        handleHeard(h);
        learnHeard(h);
    }
    servicePlayback();
    serviceButton();
    serviceTransmit();
    serviceDefaultSave();
    serviceHeardSave();
    serviceAppCommands();
    serviceSerial();
    if (linkChanged) {
        linkChanged = false;
        noteActivity();
    }
    serviceRadio();
    serviceSleep();
    if (pmOn)
        serviceListen();
    else
        delay(1);
}
