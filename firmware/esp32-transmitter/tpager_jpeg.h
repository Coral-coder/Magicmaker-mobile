// tpager_jpeg.h - album art for the pager's music screen (MM_TPAGER builds only).
//
// Reads a cover file (cover.jpg / folder.jpg / front.jpg / album.jpg / albumart.jpg, found by
// tpager_music.h's musCoverPath) from the SD card and decodes it into a small RGB565 box kept in
// PSRAM, then blits that box straight onto the ST7796 panel next to the now-playing text. Everything
// here fails safe: no cover file, a file too big, an allocation that fails or a JPEG that will not
// decode all leave gTpArtOk false, and the music screen draws a framed placeholder instead - the
// player keeps working either way. The whole JPEG is read into RAM once under the music lock (it
// shares the SD card with the audio task), then decoded from memory with no further card access.
//
// JPEG decoding uses the TJpg_Decoder library (Bodmer, FreeBSD licence), installed by the firmware
// CI for the pager build only; it is never compiled into the other boards (this header is reached
// only through tpager_app.h, which is an MM_TPAGER build).
#pragma once

#include "tpager_hw.h"

#if MM_TPAGER

#include <TJpg_Decoder.h>
#include "tpager_display.h"
#include "tpager_music.h"

static const uint16_t TPJ_ART = 114;             // album-art box side, in pixels (6 text rows tall)
static const uint32_t TPJ_MAX_JPG = 1500000;     // skip a cover file larger than this (PSRAM guard)

static uint16_t* gTpArt = nullptr;               // TPJ_ART x TPJ_ART, big-endian RGB565, in PSRAM
static bool gTpArtOk = false;                     // gTpArt holds a decoded cover
static int16_t gTpArtTrack = -2;                  // the track gTpArt was decoded for (-2 = none yet)
static int16_t gTpArtOffX = 0, gTpArtOffY = 0;    // where the scaled image's origin lands in the box

static bool tpArtAlloc() {
  if (gTpArt) return true;
  gTpArt = (uint16_t*)heap_caps_malloc((size_t)TPJ_ART * TPJ_ART * 2, MALLOC_CAP_SPIRAM);
  if (!gTpArt) gTpArt = (uint16_t*)malloc((size_t)TPJ_ART * TPJ_ART * 2);
  return gTpArt != nullptr;
}

// TJpg_Decoder output callback: copy one decoded block into the centred box (already big-endian via
// setSwapBytes(true)), clipping anything that falls outside the box. Returning true keeps decoding.
static bool tpArtBlock(int16_t x, int16_t y, uint16_t w, uint16_t h, uint16_t* bmp) {
  if (!gTpArt) return false;
  for (uint16_t j = 0; j < h; j++) {
    const int by = gTpArtOffY + y + (int)j;
    if (by < 0 || by >= (int)TPJ_ART) continue;
    for (uint16_t i = 0; i < w; i++) {
      const int bx = gTpArtOffX + x + (int)i;
      if (bx < 0 || bx >= (int)TPJ_ART) continue;
      gTpArt[(uint32_t)by * TPJ_ART + (uint32_t)bx] = bmp[(uint32_t)j * w + i];
    }
  }
  return true;
}

// Decode track's cover into gTpArt. Sets gTpArtTrack (so it runs once per track) and gTpArtOk.
static void tpArtLoad(int16_t track) {
  gTpArtTrack = track;
  gTpArtOk = false;
  if (track < 0) return;
  if (!tpArtAlloc()) return;

  char vpath[MUS_PATH_MAX];
  if (!musCoverPath((uint16_t)track, vpath, sizeof(vpath))) return;   // no cover file in the folder
  const char* sdPath = vpath + strlen(MUS_MOUNT);                     // SD.h path ("/music/.../cover.jpg")

  // Read the whole file into RAM under the music lock (the audio task also reads the card).
  uint8_t* jpg = nullptr;
  size_t len = 0;
  const bool haveLock = (gMusMx != nullptr);
  if (haveLock) musLock();
  {
    File f = SD.open(sdPath, FILE_READ);
    if (f) {
      const size_t sz = (size_t)f.size();
      if (sz > 0 && sz <= TPJ_MAX_JPG) {
        jpg = (uint8_t*)heap_caps_malloc(sz, MALLOC_CAP_SPIRAM);
        if (!jpg) jpg = (uint8_t*)malloc(sz);
        if (jpg) len = f.read(jpg, sz);
      }
      f.close();
    }
  }
  if (haveLock) musUnlock();
  if (!jpg || len == 0) { if (jpg) free(jpg); return; }

  // Decode from memory: measure, pick a 1/2/4/8 scale that fits the box, centre and fill, then draw.
  uint16_t iw = 0, ih = 0;
  TJpgDec.setSwapBytes(true);
  TJpgDec.setJpgScale(1);
  if (TJpgDec.getJpgSize(&iw, &ih, jpg, (uint32_t)len) != JDR_OK || iw == 0 || ih == 0) { free(jpg); return; }
  uint8_t scale = 1;
  while (scale < 8 && (((iw + scale - 1) / scale) > TPJ_ART || ((ih + scale - 1) / scale) > TPJ_ART)) scale <<= 1;
  const int sw = (iw + scale - 1) / scale, sh = (ih + scale - 1) / scale;
  gTpArtOffX = (int16_t)(((int)TPJ_ART - sw) / 2);   // negative when the cover still exceeds the box (clipped)
  gTpArtOffY = (int16_t)(((int)TPJ_ART - sh) / 2);

  const uint16_t bg = tpdSwap(gTpdBg);
  for (uint32_t p = 0; p < (uint32_t)TPJ_ART * TPJ_ART; p++) gTpArt[p] = bg;

  TJpgDec.setJpgScale(scale);
  TJpgDec.setCallback(tpArtBlock);
  const JRESULT r = TJpgDec.drawJpg(0, 0, jpg, (uint32_t)len);
  free(jpg);
  gTpArtOk = (r == JDR_OK);
}

// Blit the decoded box to the panel at absolute (x0, y0) in the panel's logical area (TPD_YOFF is
// added here, as the display helpers do). Does nothing without a decoded cover.
static void tpArtBlit(uint16_t x0, uint16_t y0) {
  if (!gTpArtOk || !gTpArt || !gTpdOk || !gTpdAwake) return;
  const uint16_t xe = (uint16_t)(x0 + TPJ_ART - 1);
  const uint16_t ys = (uint16_t)(y0 + TPD_YOFF), ye = (uint16_t)(ys + TPJ_ART - 1);
  const uint8_t ca[4] = {(uint8_t)(x0 >> 8), (uint8_t)x0, (uint8_t)(xe >> 8), (uint8_t)xe};
  const uint8_t ra[4] = {(uint8_t)(ys >> 8), (uint8_t)ys, (uint8_t)(ye >> 8), (uint8_t)ye};
  tpdCmd(0x2A, ca, 4);
  tpdCmd(0x2B, ra, 4);
  SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_DISP_CS, LOW);
  digitalWrite(TP_DISP_DC, LOW);
  SPI.write(0x2C);
  digitalWrite(TP_DISP_DC, HIGH);
  SPI.writeBytes((const uint8_t*)gTpArt, (uint32_t)TPJ_ART * TPJ_ART * 2);
  digitalWrite(TP_DISP_CS, HIGH);
  SPI.endTransaction();
}

static bool tpArtHave() { return gTpArtOk; }

#endif  // MM_TPAGER
