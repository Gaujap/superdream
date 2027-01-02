// Battles of a game built from pokeemerald-expansion, told in the words of Emerald. BattleReader.c includes this file once. The 3D
// scene above it knows BattleFrame only, so everything that differs (addresses, sizes of records, numbers of species, moves and
// items) is translated here and in ExpansionTable.h. Whatever is not understood returns false and shows the game's own picture.
#pragma once
#include "Expansion.h"
#include "ExpansionTable.h"
#include <stdio.h>
#include <stdlib.h>

enum {
  x_mon = 96, x_party = 100, x_trainer = 40, x_moveSize = 20, x_info = 36, x_bufferA = 28, x_levelBefore = 16,
  x_expOwner = 20, x_switchTo = 98, x_chosenSlot = 133, x_popups = 675, x_megaSelect = 719, x_introState = 729, x_illusion = 768
};
enum { x_trainerBit = 8, x_pair = 1, x_two = 0x8000, x_team = 0x400040 };
// Kinds of battle that the scene does not know in this game: link, multi, Safari, the tutorial and the Frontier.
enum { x_foreign = 0x2 | 0x80 | 0x200 | 0x800 | 0x3f0000 | 0x100 | 0x800000 | 0x1000000 | 0x2000000 | 0x4000000 | 0x8000000 };

static struct {
  bool off, known;
  uint32_t frame;
  BattleMon party[2][BattleSlots];
  struct { uint32_t personality, start; int from, to; } body[BattleMaxBattlers];
  int move;  // the real number of the move that runs
} x_state;

void expansionEnable(bool on) { x_state.off = !on; }
static bool xPort(GameReadPort *c) { return gameReadHack(c) && c->advanced && c->crc32 == x_crc; }
bool expansionGame(void) { GameReadPort p; return xPort(&p); }
bool expansionActive(void) { return !x_state.off && expansionGame(); }

// SD_BATTLE_LOG=1 tells in which line a battle stopped being understood.
static bool xNo(int line) {
  static int last, on = -1;
  if (on < 0) on = getenv("SD_BATTLE_LOG") != NULL;
  if (on && line != last) fprintf(stderr, "battle: line %d\n", line);
  last = line;
  return false;
}
#define X_NO return xNo(__LINE__)
static bool xPointer(unsigned p, unsigned room) { return p >= 0x02000000 && p <= 0x02040000 - room && !(p & 3); }
static int xBody(int id) { return id <= 0 || id >= x_speciesCount ? 0 : x_body[id] ? x_body[id] : ExpansionOwn + id; }
int expansionSpecies(int id) {
  if (id >= ExpansionOwn) return id - ExpansionOwn;
  for (int i = 1; i < x_speciesCount; ++i) if (x_body[i] == id) return i;
  return 0;
}
static int xMoveScene(int id) { return id > 0 && id < x_moveCount ? x_alias[id] : 0; }

// Signs without a letter of their own are left out.
static void xLabel(Core *c, unsigned p, int length, char *out, size_t capacity) {
  size_t used = 0;
  for (int i = 0; i < length; ++i) {
    unsigned code = byte(c, p + i);
    if (code == 0xff) break;
    if (code == 0xfc) { ++i; continue; }
    (void)glyph(code == 0xfe ? 0 : code, out, capacity, &used);
  }
  out[used] = 0;
}
static void xMove(Core *c, BattleMove *m, int id, int pp, int ups) {
  *m = (BattleMove){0};
  if (id <= 0 || id >= x_moveCount) return;
  unsigned p = x_gBattleMoves + x_moveSize * id;
  int base = byte(c, p + 5);
  *m = (BattleMove){.id = id, .pp = pp, .maxPP = base + base * (ups & 3) / 5, .power = byte(c, p + 2), .type = byte(c, p + 3), .accuracy = byte(c, p + 4)};
  unsigned t = half(c, p + 8);
  m->target = t & 0x40 ? 64 : t & 0x20 ? 32 : (t & 0x10) ? 16 : t & 0x80 ? 16 : t & 8 ? 8 : t & 2 ? 2 : t & 5;
  xLabel(c, x_gMoveNamesLong + 17 * id, 17, m->name, sizeof m->name);
}
static void xName(Core *c, BattleMon *m, int id) {
  m->species = xBody(id);
  m->national = id > 0 && id < x_speciesCount ? half(c, x_gSpeciesToNationalPokedexNum + 2 * (id - 1)) : 0;
  xLabel(c, x_gSpeciesNames + 11 * id, 11, m->name, sizeof m->name);
}

// An interrupt can stop inside the record while the game packs it. Keep what was read last of the same creature then.
static bool xMember(Core *c, int side, int slot) {
  unsigned p = (side ? x_gEnemyParty : x_gPlayerParty) + x_party * slot, flags = byte(c, p + 19);
  BattleMon *m = &x_state.party[side][slot], n = {.personality = word(c, p), .trainerID = word(c, p + 4)};
  if (!(flags & 2)) { *m = (BattleMon){0}; return false; }
  static const char order[24][5] = {"GAEM", "GAME", "GEAM", "GEMA", "GMAE", "GMEA", "AGEM", "AGME", "AEGM", "AEMG", "AMGE", "AMEG",
                                    "EGAM", "EGMA", "EAGM", "EAMG", "EMGA", "EMAG", "MGAE", "MGEA", "MAGE", "MAEG", "MEGA", "MEAG"};
  const char *blocks = order[n.personality % 24];
  uint32_t data[12];
  for (int i = 0; i < 12; ++i) data[i] = word(c, p + 32 + 4 * i) ^ n.personality ^ n.trainerID;
  if (recordSum(data) != half(c, p + 28)) {
    if (!m->species || m->personality != n.personality || m->trainerID != n.trainerID) return false;
    n = *m;
  } else {
    const uint32_t *growth = data + 3 * (strchr(blocks, 'G') - blocks), *attacks = data + 3 * (strchr(blocks, 'A') - blocks);
    xName(c, &n, growth[0] & 0xffff);
    n.item = growth[0] >> 16;
    n.experience = growth[1];
    for (int i = 0; i < BattleMoves; ++i) xMove(c, &n.moves[i], attacks[i / 2] >> 16 * (i % 2) & 0xffff, attacks[2] >> 8 * i & 0xff, growth[2] >> 2 * i);
  }
  n.status = word(c, p + 80);
  n.level = byte(c, p + 84);
  n.hp = half(c, p + 86);
  n.maxHP = half(c, p + 88);
  xLabel(c, p + 8, 10, n.nickname, sizeof n.nickname);
  *m = n;
  return n.species != 0;
}

// Where the scene recognises a script by its address in Emerald. All others get addresses that mean nothing to it.
static uint32_t xScript(Core *c, uint32_t pc) {
  if (!pc) return 0;
  if (pc >= x_BattleScript_BallThrow && pc < x_BattleScript_SuccessBallThrow) return byte(c, pc) == 0xef ? 0x082dbd79 : 0x082dbd70;
  if (pc >= x_BattleScript_SuccessBallThrow && pc < x_BattleScript_WallyBallThrow) {
    if (byte(c, pc) == 0xf3) return 0x082dbdaf;
    if (byte(c, pc) == 0xf2) return 0x082dbda4;
    if (pc >= x_BattleScript_SuccessBallThrowEnd) return 0x082dbdc3;
    return pc >= x_BattleScript_GiveCaughtMonEnd ? 0x082dbdc2 : pc >= x_BattleScript_TryNicknameCaughtMon ? 0x082dbda5 : 0x082dbd84;
  }
  if (pc >= x_BattleScript_ShakeBallThrow && pc < x_BattleScript_TrainerBallBlock)
    return pc == x_BattleScript_ShakeBallThrow ? 0x082dbdd4 : 0x082dbdd9;
  return 0x0e000000 | (pc & 0xffffff);
}

// One function with a counter does what ten do in Emerald.
static uint32_t xIntro(unsigned step) {
  return step < 7 ? 0x0803af81 : step < 9 ? 0x0803b121 : step < 11 ? 0x0803b181 : step < 13 ? 0x0803b25d : step < 15 ? 0x0803b1dd
    : step < 16 ? 0x0803b315 : step < 18 ? 0x0803b3cd : 0x0803b4c9;
}

static bool xRun(Core *c, BattleFrame *f, unsigned battle) {
  unsigned live = word(c, x_gBattleMainFunc), pc = word(c, x_gBattlescriptCurrInstr);
  f->opcode = -1;
  f->levelBox.slot = -1;
  for (size_t i = 0; i < sizeof x_mains / sizeof *x_mains; ++i) if (x_mains[i].here == live) f->mainFunction = x_mains[i].emerald;
  if (!f->mainFunction) X_NO;
  if (f->mainFunction == 0x0803af81) f->mainFunction = xIntro(byte(c, battle + x_introState));
  if (f->mainFunction != 0x0803e08d && f->mainFunction != 0x0803d819 && f->mainFunction != 0x0803dcd9 && f->mainFunction != 0x0803e019) return true;
  if (!pc) return true;
  if (pc < 0x08000000 || pc > 0x09fffffc) X_NO;
  f->script = xScript(c, pc);
  f->opcode = byte(c, pc);
  unsigned step = byte(c, x_gBattleCommunication);
  switch (f->opcode) {
  case 0x12:
  case 0x39:
    f->waitElapsed = half(c, x_gPauseCounterBattle);
    f->waitDuration = packed16(c, pc + 1);
    break;
  case 0xf2: return step < 2;  // the page of the Pokédex
  case 0xf3: if (step != 1) return step <= 4;  // fall through
  case 0x67: return step == 1 && !f->executing ? cursor(f, BattleYesNoCursor, -1, byte(c, x_gBattleCommunication + 1), 2) : true;
  case 0x5a:
  case 0x5b: {
    unsigned learn = byte(c, x_gBattleScripting + 31);
    if (learn == 1 && !f->executing) return cursor(f, BattleYesNoCursor, -1, byte(c, x_gBattleCommunication + 1), 2);
    return learn == 0 || learn == 5;
  }
  case 0x6c: {
    BattleLevelBox *box = &f->levelBox;
    unsigned resources = word(c, x_gBattleResources), old = xPointer(resources, 0x1100) ? word(c, resources + x_levelBefore) : 0;
    int slot = byte(c, battle + x_expOwner);
    if (!xPointer(old, 12) || slot >= BattleSlots) X_NO;
    box->slot = slot;
    box->step = byte(c, x_gBattleScripting + 30);
    box->ready = box->step == 6 || box->step == 8;
    for (int i = 0; i < 6; ++i) {
      box->before[i] = half(c, old + 2 * i);
      box->after[i] = half(c, x_gPlayerParty + x_party * slot + 88 + 2 * i);
    }
  }
  }
  return true;
}

// A change of body, such as a mega evolution, is written at once. Let the scene turn it over 90 frames.
static void xChange(const BattleFrame *f, int id, BattleBattler *b) {
  enum { span = 90 };
  typeof(&x_state.body[id]) s = &x_state.body[id];
  int now = b->copiedSpecies ? b->copiedSpecies : b->mon.species;
  bool same = x_state.known && s->personality == b->mon.personality && s->to;
  if (!same) { s->personality = b->mon.personality; s->from = s->to = now; s->start = 0; return; }
  if (now != s->to) { s->from = s->to; s->to = now; s->start = f->frame; }
  unsigned age = f->frame - s->start;
  if (s->from == s->to || age >= span) { s->from = s->to; return; }
  b->forecastTick = age + 1;
  if (age < span / 2) b->copiedSpecies = s->from;
}

static bool xBattler(Core *c, BattleFrame *f, int id, unsigned battle) {
  BattleBattler *b = &f->battlers[id];
  unsigned p = x_gBattleMons + x_mon * id, sprites = word(c, x_gBattleSpritesDataPtr);
  b->position = byte(c, x_gBattlerPositions + id);
  if (b->position != id) X_NO;
  b->side = id & 1;
  b->absent = byte(c, x_gAbsentBattlerFlags) >> id & 1;
  b->partyIndex = half(c, x_gBattlerPartyIndexes + 2 * id);
  b->stringID = b->animation = b->shownHP = -1;
  b->command = BattleIdle;
  if (b->partyIndex >= BattleSlots) X_NO;
  BattleMon *m = &b->mon;
  m->personality = word(c, p + 76);
  m->trainerID = word(c, p + 88);
  int id2 = half(c, p);
  // The index names the next creature before its record is copied.
  const BattleParty *party = &f->parties[b->side];
  b->slot = b->partyIndex;
  if (party->slots[b->slot].personality != m->personality)
    for (int i = 0; i < BattleSlots; ++i) if (party->slots[i].species && party->slots[i].personality == m->personality) b->slot = i;
  xName(c, m, id2);
  m->level = byte(c, p + 44);
  m->hp = half(c, p + 42);
  m->maxHP = half(c, p + 46);
  m->item = half(c, p + 48);
  m->experience = word(c, p + 72);
  m->status = word(c, p + 80);
  b->status2 = word(c, p + 84);
  b->status3 = word(c, x_gStatuses3 + 4 * id);
  if (b->status3 & 1u << 24) b->status3 |= 1u << 7;  // Phantom Force is out of sight like Dig
  xLabel(c, p + 50, 10, m->nickname, sizeof m->nickname);
  b->ability = half(c, p + 32);
  b->type1 = byte(c, p + 34);
  b->type2 = byte(c, p + 35);
  for (int i = 0; i < 8; ++i) if ((b->stages[i] = byte(c, p + 24 + i)) > 12) X_NO;
  for (int i = 0; i < BattleMoves; ++i) xMove(c, &m->moves[i], half(c, p + 12 + 2 * i), byte(c, p + 37 + i), byte(c, p + 61) >> 2 * i);
  if (!m->species || m->level < 1 || m->level > 100 || !m->maxHP || m->maxHP > 999 || m->hp > m->maxHP) X_NO;
  if (m->species == 385) b->visualForm = id2 >= x_sunnyCastform && id2 < x_sunnyCastform + 3 ? id2 - x_sunnyCastform + 1 : 0;
  if (xPointer(sprites, 16)) {
    unsigned info = word(c, sprites), boxes = word(c, sprites + 4), bars = word(c, sprites + 12);
    if (xPointer(info, 16)) {
      if (b->status2 & 1u << 24) b->substituteShown = (byte(c, info + 4 * id) & 0xc) == 4;
      int as = b->status2 & 1u << 21 ? xBody(half(c, info + 4 * id + 2)) : 0;
      if (as) {
        b->copiedSpecies = as;
        if (party->slots[b->slot].species) { m->species = party->slots[b->slot].species; m->national = party->slots[b->slot].national; }
      }
    }
    if (xPointer(boxes, 48)) b->sparkling = (byte(c, boxes + 12 * id) & 0x80) && !(byte(c, boxes + 12 * id + 1) & 1);
    if (xPointer(bars, 80) && (word(c, x_gBattleControllerExecFlags) >> id & 1) && f->executing) {
      unsigned at = bars + 20 * id;
      int most = (int)word(c, at + 4), from = (int)word(c, at + 8), now = (int)word(c, at + 16);
      if (most > 0 && most <= 999 && from >= 0 && from <= most) {
        if (now == -32768) now = from;
        else if (most < 48 && now > 0) now = (int)(((unsigned)now + 255) >> 8);
        b->shownHP = now < 0 ? 0 : now > most ? most : now;
      }
    }
  }
  // An illusion wears the body and the name of a comrade.
  unsigned mask = battle + x_illusion + 8 * id, other = word(c, mask + 4);
  if (byte(c, mask) == 1 && !byte(c, mask + 2) && xPointer(other, x_party)) {
    int slot = (int)(other - (b->side ? x_gEnemyParty : x_gPlayerParty)) / x_party;
    if (slot >= 0 && slot < BattleSlots && party->slots[slot].species) {
      b->copiedSpecies = party->slots[slot].species;
      memcpy(m->name, party->slots[slot].name, sizeof m->name);
      memcpy(m->nickname, party->slots[slot].nickname, sizeof m->nickname);
    }
  }
  xChange(f, id, b);
  return true;
}

static bool xControl(Core *c, BattleFrame *f, int id, unsigned resources) {
  BattleBattler *b = &f->battlers[id];
  unsigned fn = word(c, x_gBattlerControllerFuncs + 4 * id), p = resources + x_bufferA + 512 * id;
  const XControl *k = NULL;
  for (size_t i = 0; i < sizeof x_controls / sizeof *x_controls; ++i) if (x_controls[i].here == fn) k = &x_controls[i];
  b->controller = k && k->kind == x_idle ? 0x08057459 : fn;
  if (!(f->executing >> id & 1)) { b->shownHP = -1; return true; }
  if (!k) X_NO;
  int cmd = b->command = byte(c, p);
  if (cmd != BattleHealthBar) b->shownHP = -1;
  switch (cmd) {
  case BattlePrint:
  case BattlePrintSelection: b->stringID = half(c, p + 2); break;
  case BattleThrowBall: b->argument = byte(c, p + 1); break;
  case BattleAnimateMove:
    b->animation = xMoveScene(packed16(c, p + 1));
    b->argument = byte(c, p + 3);
    if (!b->animation) X_NO;
    break;
  case BattleAnimation:
    b->animation = byte(c, p + 1) <= 22 ? byte(c, p + 1) : 1;
    b->argument = half(c, p + 2);
    break;
  case BattleHealthBar: b->barDamage = (int16_t)half(c, p + 2); break;
  }
  switch (k->kind) {
  case x_print:
    if (cmd != BattlePrint && cmd != BattlePrintSelection) break;
    if (f->printerOwner < 0) f->printerOwner = id;
    break;
  case x_action: return cmd == BattleChooseAction && cursor(f, BattleActionCursor, id, byte(c, x_gActionSelectionCursor + id), 4);
  case x_yesno: return cursor(f, BattleYesNoCursor, id, byte(c, x_gMultiUsePlayerCursor), 2);
  case x_move:
  case x_swap:
  case x_spread:
  case x_target: {
    unsigned slot = byte(c, x_gMoveSelectionCursor + id), to = byte(c, x_gMultiUsePlayerCursor);
    if (cmd != BattleChooseMove || slot >= 4) X_NO;
    for (int i = 0; i < 4; ++i) {
      BattleMove *m = &b->mon.moves[i];
      int offered = half(c, p + 4 + 2 * i), pp = byte(c, p + 12 + i), most = byte(c, p + 16 + i);
      if (m->id != offered) xMove(c, m, offered, pp, 0);
      m->pp = pp;
      if (most) m->maxPP = most;
    }
    if (!b->mon.moves[slot].id) X_NO;
    f->moveSlot = slot;
    if (k->kind == x_target) return f->count == 4 && to < 4 && cursor(f, BattleTargetCursor, id, to, f->count);
    if (k->kind != x_swap) return cursor(f, BattleMoveCursor, id, slot, 4);
    if (to >= 4 || !b->mon.moves[to].id || !cursor(f, BattleMoveCursor, id, to, 4)) X_NO;
    f->reorder = (BattleReorder){.active = true, .frame = f->frame, .flags = f->flags, .owner = id, .from = slot, .to = to};
    for (int i = 0; i < 4; ++i) f->reorder.moves[i] = b->mon.moves[i].id;
  }
  }
  return true;
}

// What the printer has shown of its page, up to `end`. False if another text lies there now.
static bool xPage(Core *c, unsigned text, unsigned end, unsigned step, char *out, size_t room) {
  size_t used = 0;
  for (unsigned p = text; p < end;) {
    unsigned ch = byte(c, p++);
    if (ch == 0xff) { if (p != end) { out[0] = 0; return false; } break; }
    if (ch == 0xfb) { if (p < end || step != 2) used = 0; continue; }
    if (ch == 0xfa) {
      if (p == end && (step == 3 || step == 4)) continue;
      char *line = memchr(out, '\n', used);
      if (line) { size_t drop = (size_t)(line - out) + 1; used -= drop; memmove(out, out + drop, used); }
      ch = 0xfe;
    }
    if (ch == 0xfc) {
      static const uint8_t skip[32] = {[1] = 1, [2] = 1, [3] = 1, [4] = 3, [5] = 1, [6] = 1, [8] = 1, [11] = 2, [12] = 1, [13] = 1, [14] = 1, [16] = 2, [17] = 1, [18] = 1, [19] = 1, [20] = 1};
      unsigned kind = p < end ? byte(c, p++) : 0;
      p += skip[kind & 31];
      continue;
    }
    (void)glyph(ch, out, room, &used);
  }
  out[used] = 0;
  return true;
}

// The page that is printed, up to the letter that the printer has reached.
static bool xCaption(Core *c, BattleFrame *f) {
  enum { room = 400 };
  if (f->menu == BattleMoveCursor || f->menu == BattleTargetCursor) {
    if (expansionMega()) strcpy(f->text, "Mega");  // never shown, but the menu notices the change
    return true;
  }
  unsigned end = word(c, x_gTextPrinters), text = x_gDisplayedStringBattle;
  unsigned step = byte(c, x_gTextPrinters + 28);
  bool active = byte(c, x_gTextPrinters + 27) == 1, owned = f->printerOwner >= 0;
  if (f->menu == BattleActionCursor) { xLabel(c, text, 64, f->text, sizeof f->text); return true; }
  if (end <= text || end > text + room) return true;
  // Choosing orders reuses the buffer for types and counts.
  if (!owned && f->mainFunction == 0x0803be75) return true;
  if (!owned && (active || byte(c, end - 1) != 0xff || half(c, text) == 0x02fc)) return true;
  if (!xPage(c, text, end, step, f->text, sizeof f->text)) return true;
  f->textOffset = end - text;
  while (f->textLength < room && byte(c, text + f->textLength) != 0xff) ++f->textLength;
  f->printerStep = step;
  f->printing = active;
  f->waiting = active && (step == 1 || step == 2 || step == 3);
  return true;
}

static void xTrainer(Core *c, int id, BattleTrainer *t) {
  unsigned p = x_gTrainers + x_trainer * id;
  *t = (BattleTrainer){.id = id, .trainerClass = byte(c, p + 1), .female = byte(c, p + 2) >> 7, .portrait = byte(c, p + 3), .partySize = byte(c, p + 32)};
  xLabel(c, p + 4, 12, t->name, sizeof t->name);
  xLabel(c, x_gTrainerClassNames + 13 * t->trainerClass, 13, t->className, sizeof t->className);
}

static bool xFrame(Core *c, BattleFrame *f) {
  unsigned raw = word(c, x_gBattleTypeFlags), battle = word(c, x_gBattleStruct), resources = word(c, x_gBattleResources);
  if (raw & x_foreign || (raw & x_team && (raw & x_team) != x_team) || !xPointer(battle, 1200) || !xPointer(resources, 0x1000)) X_NO;
  f->trainer = raw & x_trainerBit;
  f->count = byte(c, x_gBattlersCount);
  if (f->count != (raw & x_pair ? 4 : 2) || (!f->trainer && f->count == 4)) X_NO;
  f->flags = !f->trainer ? 4 : f->count == 2 ? 12 : raw & x_team ? BattleStevenTeam : raw & x_two ? BattleTwoTrainers : BattleTrainerDouble;
  f->frame = c->frame;
  f->executing = word(c, x_gBattleControllerExecFlags);
  f->outcome = byte(c, x_gBattleOutcome) & 0x7f;
  if (f->executing >> f->count || f->outcome > BattleFoeTeleported) X_NO;
  static const uint8_t ground[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 6, 7, 9, 5, 5, 9, 7, 7, 7, 7, 7};
  unsigned terrain = byte(c, x_gBattleTerrain);
  f->terrain = terrain < sizeof ground ? ground[terrain] : 9;
  f->item = half(c, x_gLastUsedItem);
  if (f->item > 12) f->item = f->item <= 27 ? 4 : f->item;
  const GameReadPort *field = gameReadFrame();  // knows the numbers of maps
  unsigned save = field ? field->word(0x03005d8c) : 0;
  f->origin = save ? (int)(field->half(save + 4) & 0xffff) : -1;
  f->owner = f->cursor = f->moveSlot = f->printerOwner = -1;
  if (f->trainer) {
    int a = half(c, x_gTrainerBattleOpponent_A), b = half(c, x_gTrainerBattleOpponent_B);
    bool second = f->flags == BattleTwoTrainers || (f->flags == BattleStevenTeam && raw & x_two);
    if (a < 1 || a >= 855 || (second && (b < 1 || b >= 855))) X_NO;
    xTrainer(c, a, &f->opponent);
    if (second) xTrainer(c, b, &f->opponentB);
    if (f->flags == BattleStevenTeam) {
      // A comrade can come from several lists. Every creature knows its trainer's name.
      if (!second) f->opponentB = f->opponent;
      f->partner = (BattleTrainer){.id = half(c, x_gPartnerTrainerId), .partySize = BattleSlots / 2};
      xLabel(c, x_gBattleMons + 2 * x_mon + 62, 8, f->partner.name, sizeof f->partner.name);
      if (!f->partner.name[0]) X_NO;
    }
  }
  for (int side = 0; side < 2; ++side) {
    for (int i = 0; i < BattleSlots; ++i)
      if (xMember(c, side, i)) { f->parties[side].slots[i] = x_state.party[side][i]; f->parties[side].count = i + 1; }
    f->parties[side].conditions = half(c, x_gSideStatuses + 4 * side);
  }
  if (!xRun(c, f, battle)) X_NO;
  for (int i = 0; i < f->count; ++i) if (!xBattler(c, f, i, battle) || !xControl(c, f, i, resources)) X_NO;
  f->attacker = byte(c, x_gBattlerAttacker);
  f->target = byte(c, x_gBattlerTarget);
  if (f->attacker >= f->count) f->attacker = -1;
  if (f->target >= f->count) f->target = -1;
  x_state.move = half(c, x_gCurrentMove);
  f->move = xMoveScene(x_state.move);
  f->chosenMove = xMoveScene(half(c, x_gChosenMove));
  f->resultFlags = half(c, x_gMoveResultFlags) & 0xff;
  f->criticalMultiplier = 1 + (byte(c, x_gIsCriticalHit) & 1);
  f->hitMarker = word(c, x_gHitMarker);
  f->damage = (int)word(c, x_gBattleMoveDamage);
  if (!xCaption(c, f)) X_NO;
  // The sign of an ability stands between two lines. Say it in their place.
  unsigned signs = byte(c, battle + x_popups);
  for (int i = 0; i < f->count; ++i) {
    if (!(signs >> i & 1) || f->menu || f->printerOwner >= 0) continue;
    int ability = half(c, x_gBattleScripting + 52);
    char name[32];
    xLabel(c, x_gAbilityNames + 13 * (ability ? ability : f->battlers[i].ability), 13, name, sizeof name);
    const BattleMon *m = &f->battlers[i].mon;
    snprintf(f->text, sizeof f->text, "%s : %s", i & 1 || !m->nickname[0] ? m->name : m->nickname, name);
    f->textOffset = f->textLength = (int)strlen(f->text);
  }
  return true;
}

static bool expansionRead(BattleFrame *out) {
  GameReadPort port;
  Core *c = &port;
  if (!xPort(&port) || word(c, x_gMain + 4) != x_BattleMainCB2 || !xFrame(c, out)) {
    *out = (BattleFrame){0};
    if (x_state.known && port.frame - x_state.frame > 30) x_state.known = false;
    return false;
  }
  // The same frame is read by several parts of the scene.
  x_state.known = true;
  x_state.frame = out->frame;
  out->valid = true;
  return true;
}

bool expansionMoveInfo(int id, BattleMove *out) {
  GameReadPort c;
  if (!xPort(&c)) return false;
  xMove(&c, out, xMoveScene(x_state.move) == id ? x_state.move : id, 0, 0);
  return out->id != 0;
}
bool expansionMoveName(int scene, char *out, int capacity) {
  GameReadPort c;
  if (!expansionActive() || !xPort(&c) || xMoveScene(x_state.move) != scene) return false;
  xLabel(&c, x_gMoveNamesLong + 17 * x_state.move, 17, out, capacity);
  return out[0] != 0;
}
bool expansionMega(void) {
  GameReadPort c;
  if (!expansionActive() || !xPort(&c)) return false;
  unsigned battle = word(&c, x_gBattleStruct);
  return xPointer(battle, 1200) && byte(&c, battle + x_megaSelect) == 1;
}
int expansionPacket(int id) {
  GameReadPort c;
  unsigned resources = xPort(&c) ? word(&c, x_gBattleResources) : 0;
  unsigned p = resources + x_bufferA + 512 * id;
  return xPointer(resources, 0x1000) && id >= 0 && id < 4 && byte(&c, p) == BattlePrint ? (int)half(&c, p + 2) : 0;
}
bool expansionCombatant(int side, Combatant *out) {
  GameReadPort port;
  Core *c = &port;
  if (!expansionActive() || !xPort(&port)) return false;
  unsigned p = x_gBattleMons + x_mon * (side != 0);
  *out = (Combatant){xBody(half(c, p)), byte(c, p + 44), half(c, p + 42), half(c, p + 46), half(c, p + 12), half(c, p + 14), byte(c, p + 37), byte(c, p + 38)};
  return true;
}
bool expansionMarks(int species, uint32_t personality, uint32_t experience, int level, int *gender, float *progress) {
  GameReadPort port;
  Core *c = &port;
  int id = expansionSpecies(species);
  if (!expansionActive() || !xPort(&port) || id <= 0 || id >= x_speciesCount || level < 1 || level > 100) return false;
  unsigned ratio = byte(c, x_gBaseStats + x_info * id + 18), growth = byte(c, x_gBaseStats + x_info * id + 21);
  *gender = ratio == 255 ? 0 : ratio == 254 || (personality & 255) < ratio ? 2 : 1;
  *progress = 0;
  if (growth > 5 || level == 100) return true;
  unsigned row = x_gExperienceTables + 4 * (101 * growth + level);
  uint32_t first = word(c, row), next = word(c, row + 4);
  if (next > first && experience > first) *progress = experience >= next ? 1 : (float)(experience - first) / (float)(next - first);
  return true;
}

// Four fighters. The rules are those of PairedBattle.c, on the records of this game.
static bool xPair(Core *c, PairedBattleFrame *p) {
  BattleFrame *f = &p->battle;
  if (!expansionRead(f) || f->count != 4 || !f->trainer) X_NO;
  unsigned battle = word(c, x_gBattleStruct);
  p->selectedTarget = p->source = p->target = -1;
  for (int i = 0; i < 4; ++i) {
    const BattleBattler *b = &f->battlers[i];
    unsigned bit = 1u << i, sprite = byte(c, x_gBattlerSpriteIds + i);
    p->orders[i] = (PairedOrder){.moveSlot = -1, .target = -1, .switchSlot = -1};
    if (battlePlayerControls(f, i)) p->controlled |= bit;
    if (b->absent) continue;
    if (b->mon.hp) p->alive |= bit;
    if (b->command == BattleThrowMon) p->entering |= battleSplitSide(f->flags, b->side) ? bit : 5u << b->side;
    if (b->command == BattleSwitchIn || b->command == BattleLoadMon) p->entering |= bit;
    if (b->command == BattleReturn || b->slot != b->partyIndex) p->recalling |= bit;
    if (b->command == BattleFaintAnimation) p->fainting |= bit;
    if (sprite < 64 && (byte(c, x_gSprites + 68 * sprite + 62) & 5) == 1) p->sprites |= bit;
    bool announce = f->printerOwner == i && b->stringID == usedMoveString;
    if ((announce || b->command == BattleAnimateMove) && f->attacker >= 0 && f->target >= 0 && p->source < 0 && !f->menu) {
      int move = announce ? f->move : b->animation;
      if (move < 1) X_NO;
      p->source = f->attacker;
      p->move = move;
      p->target = f->target;
    }
  }
  p->vacantReturn = !p->alive && !p->sprites && !p->entering && f->outcome == BattleOngoing && f->mainFunction == 0x0803e019 && !f->battlers[0].mon.hp;
#define AIM(user, to, kind) ((kind) == 8 ? p->alive & ((user) & 1 ? 5u : 10u) : (kind) == 32 ? p->alive & ~(1u << (user)) : (kind) == 16 ? 1u << (user) : (kind) == 64 ? 0 : (to) >= 0 ? 1u << (to) : 0)
  if (p->source >= 0) {
    BattleMove m;
    xMove(c, &m, x_state.move, 0, 0);
    p->aim = AIM(p->source, p->target, m.target);
  }
  // Until each trainer throws, the sprites are the trainers themselves.
  if (f->mainFunction >= 0x0803af81 && f->mainFunction <= 0x0803b629) {
    p->trainerIntro = true;
    if (f->mainFunction <= 0x0803b25d) p->sprites = 0;
    else if (f->mainFunction < 0x0803b629 || f->battlers[0].controller == 0x08057459) p->sprites &= 10;
  }
  if (f->outcome == BattleWon && (f->opponentB.partySize || f->mainFunction == 0x0803dcd9)) p->sprites &= 5;
  if (f->menu == BattleNoCursor || f->menu == BattleYesNoCursor) return true;
  int id = f->owner;
  if (!(p->controlled & p->alive & 1u << id)) X_NO;
  // What the first of the two was told to do.
  if (id == 2 && !battleSplitSide(f->flags, 0) && byte(c, x_gBattleCommunication) == 5 && p->alive & 1) {
    PairedOrder *o = &p->orders[0];
    int slot = byte(c, battle + x_chosenSlot), to = half(c, battle + 12), next = byte(c, battle + x_switchTo);
    switch (byte(c, x_gChosenActionByBattler)) {
    case 0:
      if (slot < 4 && to < 4 && f->battlers[0].mon.moves[slot].id)
        *o = (PairedOrder){PairedAttack, f->battlers[0].mon.moves[slot].id, slot, to, -1, AIM(0, to, f->battlers[0].mon.moves[slot].target)};
      break;
    case 1: o->kind = PairedItem; break;
    case 2: if (next < BattleSlots && f->parties[0].slots[next].species) { o->kind = PairedSwitch; o->switchSlot = next; } break;
    }
  }
  if (f->menu == BattleActionCursor) return true;
  const BattleMove *m = &f->battlers[id].mon.moves[f->moveSlot];
  if (f->menu == BattleMoveCursor) {
    if (!f->reorder.active) p->preview = AIM(id, -1, m->target);
    return true;
  }
  p->selectable = p->alive & ~(m->target == 2 ? 0 : 1u << id);
  if (!(p->selectable & 1u << f->cursor)) X_NO;
  p->selectedTarget = f->cursor;
  p->preview = 1u << f->cursor;
  return true;
#undef AIM
}
bool expansionPaired(PairedBattleFrame *out) {
  GameReadPort c;
  *out = (PairedBattleFrame){0};
  if (expansionActive() && xPort(&c) && word(&c, x_gBattleTypeFlags) & 1 && xPair(&c, out)) return true;
  *out = (PairedBattleFrame){0};
  return false;
}

// An evolution after the battle. The task is that of Emerald but for its learning of moves, which stays in the game's picture.
static uint8_t x_models[x_speciesCount];
void expansionModel(int species, bool has) { if (species > 0 && species < x_speciesCount) x_models[species] = has; }
bool expansionEvolution(EvolutionState *out) {
  GameReadPort port;
  Core *c = &port;
  if (!xPort(&port) || word(c, x_gMain + 4) != x_CB2_EvolutionSceneUpdate) return false;
  unsigned t = 0, effect = 0;
  for (unsigned a = x_gTasks; a < x_gTasks + 16 * 40; a += 40) {
    if (byte(c, a + 4) != 1) continue;
    if (word(c, a) == x_Task_EvolutionScene) t = a;
    if (word(c, a) == x_Task_UpdateBgPalette) effect = half(c, a + 18);
  }
  if (!t) return false;
  int phase = half(c, t + 8), from = half(c, t + 10), to = half(c, t + 12), slot = half(c, t + 28);
  if (phase < 1 || phase > 19 || (half(c, t + 14) & ~1u) || slot >= BattleSlots || from == to || from <= 0 || to <= 0 || from >= x_speciesCount || to >= x_speciesCount) return false;
  if ((!x_body[from] && !x_models[from]) || (!x_body[to] && !x_models[to])) return false;
  unsigned mon = x_gPlayerParty + x_party * slot, id = word(c, mon) ^ word(c, mon + 4);
  EvolutionState s = {.frame = word(c, x_gMain + 32), .phase = phase, .source = xBody(from), .target = xBody(to), .slot = slot, .level = byte(c, mon + 84),
                      .effect = effect, .held = half(c, x_gMain + 44), .shiny = ((id & 0xffff) ^ id >> 16) < 8};
  xLabel(c, mon + 8, 10, s.nickname, sizeof s.nickname);
  xLabel(c, x_gSpeciesNames + 11 * from, 11, s.before, sizeof s.before);
  xLabel(c, x_gSpeciesNames + 11 * to, 11, s.after, sizeof s.after);
  unsigned first = byte(c, x_gBaseStats + x_info * to + 6), other = byte(c, x_gBaseStats + x_info * to + 7);
  s.element = !first || (first == 4 && other == 16) ? other : first;
  if (s.element == 18) s.element = 14;  // no light of its own for Fairy
  s.cancelled = (phase >= 17 && phase <= 19) || half(c, t + 26) == 1;
  s.transformed = phase >= 9 && !s.cancelled;
  unsigned end = word(c, x_gTextPrinters), step = byte(c, x_gTextPrinters + 28), length = 0;
  while (length < 160 && byte(c, x_gStringVar4 + length) != 0xff) ++length;
  if (phase > 1 && end > x_gStringVar4 && end <= x_gStringVar4 + length + 1) {
    bool active = byte(c, x_gTextPrinters + 27) == 1;
    (void)xPage(c, x_gStringVar4, end, step, s.text, sizeof s.text);
    s.printing = active && step == 0;
    s.waiting = active && step >= 1 && step <= 3;
  }
  if (phase == 16 && s.transformed && !s.waiting && !s.printing) {
    unsigned blend = half(c, x_gPaletteFade + 4);
    if (blend >> 11 == 16 && (blend >> 6 & 31) <= 16) s.fade = blend >> 6 & 31;
  }
  unsigned a = x_gTasks + 40 * byte(c, x_gBattleCommunication + 2);
  if (phase == 8 && half(c, t + 14) & 1 && a < x_gTasks + 640 && byte(c, a + 4) == 1)
    s.canCancel = word(c, a) == x_Task_CycleEvolutionMonSprite_TryEnd || word(c, a) == x_Task_CycleEvolutionMonSprite_UpdateSize;
  *out = s;
  return true;
}

// The picture that the cartridge draws, as 64 x 64 colours of the palette. Front only if `back` is false.
static size_t xUnpack(Core *c, unsigned p, uint8_t *out, size_t room) {
  unsigned head = word(c, p), size = head >> 8;
  if ((head & 0xff) != 0x10 || !size || size > 0x4000) return 0;
  size_t n = 0;
  p += 4;
  while (n < size) {
    unsigned flags = byte(c, p++);
    for (int i = 7; i >= 0 && n < size; --i) {
      if (!(flags >> i & 1)) { unsigned v = byte(c, p++); if (n < room) out[n] = v; ++n; continue; }
      unsigned a = byte(c, p), b = byte(c, p + 1), run = (a >> 4) + 3, far = ((a & 15) << 8 | b) + 1;
      p += 2;
      if (far > n) return 0;
      while (run-- && n < size) { if (n < room) out[n] = n - far < room ? out[n - far] : 0; ++n; }
    }
  }
  return n < room ? n : room;
}
bool expansionPicture(int species, bool back, bool shiny, uint8_t *pixels, uint16_t *colors) {
  GameReadPort port;
  Core *c = &port;
  int id = expansionSpecies(species);
  if (!xPort(&port) || id <= 0 || id >= x_speciesCount) return false;
  unsigned pictures = back ? x_gMonBackPicTable : x_gMonFrontPicTable, palettes = shiny ? x_gMonShinyPaletteTable : x_gMonPaletteTable;
  uint8_t tiles[2048], packed[32];
  if (word(c, pictures + 8 * id) >> 25 != 4 || word(c, palettes + 8 * id) >> 25 != 4) return false;
  if (xUnpack(c, word(c, pictures + 8 * id), tiles, sizeof tiles) < sizeof tiles || xUnpack(c, word(c, palettes + 8 * id), packed, sizeof packed) < sizeof packed) return false;
  for (int y = 0; y < 64; ++y) for (int x = 0; x < 64; ++x) {
    unsigned v = tiles[(y / 8 * 8 + x / 8) * 32 + y % 8 * 4 + x % 8 / 2];
    pixels[64 * y + x] = x & 1 ? v >> 4 : v & 15;
  }
  for (int i = 0; i < 16; ++i) colors[i] = packed[2 * i] | packed[2 * i + 1] << 8;
  return true;
}
