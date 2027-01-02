// Runs the cartridge without a picture and calls its own sound functions, to measure what comes out.
//   play ROM SAVE SCRIPT    with SD_AUDIO_TEST=1, SD_AUDIO=folder, SD_AUDIO_RECORD=out.wav, SD_AUDIO_LOG=log.txt
// A line of the script: FRAME call ADDRESS a b c | FRAME keys N | FRAME music 0|1 | FRAME cries 0|1 | FRAME skip (stop the device as a
// pause does) | FRAME save | FRAME load | FRAME turbo N |
// FRAME poke ADDRESS VALUE | FRAME mixed | FRAME end. The functions are called from MAIN, which a frame calls once.
#include "../GameSound.c"
#include <mgba/internal/arm/isa-inlines.h>

static uint32_t hook, returns, call[4];
static uint16_t first;
static bool waiting, inside;
static void (*others)(struct ARMCore *, int);
/// SD_TRACE=frame prints the channels for a few frames from there.
static void trace(void) {
  static int from = -1;
  if (from < 0) from = getenv("SD_TRACE") ? atoi(getenv("SD_TRACE")) : 0;
  if (!from || (int)tick < from || (int)tick > from + 8) return;
  for (int c = 0; c < 16; c++) {
    const uint8_t *p = c < 12 ? at(map->sound) + 0x50 + c * 64 : at(map->tones) + (c - 12) * 64;
    if (p[0]) printf("%u %s%d st=%02x type=%02x vol=%d,%d env=%d goal=%d key=%d track=%08x wav=%08x mod=%d\n", tick, c < 12 ? "pcm" : "cgb", c % 12, p[0], p[1], p[2], p[3], p[9], p[10], p[0x11], word(p + 0x2c), word(p + 0x24), p[0x1d]);
  }
  for (int i = 0; i < 4; i++) { const uint8_t *q = at(word(at(map->players + 12 * i))); printf("  player %d song %d status %08x\n", i, songOf(word(q)), word(q + 4)); }
}
static void probe(struct ARMCore *cpu, int n) {
  if (n != 0x5E) { watch(cpu, n); trace(); return; }
  if (waiting) {
    waiting = false; inside = true;
    returns = cpu->gprs[14];
    for (int i = 0; i < 3; i++) cpu->gprs[i] = call[i + 1];
    cpu->gprs[14] = hook | 1;
    cpu->gprs[15] = call[0];
    ThumbWritePC(cpu);
    return;
  }
  if (inside) { inside = false; cpu->gprs[14] = returns; }
  ARMRunFake(cpu, first);
}

int main(int argc, char **argv) {
  hook = strtoul(getenv("MAIN") ? getenv("MAIN") : "0x080a2de8", 0, 0);
  const char *dir = getenv("SD_AUDIO");
  if (dir) printf("folder %d\n", soundFolder(dir));
  int size = gameBoot(argv[1], argv[2]);
  if (!size) return 1;
  gameSetClock(true, 1700000000000);  // the same run every time
  first = (uint16_t)half(at(hook));
  core->rawWrite16(core, hook, -1, 0xbe5e);
  FILE *f = fopen(argv[3], "r");
  char line[256], op[16];
  int frame = 0, keys = 0, turbo = 1;
  bool music = false, cries = false;
  void *state = malloc(size);
  otherBreakpoints = ((struct ARMCore *)core->cpu)->irqh.bkpt16;
  double worst = 0, spent = 0;
  uint64_t seen = 14695981039346656037u;
  LARGE_INTEGER rate, t0, t1;
  QueryPerformanceFrequency(&rate);
  while (fgets(line, sizeof line, f)) {
    unsigned when, a[4] = {0};
    if (sscanf(line, "%u %15s %i %i %i %i", &when, op, (int *)a, (int *)a + 1, (int *)a + 2, (int *)a + 3) < 2) continue;
    for (; frame < (int)when; frame++) {
      // Fast forward runs several frames while the device plays one.
      static int run;
      if (turbo > 1 && ++run % turbo) {
        if (map) install(wanted.music || wanted.cries);
        ((struct ARMCore *)core->cpu)->irqh.bkpt16 = probe;
        tick++; cartridgeStep(keys); if (freshCount) publish();
        continue;
      }
      if (map) install(wanted.music || wanted.cries);
      ((struct ARMCore *)core->cpu)->irqh.bkpt16 = probe;
      QueryPerformanceCounter(&t0);
      gameStep(keys);
      QueryPerformanceCounter(&t1);
      double ms = (t1.QuadPart - t0.QuadPart) * 1000. / rate.QuadPart;
      if (ms > worst) worst = ms;
      spent += ms;
      for (int i = 0; i < 240 * 160; i++) seen = (seen ^ gameVideo()[i]) * 1099511628211u;
    }
    if (!strcmp(op, "call")) { memcpy(call, a, sizeof call); waiting = true; }
    else if (!strcmp(op, "keys")) keys = a[0];
    else if (!strcmp(op, "poke")) memcpy(at(a[0]), &a[1], 4);
    else if (!strcmp(op, "mixed")) {
      int most = 0;  // the largest sample in the engine's own buffer
      for (int i = 0; i < 1584 * 2; i++) { int v = abs((int8_t)at(map->sound)[0x350 + i]); if (v > most) most = v; }
      printf("frame %d: mixed %d\n", frame, most);
    }
    else if (!strcmp(op, "turbo")) turbo = a[0];
    else if (!strcmp(op, "music")) soundReplace(music = a[0], cries);
    else if (!strcmp(op, "cries")) soundReplace(music, cries = a[0]);
    else if (!strcmp(op, "skip")) gameClearAudio();
    else if (!strcmp(op, "save")) gameSave(state);
    else if (!strcmp(op, "load")) printf("load %d\n", gameRestore(state, size));
  }
  printf("frames %d, step %.3f ms, longest %.2f ms, pictures %016llx\n", frame, spent / frame, worst, (unsigned long long)seen);
  gameClose();
  return 0;
}
