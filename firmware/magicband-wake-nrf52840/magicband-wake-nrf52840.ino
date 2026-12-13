// MagicBand strip wake board: a Seeed Studio XIAO nRF52840 that does the low-power listening for
// the XIAO ESP32-S3 strip, which sleeps in deep sleep meanwhile.
//
// It scans for two things:
//   - a park packet (manufacturer data with Disney's company id, bytes 83 01), and
//   - the Magic Maker app's wake call (service UUID 3F040010-74B3-44E0-ADD8-BD9661C7E3FA, which
//     the app advertises while its LED strip settings page is open).
// On either it raises WAKE (D0 here, to the S3's wake pin) and keeps it high until nothing has
// been heard for HOLD_MS. Park packets also go down the UART line (D6 here = Serial1 TX, to the
// S3's uart pin) as "P <rssi> <hex>\n"; the app's call goes as "A\n". The packet that raised WAKE
// is sent again every REPLAY_EVERY_MS for REPLAY_MS, so the S3 gets it once it has started.
//
// Board: Seeed nRF52 Boards (non-mbed), "Seeed XIAO nRF52840". Library: Bluefruit (in the core).

#include <bluefruit.h>

static const uint8_t WAKE_PIN = D0;
static const uint16_t SCAN_INTERVAL_MS = 100;  // the radio listens SCAN_WINDOW_MS of every
static const uint16_t SCAN_WINDOW_MS = 50;     // SCAN_INTERVAL_MS (half the time)
static const uint32_t HOLD_MS = 3000;
static const uint32_t REPLAY_MS = 1500;
static const uint32_t REPLAY_EVERY_MS = 250;
static const uint32_t SAME_PACKET_GAP_MS = 200;  // an identical packet is passed on at most this often

// 3F040010-74B3-44E0-ADD8-BD9661C7E3FA, least significant byte first (Bluefruit's order).
static const uint8_t WAKE_UUID_LE[16] = {0xFA, 0xE3, 0xC7, 0x61, 0x96, 0xBD, 0xD8, 0xAD,
                                         0xE0, 0x44, 0xB3, 0x74, 0x10, 0x00, 0x04, 0x3F};
static BLEUuid wakeUuid(WAKE_UUID_LE);

struct Item {
    uint8_t kind;  // 'P' park packet, 'A' app wake call
    int8_t rssi;
    uint8_t len;
    uint8_t data[31];
};
static QueueHandle_t itemQ;

static void scanCallback(ble_gap_evt_adv_report_t* report) {
    Item it;
    uint8_t msd[32];
    const uint8_t n = Bluefruit.Scanner.parseReportByType(report, BLE_GAP_AD_TYPE_MANUFACTURER_SPECIFIC_DATA,
                                                         msd, sizeof(msd));
    if (n >= 3 && msd[0] == 0x83 && msd[1] == 0x01) {
        it.kind = 'P';
        it.len = n > sizeof(it.data) ? sizeof(it.data) : n;
        memcpy(it.data, msd, it.len);
        it.rssi = report->rssi;
        xQueueSend(itemQ, &it, 0);
    } else if (Bluefruit.Scanner.checkReportForUuid(report, wakeUuid)) {
        it.kind = 'A';
        it.len = 0;
        it.rssi = report->rssi;
        xQueueSend(itemQ, &it, 0);
    }
    Bluefruit.Scanner.resume();
}

static bool waking = false;
static uint32_t lastHeardMs = 0;
static uint32_t raisedMs = 0;
static uint32_t lastReplayMs = 0;
static Item trigger;
static Item lastSent;
static uint32_t lastSentMs = 0;

static void sendLine(const Item& it) {
    if (it.kind == 'A') {
        Serial1.print("A\n");
        return;
    }
    char line[8 + 2 * sizeof(it.data) + 2];
    int o = snprintf(line, sizeof(line), "P %d ", it.rssi);
    for (int i = 0; i < it.len; i++) o += snprintf(line + o, sizeof(line) - o, "%02X", it.data[i]);
    line[o++] = '\n';
    Serial1.write((const uint8_t*)line, o);
}

static bool sameItem(const Item& a, const Item& b) {
    return a.kind == b.kind && a.len == b.len && !memcmp(a.data, b.data, a.len);
}

static void raise(const Item& it, uint32_t now) {
    if (!waking) {
        waking = true;
        raisedMs = now;
        lastReplayMs = now;
        trigger = it;
        Serial1.begin(115200);  // only while WAKE is high: the UART costs current when idle
        digitalWrite(WAKE_PIN, HIGH);
    }
    lastHeardMs = now;
}

static void lower() {
    waking = false;
    digitalWrite(WAKE_PIN, LOW);
    Serial1.flush();
    Serial1.end();
}

void setup() {
    pinMode(WAKE_PIN, OUTPUT);
    digitalWrite(WAKE_PIN, LOW);
    itemQ = xQueueCreate(16, sizeof(Item));

    Bluefruit.autoConnLed(false);
    Bluefruit.begin(0, 1);  // no peripheral links, one central (scanning)
    Bluefruit.Scanner.setRxCallback(scanCallback);
    Bluefruit.Scanner.restartOnDisconnect(true);
    Bluefruit.Scanner.useActiveScan(false);
    Bluefruit.Scanner.setIntervalMS(SCAN_INTERVAL_MS, SCAN_WINDOW_MS);
    Bluefruit.Scanner.start(0);  // scan forever
}

void loop() {
    Item it;
    // Blocks with the CPU asleep until something is heard or 100 ms pass.
    if (xQueueReceive(itemQ, &it, pdMS_TO_TICKS(100)) == pdTRUE) {
        const uint32_t now = millis();
        raise(it, now);
        if (!sameItem(it, lastSent) || now - lastSentMs >= SAME_PACKET_GAP_MS) {
            sendLine(it);
            lastSent = it;
            lastSentMs = now;
        }
    }
    if (!waking) return;
    const uint32_t now = millis();
    if (now - raisedMs < REPLAY_MS && now - lastReplayMs >= REPLAY_EVERY_MS) {
        lastReplayMs = now;
        sendLine(trigger);
    }
    if (now - lastHeardMs >= HOLD_MS) lower();
}
