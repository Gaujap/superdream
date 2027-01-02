#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Borrowed for the current frame on the display thread. Never retain across
// a cartridge close. No writes, controller, ROM pointer or execution controls.
typedef struct {
    bool advanced;
    uint32_t frame, crc32;
    unsigned (*byte)(unsigned);
    unsigned (*half)(unsigned);
    unsigned (*word)(unsigned);
    bool (*reg)(const char *,void *);
} GameReadPort;
bool gameReadPort(GameReadPort *out);
// The changed game that runs, at its own addresses and with its own checksum. False for Emerald. See GameHack.h.
bool gameReadHack(GameReadPort *out);

// A borrowed view for immediate reads. Acquire again after stepping or restoring.
const GameReadPort *gameReadFrame(void);

// A text layer in another language. See GameLanguage.h.
bool gameLanguageActive(void);
/// The readers bound a text by its English length. Another language may need more room, up to its end mark.
unsigned gameTextLimit(uint32_t address, unsigned english);
/// The English address of a text that was moved because it is longer.
uint32_t gameTextSource(uint32_t pointer);
uint32_t gameReadEnglishByte(uint32_t address);
uint32_t gameReadFrenchByte(uint32_t address);

// Read-only GBA observations. Copying never exposes a pointer into emulated RAM.
// The save area always starts at byte zero, even if bank 1 is selected.
typedef enum { GameWorkRAM, GamePalette, GameVRAM, GameOAM, GameSaveData } GameReadArea;
size_t gameReadSize(GameReadArea area);
bool gameReadCopy(GameReadArea area, size_t offset, void *out, size_t size);
// The stored value, including write-only video registers.
uint16_t gameReadRawHalf(uint32_t address);

// Acquire and check identity on the emulation thread. Byte reads and release
// may run on a worker, including after the cartridge has closed.
typedef struct GameROMImage GameROMImage;
const GameROMImage *gameROMImageAcquire(void);
bool gameROMImageCurrent(const GameROMImage *image);
uint8_t gameROMImageByte(const GameROMImage *image, size_t offset);
void gameROMImageRelease(const GameROMImage *image);
