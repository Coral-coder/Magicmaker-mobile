// Board selection for the MagicMaker ESP32 transmitter.
//
// One sketch, two builds:
//   * any classic ESP32 (DevKit / WROOM / WROVER): BLE relay + status LED, nothing else;
//   * Heltec WiFi LoRa 32 V3 / V3.1 / V3.2 (ESP32-S3): the same relay, plus the onboard OLED,
//     lit only while you use the PRG button (see oled_ui.h).
//
// The Heltec build is picked at compile time, so no extra build flags are needed: the core's
// heltec_wifi_lora_32_V3 variant defines WIFI_LoRa_32_V3, arduino-cli defines
// ARDUINO_heltec_wifi_32_lora_V3 and PlatformIO ARDUINO_heltec_wifi_lora_32_V3. On any other
// ESP32-S3 board with the same wiring, build with -DMM_BOARD_HELTEC_V3.
#pragma once

#include <Arduino.h>

// LilyGO T-LoRa Pager (ESP32-S3, 16 MB flash, 8 MB PSRAM): built from the generic esp32s3 board
// with -DMM_TPAGER=1 (CI). Screen, keyboard, wheel, SD card and NFC reader (tpager_*.h).
#ifndef MM_TPAGER
#define MM_TPAGER 0
#endif

// Xteink X3 (ESP32-C3, 16 MB flash, no PSRAM, 792x528 black-and-white e-paper): built from the
// generic esp32c3 board with -DMM_X3=1 (CI). Screen and buttons in x3_*.h. Started from the SD
// card by the M5 Launcher.
#ifndef MM_X3
#define MM_X3 0
#endif

#if !MM_TPAGER && !MM_X3 && (defined(MM_BOARD_HELTEC_V3) || defined(WIFI_LoRa_32_V3) || \
    defined(ARDUINO_heltec_wifi_32_lora_V3) || defined(ARDUINO_heltec_wifi_lora_32_V3))
#define MM_HELTEC_V3 1
#else
#define MM_HELTEC_V3 0
#endif

// Shown on the OLED's DEVICE page and in STATUS ("fw"). Bump it when the firmware's behaviour changes.
#define MM_FW_VERSION "3.0.12"
// Relay protocol version in STATUS ("proto"). 2: chip-side keep-awake / loops / settings, full
// STATUS object (the app treats a STATUS without "running" as firmware before 1.2).
// 3: power_off, set_low_cutoff, cutMv / batLow, conn / btSleep diagnostics.
// 4: SYNC characteristic A7830006, sync_status / sync_reset, heartbeat flags bit4.
#define MM_RELAY_PROTO 4

// Build-time switches (-DNAME=0 / 1 on the compiler command line; the defaults are the release).
//   MM_USB_SENSE      Heltec V3: read "on USB" from the CP2102's TXD (GPIO44, see power.h). 0 if
//                     a board reads USB while on battery only (it would silence the cutoff).
//   MM_UART_RELEASE   Heltec V3: release the UART0 pads after boot (no drive into an unpowered
//                     CP2102). No serial logs or crash text after boot; flashing is unaffected.
//                     MM_USB_SENSE needs it.
//   MM_DEBUG_TIMING   STATUS "advMaxUs": the longest advertising restart since boot (bench builds).
//   MM_BT_MODEM_SLEEP Heltec V3 (btsleep.h): BLE modem sleep, active only when the image is linked
//                     with -Wl,--wrap=esp_bt_controller_init (CI and PlatformIO builds; a plain
//                     Arduino IDE build does not get it). 0 keeps the wrap but leaves sleep off.
#ifndef MM_USB_SENSE
#define MM_USB_SENSE 1
#endif
#ifndef MM_UART_RELEASE
#define MM_UART_RELEASE 1
#endif
#ifndef MM_DEBUG_TIMING
#define MM_DEBUG_TIMING 0
#endif

// The board name in the SYNC HELLO / heartbeat version string (the OTA marker's names, so
// "2.0 heltec-v3" / "2.0 esp32"). MM_BOARD_LABEL is the human-readable STATUS / screen label.
#if MM_TPAGER
#define MM_SYNC_BOARD "tpager"
#elif MM_X3
#define MM_SYNC_BOARD "x3"
#elif MM_HELTEC_V3
#define MM_SYNC_BOARD "heltec-v3"
#else
#define MM_SYNC_BOARD "esp32"
#endif

// The 2.1 hub scanner's setting when none is saved (NVS "mm"/"hubScan"): on for the pager, off
// for the transmitters.
#ifndef MM_HUB_SCAN_DEFAULT
#define MM_HUB_SCAN_DEFAULT (MM_TPAGER ? 1 : 0)
#endif

#if MM_TPAGER
#define MM_BOARD_LABEL "T-PAGER"
#define MM_STATUS_LED_PIN -1  // no LED: the screen shows the state
#endif

#if MM_X3
#define MM_BOARD_LABEL "XTEINK X3"
#define MM_STATUS_LED_PIN -1  // no LED: the e-paper shows the state
#endif

#if !MM_HELTEC_V3 && !MM_TPAGER && !MM_X3
#define MM_BOARD_LABEL "ESP32"
// Status LED: the board's LED_BUILTIN, else GPIO2 (most DevKits).
#if defined(LED_BUILTIN)
#define MM_STATUS_LED_PIN LED_BUILTIN
#else
#define MM_STATUS_LED_PIN 2
#endif
#endif

#if MM_HELTEC_V3
#define MM_BOARD_LABEL "HELTEC V3"

// Heltec WiFi LoRa 32 V3 pin map (the variant's Vext / RST_OLED / SCL_OLED / SDA_OLED / LED,
// spelled out here so a -DMM_BOARD_HELTEC_V3 build on another S3 variant gets the same pins).
static const uint8_t HV3_LED_PIN      = 35;  // white LED (LED_BUILTIN)
static const uint8_t HV3_VEXT_PIN     = 36;  // Vext rail switch: LOW = on, HIGH = off (powers the OLED)
static const uint8_t HV3_OLED_RST_PIN = 21;  // SSD1306 reset
static const uint8_t HV3_OLED_SCL_PIN = 18;  // SSD1306 I2C clock (not the variant's default SCL 42)
static const uint8_t HV3_OLED_SDA_PIN = 17;  // SSD1306 I2C data  (not the variant's default SDA 41)
static const uint8_t HV3_PRG_PIN      = 0;   // PRG button, active LOW (strapping pin: only read it)
static const uint8_t HV3_VBAT_ADC_PIN = 1;   // battery through a ~1:4.9 divider (ADC1 channel 0)
static const uint8_t HV3_VBAT_CTRL_PIN = 37; // divider switch: V3.0/V3.1 on = LOW, V3.2 on = HIGH
// SX1262 LoRa radio (on 3V3, not Vext; unused here, put to sleep at boot by power.h). Same pins
// as the variant's SS / SCK / MOSI / MISO / RST_LoRa / BUSY_LoRa.
static const uint8_t HV3_LORA_NSS_PIN  = 8;
static const uint8_t HV3_LORA_SCK_PIN  = 9;
static const uint8_t HV3_LORA_MOSI_PIN = 10;
static const uint8_t HV3_LORA_MISO_PIN = 11;
static const uint8_t HV3_LORA_RST_PIN  = 12;
static const uint8_t HV3_LORA_BUSY_PIN = 13;
// UART0 to the CP2102 USB-serial bridge (powered from USB only): released after boot (power.h).
static const uint8_t HV3_UART_TX_PIN   = 43;  // U0TXD -> CP2102 RXD (through 499 R)
static const uint8_t HV3_UART_RX_PIN   = 44;  // U0RXD <- CP2102 TXD (HIGH while the CP2102 is powered)
#define MM_STATUS_LED_PIN HV3_LED_PIN
#endif
