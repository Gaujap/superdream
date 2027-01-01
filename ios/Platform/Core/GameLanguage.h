// A text layer in another language, laid over the cartridge in memory after it was identified. The file of the game, its
// checksum and all addresses of code and data stay as they are, so saves and the 3D graphics work with both.
// windows/language/french.py writes the layer and describes its format. SD_LANGUAGE names the file.
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint32_t from, to, length; } TextMove;
static struct {
  TextMove *moves;  // texts that readers know by address, in order of from
  uint32_t count, low, high, base;
  uint8_t *english;
  size_t size;
  TextMove reading;  // the text that is being read byte by byte
  uint32_t next;
  uint32_t endAt, endTo;  // the end mark that was read last, for a reader that looks at every byte twice
  bool twice;
  bool active;
} language;

static void languageClose(void) {
  free(language.moves);
  free(language.english);
  memset(&language, 0, sizeof language);
}

static uint32_t languageWord(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

static bool languageApply(struct mCore *core) {
  languageClose();
  const char *path = getenv("SD_LANGUAGE");
  uint32_t crc = 0;
  if (!path || !*path || core->platform(core) != mPLATFORM_GBA) return false;
  core->checksum(core, &crc, mCHECKSUM_CRC32);
  FILE *f = fopen(path, "rb");
  if (!f) return false;
  fseek(f, 0, SEEK_END);
  long length = ftell(f);
  fseek(f, 0, SEEK_SET);
  uint8_t *data = length >= 36 && length < (16 << 20) ? malloc((size_t)length) : NULL;
  bool good = data && fread(data, 1, (size_t)length, f) == (size_t)length && (!memcmp(data, "SDLANG2", 8) ? crc == 0x1f1c08fb : !memcmp(data, "SDLANG3", 8) && languageWord(data + 8) == crc);
  fclose(f);
  const uint8_t *p = data + 28, *end = data + length;
  // Check every range before the first write. The second format is for a changed game, see windows/language/hack.py.
  const uint32_t limit = crc == 0x1f1c08fb ? 0x1000000 : 0x2000000;
  uint32_t writes = good ? languageWord(p) : 0;
  p += 4;
  const uint8_t *first = p;
  for (uint32_t i = 0; good && i < writes; i++) {
    good = end - p >= 8;
    if (!good) break;
    uint32_t at = languageWord(p), n = languageWord(p + 4);
    p += 8;
    good = n <= (size_t)(end - p) && at < limit && n <= limit - at;
    p += good ? n : 0;
  }
  uint32_t moves = good && end - p >= 8 ? languageWord(p) : 0;
  good = good && end - p >= 8 && (size_t)(end - p - 8) == (size_t)moves * 12;
  size_t size = 0;
  const uint8_t *rom = good ? core->getMemoryBlock(core, 8, &size) : NULL;
  good = good && rom && size >= limit;
  if (good) good = (language.english = malloc(size)) != NULL && (language.moves = malloc(moves * sizeof(TextMove) + 1)) != NULL;
  if (good) {
    memcpy(language.english, rom, size);
    language.size = size;
    language.base = languageWord(p + 4);
    p += 8;
    for (uint32_t i = 0; i < moves; i++, p += 12) language.moves[i] = (TextMove){languageWord(p), languageWord(p + 4), languageWord(p + 8)};
    language.count = moves;
    if (moves) { language.low = language.moves[0].from; language.high = language.moves[moves - 1].from + language.moves[moves - 1].length; }
    for (p = first; writes--;) {
      uint32_t at = languageWord(p), n = languageWord(p + 4);
      p += 8;
      for (; n--; at++, p++) if (rom[at] != *p) { core->rawWrite8(core, 0x08000000 + at, -1, *p); rom = core->getMemoryBlock(core, 8, &size); }
    }
    language.active = true;
  } else languageClose();
  free(data);
  return good;
}

// Readers of the 3D interface know some texts by their English address. A longer text was moved: follow it while it is read from
// its first byte on. Another text may begin inside of the longer one's range, which the order of the reads tells apart.
static uint32_t languageByte(uint32_t a) {
  if (!language.count || a < language.low || a >= language.high) return a;
  TextMove *r = &language.reading;
  if (language.endAt && a == language.endAt) return language.endTo;
  language.endAt = 0;
  if (r->length && a > r->from && a == language.next - 1) { language.twice = true; return r->to + (a - r->from); }  // the same byte again
  if (r->length && a == language.next && a - r->from < r->length) { language.next++; return r->to + (a - r->from); }
  uint32_t lo = 0, hi = language.count;
  while (lo < hi) { uint32_t m = (lo + hi) / 2; if (language.moves[m].from < a) lo = m + 1; else hi = m; }
  if (lo < language.count && language.moves[lo].from == a) { *r = language.moves[lo]; language.next = a + 1; language.twice = false; return r->to; }
  if (r->length && a > r->from && a < language.next) return r->to + (a - r->from);
  return a;
}
// Some readers take the first two bytes of a text at once.
static bool languageStarts(uint32_t a) {
  if (!language.count || a < language.low || a >= language.high) return false;
  uint32_t lo = 0, hi = language.count;
  while (lo < hi) { uint32_t m = (lo + hi) / 2; if (language.moves[m].from < a) lo = m + 1; else hi = m; }
  return lo < language.count && language.moves[lo].from == a;
}
// Only an end mark of the text itself counts. Readers compare it with a copy in memory, whose end they see first.
static void languageEnded(uint32_t a, unsigned value) {
  TextMove *r = &language.reading;
  if (value != 0xff || a < language.low || a >= language.high || !r->length) return;
  // The next text may begin at this very address, so only such a reader gets the mark a second time.
  if (language.twice && a > r->from && a - r->from < r->length) { language.endAt = a; language.endTo = r->to + (a - r->from); }
  r->length = 0;
}

// The other way for pointers that the game holds.
static uint32_t languagePointer(uint32_t v) {
  if (!language.count || v < language.base || v >= 0x09000000) return v;
  for (uint32_t i = 0; i < language.count; i++)
    if (v - language.moves[i].to < language.moves[i].length) return language.moves[i].from + (v - language.moves[i].to);
  return v;
}

bool gameLanguageActive(void) { return language.active; }
unsigned gameTextLimit(uint32_t a, unsigned english) { return language.active && a >> 24 >= 8 && english < 512 ? 512 : english; }
uint32_t gameTextSource(uint32_t v) { return languagePointer(v); }
uint32_t gameReadEnglishByte(uint32_t a) { return language.english && a - 0x08000000 < language.size ? language.english[a - 0x08000000] : 0xff; }
uint32_t gameReadFrenchByte(uint32_t a) { return core && a - 0x08000000 < 0x2000000 ? core->busRead8(core, a) : 0xff; }
