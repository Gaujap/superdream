// Made by windows/language/expansion.py from the public sources of the game. Addresses and numbers only.
#pragma once
#include <stdint.h>
enum { x_crc = 0x547d9fccu };
enum {
  x_gBattleTypeFlags = 0x02024e48u,
  x_gBattleTerrain = 0x02024e4cu,
  x_gBattleControllerExecFlags = 0x02024ec4u,
  x_gBattlersCount = 0x02024ec8u,
  x_gBattlerPartyIndexes = 0x02024ecau,
  x_gBattlerPositions = 0x02024ed2u,
  x_gBattleMons = 0x02024ee0u,
  x_gBattlerSpriteIds = 0x02025060u,
  x_gCurrentMove = 0x02025066u,
  x_gChosenMove = 0x02025068u,
  x_gBattleMoveDamage = 0x0202506cu,
  x_gLastUsedItem = 0x02025084u,
  x_gBattlerAttacker = 0x02025088u,
  x_gBattlerTarget = 0x02025089u,
  x_gAbsentBattlerFlags = 0x0202508du,
  x_gBattlescriptCurrInstr = 0x02025090u,
  x_gChosenActionByBattler = 0x02025094u,
  x_gChosenMoveByBattler = 0x020250eeu,
  x_gMoveResultFlags = 0x020250f6u,
  x_gHitMarker = 0x020250f8u,
  x_gSideStatuses = 0x02025104u,
  x_gStatuses3 = 0x0202513cu,
  x_gPauseCounterBattle = 0x020251fcu,
  x_gBattleCommunication = 0x02025202u,
  x_gBattleOutcome = 0x0202520au,
  x_gBattleWeather = 0x020252bcu,
  x_gBattleScripting = 0x02025354u,
  x_gBattleStruct = 0x0202538cu,
  x_gBattleResources = 0x02025398u,
  x_gActionSelectionCursor = 0x0202539cu,
  x_gMoveSelectionCursor = 0x020253a0u,
  x_gBattleSpritesDataPtr = 0x020253c0u,
  x_gMoveToLearn = 0x020253d2u,
  x_gPlayerPartyCount = 0x02025411u,
  x_gPlayerParty = 0x02025414u,
  x_gEnemyParty = 0x0202566cu,
  x_gTrainerBattleOpponent_A = 0x02039ad2u,
  x_gTrainerBattleOpponent_B = 0x02039ad4u,
  x_gPartnerTrainerId = 0x02039ad6u,
  x_gMain = 0x03002c00u,
  x_gBattleMainFunc = 0x03004ad4u,
  x_gBattlerControllerFuncs = 0x03004b40u,
  x_gMultiUsePlayerCursor = 0x03004b54u,
  x_gTasks = 0x03004be0u,
  x_gSprites = 0x02020630u,
  x_gTextPrinters = 0x020201b0u,
  x_gDisplayedStringBattle = 0x02024c84u,
  x_gIsCriticalHit = 0x0202508eu,
  x_gTrainers = 0x083839acu,
  x_gTrainerClassNames = 0x08383610u,
  x_gSpeciesNames = 0x0838bf44u,
  x_gMoveNamesLong = 0x083919c5u,
  x_gMoveNames = 0x0838f36eu,
  x_gAbilityNames = 0x08396ad9u,
  x_gBattleMoves = 0x0839b210u,
  x_gBaseStats = 0x083a6784u,
  x_gExperienceTables = 0x083a5ae4u,
  x_gSpeciesToNationalPokedexNum = 0x0839f698u,
  x_gMonFrontPicTable = 0x08374d40u,
  x_gMonFrontPicTableFemale = 0x08377338u,
  x_gMonBackPicTable = 0x0835fc88u,
  x_gMonPaletteTable = 0x08363768u,
  x_gMonPaletteTableFemale = 0x08365d60u,
  x_gMonShinyPaletteTable = 0x08367248u,
  x_gMonShinyPaletteTableFemale = 0x08369840u,
  x_gMonFrontPicCoords = 0x0835d690u,
  x_gStringVar4 = 0x020222c4u,
  x_gPaletteFade = 0x02038edcu,
  x_BattleMainCB2 = 0x080386f5u,
  x_CB2_EvolutionSceneUpdate = 0x0817056du,
  x_Task_EvolutionScene = 0x0817076du,
  x_Task_UpdateBgPalette = 0x08171f5du,
  x_Task_CycleEvolutionMonSprite_TryEnd = 0x081af5adu,
  x_Task_CycleEvolutionMonSprite_UpdateSize = 0x081af5fdu,
  x_BattleScript_BallThrow = 0x0833b820u,
  x_BattleScript_BallThrowByWally = 0x0833b832u,
  x_BattleScript_SafariBallThrow = 0x0833b836u,
  x_BattleScript_SuccessBallThrow = 0x0833b83cu,
  x_BattleScript_TryNicknameCaughtMon = 0x0833b882u,
  x_BattleScript_GiveCaughtMonEnd = 0x0833b89fu,
  x_BattleScript_SuccessBallThrowEnd = 0x0833b8a0u,
  x_BattleScript_WallyBallThrow = 0x0833b8a7u,
  x_BattleScript_ShakeBallThrow = 0x0833b8b1u,
  x_BattleScript_TrainerBallBlock = 0x0833b8dfu,
};
enum { x_speciesCount = 1214, x_moveCount = 755, x_sunnyCastform = 1028 };
enum { x_idle, x_dispatch, x_print, x_action, x_move, x_swap, x_target, x_spread, x_yesno, x_busy };
typedef struct { uint32_t here, emerald; } XMain;
static const XMain x_mains[] = {
  {0x0803b1d1, 0x0803af81},
  {0x0803b9ed, 0x0803b629},
  {0x0803bddd, 0x0803b905},
  {0x0803be95, 0x0803b9bd},
  {0x0803c2a5, 0x0803be75},
  {0x0803dc21, 0x0803d2e9},
  {0x0803e075, 0x0803d6f1},
  {0x0803e17d, 0x0803d6f1},
  {0x0803e229, 0x0803d6f1},
  {0x0803e311, 0x0803d6f1},
  {0x0803e589, 0x0803d819},
  {0x0803e631, 0x0803d8c1},
  {0x0803e851, 0x0803dac1},
  {0x0803e931, 0x0803dba1},
  {0x0803ea15, 0x0803dc85},
  {0x0803ea69, 0x0803dcd9},
  {0x0803ec39, 0x0803de41},
  {0x0803ecc5, 0x0803deb5},
  {0x0803ed85, 0x0803df71},
  {0x0803ee29, 0x0803e019},
  {0x0803ee9d, 0x0803e08d},
};
// side: 0 the player, 1 the opponent, 2 a partner
typedef struct { uint32_t here; uint8_t kind, side; } XControl;
static const XControl x_controls[] = {
  {0x0806c191, x_idle, 0},  // BattleControllerDummy
  {0x0806c241, x_dispatch, 0},  // PlayerBufferRunCommand
  {0x0806c295, x_busy, 0},  // CompleteOnBankSpritePosX_0
  {0x0806c2c9, x_action, 0},  // HandleInputChooseAction
  {0x0806c5a1, x_target, 0},  // HandleInputChooseTarget
  {0x0806cab5, x_spread, 0},  // HandleInputShowEntireFieldTargets
  {0x0806cbc1, x_spread, 0},  // HandleInputShowTargets
  {0x0806cd19, x_move, 0},  // HandleInputChooseMove
  {0x0806d3dd, x_swap, 0},  // HandleMoveSwitching
  {0x0806da6d, x_busy, 0},  // SetBattleEndCallbacks
  {0x0806db01, x_busy, 0},  // CompleteOnBattlerSpriteCallbackDummy
  {0x0806db39, x_busy, 0},  // CompleteOnBankSpriteCallbackDummy2
  {0x0806db71, x_busy, 0},  // FreeTrainerSpriteAfterSlide
  {0x0806dbe1, x_busy, 0},  // Intro_DelayAndEnd
  {0x0806dc69, x_busy, 0},  // Intro_WaitForShinyAnimAndHealthbox
  {0x0806de25, x_busy, 0},  // Intro_TryShinyAnimShowHealthbox
  {0x0806e1b5, x_busy, 0},  // SwitchIn_CleanShinyAnimShowSubstitute
  {0x0806e299, x_busy, 0},  // SwitchIn_HandleSoundAndEnd
  {0x0806e305, x_busy, 0},  // SwitchIn_TryShinyAnimShowHealthbox
  {0x0806e409, x_busy, 0},  // CompleteOnHealthbarDone
  {0x0806e479, x_print, 0},  // CompleteOnInactiveTextPrinter
  {0x0806e995, x_busy, 0},  // FreeMonSpriteAfterFaintAnim
  {0x0806ea31, x_busy, 0},  // FreeMonSpriteAfterSwitchOutAnim
  {0x0806eaa1, x_print, 0},  // CompleteOnInactiveTextPrinter2
  {0x0806eab9, x_busy, 0},  // OpenPartyMenuToChooseMon
  {0x0806eb15, x_busy, 0},  // WaitForMonSelection
  {0x0806eb95, x_busy, 0},  // OpenBagAndChooseItem
  {0x0806ebd1, x_busy, 0},  // CompleteWhenChoseItem
  {0x0806ec0d, x_busy, 0},  // CompleteOnSpecialAnimDone
  {0x0806ec49, x_busy, 0},  // DoHitAnimBlinkSpriteEffect
  {0x0806ecc5, x_yesno, 0},  // PlayerHandleYesNoInput
  {0x0806f061, x_busy, 0},  // CompleteOnFinishedStatusAnimation
  {0x0806f091, x_busy, 0},  // CompleteOnFinishedBattleAnimation
  {0x08070955, x_busy, 0},  // DoSwitchOutAnimation
  {0x08071351, x_busy, 0},  // PlayerDoMoveAnimation
  {0x08071565, x_busy, 0},  // HandleChooseActionAfterDma3
  {0x08071679, x_busy, 0},  // HandleChooseMoveAfterDma3
  {0x08072449, x_busy, 0},  // EndDrawPartyStatusSummary
  {0x08074771, x_idle, 1},  // OpponentDummy
  {0x08074791, x_dispatch, 1},  // OpponentBufferRunCommand
  {0x080747e5, x_busy, 1},  // CompleteOnBattlerSpriteCallbackDummy
  {0x0807481d, x_busy, 1},  // CompleteOnBankSpriteCallbackDummy2
  {0x08074855, x_busy, 1},  // FreeTrainerSpriteAfterSlide
  {0x080748bd, x_busy, 1},  // Intro_DelayAndEnd
  {0x08074945, x_busy, 1},  // Intro_WaitForShinyAnimAndHealthbox
  {0x08074bc1, x_busy, 1},  // Intro_TryShinyAnimShowHealthbox
  {0x08075049, x_busy, 1},  // TryShinyAnimAfterMonAnim
  {0x08075125, x_busy, 1},  // CompleteOnHealthbarDone
  {0x08075179, x_busy, 1},  // HideHealthboxAfterMonFaint
  {0x080751bd, x_busy, 1},  // FreeMonSpriteAfterSwitchOutAnim
  {0x08075231, x_print, 1},  // CompleteOnInactiveTextPrinter
  {0x08075249, x_busy, 1},  // DoHitAnimBlinkSpriteEffect
  {0x080752c5, x_busy, 1},  // SwitchIn_ShowSubstitute
  {0x08075335, x_busy, 1},  // SwitchIn_HandleSoundAndEnd
  {0x080753b5, x_busy, 1},  // SwitchIn_ShowHealthbox
  {0x080754a5, x_busy, 1},  // SwitchIn_TryShinyAnim
  {0x0807556d, x_busy, 1},  // CompleteOnFinishedStatusAnimation
  {0x0807559d, x_busy, 1},  // CompleteOnFinishedBattleAnimation
  {0x08076e09, x_busy, 1},  // DoSwitchOutAnimation
  {0x080775d5, x_busy, 1},  // OpponentDoMoveAnimation
  {0x080782f9, x_busy, 1},  // EndDrawPartyStatusSummary
  {0x081eef05, x_idle, 2},  // PlayerPartnerDummy
  {0x081eef25, x_dispatch, 2},  // PlayerPartnerBufferRunCommand
  {0x081eef79, x_busy, 2},  // CompleteOnBattlerSpriteCallbackDummy
  {0x081eefb1, x_busy, 2},  // FreeTrainerSpriteAfterSlide
  {0x081ef019, x_busy, 2},  // Intro_DelayAndEnd
  {0x081ef061, x_busy, 2},  // Intro_WaitForHealthbox
  {0x081ef145, x_busy, 2},  // Intro_ShowHealthbox
  {0x081ef2ed, x_busy, 2},  // WaitForMonAnimAfterLoad
  {0x081ef32d, x_busy, 2},  // CompleteOnHealthbarDone
  {0x081ef39d, x_print, 2},  // CompleteOnInactiveTextPrinter
  {0x081ef8a5, x_busy, 2},  // FreeMonSpriteAfterFaintAnim
  {0x081ef941, x_busy, 2},  // FreeMonSpriteAfterSwitchOutAnim
  {0x081ef9b1, x_print, 2},  // CompleteOnInactiveTextPrinter2
  {0x081ef9c9, x_busy, 2},  // DoHitAnimBlinkSpriteEffect
  {0x081efa45, x_busy, 2},  // SwitchIn_ShowSubstitute
  {0x081efab9, x_busy, 2},  // SwitchIn_WaitAndEnd
  {0x081efb0d, x_busy, 2},  // SwitchIn_ShowHealthbox
  {0x081efc01, x_busy, 2},  // SwitchIn_TryShinyAnim
  {0x081efd21, x_busy, 2},  // CompleteOnFinishedStatusAnimation
  {0x081efd51, x_busy, 2},  // CompleteOnFinishedBattleAnimation
  {0x081f15f9, x_busy, 2},  // DoSwitchOutAnimation
  {0x081f1bed, x_busy, 2},  // PlayerPartnerDoMoveAnimation
  {0x081f2849, x_busy, 2},  // EndDrawPartyStatusSummary
};
// The number in Emerald, or 0.
static const uint16_t x_body[1214] = {
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
  24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47,
  48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71,
  72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95,
  96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119,
  120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143,
  144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164, 165, 166, 167,
  168, 169, 170, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191,
  192, 193, 194, 195, 196, 197, 198, 199, 200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215,
  216, 217, 218, 219, 220, 221, 222, 223, 224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239,
  240, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 277, 278, 279, 280, 281, 282, 283, 284, 285, 286, 287, 288,
  289, 290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 304, 305, 309, 310, 392, 393, 394, 311, 312, 306, 307, 364,
  365, 366, 301, 302, 303, 370, 371, 372, 335, 336, 350, 320, 315, 316, 322, 355, 382, 383, 384, 356, 357, 337, 338, 353,
  354, 386, 387, 363, 367, 368, 330, 331, 313, 314, 339, 340, 321, 351, 352, 308, 332, 333, 334, 344, 345, 358, 359, 380,
  379, 348, 349, 323, 324, 326, 327, 318, 319, 388, 389, 390, 391, 328, 329, 385, 317, 377, 378, 361, 362, 369, 411, 376,
  360, 346, 347, 341, 342, 343, 373, 374, 375, 381, 325, 395, 396, 397, 398, 399, 400, 401, 402, 403, 407, 408, 404, 405,
  406, 409, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 201, 201, 201, 201, 201, 201, 201,
  201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 201, 385, 385, 385, 0,
  0, 410, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
// The move of Emerald whose scene is played.
static const uint16_t x_alias[755] = {
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
  24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47,
  48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71,
  72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95,
  96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119,
  120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143,
  144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164, 165, 166, 167,
  168, 169, 170, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191,
  192, 193, 194, 195, 196, 197, 198, 199, 200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215,
  216, 217, 218, 219, 220, 221, 222, 223, 224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239,
  240, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255, 256, 257, 258, 259, 260, 261, 262, 263,
  264, 265, 266, 267, 268, 269, 270, 271, 272, 273, 274, 275, 276, 277, 278, 279, 280, 281, 282, 283, 284, 285, 286, 287,
  288, 289, 290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 301, 302, 303, 304, 305, 306, 307, 308, 309, 310, 311,
  312, 313, 314, 315, 316, 317, 318, 319, 320, 321, 322, 323, 324, 325, 326, 327, 328, 329, 330, 331, 332, 333, 334, 335,
  336, 337, 338, 339, 340, 341, 342, 343, 344, 345, 346, 347, 348, 349, 350, 351, 352, 353, 354, 105, 347, 347, 265, 223,
  229, 273, 55, 33, 98, 64, 18, 116, 231, 210, 276, 185, 185, 269, 282, 347, 129, 347, 20, 347, 139, 116, 116, 116,
  347, 347, 185, 38, 73, 185, 191, 347, 346, 268, 172, 223, 296, 106, 342, 247, 163, 152, 331, 314, 238, 324, 225, 36,
  246, 183, 129, 295, 247, 143, 89, 271, 38, 347, 183, 301, 333, 306, 209, 242, 242, 325, 341, 163, 29, 62, 63, 70,
  18, 347, 353, 351, 284, 75, 22, 88, 238, 188, 29, 140, 157, 204, 191, 22, 304, 63, 44, 85, 21, 127, 42, 334,
  105, 38, 3, 63, 177, 347, 33, 83, 95, 76, 318, 325, 159, 182, 347, 347, 347, 60, 124, 97, 78, 347, 347, 88,
  233, 126, 330, 349, 34, 94, 192, 55, 172, 339, 67, 51, 185, 116, 116, 116, 253, 304, 1, 123, 326, 182, 347, 56,
  14, 105, 101, 143, 97, 233, 53, 269, 332, 116, 279, 296, 116, 126, 323, 126, 338, 85, 318, 222, 196, 231, 116, 351,
  344, 65, 337, 23, 224, 163, 152, 34, 239, 205, 74, 101, 354, 21, 239, 36, 229, 315, 63, 304, 163, 59, 344, 307,
  83, 58, 59, 253, 333, 307, 315, 87, 143, 182, 188, 28, 169, 40, 325, 109, 116, 268, 202, 74, 80, 58, 304, 103,
  269, 72, 182, 204, 74, 204, 268, 343, 318, 311, 304, 204, 182, 116, 116, 157, 308, 354, 352, 53, 182, 204, 268, 139,
  81, 275, 268, 116, 268, 295, 116, 116, 204, 209, 206, 141, 4, 202, 42, 89, 89, 295, 323, 90, 143, 185, 105, 98,
  182, 325, 238, 61, 8, 312, 23, 71, 348, 75, 116, 139, 116, 334, 2, 140, 309, 347, 33, 22, 185, 315, 347, 30,
  139, 237, 225, 27, 347, 65, 304, 21, 21, 113, 284, 76, 242, 23, 125, 98, 127, 63, 325, 309, 62, 116, 209, 162,
  306, 153, 9, 354, 344, 57, 340, 87, 61, 85, 172, 94, 247, 331, 59, 318, 129, 309, 63, 55, 242, 116, 339, 106,
  347, 239, 116, 339, 65, 242, 116, 349, 34, 204, 338, 128, 299, 163, 211, 209, 231, 1, 351, 51, 121, 280, 123, 346,
  182, 185, 276, 63, 63, 94, 205, 42, 246, 188, 153, 98, 87, 352, 10, 257, 37, 247, 139, 270, 127, 167, 17, 328,
  312, 264, 4, 87, 225, 60, 257, 136, 333, 247, 94};
