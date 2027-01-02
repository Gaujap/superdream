#pragma once
// Windows bridging header for Emerald: includes Game.h plus CartridgeText.h (whose
// emeraldMenuText is plain C, while its Objective-C NSString wrappers are provided in
// windows/Emerald/Windows.swift).
#include "Game.h"
#include "CartridgeText.h"
#include "Expansion.h"
#include "../../Audio/GameSound.h"
