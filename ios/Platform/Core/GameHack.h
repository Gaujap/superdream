// Lets the 3D interface read a game that was built from changed sources of Emerald. Every address that it asks for is that of the
// original cartridge and is turned into the place of the same thing in the running game. Pointers that come back are turned the
// other way. What has no counterpart reads as zero, so scenes that depend on it stay in the original picture.
// SD_HACK names the map, made from the symbols of both builds.
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint32_t from, length, to; } HackSpan;
typedef struct { uint32_t block, from, length, to; } HackField;
static struct {
  HackSpan *spans, *back;  // in order of from, and of to
  HackSpan blocks[3];      // original address, size and the pointer of the running game
  HackField *fields;
  uint32_t *maps, *layouts;  // pairs: number in the running game, number in the original
  uint8_t *fixed;            // bytes of tables whose map numbers were translated beforehand
  uint32_t count, blockCount, fieldCount, mapCount, layoutCount, fixedCount;
  bool active;
} hack;

static void hackClose(void) {
  free(hack.spans); free(hack.back); free(hack.fields); free(hack.maps); free(hack.layouts); free(hack.fixed);
  memset(&hack, 0, sizeof hack);
}
static int hackOrder(const void *a, const void *b) {
  uint32_t x = ((const HackSpan *)a)->to, y = ((const HackSpan *)b)->to;
  return x < y ? -1 : x > y;
}
static bool hackApply(struct mCore *core) {
  hackClose();
  const char *path = getenv("SD_HACK");
  uint32_t crc = 0, head[14];
  if (!path || !*path || core->platform(core) != mPLATFORM_GBA) return false;
  core->checksum(core, &crc, mCHECKSUM_CRC32);
  FILE *f = fopen(path, "rb");
  if (!f) return false;
  // magic 2 words, sha1 5, crc, six counts
  bool good = fread(head, 4, 14, f) == 14 && !memcmp(head, "SDHACK2", 8) && head[7] == crc && head[8] < 1000000 && head[9] <= 3 && head[10] < 4000 && head[11] < 10000 && head[12] < 10000 && head[13] < 1000000;
  if (good) {
    hack.count = head[8]; hack.blockCount = head[9]; hack.fieldCount = head[10]; hack.mapCount = head[11]; hack.layoutCount = head[12]; hack.fixedCount = head[13];
    hack.layouts = malloc(hack.layoutCount * 8 + 1); hack.fixed = malloc(hack.fixedCount + 1);
    hack.spans = malloc(hack.count * sizeof(HackSpan)); hack.back = malloc(hack.count * sizeof(HackSpan));
    hack.fields = malloc(hack.fieldCount * sizeof(HackField)); hack.maps = malloc(hack.mapCount * 8);
    good = hack.layouts && hack.fixed && hack.spans && hack.back && hack.fields && hack.maps && fread(hack.spans, sizeof(HackSpan), hack.count, f) == hack.count &&
      fread(hack.blocks, sizeof(HackSpan), hack.blockCount, f) == hack.blockCount && fread(hack.fields, sizeof(HackField), hack.fieldCount, f) == hack.fieldCount &&
      fread(hack.maps, 8, hack.mapCount, f) == hack.mapCount && fread(hack.layouts, 8, hack.layoutCount, f) == hack.layoutCount &&
      fread(hack.fixed, 1, hack.fixedCount, f) == hack.fixedCount;
  }
  fclose(f);
  if (!good) { hackClose(); return false; }
  memcpy(hack.back, hack.spans, hack.count * sizeof(HackSpan));
  qsort(hack.back, hack.count, sizeof(HackSpan), hackOrder);
  return hack.active = true;
}

static uint32_t hackAddress(uint32_t a) {
  unsigned area = a >> 24;
  if (area != 2 && area != 3 && area != 8 && area != 9) return a;
  if (a >= 0x03007000 && a < 0x03008000) return a;  // stack and BIOS
  if (area == 8 && a < 0x080000c0) return a;
  for (uint32_t i = 0; i < hack.blockCount; i++) {
    uint32_t at = a - hack.blocks[i].from;
    if (at >= hack.blocks[i].length) continue;
    uint32_t live = core->busRead32(core, hack.blocks[i].to);
    for (uint32_t k = 0; k < hack.fieldCount; k++)
      if (hack.fields[k].block == i && at - hack.fields[k].from < hack.fields[k].length) return live ? live + hack.fields[k].to + (at - hack.fields[k].from) : 0;
    return 0;
  }
  uint32_t lo = 0, hi = hack.count;
  while (lo < hi) { uint32_t m = (lo + hi) / 2; if (hack.spans[m].from <= a) lo = m + 1; else hi = m; }
  if (!lo) return 0;
  const HackSpan *s = &hack.spans[lo - 1];
  return a - s->from < s->length ? s->to + (a - s->from) : 0;
}
static uint32_t hackPointer(uint32_t v) {
  unsigned area = v >> 24;
  if (area != 2 && area != 3 && area != 8 && area != 9) return v;
  for (uint32_t i = 0; i < hack.blockCount; i++) {
    uint32_t live = core->busRead32(core, hack.blocks[i].to), at = v - live;
    if (!live || at >= hack.blocks[i].length) continue;
    for (uint32_t k = 0; k < hack.fieldCount; k++)
      if (hack.fields[k].block == i && at - hack.fields[k].to < hack.fields[k].length) return hack.blocks[i].from + hack.fields[k].from + (at - hack.fields[k].to);
    return v;
  }
  uint32_t lo = 0, hi = hack.count;
  while (lo < hi) { uint32_t m = (lo + hi) / 2; if (hack.back[m].to <= v) lo = m + 1; else hi = m; }
  if (lo) {
    const HackSpan *s = &hack.back[lo - 1];
    if (v - s->to < s->length) return s->from + (v - s->to);
  }
  return area >= 8 ? v + 0x30000000 : v;  // no such thing in the original
}
// The current map, as group and number.
static unsigned hackMapID(unsigned id) {
  unsigned key = (id & 255) << 8 | id >> 8;
  for (uint32_t i = 0; i < hack.mapCount; i++)
    if (hack.maps[2 * i] == key) return (hack.maps[2 * i + 1] >> 8 & 255) | (hack.maps[2 * i + 1] & 255) << 8;
  return id;
}
static unsigned hackLayoutID(unsigned id) {
  for (uint32_t i = 0; i < hack.layoutCount; i++) if (hack.layouts[2 * i] == id) return hack.layouts[2 * i + 1];
  return id;
}
// Where the game keeps a pair of map group and number: the place and the warps of the save, and the last, next and dive warps.
static bool hackLocation(uint32_t a) {
  if (!hack.blockCount) return false;
  uint32_t at = a - hack.blocks[0].from;
  return (at >= 4 && at < 0x2c && ((at - 4) & 7) < 2) || (a >= 0x020322dc && a < 0x020322f4 && ((a - 0x020322dc) & 7) < 2);
}
static bool hackLayout(uint32_t a) { return hack.blockCount && ((a & ~1u) == hack.blocks[0].from + 0x32 || (a & ~1u) == 0x0203732a); }
static unsigned hackRead8(uint32_t a) {
  if (hackLocation(a)) {
    unsigned id = hackMapID(core->busRead16(core, hackAddress(a & ~1u)));
    return a & 1 ? id >> 8 : id & 255;
  }
  uint32_t at = hackAddress(a);
  if (at >> 24 == 0x40) return at - 0x40000000 < hack.fixedCount ? hack.fixed[at - 0x40000000] : 0;
  if (hackLayout(a)) { unsigned id = hackLayoutID(core->busRead16(core, hackAddress(a & ~1u))); return a & 1 ? id >> 8 : id & 255; }
  if (!at) return 0;
  unsigned b = core->busRead8(core, languageByte(at));
  languageEnded(at, b);
  return b;
}
// Fields can lie apart in the running game. Put a value together from its bytes then.
static bool hackWhole(uint32_t a, uint32_t at, unsigned n) {
  for (unsigned i = 1; i < n; i++) if (hackAddress(a + i) != at + i) return false;
  return true;
}
static unsigned hackRead16(uint32_t a) {
  uint32_t at = hackAddress(a);
  if (hackLayout(a) && !(a & 1)) return hackLayoutID(core->busRead16(core, at));
  if (hackLocation(a) && !(a & 1)) return hackMapID(core->busRead16(core, at));
  if (at >> 24 == 2 || at >> 24 == 3 || at >> 24 >= 8 || !at)
    if (!hackWhole(a, at, 2)) return hackRead8(a) | hackRead8(a + 1) << 8;
  return at ? core->busRead16(core, at) : 0;
}
static unsigned hackRead32(uint32_t a) {
  uint32_t at = hackAddress(a);
  if (at >> 24 == 2 || at >> 24 == 3 || at >> 24 >= 8 || !at)
    if (hackLocation(a) || hackLocation(a + 3) || hackLayout(a) || hackLayout(a + 3) || !hackWhole(a, at, 4))
      return hackRead8(a) | hackRead8(a + 1) << 8 | hackRead8(a + 2) << 16 | hackRead8(a + 3) << 24;
  return at ? hackPointer(languagePointer(core->busRead32(core, at))) : 0;
}
// For a reader that knows the running game itself. See windows/Emerald/include/ExpansionBattle.h.
static unsigned hackRaw8(unsigned a) { return core->busRead8(core, a); }
static unsigned hackRaw16(unsigned a) { return a & 1 ? hackRaw8(a) | hackRaw8(a + 1) << 8 : core->busRead16(core, a); }
static unsigned hackRaw32(unsigned a) { return a & 3 ? hackRaw16(a) | hackRaw16(a + 2) << 16 : core->busRead32(core, a); }
bool gameReadHack(GameReadPort *out) {
  if (!core || !out || !hack.active) return false;
  *out = (GameReadPort){.advanced = core->platform(core) == mPLATFORM_GBA, .frame = core->frameCounter(core), .byte = hackRaw8, .half = hackRaw16, .word = hackRaw32};
  core->checksum(core, &out->crc32, mCHECKSUM_CRC32);
  return true;
}
