// tpager_nfc.h - the pager's NFC reader (ST25R3916 on the shared SPI bus, CS 39, IRQ 5): reads the
// type and UID of a MagicBand or any other tag held to the back of the pager (MM_TPAGER).
//
// Uses lewisxhe/ST25R3916-NFC-RFAL v1.0.1 (the library LilyGO's own pager code uses), set up as its
// Polling example does: NFC-A / B / F / V / ST25TB, one device, 1 s poll cycle. The reader is
// powered (expander NFC_EN) only while the NFC page is reading; off, it draws nothing.
#pragma once

#include "tpager_hw.h"

#if MM_TPAGER

#include <rfal_rfst25r3916.h>
#include <rfal_nfc.h>

static RfalRfST25R3916Class gTpNfcRf(&SPI, TP_NFC_CS, TP_NFC_INT);
static RfalNfcClass gTpNfc(&gTpNfcRf);
static rfalNfcDiscoverParam gTpNfcParam;
static bool gTpNfcOn = false;
static bool gTpNfcReported = false;
static bool gTpNfcFailed = false;  // the chip did not answer

struct TpTag {
  uint32_t at;      // millis() of the last read
  uint8_t  type;    // rfalNfcDevType
  uint8_t  uidLen;
  uint8_t  uid[10];
  uint16_t reads;
};
static const uint8_t TP_TAGS = 16;
static TpTag gTpTags[TP_TAGS];
static uint8_t gTpTagCount = 0;
static uint32_t gTpTagReads = 0;
// Called for every read: the app (SD log). New: first read of this UID since boot.
static void (*gTpNfcHook)(const TpTag& t, bool isNew) = nullptr;

static const char* tpNfcTypeName(uint8_t t) {
  switch (t) {
    case RFAL_NFC_LISTEN_TYPE_NFCA: return "NFC-A";
    case RFAL_NFC_LISTEN_TYPE_NFCB: return "NFC-B";
    case RFAL_NFC_LISTEN_TYPE_NFCF: return "NFC-F";
    case RFAL_NFC_LISTEN_TYPE_NFCV: return "NFC-V";
    case RFAL_NFC_LISTEN_TYPE_ST25TB: return "ST25TB";
    default: return "OTHER";
  }
}

static void tpNfcNotify(rfalNfcState st) {
  if (st == RFAL_NFC_STATE_POLL_SELECT) {
    rfalNfcDevice* list = nullptr;
    uint8_t n = 0;
    if (gTpNfc.rfalNfcGetDevicesFound(&list, &n) == ST_ERR_NONE) (void)gTpNfc.rfalNfcSelect(0);
  } else if (st == RFAL_NFC_STATE_START_DISCOVERY) {
    gTpNfcReported = false;
  }
}

static void tpNfcDiscover() {
  gTpNfcReported = false;
  (void)gTpNfc.rfalNfcDiscover(&gTpNfcParam);
}

static bool tpNfcStart() {
  if (gTpNfcOn) return true;
  tpNfcPower(true);
  delay(10);
  if (gTpNfc.rfalNfcInitialize() != ST_ERR_NONE) {
    tpNfcPower(false);
    gTpNfcFailed = true;
    return false;
  }
  gTpNfcFailed = false;
  memset(&gTpNfcParam, 0, sizeof(gTpNfcParam));
  gTpNfcParam.compMode = RFAL_COMPLIANCE_MODE_NFC;
  gTpNfcParam.techs2Find = (RFAL_NFC_POLL_TECH_A | RFAL_NFC_POLL_TECH_B | RFAL_NFC_POLL_TECH_F |
                            RFAL_NFC_POLL_TECH_V | RFAL_NFC_POLL_TECH_ST25TB);
  gTpNfcParam.totalDuration = 1000U;
  gTpNfcParam.devLimit = 1U;
  gTpNfcParam.nfcfBR = RFAL_BR_212;
  gTpNfcParam.ap2pBR = RFAL_BR_424;
  gTpNfcParam.notifyCb = tpNfcNotify;
  gTpNfcParam.wakeupConfigDefault = true;
  gTpNfcOn = true;
  tpNfcDiscover();
  return true;
}

static void tpNfcStop() {
  if (!gTpNfcOn) return;
  (void)gTpNfc.rfalNfcDeactivate(false);
  gTpNfcOn = false;
  tpNfcPower(false);
}

static void tpNfcNote(const rfalNfcDevice* dev, uint32_t now) {
  const uint8_t n = dev->nfcidLen > 10 ? 10 : dev->nfcidLen;
  gTpTagReads++;
  for (uint8_t i = 0; i < gTpTagCount; i++) {
    TpTag& t = gTpTags[i];
    if (t.type == (uint8_t)dev->type && t.uidLen == n && memcmp(t.uid, dev->nfcid, n) == 0) {
      t.at = now;
      t.reads++;
      if (gTpNfcHook) gTpNfcHook(t, false);
      return;
    }
  }
  // New: at the front (the newest first), the oldest drops off when full.
  if (gTpTagCount < TP_TAGS) gTpTagCount++;
  memmove(&gTpTags[1], &gTpTags[0], sizeof(TpTag) * (gTpTagCount - 1));
  TpTag& t = gTpTags[0];
  t.at = now;
  t.type = (uint8_t)dev->type;
  t.uidLen = n;
  memcpy(t.uid, dev->nfcid, n);
  t.reads = 1;
  if (gTpNfcHook) gTpNfcHook(t, true);
}

// Loop, while the reader is on.
static void tpNfcService(uint32_t now) {
  if (!gTpNfcOn) return;
  gTpNfc.rfalNfcWorker();
  switch (gTpNfc.rfalNfcGetState()) {
    case RFAL_NFC_STATE_ACTIVATED:
      if (!gTpNfcReported) {
        rfalNfcDevice* dev = nullptr;
        if (gTpNfc.rfalNfcGetActiveDevice(&dev) == ST_ERR_NONE && dev) tpNfcNote(dev, now);
        gTpNfcReported = true;
        (void)gTpNfc.rfalNfcDeactivate(true);
      }
      break;
    case RFAL_NFC_STATE_IDLE:
      tpNfcDiscover();
      break;
    default:
      break;
  }
}

static bool tpNfcOn() { return gTpNfcOn; }

#endif  // MM_TPAGER
