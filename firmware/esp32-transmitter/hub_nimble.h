// MagicMaker sync hub, phase P2 integration: the SYNC characteristic A7830006 and its NimBLE glue
// (docs/SYNC_P2_FIRMWARE_PLAN.md §8.1). This is the only integration file with NimBLE types; the
// sketch includes it from the .ino only.
//
// The NimBLE host task runs the characteristic and server callbacks; they ONLY copy the event into
// a FreeRTOS MessageBuffer and wake loop() (no flash, no advertising, no notify, no malloc). loop()
// drains the buffer through NimbleRadio::take() and hands each event to HubNode (hub_ports.h Radio).
//
// A notification goes out with ble_gattc_notify_custom on a freshly built mbuf, never the
// characteristic's stored value (the NULL-mbuf rule in hub_ports.h Radio::sendFrame).
#pragma once

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <freertos/FreeRTOS.h>
#include <freertos/message_buffer.h>

#include "hub_ports.h"

namespace mmsync {

static const char* const HUB_SYNC_UUID = "A7830006-0000-1000-8000-00805F9B34FB";
static const size_t HUB_RX_BUFFER_BYTES = 4096;   // RX MessageBuffer (plan §8.2 step 4)
// One event on the wire: [kind][conn lo][conn hi][value lo][value hi][len lo][len hi][data...].
static const size_t HUB_EV_HDR = 7;
static const size_t HUB_EV_MAX_DATA = 247;        // one SYNC write (MTU 247) is at most one frame

// The Radio port over NimBLE. One instance, owned by the sketch; begin() once in setup().
class NimbleRadio : public Radio {
 public:
  NimbleRadio() : buf_(nullptr), chr_(nullptr), server_(nullptr), wake_(nullptr) {
    ovf_ = 0;
    portMUX_TYPE init = portMUX_INITIALIZER_UNLOCKED;
    mux_ = init;
  }

  // Creates the RX MessageBuffer (heap, once) and keeps the wake callback. false: out of heap.
  bool begin(void (*wake)()) {
    wake_ = wake;
    buf_ = xMessageBufferCreate(HUB_RX_BUFFER_BYTES);
    return buf_ != nullptr;
  }

  void setChr(NimBLECharacteristic* c) { chr_ = c; }
  void setServer(NimBLEServer* s) { server_ = s; }
  NimBLECharacteristic* chr() const { return chr_; }

  // ---- enqueue (NimBLE host task only) --------------------------------------------------------
  void pushEvent(uint8_t kind, uint16_t conn, uint16_t value, const uint8_t* data, uint16_t len) {
    if (!buf_) return;
    if (len > HUB_EV_MAX_DATA) len = HUB_EV_MAX_DATA;
    uint8_t msg[HUB_EV_HDR + HUB_EV_MAX_DATA];
    msg[0] = kind;
    msg[1] = (uint8_t)(conn & 0xFF);
    msg[2] = (uint8_t)(conn >> 8);
    msg[3] = (uint8_t)(value & 0xFF);
    msg[4] = (uint8_t)(value >> 8);
    msg[5] = (uint8_t)(len & 0xFF);
    msg[6] = (uint8_t)(len >> 8);
    if (len && data) memcpy(msg + HUB_EV_HDR, data, len);
    const size_t n = HUB_EV_HDR + len;
    if (xMessageBufferSend(buf_, msg, n, 0) != n) {
      // The queue was full: remember the per-conn overflow; take() reports it first.
      portENTER_CRITICAL(&mux_);
      ovf_ |= (uint32_t)1 << (conn & 31);
      portEXIT_CRITICAL(&mux_);
    }
    if (wake_) wake_();
  }

  // ---- Radio (loop() only) --------------------------------------------------------------------
  bool take(HubRadioEvent* ev) override {
    // Dropped frames first, so the node sends ERR BUSY before it serves more of that link.
    uint32_t bits;
    portENTER_CRITICAL(&mux_);
    bits = ovf_;
    portEXIT_CRITICAL(&mux_);
    if (bits) {
      uint8_t i = 0;
      while (i < 32 && !((bits >> i) & 1)) i++;
      portENTER_CRITICAL(&mux_);
      ovf_ &= ~((uint32_t)1 << i);
      portEXIT_CRITICAL(&mux_);
      ev->kind = HUB_EV_RX_OVERFLOW;
      ev->conn = i;
      ev->value = 0;
      ev->len = 0;
      ev->data = nullptr;
      return true;
    }
    if (!buf_) return false;
    const size_t n = xMessageBufferReceive(buf_, cur_, sizeof(cur_), 0);
    if (n < HUB_EV_HDR) return false;
    ev->kind = cur_[0];
    ev->conn = (uint16_t)(cur_[1] | (cur_[2] << 8));
    ev->value = (uint16_t)(cur_[3] | (cur_[4] << 8));
    ev->len = (uint16_t)(cur_[5] | (cur_[6] << 8));
    ev->data = (ev->len && n >= HUB_EV_HDR + ev->len) ? cur_ + HUB_EV_HDR : nullptr;
    return true;
  }

  bool sendFrame(uint16_t conn, const uint8_t* frame, size_t len) override {
    if (!chr_) return false;
    os_mbuf* om = ble_hs_mbuf_from_flat(frame, (uint16_t)len);
    if (om == nullptr) return false;  // NEVER pass NULL: NimBLE would send the stored value
    return ble_gattc_notify_custom(conn, chr_->getHandle(), om) == 0;  // om is consumed either way
  }

  void disconnect(uint16_t conn, uint8_t hciReason) override {
    if (server_) server_->disconnect(conn, hciReason);
  }

 private:
  MessageBufferHandle_t buf_;
  NimBLECharacteristic* chr_;
  NimBLEServer* server_;
  void (*wake_)();
  volatile uint32_t ovf_;
  portMUX_TYPE mux_;
  uint8_t cur_[HUB_EV_HDR + HUB_EV_MAX_DATA];
};

// The SYNC characteristic's own callbacks: a write is one frame, the CCCD a subscribe, a notify-TX
// status just wakes loop() (NimBLE 1.4.3 gives it no conn; the node's 20 ms retry covers it).
class SyncChrCallbacks : public NimBLECharacteristicCallbacks {
 public:
  explicit SyncChrCallbacks(NimbleRadio* radio) : radio_(radio) {}

  void onWrite(NimBLECharacteristic* c, ble_gap_conn_desc* desc) override {
    const NimBLEAttValue v = c->getValue();
    radio_->pushEvent(HUB_EV_FRAME, desc->conn_handle, 0, v.data(), (uint16_t)v.length());
  }
  void onSubscribe(NimBLECharacteristic* c, ble_gap_conn_desc* desc, uint16_t subValue) override {
    (void)c;
    radio_->pushEvent(HUB_EV_SUBSCRIBE, desc->conn_handle, (uint16_t)(subValue & 1), nullptr, 0);
  }
  void onStatus(NimBLECharacteristic* c, Status s, int code) override {
    (void)c;
    (void)s;
    (void)code;
    // A notification left (BLE_GAP_EVENT_NOTIFY_TX): nudge every link to try the next frame.
    radio_->pushEvent(HUB_EV_TX_DONE, HUB_CONN_NONE, 0, nullptr, 0);
  }

 private:
  NimbleRadio* radio_;
};

// Create the SYNC characteristic (WRITE | WRITE_NR | NOTIFY; NimBLE 1.4.3 adds the 0x2902 CCCD) and
// wire its callbacks. Call before svc->start(). The callbacks object is allocated once.
inline NimBLECharacteristic* hubNimbleSetup(NimBLEService* svc, NimbleRadio* radio) {
  NimBLECharacteristic* chr = svc->createCharacteristic(
      HUB_SYNC_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR | NIMBLE_PROPERTY::NOTIFY);
  chr->setCallbacks(new SyncChrCallbacks(radio));
  radio->setChr(chr);
  return chr;
}

}  // namespace mmsync
