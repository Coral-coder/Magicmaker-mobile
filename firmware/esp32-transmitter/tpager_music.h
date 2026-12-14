// tpager_music.h - MP3 player for the pager's speaker (MM_TPAGER builds only).
//
// Plays *.mp3 from /music on the SD card (the card root when there is no /music folder), sorted
// by name, up to MUS_MAX files. Audio path: SD card -> ESP8266Audio's MP3 decoder (libmad) ->
// I2S0 -> ES8311 codec (I2C 0x18) -> speaker amplifier (XL9555 pin TPX_AMP_EN).
//   I2S pins (the official tlora_pager variant): MCLK 10, BCLK 11, WS 18, DOUT 45 (to the codec).
//   The ESP32 drives MCLK = 256 x the sample rate (ESP8266Audio 1.9.9's legacy I2S driver, MCLK
//   pin set with SetPinout's 4th argument); the codec runs as an I2S slave on that MCLK, 16 bit.
//   At 256 x fs Espressif's clock table has the same dividers for every rate, so a new sample
//   rate only changes the ESP32's I2S clock, never the codec.
//   Volume is the codec's DAC volume: 10 = 0 dB, 3 dB a step, 0 = muted.
//
// Threads: the decoder runs in its own task (core 1, priority 2, 8 KB stack in internal RAM), so
// it does not depend on loop()'s sleeps. The task holds gMusMx while it decodes one batch (until
// the I2S DMA buffers are full) and sleeps MUS_TASK_MS between batches. Everything that touches
// I2C (the codec, the expander's amp pin) and the SD mount runs on loop()'s task; the audio task
// only reads the open file and writes I2S. At the end of a track the task opens the next one
// itself; after the last one it lets the buffers drain, then wakes loop(), and musService()
// powers the audio down.
// While anything plays the CPU runs at MUS_CPU_MHZ (setup() leaves it at 80 MHz, too slow for MP3
// with the decoder state in PSRAM), and goes back to the earlier speed on musStop().
//
// Codec setup ported from Espressif's esp-bsp ES8311 driver (components/es8311/es8311.c and
// include/es8311.h): SPDX-FileCopyrightText: 2015-2026 Espressif Systems (Shanghai) CO LTD,
// SPDX-License-Identifier: Apache-2.0. Only the reset, clock, slave I2S format, power-up, volume
// and mute writes are used.
//
// Bench check (no host tests): with a few MP3s in /music, musScan() counts them; musPlay(0) plays
// through the speaker; musNext()/musPrev() change track; musSetVolume(0) is silent; musPause()
// holds the position (musPosS()); playing to the end of the last file powers the amp off.
#pragma once

#include "tpager_hw.h"
#include "tpager_sd.h"

#if MM_TPAGER

#include <new>
#include <stddef.h>
#include <dirent.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <esp_heap_caps.h>
#include <driver/i2s.h>
#include <freertos/semphr.h>
#include <FS.h>
#include <SD.h>

// libmad's config.h (pulled in by AudioGeneratorMP3.h) defines a few generic macros; they are
// dropped again below so they do not reach the rest of the sketch.
#ifdef NDEBUG
#define MUS_KEEP_NDEBUG 1
#endif
#include <AudioFileSourceFS.h>
#include <AudioGeneratorMP3.h>
#include <AudioOutputI2S.h>
#undef stack
#undef PACKAGE
#undef PACKAGE_BUGREPORT
#undef PACKAGE_NAME
#undef PACKAGE_STRING
#undef PACKAGE_TARNAME
#undef PACKAGE_VERSION
#undef VERSION
#ifndef MUS_KEEP_NDEBUG
#undef NDEBUG
#endif

// ---- settings --------------------------------------------------------------------------------
static const uint8_t     MUS_I2S_MCLK = 10, MUS_I2S_BCK = 11, MUS_I2S_WS = 18, MUS_I2S_DOUT = 45;
static const uint8_t     MUS_CODEC = 0x18;          // ES8311, CE low (esp-bsp ES8311_ADDRESS_0; LilyGoLib)
static const uint16_t    MUS_MAX = 200;             // files listed
static const uint32_t    MUS_TEXT_PSRAM = 32768;    // name space for the list in PSRAM
static const uint32_t    MUS_TEXT_RAM = 8192;       // the same without PSRAM
static const int         MUS_DMA_BUFS = 32;         // x 128 frames: about 93 ms at 44.1 kHz (16 KB)
static const uint32_t    MUS_TASK_STACK = 8192;     // bytes
static const UBaseType_t MUS_TASK_PRIO = 2;         // above loop() (1), far below NimBLE and Wi-Fi
static const BaseType_t  MUS_TASK_CORE = 1;         // loop()'s core; core 0 keeps the radio stacks
static const uint32_t    MUS_TASK_MS = 5;           // sleep between decode batches
static const uint32_t    MUS_DRAIN_MS = 150;        // after the last track: let the DMA play out
static const uint32_t    MUS_CPU_MHZ = 240;
static const uint32_t    MUS_PREV_RESTART_S = 3;    // musPrev() later than this restarts the track
static const char* const MUS_MOUNT = "/sd";         // tpager_sd.h's SD.begin() mount point

// ---- state -----------------------------------------------------------------------------------
// The file list: off[i] points at "name\0.ext\0" in text (name without folder and extension; the
// extension as it is on the card, any case). Written by loop() only; swapped under gMusMx.
struct MusList {
  uint16_t n;
  uint32_t cap, used;
  uint16_t off[MUS_MAX];
  char text[1];
};

static SemaphoreHandle_t gMusMx = nullptr;
static TaskHandle_t gMusTask = nullptr;
static MusList* gMusList = nullptr;
static const char* gMusDir = "";            // "/music" or "" (the card root)
static const char* gMusSortText = nullptr;  // musCmp's text while sorting
static const char* volatile gMusErr = "";
static volatile int16_t gMusCur = -1;       // the loaded track
static volatile bool gMusLoaded = false;    // the generator has a track (gMusCur)
static volatile bool gMusPausedF = false;
static volatile bool gMusEnded = false;     // the list played out: musService() powers down
static volatile uint32_t gMusDrainAt = 0;   // millis() of the last track's end (0 = none)
static volatile uint32_t gMusFrames = 0;    // frames given to I2S for this track
static volatile uint32_t gMusRate = 44100;  // this track's sample rate
static uint8_t gMusVol = 6;                 // 0..10
static bool gMusPowered = false;            // I2S + codec + amp on (loop() only)
static uint32_t gMusPrevMhz = 0;            // CPU speed before playback
static uint8_t gMusR31 = 0;                 // codec reg 0x31 without the mute bits

// ---- I2S output: kept running from the first track to musStop() ------------------------------
// The generator calls stop() at the end of every track; here that keeps the driver installed, so
// the next track continues the same DMA stream (no gap, no click). halt() really stops it.
class MusI2sOut : public AudioOutputI2S {
 public:
  MusI2sOut() : AudioOutputI2S(0, AudioOutputI2S::EXTERNAL_I2S, MUS_DMA_BUFS, AudioOutputI2S::APLL_DISABLE) {}
  bool SetRate(int hz) override {
    if (hz < 8000 || hz > 48000) return false;
    gMusRate = (uint32_t)hz;
    if (i2sOn && hz == applied_) return true;  // the same rate: no clock restart (it would cut the queued audio)
    const bool ok = AudioOutputI2S::SetRate(hz);
    if (i2sOn) applied_ = hz;
    return ok;
  }
  bool ConsumeSample(int16_t sample[2]) override {
    if (!AudioOutputI2S::ConsumeSample(sample)) return false;
    gMusFrames = gMusFrames + 1;
    return true;
  }
  bool stop() override { return true; }
  bool halt() {
    applied_ = 0;
    return AudioOutputI2S::stop();
  }
  bool running() const { return i2sOn; }

 private:
  int applied_ = 0;
};

static MusI2sOut* gMusOut = nullptr;
static AudioGeneratorMP3* gMusGen = nullptr;
static AudioFileSourceFS* gMusSrc = nullptr;

static void musEnsureMx() {
  if (!gMusMx) gMusMx = xSemaphoreCreateMutex();
}
static void musLock() { xSemaphoreTake(gMusMx, portMAX_DELAY); }
static void musUnlock() { xSemaphoreGive(gMusMx); }
static void musWakeLoop() {
  if (gTpLoopTask) xTaskNotifyGive(gTpLoopTask);
}

// ---- ES8311 (loop() only) ----------------------------------------------------------------------
static bool musCw(uint8_t reg, uint8_t v) { return tpI2cWrite8(MUS_CODEC, reg, v); }

// Reset, clocks (MCLK pin, 256 x fs), slave I2S 16 bit, DAC path on: es8311_init() with
// es8311_clock_config(), es8311_sample_frequency_config() and es8311_fmt_config().
static bool musCodecInit() {
  if (!musCw(0x00, 0x1F)) return false;  // reset
  delay(20);
  musCw(0x00, 0x00);
  musCw(0x00, 0x80);                     // power-on command
  musCw(0x01, 0x3F);                     // all clocks on, MCLK from the MCLK pin, not inverted
  int r = tpI2cRead8(MUS_CODEC, 0x06);
  if (r < 0) return false;
  musCw(0x06, (uint8_t)(r & ~0x20));     // SCLK not inverted
  // Clock dividers: the coeff_div row for MCLK = 256 x fs (identical for 8, 11.025, 12, 16,
  // 22.05, 24, 32, 44.1 and 48 kHz): pre_div 1, pre_multi 1x, adc_div 1, dac_div 1, single
  // speed, LRCK divider 0x00FF, BCLK divider 4, ADC and DAC OSR 0x10.
  r = tpI2cRead8(MUS_CODEC, 0x02);
  if (r < 0) return false;
  musCw(0x02, (uint8_t)((r & 0x07) | ((1 - 1) << 5) | (0 << 3)));
  musCw(0x03, (uint8_t)((0 << 6) | 0x10));
  musCw(0x04, 0x10);
  musCw(0x05, (uint8_t)(((1 - 1) << 4) | (1 - 1)));
  r = tpI2cRead8(MUS_CODEC, 0x06);
  if (r < 0) return false;
  musCw(0x06, (uint8_t)((r & 0xE0) | (4 - 1)));
  r = tpI2cRead8(MUS_CODEC, 0x07);
  if (r < 0) return false;
  musCw(0x07, (uint8_t)((r & 0xC0) | 0x00));
  musCw(0x08, 0xFF);
  r = tpI2cRead8(MUS_CODEC, 0x00);
  if (r < 0) return false;
  musCw(0x00, (uint8_t)(r & 0xBF));      // slave serial port
  musCw(0x09, 3 << 2);                   // SDP in (DAC): 16 bit, I2S
  musCw(0x0A, 3 << 2);                   // SDP out (ADC): 16 bit, I2S
  musCw(0x0D, 0x01);                     // analog circuitry up
  musCw(0x0E, 0x02);                     // analog PGA, ADC modulator
  musCw(0x12, 0x00);                     // DAC up
  musCw(0x13, 0x10);                     // output to the HP drive
  musCw(0x1C, 0x6A);                     // ADC equalizer bypass, DC offset cancel
  musCw(0x37, 0x08);                     // DAC equalizer bypass
  r = tpI2cRead8(MUS_CODEC, 0x31);
  if (r < 0) return false;
  gMusR31 = (uint8_t)(r & ~0x60);
  return true;
}

// Volume 1..10 -> DAC volume (reg 0x32, 0.5 dB steps, 0xBF = 0 dB): 10 = 0 dB, -3 dB a step.
// 0 = mute (reg 0x31 bits 6:5, es8311_voice_mute()).
static void musCodecVolume() {
  const uint8_t v = gMusVol;
  musCw(0x32, v == 0 ? 0 : (uint8_t)(0xBF - (10 - v) * 6));
  musCw(0x31, v == 0 ? (uint8_t)(gMusR31 | 0x60) : gMusR31);
}

// Back to the reset defaults (analog off, as es8311_init()'s "NOT default" notes say).
static void musCodecOff() {
  musCw(0x31, (uint8_t)(gMusR31 | 0x60));
  musCw(0x32, 0x00);
  musCw(0x00, 0x1F);
  delay(20);
  musCw(0x00, 0x00);
}

// ---- the file list ---------------------------------------------------------------------------
static MusList* musListAlloc() {
  const size_t head = offsetof(MusList, text);
  MusList* l = (MusList*)heap_caps_malloc(head + MUS_TEXT_PSRAM, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  uint32_t cap = MUS_TEXT_PSRAM;
  if (!l) {
    l = (MusList*)heap_caps_malloc(head + MUS_TEXT_RAM, MALLOC_CAP_8BIT);
    cap = MUS_TEXT_RAM;
  }
  if (!l) return nullptr;
  l->n = 0;
  l->cap = cap;
  l->used = 0;
  return l;
}

static int musCmp(const void* a, const void* b) {
  return strcasecmp(gMusSortText + *(const uint16_t*)a, gMusSortText + *(const uint16_t*)b);
}

static const char* musExt(const char* name) { return name + strlen(name) + 1; }

// ---- track control (under gMusMx; loop() or the audio task) ------------------------------------
static bool musOpenLocked(uint16_t i) {
  if (gMusLoaded) {
    gMusGen->stop();  // closes the file; the I2S output keeps running
    gMusLoaded = false;
  }
  if (!gMusList || i >= gMusList->n) {
    gMusErr = "NO SUCH TRACK";
    return false;
  }
  const char* name = gMusList->text + gMusList->off[i];
  char path[300];
  snprintf(path, sizeof(path), "%s/%s%s", gMusDir, name, musExt(name));
  if (!gMusSrc->open(path)) {
    gMusSrc->close();
    gMusErr = "CANNOT OPEN FILE";
    return false;
  }
  gMusFrames = 0;
  if (!gMusGen->begin(gMusSrc, gMusOut)) {
    gMusSrc->close();
    gMusErr = "CANNOT PLAY FILE";
    return false;
  }
  gMusLoaded = true;
  gMusCur = (int16_t)i;
  return true;
}

// The audio task, at the end of a track: the next one that opens, or drain and finish.
static void musTrackEndLocked() {
  gMusGen->stop();
  gMusLoaded = false;
  const uint16_t n = gMusList ? gMusList->n : 0;
  for (int32_t next = gMusCur + 1; next < (int32_t)n; next++)
    if (musOpenLocked((uint16_t)next)) return;
  gMusCur = -1;
  const uint32_t now = millis();
  gMusDrainAt = now ? now : 1;
}

static void musTaskFn(void*) {
  for (;;) {
    bool busy = false, wake = false;
    musLock();
    if (gMusLoaded && !gMusPausedF) {
      busy = true;
      const int16_t before = gMusCur;
      if (!gMusGen->loop()) {
        musTrackEndLocked();
        wake = true;
      }
      if (gMusCur != before) wake = true;
    } else if (gMusDrainAt) {
      busy = true;
      if (millis() - gMusDrainAt >= MUS_DRAIN_MS) {
        gMusDrainAt = 0;
        gMusEnded = true;
        wake = true;
      }
    }
    musUnlock();
    if (wake) musWakeLoop();  // the screen shows the new track; musService() runs
    if (busy) vTaskDelay(pdMS_TO_TICKS(MUS_TASK_MS));
    else ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
  }
}

// ---- power (loop() only) ---------------------------------------------------------------------
static bool musPowerOn() {
  if (gMusPowered) return true;
  if (!gMusOut) {
    gMusOut = new (std::nothrow) MusI2sOut();
    if (!gMusOut) { gMusErr = "NO MEMORY"; return false; }
    gMusOut->SetPinout(MUS_I2S_BCK, MUS_I2S_WS, MUS_I2S_DOUT, MUS_I2S_MCLK);
    gMusOut->SetMclk(false);           // MCLK = 256 x fs (1.9.9 leaves this flag unset)
    gMusOut->SetOutputModeMono(true);  // one speaker: (L + R) / 2 on both channels
  }
  if (!gMusSrc) {
    gMusSrc = new (std::nothrow) AudioFileSourceFS(SD);
    if (!gMusSrc) { gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusGen) {
    const int size = AudioGeneratorMP3::preAllocSize();
    void* mem = heap_caps_malloc((size_t)size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!mem) mem = heap_caps_malloc((size_t)size, MALLOC_CAP_8BIT);
    if (!mem) { gMusErr = "NO MEMORY"; return false; }
    gMusGen = new (std::nothrow) AudioGeneratorMP3(mem, size);
    if (!gMusGen) { heap_caps_free(mem); gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusTask) {
    if (xTaskCreatePinnedToCore(musTaskFn, "music", MUS_TASK_STACK, nullptr, MUS_TASK_PRIO, &gMusTask,
                                MUS_TASK_CORE) != pdPASS) {
      gMusTask = nullptr;
      gMusErr = "NO AUDIO TASK";
      return false;
    }
  }
  if (!tpI2cPresent(MUS_CODEC)) { gMusErr = "NO AUDIO CODEC"; return false; }
  gMusPrevMhz = getCpuFrequencyMhz();
  if (gMusPrevMhz < MUS_CPU_MHZ) setCpuFrequencyMhz(MUS_CPU_MHZ);
  musLock();
  gMusOut->begin();  // I2S on: MCLK to the codec before its setup (Espressif's order)
  musUnlock();
  if (!musCodecInit()) {
    musLock();
    gMusOut->halt();
    musUnlock();
    if (gMusPrevMhz && gMusPrevMhz < MUS_CPU_MHZ) setCpuFrequencyMhz(gMusPrevMhz);
    gMusErr = "NO AUDIO CODEC";
    return false;
  }
  musCodecVolume();
  delay(5);
  if (gTpXOk) tpxOut(TPX_AMP_EN, true);
  gMusPowered = true;
  return true;
}

static void musPowerOff() {
  if (!gMusPowered) return;
  if (gTpXOk) tpxOut(TPX_AMP_EN, false);  // amp first: no click from the rest
  musCw(0x31, (uint8_t)(gMusR31 | 0x60));
  musLock();
  gMusOut->halt();
  musUnlock();
  musCodecOff();
  if (gMusPrevMhz && gMusPrevMhz < MUS_CPU_MHZ) setCpuFrequencyMhz(gMusPrevMhz);
  gMusPowered = false;
}

// ---- public API (loop() only) ----------------------------------------------------------------
static void musInit() { musEnsureMx(); }

static const char* musError() { return gMusErr; }

static uint16_t musCount() { return gMusList ? gMusList->n : 0; }

static const char* musName(uint16_t i) {
  if (!gMusList || i >= gMusList->n) return "";
  return gMusList->text + gMusList->off[i];
}

static int16_t musCurrent() { return gMusCur; }
static bool musPlaying() { return gMusCur >= 0; }
static bool musPaused() { return gMusLoaded && gMusPausedF; }
static uint8_t musVolume() { return gMusVol; }

static uint32_t musPosS() {
  const uint32_t rate = gMusRate;
  return (gMusCur >= 0 && rate) ? gMusFrames / rate : 0;
}

static void musStop() {
  musEnsureMx();
  if (!gMusMx) return;
  musLock();
  if (gMusLoaded) {
    gMusGen->stop();
    gMusLoaded = false;
  }
  gMusCur = -1;
  gMusPausedF = false;
  gMusDrainAt = 0;
  gMusEnded = false;
  gMusFrames = 0;
  musUnlock();
  musPowerOff();
}

static bool musPlay(uint16_t i) {
  musEnsureMx();
  if (!gMusMx) { gMusErr = "NO MEMORY"; return false; }
  if (!gMusList || i >= gMusList->n) { gMusErr = "NO SUCH TRACK"; return false; }
  if (!sdlMount(millis())) { gMusErr = "NO SD CARD"; return false; }
  if (!musPowerOn()) return false;
  musLock();
  if (gMusOut->running()) i2s_zero_dma_buffer(I2S_NUM_0);  // the old track stops now
  const bool ok = musOpenLocked(i);
  gMusPausedF = false;
  gMusDrainAt = 0;
  gMusEnded = false;
  musUnlock();
  if (!ok) {
    const char* why = gMusErr;
    musStop();
    gMusErr = why;
    return false;
  }
  gMusErr = "";
  xTaskNotifyGive(gMusTask);
  return true;
}

static void musPause(bool on) {
  if (!gMusMx) return;
  musLock();
  if (gMusLoaded) gMusPausedF = on;
  musUnlock();
  if (!on && gMusTask) xTaskNotifyGive(gMusTask);
}

static void musNext() {
  const uint16_t n = musCount();
  if (!n) return;
  const int16_t cur = gMusCur;
  musPlay(cur < 0 ? 0 : (uint16_t)((cur + 1) % n));
}

static void musPrev() {
  const uint16_t n = musCount();
  if (!n) return;
  const int16_t cur = gMusCur;
  if (cur < 0) { musPlay(0); return; }
  if (musPosS() >= MUS_PREV_RESTART_S) { musPlay((uint16_t)cur); return; }
  musPlay(cur == 0 ? (uint16_t)(n - 1) : (uint16_t)(cur - 1));
}

static void musSetVolume(uint8_t v) {
  if (v > 10) v = 10;
  gMusVol = v;
  if (gMusPowered) musCodecVolume();
}

// Lists the MP3s. A track that is playing keeps playing (and keeps its place in the new list);
// if its file is gone from the list, the music stops.
static uint16_t musScan() {
  musEnsureMx();
  if (!gMusMx) { gMusErr = "NO MEMORY"; return musCount(); }
  if (!sdlMount(millis())) {  // no card: an empty list
    musStop();
    musLock();
    MusList* old = gMusList;
    gMusList = nullptr;
    musUnlock();
    if (old) heap_caps_free(old);
    gMusErr = "NO SD CARD";
    return 0;
  }
  MusList* nl = musListAlloc();
  if (!nl) { gMusErr = "NO MEMORY"; return musCount(); }
  char dirPath[24];
  const char* rel = "/music";
  snprintf(dirPath, sizeof(dirPath), "%s/music", MUS_MOUNT);
  DIR* d = opendir(dirPath);
  if (!d) {
    rel = "";
    snprintf(dirPath, sizeof(dirPath), "%s/", MUS_MOUNT);
    d = opendir(dirPath);
  }
  if (!d) {
    heap_caps_free(nl);
    gMusErr = "CANNOT READ CARD";
    return musCount();
  }
  struct dirent* e;
  while (nl->n < MUS_MAX && (e = readdir(d)) != nullptr) {
    if (e->d_type == DT_DIR) continue;
    const char* nm = e->d_name;
    if (nm[0] == '.') continue;  // hidden files, macOS "._" copies
    const size_t len = strlen(nm);
    if (len < 5 || strcasecmp(nm + len - 4, ".mp3") != 0) continue;
    const size_t need = len + 2;  // "name\0.mp3\0"
    if (nl->used + need > nl->cap || nl->used > 0xFFFF) break;
    char* p = nl->text + nl->used;
    memcpy(p, nm, len - 4);
    p[len - 4] = '\0';
    memcpy(p + len - 3, nm + len - 4, 4);
    p[len + 1] = '\0';
    nl->off[nl->n++] = (uint16_t)nl->used;
    nl->used += (uint32_t)need;
  }
  closedir(d);
  gMusSortText = nl->text;
  qsort(nl->off, nl->n, sizeof(nl->off[0]), musCmp);
  gMusSortText = nullptr;

  bool lost = false;
  musLock();
  MusList* old = gMusList;
  const int16_t cur = gMusCur;
  if (cur >= 0 && old && cur < (int16_t)old->n) {
    const char* name = old->text + old->off[cur];
    int16_t found = -1;
    if (strcmp(gMusDir, rel) == 0) {
      for (uint16_t i = 0; i < nl->n; i++) {
        const char* cand = nl->text + nl->off[i];
        if (strcmp(cand, name) == 0 && strcmp(musExt(cand), musExt(name)) == 0) { found = (int16_t)i; break; }
      }
    }
    gMusCur = found;
    lost = found < 0;
  }
  gMusList = nl;
  gMusDir = rel;
  musUnlock();
  if (old) heap_caps_free(old);
  if (lost) musStop();
  gMusErr = nl->n ? "" : "NO MP3 FILES";
  return nl->n;
}

// loop(): powers the audio down once the last track has played out. Cheap otherwise.
static void musService(uint32_t now) {
  (void)now;
  if (gMusEnded) musStop();
}

#endif  // MM_TPAGER
