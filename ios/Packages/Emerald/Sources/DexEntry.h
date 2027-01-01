#pragma once
#include "Opening.h"

typedef struct {
    char label[12];
    int value;
} DexEntryStat;

// Display thread, English Emerald. The registration record includes the
// cartridge's numbering, measurements, held keys, fade and returning sprite.
typedef struct {
    OpeningState registration;
    char text[256], heading[48], suffix[24], ht[16], wt[16], pounds[8];
    char primary[12], secondary[12];
    uint32_t frame, personality, trainerID;
    int level, hp;
    DexEntryStat health, attack, defense, specialAttack, specialDefense, speed;
    uint8_t footprint[32];
    bool leaving;
} DexEntryState;

bool dexEntryRead(DexEntryState *out);
bool dexEntryVisible(void);
