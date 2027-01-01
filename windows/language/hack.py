"""Builds a French text layer for a changed Emerald whose sources are public, on the player's own PC.

  python windows/language/hack.py ROM --hack SOURCES --symbols NM.TXT --english POKEEMERALD --french POKEEMERALD_FRENCH --names CSV --out hack.bin

Only texts that the changed game still shares with Emerald are replaced: their French counterpart is known. Case and line breaks
may differ. What its author wrote stays in English. Names of species, moves, abilities and items that Emerald does not have come
from the tables of PokeAPI (data/v2/csv), which the user supplies. Every English text must equal the bytes of the cartridge.

Format: as french.py writes it, with "SDLANG3" and the CRC-32 of the cartridge in place of the SHA-1 (4 bytes, then 16 zeros).
"""
import argparse, collections, csv, json, pathlib, re, struct, sys, zlib
import numpy as np
from french import BASE, Charmap, texts

# Names of fixed length inside of structures, and tables of names.
FIELDS = {"gItems": 17, "gTrainers": 12, "gPokedexEntries": 13, "gDecorations": 16, "gBattleFrontierTrainers": 8}
TABLES = {"gSpeciesNames": 11, "gMoveNames": 13, "gMoveNamesLong": 17, "gAbilityNames": 13, "gTypeNames": 7, "gTrainerClassNames": 13}
KEEP = {"PC", "CT", "CS", "PV", "PP", "KO", "OK", "TV", "VS", "DS", "II", "III", "IV", "SOS", "ID", "EXP", "AUX", "PSS", "GBA"}
CODE = re.compile(r"\{[^}]*\}")


def plain(text):
    """What makes two texts the same one: letters, digits and placeholders."""
    text = re.sub(r"\\[nlp]", " ", text.rstrip("$"))
    return re.sub(r"[^a-z0-9éèêàçùâîôû{}_♂♀]", "", text.lower().replace("…", "").replace("é", "e"))


def soften(text):
    """POKéMON -> Pokémon, as the changed game writes its own texts."""
    out = []
    for part in re.split(r"(\{[^}]*\}|\\.)", text):
        if part.startswith(("{", "\\")): out.append(part); continue
        part = re.sub(r"[^\W\d_]{2,}", lambda m: m[0][0] + m[0][1:].lower() if m[0].replace("é", "É").isupper() and m[0] not in KEEP else m[0], part)
        out.append(re.sub(r"(?<=-)(En|De|Du|Des|La|Le|Les|Sur|Et|Au|Aux)\b", lambda m: m[0].lower(), part))
    return "".join(out)


def codes(text): return sorted(x for x in CODE.findall(text) if "KUN" not in x)


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("rom", type=pathlib.Path)
    for n in ("hack", "symbols", "english", "french", "names", "out"): a.add_argument("--" + n, type=pathlib.Path, required=True)
    a.add_argument("--extra", type=pathlib.Path, help="own translations: lines of label, tab, French text")
    a.add_argument("--missing", type=pathlib.Path, help="writes the texts that stay in English: file, label, text")
    a.add_argument("-v", action="store_true")
    o = a.parse_args()
    rom = o.rom.read_bytes()
    symbols, sizes = collections.defaultdict(list), {}
    for line in o.symbols.read_text().splitlines():
        p = line.split()
        if len(p) >= 3 and p[0].startswith(("08", "09")):
            x = int(p[0], 16); symbols[p[-1]].append(x)
            if len(p) == 4: sizes[x] = max(sizes.get(x, 0), int(p[1], 16))
    chars, french_chars = Charmap(o.hack / "charmap.txt"), Charmap(o.french / "charmap.txt")
    both = Charmap(o.hack / "charmap.txt"); both.chars = {**french_chars.chars, **chars.chars}
    hn, ht = texts(o.hack); un, ut = texts(o.english); fn, ft = texts(o.french)

    # Pairs of Emerald: by label, by place in a table, and by the text itself.
    label, place, said = {}, {}, collections.defaultdict(collections.Counter)
    names = collections.defaultdict(list)
    for d in fn.values():
        for k, v in d.items(): names[k].append(v)
    for f, d in un.items():
        for k, v in d.items():
            other = fn.get(f, {}).get(k) or (names[k][0] if names[k] else None)
            if other: label[k] = (plain(v), other); said[plain(v)][other] += 1
    for f, lists in ut.items():
        theirs = collections.defaultdict(list)
        for n, e in ft.get(f, []): theirs[n].append(e)
        for n, e in lists:
            if not theirs[n]: continue
            g = theirs[n].pop(0); known = collections.defaultdict(list)
            for k, v in g: known[k].append(v)
            pairs = [(x, y[1]) for x, y in zip(e, g)] if len(e) == len(g) else [(x, known[x[0]].pop(0)) for x in e if known[x[0]]]
            for (k, v), w in pairs: place[n, k] = (plain(v), w); said[plain(v)][w] += 1

    # Places: a JSON list in the English sources, a table in the French ones.
    spoken = fn["src/data/region_map/region_map_entries.h"]
    labels = dict(re.findall(r"\[(MAPSEC_\w+)\]\s*=\s*\{[^}]*?(sMapName_\w+)\s*\}", (o.french / "src/data/region_map/region_map_entries.h").read_text("utf-8")))
    for x in json.loads((o.english / "src/data/region_map/region_map_sections.json").read_text("utf-8"))["map_sections"]:
        if "name" in x and labels.get(x["id"]) in spoken: said[plain(x["name"])][spoken[labels[x["id"]]]] += 1

    def table(name):
        rows = collections.defaultdict(dict)
        with open(o.names / f"{name}_names.csv", encoding="utf-8", newline="") as f:
            for r in csv.reader(f): rows[r[0]][r[1]] = r[2]
        return {plain(r["9"]): r["5"] for r in rows.values() if "9" in r and "5" in r}
    world = {"gSpeciesNames": table("pokemon_species"), "gMoveNames": table("move"), "gAbilityNames": table("ability"), "gItems": table("item")}
    world["gMoveNamesLong"] = world["gMoveNames"]
    count, problems, missing = collections.Counter(), [], []

    def translate(name, key, text):
        want, found = plain(text), None
        if key is None and name in extra:
            if codes(extra[name]) == codes(text): return extra[name] + "$"
            problems.append(f"extra {name}: other placeholders")
        if key is None and name in label and label[name][0] == want: found = label[name][1]
        elif key is not None and (name, key) in place and place[name, key][0] == want: found = place[name, key][1]
        elif want in said and (len(want) > 2): found = said[want].most_common(1)[0][0]
        elif key is None and name.startswith("gText_") and want in world["gMoveNames"]: return world["gMoveNames"][want].replace("'", "’") + "$"
        if found is None: return None
        if codes(found) != codes(text): count["other placeholders"] += 1; return None
        return found if text.isupper() else soften(found)

    def encode(m, text, what):
        try: return m.encode(text)
        except (KeyError, IndexError, ValueError) as e: count["cannot encode"] += 1; problems.append(f"{what}: {e!r}"); return None

    extra = dict(l.split("\t") for l in o.extra.read_text("utf-8").splitlines() if "\t" in l) if o.extra else {}
    writes, moving = [], {}
    for f, d in hn.items():
        for name, text in d.items():
            if not plain(text): continue
            count["texts"] += 1; new = translate(name, None, text)
            if new is None: count["only in English"] += 1; missing.append(f"{f}\t{name}\t{text}"); continue
            old, new = encode(chars, text, name), encode(both, new, name)
            if old is None or new is None or old == new: continue
            at = [x for x in symbols.get(name, []) if rom[x - BASE:x - BASE + len(old)] == old]
            if not at: count["bytes differ"] += 1; problems.append(f"{f} {name}: bytes differ"); continue
            for x in at:
                if len(new) <= len(old): writes.append((x - BASE, new)); count["in place"] += 1
                else: moving[x] = new

    def short(text, room):
        """A name in the room of a table entry, without the end mark."""
        for s in (text, text.replace(" ", ""), re.sub(r"[ \-’']", "", text)):
            if len(s) <= room: return s
        return s[:room - 1] + "."
    for f, lists in ht.items():
        for name, entries in lists:
            for begin in symbols.get(name, []):
                size = sizes.get(begin, 0); at = begin - BASE; end = at + size; stride = None
                if not size: continue
                if name in FIELDS: room = FIELDS[name]; step = 1
                elif name in TABLES: room = step = TABLES[name]
                else: room = None; step = 1
                cursor, taken = at, set()
                for key, text in entries:
                    if not plain(text): continue
                    count["table entries"] += 1
                    old = encode(chars, text, name)
                    if old is None: continue
                    p = rom.find(old, cursor, end)
                    while p >= 0 and ((p - at) % step or p in taken): p = rom.find(old, p + 1, end)
                    if p < 0:
                        p = rom.find(old, at, end)
                        while p >= 0 and ((p - at) % step or p in taken): p = rom.find(old, p + 1, end)
                    if p < 0: count["entry not found"] += 1; continue
                    taken.add(p); cursor = p + len(old)
                    new = world[name].get(plain(text)) if name in world else None
                    if new is not None:
                        fits = room - 1; emerald = place.get((name, key), (None, None))[1]
                        # Emerald's own shorter name where today's is too long.
                        if len(new) > fits and emerald: new = soften(emerald.rstrip("$"))
                        new = short(new.replace("'", "’"), fits) + "$"
                    elif name in ("gTypeNames", "gTrainerClassNames") and (name, key) in place: new = soften(place[name, key][1])
                    else: new = translate(name, key, text)
                    if text == "Fairy$": new = "Fée$"
                    if new is None: count["entry only in English"] += 1; continue
                    new = encode(both, new, f"{name} {text}")
                    if new is None or new == old: continue
                    if len(new) > (room or len(old)): count["entry too long"] += 1; problems.append(f"{name} {text}: too long"); continue
                    writes.append((p, new + bytes(max(0, len(old) - len(new))))); count["entries written"] += 1

    wanted = np.array(sorted(moving), np.uint32); refs = collections.defaultdict(list)
    scripts = [x for n, v in symbols.items() if n.endswith("_MapScripts") for x in v]
    first, last = min(scripts), max(max(scripts), *symbols.get("gFieldEffectScriptPointers", [0]), *symbols.get("gBattleScriptsForMoveEffects", [0]))
    for shift in range(4):
        words = np.frombuffer(rom[shift:shift + (len(rom) - shift) // 4 * 4], "<u4")
        for i in np.nonzero(np.isin(words, wanted))[0]:
            where = int(i) * 4 + shift
            if shift == 0 or first <= where + BASE < last: refs[int(words[i])].append(where)
    free = (len(rom.rstrip(b"\xff")) + 0x1000) & ~0xFFF; pool, used, moves = {}, free, []
    for x, new in sorted(moving.items()):
        if not refs[x]: count["no pointer"] += 1; continue
        if new not in pool: pool[new] = used; writes.append((used, new)); used += len(new)
        for r in refs[x]: writes.append((r, struct.pack("<I", pool[new] + BASE)))
        count["moved"] += 1; moves.append((x, pool[new] + BASE, len(new)))
    if used > len(rom): sys.exit("The French text does not fit")
    blob = bytearray(b"SDLANG3\0" + struct.pack("<I", zlib.crc32(rom)) + bytes(16) + struct.pack("<I", len(writes)))
    for at, b in writes: blob += struct.pack("<II", at, len(b)) + b
    blob += struct.pack("<II", len(moves), free + BASE)
    for m in moves: blob += struct.pack("<III", *m)
    o.out.parent.mkdir(parents=True, exist_ok=True); o.out.write_bytes(blob)
    print(dict(count)); print(f"{len(writes)} writes, {len(blob)} bytes, {(used - free) >> 10} KiB moved")
    if o.v: print("\n".join(problems))
    if o.missing: o.missing.write_text("\n".join(missing) + "\n", "utf-8", newline="\n")


if __name__ == "__main__": main()
