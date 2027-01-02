// What the 3D battles may ask about a game built from pokeemerald-expansion. See ExpansionBattle.h.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "Game.h"
#include "PairedBattle.h"
#include "Evolution.h"

// Species that Emerald does not have keep their own number above this one.
enum { ExpansionOwn = 30000 };

bool expansionGame(void);    // such a game runs
bool expansionActive(void);  // and its battles are shown in 3D
void expansionEnable(bool on);
int expansionSpecies(int id);  // the number in the running game
bool expansionMoveInfo(int id, BattleMove *out);
bool expansionPaired(PairedBattleFrame *out);
bool expansionCombatant(int side, Combatant *out);
bool expansionMarks(int species, uint32_t personality, uint32_t experience, int level, int *gender, float *progress);
// The name of the running move, when its scene is borrowed or its own.
bool expansionMoveName(int scene, char *out, int capacity);
bool expansionMega(void);         // the player has asked for a mega evolution
int expansionPacket(int battler); // number of the line that is held on the screen
bool expansionEvolution(EvolutionState *out);
void expansionModel(int species, bool has);  // a number of the running game that has a body of its own
// 64 x 64 numbers of colours, and 16 colours of 15 bits. Colour 0 is clear.
bool expansionPicture(int species, bool back, bool shiny, uint8_t *pixels, uint16_t *colors);
