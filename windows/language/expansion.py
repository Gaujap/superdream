"""Writes the table that lets the 3D battles read a game built from pokeemerald-expansion.

  python windows/language/expansion.py ROM --hack SOURCES --symbols NM.TXT --emerald POKEEMERALD --species OUT.species

Everything that differs between the two games is in the result, windows/Emerald/include/ExpansionTable.h: addresses, and the
numbers of species and moves. It holds no text and no data of the cartridge. --species writes the list of models, see
windows/README.md. Lines that a player or a tool has changed in an existing list stay.
"""
import argparse, collections, pathlib, re, zlib

HERE = pathlib.Path(__file__).resolve().parents[1]
DATA = """gBattleTypeFlags gBattleTerrain gBattleControllerExecFlags gBattlersCount gBattlerPartyIndexes gBattlerPositions gBattleMons
gBattlerSpriteIds gCurrentMove gChosenMove gBattleMoveDamage gLastUsedItem gBattlerAttacker gBattlerTarget gAbsentBattlerFlags
gBattlescriptCurrInstr gChosenActionByBattler gChosenMoveByBattler gMoveResultFlags gHitMarker gSideStatuses gStatuses3
gPauseCounterBattle gBattleCommunication gBattleOutcome gBattleWeather gBattleScripting gBattleStruct gBattleResources
gActionSelectionCursor gMoveSelectionCursor gBattleSpritesDataPtr gMoveToLearn gPlayerPartyCount gPlayerParty gEnemyParty
gTrainerBattleOpponent_A gTrainerBattleOpponent_B gPartnerTrainerId gMain gBattleMainFunc gBattlerControllerFuncs
gMultiUsePlayerCursor gTasks gSprites gTextPrinters gDisplayedStringBattle gIsCriticalHit gTrainers gTrainerClassNames gSpeciesNames
gMoveNamesLong gMoveNames gAbilityNames gBattleMoves gBaseStats gExperienceTables gSpeciesToNationalPokedexNum gMonFrontPicTable
gMonFrontPicTableFemale gMonBackPicTable gMonPaletteTable gMonPaletteTableFemale gMonShinyPaletteTable gMonShinyPaletteTableFemale
gMonFrontPicCoords gStringVar4 gPaletteFade""".split()
CODE = ["BattleMainCB2", "CB2_EvolutionSceneUpdate", "Task_EvolutionScene", "Task_UpdateBgPalette", "Task_CycleEvolutionMonSprite_TryEnd",
        "Task_CycleEvolutionMonSprite_UpdateSize"]
SCRIPTS = """BattleScript_BallThrow BattleScript_BallThrowByWally BattleScript_SafariBallThrow BattleScript_SuccessBallThrow
BattleScript_TryNicknameCaughtMon BattleScript_GiveCaughtMonEnd BattleScript_SuccessBallThrowEnd BattleScript_WallyBallThrow
BattleScript_ShakeBallThrow BattleScript_TrainerBallBlock""".split()
# Main functions: the one of Emerald that says the same to the scene. A name alone keeps its meaning.
MAIN = {n: n for n in """BattleIntroDrawPartySummaryScreens BattleIntroPrintTrainerWantsToBattle BattleIntroPrintWildMonAttacked
BattleIntroPrintOpponentSendsOut BattleIntroOpponent2SendsOutMonAnimation BattleIntroOpponent1SendsOutMonAnimation
BattleIntroRecordMonsToDex BattleIntroPrintPlayerSendsOut BattleIntroPlayer2SendsOutMonAnimation
BattleIntroPlayer1SendsOutMonAnimation TryDoEventsBeforeFirstTurn HandleEndTurn_ContinueBattle BattleTurnPassed
HandleTurnActionSelectionState SetActionsAndBattlersTurnOrder CheckFocusPunch_ClearVarsBeforeTurnStarts RunTurnActionsFunctions
HandleEndTurn_BattleWon HandleEndTurn_BattleLost HandleEndTurn_RanFromBattle HandleEndTurn_MonFled HandleEndTurn_FinishBattle
FreeResetData_ReturnToOvOrDoEvolutions TryEvolvePokemon ReturnFromBattleToOverworld RunBattleScriptCommands_PopCallbacksStack
RunBattleScriptCommands""".split()}
MAIN["DoBattleIntro"] = "BattleIntroDrawPartySummaryScreens"  # one function with a counter here, see intro() in ExpansionBattle.h
MAIN |= {n: "CheckFocusPunch_ClearVarsBeforeTurnStarts" for n in ("CheckMegaEvolutionBeforeTurn", "TryChangeTurnOrder", "CheckQuickClaw_CustapBerryActivation")}
# Controller functions by what they wait for. K: commands that may own them.
CONTROL = {
    "idle": "BattleControllerDummy OpponentDummy PlayerPartnerDummy",
    "dispatch": "PlayerBufferRunCommand OpponentBufferRunCommand PlayerPartnerBufferRunCommand",
    "print": "CompleteOnInactiveTextPrinter CompleteOnInactiveTextPrinter2",
    "action": "HandleInputChooseAction", "move": "HandleInputChooseMove", "swap": "HandleMoveSwitching",
    "target": "HandleInputChooseTarget", "spread": "HandleInputShowTargets HandleInputShowEntireFieldTargets",
    "yesno": "PlayerHandleYesNoInput",
    "busy": """CompleteOnBankSpritePosX_0 SetBattleEndCallbacks CompleteOnBattlerSpriteCallbackDummy CompleteOnBankSpriteCallbackDummy2
      FreeTrainerSpriteAfterSlide Intro_DelayAndEnd Intro_WaitForShinyAnimAndHealthbox Intro_TryShinyAnimShowHealthbox Intro_WaitForHealthbox
      Intro_ShowHealthbox SwitchIn_CleanShinyAnimShowSubstitute SwitchIn_HandleSoundAndEnd SwitchIn_TryShinyAnimShowHealthbox
      SwitchIn_ShowSubstitute SwitchIn_ShowHealthbox SwitchIn_TryShinyAnim SwitchIn_WaitAndEnd TryShinyAnimAfterMonAnim
      WaitForMonAnimAfterLoad CompleteOnHealthbarDone FreeMonSpriteAfterFaintAnim HideHealthboxAfterMonFaint
      FreeMonSpriteAfterSwitchOutAnim DoSwitchOutAnimation CompleteOnSpecialAnimDone DoHitAnimBlinkSpriteEffect
      CompleteOnFinishedStatusAnimation CompleteOnFinishedBattleAnimation PlayerDoMoveAnimation OpponentDoMoveAnimation
      PlayerPartnerDoMoveAnimation OpenBagAndChooseItem CompleteWhenChoseItem
      OpenPartyMenuToChooseMon WaitForMonSelection HandleChooseActionAfterDma3 HandleChooseMoveAfterDma3 EndDrawPartyStatusSummary""",
}
# The move of Emerald whose scene suits a later move best. All others follow their type, see generic().
LIKE = """ROOST:RECOVER WAKE_UP_SLAP:SMELLINGSALT HAMMER_ARM:DYNAMIC_PUNCH GYRO_BALL:RAPID_SPIN HEALING_WISH:WISH BRINE:WATER_GUN FEINT:QUICK_ATTACK
PLUCK:PECK TAILWIND:WHIRLWIND U_TURN:FURY_CUTTER CLOSE_COMBAT:SUPERPOWER PAYBACK:FEINT_ATTACK ASSURANCE:FEINT_ATTACK FLING:KNOCK_OFF
TRUMP_CARD:SWIFT WRING_OUT:BIND PUNISHMENT:FEINT_ATTACK LAST_RESORT:GIGA_IMPACT WORRY_SEED:LEECH_SEED SUCKER_PUNCH:FEINT_ATTACK
TOXIC_SPIKES:SPIKES AQUA_RING:WATER_SPORT MAGNET_RISE:CHARGE FLARE_BLITZ:FLAME_WHEEL FORCE_PALM:DYNAMIC_PUNCH AURA_SPHERE:MIST_BALL
ROCK_POLISH:HARDEN POISON_JAB:POISON_TAIL DARK_PULSE:SHADOW_BALL NIGHT_SLASH:SLASH AQUA_TAIL:CRABHAMMER SEED_BOMB:BULLET_SEED
AIR_SLASH:AIR_CUTTER X_SCISSOR:CROSS_CHOP BUG_BUZZ:SIGNAL_BEAM DRAGON_PULSE:DRAGON_BREATH DRAGON_RUSH:TAKE_DOWN POWER_GEM:ANCIENT_POWER
DRAIN_PUNCH:MACH_PUNCH VACUUM_WAVE:SWIFT FOCUS_BLAST:LUSTER_PURGE ENERGY_BALL:SHADOW_BALL BRAVE_BIRD:SKY_ATTACK EARTH_POWER:EARTHQUAKE
SWITCHEROO:TRICK GIGA_IMPACT:DOUBLE_EDGE NASTY_PLOT:CALM_MIND BULLET_PUNCH:MACH_PUNCH AVALANCHE:ICE_BALL ICE_SHARD:ICICLE_SPEAR
SHADOW_CLAW:CRUSH_CLAW THUNDER_FANG:SPARK ICE_FANG:CRUNCH FIRE_FANG:CRUNCH SHADOW_SNEAK:SHADOW_PUNCH MUD_BOMB:MUD_SHOT PSYCHO_CUT:SLASH
ZEN_HEADBUTT:HEADBUTT MIRROR_SHOT:AURORA_BEAM FLASH_CANNON:HYPER_BEAM ROCK_CLIMB:STRENGTH DEFOG:WHIRLWIND DRACO_METEOR:DOOM_DESIRE
DISCHARGE:SHOCK_WAVE LAVA_PLUME:ERUPTION LEAF_STORM:RAZOR_LEAF POWER_WHIP:VINE_WHIP ROCK_WRECKER:ROCK_THROW CROSS_POISON:CROSS_CHOP
GUNK_SHOT:SLUDGE_BOMB IRON_HEAD:HEADBUTT MAGNET_BOMB:BARRAGE STONE_EDGE:ROCK_SLIDE CAPTIVATE:CHARM STEALTH_ROCK:SPIKES GRASS_KNOT:VINE_WHIP
CHATTER:HYPER_VOICE JUDGMENT:HYPER_BEAM BUG_BITE:BITE CHARGE_BEAM:THUNDERBOLT WOOD_HAMMER:SLAM AQUA_JET:WATERFALL ATTACK_ORDER:PIN_MISSILE
DEFEND_ORDER:IRON_DEFENSE HEAL_ORDER:RECOVER HEAD_SMASH:DOUBLE_EDGE DOUBLE_HIT:DOUBLE_SLAP ROAR_OF_TIME:HYPER_BEAM SPACIAL_REND:AEROBLAST
MAGMA_STORM:FIRE_SPIN DARK_VOID:HYPNOSIS SEED_FLARE:SOLAR_BEAM OMINOUS_WIND:SILVER_WIND SHADOW_FORCE:SHADOW_PUNCH HONE_CLAWS:SHARPEN
PSYSHOCK:PSYBEAM VENOSHOCK:SLUDGE AUTOTOMIZE:AGILITY RAGE_POWDER:STUN_SPORE SMACK_DOWN:ROCK_THROW STORM_THROW:VITAL_THROW
FLAME_BURST:FIRE_BLAST SLUDGE_WAVE:MUDDY_WATER QUIVER_DANCE:DRAGON_DANCE HEAVY_SLAM:BODY_SLAM ELECTRO_BALL:ZAP_CANNON SOAK:WATER_GUN
FLAME_CHARGE:FLAME_WHEEL COIL:BULK_UP LOW_SWEEP:LOW_KICK ACID_SPRAY:ACID FOUL_PLAY:FEINT_ATTACK ROUND:UPROAR ECHOED_VOICE:HYPER_VOICE
CHIP_AWAY:POUND CLEAR_SMOG:SMOG STORED_POWER:EXTRASENSORY SCALD:HYDRO_PUMP SHELL_SMASH:SWORDS_DANCE HEAL_PULSE:RECOVER HEX:NIGHT_SHADE
SHIFT_GEAR:AGILITY CIRCLE_THROW:VITAL_THROW INCINERATE:FLAMETHROWER ACROBATICS:AERIAL_ACE RETALIATE:REVENGE INFERNO:FIRE_BLAST
WATER_PLEDGE:WATER_SPOUT FIRE_PLEDGE:FIRE_BLAST GRASS_PLEDGE:FRENZY_PLANT VOLT_SWITCH:THUNDERBOLT STRUGGLE_BUG:SILVER_WIND
BULLDOZE:MAGNITUDE FROST_BREATH:ICY_WIND DRAGON_TAIL:IRON_TAIL ELECTROWEB:SHOCK_WAVE WILD_CHARGE:VOLT_TACKLE DRILL_RUN:DRILL_PECK
DUAL_CHOP:DRAGON_CLAW HORN_LEECH:MEGAHORN SACRED_SWORD:SLASH RAZOR_SHELL:CRABHAMMER HEAT_CRASH:BODY_SLAM LEAF_TORNADO:TWISTER
STEAMROLLER:ROLLOUT NIGHT_DAZE:NIGHT_SHADE PSYSTRIKE:PSYCHO_BOOST TAIL_SLAP:SLAM HURRICANE:TWISTER HEAD_CHARGE:TAKE_DOWN
GEAR_GRIND:RAPID_SPIN SEARING_SHOT:OVERHEAT TECHNO_BLAST:HYPER_BEAM RELIC_SONG:HYPER_VOICE SECRET_SWORD:SLASH GLACIATE:BLIZZARD
BOLT_STRIKE:VOLT_TACKLE BLUE_FLARE:BLAST_BURN FIERY_DANCE:FIRE_SPIN FREEZE_SHOCK:ICE_BEAM ICE_BURN:BLIZZARD SNARL:UPROAR
ICICLE_CRASH:ICICLE_SPEAR V_CREATE:BLAST_BURN FUSION_FLARE:OVERHEAT FUSION_BOLT:THUNDER FLYING_PRESS:SKY_ATTACK STICKY_WEB:SPIDER_WEB
FELL_STINGER:POISON_STING PHANTOM_FORCE:SHADOW_PUNCH PARABOLIC_CHARGE:GIGA_DRAIN PETAL_BLIZZARD:PETAL_DANCE FREEZE_DRY:ICE_BEAM
DISARMING_VOICE:HYPER_VOICE PARTING_SHOT:SCREECH DRAINING_KISS:MEGA_DRAIN PLAY_ROUGH:COVET FAIRY_WIND:SILVER_WIND MOONBLAST:WEATHER_BALL
BOOMBURST:HYPER_VOICE KINGS_SHIELD:PROTECT SPIKY_SHIELD:PROTECT BANEFUL_BUNKER:PROTECT OBSTRUCT:PROTECT MAT_BLOCK:PROTECT WIDE_GUARD:PROTECT
QUICK_GUARD:PROTECT CRAFTY_SHIELD:PROTECT DIAMOND_STORM:ROCK_SLIDE STEAM_ERUPTION:HYDRO_CANNON HYPERSPACE_HOLE:PSYCHO_BOOST
WATER_SHURIKEN:WATER_PULSE MYSTICAL_FIRE:FLAMETHROWER BABY_DOLL_EYES:CHARM GEOMANCY:INGRAIN DAZZLING_GLEAM:LUSTER_PURGE NUZZLE:SPARK
HOLD_BACK:FALSE_SWIPE INFESTATION:LEECH_LIFE POWER_UP_PUNCH:COMET_PUNCH OBLIVION_WING:GIGA_DRAIN THOUSAND_ARROWS:PIN_MISSILE
THOUSAND_WAVES:EARTHQUAKE LANDS_WRATH:EARTHQUAKE LIGHT_OF_RUIN:LUSTER_PURGE ORIGIN_PULSE:WATER_SPOUT PRECIPICE_BLADES:FISSURE
DRAGON_ASCENT:SKY_ATTACK HYPERSPACE_FURY:FEINT_ATTACK SHORE_UP:RECOVER FIRST_IMPRESSION:QUICK_ATTACK SPIRIT_SHACKLE:SHADOW_PUNCH
DARKEST_LARIAT:CROSS_CHOP SPARKLING_ARIA:BUBBLE_BEAM ICE_HAMMER:ICE_PUNCH FLORAL_HEALING:AROMATHERAPY HIGH_HORSEPOWER:STOMP
STRENGTH_SAP:ABSORB SOLAR_BLADE:LEAF_BLADE LEAFAGE:RAZOR_LEAF THROAT_CHOP:KARATE_CHOP POLLEN_PUFF:BARRAGE ANCHOR_SHOT:METEOR_MASH
LUNGE:TACKLE FIRE_LASH:VINE_WHIP POWER_TRIP:FEINT_ATTACK BURN_UP:OVERHEAT SMART_STRIKE:HORN_ATTACK REVELATION_DANCE:HIDDEN_POWER
CORE_ENFORCER:DRAGON_BREATH TROP_KICK:ROLLING_KICK BEAK_BLAST:DRILL_PECK CLANGING_SCALES:HYPER_VOICE DRAGON_HAMMER:SLAM
BRUTAL_SWING:SLAM AURORA_VEIL:LIGHT_SCREEN SHELL_TRAP:ERUPTION FLEUR_CANNON:SOLAR_BEAM PSYCHIC_FANGS:CRUNCH STOMPING_TANTRUM:STOMP
SHADOW_BONE:BONE_CLUB ACCELEROCK:QUICK_ATTACK LIQUIDATION:WATERFALL PRISMATIC_LASER:HYPER_BEAM SPECTRAL_THIEF:SHADOW_PUNCH
SUNSTEEL_STRIKE:METEOR_MASH MOONGEIST_BEAM:AURORA_BEAM ZING_ZAP:SPARK NATURES_MADNESS:SUPER_FANG MULTI_ATTACK:CRUSH_CLAW
MIND_BLOWN:EXPLOSION PLASMA_FISTS:THUNDER_PUNCH PHOTON_GEYSER:PSYCHO_BOOST DOUBLE_IRON_BASH:METEOR_MASH DYNAMAX_CANNON:HYPER_BEAM
SNIPE_SHOT:WATER_GUN JAW_LOCK:CRUNCH NO_RETREAT:BULK_UP DRAGON_DARTS:TWISTER BOLT_BEAK:DRILL_PECK FISHIOUS_REND:CRUNCH BODY_PRESS:BODY_SLAM
DRUM_BEATING:FRENZY_PLANT SNAP_TRAP:CLAMP PYRO_BALL:BLAZE_KICK BEHEMOTH_BLADE:SLASH BEHEMOTH_BASH:STEEL_WING AURA_WHEEL:SPARK
BREAKING_SWIPE:IRON_TAIL BRANCH_POKE:POUND OVERDRIVE:SHOCK_WAVE APPLE_ACID:ACID GRAV_APPLE:EGG_BOMB SPIRIT_BREAK:BRICK_BREAK
STRANGE_STEAM:SMOG LIFE_DEW:WATER_SPORT FALSE_SURRENDER:FEINT_ATTACK METEOR_ASSAULT:SUPERPOWER ETERNABEAM:HYPER_BEAM STEEL_BEAM:HYPER_BEAM
EXPANDING_FORCE:PSYCHIC STEEL_ROLLER:ROLLOUT SCALE_SHOT:PIN_MISSILE METEOR_BEAM:ANCIENT_POWER SHELL_SIDE_ARM:SLUDGE_BOMB
MISTY_EXPLOSION:EXPLOSION GRASSY_GLIDE:QUICK_ATTACK RISING_VOLTAGE:THUNDER TERRAIN_PULSE:WATER_PULSE SKITTER_SMACK:SCRATCH
BURNING_JEALOUSY:HEAT_WAVE LASH_OUT:THRASH POLTERGEIST:SHADOW_BALL COACHING:HELPING_HAND FLIP_TURN:WATERFALL TRIPLE_AXEL:TRIPLE_KICK
DUAL_WINGBEAT:WING_ATTACK SCORCHING_SANDS:SAND_TOMB JUNGLE_HEALING:AROMATHERAPY WICKED_BLOW:FOCUS_PUNCH SURGING_STRIKES:COMET_PUNCH
THUNDER_CAGE:THUNDER DRAGON_ENERGY:DRAGON_BREATH FREEZING_GLARE:PSYBEAM FIERY_WRATH:HEAT_WAVE THUNDEROUS_KICK:HI_JUMP_KICK
GLACIAL_LANCE:ICICLE_SPEAR ASTRAL_BARRAGE:SHADOW_BALL EERIE_SPELL:PSYCHIC SKY_DROP:SKY_ATTACK HEART_STAMP:STOMP FLOATY_FALL:BOUNCE
SPLISHY_SPLASH:SURF BOUNCY_BUBBLE:BUBBLE_BEAM BUZZY_BUZZ:THUNDERBOLT SIZZLY_SLIDE:FLAME_WHEEL GLITZY_GLOW:PSYCHIC BADDY_BAD:SHADOW_BALL
SAPPY_SEED:BULLET_SEED FREEZY_FROST:BLIZZARD SPARKLY_SWIRL:SILVER_WIND VEEVEE_VOLLEY:SWIFT PIKA_PAPOW:THUNDER ZIPPY_ZAP:VOLT_TACKLE"""
# physical, special, status
TYPE = {"NORMAL": "TACKLE HYPER_VOICE FOCUS_ENERGY", "FIGHTING": "BRICK_BREAK MIST_BALL BULK_UP", "FLYING": "WING_ATTACK AIR_CUTTER AGILITY",
        "POISON": "POISON_TAIL SLUDGE_BOMB POISON_GAS", "GROUND": "EARTHQUAKE MUD_SHOT SAND_ATTACK", "ROCK": "ROCK_SLIDE ANCIENT_POWER HARDEN",
        "BUG": "FURY_CUTTER SIGNAL_BEAM STRING_SHOT", "GHOST": "SHADOW_PUNCH SHADOW_BALL CONFUSE_RAY", "STEEL": "IRON_TAIL SWIFT IRON_DEFENSE",
        "FIRE": "FLAME_WHEEL FLAMETHROWER WILL_O_WISP", "WATER": "WATERFALL WATER_GUN WATER_SPORT", "GRASS": "LEAF_BLADE MAGICAL_LEAF GROWTH",
        "ELECTRIC": "SPARK THUNDERBOLT CHARGE", "PSYCHIC": "EXTRASENSORY PSYCHIC CALM_MIND", "ICE": "ICE_PUNCH ICE_BEAM MIST",
        "DRAGON": "DRAGON_CLAW DRAGON_BREATH DRAGON_DANCE", "DARK": "FEINT_ATTACK SHADOW_BALL TAUNT", "FAIRY": "COVET SWIFT CHARM"}


def constants(root, name, prefix):
    out = {}
    for line in (root / f"include/constants/{name}.h").read_text("utf-8").splitlines():
        m = re.match(r"#define (" + prefix + r"\w+|[A-Z]+_START)\s+([^/]+?)\s*(//.*)?$", line)
        if not m: continue
        text = re.sub(r"[A-Z_]\w*", lambda k: str(out.get(k[0], k[0])), m[2])
        if re.fullmatch(r"[\d\sxa-fA-F+()-]+", text): out[m[1]] = eval(text)
    return out


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("rom", type=pathlib.Path)
    for n in ("hack", "symbols", "emerald", "species"): a.add_argument("--" + n, type=pathlib.Path, required=True)
    a.add_argument("--emerald-symbols", type=pathlib.Path, required=True)
    o = a.parse_args()
    rom = o.rom.read_bytes(); hack = collections.defaultdict(list); emerald = collections.defaultdict(list); size = {}
    for line in o.symbols.read_text("utf-8", "replace").splitlines():
        p = line.split()
        if p and p[0][:2] in ("02", "03", "08", "09"):
            hack[p[-1]].append(int(p[0], 16))
            if len(p) == 4: size[int(p[0], 16)] = int(p[1], 16)
    for line in o.emerald_symbols.read_text("utf-8", "replace").splitlines():
        p = line.split()
        if len(p) > 3 and p[0][:2] == "08": emerald[p[3]].append(int(p[0], 16))
    lines, missing = [], []
    def put(name, value): lines.append(f"  x_{name} = 0x{value:08x}u,")
    for n in DATA:
        if n in hack: put(n, hack[n][0])
        else: missing.append(n); put(n, 0)
    for n in CODE + SCRIPTS:
        if n not in hack: missing.append(n); put(n, 0)
        else: put(n, hack[n][0] | (n in CODE))
    mains = [(hack[n][0] | 1, emerald[m][0] | 1) for n, m in MAIN.items() if n in hack]
    missing += [n for n in MAIN if n not in hack and not n.startswith("BattleIntro")]
    controls = []
    for kind, names in CONTROL.items():
        for n in names.split():
            if n not in hack: missing.append(n); continue
            # Each controller is one source file. Others, such as the link and recorded ones, share the names.
            for side, anchor in enumerate(("PlayerBufferRunCommand", "OpponentBufferRunCommand", "PlayerPartnerBufferRunCommand")):
                at = hack[anchor][0]; near = [x for x in hack[n] if abs(x - at) < 0x8000]
                anchors = [hack[k][0] for k in hack if k.endswith("BufferRunCommand")]
                near = [x for x in near if min(anchors, key=lambda k: (k > x, abs(k - x))) == at or n in ("BattleControllerDummy", "OpponentDummy", "PlayerPartnerDummy")]
                for x in near[:1]: controls.append((x | 1, kind, side, n))
    # Moves
    hm, em = constants(o.hack, "moves", "MOVE_"), constants(o.emerald, "moves", "MOVE_")
    em |= {"MOVE_FEINT_ATTACK": 185, "MOVE_SMELLINGSALT": 265, "MOVE_HI_JUMP_KICK": 136}
    like = dict(x.split(":") for x in LIKE.split()); source = (o.hack / "src/data/battle_moves.h").read_text("utf-8")
    alias = [0] * (max(hm.values()) + 1)
    for m in re.finditer(r"\[(MOVE_\w+)\]\s*=\s*\{(.*?)\n    \}", source, re.S):
        i = hm[m[1]]
        if i <= 354: alias[i] = i; continue
        kind = re.search(r"\.type\s*=\s*TYPE_(\w+)", m[2])[1]; split = re.search(r"\.split\s*=\s*SPLIT_(\w+)", m[2])[1]
        want = like.get(m[1][5:]) or TYPE.get(kind, TYPE["NORMAL"]).split()[("PHYSICAL", "SPECIAL", "STATUS").index(split)]
        want = like.get(want, want)
        alias[i] = em.get("MOVE_" + want) or hm.get("MOVE_" + want, 0)
        if not 0 < alias[i] <= 354: missing.append(f"{m[1]} -> {want}"); alias[i] = 33
    # Species
    hs, es = constants(o.hack, "species", "SPECIES_"), constants(o.emerald, "species", "SPECIES_")
    count = size[hack["gSpeciesNames"][0]] // 11; names = {}
    for k, v in hs.items():
        if 0 < v < count and v not in names and k.startswith("SPECIES_"): names[v] = k[8:]
    table = hack["gSpeciesToNationalPokedexNum"][0] - 0x8000000
    national = lambda i: int.from_bytes(rom[table + 2 * (i - 1):table + 2 * i], "little")
    first = {}
    for i in sorted(names): first.setdefault(national(i), names[i])
    body = [0] * count
    for i, n in names.items():
        # The body of Emerald under this number is the fast one.
        k = {"DEOXYS": 0, "DEOXYS_SPEED": 410}.get(n, es.get("SPECIES_" + n, 0))
        if 0 < k < 412: body[i] = k
        elif n.startswith("UNOWN_"): body[i] = 201
        elif n in ("CASTFORM_SUNNY", "CASTFORM_RAINY", "CASTFORM_SNOWY"): body[i] = 385
    o.species.parent.mkdir(parents=True, exist_ok=True)
    old = {}
    if o.species.exists():
        for l in o.species.read_text("utf-8").splitlines():
            p = l.split("\t")
            if p[0].isdigit() and len(p) > 3 and p[3]: old[int(p[0])] = p[3:]
    rows = ["# species<TAB>national number<TAB>name<TAB>folder below dex<TAB>folder for rare colours. An empty or missing folder: its picture."]
    for i in sorted(names):
        if body[i]: continue
        known = old.get(i)
        if not known:
            m = re.fullmatch(r"DEOXYS(?:_(ATTACK|DEFENSE))?", names[i]); form = (m and m[1] or "normal").lower()
            known = ["410-" + form, f"410-{form}-shiny"] if m else [""]
        rows.append("\t".join([str(i), str(national(i)), names[i].lower(), *known]))
    o.species.write_text("\n".join(rows) + "\n", "utf-8", newline="\n")

    def array(kind, name, values, wide=24):
        rows = [", ".join(map(str, values[i:i + wide])) for i in range(0, len(values), wide)]
        return f"static const {kind} {name}[{len(values)}] = {{\n  " + ",\n  ".join(rows) + "};\n"
    kinds = list(CONTROL)
    text = ("// Made by windows/language/expansion.py from the public sources of the game. Addresses and numbers only.\n#pragma once\n#include <stdint.h>\n"
            f"enum {{ x_crc = 0x{zlib.crc32(rom):08x}u }};\nenum {{\n" + "\n".join(lines) + "\n};\n"
            f"enum {{ x_speciesCount = {count}, x_moveCount = {len(alias)}, x_sunnyCastform = {hs.get('SPECIES_CASTFORM_SUNNY', 0)} }};\nenum {{ " + ", ".join("x_" + k for k in kinds) + " };\n"
            "typedef struct { uint32_t here, emerald; } XMain;\nstatic const XMain x_mains[] = {\n" + "".join(f"  {{0x{x:08x}, 0x{y:08x}}},\n" for x, y in sorted(mains)) + "};\n"
            "// side: 0 the player, 1 the opponent, 2 a partner\ntypedef struct { uint32_t here; uint8_t kind, side; } XControl;\nstatic const XControl x_controls[] = {\n"
            + "".join(f"  {{0x{x:08x}, x_{k}, {s}}},  // {n}\n" for x, k, s, n in sorted(controls)) + "};\n"
            + "// The number in Emerald, or 0.\n" + array("uint16_t", "x_body", body) + "// The move of Emerald whose scene is played.\n" + array("uint16_t", "x_alias", alias))
    (HERE / "Emerald/include/ExpansionTable.h").write_text(text, "utf-8", newline="\n")
    print(len(mains), "main functions,", len(controls), "controller functions,", sum(1 for b in body if b), "species of Emerald,", len(rows) - 1, "others")
    if missing: print("missing:", *missing)


if __name__ == "__main__": main()
