#include "GameRead.h"
#include "BattleStage.h"
#ifdef _WIN32
#include "Expansion.h"
#endif

// English Emerald revision 0, the same tables PartySummary.c reads.
enum { speciesInfo = 0x083203cc, xpTable = 0x0831f72c };

bool battleStageMarks(int species, uint32_t personality, uint32_t experience, int level,
                      BattleStageMarks *out) {
    const GameReadPort *c = gameReadFrame();
    if (!out) return false;
    *out = (BattleStageMarks){0};
#ifdef _WIN32
    if (expansionActive()) return expansionMarks(species, personality, experience, level, &out->gender, &out->progress);
#endif
    if (!c || species < 1 || species > 411 || (species > 251 && species < 277) ||
        level < 1 || level > 100) return false;
    unsigned info = speciesInfo + 28*species;
    unsigned ratio = c->byte(info+16), growth = c->byte(info+19);
    if (growth > 5) return false;
    out->gender = ratio == 255 ? 0 : ratio == 254 || (personality & 255) < ratio ? 2 : 1;
    if (level == 100) return true;
    unsigned row = xpTable + 4*(101*growth + level);
    uint32_t first = c->word(row), next = c->word(row+4);
    if (next > first && experience > first)
        out->progress = experience >= next ? 1 : (float)(experience-first)/(float)(next-first);
    return true;
}
