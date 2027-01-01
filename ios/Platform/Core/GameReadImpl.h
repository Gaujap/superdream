// Internal to the driver and the host-only replay harness.
// Both provide a single emulation-thread-owned mCore named core.
#pragma once
#include "GameRead.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include "GameLanguage.h"
#include "GameHack.h"

static unsigned read8(unsigned a){
    if(hack.active)return hackRead8(a);
    unsigned b=core->busRead8(core,languageByte(a));
    languageEnded(a,b);
    return b;
}
static unsigned read16(unsigned a){
    if(!hack.active&&languageStarts(a)){unsigned b=read8(a);return b|read8(a+1)<<8;}
    return hack.active?hackRead16(a):core->busRead16(core,a);
}
static unsigned read32(unsigned a){return hack.active?hackRead32(a):languagePointer(core->busRead32(core,a));}
static bool getRegister(const char *name,void *out){
    return core->readRegister && core->readRegister(core,name,out);
}

bool gameReadPort(GameReadPort *out) {
    if(!core || !out)return false;
    *out=(GameReadPort){.advanced=core->platform(core)==mPLATFORM_GBA,
      .frame=core->frameCounter(core),.byte=read8,.half=read16,.word=read32,.reg=getRegister};
    core->checksum(core,&out->crc32,mCHECKSUM_CRC32);
    if(hack.active)out->crc32=0x1f1c08fb; // the readers see the original
    return true;
}

const GameReadPort *gameReadFrame(void) {
    static GameReadPort view;
    return gameReadPort(&view) ? &view : NULL;
}

static const void *readArea(GameReadArea area, size_t *size) {
    *size = 0;
    if (!core || core->platform(core) != mPLATFORM_GBA) return NULL;
    // GBA block IDs are the high byte of their bus addresses. The save
    // mirror (0x0f) is the complete allocation, unlike the banked window.
    static const unsigned ids[] = {
        [GameWorkRAM] = 2, [GamePalette] = 5, [GameVRAM] = 6, [GameOAM] = 7, [GameSaveData] = 15
    };
    if ((unsigned)area >= sizeof(ids) / sizeof(ids[0])) return NULL;
    return core->getMemoryBlock(core, ids[area], size);
}

size_t gameReadSize(GameReadArea area) {
    size_t size;
    return readArea(area, &size) ? size : 0;
}

bool gameReadCopy(GameReadArea area, size_t offset, void *out, size_t size) {
    size_t capacity;
    const uint8_t *src = readArea(area, &capacity);
    if (!src || !out || offset > capacity || size > capacity - offset) return false;
    memcpy(out, src + offset, size);
    return true;
}

uint16_t gameReadRawHalf(uint32_t address) {
    if (!core || core->platform(core) != mPLATFORM_GBA) return 0;
    return core->rawRead16(core, address, -1);
}

// One immutable copy per session on demand, shared by all outstanding reads.
// The driver owns the first reference. No worker observes the live core.
struct GameROMImage {
    atomic_uint references;
    size_t size;
    uint8_t bytes[];
};
static GameROMImage *sessionImage;
const GameROMImage *gameROMImageAcquire(void) {
    if (!core || core->platform(core) != mPLATFORM_GBA) return NULL;
    if (!sessionImage) {
        size_t size = 0;
        const void *bytes = core->getMemoryBlock(core, 8, &size);
        if (!bytes || !size || size > SIZE_MAX - sizeof(GameROMImage)) return NULL;
        sessionImage = malloc(sizeof(GameROMImage) + size);
        if (!sessionImage) return NULL;
        atomic_init(&sessionImage->references, 1);
        sessionImage->size = size;
        memcpy(sessionImage->bytes, bytes, size);
    }
    atomic_fetch_add_explicit(&sessionImage->references, 1, memory_order_relaxed);
    return sessionImage;
}
bool gameROMImageCurrent(const GameROMImage *image) { return image && image == sessionImage; }
uint8_t gameROMImageByte(const GameROMImage *image, size_t offset) {
    if (hack.active && offset < 0x1000000) { uint32_t at = hackAddress(0x08000000 + (uint32_t)offset); if (!at) return 0; offset = at - 0x08000000; }
    return image && offset < image->size ? image->bytes[offset] : 0;
}
void gameROMImageRelease(const GameROMImage *image) {
    GameROMImage *owned = (GameROMImage *)image;
    if (owned && atomic_fetch_sub_explicit(&owned->references, 1, memory_order_acq_rel) == 1)
        free(owned);
}
static inline void releaseImage(void) {
    gameROMImageRelease(sessionImage);
    sessionImage = NULL;
}

void gameSetClock(bool fixed, int64_t milliseconds) {
    if (!core) return;
    core->rtc.value = fixed ? milliseconds : 0;
    core->rtc.override = fixed ? RTC_FIXED : RTC_NO_OVERRIDE;
}
