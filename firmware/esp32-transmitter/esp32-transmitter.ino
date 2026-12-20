// MagicMaker ESP32 transmitter
// -----------------------------
// A tiny, battery-friendly BLE relay that lets the iPhone (or Android) app keep
// scanning while THIS board does the transmitting. The phone connects over BLE and
// writes a packet to broadcast; the ESP32 advertises it as Disney manufacturer data,
// waking the band exactly the way the phone's own transmitter does.
//
// It speaks the app's relay GATT contract (RelayProtocol), the same one the Android relay serves:
//
//   Service  A7830001-0000-1000-8000-00805F9B34FB
//     TX     A7830002…   write  "{hex}|{durationMs}"  -> broadcast this packet (newest wins)
//     CMD    A7830003…   write  {"action":…}          -> transmit, keep-awake, loops, settings (relay_proto.h)
//     STATUS A7830004…   read   {json}                -> last command's ok/error + the chip's state
//     CATALOG A7830005…  read   {json}                -> shared library (always empty: it lives on the phone)
//
// The chip NEVER scans: scanning, logging, auto-responses and the library stay on the phone. What
// it runs by itself, with or without a phone linked, is one program at a time: keep-awake (stream
// a wake ping so the band keeps listening), a TX loop or a wand loop (relay_engine.h). Programs
// and settings live in RAM only, so the board always boots idle; the iPhone pushes its settings
// and reads the running program back from STATUS when it links.
//
// Board: any ESP32 (classic/S3/C3). Library: NimBLE-Arduino (h2zero) 1.4.x.
//   Arduino IDE: Tools -> Manage Libraries -> "NimBLE-Arduino".
// Flash: select your ESP32 board, Upload. No secrets, no Wi-Fi.
//
// Heltec WiFi LoRa 32 V3 / V3.1 / V3.2: pick that board and also install "U8g2" (olikraus).
// The build detects the board (board.h) and adds the onboard OLED, which stays dark and
// unpowered until you press PRG (oled_ui.h). Every other board builds exactly as before.
//
// Power: 80 MHz CPU from the first line of setup(), the Disney beacon only on air while
// something is being sent (full power only then), idle advertising that relaxes after 30 s,
// +3 dBm for idle advertising and the link, and loop() asleep until its next deadline (a
// command, a phase end, an LED edge, the PRG button) instead of polling. Heltec V3: the LoRa
// radio asleep, the screen unpowered unless PRG is used, the UART pads released after boot, BLE
// modem sleep in builds linked with the wrap (btsleep.h), and the battery read once a minute for
// its %, expected runtime and the low-battery cutoff (power.h).
//
// Off: hold PRG on the POWER page (Heltec), the app's power_off, or the low-battery cutoff
// (Heltec, 3.30 V unless changed on the LOW BATTERY page or in the app) put the board in deep
// sleep with no wake source (shutdown.h). RST (EN on a DevKit) turns it on again.

#include <NimBLEDevice.h>
#include <esp_timer.h>
#include <esp_system.h>
#include "board.h"
#include "btsleep.h"  // Heltec V3: BLE modem sleep when linked with -Wl,--wrap=esp_bt_controller_init
#include "ota.h"      // firmware updates over Bluetooth from the app (button-armed, A7830007)
#include "relay_proto.h"
#include "relay_engine.h"
#if MM_HELTEC_V3
#include "oled_ui.h"
#endif
#include "shutdown.h"  // power-off: deep sleep until RST

// Sync hub (firmware 2.0, docs/SYNC_P2_FIRMWARE_PLAN.md): the library store on LittleFS, the hub
// node over the SYNC characteristic A7830006, and the thin Arduino back-ends.
#include <esp_heap_caps.h>
#include <esp_random.h>
#include "hub_ports.h"
#include "hub_db.h"
#include "hub_node.h"
#include "hub_clock.h"
#include "hub_tasks.h"
#include "storage_littlefs.h"
#include "kv_nvs.h"
#include "hub_nimble.h"
#include "hub_scan.h"     // 2.1: hears show packets and adds the new ones to the hub (set_hub_scan)
#if MM_TPAGER
#include "tpager_hw.h"    // pager power readings, used by the heartbeat before tpager_app.h
#endif
#if MM_X3
#include "x3_hw.h"        // X3 battery gauge readings, used by the heartbeat before x3_app.h
#endif

// ---- RelayProtocol contract (must match the app) -------------------------------------
static const char* SERVICE_UUID  = "A7830001-0000-1000-8000-00805F9B34FB";
static const char* TRANSMIT_UUID = "A7830002-0000-1000-8000-00805F9B34FB";
static const char* COMMAND_UUID  = "A7830003-0000-1000-8000-00805F9B34FB";
static const char* STATUS_UUID   = "A7830004-0000-1000-8000-00805F9B34FB";
static const char* CATALOG_UUID  = "A7830005-0000-1000-8000-00805F9B34FB";
// Incognito name (the iPhone app also still accepts the older "MagicMaker-ESP32").
static const char* DEVICE_NAME   = "MM_ESP";
static const char* EMPTY_CATALOG = "{\"ok\":true,\"items\":[]}";

// ---- Transmit timing (chip settings at boot; the phone's values replace them on link) --
// Band commands: stream the wake ping, then stream the command (sustained), or 1:1 wake/command
// slices over the command window (interleave). Wands and pings are a single burst. A duration
// written with the packet ("{hex}|{ms}") replaces the default for that send.
static const uint16_t DEFAULT_WAKE_MS     = 520;    // wake-ping stream before a band command
static const uint16_t DEFAULT_CMD_MS      = 4000;   // band command stream
static const uint16_t DEFAULT_STAR_MS     = 500;    // wand burst
static const uint16_t PING_MS             = 2000;   // standalone ping burst
static const uint8_t  DEFAULT_POWER_LEVEL = 3;      // beacon power 0..3 = -12 / -6 / 0 / +9 dBm
static const uint32_t LOOP_DEFAULT_MS     = 3000;   // TX / wand loop interval until the phone sends one
// Wire clamps (raw_burst 60..10000 ms, TX char 60..12000 ms, loops 500..60000 ms, ...) are the
// relay contract and live in relay_proto.h.

// Advertising intervals (units of 0.625 ms). Short during a burst for reliable waking; while
// waiting for a phone, quicker for 30 s after boot or a disconnect (fast relink), then relaxed
// (Apple's recommended 546.25 / 760 ms pair).
static const uint16_t BEACON_ADV_MIN      = 0x20;   // 20 ms  (burst)
static const uint16_t BEACON_ADV_MAX      = 0x30;   // 30 ms
// DROID page beacon: non-connectable, so the controller enforces a 100 ms floor. A real Galaxy's
// Edge location emitter advertises roughly this slowly, and it is what ruthsarian's Droid-Toolbox
// leaves the stack at. ~100-150 ms, in 0.625 ms units.
static const uint16_t DROID_ADV_MIN       = 0xA0;   // 100 ms
static const uint16_t DROID_ADV_MAX       = 0xF0;   // 150 ms
static const uint16_t IDLE_ADV_FAST_MIN   = 0x140;  // 200 ms (just booted / phone just left)
static const uint16_t IDLE_ADV_FAST_MAX   = 0x280;  // 400 ms
static const uint16_t IDLE_ADV_SLOW_MIN   = 0x36A;  // 546.25 ms (after IDLE_FAST_WINDOW_MS)
static const uint16_t IDLE_ADV_SLOW_MAX   = 0x4C0;  // 760 ms
static const uint32_t IDLE_FAST_WINDOW_MS = 30000;
// TX power. Full power only where it matters, the Disney beacon (the app's TX power setting,
// 0..3 = -12 / -6 / 0 / +9 dBm); less for advertising while waiting for a phone and for the
// link to it (the phone is close by). Raise these to ESP_PWR_LVL_P9 if the link drops at range.
static const esp_power_level_t BEACON_POWER[4] = {ESP_PWR_LVL_N12, ESP_PWR_LVL_N6, ESP_PWR_LVL_N0, ESP_PWR_LVL_P9};
static const esp_power_level_t IDLE_ADV_POWER = ESP_PWR_LVL_P3;  // +3 dBm, waiting for a phone
static const esp_power_level_t LINK_POWER     = ESP_PWR_LVL_P3;  // +3 dBm, the connection (BLE default power)

// loop() sleeps until its next deadline (every one is tracked), at most this long.
static const uint32_t LOOP_MAX_SLEEP_MS   = 5000;
static const UBaseType_t CMD_QUEUE_DEPTH  = 8;

// Power-off sequence (beginPowerOff() / offService()).
static const uint32_t POWER_OFF_NOTICE_MS    = 1000;  // the off frame on a lit screen, before the disconnect
static const uint32_t POWER_OFF_GRACE_MS     = 750;   // dark screen / app: time for the app's STATUS read
static const uint32_t POWER_OFF_LINK_WAIT_MS = 500;   // disconnects (reason 0x15) acknowledged, at most
static const uint32_t RESTART_GRACE_MS       = 1000;  // set_radio_sleep: the app reads STATUS, then the restart
static const uint32_t RESTART_LINK_WAIT_MS   = 500;   // restart: disconnects acknowledged, at most
static const uint32_t RESTART_HELD_POLL_MS   = 100;   // a due restart waiting for an update: checked this often
static const uint32_t POWER_OFF_LOOP_MS      = 20;    // loop()'s longest sleep while the sequence runs
static const uint8_t  MAX_LINKS              = 4;     // connection handles tracked for the power-off disconnect

#if MM_HELTEC_V3
// Heltec V3 OLED: lit only while you use the PRG button; dark this long after the last press.
static const uint32_t SCREEN_ON_MS        = 10000;
// LiPo on the battery connector, rated capacity (STATUS "batMah", the screen's runtime). A
// capacity picked on the screen (hold PRG on the DEVICE page: 400 / 500 / 1000 / 1100 / 2000 /
// 3000 / 5000 mAh) replaces it and is kept across reboots. Draw estimates: battery_model.h.
static const uint16_t BATTERY_MAH         = 400;
#endif

static const int STATUS_LED = MM_STATUS_LED_PIN;  // Heltec V3: white LED, GPIO35; else LED_BUILTIN or 2

// ---- Status LED: short blinks only, never on steadily ---------------------------------
// Waiting for a phone: a tiny blink every second. Phone linked: a tiny blink every 5 s.
// Every job put on air (send, replay step, MBLE tap, loop burst): one short flash, at most one
// per LED_MIN_FLASH_GAP_MS so a dense replay still reads as blinks. The keep-awake stream does
// not flash. Driven from loop() only.
static const uint32_t LED_BLINK_MS         = 25;    // heartbeat blink length
static const uint32_t LED_WAITING_EVERY    = 1000;  // no phone linked
static const uint32_t LED_LINKED_EVERY     = 5000;  // phone linked
static const uint32_t LED_TX_FLASH_MS      = 60;    // one flash per job
static const uint32_t LED_MIN_FLASH_GAP_MS = 250;

// ---- State ---------------------------------------------------------------------------
// Owned by loop(): the engine, the advertising state, the LED. The NimBLE callbacks (host task)
// only parse, write the reply under gSnapMux, queue work and wake loop().
enum AdvKind : uint8_t { ADV_OFF = 0, ADV_IDLE, ADV_BEACON, ADV_HEARTBEAT };

// Battery heartbeat other devices read without connecting (the Android app's scanner shows it):
// manufacturer data, company id 0xFFFF (reserved for testing, so nothing mistakes it for a
// Disney packet): FF FF 'M' 'B' <version 1> <battery % or 0xFF> <flags> <runtime min, u16 LE or
// 0xFFFF>. flags: bit0 charging, bit1 on USB power, bit2 battery reading present, bit3 battery
// low (the warning stage before the cutoff).
// In the scan response while no phone is linked; while one is, a slow non-connectable advert
// (name + heartbeat) keeps it visible.
static const uint8_t  HEARTBEAT_LEN     = 9;
static const uint16_t HEARTBEAT_ADV_MIN = 0x640;  // 1 s
static const uint16_t HEARTBEAT_ADV_MAX = 0xC80;  // 2 s
#if MM_HELTEC_V3
// What the heartbeat carries moves only when the battery really does, so the advert is not
// restarted (advSame) for a flickering last digit: the % holds until the reading is
// HEARTBEAT_PCT_HYST points away (a value sitting on x.5 cannot flip); the runtime moves in
// steps of 5 min (under 10 h), 15 min (under 24 h) or 30 min, once it is a whole step away, and
// stops at 99 h (every display shows "~99H+" from there). Multiples of 5 also keep a wand marker
// out of the bytes: 3023 min is CF 0B, and the iPhone looks for CF 0B / CF 9B in any company's
// manufacturer data.
static const float   HEARTBEAT_PCT_HYST    = 0.75f;
static const int32_t HEARTBEAT_RUN_CAP_MIN = 99 * 60;
#endif

struct AdvState {
  uint8_t kind;      // AdvKind
  bool    slow;      // idle: the slow interval
  bool    scanResp;  // beacon: answer scan requests with the name + service UUID (no phone linked)
  bool    connFilter;  // beacon: refuse connections (timed job on air, or 2 connections) (plan §8.3)
  bool    droid;     // beacon: the DROID page's Galaxy's Edge beacon (non-connectable, raw bytes,
                     // no name/scan response), transmitted exactly like ruthsarian's Droid-Toolbox
  uint8_t power;     // beacon power level 0..3
  uint8_t hb[HEARTBEAT_LEN];  // idle / heartbeat: the battery heartbeat bytes
  uint8_t len;
  uint8_t bytes[RELAY_PACKET_MAX];
};

NimBLEServer*         gServer   = nullptr;
NimBLEAdvertising*    gAdv      = nullptr;

static RelayEngine    gEngine;
static AdvState       gAdvNow;              // what the advertiser is set up for
static bool           gAdvStartOk = false;  // did the last gAdv->start() succeed (shown on the pager)

#if MM_TPAGER
// The pager's DROID page broadcasts a Galaxy's Edge beacon transmitted EXACTLY the way ruthsarian's
// Droid-Toolbox does it on an ESP32, because that is what a real droid or a Baatu Buddy reacts to:
// the 8-byte Disney (0x0183) manufacturer packet plus a device name, NON-connectable
// (ADV_NONCONN_IND), advertised continuously. Droid-Toolbox's init_advertisement_data() always sets
// a name on the advert: "DROIDTLBX" for location and ordinary droid beacons, "DROID" only for a
// droid beacon with its "be a droid" setting on. (It also sets a scan-response name, but a
// NONCONN_IND advert is non-scannable, so that never goes out; the name that transmits is the one in
// the primary advert.) While this is on it is the active advert, overriding idle/heartbeat and any
// engine job, until the page clears it. Pager-only; the other boards never broadcast one.
static bool    gDroidBeaconOn = false;
static uint8_t gDroidBeaconLen = 0;
static uint8_t gDroidBeaconBytes[RELAY_PACKET_MAX];
static char    gDroidBeaconName[12] = "DROIDTLBX";  // the advert name, like Droid-Toolbox
static void advSetDroidBeacon(const uint8_t* b, uint8_t n, const char* name) {
  if (n == 0 || n > RELAY_PACKET_MAX) return;
  gDroidBeaconLen = n;
  memcpy(gDroidBeaconBytes, b, n);
  if (name && name[0]) { strncpy(gDroidBeaconName, name, sizeof(gDroidBeaconName) - 1); gDroidBeaconName[sizeof(gDroidBeaconName) - 1] = '\0'; }
  gDroidBeaconOn = true;
}
static void advClearDroidBeacon() { gDroidBeaconOn = false; gDroidBeaconLen = 0; }
static bool advDroidBeaconOn() { return gDroidBeaconOn; }
static bool advDroidBeaconOnAir() { return gDroidBeaconOn && gAdv && gAdv->isAdvertising() && gAdvStartOk; }
// For the DROID page's live status: the exact bytes going out, the advert name, and whether the
// stack accepted the last start() call (so the screen can show it instead of guessing).
static const uint8_t* advDroidBeaconData() { return gDroidBeaconBytes; }
static uint8_t advDroidBeaconDataLen()     { return gDroidBeaconLen; }
static const char* advDroidBeaconName()    { return gDroidBeaconName; }
static bool    advDroidBeaconStartOk()     { return gAdvStartOk; }
#endif  // MM_TPAGER
static QueueHandle_t  gCmdQueue = nullptr;  // ChipCmd: NimBLE task -> loop()
static TaskHandle_t   gLoopTask = nullptr;  // woken by commands, connects and PRG

// Shared with the NimBLE task (copied under gSnapMux, never formatted under it).
static portMUX_TYPE   gSnapMux = portMUX_INITIALIZER_UNLOCKED;
static RelaySnapshot  gSnap;    // written by loop()
static RelayReply     gReply;   // written by the CMD callback (and onConnect)

// NimBLE task only.
static RelayShadow    gShadow;  // loop packets the chip has been given

// Written by the NimBLE task, read by loop().
static volatile int      gLinked = 0;       // phones connected
static volatile uint32_t gDisconnects = 0;  // count, so loop() sees every one
static uint16_t          gLinkHandles[MAX_LINKS];  // under gSnapMux: the connected phones
static uint8_t           gLinkCount = 0;

// Power-off: loop() runs the sequence; the CMD callback answers "powering off" once it began.
enum OffStage : uint8_t { OFF_NONE = 0, OFF_WAIT_RELEASE, OFF_NOTICE, OFF_DISCONNECT, OFF_SLEEP };
static volatile bool     gOffPending = false;
static uint8_t           gOffStage = OFF_NONE;  // loop() only
static uint32_t          gOffStageMs = 0;
static bool              gOffLit = false;       // the screen was lit: the longer notice
#if MM_DEBUG_TIMING
static uint32_t          gAdvMaxUs = 0;         // longest advApply(), us (STATUS "advMaxUs")
#endif

// Restart (loop() only): set_radio_sleep changed what the radio has to do, or the modem-sleep guard
// tripped (btsleep.h). The controller's sleep mode can only be chosen at boot.
static uint32_t          gRestartAt = 0;        // millis() of a scheduled restart (0: none)
static bool              gRestartWhenIdle = false;  // the guard tripped: restart once nothing needs us

// loop() only.
static uint32_t gIdleSince = 0;             // boot / last disconnect: the idle fast-advertising window
static uint32_t gSeenDisconnects = 0;
static uint32_t gSeenSent = 0;
static uint32_t gLedBeat = 0;               // last heartbeat (or flash) start
static uint32_t gLedOnUntil = 0;
static uint32_t gLedFlashAt = 0;
static bool     gLedFlashed = false;        // a flash happened since boot (gLedFlashAt valid)
static bool     gLedFlashWanted = false;
static bool     gLedOn = false;
#if MM_HELTEC_V3
static int16_t  gHbPct = -1;                // battery % the heartbeat carries (-1: none yet)
static int32_t  gHbRunMin = -1;             // runtime it carries, a multiple of 5 min (-1: none)
#endif

// ---- Wake loop() ---------------------------------------------------------------------
static void wakeLoop() {
  if (gLoopTask) xTaskNotifyGive(gLoopTask);
}

// ---- Sync hub ports (firmware 2.0) --------------------------------------------------------
using namespace mmsync;

// A firmware update is being written: over Bluetooth (ota.h) or, on the pager, over Wi-Fi.
#if MM_TPAGER
static bool tpWifiUpdating();  // tpager_app.h
#endif
static bool updateBusy() {
#if MM_TPAGER
  if (tpWifiUpdating()) return true;
#endif
  return otaBusy();
}
static void updatePause();  // below: everything else stops while an update is written

// Flash-work gate over the relay engine, the command queue and OTA (hub_ports.h TxGate).
class SketchGate : public TxGate {
 public:
  bool timedJob() override { return gEngine.timedJob(); }
  uint32_t msUntilDue(uint32_t now) override { return gEngine.msUntilDue(now); }
  bool cmdQueueEmpty() override { return uxQueueMessagesWaiting(gCmdQueue) == 0; }
  bool otaBusy() override { return updateBusy(); }
};

// The hub's own heartbeat fields: battery from power.h (Heltec; classic is all -1) and the running
// program's state bits (hub_ports.h SelfInfo). No extra battery read (power.h reads once a minute).
class SketchSelf : public SelfInfo {
 public:
  void read(HubSelf* out) override {
    memset(out, 0, sizeof(*out));
    out->battPct = -1;
    out->battMv = -1;
    out->charging = -1;
    out->runtimeMin = -1;
#if MM_HELTEC_V3
    const int32_t mv = powerBatteryMv();
    out->battMv = (int16_t)mv;
    if (mv >= 0) {
      out->battPct = (int8_t)powerBatteryPct();
      out->charging = (powerCharging() || powerOnUsb()) ? 1 : 0;
      out->runtimeMin = (int16_t)powerRuntimeMin();
    }
#elif MM_TPAGER
    if (gTpPower.pct >= 0) {
      out->battMv = gTpPower.mv;
      out->battPct = (int8_t)gTpPower.pct;
      out->charging = (tpCharging() || tpOnUsb()) ? 1 : 0;
      out->runtimeMin = (int16_t)(tpOnUsb() || gTpPower.toEmptyMin < 0 ? -1 : (gTpPower.toEmptyMin > 32767 ? 32767 : gTpPower.toEmptyMin));
    }
#elif MM_X3
    if (gX3Power.gaugeOk && gX3Power.pct >= 0) {
      out->battMv = gX3Power.mv;
      out->battPct = (int8_t)gX3Power.pct;
      out->charging = x3Charging() ? 1 : 0;
      out->runtimeMin = (int16_t)(x3Charging() || gX3Power.toEmptyMin < 0 ? -1 : (gX3Power.toEmptyMin > 32767 ? 32767 : gX3Power.toEmptyMin));
    }
#endif
    uint16_t state = 0;
    if (gEngine.program == RELAY_PROG_KEEP_AWAKE) state |= HB_STATE_KEEP_AWAKE;
    else if (gEngine.program == RELAY_PROG_TX_LOOP) state |= HB_STATE_TX_LOOP;
    else if (gEngine.program == RELAY_PROG_WAND_LOOP) state |= HB_STATE_WAND_LOOP;
#if MM_HELTEC_V3
    if (powerBatteryLow()) state |= HB_STATE_LOW_POWER;
#endif
    if (gEngine.timedJob()) state |= HB_STATE_TX_BUSY;
    out->state = state;
    out->uptimeS = (uint32_t)(esp_timer_get_time() / 1000000LL);
  }
};

// esp_random() (used only after NimBLEDevice::init, when the RF RNG is live).
class EspRng : public Rng {
 public:
  void random(uint8_t* out, size_t n) override {
    for (size_t i = 0; i < n; i++) out[i] = (uint8_t)esp_random();
  }
  void nonce(uint16_t conn, uint8_t out[8]) override {
    (void)conn;
    for (int i = 0; i < 8; i++) out[i] = (uint8_t)esp_random();
  }
};

static LittleFsStorage gStorage;
static NvsKv           gKv;
static SketchGate      gGate;
static SketchSelf      gSelf;
static EspRng          gRng;
static HubWallClock    gClock;
static TaskTable       gSched;
static NimbleRadio     gRadio;
static HubDbImpl       gDb;
static HubNode         gHub;
static bool            gHubStarted = false;   // gHub.begin() ran (the node runs even if DB_FAILED)

// DB buffers: the index is heap_caps_malloc'd in setup(); the rest are static .bss.
static uint8_t  gDirtyMem[MM_HELTEC_V3 ? HUB_DIRTY_BYTES_S3 : HUB_DIRTY_BYTES_CLASSIC];
static uint32_t gCkptMem[HUB_CKPT_BYTES / 4];
static uint8_t  gIoMem[HUB_DB_IO_BYTES];
static uint32_t* gIndexMem = nullptr;
static uint32_t  gIndexBytes = 0;

// sync_status (proto 4): the CMD connection that asked reads the sync object on its next STATUS
// read, within 3 s. sync_reset: only an AUTHED member connection, checked against the published
// member-conn shadow. Both set under gSnapMux by loop() / the CMD callback.
static HubStatus         gSyncSnap;            // written by loop()
static bool              gSyncSnapValid = false;
static uint16_t          gSyncStatusConn = HUB_CONN_NONE;
static uint32_t          gSyncStatusUntil = 0;
static const uint32_t    SYNC_STATUS_WINDOW_MS = 3000;

// True when conn is one of the published AUTHED member connections (CMD callback, under gSnapMux).
static bool syncConnIsMember(uint16_t conn) {
  if (!gSyncSnapValid) return false;
  for (uint8_t i = 0; i < gSyncSnap.nMemberConns && i < HUB_MAX_LINKS; i++) {
    if (gSyncSnap.memberConns[i] == conn) return true;
  }
  return false;
}

// A characteristic value from a C string, without its NUL. (NimBLE's setValue(T) template would
// store a const char*'s pointer bytes, or a literal's trailing NUL.)
static void setText(NimBLECharacteristic* c, const char* text) {
  c->setValue((const uint8_t*)text, strlen(text));
}

#if MM_TPAGER
#include "tpager_app.h"   // the pager's screen, keyboard, wheel, scanner list, SD log and NFC (loop() only)
#endif
#if MM_X3
#include "x3_app.h"       // the X3's e-paper screen and buttons (loop() only)
#endif

// ---- Advertising manager (loop() only; the only code that drives gAdv) ------------------
static void heartbeatBytes(uint8_t out[HEARTBEAT_LEN]) {
  uint8_t pct = 0xFF, flags = 0;
  uint16_t runMin = 0xFFFF;
#if MM_HELTEC_V3
  const float exact = powerBatteryPctExact();  // < 0: no reading
  if (exact >= 0.0f) {
    if (gHbPct < 0 || fabsf(exact - (float)gHbPct) >= HEARTBEAT_PCT_HYST) {
      const int p = (int)(exact + 0.5f);
      gHbPct = (int16_t)(p > 100 ? 100 : p);
    }
    pct = (uint8_t)gHbPct;
    flags |= 0x04;
    if (powerCharging()) flags |= 0x01;
    if (powerOnUsb()) flags |= 0x02;
    if (powerBatteryLow()) flags |= 0x08;
    int32_t r = powerRuntimeMin();
    if (r >= 0) {
      if (r > HEARTBEAT_RUN_CAP_MIN) r = HEARTBEAT_RUN_CAP_MIN;
      const int32_t step = r < 10 * 60 ? 5 : (r < 24 * 60 ? 15 : 30);  // minutes
      if (gHbRunMin < 0 || r - gHbRunMin >= step || gHbRunMin - r >= step) {
        gHbRunMin = (r + step / 2) / step * step;
        if (gHbRunMin > HEARTBEAT_RUN_CAP_MIN) gHbRunMin = HEARTBEAT_RUN_CAP_MIN;
      }
      runMin = (uint16_t)gHbRunMin;
    } else {
      gHbRunMin = -1;  // charging, USB power: picked afresh when the runtime is back
    }
  } else {
    gHbPct = -1;
    gHbRunMin = -1;
  }
#elif MM_TPAGER
  if (gTpPower.pct >= 0) {
    pct = (uint8_t)gTpPower.pct;
    flags |= 0x04;
    if (tpCharging()) flags |= 0x01;
    if (tpOnUsb()) flags |= 0x02;
    // Runtime in steps of 5 min (keeps CF 0B / CF 9B out of the bytes, as on the Heltec).
    if (!tpOnUsb() && gTpPower.toEmptyMin >= 0) {
      int32_t r = gTpPower.toEmptyMin > 99 * 60 ? 99 * 60 : gTpPower.toEmptyMin;
      runMin = (uint16_t)((r + 2) / 5 * 5);
    }
  }
#elif MM_X3
  if (gX3Power.gaugeOk && gX3Power.pct >= 0) {
    pct = (uint8_t)gX3Power.pct;
    flags |= 0x04;
    if (x3Charging()) flags |= 0x01;
    if (!x3Charging() && gX3Power.toEmptyMin >= 0) {
      int32_t r = gX3Power.toEmptyMin > 99 * 60 ? 99 * 60 : gX3Power.toEmptyMin;
      runMin = (uint16_t)((r + 2) / 5 * 5);
    }
  }
#endif
  // bit4: this board serves the SYNC library hub (firmware 2.0+, storage mounted). The version
  // byte stays 1, so 1.4/1.5 parsers ignore it (plan §8.7).
  if (gHubStarted && gDb.state() != DB_FAILED) flags |= HUB_ADV_FLAG_SYNC;
  out[0] = 0xFF; out[1] = 0xFF; out[2] = 'M'; out[3] = 'B'; out[4] = 1;
  out[5] = pct; out[6] = flags;
  out[7] = (uint8_t)(runMin & 0xFF); out[8] = (uint8_t)(runMin >> 8);
}

static bool advSame(const AdvState& a, const AdvState& b) {
  if (a.kind != b.kind) return false;
  if (a.kind == ADV_IDLE) return a.slow == b.slow && memcmp(a.hb, b.hb, HEARTBEAT_LEN) == 0;
  if (a.kind == ADV_HEARTBEAT) return memcmp(a.hb, b.hb, HEARTBEAT_LEN) == 0;
  if (a.kind == ADV_BEACON) {
    return a.scanResp == b.scanResp && a.connFilter == b.connFilter && a.droid == b.droid &&
           a.power == b.power && a.len == b.len && memcmp(a.bytes, b.bytes, a.len) == 0;
  }
  return true;
}

// ---- BLE source address (3.0.2) -----------------------------------------------------------------
// A band broadcast that accepts no connections (a send/count beacon with the connect filter on)
// goes out from a fresh non-resolvable random address, so the pager's real address is never on
// air carrying a Disney packet, and a sniffer cannot tie those packets to one device across sends.
// Link adverts (idle, the heartbeat, and a beacon that still doubles as a relink point) keep the
// fixed public address, so the phone link stays on it. The band firmware never reads a sender
// address, so a random source changes nothing a band does. ble_hs_id_* run only while advertising
// is stopped (advApplyNow stops it first) and after NimBLEDevice::init (the RNG is live by then).
extern "C" {
  int ble_hs_id_gen_rnd(int nrpa, ble_addr_t* out_addr);
  int ble_hs_id_set_rnd(const uint8_t* rnd_addr);
}
static bool gAdvRandomAddr = false;
static void advUseRandomAddr() {
  ble_addr_t a;
  if (ble_hs_id_gen_rnd(1, &a) == 0 && ble_hs_id_set_rnd(a.val) == 0) {
    NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_RANDOM);  // host privacy is off here, so this only
    gAdvRandomAddr = true;                               // selects the random address set above
  }
}
static void advUsePublicAddr() {
  if (!gAdvRandomAddr) return;
  NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_PUBLIC);
  gAdvRandomAddr = false;
}

static void advApplyNow(const AdvState& want) {
  gAdv->stop();
  gAdvNow = want;
  if (want.kind == ADV_OFF) return;

  // A pure band broadcast (a connectable beacon that refuses every connection) uses a fresh
  // random address; a connect filter that is off means this beacon is also a relink point, so it
  // keeps the fixed public address with every other advert.
  if (want.kind == ADV_BEACON && want.connFilter) advUseRandomAddr();
  else advUsePublicAddr();

  NimBLEAdvertisementData ad;
  NimBLEAdvertisementData scan;
#if MM_TPAGER
  if (want.kind == ADV_BEACON && want.droid) {
    // DROID page beacon, transmitted exactly like ruthsarian's Droid-Toolbox set_payload_from_beacon
    // + init_advertisement_data:
    //   - primary advert = the device name (gDroidBeaconName: "DROIDTLBX", or "DROID" with Be a
    //     droid on) + the 8-byte manufacturer packet (83 01 ...), nothing else
    //   - non-connectable (ADV_NONCONN_IND): CONN_MODE_NON with no scan response (Droid-Toolbox sets
    //     a scan-response name too, but a NONCONN_IND advert is non-scannable so it never goes out)
    //   - setScanFilter(false, true), as Droid-Toolbox leaves it
    // This is the exact packet a droid or a Baatu Buddy reacts to.
    NimBLEDevice::setPower(BEACON_POWER[want.power & 3], ESP_BLE_PWR_TYPE_ADV);
    gAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
    ad.setName(gDroidBeaconName);
    ad.setManufacturerData(std::string((const char*)want.bytes, want.len));
    gAdv->setAdvertisementData(ad);
    gAdv->setScanResponse(false);
    gAdv->setMinInterval(DROID_ADV_MIN);
    gAdv->setMaxInterval(DROID_ADV_MAX);
    gAdv->setScanFilter(false, true);
    gAdvStartOk = gAdv->start();
    return;
  }
#endif
  if (want.kind == ADV_IDLE) {
    // Waiting for a phone: flags + the 128-bit service UUID (how the app finds a relay). The
    // name goes in the scan response: the UUID nearly fills the 31-byte primary advert.
    NimBLEDevice::setPower(IDLE_ADV_POWER, ESP_BLE_PWR_TYPE_ADV);
    gAdv->setAdvertisementType(BLE_GAP_CONN_MODE_UND);
    ad.setFlags(0x06);
    ad.setCompleteServices(NimBLEUUID(SERVICE_UUID));
    scan.setName(DEVICE_NAME);
    scan.setManufacturerData(std::string((const char*)want.hb, HEARTBEAT_LEN));
    gAdv->setAdvertisementData(ad);
    gAdv->setScanResponseData(scan);
    gAdv->setScanResponse(true);
    gAdv->setMinInterval(want.slow ? IDLE_ADV_SLOW_MIN : IDLE_ADV_FAST_MIN);
    gAdv->setMaxInterval(want.slow ? IDLE_ADV_SLOW_MAX : IDLE_ADV_FAST_MAX);
  } else if (want.kind == ADV_HEARTBEAT) {
    // A phone is linked and nothing is on air: name + battery heartbeat, non-connectable and
    // slow (1-2 s), at the low idle power, so the other phone can see the battery.
    NimBLEDevice::setPower(IDLE_ADV_POWER, ESP_BLE_PWR_TYPE_ADV);
    gAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
    ad.setFlags(0x06);
    ad.setName(DEVICE_NAME);
    ad.setManufacturerData(std::string((const char*)want.hb, HEARTBEAT_LEN));
    gAdv->setAdvertisementData(ad);
    gAdv->setScanResponseData(scan);
    gAdv->setScanResponse(false);
    gAdv->setMinInterval(HEARTBEAT_ADV_MIN);
    gAdv->setMaxInterval(HEARTBEAT_ADV_MAX);
  } else {
    // The Disney manufacturer packet: [83 01][payload] = company id 0x0183 + payload, exactly the
    // decoded hex. Connectable, as always (a non-connectable advert has a 100 ms minimum
    // interval). With no phone linked the scan response carries the name and the service UUID,
    // so the app can find the board and relink in the middle of a keep-awake stream.
    NimBLEDevice::setPower(BEACON_POWER[want.power & 3], ESP_BLE_PWR_TYPE_ADV);
    gAdv->setAdvertisementType(BLE_GAP_CONN_MODE_UND);
    ad.setManufacturerData(std::string((const char*)want.bytes, want.len));
    // A droid beacon (83 01 03 ...) must advertise under the name "DROID" for a Galaxy's Edge
    // droid to react to it, the same as ruthsarian's Droid Toolbox. Only droid beacons get the
    // name; band packets and location beacons keep the nameless advert, and the scan response
    // below still carries DEVICE_NAME + the service UUID so the app can find and relink the relay.
    if (want.len >= 3 && (uint8_t)want.bytes[0] == 0x83 && (uint8_t)want.bytes[1] == 0x01 && (uint8_t)want.bytes[2] == 0x03) {
      ad.setName("DROID");
    }
    if (want.scanResp) {
      scan.setName(DEVICE_NAME);
      scan.setCompleteServices(NimBLEUUID(SERVICE_UUID));
    }
    gAdv->setAdvertisementData(ad);
    gAdv->setScanResponseData(scan);
    gAdv->setScanResponse(want.scanResp);
    gAdv->setMinInterval(BEACON_ADV_MIN);
    gAdv->setMaxInterval(BEACON_ADV_MAX);
  }
  // The beacon refuses connections (empty whitelist) while a timed job is on air or two phones are
  // linked, so no connect lands mid-burst and no third member sneaks in (plan §8.3). Every other
  // advert accepts connections.
  gAdv->setScanFilter(false, want.kind == ADV_BEACON && want.connFilter);
  gAdvStartOk = gAdv->start();
}

static void advApply(const AdvState& want) {
#if MM_DEBUG_TIMING
  const int64_t t0 = esp_timer_get_time();
  advApplyNow(want);
  const int64_t us = esp_timer_get_time() - t0;
  if (us > (int64_t)gAdvMaxUs) gAdvMaxUs = (uint32_t)us;
#else
  advApplyNow(want);
#endif
}

// Beacon while a job or the stream is on air; idle advertising while no phone is linked; else
// quiet (the link carries the next command). Restarts advertising that stopped by itself (a
// phone connecting ends a connectable advert).
static void advManage(uint32_t now, int linked) {
  AdvState want;
  memset(&want, 0, sizeof(want));
#if MM_TPAGER
  // The pager's DROID page broadcast: a continuous Galaxy's Edge beacon, the active advert while it
  // is on. Suppressed during a firmware update (everything else stops then too).
  if (gDroidBeaconOn && gDroidBeaconLen && !updateBusy()) {
    want.kind = ADV_BEACON;
    want.scanResp = false;
    want.connFilter = false;
    want.droid = true;              // non-connectable raw beacon, exactly like Droid-Toolbox
    want.power = gEngine.set.powerLevel;
    want.len = gDroidBeaconLen;
    memcpy(want.bytes, gDroidBeaconBytes, gDroidBeaconLen);
    if (advSame(want, gAdvNow) && gAdv->isAdvertising()) return;
    advApply(want);
    return;
  }
#endif
  uint8_t len = 0;
  const uint8_t* bytes = gEngine.airBytes(&len);
  if (bytes) {
    want.kind = ADV_BEACON;
    want.scanResp = linked < 2;  // the name + UUID until two phones are linked (plan §8.3)
    want.connFilter = linked >= 2 || gEngine.timedJob();  // no connect mid-burst / past two phones
    want.power = gEngine.set.powerLevel;
    want.len = len;
    memcpy(want.bytes, bytes, len);
  } else if (linked < 2) {
    // 0 or 1 phone linked, nothing on air: connectable idle advert, so a second phone can join the
    // hub. (1.5 went non-connectable with one phone; the hub stays reachable, plan §8.3.)
    want.kind = ADV_IDLE;
    want.slow = now - gIdleSince >= IDLE_FAST_WINDOW_MS;
    heartbeatBytes(want.hb);
  } else {
    want.kind = ADV_HEARTBEAT;  // two phones linked, nothing on air: the non-connectable heartbeat
    heartbeatBytes(want.hb);
  }
  if (advSame(want, gAdvNow) && (want.kind == ADV_OFF || gAdv->isAdvertising())) return;
  advApply(want);
}

// ---- Status LED --------------------------------------------------------------------------
static void ledService(uint32_t now, int linked) {
  if (gLedFlashWanted && (!gLedFlashed || now - gLedFlashAt >= LED_MIN_FLASH_GAP_MS)) {
    gLedFlashWanted = false;
    gLedFlashed = true;
    gLedFlashAt = now;
    gLedOnUntil = now + LED_TX_FLASH_MS;
    gLedBeat = now;  // the next heartbeat counts from this flash
  }
  const uint32_t every = linked ? LED_LINKED_EVERY : LED_WAITING_EVERY;
  if ((int32_t)(gLedOnUntil - now) <= 0 && now - gLedBeat >= every) {
    gLedBeat = now;
    gLedOnUntil = now + LED_BLINK_MS;
  }
  const bool on = (int32_t)(gLedOnUntil - now) > 0;
  if (on != gLedOn) {
    gLedOn = on;
    if (STATUS_LED >= 0) digitalWrite(STATUS_LED, on ? HIGH : LOW);
  }
}

// ms until the LED next changes.
static uint32_t ledNextMs(uint32_t now, int linked) {
  if (gLedOn) {
    const int32_t d = (int32_t)(gLedOnUntil - now);
    return d > 0 ? (uint32_t)d : 0;
  }
  const uint32_t every = linked ? LED_LINKED_EVERY : LED_WAITING_EVERY;
  const uint32_t sinceBeat = now - gLedBeat;
  uint32_t d = sinceBeat >= every ? 0 : every - sinceBeat;
  if (gLedFlashWanted) {
    const uint32_t sinceFlash = now - gLedFlashAt;
    const uint32_t f = (!gLedFlashed || sinceFlash >= LED_MIN_FLASH_GAP_MS) ? 0 : LED_MIN_FLASH_GAP_MS - sinceFlash;
    if (f < d) d = f;
  }
  return d;
}

// ---- Firmware update: everything else stops -------------------------------------------
// Once per update, as it starts (loop() sees otaBusy() go true; the pager's Wi-Fi upload calls it
// at its first bytes): the program and any job on air end (keep awake, TX / wand loops, a send),
// advertising goes back to the plain link adverts, the hub scanner's radio stops (hubScanService
// keeps it stopped while updateBusy()), and the sync hub's flash work already waits on the gate.
// The pager also stops its NFC reader, edge glow and SD log, and shows the update screen.
// Commands from the app that would start a job are dropped until the update ends.
// Connection parameters. An idle link is relaxed to save battery (30-50 ms, latency 2, 4 s
// supervision). A firmware update needs the opposite: the tightest interval and no latency so the
// stream runs fast, and a longer supervision window so the link rides out a flash write instead of
// dropping. iOS clamps these to its own limits (>= 15 ms, <= 6 s), so they are a request.
static const uint16_t CONN_IDLE_MIN = 24, CONN_IDLE_MAX = 40, CONN_IDLE_LAT = 2, CONN_IDLE_SUP = 400;
static const uint16_t CONN_OTA_MIN  = 12, CONN_OTA_MAX  = 24, CONN_OTA_LAT  = 0, CONN_OTA_SUP  = 600;

static void connParamsAll(uint16_t minI, uint16_t maxI, uint16_t lat, uint16_t sup) {
  if (!gServer) return;
  uint16_t handles[MAX_LINKS];
  uint8_t n;
  portENTER_CRITICAL(&gSnapMux);
  n = gLinkCount;
  memcpy(handles, gLinkHandles, sizeof(handles));
  portEXIT_CRITICAL(&gSnapMux);
  for (uint8_t i = 0; i < n; i++) gServer->updateConnParams(handles[i], minI, maxI, lat, sup);
}

static bool gUpdPaused = false;
static void updatePause() {
  gUpdPaused = true;
  gEngine.halt();
  advManage(millis(), gLinked);
  hsRadioStop();
  connParamsAll(CONN_OTA_MIN, CONN_OTA_MAX, CONN_OTA_LAT, CONN_OTA_SUP);  // a fast link for the transfer
#if MM_TPAGER
  tpUpdPause();
#endif
#if MM_X3
  x3UpdPause();
#endif
}

// ---- STATUS snapshot -----------------------------------------------------------------
static void publishSnapshot() {
  RelaySnapshot s;
  gEngine.snapshot(s);
#if MM_HELTEC_V3
  const int32_t mv = powerBatteryMv();
  if (mv >= 0) {
    s.batMv = mv;
    s.batPct = (int16_t)powerBatteryPct();
    s.batMah = powerCapacityMah();
    s.charging = powerCharging() || powerOnUsb();  // on USB power: no runtime either
    s.runMin = powerRuntimeMin();
    s.batLow = powerBatteryLow();
  }
  s.cutMv = (int16_t)powerCutoffMv();
#elif MM_TPAGER
  if (gTpPower.pct >= 0 && gTpPower.mv > 0) {
    s.batMv = gTpPower.mv;
    s.batPct = gTpPower.pct;
    s.charging = tpCharging() || tpOnUsb();
    s.runMin = (tpOnUsb() || gTpPower.toEmptyMin < 0) ? -1 : gTpPower.toEmptyMin;
  }
#elif MM_X3
  if (gX3Power.gaugeOk && gX3Power.pct >= 0 && gX3Power.mv > 0) {
    s.batMv = gX3Power.mv;
    s.batPct = gX3Power.pct;
    s.charging = x3Charging();
    s.runMin = (x3Charging() || gX3Power.toEmptyMin < 0) ? -1 : gX3Power.toEmptyMin;
  }
#endif
  s.btSleep = mmBtModemSleep();
  s.radioSleepOff = mmBtSleepOffReason();
  s.hubScan = hubScanEnabled() ? 1 : 0;
  s.hubLearned = hubScanLearned();
#if MM_DEBUG_TIMING
  s.advMaxUs = gAdvMaxUs;
#endif
  portENTER_CRITICAL(&gSnapMux);
  gSnap = s;
  portEXIT_CRITICAL(&gSnapMux);
}

// ---- GATT callbacks (NimBLE host task) ---------------------------------------------------
class ServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* s, ble_gap_conn_desc* desc) override {
    gLinked = gLinked + 1;
    portENTER_CRITICAL(&gSnapMux);
    relayReplyOk(gReply);  // a fresh link starts from a clean reply
    if (gLinkCount < MAX_LINKS) gLinkHandles[gLinkCount++] = desc->conn_handle;
    portEXIT_CRITICAL(&gSnapMux);
    // Ask for a relaxed connection interval to cut idle wakeups (battery). Unchanged in 1.5 on
    // purpose (docs/POWER_V3.md C2): iOS may run its own parameters, and a request it accepts
    // could add latency to the first tap after idle. STATUS "conn" shows what was negotiated.
    // A fresh link during an update gets the fast update parameters; otherwise the relaxed idle
    // ones. This keeps a link that drops and comes back mid-update from falling back to slow.
    if (updateBusy())
      s->updateConnParams(desc->conn_handle, CONN_OTA_MIN, CONN_OTA_MAX, CONN_OTA_LAT, CONN_OTA_SUP);
    else
      s->updateConnParams(desc->conn_handle, CONN_IDLE_MIN, CONN_IDLE_MAX, CONN_IDLE_LAT, CONN_IDLE_SUP);
    gRadio.pushEvent(HUB_EV_CONNECT, desc->conn_handle, 23, nullptr, 0);  // MTU 23 until exchanged
    wakeLoop();
  }
  void onMTUChange(uint16_t MTU, ble_gap_conn_desc* desc) override {
    gRadio.pushEvent(HUB_EV_MTU, desc->conn_handle, MTU, nullptr, 0);
    wakeLoop();
  }
  void onDisconnect(NimBLEServer* s, ble_gap_conn_desc* desc) override {
    (void)s;
    // Programs and settings keep running: keep-awake and the loops do not need a phone.
    // loop() restarts advertising (advertiseOnDisconnect is off).
    portENTER_CRITICAL(&gSnapMux);
    for (uint8_t i = 0; i < gLinkCount; i++) {
      if (gLinkHandles[i] == desc->conn_handle) {
        gLinkHandles[i] = gLinkHandles[--gLinkCount];
        break;
      }
    }
    portEXIT_CRITICAL(&gSnapMux);
    if (gLinked > 0) gLinked = gLinked - 1;
    gDisconnects = gDisconnects + 1;
    gRadio.pushEvent(HUB_EV_DISCONNECT, desc->conn_handle, 0, nullptr, 0);  // 1.4.3 gives no reason
    otaOnDisconnect();                    // an interrupted firmware update pauses (resumable)
    wakeLoop();
  }
};

class TransmitCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* c) override {
    // "{hex}|{durationMs}": a user send, the newest wins. Not a command: the reply stays as it is.
    const NimBLEAttValue v = c->getValue();
    ChipCmd cmd;
    if (gOffPending) return;  // turning off: nothing goes on air any more
    if (!relayParseTransmitWrite((const char*)v.data(), v.length(), cmd)) return;
    if (xQueueSend(gCmdQueue, &cmd, 0) == pdTRUE) wakeLoop();
  }
};

class CommandCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* c, ble_gap_conn_desc* desc) override {
    // Parsed and answered here, before the write response goes out, so the app's STATUS read
    // right after sees this command's ok/error. loop() does the work.
    const NimBLEAttValue v = c->getValue();
    const uint16_t conn = desc ? desc->conn_handle : HUB_CONN_NONE;
    ChipCmd cmd;
    RelayReply reply;
    // sync_reset is accepted only from an AUTHED member connection (plan §8.5): tell the parser.
    portENTER_CRITICAL(&gSnapMux);
    gShadow.syncMember = syncConnIsMember(conn);
    portEXIT_CRITICAL(&gSnapMux);
    if (gOffPending) {
      relayReplyError(reply, "powering off");  // the board is turning off: nothing is queued
    } else if (relayParseCommand((const char*)v.data(), v.length(), gShadow, cmd, reply)) {
      cmd.conn = conn;
      if ((cmd.type == RELAY_CMD_POWER_OFF || cmd.type == RELAY_CMD_SET_RADIO_SLEEP) && otaBusy()) {
        relayReplyError(reply, "busy");  // an update is being received: finish (or abort) it first
      } else if (xQueueSend(gCmdQueue, &cmd, 0) == pdTRUE) {
        if (cmd.type == RELAY_CMD_POWER_OFF) gOffPending = true;  // later commands: "powering off"
        if (cmd.flags & RELAY_CMDF_PACKET) {
          if (cmd.type == RELAY_CMD_TX_LOOP) gShadow.haveTxLoopPacket = true;
          if (cmd.type == RELAY_CMD_WAND_LOOP) gShadow.haveWandLoopPacket = true;
        }
        wakeLoop();
      } else {
        relayReplyError(reply, "busy");
      }
    } else if (cmd.type == RELAY_CMD_SYNC_STATUS) {
      // No loop() work: arm the reply window so this connection's next STATUS read returns the
      // sync object (plan §8.5).
      portENTER_CRITICAL(&gSnapMux);
      gSyncStatusConn = conn;
      gSyncStatusUntil = millis() + SYNC_STATUS_WINDOW_MS;
      portEXIT_CRITICAL(&gSnapMux);
    }
    portENTER_CRITICAL(&gSnapMux);
    gReply = reply;
    portEXIT_CRITICAL(&gSnapMux);
  }
};

class StatusCallbacks : public NimBLECharacteristicCallbacks {
  void onRead(NimBLECharacteristic* c, ble_gap_conn_desc* desc) override {
    // The chip's state merged with the last command's reply, plus the reading phone's link
    // parameters (diagnostic "conn"). Formatted outside the lock; static buffer (the NimBLE
    // task's stack is small, and only that task reads characteristics).
    static char buf[512];
    RelaySnapshot s;
    RelayReply r;
    const uint16_t conn = desc ? desc->conn_handle : HUB_CONN_NONE;
    bool wantSync = false;
    portENTER_CRITICAL(&gSnapMux);
    s = gSnap;
    r = gReply;
    if (gSyncSnapValid && conn != HUB_CONN_NONE && conn == gSyncStatusConn &&
        (int32_t)(gSyncStatusUntil - millis()) > 0) {
      wantSync = true;
      gSyncStatusConn = HUB_CONN_NONE;  // once
    }
    HubStatus hs;
    if (wantSync) hs = gSyncSnap;
    portEXIT_CRITICAL(&gSnapMux);
    if (wantSync) {
      // sync_status was asked on this connection within the last 3 s: return the sync object.
      const size_t n = relayFormatSyncStatus(hs, buf, sizeof(buf));
      c->setValue((const uint8_t*)buf, n);
      return;
    }
    RelayLinkInfo link;
    memset(&link, 0, sizeof(link));
    if (desc && desc->conn_itvl != 0) {
      link.valid = true;
      link.itvl = desc->conn_itvl;
      link.latency = desc->conn_latency;
      link.timeout = desc->supervision_timeout;
    }
    const uint32_t uptimeS = (uint32_t)(esp_timer_get_time() / 1000000LL);
    const size_t n =
        relayFormatStatus(s, r, uptimeS, MM_RELAY_PROTO, MM_FW_VERSION, MM_BOARD_LABEL, link, buf, sizeof(buf));
    c->setValue((const uint8_t*)buf, n);
  }
};

class CatalogCallbacks : public NimBLECharacteristicCallbacks {
  void onRead(NimBLECharacteristic* c) override {
    setText(c, EMPTY_CATALOG);
  }
};

// ---- Power-off (loop() only) -------------------------------------------------------------
// The board stops transmitting at once, shows the off frame on a lit screen, waits for PRG to be
// released (PRG held during a later RST would start the ROM's download mode: looks dead, keeps
// draining), gives the app time to read STATUS, disconnects every phone with reason 0x15 (power
// off: the phone sees the drop at once instead of after the supervision timeout), saves a setting
// picked in the last seconds, and sleeps until RST (shutdown.h). reason: MmOffReason.
static void beginPowerOff(uint8_t reason, uint32_t now) {
  if (gOffStage != OFF_NONE) return;
  gOffPending = true;
  gEngine.halt();
  AdvState off;
  memset(&off, 0, sizeof(off));
  advApply(off);           // ADV_OFF: advManage() is not called again
  if (STATUS_LED >= 0) digitalWrite(STATUS_LED, LOW);
  gLedOn = false;
  otaCancelRestart();      // a finished update starts at the next RST instead
  gOffStage = OFF_NOTICE;
  gOffLit = false;
#if MM_HELTEC_V3
  gOffLit = screenLit();
  const bool held = reason == MM_OFF_BUTTON && screenPrgDown();
  screenShowOff(reason == MM_OFF_LOW ? SCREEN_OFFST_LOW : (held ? SCREEN_OFFST_RELEASE : SCREEN_OFFST_GOING));
  if (held) gOffStage = OFF_WAIT_RELEASE;
#else
  (void)reason;
#endif
  gOffStageMs = now;
  publishSnapshot();
}

// Right after otaLoop(): runs the sequence; true while it does (loop() then does nothing else).
static bool offService(uint32_t now) {
  if (gOffStage == OFF_NONE) return false;
  otaCancelRestart();      // an update finishing meanwhile does not restart the board either
  ChipCmd cmd;
  while (xQueueReceive(gCmdQueue, &cmd, 0) == pdTRUE) {}  // dropped
#if MM_HELTEC_V3
  screenPoll();            // PRG debounce (the release), panel power; no page steps, no timeout
  if (screenFrameDue()) {
    ScreenInputs in;
    memset(&in, 0, sizeof(in));
    in.linked = gLinked > 0;
    screenDraw(in);
  }
#endif
  publishSnapshot();       // a STATUS read during the grace still works
  switch (gOffStage) {
    case OFF_WAIT_RELEASE:
#if MM_HELTEC_V3
      if (!screenPrgDown() || now - gOffStageMs >= POWER_OFF_RELEASE_MAX_MS) {
        screenShowOff(SCREEN_OFFST_GOING);
        gOffStage = OFF_NOTICE;
        gOffStageMs = now;
      }
#endif
      break;
    case OFF_NOTICE:
      if (now - gOffStageMs >= (gOffLit ? POWER_OFF_NOTICE_MS : POWER_OFF_GRACE_MS)) {
        uint16_t handles[MAX_LINKS];
        uint8_t n;
        portENTER_CRITICAL(&gSnapMux);
        n = gLinkCount;
        memcpy(handles, gLinkHandles, sizeof(handles));
        portEXIT_CRITICAL(&gSnapMux);
        for (uint8_t i = 0; i < n; i++) gServer->disconnect(handles[i], BLE_ERR_RD_CONN_TERM_PWROFF);
        gOffStage = OFF_DISCONNECT;
        gOffStageMs = now;
      }
      break;
    case OFF_DISCONNECT:
      if (gLinked == 0 || now - gOffStageMs >= POWER_OFF_LINK_WAIT_MS) gOffStage = OFF_SLEEP;
      break;
    default:
      break;
  }
  if (gOffStage == OFF_SLEEP) {
    if (gHubStarted) gHub.flushNow(millis());  // the hub's dirty records + due NVS, before deep sleep
#if MM_HELTEC_V3
    powerFlushSaves();     // a capacity / cutoff picked in the last seconds
#endif
    mmDeepSleepForever();  // never returns
  }
  return true;
}

// ---- Restart (loop() only) ---------------------------------------------------------------
// Every phone is told the link ends (instead of waiting out the supervision timeout), a setting
// picked in the last seconds is saved, then the chip restarts. The app relinks by itself.
static void restartNow() {
  uint16_t handles[MAX_LINKS];
  uint8_t n;
  portENTER_CRITICAL(&gSnapMux);
  n = gLinkCount;
  memcpy(handles, gLinkHandles, sizeof(handles));
  portEXIT_CRITICAL(&gSnapMux);
  for (uint8_t i = 0; i < n; i++) gServer->disconnect(handles[i], BLE_ERR_REM_USER_CONN_TERM);
  const uint32_t start = millis();
  while (gLinked > 0 && millis() - start < RESTART_LINK_WAIT_MS) delay(10);
  if (gHubStarted) gHub.flushNow(millis());  // the hub's state, before the radio restart
#if MM_TPAGER
  tpBeforeOff();                              // the SD buffer, pager settings
#endif
#if MM_X3
  x3BeforeOff();                              // X3 settings, the update kept
#endif
#if MM_HELTEC_V3
  powerFlushSaves();
#endif
  if (STATUS_LED >= 0) digitalWrite(STATUS_LED, LOW);
  esp_restart();  // never returns
}

// A firmware update is being received, or one finished and restarts the board by itself (its
// reply still going out): a due restart waits for it.
static bool restartHeld() { return otaBusy() || otaNextDueMs(millis()) != 0xFFFFFFFFu; }

// A restart RESTART_GRACE_MS from now (0 means none, so never 0).
static void restartSoon() {
  gRestartAt = millis() + RESTART_GRACE_MS;
  if (gRestartAt == 0) gRestartAt = 1;
}

// After the commands: the modem-sleep guard, and a restart that is due.
static void restartService(uint32_t now) {
  // A phone linked this boot (also one already gone): the radio works (once; not mid-send).
  if ((gLinked > 0 || gDisconnects != 0) && !gEngine.timedJob()) btSleepLinked();
  if (btSleepTakeTrip()) gRestartWhenIdle = true;  // stored; the next boot starts without modem sleep
  if (gRestartWhenIdle && gRestartAt == 0 && gLinked == 0 && gEngine.program == RELAY_PROG_NONE &&
      gEngine.job.type == RELAY_JOB_NONE) {
    gRestartAt = now ? now : 1;  // nobody is linked and nothing runs: nothing is lost
  }
  if (gRestartAt != 0 && (int32_t)(now - gRestartAt) >= 0 && !restartHeld()) restartNow();
}

// ---- Setup / loop --------------------------------------------------------------------
void setup() {
  setCpuFrequencyMhz(80); // first: plenty for BLE (its 80 MHz APB clock is the floor); ~half the draw of 240 MHz.
  mmReleaseSleepHolds();  // pads held by a previous sleep (none after RST; after a restart, yes)
  gLoopTask = xTaskGetCurrentTaskHandle();  // Arduino runs setup() and loop() in loopTask
#if MM_HELTEC_V3
  screenBegin(SCREEN_ON_MS, DEVICE_NAME); // the OLED's Vext rail off from boot, PRG interrupt
  uartRelease();                          // UART0 pads off the unpowered CP2102 (MM_UART_RELEASE), USB hint
  loraSleep();                            // the unused SX1262 out of standby (MM_LORA_SLEEP)
  powerBegin(BATTERY_MAH);                // capacity + cutoff (NVS, read only), first reading in 100 ms
  const esp_reset_reason_t reset = esp_reset_reason();
  if (powerBootCheck(reset)) {            // battery below cutoff + 0.10 V after RST / power-on: stay off
    // After a brownout the panel is not lit (it could brown out again); otherwise 2 s of "TOO LOW
    // TO START", and PRG during them starts the board anyway.
    if (reset == ESP_RST_BROWNOUT || !screenBootLowNotice()) mmDeepSleepForever();
  }
  btSleepBegin(reset);                    // the modem-sleep setting (+ crash / no-link boot rules), before NimBLE starts
#endif
  if (STATUS_LED >= 0) pinMode(STATUS_LED, OUTPUT);
  if (STATUS_LED >= 0) digitalWrite(STATUS_LED, LOW);

  RelaySettings defaults;
  defaults.wakeMs = DEFAULT_WAKE_MS;
  defaults.cmdMs = DEFAULT_CMD_MS;
  defaults.starMs = DEFAULT_STAR_MS;
  defaults.pingMs = PING_MS;
  defaults.powerLevel = DEFAULT_POWER_LEVEL;
  defaults.interleave = false;
  uint32_t loopDefault = LOOP_DEFAULT_MS;
#if MM_TPAGER
  tpSetup(defaults, loopDefault);         // pager: rails, screen, keyboard, wheel, battery, saved timing, boot readout
#endif
#if MM_X3
  x3Setup(defaults, loopDefault);         // X3: e-paper boot screen, buttons, battery gauge, saved timing
#endif
  gEngine.begin(defaults, loopDefault);
  relayReplyOk(gReply);
  gEngine.snapshot(gSnap);
  gShadow.hasBattery = MM_HELTEC_V3;      // set_low_cutoff: Heltec V3 only
  gCmdQueue = xQueueCreate(CMD_QUEUE_DEPTH, sizeof(ChipCmd));

  // Mount the sync library store (LittleFS on the stock 'spiffs' partition, amendment A1). This
  // formats the partition once on the first boot after the 1.x upgrade, before NimBLE starts, so
  // no link or burst is affected. A failed mount leaves the DB DB_FAILED: transmit is unaffected.
#if MM_TPAGER
  tpStage(TPS_STORAGE);
#endif
  const bool fsOk = gStorage.begin();
  gKv.begin();

#if MM_TPAGER
  tpStage(TPS_BLE);
#endif
  NimBLEDevice::init(DEVICE_NAME);
  NimBLEDevice::setMTU(247);              // larger packets for firmware updates from the app
  NimBLEDevice::setPower(LINK_POWER);     // default (the link); advertising power is set per advert
  btSleepStart();                         // modem-sleep guard (Heltec V3 builds with the wrap)
  gShadow.hasRadioSleep = mmBtSleepAvailable();  // set_radio_sleep: only where the setting exists
  gShadow.hasHubScan = true;              // set_hub_scan (2.1)

  gServer = NimBLEDevice::createServer();
  gServer->setCallbacks(new ServerCallbacks());
  gServer->advertiseOnDisconnect(false);  // loop()'s advertising manager decides

  NimBLEService* svc = gServer->createService(SERVICE_UUID);
  NimBLECharacteristic* tx = svc->createCharacteristic(
      TRANSMIT_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
  tx->setCallbacks(new TransmitCallbacks());
  NimBLECharacteristic* cmd = svc->createCharacteristic(
      COMMAND_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
  cmd->setCallbacks(new CommandCallbacks());
  NimBLECharacteristic* status = svc->createCharacteristic(STATUS_UUID, NIMBLE_PROPERTY::READ);
  status->setCallbacks(new StatusCallbacks());
  setText(status, "{\"ok\":true}");  // replaced by onRead() on every read
  NimBLECharacteristic* catalog = svc->createCharacteristic(CATALOG_UUID, NIMBLE_PROPERTY::READ);
  catalog->setCallbacks(new CatalogCallbacks());
  setText(catalog, EMPTY_CATALOG);
  hubNimbleSetup(svc, &gRadio);           // SYNC characteristic (A7830006), before svc->start()
  gRadio.begin(wakeLoop);                 // the RX MessageBuffer (4 KB heap, once)
  gRadio.setServer(gServer);
  otaSetup(svc);                          // OTA characteristic (A7830007)

  svc->start();

  gAdv = NimBLEDevice::getAdvertising();
  memset(&gAdvNow, 0, sizeof(gAdvNow));

  // ---- Sync hub: library store + node (NimBLE is up, so the RF RNG and the MAC are available) ----
  // The index is sized from the largest free heap block after every other buffer (spec §4.4) and
  // allocated last; on failure it halves down to the floor, then the DB starts DB_FAILED.
#if MM_TPAGER
  tpStage(TPS_HUB);
#endif
  const uint32_t capMax = (MM_HELTEC_V3 || MM_TPAGER) ? HUB_CAP_MAX_S3 : HUB_CAP_MAX_CLASSIC;
  uint32_t cap = hubIndexCap(heap_caps_get_largest_free_block(MALLOC_CAP_8BIT), capMax);
  gIndexMem = nullptr;
  while (cap >= HUB_CAP_MIN) {
    gIndexMem = (uint32_t*)heap_caps_malloc(cap * HUB_INDEX_ENTRY_BYTES, MALLOC_CAP_8BIT);
    if (gIndexMem) break;
    cap /= 2;
  }
  gIndexBytes = gIndexMem ? cap * HUB_INDEX_ENTRY_BYTES : 0;

  HubDbConfig dbc;
  memset(&dbc, 0, sizeof(dbc));
  dbc.storage = &gStorage;
  dbc.kv = &gKv;
  dbc.gate = &gGate;
  dbc.rng = &gRng;
  dbc.indexMem = gIndexMem;
  dbc.indexBytes = gIndexBytes;
  dbc.dirtyMem = gDirtyMem;
  dbc.dirtyBytes = sizeof(gDirtyMem);
  dbc.ckptMem = gCkptMem;
  dbc.ckptBytes = sizeof(gCkptMem);
  dbc.ioMem = gIoMem;
  dbc.ioBytes = sizeof(gIoMem);
  dbc.fsTotalBytes = fsOk ? gStorage.totalBytes() : 0;
  dbc.liveMaxBytes = 0;  // hubLiveMaxBytes(fsTotalBytes)
  dbc.keyHash = nullptr;
  dbc.policy = HUB_POLICY_PRODUCTION;
  gDb.begin(dbc, millis());

  HubConfig hc;
  uint8_t mac[6];
  memcpy(mac, NimBLEDevice::getAddress().getNative(), 6);
  hc.deviceId = hubDeviceId(mac, true);   // getNative() is least-significant first
  hc.bootId = (uint16_t)esp_random();
  hc.version = MM_FW_VERSION " " MM_SYNC_BOARD;
  hc.name = DEVICE_NAME;
  hc.policy = HUB_POLICY_PRODUCTION;
  HubPorts hp;
  memset(&hp, 0, sizeof(hp));
  hp.db = &gDb;
  hp.radio = &gRadio;
  hp.gate = &gGate;
  hp.clock = &gClock;
  hp.rng = &gRng;
  hp.self = &gSelf;
  hp.sched = &gSched;
  hp.trace = nullptr;
  gHub.begin(hc, hp, millis());
  gHubStarted = true;
  hubScanBegin(&gHub, MM_HEARD_HOOK);  // the saved setting (off by default; the pager: on)
#if MM_TPAGER
  if (gTpSafe) gHsEnabled = false;     // safe start: no scan this start (the saved setting is kept)
#endif
  gOtaBeforeRestart = []() {             // flush before the post-update restart
    gHub.flushNow(millis());
#if MM_TPAGER
    tpBeforeOff();
#endif
#if MM_X3
    x3BeforeOff();
#endif
  };
#if MM_TPAGER
  gOtaLayoutOk = gTpBoot.otaOk;           // no Bluetooth update under the M5 Launcher's layout
#endif
#if MM_X3
  gOtaLayoutOk = gX3Boot.otaOk;           // no Bluetooth update under the M5 Launcher's layout
#endif

  gIdleSince = millis();
  advManage(gIdleSince, 0);  // idle, fast (now the heartbeat can carry the SYNC flag)
#if MM_TPAGER
  tpStage(TPS_LOOP);
#endif
}

void loop() {
  otaLoop();  // button arming, lost-link abort, restart after a firmware update
  if (offService(millis())) {  // turning off: nothing else runs
    ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(POWER_OFF_LOOP_MS));
    return;
  }
  if (updateBusy()) {  // a firmware update: everything else stops once, as it starts
    if (!gUpdPaused) updatePause();
  } else if (gUpdPaused) {  // the update ended (aborted/failed): relax the link again
    gUpdPaused = false;
    connParamsAll(CONN_IDLE_MIN, CONN_IDLE_MAX, CONN_IDLE_LAT, CONN_IDLE_SUP);
  }
  // A phone left: advertise fast again for a while so it (or another) relinks quickly.
  const uint32_t disconnects = gDisconnects;
  if (disconnects != gSeenDisconnects) {
    gSeenDisconnects = disconnects;
    gIdleSince = millis();
  }

  // The phone's commands, oldest first (the newest send wins), then the clock. Power commands
  // are the sketch's; the rest is the engine's.
  ChipCmd cmd;
  while (xQueueReceive(gCmdQueue, &cmd, 0) == pdTRUE) {
    if (cmd.type == RELAY_CMD_POWER_OFF) {
      beginPowerOff(MM_OFF_APP, millis());  // the rest of the queue is dropped by offService()
      return;
    }
#if MM_HELTEC_V3
    if (cmd.type == RELAY_CMD_SET_CUTOFF) {
      powerSetCutoff((int32_t)cmd.ms, millis());
      continue;
    }
#endif
    if (cmd.type == RELAY_CMD_SET_RADIO_SLEEP) {
      // Applies at boot only: restart once the app has read this command's STATUS. A choice the
      // radio already runs cancels a pending restart (an earlier choice's, or the guard's).
      if (btSleepSet(cmd.en)) {
        restartSoon();
      } else {
        gRestartAt = 0;
        gRestartWhenIdle = false;
      }
      continue;
    }
    if (cmd.type == RELAY_CMD_SET_HUB_SCAN) {  // the hub scanner on / off (saved; applies now)
      hubScanSetEnabled(cmd.en);
#if MM_TPAGER
      gSdbSetDirty = true;  // the card's settings.txt keeps the scanner switch
#endif
      continue;
    }
    if (cmd.type == RELAY_CMD_SYNC_RESET) {  // an AUTHED member asked to reset the library copy
      gHub.syncReset(cmd.conn, millis());
      continue;
    }
    if (updateBusy()) continue;  // nothing goes on air while an update is written
    gEngine.apply(cmd, millis());
  }
  gEngine.service(millis());
  restartService(millis());

  const uint32_t now = millis();
  const int linked = gLinked;
  if (gEngine.sent != gSeenSent) {  // a job went on air: one LED flash (+ the screen's LAST PACKET)
    gSeenSent = gEngine.sent;
    gLedFlashWanted = true;
#if MM_HELTEC_V3
    const RelayStarted& st = gEngine.started;
    screenNotePacket(st.bytes, st.len, st.ms, st.wake, st.kind);
#endif
  }
  advManage(now, linked);
  gHub.service(now);  // sync work within its budgets (callbacks only enqueued; flash only through the gate)
  bool scanPause = gEngine.timedJob() || updateBusy();
#if MM_TPAGER
  scanPause = scanPause || droidBusy();  // a droid client link owns the radio; resume scanning after
#endif
  hubScanService(now, scanPause);  // listen between bursts; new show packets to the hub
  ledService(now, linked);
#if MM_TPAGER
  if (tpLoop(now)) {                  // SETTINGS > POWER OFF pressed twice
    beginPowerOff(MM_OFF_BUTTON, millis());
    return;
  }
#endif
#if MM_X3
  if (x3Loop(now)) {                  // POWER held 2 s, or SETTINGS > POWER OFF
    beginPowerOff(MM_OFF_BUTTON, millis());
    return;
  }
#endif

#if MM_HELTEC_V3
  screenPoll(); // PRG button, screen power + timeout
  powerPoll(millis(), screenLit(), gEngine.job.type != RELAY_JOB_NONE, linked > 0);  // battery, runtime model, cutoff
  if (screenTakePowerOffRequest()) {  // PRG held 2 s on the POWER page
    beginPowerOff(MM_OFF_BUTTON, millis());
    return;
  }
  if (powerTakeCutoff()) {            // the battery reached the cutoff: off at once (a job on air is cut short)
    beginPowerOff(MM_OFF_LOW, millis());
    return;
  }
  if (screenFrameDue()) {
    ScreenInputs in;
    memset(&in, 0, sizeof(in));
    in.linked = linked > 0;
    in.program = gEngine.program;
    in.programIntervalMs = gEngine.loopIntervalMs();
    const RelayJob& job = gEngine.job;
    if (job.type == RELAY_JOB_NORMAL || job.type == RELAY_JOB_RAW) {
      in.txState = job.phase == RELAY_PHASE_WAKE ? SCREEN_TX_WAKE : SCREEN_TX_SEND;
      in.txPermille = gEngine.phasePermille(millis());
    } else {
      in.txState = SCREEN_TX_IDLE;  // nothing on air, or the keep-awake stream (STATUS line 2 says so)
    }
    screenDraw(in);
  }
#endif

  publishSnapshot();

  // The sync-status shadow (STATUS reads and the screen): the node's status plus the sketch's heap
  // figures, copied under the lock so the NimBLE task can read it (plan §8.2 step 7).
  {
    HubStatus hs;
    gHub.status(&hs, now);
    hs.heapFree = ESP.getFreeHeap();
    hs.heapMin = ESP.getMinFreeHeap();
    portENTER_CRITICAL(&gSnapMux);
    gSyncSnap = hs;
    gSyncSnapValid = true;
    portEXIT_CRITICAL(&gSnapMux);
  }

  // On-change heartbeat: the hub sends one when its own battery %, charging or state bits move
  // (plan §8.2 step 8). A compact signature of what the heartbeat carries drives it.
  {
    static uint32_t lastSelfSig = 0xFFFFFFFFu;
    HubSelf self;
    gSelf.read(&self);
    const uint32_t sig = ((uint32_t)(uint8_t)self.battPct) | ((uint32_t)(uint8_t)(self.charging + 1) << 8) |
                         ((uint32_t)(self.state & 0x3F) << 16);
    if (sig != lastSelfSig) {
      lastSelfSig = sig;
      gHub.selfChanged(now);
    }
  }

  // Sleep until the next deadline; a command, a connect/disconnect or PRG wakes us sooner.
  const uint32_t after = millis();
  uint32_t waitMs = LOOP_MAX_SLEEP_MS;
  const uint32_t engineMs = gEngine.msUntilDue(after);
  if (engineMs < waitMs) waitMs = engineMs;
  const uint32_t ledMs = ledNextMs(after, linked);
  if (ledMs < waitMs) waitMs = ledMs;
  if (linked == 0 && gEngine.job.type == RELAY_JOB_NONE && after - gIdleSince < IDLE_FAST_WINDOW_MS) {
    const uint32_t slowMs = IDLE_FAST_WINDOW_MS - (after - gIdleSince);  // idle advertising slows down
    if (slowMs < waitMs) waitMs = slowMs;
  }
#if MM_HELTEC_V3
  const uint32_t screenMs = screenNextDueMs(after);
  if (screenMs < waitMs) waitMs = screenMs;
  const uint32_t powerMs = powerNextDueMs(after);
  if (powerMs < waitMs) waitMs = powerMs;
#endif
  const uint32_t otaMs = otaNextDueMs(after);
  if (otaMs < waitMs) waitMs = otaMs;
  const uint32_t syncMs = gHub.nextDueMs(after);  // 0 = more sync work now; else the next task
  if (syncMs < waitMs) waitMs = syncMs;
#if MM_TPAGER
  const uint32_t pagerMs = tpNextMs(after);
  if (pagerMs < waitMs) waitMs = pagerMs;
#endif
#if MM_X3
  const uint32_t x3Ms = x3NextMs(after);
  if (x3Ms < waitMs) waitMs = x3Ms;
#endif
  const uint32_t scanMs = hubScanNextMs(after);
  if (scanMs < waitMs) waitMs = scanMs;
  if (gRestartAt != 0) {
    const int32_t restartMs = (int32_t)(gRestartAt - after);
    const uint32_t r = restartMs > 0 ? (uint32_t)restartMs : (restartHeld() ? RESTART_HELD_POLL_MS : 1);
    if (r < waitMs) waitMs = r;
  }
  if (waitMs < 1) waitMs = 1;
  ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(waitMs));
}
