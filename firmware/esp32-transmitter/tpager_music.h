// tpager_music.h - music player for the pager's speaker (MM_TPAGER builds only).
//
// Plays MP3, FLAC and WAV files from /music on the SD card and every folder below it (the whole
// card when there is no /music folder), up to MUS_DEPTH folders deep and MUS_MAX tracks, sorted by
// full path so the tracks of an album play in order. The list shows "Folder/Track" (the parent
// folder and the file name without its extension). Dot files, dot folders, "System Volume
// Information" and "$RECYCLE.BIN" are skipped.
//
// Formats (ESP8266Audio 1.9.9 decoders, chosen by the file's extension, any case):
//   .mp3   AudioGeneratorMP3 (libmad), MPEG 1/2/2.5 layer III, up to 48 kHz.
//   .flac  AudioGeneratorFLAC (libflac 1.3.2) with our own sample loop: 8 to 24 bit, mono or
//          stereo (more channels: the first two), 8 to 96 kHz. Samples deeper than 16 bit are cut
//          to their top 16 bits (24 bit: >> 8, no dither); 32 bit FLAC is refused.
//   .wav   our own reader (1.9.9's AudioGeneratorWAV takes only 8/16 bit plain PCM): PCM 8, 16,
//          24 and 32 bit, 32 bit float, plain or WAVE_FORMAT_EXTENSIBLE, 8 to 96 kHz.
//   Above 96 kHz (176.4/192 kHz) the codec has no clock setting (Espressif's ES8311 table stops
//   at 96 kHz), so such a file is skipped with musError() "192 KHZ NOT SUPPORTED" and the next
//   track plays.
//
// Audio path: SD card -> decoder -> I2S0 -> ES8311 codec (I2C 0x18) -> speaker amplifier (XL9555
// pin TPX_AMP_EN). I2S pins (the official tlora_pager variant): MCLK 10, BCLK 11, WS 18, DOUT 45.
//   The ESP32 drives MCLK = 128 x the sample rate (our own legacy driver install, mclk_multiple
//   128; 1.9.9's AudioOutputI2S::begin() fixes 256). Espressif's ES8311 coeff_div table has a
//   128 x fs row for every rate from 8 to 96 kHz, and all of them are the same: pre_div 1,
//   pre_multi 2x, adc/dac div 1, single speed, LRCK divider 0x00FF, BCLK divider 4, OSR 0x10.
//   (At 256 x fs the table stops at 64 kHz.) So the codec is set up once and a new rate only
//   changes the ESP32's I2S clock; the audio task never touches I2C. At 96 kHz MCLK is
//   12.288 MHz (160 MHz / 13.02, the S3's fractional divider) and BCLK 3.072 MHz.
//   The codec runs as an I2S slave on that MCLK, 16 bit.
//   Volume is the codec's DAC volume: 10 = 0 dB, 3 dB a step, 0 = muted.
//
// Threads: the decoder runs in its own task (core 1, priority 2, MUS_TASK_STACK in internal RAM),
// so it does not depend on loop()'s sleeps. The task holds gMusMx while it decodes one batch
// (until the I2S DMA buffers are full) and sleeps MUS_TASK_MS between batches. Everything that
// touches I2C (the codec, the expander's amp pin) and the SD mount runs on loop()'s task; the audio
// task only reads the open file and writes I2S. At the end of a track the task opens the next one
// itself (a track that cannot play is skipped, its reason left in musError()); after the last one
// it lets the buffers drain, then wakes loop(), and musService() powers the audio down.
// While anything plays the CPU runs at MUS_CPU_MHZ and goes back to the earlier speed on musStop().
//
// Memory: the track list is in PSRAM when there is PSRAM. libflac mallocs its buffers (64 KB bit
// reader, plus output and residual arrays of 4 x blocksize bytes per channel each, so about
// 130 KB for 4096 sample stereo blocks); core 2.0.17 puts every malloc of 4 KB or more in PSRAM
// (CONFIG_SPIRAM_USE_MALLOC, ALWAYSINTERNAL 4096). The MP3 decoder state and the WAV read buffer
// are allocated in PSRAM here. SD reads are cut to MUS_READ_MAX so one refill never holds the
// task long enough to empty the DMA buffers. The I2S DMA buffers (24 KB) are internal RAM, only
// while the audio is on.
//
// Codec setup ported from Espressif's esp-bsp ES8311 driver (components/es8311/es8311.c and
// include/es8311.h): SPDX-FileCopyrightText: 2015-2026 Espressif Systems (Shanghai) CO LTD,
// SPDX-License-Identifier: Apache-2.0. Only the reset, clock, slave I2S format, power-up, volume
// and mute writes are used.
//
// Bench check (no host tests): albums in folders under /music (MP3, 16/44.1 FLAC, 24/96 FLAC,
// 24 bit WAV): musScan() counts them all and musName() shows "Album/Track"; musPlay(0) plays and
// the album continues in order; a 24/192 file is skipped with "192 KHZ NOT SUPPORTED" in
// musError(); musNext()/musPrev() change track; musSetVolume(0) is silent; musPause() holds the
// position (musPosS()); playing to the end of the last file powers the amp off.
#pragma once

#include "tpager_hw.h"
#include "tpager_sd.h"

#if MM_TPAGER

#include <new>
#include <ctype.h>
#include <stddef.h>
#include <stdio.h>
#include <dirent.h>
#include <sys/stat.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <esp_heap_caps.h>
#include <esp_intr_alloc.h>
#include <esp_err.h>              // esp_err_to_name(): the real I2S error for musError()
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
#include <AudioGeneratorFLAC.h>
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
static const uint16_t    MUS_MAX = 500;             // tracks listed
static const uint8_t     MUS_DEPTH = 8;             // folders below /music (or the card root)
static const uint16_t    MUS_VISIT_MAX = 6000;      // directory entries looked at per scan (bounds a full card)
static const uint32_t    MUS_TEXT_PSRAM = 98304;    // path + name space for the list in PSRAM
static const uint32_t    MUS_TEXT_RAM = 16384;      // the same without PSRAM
static const size_t      MUS_PATH_MAX = 320;        // longest "/sd/..." path scanned
static const uint32_t    MUS_RATE_MIN = 8000;
static const uint32_t    MUS_RATE_MAX = 96000;      // the ES8311 table's highest rate
static const int         MUS_DMA_BUFS = 12;         // x MUS_DMA_LEN frames (24 KB internal RAM while on):
static const int         MUS_DMA_LEN = 512;         //   about 64 ms at 96 kHz, 139 ms at 44.1 kHz
static const uint16_t    MUS_BLK = 128;             // frames per i2s_write()
static const uint32_t    MUS_READ_MAX = 8192;       // bytes per SD read (a few ms at 40 MHz SPI)
static const uint32_t    MUS_WAV_BUF = 8192;        // WAV read buffer (PSRAM when there is PSRAM)
static const uint32_t    MUS_TASK_STACK = 12288;    // bytes (libflac plus our loops; MP3 alone used 8 KB)
static const UBaseType_t MUS_TASK_PRIO = 2;         // above loop() (1), far below NimBLE and Wi-Fi
static const BaseType_t  MUS_TASK_CORE = 1;         // loop()'s core; core 0 keeps the radio stacks
static const uint32_t    MUS_TASK_MS = 5;           // sleep between decode batches
static const uint32_t    MUS_DRAIN_MS = 50;         // after the last track: the DMA's length plus this
static const uint32_t    MUS_CPU_MHZ = 240;
static const uint32_t    MUS_PREV_RESTART_S = 3;    // musPrev() later than this restarts the track
static const char* const MUS_MOUNT = "/sd";         // tpager_sd.h's SD.begin() mount point

enum : uint8_t { MUS_K_NONE = 0, MUS_K_MP3, MUS_K_FLAC, MUS_K_WAV };

// ---- state -----------------------------------------------------------------------------------
// The track list: off[i] points at "path\0name\0" in text. path is the file's path on the card
// ("/music/Album/01 Song.flac", what SD.open() takes); name is what musName() shows ("Album/01
// Song"). Written by loop() only; swapped under gMusMx.
struct MusList {
  uint16_t n;
  uint32_t cap, used;
  uint32_t off[MUS_MAX];
  char text[1];
};

static SemaphoreHandle_t gMusMx = nullptr;
static TaskHandle_t gMusTask = nullptr;
static MusList* gMusList = nullptr;
static const char* gMusSortText = nullptr;  // musCmp's text while sorting
static const char* volatile gMusErr = "";
static char gMusErrBuf[40];                 // formatted musError() texts (written under gMusMx)
static volatile int16_t gMusCur = -1;       // the loaded track
static volatile bool gMusLoaded = false;    // the generator has a track (gMusCur)
static volatile bool gMusPausedF = false;
static volatile bool gMusEnded = false;     // the list played out: musService() powers down
static volatile uint32_t gMusDrainAt = 0;   // millis() of the last track's end (0 = none)
static volatile uint32_t gMusFrames = 0;    // frames given to I2S for this track
static volatile uint32_t gMusRate = 44100;  // this track's sample rate
static volatile uint8_t  gMusLevel = 0;     // 3.0.5: live audio envelope 0..255 (pre-volume), for music-to-band sync
static int32_t           gMusEnv = 0;       // envelope state (decoder task only); fast attack, slow decay
static uint8_t gMusVol = 6;                 // 0..10
static volatile uint8_t gMusRepeat = 0;     // 3.0.6: 0 off, 1 all, 2 one (auto-advance mode)
static volatile bool gMusShuffle = false;   // 3.0.6: pick the next track at random
static uint32_t gMusRng = 0;                // xorshift seed for shuffle
static bool gMusPowered = false;            // I2S + codec + amp on (loop() only)

// A small xorshift, seeded from millis() the first time, for shuffle picks.
static uint32_t musRand() {
  uint32_t x = gMusRng;
  if (!x) x = (millis() ^ 0x9E3779B9u) | 1u;
  x ^= x << 13; x ^= x >> 17; x ^= x << 5;
  gMusRng = x;
  return x;
}
static uint32_t gMusPrevMhz = 0;            // CPU speed before playback
static uint8_t gMusR31 = 0;                 // codec reg 0x31 without the mute bits

static bool musRateOk(uint32_t hz) { return hz >= MUS_RATE_MIN && hz <= MUS_RATE_MAX; }

// nullptr when the codec can clock hz; otherwise the musError() text ("192 KHZ NOT SUPPORTED",
// "176.4 KHZ NOT SUPPORTED") in gMusErrBuf.
static const char* musRateWhy(uint32_t hz) {
  if (musRateOk(hz)) return nullptr;
  if (hz < 1000) snprintf(gMusErrBuf, sizeof(gMusErrBuf), "%lu HZ NOT SUPPORTED", (unsigned long)hz);
  else if (hz % 1000 == 0) snprintf(gMusErrBuf, sizeof(gMusErrBuf), "%lu KHZ NOT SUPPORTED", (unsigned long)(hz / 1000));
  else snprintf(gMusErrBuf, sizeof(gMusErrBuf), "%lu.%lu KHZ NOT SUPPORTED", (unsigned long)(hz / 1000),
                (unsigned long)((hz % 1000) / 100));
  return gMusErrBuf;
}

// ---- I2S output: kept running from the first track to musStop() ------------------------------
// Our own driver install (MCLK = 128 x fs) in place of AudioOutputI2S::begin(). The generators
// call stop() at the end of every track; here that keeps the driver installed, so the next track
// continues the same DMA stream (no gap, no click). halt() really stops it.
// Samples are packed MUS_BLK frames at a time and written with one i2s_write() (1.9.9 writes
// every frame on its own: 96000 driver calls a second at 96 kHz).
// AudioOutput keeps the rate in a uint16_t (88200 and 96000 do not fit), so the rate lives here.
class MusI2sOut : public AudioOutputI2S {
 public:
  MusI2sOut() : AudioOutputI2S(0, AudioOutputI2S::EXTERNAL_I2S, MUS_DMA_BUFS, AudioOutputI2S::APLL_DISABLE) {}

  bool begin() override {
    if (i2sOn) return true;
    i2s_config_t c;
    memset(&c, 0, sizeof(c));
    c.mode = (i2s_mode_t)(I2S_MODE_MASTER | I2S_MODE_TX);
    c.sample_rate = (uint32_t)rate_;
    c.bits_per_sample = I2S_BITS_PER_SAMPLE_16BIT;
    c.channel_format = I2S_CHANNEL_FMT_RIGHT_LEFT;
    c.communication_format = I2S_COMM_FORMAT_STAND_I2S;
    c.intr_alloc_flags = ESP_INTR_FLAG_LEVEL1;
    c.dma_buf_count = MUS_DMA_BUFS;
    c.dma_buf_len = MUS_DMA_LEN;
    c.use_apll = false;               // the S3 has no APLL: 160 MHz PLL, fractional divider
    c.tx_desc_auto_clear = true;      // silence on underflow
    c.fixed_mclk = 0;
    c.mclk_multiple = I2S_MCLK_MULTIPLE_128;
    c.bits_per_chan = I2S_BITS_PER_CHAN_DEFAULT;
    // 3.0.10: a teardown that did not run to the end (e.g. a prior power-off that
    // stopped early) can leave the driver half-installed, so the next install
    // returns ESP_ERR_INVALID_STATE and playback fails until a reboot. Clear any
    // stranded driver first; the result is ignored (nothing installed is fine too).
    i2s_driver_uninstall(I2S_NUM_0);
    esp_err_t ie = i2s_driver_install(I2S_NUM_0, &c, 0, nullptr);
    if (ie == ESP_ERR_NO_MEM) {
      // The 24 KB of internal DMA-capable RAM can be fragmented after heavy radio
      // or display use; give the heap a moment and try once more before giving up,
      // rather than failing on the first miss (there was no retry before 3.0.10).
      vTaskDelay(pdMS_TO_TICKS(20));
      i2s_driver_uninstall(I2S_NUM_0);
      ie = i2s_driver_install(I2S_NUM_0, &c, 0, nullptr);
    }
    if (ie != ESP_OK) {
      lastErr_ = esp_err_to_name(ie);  // real cause for the UI/log, not a generic "NO I2S"
      return false;
    }
    lastErr_ = nullptr;
    i2sOn = true;
    SetPinout();                      // MCLK, BCLK, WS, DOUT (AudioOutputI2S's pins)
    i2s_zero_dma_buffer(I2S_NUM_0);
    applied_ = rate_;
    dropPending();
    return true;
  }

  bool SetRate(int hz) override {
    if (!musRateOk((uint32_t)hz)) return false;  // checked before a track starts; never clocked
    rate_ = hz;
    hertz = (uint16_t)hz;             // unused: begin() above reads rate_
    gMusRate = (uint32_t)hz;
    if (!i2sOn || hz == applied_) return true;  // the same rate: no clock restart (it would cut the queued audio)
    if (i2s_set_sample_rates(I2S_NUM_0, (uint32_t)hz) != ESP_OK) return false;
    applied_ = hz;
    return true;
  }

  bool ConsumeSample(int16_t sample[2]) override {
    if (!i2sOn) return false;
    if (n_ == MUS_BLK && !push()) return false;
    int16_t ms[2] = {sample[0], sample[1]};
    MakeSampleStereo16(ms);
    if (mono) {  // one speaker: (L + R) / 2 on both channels
      const int32_t t = (int32_t)ms[LEFTCHANNEL] + ms[RIGHTCHANNEL];
      ms[LEFTCHANNEL] = ms[RIGHTCHANNEL] = (int16_t)(t >> 1);
    }
    {  // live envelope off the decoded signal (before Amplify, so the volume knob doesn't move it)
      int32_t a = ms[LEFTCHANNEL]; if (a < 0) a = -a;
      int32_t b = ms[RIGHTCHANNEL]; if (b < 0) b = -b;
      const int32_t mag = a > b ? a : b;              // 0..32767
      if (mag > gMusEnv) gMusEnv = mag;               // snap up on a transient (beat attack)
      else gMusEnv -= gMusEnv >> 7;                   // ~ exponential decay between beats
      gMusLevel = (uint8_t)(gMusEnv >> 7);            // 0..255
    }
    blk_[n_++] = ((uint32_t)(uint16_t)Amplify(ms[RIGHTCHANNEL]) << 16) | (uint16_t)Amplify(ms[LEFTCHANNEL]);
    gMusFrames = gMusFrames + 1;
    if (n_ == MUS_BLK) push();
    return true;
  }

  // Writes what is packed and fits into the DMA buffers now; true when nothing is left.
  bool push() {
    if (!i2sOn || !n_) return true;
    const size_t total = (size_t)n_ * 4;
    size_t w = 0;
    i2s_write(I2S_NUM_0, (const uint8_t*)blk_ + sent_, total - sent_, &w, 0);
    sent_ = (uint16_t)(sent_ + w);
    if (sent_ < total) return false;
    n_ = 0;
    sent_ = 0;
    return true;
  }
  void dropPending() {
    n_ = 0;
    sent_ = 0;
  }

  bool stop() override { return true; }
  bool halt() {
    applied_ = 0;
    dropPending();
    return AudioOutputI2S::stop();
  }
  bool running() const { return i2sOn; }
  // The esp_err_to_name() of the last failed begin(), or "NO I2S" if none was captured.
  const char* lastError() const { return lastErr_ ? lastErr_ : "NO I2S"; }

 private:
  uint32_t blk_[MUS_BLK];
  uint16_t n_ = 0, sent_ = 0;  // frames packed; bytes of them already written
  int rate_ = 44100;
  int applied_ = 0;
  const char* lastErr_ = nullptr;  // points to a static esp_err string, safe to keep
};

// SD reads cut to MUS_READ_MAX bytes (libflac asks for up to 64 KB at once).
class MusSrc : public AudioFileSourceFS {
 public:
  MusSrc() : AudioFileSourceFS(SD) {}
  uint32_t read(void* data, uint32_t len) override {
    return AudioFileSourceFS::read(data, len > MUS_READ_MAX ? MUS_READ_MAX : len);
  }
};

static int16_t musTo16(int32_t v, uint16_t bits) {
  if (bits > 16) return (int16_t)(v >> (bits - 16));
  if (bits < 16 && bits) return (int16_t)(v * (1 << (16 - bits)));
  return (int16_t)v;
}

// ---- FLAC: 1.9.9's decoder glue with our own sample loop -------------------------------------
// 1.9.9's begin() does not reset buffPtr/buffLen/sampleRate (a generator used again could read a
// freed frame or keep the old rate), its loop() shifts every 17..24 bit depth by 8 (20 bit plays
// 12 dB quiet), leaves 8/12 bit unscaled and spins without end once libflac aborts. begin() and
// loop() below fix that; libflac and the callbacks are 1.9.9's.
class MusFlacGen : public AudioGeneratorFLAC {
 public:
  bool begin(AudioFileSource* source, AudioOutput* out) override {
    buff[0] = buff[1] = nullptr;
    buffPtr = buffLen = 0;
    sampleRate = 0;
    bitsPerSample = 0;
    channels = 0;
    pend_ = false;
    why_ = nullptr;
    if (!AudioGeneratorFLAC::begin(source, out)) return false;
    out->SetBitsPerSample(16);  // we hand over 16 bit stereo pairs
    out->SetChannels(2);
    return true;
  }

  bool loop() override {
    if (!running) return false;
    if (pend_) {
      if (!output->ConsumeSample(lastSample)) return true;
      pend_ = false;
    }
    uint8_t decoded = 0;
    for (;;) {
      if (buffPtr >= buffLen) {
        if (decoded++ >= 2) break;  // at most two FLAC frames (or metadata blocks) per call
        buffPtr = buffLen = 0;
        const FLAC__bool ok = FLAC__stream_decoder_process_single(flac);
        const FLAC__StreamDecoderState st = FLAC__stream_decoder_get_state(flac);
        if (st == FLAC__STREAM_DECODER_END_OF_STREAM) {
          running = false;
          break;
        }
        if (!ok || st > FLAC__STREAM_DECODER_END_OF_STREAM) {  // aborted, out of memory, ...
          why_ = st == FLAC__STREAM_DECODER_MEMORY_ALLOCATION_ERROR ? "NO MEMORY FOR FLAC" : "FLAC DECODE ERROR";
          running = false;
          break;
        }
        if (buffPtr >= buffLen) continue;  // metadata, no audio yet
        const uint32_t sr = FLAC__stream_decoder_get_sample_rate(flac);
        if (sr != sampleRate) {
          if (musRateWhy(sr)) {
            why_ = gMusErrBuf;
            running = false;
            break;
          }
          sampleRate = sr;
          output->SetRate((int)sr);
        }
        bitsPerSample = (uint16_t)FLAC__stream_decoder_get_bits_per_sample(flac);
        channels = (uint16_t)FLAC__stream_decoder_get_channels(flac);
        continue;
      }
      lastSample[AudioOutput::LEFTCHANNEL] = musTo16(buff[0][buffPtr], bitsPerSample);
      lastSample[AudioOutput::RIGHTCHANNEL] = musTo16(buff[1][buffPtr], bitsPerSample);
      buffPtr++;
      if (!output->ConsumeSample(lastSample)) {
        pend_ = true;
        break;
      }
    }
    return running;
  }

  const char* why() const { return why_; }

 private:
  bool pend_ = false;
  const char* why_ = nullptr;
};

// Reads the STREAMINFO block (after an ID3v2 tag, if any) and puts the file back at its start.
// nullptr when the file can play; otherwise the musError() text.
static const char* musFlacProbe(AudioFileSource* f) {
  uint8_t b[34];
  if (f->read(b, 4) != 4) return "BAD FLAC FILE";
  if (memcmp(b, "ID3", 3) == 0) {
    uint8_t h[6];  // version (2), flags, 4 byte syncsafe size
    if (f->read(h, 6) != 6) return "BAD FLAC FILE";
    const uint32_t sz = ((uint32_t)(h[2] & 0x7F) << 21) | ((uint32_t)(h[3] & 0x7F) << 14) |
                        ((uint32_t)(h[4] & 0x7F) << 7) | (uint32_t)(h[5] & 0x7F);
    const uint32_t at = 10 + sz + ((h[1] & 0x10) ? 10 : 0);
    if (!f->seek((int32_t)at, SEEK_SET) || f->read(b, 4) != 4) return "BAD FLAC FILE";
  }
  if (memcmp(b, "fLaC", 4) != 0) return "BAD FLAC FILE";
  uint8_t hdr[4];
  if (f->read(hdr, 4) != 4 || (hdr[0] & 0x7F) != 0 || f->read(b, 34) != 34) return "BAD FLAC FILE";
  const uint32_t rate = ((uint32_t)b[10] << 12) | ((uint32_t)b[11] << 4) | (uint32_t)(b[12] >> 4);
  const uint32_t bits = ((((uint32_t)b[12] & 1) << 4) | (uint32_t)(b[13] >> 4)) + 1;
  if (bits > 24) {  // libflac 1.3.2's frame headers stop at 24 bit
    snprintf(gMusErrBuf, sizeof(gMusErrBuf), "%lu BIT FLAC NOT SUPPORTED", (unsigned long)bits);
    return gMusErrBuf;
  }
  const char* why = musRateWhy(rate);
  if (why) return why;
  if (!f->seek(0, SEEK_SET)) return "BAD FLAC FILE";
  return nullptr;
}

// ---- WAV: our own reader ------------------------------------------------------------------------
// PCM 8/16/24/32 bit and 32 bit float, plain (tag 1 or 3) or WAVE_FORMAT_EXTENSIBLE (0xFFFE with a
// PCM or float sub format), any channel count (the first two play). Each sample is cut to its top
// 16 bits. The caller closes the file.
class MusWavGen : public AudioGenerator {
 public:
  MusWavGen() {
    running = false;
    file = nullptr;
    output = nullptr;
  }

  bool begin(AudioFileSource* source, AudioOutput* out) override {
    running = false;
    pend_ = false;
    why_ = nullptr;
    file = source;
    output = out;
    if (!buf_) {
      buf_ = (uint8_t*)heap_caps_malloc(MUS_WAV_BUF, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
      if (!buf_) buf_ = (uint8_t*)heap_caps_malloc(MUS_WAV_BUF, MALLOC_CAP_8BIT);
      if (!buf_) { why_ = "NO MEMORY"; return false; }
    }
    if (!file || !output || !file->isOpen() || !parse()) return false;
    len_ = pos_ = 0;
    output->SetBitsPerSample(16);
    output->SetChannels(2);
    if (!output->begin()) return false;
    output->SetRate((int)rate_);
    running = true;
    return true;
  }

  bool loop() override {
    if (!running) return false;
    if (pend_) {
      if (!output->ConsumeSample(lastSample)) return true;
      pend_ = false;
    }
    for (;;) {
      if (pos_ + frame_ > len_) {
        if (!left_) { running = false; break; }
        uint32_t want = MUS_WAV_BUF - MUS_WAV_BUF % frame_;
        if (want > left_) want = left_;
        const uint32_t got = file->read(buf_, want);
        left_ = got >= left_ ? 0 : left_ - got;
        len_ = got - got % frame_;
        pos_ = 0;
        if (!len_) { running = false; break; }
      }
      const uint8_t* p = buf_ + pos_;
      pos_ += frame_;
      lastSample[AudioOutput::LEFTCHANNEL] = sample(p);
      lastSample[AudioOutput::RIGHTCHANNEL] = ch_ > 1 ? sample(p + bytes_) : lastSample[AudioOutput::LEFTCHANNEL];
      if (!output->ConsumeSample(lastSample)) {
        pend_ = true;
        break;
      }
    }
    return running;
  }

  bool stop() override {
    running = false;
    return true;
  }
  bool isRunning() override { return running; }
  const char* why() const { return why_; }

 private:
  static uint16_t le16(const uint8_t* p) { return (uint16_t)(p[0] | (p[1] << 8)); }
  static uint32_t le32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
  }

  int16_t sample(const uint8_t* p) const {
    if (float_) {
      float f;
      memcpy(&f, p, 4);
      if (!(f == f)) return 0;  // NaN
      const float v = f * 32767.0f;
      return v >= 32767.0f ? (int16_t)32767 : v <= -32768.0f ? (int16_t)-32768 : (int16_t)v;
    }
    switch (bytes_) {
      case 1: return (int16_t)(((int)p[0] - 128) * 256);     // 8 bit WAV is unsigned
      case 2: return (int16_t)le16(p);
      case 3: return (int16_t)le16(p + 1);                   // the top two bytes
      default: return (int16_t)le16(p + 2);
    }
  }

  bool parse() {
    uint8_t h[40];
    if (file->read(h, 12) != 12 || memcmp(h, "RIFF", 4) != 0 || memcmp(h + 8, "WAVE", 4) != 0) {
      why_ = "BAD WAV FILE";
      return false;
    }
    bool fmt = false;
    for (uint8_t k = 0; k < 64; k++) {
      uint8_t c[8];
      if (file->read(c, 8) != 8) break;
      const uint32_t sz = le32(c + 4);
      if (memcmp(c, "fmt ", 4) == 0) {
        const uint32_t take = sz < sizeof(h) ? sz : (uint32_t)sizeof(h);
        if (take < 16 || file->read(h, take) != take) break;
        const uint32_t skip = sz - take + (sz & 1);
        if (skip && !file->seek((int32_t)skip, SEEK_CUR)) break;
        uint16_t tag = le16(h);
        if (tag == 0xFFFE && take >= 26) tag = le16(h + 24);  // EXTENSIBLE: the sub format GUID's first word
        ch_ = le16(h + 2);
        rate_ = le32(h + 4);
        frame_ = le16(h + 12);
        const uint16_t bits = le16(h + 14);
        if (!ch_ || !frame_ || frame_ % ch_) break;
        bytes_ = (uint16_t)(frame_ / ch_);
        float_ = tag == 3;
        if (!((tag == 1 && bytes_ >= 1 && bytes_ <= 4) || (tag == 3 && bytes_ == 4 && bits == 32))) {
          why_ = "WAV FORMAT NOT SUPPORTED";
          return false;
        }
        fmt = true;
      } else if (memcmp(c, "data", 4) == 0) {
        if (!fmt) break;
        const uint32_t size = file->getSize(), at = file->getPos();
        const uint32_t rest = size > at ? size - at : 0;
        left_ = (sz == 0 || sz > rest) ? rest : sz;  // 0 or 0xFFFFFFFF from streaming writers
        why_ = musRateWhy(rate_);
        return why_ == nullptr;
      } else if (!file->seek((int32_t)(sz + (sz & 1)), SEEK_CUR)) {
        break;
      }
    }
    why_ = "BAD WAV FILE";
    return false;
  }

  uint8_t* buf_ = nullptr;
  uint32_t len_ = 0, pos_ = 0, left_ = 0, rate_ = 0;
  uint16_t ch_ = 0, bytes_ = 0, frame_ = 0;
  bool float_ = false, pend_ = false;
  const char* why_ = nullptr;
};

static MusI2sOut* gMusOut = nullptr;
static AudioGeneratorMP3* gMusMp3 = nullptr;
static MusFlacGen* gMusFlac = nullptr;
static MusWavGen* gMusWav = nullptr;
static AudioGenerator* gMusGen = nullptr;  // the loaded track's generator (one of the three)
static MusSrc* gMusSrc = nullptr;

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

// Reset, clocks (MCLK pin, 128 x fs), slave I2S 16 bit, DAC path on: es8311_init() with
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
  // Clock dividers: the coeff_div row for MCLK = 128 x fs (identical for 8, 11.025, 12, 16,
  // 22.05, 24, 32, 44.1, 48, 64, 88.2 and 96 kHz): pre_div 1, pre_multi 2x (code 1), adc_div 1,
  // dac_div 1, single speed, LRCK divider 0x00FF, BCLK divider 4, ADC and DAC OSR 0x10.
  r = tpI2cRead8(MUS_CODEC, 0x02);
  if (r < 0) return false;
  musCw(0x02, (uint8_t)((r & 0x07) | ((1 - 1) << 5) | (1 << 3)));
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

// ---- the track list --------------------------------------------------------------------------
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

static uint8_t musKindOf(const char* name) {
  const char* slash = strrchr(name, '/');
  const char* base = slash ? slash + 1 : name;
  const char* dot = strrchr(base, '.');
  if (!dot || dot == base) return MUS_K_NONE;
  if (strcasecmp(dot, ".mp3") == 0) return MUS_K_MP3;
  if (strcasecmp(dot, ".flac") == 0) return MUS_K_FLAC;
  if (strcasecmp(dot, ".wav") == 0) return MUS_K_WAV;
  return MUS_K_NONE;
}

// Path order, case-insensitive, with '/' below every other character so a folder's files stay
// together ("Album/..." before "Album 2/...").
static int musPathCmp(const char* a, const char* b) {
  for (;; a++, b++) {
    int x = (unsigned char)*a, y = (unsigned char)*b;
    x = x == '/' ? 1 : tolower(x);
    y = y == '/' ? 1 : tolower(y);
    if (x != y || !x) return x - y;
  }
}

static int musCmp(const void* a, const void* b) {
  return musPathCmp(gMusSortText + *(const uint32_t*)a, gMusSortText + *(const uint32_t*)b);
}

static const char* musPathOf(const MusList* l, uint16_t i) { return l->text + l->off[i]; }
static const char* musNameOf(const MusList* l, uint16_t i) {
  const char* p = musPathOf(l, i);
  return p + strlen(p) + 1;
}

struct MusScan {
  MusList* l;
  size_t rootLen;      // strlen of the scanned root ("/sd/music" or "/sd")
  uint16_t visits;
  char path[MUS_PATH_MAX];
};

// Adds s.path (len chars, "/sd/...") to the list as "path\0Folder/Track\0".
static void musAdd(MusScan& s, size_t len) {
  MusList* l = s.l;
  const size_t mnt = strlen(MUS_MOUNT);
  const char* rel = s.path + mnt;
  const size_t relLen = len - mnt;
  const char* file = strrchr(s.path, '/') + 1;
  const char* dot = strrchr(file, '.');
  const size_t stem = (size_t)(dot - file);
  const char* folder = nullptr;
  size_t folderLen = 0;
  if ((size_t)(file - 1 - s.path) > s.rootLen) {  // in a folder below the root: show "Folder/"
    const char* end = file - 1;
    folder = end;
    while (folder > s.path && folder[-1] != '/') folder--;
    folderLen = (size_t)(end - folder);
  }
  const size_t need = relLen + 1 + (folder ? folderLen + 1 : 0) + stem + 1;
  if (l->used + need > l->cap) return;
  char* p = l->text + l->used;
  memcpy(p, rel, relLen + 1);
  char* q = p + relLen + 1;
  if (folder) {
    memcpy(q, folder, folderLen);
    q[folderLen] = '/';
    q += folderLen + 1;
  }
  memcpy(q, file, stem);
  q[stem] = '\0';
  l->off[l->n++] = l->used;
  l->used += (uint32_t)need;
}

// s.path holds the folder (len chars); depth 0 is the root.
static void musScanDir(MusScan& s, size_t len, uint8_t depth) {
  // "/sd" alone is opened as "/sd/" (the volume root), as the earlier scan did.
  if (len == strlen(MUS_MOUNT)) { s.path[len] = '/'; s.path[len + 1] = '\0'; }
  DIR* d = opendir(s.path);
  s.path[len] = '\0';
  if (!d) return;
  struct dirent* e;
  while (s.l->n < MUS_MAX && s.visits < MUS_VISIT_MAX && (e = readdir(d)) != nullptr) {
    s.visits++;
    const char* nm = e->d_name;
    if (nm[0] == '.') continue;  // hidden files and folders, macOS "._" copies
    const size_t nl = strlen(nm);
    if (len + 1 + nl + 1 > sizeof(s.path)) continue;
    const bool dir = e->d_type == DT_DIR;
    if (dir) {
      if (depth >= MUS_DEPTH) continue;
      if (strcasecmp(nm, "System Volume Information") == 0 || strcasecmp(nm, "$RECYCLE.BIN") == 0) continue;
    } else if (musKindOf(nm) == MUS_K_NONE) {
      continue;
    }
    s.path[len] = '/';
    memcpy(s.path + len + 1, nm, nl + 1);
    if (dir) musScanDir(s, len + 1 + nl, (uint8_t)(depth + 1));
    else musAdd(s, len + 1 + nl);
    s.path[len] = '\0';
  }
  closedir(d);
}

// ---- track control (under gMusMx; loop() or the audio task) ------------------------------------
static const char* musGenWhy() {
  if (gMusGen && gMusGen == gMusFlac) return gMusFlac->why();
  if (gMusGen && gMusGen == gMusWav) return gMusWav->why();
  return nullptr;
}

static void musUnloadLocked() {
  if (gMusLoaded) {
    gMusGen->stop();  // the I2S output keeps running
    gMusLoaded = false;
  }
  gMusSrc->close();
}

static bool musOpenLocked(uint16_t i) {
  musUnloadLocked();
  if (!gMusList || i >= gMusList->n) {
    gMusErr = "NO SUCH TRACK";
    return false;
  }
  const char* path = musPathOf(gMusList, i);
  const uint8_t kind = musKindOf(path);
  if (!gMusSrc->open(path)) {
    gMusSrc->close();
    gMusErr = "CANNOT OPEN FILE";
    return false;
  }
  if (kind == MUS_K_FLAC) {
    const char* why = musFlacProbe(gMusSrc);
    if (why) {
      gMusSrc->close();
      gMusErr = why;
      return false;
    }
    gMusGen = gMusFlac;
  } else if (kind == MUS_K_WAV) {
    gMusGen = gMusWav;
  } else {
    gMusGen = gMusMp3;
  }
  gMusFrames = 0;
  if (!gMusGen->begin(gMusSrc, gMusOut)) {  // a failed begin() leaves nothing to stop
    const char* why = musGenWhy();
    gMusSrc->close();
    gMusErr = why ? why : "CANNOT PLAY FILE";
    return false;
  }
  gMusLoaded = true;
  gMusCur = (int16_t)i;
  return true;
}

// The audio task, at the end of a track: the next one that opens, or drain and finish.
// Honours repeat (off / all / one) and shuffle. gMusCur still holds the just-finished track here
// (musUnloadLocked leaves it), so capture it before unloading.
static void musTrackEndLocked() {
  const char* why = musGenWhy();
  if (why) gMusErr = why;  // the track stopped on an error: keep the reason
  const int32_t finished = gMusCur;
  musUnloadLocked();
  const uint16_t n = gMusList ? gMusList->n : 0;
  if (n) {
    // Repeat one: play the same track again.
    if (gMusRepeat == 2 && finished >= 0 && finished < (int32_t)n && musOpenLocked((uint16_t)finished)) return;
    // Shuffle: a random track (not the one that just finished, when there is a choice).
    if (gMusShuffle) {
      for (uint8_t t = 0; t < 12; t++) {
        const uint16_t pick = (uint16_t)(musRand() % n);
        if (n > 1 && (int32_t)pick == finished) continue;
        if (musOpenLocked(pick)) return;
      }
    }
    // In order from the next track.
    for (int32_t next = finished + 1; next < (int32_t)n; next++)
      if (musOpenLocked((uint16_t)next)) return;
    // Repeat all: wrap round to the start.
    if (gMusRepeat == 1)
      for (int32_t next = 0; next <= finished && next < (int32_t)n; next++)
        if (musOpenLocked((uint16_t)next)) return;
  }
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
      gMusOut->push();  // the last track's final frames
      const uint32_t rate = gMusRate ? gMusRate : 44100;
      const uint32_t drainMs = (uint32_t)(MUS_DMA_BUFS * MUS_DMA_LEN + MUS_BLK) * 1000u / rate + MUS_DRAIN_MS;
      if (millis() - gMusDrainAt >= drainMs) {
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
    gMusOut->SetOutputModeMono(true);  // one speaker: (L + R) / 2 on both channels
  }
  if (!gMusSrc) {
    gMusSrc = new (std::nothrow) MusSrc();
    if (!gMusSrc) { gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusMp3) {
    const int size = AudioGeneratorMP3::preAllocSize();
    void* mem = heap_caps_malloc((size_t)size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!mem) mem = heap_caps_malloc((size_t)size, MALLOC_CAP_8BIT);
    if (!mem) { gMusErr = "NO MEMORY"; return false; }
    gMusMp3 = new (std::nothrow) AudioGeneratorMP3(mem, size);
    if (!gMusMp3) { heap_caps_free(mem); gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusFlac) {
    gMusFlac = new (std::nothrow) MusFlacGen();
    if (!gMusFlac) { gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusWav) {
    gMusWav = new (std::nothrow) MusWavGen();
    if (!gMusWav) { gMusErr = "NO MEMORY"; return false; }
  }
  if (!gMusGen) gMusGen = gMusMp3;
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
  const bool i2sOk = gMusOut->begin();  // I2S on: MCLK to the codec before its setup (Espressif's order)
  musUnlock();
  if (!i2sOk) {
    if (gMusPrevMhz && gMusPrevMhz < MUS_CPU_MHZ) setCpuFrequencyMhz(gMusPrevMhz);
    gMusErr = gMusOut->lastError();  // the real cause (e.g. ESP_ERR_NO_MEM), "NO I2S" if unknown
    return false;
  }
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

// "Folder/Track" (the parent folder and the file name without its extension); just "Track" for a
// file right in /music (or the card root).
static const char* musName(uint16_t i) {
  if (!gMusList || i >= gMusList->n) return "";
  return musNameOf(gMusList, i);
}

static int16_t musCurrent() { return gMusCur; }
static bool musPlaying() { return gMusCur >= 0; }
static bool musPaused() { return gMusLoaded && gMusPausedF; }
static uint8_t musVolume() { return gMusVol; }
// 3.0.5: live audio envelope 0..255 while a track plays (0 when stopped or paused). Groundwork for
// music-to-band sync: next build maps this to show-control sends so the bands pulse with the beat.
static uint8_t musLevel() { return (gMusCur >= 0 && !gMusPausedF) ? gMusLevel : 0; }

static uint32_t musPosS() {
  const uint32_t rate = gMusRate;
  return (gMusCur >= 0 && rate) ? gMusFrames / rate : 0;
}

static void musStop() {
  musEnsureMx();
  if (!gMusMx) return;
  musLock();
  if (gMusSrc) musUnloadLocked();
  gMusCur = -1;
  gMusPausedF = false;
  gMusDrainAt = 0;
  gMusEnded = false;
  gMusFrames = 0;
  musUnlock();
  musPowerOff();
}

// Starts track i, or the first one after it (step +1 or -1, wrapping when wrap) that can play.
// Returns the track that plays, or -1 (nothing plays; musError() says why).
static int32_t musGo(uint16_t i, int8_t step, bool wrap) {
  musEnsureMx();
  if (!gMusMx) { gMusErr = "NO MEMORY"; return -1; }
  const uint16_t n = musCount();
  if (i >= n) { gMusErr = "NO SUCH TRACK"; return -1; }
  if (!sdlMount(millis())) { gMusErr = "NO SD CARD"; return -1; }
  if (!musPowerOn()) return -1;
  musLock();
  if (gMusOut->running()) {
    i2s_zero_dma_buffer(I2S_NUM_0);  // the old track stops now
    gMusOut->dropPending();
  }
  const uint16_t tries = wrap ? n : (step > 0 ? (uint16_t)(n - i) : (uint16_t)(i + 1));
  int32_t played = -1;
  int32_t k = i;
  for (uint16_t t = 0; t < tries; t++) {
    if (musOpenLocked((uint16_t)k)) { played = k; break; }
    k += step;
    if (k >= (int32_t)n) k = 0;
    if (k < 0) k = n - 1;
  }
  gMusPausedF = false;
  gMusDrainAt = 0;
  gMusEnded = false;
  musUnlock();
  if (played < 0) {
    const char* why = gMusErr;
    musStop();
    gMusErr = why;
    return -1;
  }
  if (played == (int32_t)i) gMusErr = "";  // else: why track i was skipped
  xTaskNotifyGive(gMusTask);
  return played;
}

// Plays track i. If it cannot play (an unsupported rate or format, a bad file) the next track that
// can play starts instead, and musPlay() returns false with the reason in musError().
static bool musPlay(uint16_t i) { return musGo(i, +1, false) == (int32_t)i; }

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
  if (gMusShuffle && n > 1) {
    for (uint8_t t = 0; t < 12; t++) {
      const uint16_t pick = (uint16_t)(musRand() % n);
      if ((int16_t)pick == cur) continue;
      musGo(pick, +1, true);
      return;
    }
  }
  musGo(cur < 0 ? 0 : (uint16_t)((cur + 1) % n), +1, true);
}

static void musPrev() {
  const uint16_t n = musCount();
  if (!n) return;
  const int16_t cur = gMusCur;
  if (cur < 0) { musGo(0, +1, true); return; }
  if (musPosS() >= MUS_PREV_RESTART_S) { musGo((uint16_t)cur, -1, true); return; }
  musGo(cur == 0 ? (uint16_t)(n - 1) : (uint16_t)(cur - 1), -1, true);
}

static void musSetVolume(uint8_t v) {
  if (v > 10) v = 10;
  gMusVol = v;
  if (gMusPowered) musCodecVolume();
}

// 3.0.6: shuffle and repeat, read and set by the pager's music screen.
static uint8_t musRepeat() { return gMusRepeat; }               // 0 off, 1 all, 2 one
static void musSetRepeat(uint8_t m) { gMusRepeat = (m > 2) ? 0 : m; }
static void musCycleRepeat() { gMusRepeat = (uint8_t)((gMusRepeat + 1) % 3); }
static bool musShuffle() { return gMusShuffle; }
static void musSetShuffle(bool on) { gMusShuffle = on; }

// 3.0.6: the album-art file for track i, as a VFS path ("/sd/music/Album/cover.jpg"), or false if
// the folder holds none. The track list keeps SD-library paths ("/music/..."); album art is read
// through the VFS mount (MUS_MOUNT), so this adds the mount prefix. Tries the usual cover names.
static bool musCoverPath(uint16_t i, char* out, size_t cap) {
  if (!gMusList || i >= gMusList->n || !out || cap < 16) return false;
  const char* path = musPathOf(gMusList, i);      // "/music/Album/01 Song.flac" (no mount prefix)
  const char* slash = strrchr(path, '/');
  if (!slash) return false;
  const int dirLen = (int)(slash - path);         // "/music/Album"
  static const char* const names[] = {"cover.jpg", "cover.jpeg", "folder.jpg", "front.jpg",
                                       "album.jpg", "albumart.jpg"};
  for (uint8_t k = 0; k < sizeof(names) / sizeof(names[0]); k++) {
    const int wrote = snprintf(out, cap, "%s%.*s/%s", MUS_MOUNT, dirLen, path, names[k]);
    if (wrote <= 0 || (size_t)wrote >= cap) continue;
    struct stat st;
    if (stat(out, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) return true;
  }
  return false;
}

// Lists the tracks. A track that is playing keeps playing (and keeps its place in the new list);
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
  MusScan* s = (MusScan*)heap_caps_malloc(sizeof(MusScan), MALLOC_CAP_8BIT);  // off loop()'s stack
  if (!s) { heap_caps_free(nl); gMusErr = "NO MEMORY"; return musCount(); }
  s->l = nl;
  s->visits = 0;
  const size_t mnt = strlen(MUS_MOUNT);
  snprintf(s->path, sizeof(s->path), "%s/music", MUS_MOUNT);
  DIR* probe = opendir(s->path);
  if (!probe) {  // no /music: the whole card
    snprintf(s->path, sizeof(s->path), "%s/", MUS_MOUNT);
    probe = opendir(s->path);
    s->path[mnt] = '\0';
  }
  if (!probe) {
    heap_caps_free(s);
    heap_caps_free(nl);
    gMusErr = "CANNOT READ CARD";
    return musCount();
  }
  closedir(probe);
  s->rootLen = strlen(s->path);
  musScanDir(*s, s->rootLen, 0);
  heap_caps_free(s);
  gMusSortText = nl->text;
  qsort(nl->off, nl->n, sizeof(nl->off[0]), musCmp);
  gMusSortText = nullptr;

  bool lost = false;
  musLock();
  MusList* old = gMusList;
  const int16_t cur = gMusCur;
  if (cur >= 0 && old && cur < (int16_t)old->n) {
    const char* path = musPathOf(old, (uint16_t)cur);
    int16_t found = -1;
    for (uint16_t i = 0; i < nl->n; i++)
      if (strcmp(musPathOf(nl, i), path) == 0) { found = (int16_t)i; break; }
    gMusCur = found;
    lost = found < 0;
  }
  gMusList = nl;
  musUnlock();
  if (old) heap_caps_free(old);
  if (lost) musStop();
  gMusErr = nl->n ? "" : "NO MUSIC FILES";
  return nl->n;
}

// loop(): powers the audio down once the last track has played out. Cheap otherwise.
static void musService(uint32_t now) {
  (void)now;
  if (gMusEnded) musStop();
}

#endif  // MM_TPAGER
