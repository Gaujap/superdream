// Other recordings in place of the cartridge's own music and cries. See GameSound.c.
#pragma once
#include <stdbool.h>

/// The folder that windows/audio.py made. Looks at the names only. Returns whether it holds anything.
bool soundFolder(const char *utf8);
/// What to replace from now on. Call it between two frames.
void soundReplace(bool music, bool cries);
