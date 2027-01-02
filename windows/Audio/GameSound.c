// The cartridge core, with other recordings in place of its music and its cries.
//
// The sound engine of the cartridge (m4a) keeps running as before, so fanfares, fades, waits and sound effects keep their timing. A
// breakpoint instruction stands at the function that the engine calls once in every frame, after it read the songs and before it mixes
// the channels. There the host looks at the players, silences the channels of songs that it has a recording of, and notes what the
// engine did: started, stopped, paused, a new volume. Each note carries the place in the stream of sound where it is heard, and the
// audio thread follows the notes at exactly that sample. Recordings play at their own speed while the game is fast-forwarded.
//
// Nothing below ios/ is changed: this file includes the core with a few functions renamed and puts its own in front of them. Without a
// folder of recordings, or with both choices off, no instruction is replaced and every function only passes its call on.
#define gameAudio cartridgeAudio
#define gameClearAudio cartridgeClearAudio
#define gameStep cartridgeStep
#define gameBoot cartridgeBoot
#define gameClose cartridgeClose
#include "../../ios/Console/Core.c"
#undef gameAudio
#undef gameClearAudio
#undef gameStep
#undef gameBoot
#undef gameClose
#include "GameSound.h"
#include <emmintrin.h>
#include <math.h>
#include <mgba/internal/arm/arm.h>
#include <mgba/internal/gba/gba.h>
#include <windows.h>
void gameAudio(float *left, float *right, uint32_t frames);
void gameClearAudio(void);
void gameStep(int buttons);
int gameBoot(const char *rom, const char *save);
void gameClose(void);

// MARK: Recordings

enum { Songs = 1024, Dex = 1024, Taps = 32, Phases = 256, History = 4096, FrameSamples = 14, FrameBytes = 8 };
typedef struct { int16_t coef[16], ps, h1, h2, loopPS, loopH1, loopH2, unused[2]; } Coder;
typedef struct { char magic[4]; uint32_t rate, samples, loop, looped, channels; float gain; uint32_t size; } Head;
enum { Absent, Known, Loading, Ready, Broken };
typedef struct {
  atomic_int state;
  Head head;
  Coder coder[2];
  const uint8_t *data;
  int16_t *pcm;  // cries are decoded beforehand, because they may play backwards
} Recording;
static Recording recordings[Songs + Dex];
static wchar_t folder[1024];
static float kernel[Phases + 1][Taps];

static int decodeFrame(const Coder *c, const uint8_t *p, int16_t *h1, int16_t *h2, int16_t *out, int count) {
  int scale = 1 << (p[0] & 15), pair = p[0] >> 4 & 7, a = c->coef[pair * 2], b = c->coef[pair * 2 + 1];
  for (int i = 0; i < count; i++) {
    int n = p[1 + i / 2] >> (i & 1 ? 0 : 4) & 15;
    if (n > 7) n -= 16;
    int s = (int)(((int64_t)n * scale * 2048 + 1024 + (int64_t)a * *h1 + (int64_t)b * *h2) >> 11);
    s = s > 32767 ? 32767 : s < -32768 ? -32768 : s;
    *h2 = *h1;
    out[i] = *h1 = (int16_t)s;
  }
  return count;
}

static void load(int index) {
  Recording *r = &recordings[index];
  wchar_t path[1100];
  swprintf(path, 1100, L"%ls\\%lc%d.sda", folder, index < Songs ? L'm' : L'c', index % Songs);
  FILE *f = _wfopen(path, L"rb");
  Head h;
  uint8_t *data = NULL;
  int16_t *pcm = NULL;
  bool good = f && fread(&h, sizeof h, 1, f) == 1 && !memcmp(h.magic, "SDA1", 4) && h.rate >= 8000 && h.rate <= 96000 && h.samples >= 32 && h.samples < 1u << 26
    && h.channels >= 1 && h.channels <= 2 && h.size == (h.samples + 13) / 14 * 8 && h.gain >= 0 && h.gain < 16 && h.looped <= 1 && (!h.looped || (h.loop < h.samples && h.loop % 14 == 0))
    && fread(r->coder, sizeof(Coder), h.channels, f) == h.channels;
  good = good && (data = malloc((size_t)h.size * h.channels)) && fread(data, h.size, h.channels, f) == h.channels;
  if (good && index >= Songs && (pcm = malloc((h.samples + 16) * sizeof *pcm))) {
    int16_t h1 = r->coder[0].h1, h2 = r->coder[0].h2;
    for (uint32_t i = 0; i < h.samples; i += 14) decodeFrame(&r->coder[0], data + i / 14 * 8, &h1, &h2, pcm + i, h.samples - i < 14 ? (int)(h.samples - i) : 14);
    free(data);
    data = NULL;
  }
  if (f) fclose(f);
  good = good && (index < Songs || pcm);
  if (good) { r->head = h; r->data = data; r->pcm = pcm; } else free(data);
  atomic_store_explicit(&r->state, good ? Ready : Broken, memory_order_release);
}
static DWORD WINAPI loadSong(void *index) { load((int)(intptr_t)index); return 0; }
static DWORD WINAPI loadCries(void *unused) {
  for (int i = Songs; i < Songs + Dex; i++) if (atomic_load(&recordings[i].state) == Loading) load(i);
  return 0;
}
static void spawn(LPTHREAD_START_ROUTINE work, int index) {
  HANDLE thread = getenv("SD_AUDIO_TEST") ? NULL : CreateThread(NULL, 0, work, (void *)(intptr_t)index, 0, NULL);
  if (thread) CloseHandle(thread); else work((void *)(intptr_t)index);
}
static bool usable(int index) {
  int s = atomic_load_explicit(&recordings[index].state, memory_order_acquire);
  return s != Absent && s != Broken;
}
static void need(int index) {
  int known = Known;
  if (atomic_compare_exchange_strong(&recordings[index].state, &known, Loading)) spawn(loadSong, index);
}

static double bessel(double x) {
  double sum = 1, term = 1;
  for (int k = 1; k < 40; k++) { term *= x / (2 * k) * (x / (2 * k)); sum += term; }
  return sum;
}
bool soundFolder(const char *utf8) {
  if (folder[0] || !MultiByteToWideChar(CP_UTF8, 0, utf8, -1, folder, 1000)) return false;
  wchar_t pattern[1100];
  swprintf(pattern, 1100, L"%ls\\*.sda", folder);
  WIN32_FIND_DATAW found;
  HANDLE list = FindFirstFileW(pattern, &found);
  int count = 0;
  if (list != INVALID_HANDLE_VALUE) {
    do {
      wchar_t kind, rest[8];
      int n;
      if (swscanf(found.cFileName, L"%lc%d.%7ls", &kind, &n, rest) != 3 || wcscmp(rest, L"sda") || n < 0 || n >= Songs || (kind != L'm' && kind != L'c')) continue;
      atomic_store(&recordings[kind == L'm' ? n : Songs + n].state, Known);
      count++;
    } while (FindNextFileW(list, &found));
    FindClose(list);
  }
  for (int p = 0; p <= Phases; p++) {
    double sum = 0;
    for (int t = 0; t < Taps; t++) {
      double x = t - (Taps / 2 - 1) - (double)p / Phases, y = x / (Taps / 2), c = 0.95;
      kernel[p][t] = (float)((fabs(x) < 1e-9 ? c : sin(M_PI * c * x) / (M_PI * x)) * (fabs(y) < 1 ? bessel(8 * sqrt(1 - y * y)) / bessel(8) : 0));
      sum += kernel[p][t];
    }
    for (int t = 0; t < Taps; t++) kernel[p][t] /= (float)sum;
  }
  return count > 0;
}

// MARK: Notes from the emulation thread to the audio thread

enum { Start, Stop, Pause, Resume, Gain, Ended };
typedef struct { uint32_t at; uint8_t kind, key, backwards; int16_t recording; float left, right, speed, offset; } Note;
enum { Notes = 4096, CryKey = 16 };
static Note notes[Notes];
static atomic_uint noted, heard;
static Note fresh[256];
static unsigned freshCount;
static FILE *logFile;
static unsigned tick;

static void note(Note n) {
  if (freshCount < 256) fresh[freshCount++] = n;
}
static void record(const Note *n) {
  static const char *const names[] = {"start", "stop", "pause", "resume", "gain", "ended"};
  fprintf(logFile, "%u %s %d rec=%d l=%.3f r=%.3f speed=%.4f back=%d\n", tick, names[n->kind], n->key, n->recording, n->left, n->right, n->speed, n->backwards);
}
/// What the engine mixed in this frame is heard from the start of the next one.
static void publish(void) {
  unsigned w = atomic_load_explicit(&noted, memory_order_relaxed), at = atomic_load_explicit(&produced, memory_order_relaxed);
  for (unsigned i = 0; i < freshCount && w - atomic_load_explicit(&heard, memory_order_acquire) < Notes; i++) {
    fresh[i].at = at;
    if (logFile) record(&fresh[i]);
    notes[w++ % Notes] = fresh[i];
  }
  freshCount = 0;
  atomic_store_explicit(&noted, w, memory_order_release);
}

// MARK: The audio thread

typedef struct {
  const Recording *from;  // none: free
  int key;                // none: -1, it only fades or rings out
  bool backwards, halted, leaving;
  double at, speed;       // place in the recording, counted on through its loops
  uint64_t known;         // samples decoded so far
  uint32_t next;          // place of the decoder in the file
  int16_t h[2][2];
  bool over;
  float left, right, toLeft, toRight, stepLeft, stepRight, envelope, toEnvelope, stepEnvelope;
  int steps, envelopeSteps;
  float history[2][History];
} Voice;
enum { Voices = 16 };
static Voice voices[Voices];
enum { Smooth = 800, Brief = 384 };

static void glide(Voice *v, float left, float right, int steps) {
  (v->toLeft = left, v->toRight = right, v->steps = steps);
  v->stepLeft = (left - v->left) / steps;
  v->stepRight = (right - v->right) / steps;
}
static void envelope(Voice *v, float to, int steps) { v->toEnvelope = to; v->envelopeSteps = steps; v->stepEnvelope = (to - v->envelope) / steps; }
static void leave(Voice *v, int steps) {
  v->key = -1;
  v->leaving = true;
  if (v->halted || !v->from) v->from = NULL; else envelope(v, 0, steps);
}

static void follow(const Note *n) {
  Voice *v = NULL;
  for (int i = 0; i < Voices; i++) if (voices[i].from && voices[i].key == n->key) v = &voices[i];
  switch (n->kind) {
  case Start: {
    if (v) leave(v, Brief);
    Voice *slot = NULL;
    for (int i = 0; i < Voices && !slot; i++) if (!voices[i].from) slot = &voices[i];
    for (int i = 0; i < Voices && !slot; i++) if (voices[i].key < 0) slot = &voices[i];
    if (!slot) return;
    memset(slot, 0, sizeof *slot);
    slot->from = &recordings[n->recording];
    slot->key = n->key;
    slot->backwards = n->backwards;
    slot->speed = n->speed;
    slot->at = n->offset;
    slot->left = slot->toLeft = n->left;
    slot->right = slot->toRight = n->right;
    slot->envelope = slot->toEnvelope = 1;
    break;
  }
  case Stop: if (v) leave(v, n->offset > 0 ? (int)n->offset : Brief); break;
  case Pause: if (v) envelope(v, 0, Brief); break;
  case Resume: if (v) { v->halted = false; envelope(v, 1, Brief); } break;
  case Gain: if (v) { glide(v, n->left, n->right, Smooth); if (n->speed > 0) v->speed = n->speed; } break;
  // The song came to its end by itself. A recording that is a little longer may finish.
  case Ended: if (v) { if (atomic_load(&v->from->state) == Ready && v->from->head.looped && !v->from->pcm) leave(v, 48000); else v->key = -1; } break;
  }
}

/// Decodes until the history reaches `end`.
static void advance(Voice *v, uint64_t end) {
  const Recording *r = v->from;
  const Head *h = &r->head;
  if (!v->known) {
    // The first samples stand behind half a filter of silence.
    v->known = Taps;
    for (unsigned c = 0; c < h->channels; c++) { v->h[c][0] = r->coder[c].h1; v->h[c][1] = r->coder[c].h2; }
  }
  while (v->known < end) {
    int16_t out[2][FrameSamples] = {{0}};
    int count = FrameSamples;
    if (!v->over) {
      if (h->samples - v->next < FrameSamples) count = (int)(h->samples - v->next);
      for (unsigned c = 0; c < h->channels; c++)
        decodeFrame(&r->coder[c], r->data + (size_t)c * h->size + v->next / FrameSamples * FrameBytes, &v->h[c][0], &v->h[c][1], out[c], count);
      v->next += count;
      if (v->next >= h->samples) {
        if (h->looped) {
          v->next = h->loop;
          for (unsigned c = 0; c < h->channels; c++) { v->h[c][0] = r->coder[c].loopH1; v->h[c][1] = r->coder[c].loopH2; }
        } else v->over = true;
      }
    }
    for (unsigned c = 0; c < 2; c++)
      for (int i = 0; i < count; i++) v->history[c][(v->known + i) % History] = out[c < h->channels ? c : 0][i] / 32768.f;
    v->known += count;
  }
}

static inline float filter(const float *x, const float *a, const float *b, __m128 mix) {
  __m128 sum = _mm_setzero_ps();
  for (int t = 0; t < Taps; t += 4) {
    __m128 k = _mm_loadu_ps(a + t);
    k = _mm_add_ps(k, _mm_mul_ps(mix, _mm_sub_ps(_mm_loadu_ps(b + t), k)));
    sum = _mm_add_ps(sum, _mm_mul_ps(k, _mm_loadu_ps(x + t)));
  }
  sum = _mm_add_ps(sum, _mm_movehl_ps(sum, sum));
  return _mm_cvtss_f32(_mm_add_ss(sum, _mm_shuffle_ps(sum, sum, 1)));
}

static void speak(Voice *v, float *left, float *right, int count) {
  const Recording *r = v->from;
  if (v->halted) return;
  if (atomic_load_explicit(&r->state, memory_order_acquire) != Ready) {
    if (v->leaving) v->from = NULL;
    return;
  }
  const double step = v->speed * r->head.rate / 48000;
  float window[2][Taps];
  for (int i = 0; i < count; i++) {
    int64_t whole = (int64_t)v->at;
    int phase = (int)((v->at - whole) * Phases);
    __m128 mix = _mm_set1_ps((float)((v->at - whole) * Phases - phase));
    float l, x;
    if (r->pcm) {
      for (int t = 0; t < Taps; t++) {
        int64_t s = whole + t - (Taps / 2 - 1);
        if (v->backwards) s = r->head.samples - 1 - s;
        window[0][t] = s >= 0 && s < r->head.samples ? r->pcm[s] / 32768.f : 0;
      }
      l = x = filter(window[0], kernel[phase], kernel[phase + 1], mix);
      if (whole > (int64_t)r->head.samples + Taps) { v->from = NULL; return; }
    } else {
      uint64_t first = (uint64_t)whole + Taps - (Taps / 2 - 1);
      if (v->known < first + Taps) advance(v, first + Taps + 256);
      for (int c = 0; c < 2; c++) {
        unsigned from = first % History;
        if (from + Taps <= History) memcpy(window[c], v->history[c] + from, sizeof window[c]);
        else for (int t = 0; t < Taps; t++) window[c][t] = v->history[c][(from + t) % History];
      }
      l = filter(window[0], kernel[phase], kernel[phase + 1], mix);
      x = filter(window[1], kernel[phase], kernel[phase + 1], mix);
      if (v->over && whole > (int64_t)r->head.samples + Taps) { v->from = NULL; return; }
    }
    if (v->steps) {
      v->left += v->stepLeft; v->right += v->stepRight;
      if (!--v->steps) (v->left = v->toLeft, v->right = v->toRight);
    }
    if (v->envelopeSteps) {
      v->envelope += v->stepEnvelope;
      if (!--v->envelopeSteps) {
        v->envelope = v->toEnvelope;
        if (v->envelope == 0) {
          if (v->leaving) v->from = NULL; else v->halted = true;
          return;
        }
      }
    }
    left[i] += l * v->left * v->envelope * r->head.gain;
    right[i] += x * v->right * v->envelope * r->head.gain;
    v->at += step;
  }
}

static struct { float *samples; size_t count, room; const char *path; } tape;  // SD_AUDIO_RECORD, for tests

void gameAudio(float *left, float *right, uint32_t frames) {
  unsigned from = atomic_load_explicit(&consumed, memory_order_relaxed);
  cartridgeAudio(left, right, frames);
  unsigned reached = atomic_load_explicit(&consumed, memory_order_relaxed) - from, done = 0;
  while (done < frames) {
    unsigned next = frames, n = atomic_load_explicit(&heard, memory_order_relaxed);
    while (n != atomic_load_explicit(&noted, memory_order_acquire)) {
      int at = (int)(notes[n % Notes].at - from);
      if (at > (int)reached || at >= (int)frames) break;
      if (at > (int)done) { next = (unsigned)at; break; }
      follow(&notes[n % Notes]);
      atomic_store_explicit(&heard, ++n, memory_order_release);
    }
    for (int i = 0; i < Voices; i++) if (voices[i].from) speak(&voices[i], left + done, right + done, (int)(next - done));
    done = next;
  }
  if (tape.samples)
    for (uint32_t i = 0; i < frames && tape.count + 2 <= tape.room; i++) { tape.samples[tape.count++] = left[i]; tape.samples[tape.count++] = right[i]; }
}
/// Only while the engine is stopped, like the original. Notes that were not heard yet count at once.
void gameClearAudio(void) {
  for (unsigned n = atomic_load(&heard); n != atomic_load(&noted); n++) notes[n % Notes].at = 0;
  cartridgeClearAudio();
}

// MARK: The sound engine of the cartridge

typedef struct {
  uint32_t crc, sound, tones, mixer, songs, songCount, players, cries, cryCount, cryTracks, dexScreen, dexNumbers, cryNumbers;
  int channels;
  const int16_t (*renumbered)[2];  // from this number on: how much higher the same song is numbered in Emerald
} Map;
static const int16_t inclementSongs[][2] = {{0, -Songs}, {321, 29}, {426, -Songs}, {428, 46}, {438, -Songs}, {506, -63}, {507, -50}, {520, -49}, {523, -Songs}, {Songs, 0}};
static const Map maps[] = {
  // Emerald
  {0x1f1c08fb, 0x03006380, 0x030074f0, 0x082e0ca8, 0x086b49f0, 610, 0x086b49c0, 0x0869dcf4, 388, 0x03007670, 0x0203ab90, 0x0831dc82, 0x0831f61c, 12, NULL},
  // Inclement Emerald 1.13. Its species are in the order of the National Dex. Songs and cries that are its own stay as they are.
  {0x547d9fcc, 0x03005170, 0x03006380, 0x0833e714, 0x087d9ef4, 523, 0x087d9ec4, 0x087ba754, 721, 0x03006500, 0x0203be3c, 0, 0, 15, inclementSongs},
};
static const Map *map;
static struct { bool music, cries; } wanted;
static uint32_t headers[Songs];
static int16_t cryDex[Dex * 2];
static uint16_t original;
static bool installed;
static void (*otherBreakpoints)(struct ARMCore *, int);
enum { Mark = 0x5D, Players = 4, Channels = 15, TrackSize = 0x50, ChannelSize = 0x40 };
typedef struct { uint32_t header, clock; int song, volume; bool running, begun, replaced; } Player;
static Player players[Players];
static struct { bool bound, hidden; uint32_t count, rate; int envelope; float left, right, speed; } bound[Channels];
static int quietFrames;
static const float MusicLevel = 1, CryLevel = 1;

static uint8_t *at(uint32_t a) {
  struct GBA *gba = core->board;
  switch (a >> 24) {
  case 2: return (uint8_t *)gba->memory.wram + (a & 0x3ffff);
  case 3: return (uint8_t *)gba->memory.iwram + (a & 0x7fff);
  case 8: case 9: if ((a & 0x1ffffff) + 64 < gba->memory.romSize) return (uint8_t *)gba->memory.rom + (a & 0x1ffffff);
  }
  static uint8_t nothing[64];
  return memset(nothing, 0, sizeof nothing);
}
static uint32_t word(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static uint32_t half(const uint8_t *p) { return p[0] | p[1] << 8; }

static int songOf(uint32_t header) {
  for (uint32_t i = 0; i < map->songCount; i++) {
    if (headers[i] != header) continue;
    int shift = 0;
    for (const int16_t (*r)[2] = map->renumbered; r && (*r)[0] <= (int)i; r++) shift = (*r)[1];
    return (int)i + shift;
  }
  return -1;
}
static void silence(uint8_t *channel, bool tone) {
  if (tone && (channel[2] | channel[3])) channel[0x1d] |= 1;
  // The hardware raises the volume of a note with a slow attack by itself, also from zero.
  if (tone) channel[4] = 0;
  channel[2] = channel[3] = 0;
}

static void watchPlayer(int i) {
  Player *p = &players[i];
  const uint8_t *info = at(word(at(map->players + 12 * i)));
  uint32_t header = word(info), status = word(info + 4), clock = word(info + 12);
  const uint8_t *tracks = at(word(info + 0x2c));
  int count = info[8] > 16 ? 16 : info[8], volume = -1;
  bool running = (status & 0xffff) && !(status >> 31), changed = header != p->header || clock < p->clock;
  for (int t = 0; t < count; t++) if (tracks[t * TrackSize] & 0x80 && tracks[t * TrackSize + 0x13] > volume) volume = tracks[t * TrackSize + 0x13];
  if (volume < 0) volume = changed ? 64 : p->volume;  // its last notes
  if (changed) {
    int song = songOf(header);
    // An effect of the same player does not cut the rest of a fanfare that had its time.
    bool fanfare = i && !(song >= 0 && wanted.music && usable(song));
    if (p->begun) note((Note){.kind = fanfare ? Ended : Stop, .key = i});
    p->begun = p->running = false;
    p->song = song;
  }
  p->header = header;
  p->clock = clock;
  p->replaced = wanted.music && p->song >= 0 && usable(p->song);
  if (!p->replaced && p->begun) { note((Note){.kind = Stop, .key = i}); p->begun = false; }
  float gain = MusicLevel * volume / 64;
  if (running && p->replaced) {
    if (!p->begun) {
      need(p->song);
      note((Note){.kind = Start, .key = i, .recording = p->song, .left = gain, .right = gain, .speed = 1});
      p->begun = true;
    } else {
      if (!p->running) note((Note){.kind = Resume, .key = i});
      if (volume != p->volume) note((Note){.kind = Gain, .key = i, .left = gain, .right = gain});
    }
    p->volume = volume;
  } else if (p->begun && p->running && !running) {
    // Stopped songs keep their tracks and can go on later. After a fade there is nothing left to hear.
    bool rest = (status & 0xffff) != 0;
    note((Note){.kind = rest ? Pause : p->volume > 4 ? Ended : Stop, .key = i});
    p->begun = rest;
  }
  p->running = running;
  if (!p->replaced) return;
  uint32_t from = word(info + 0x2c), size = count * TrackSize;
  uint8_t *pcm = at(map->sound) + 0x50, *tone = at(map->tones);
  for (int c = 0; c < map->channels; c++) if (word(pcm + c * ChannelSize + 0x2c) - from < size) silence(pcm + c * ChannelSize, false);
  for (int c = 0; c < 4; c++) if (word(tone + c * ChannelSize + 0x2c) - from < size) silence(tone + c * ChannelSize, true);
}

static void watchCries(void) {
  uint8_t *pcm = at(map->sound) + 0x50;
  bool mono = (at(map->sound)[9] & 1) != 0, hidden = false;
  for (int c = 0; c < map->channels; c++) {
    uint8_t *p = pcm + c * ChannelSize;
    uint32_t status = p[0], track = word(p + 0x2c), count = word(p + 0x18), wave = word(p + 0x24);
    bool cry = track - map->cryTracks < 4 * TrackSize, starts = status & 0x80 && !(status & 0x40);
    if (bound[c].bound && (!(status & 0xc7) || status & 0x80 || (!wanted.cries))) {
      // The engine ran out of samples, or it was told to stop.
      bool whole = bound[c].count <= bound[c].rate / 20 && bound[c].envelope > 200;
      note((Note){.kind = whole ? Ended : Stop, .key = CryKey + c, .offset = 720});
      bound[c].bound = false;
    }
    if (cry && starts && wanted.cries) {
      int dex = 0;
      for (uint32_t i = 0; i < map->cryCount && !dex; i++) if (word(at(map->cries + 12 * i + 4)) == wave) dex = cryDex[i];
      if (dex && atomic_load_explicit(&recordings[Songs + dex].state, memory_order_acquire) == Ready) {
        uint32_t size = word(at(wave) + 12);
        bound[c].bound = true;
        bound[c].rate = word(at(wave) + 4) >> 10;
        bound[c].left = bound[c].right = bound[c].speed = -1;
        note((Note){.kind = Start, .key = CryKey + c, .recording = Songs + dex, .backwards = (p[1] & 0x10) != 0, .speed = 1,
          .offset = size ? (float)count / size * recordings[Songs + dex].head.samples : 0});
      }
    }
    if (!bound[c].bound) continue;
    float left = bound[c].left, right = bound[c].right, speed = bound[c].rate ? (float)word(p + 0x20) / bound[c].rate : 1;
    int level = starts ? 255 : p[9];
    if (cry) {
      const uint8_t *t = at(track);
      (left = t[0x11] * p[0x12] * CryLevel / 16384, right = t[0x10] * p[0x12] * CryLevel / 16384);
      if (mono) left = right = (left + right) / 2;
    }
    if (left != bound[c].left || right != bound[c].right || speed != bound[c].speed || level != bound[c].envelope || starts) {
      Note n = {.kind = Gain, .key = CryKey + c, .left = left * level / 255, .right = right * level / 255, .speed = speed};
      // The first values belong to the start itself.
      if (starts && freshCount && fresh[freshCount - 1].kind == Start) (fresh[freshCount - 1].left = n.left, fresh[freshCount - 1].right = n.right, fresh[freshCount - 1].speed = speed);
      else note(n);
    }
    (bound[c].left = left, bound[c].right = right, bound[c].speed = speed, bound[c].envelope = level, bound[c].count = starts ? ~0u : count);
    // The Pokédex draws the sound of a cry from the mixed buffer, where it has to stay. Nothing else plays there then.
    if (map->dexScreen && word(at(map->dexScreen))) hidden = true; else silence(p, false);
  }
  if (hidden) quietFrames = 16;  // its echo stays in the buffer for a while
}

static void watch(struct ARMCore *cpu, int immediate) {
  if (immediate != Mark || !installed) { otherBreakpoints(cpu, immediate); return; }
  for (int i = 0; i < Players; i++) watchPlayer(i);
  watchCries();
  ARMRunFake(cpu, original);
}

static void install(bool on) {
  if (on == installed || !map) return;
  struct GBA *gba = core->board;
  struct ARMCore *cpu = core->cpu;
  if (on) {
    original = (uint16_t)half(at(map->mixer));
    // Every version starts the function by saving registers.
    if (original >> 9 != 0x5a) { map = NULL; return; }
    otherBreakpoints = cpu->irqh.bkpt16;
    cpu->irqh.bkpt16 = watch;
    core->rawWrite16(core, map->mixer, -1, 0xbe00 | Mark);
  } else {
    core->rawWrite16(core, map->mixer, -1, original);
    cpu->irqh.bkpt16 = otherBreakpoints;
    gba->audio.forceDisableChA = gba->audio.forceDisableChB = false;
    for (int i = 0; i < CryKey + Channels; i++) note((Note){.kind = Stop, .key = i});
    publish();
    memset(players, 0, sizeof players);
    memset(bound, 0, sizeof bound);
  }
  installed = on;
}

void soundReplace(bool music, bool cries) {
  wanted.music = music;
  wanted.cries = cries;
  if (!folder[0]) wanted.music = wanted.cries = false;
  if (!wanted.cries) return;
  bool any = false;
  for (int i = Songs; i < Songs + Dex; i++) {
    int known = Known;
    any |= atomic_compare_exchange_strong(&recordings[i].state, &known, Loading);
  }
  if (any) spawn(loadCries, 0);
}

static void survey(void) {
  map = NULL;
  installed = false;
  memset(players, 0, sizeof players);
  memset(bound, 0, sizeof bound);
  memset(voices, 0, sizeof voices);
  freshCount = tick = 0;
  heard = noted = 0;
  quietFrames = 0;
  uint32_t crc = 0;
  if (!core || core->platform(core) != mPLATFORM_GBA) return;
  // The language layer may have changed texts, so the checksum of the file counts.
  crc = ((struct GBA *)core->board)->romCrc32;
  for (size_t i = 0; i < sizeof maps / sizeof *maps; i++) if (maps[i].crc == crc) map = &maps[i];
  if (!map) return;
  for (uint32_t i = 0; i < map->songCount; i++) headers[i] = word(at(map->songs + 8 * i));
  memset(cryDex, 0, sizeof cryDex);
  for (uint32_t i = 0; !map->dexNumbers && i < map->cryCount; i++) cryDex[i] = (int16_t)(i + 1);
  for (int s = map->dexNumbers ? 411 : 0; s; s--) {
    uint32_t cry = s < 252 ? s - 1 : s < 277 ? 200 : half(at(map->cryNumbers + 2 * (s - 277)));
    if (cry < map->cryCount && (s < 252 || s > 276)) cryDex[cry] = (int16_t)half(at(map->dexNumbers + 2 * (s - 1)));
  }
  const char *path = getenv("SD_AUDIO_LOG");
  if (path && !logFile) logFile = fopen(path, "w");
}

// MARK: The core's functions

int gameBoot(const char *rom, const char *save) {
  int size = cartridgeBoot(rom, save);
  survey();
  tape.path = getenv("SD_AUDIO_RECORD");
  if (tape.path && !tape.samples) tape.samples = malloc((tape.room = 48000 * 2 * 1200) * sizeof(float));
  return size;
}
void gameClose(void) {
  installed = false;
  map = NULL;
  cartridgeClose();
  if (logFile) fflush(logFile);
  if (!tape.samples || !tape.count) return;
  FILE *f = fopen(tape.path, "wb");
  uint32_t bytes = (uint32_t)(tape.count * 4), h[11] = {0x46464952, bytes + 36, 0x45564157, 0x20746d66, 16, 3 | 2 << 16, 48000, 48000 * 8, 8 | 32 << 16, 0x61746164, bytes};
  if (f) { fwrite(h, 4, 11, f); fwrite(tape.samples, 4, tape.count, f); fclose(f); }
  tape.count = 0;
}
void gameStep(int buttons) {
  if (map) install(wanted.music || wanted.cries);
  tick++;
  if (installed) {
    struct GBA *gba = core->board;
    gba->audio.forceDisableChA = gba->audio.forceDisableChB = quietFrames > 0;
    if (quietFrames) quietFrames--;
  }
  cartridgeStep(buttons);
  if (freshCount) publish();
  // A test without a sound device listens by itself, one frame at a time.
  static bool self, asked;
  if (!asked) { asked = true; self = getenv("SD_AUDIO_TEST") != NULL; }
  if (self) {
    static double due;
    float left[1024], right[1024];
    due += 48000 / gameRate();
    gameAudio(left, right, (uint32_t)due);
    due -= (uint32_t)due;
  }
}
