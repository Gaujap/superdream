"""Builds a French text layer for the English Emerald cartridge, on the player's own PC.

  python windows/language/french.py ROM --english POKEEMERALD --french POKEEMERALD_FRENCH --symbols POKEEMERALD.SYM --out french.bin

The text comes from two source checkouts that the user supplies. Nothing of it is part of this repository. Each English text is
encoded again and must equal the bytes of the cartridge before it is replaced, so a wrong match is impossible. Text that is
longer in French moves to the unused end of the cartridge space and every pointer to it is changed. Code and data keep their
addresses. The result is a list of writes that the host applies to the cartridge in memory. The file of the game is never changed.

Format: "SDLANG2\\0", sha1 of the cartridge (20 bytes), u32 count, then count times u32 offset, u32 length, bytes. After that
u32 count and u32 start of the moved texts that the 3D interface reads by address, then u32 from, u32 to, u32 length each.
"""
import argparse, bisect, collections, hashlib, json, os, pathlib, re, struct, sys
import numpy as np

SHA1 = "f3ae088181bf583e55daf962a92bb46f4f1d07b7"
BASE = 0x08000000


class Charmap:
    def __init__(self, path):
        self.chars, self.names, self.escapes = {}, {}, {}
        for line in path.read_text("utf-8").splitlines():
            line = line.split("@")[0] if not line.lstrip().startswith("'@'") else line
            if m := re.match(r"\s*'(\\?.)'\s*=\s*((?:[0-9A-Fa-f]{2}\s*)+)", line):
                key, value = m[1], bytes.fromhex(m[2])
                if len(key) == 2 and key[0] == "\\" and key[1] in "lpn": self.escapes[key[1]] = value
                else: self.chars[key[-1]] = value
            elif m := re.match(r"\s*([A-Za-z_]\w*)\s*=\s*((?:[0-9A-Fa-f]{2}\s*)+)", line): self.names[m[1]] = bytes.fromhex(m[2])

    def encode(self, text):
        out, i = bytearray(), 0
        while i < len(text):
            c = text[i]
            if c == "\\":
                e = text[i + 1]
                out += self.escapes[e] if e in self.escapes else self.chars[e]
                i += 2
            elif c == "{":
                end = text.index("}", i)
                for word in text[i + 1:end].split():
                    if word in self.names: out += self.names[word]
                    elif re.fullmatch(r"0x[0-9A-Fa-f]+", word): out += int(word, 16).to_bytes(max(1, (len(word) - 1) // 2), "little")
                    elif word.isdigit(): out.append(int(word))
                    else: raise KeyError(word)
                i = end + 1
            else:
                out += self.chars[c]
                i += 1
        return bytes(out)


STRING = re.compile(r'"((?:[^"\\]|\\.)*)"')
# One text: _("..." "...") in C. Comments were removed.
TEXT = re.compile(r'\b_+\(\s*((?:"(?:[^"\\]|\\.)*"\s*)+)\)')


def uncomment(text):
    return re.sub(r'"(?:[^"\\\n]|\\.)*"|//[^\n]*|/\*.*?\*/', lambda m: m[0] if m[0][0] == '"' else " ", text, flags=re.S)


def texts(root):
    """{file: {label: text}} of named texts, and {file: [(declaration, [(slot, text)])]} of tables."""
    named, tables = {}, {}
    for top in ("data", "src", "include"):
        for path in sorted((root / top).rglob("*")):
            rel = path.relative_to(root).as_posix()
            if path.suffix in (".inc", ".s"):
                label, found = None, {}
                for line in path.read_text("utf-8").splitlines():
                    if m := re.match(r"(\w+)::?", line): label = m[1]; continue
                    if m := re.match(r'\s*\.string\s+"((?:[^"\\]|\\.)*)"', line):
                        if label: found[label] = found.get(label, "") + m[1]
                    elif line.strip() and not line.lstrip().startswith(("@", "#", ".align")): label = None
                if found: named[rel] = found
            elif path.suffix in (".c", ".h"):
                # Keyboards: the program knows only its own order of the keys.
                if path.name in ("text_input_strings.c", "naming_screen.c"): continue
                text = uncomment(path.read_text("utf-8"))
                if "_(" not in text: continue
                found, lists = {}, []
                # Top level declarations: up to the ";" outside of braces.
                start = depth = 0
                for m in re.finditer(r'"(?:[^"\\\n]|\\.)*"|[{};]', text):
                    if m[0] == "{": depth += 1
                    elif m[0] == "}": depth -= 1
                    elif m[0] == ";" and depth == 0:
                        part, start = text[start:m.start()], m.end()
                        if "_(" not in part or "=" not in part: continue
                        head, body = part.split("=", 1)
                        names = re.findall(r"(\w+)\s*(?:\[[^\]]*\]\s*)+\s*$|(\w+)\s*$", head)
                        if not names: continue
                        name = names[-1][0] or names[-1][1]
                        entries = [(slot(body, x.start()), "".join(STRING.findall(x[1]))) for x in TEXT.finditer(body)]
                        if not entries: continue
                        if "{" not in body.split("_(")[0]: found[name] = entries[0][1] + "$"
                        else: lists.append((name, [(k, v + "$") for k, v in entries]))
                if found: named[rel] = found
                if lists: tables[rel] = lists
    return named, tables


def slot(body, at):
    """The innermost [NAME] designators before a table entry, so that both languages are matched by meaning."""
    line = body[max(0, at - 4000):at]
    keys = re.findall(r"\[\s*([A-Za-z_]\w*(?:\s*[-+]\s*\w+)?)\s*\]\s*=", line)
    field = re.search(r"\.(\w+)\s*=\s*\{?\s*$", line)
    return (keys[-1] if keys else "", field[1] if field else "")


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("rom", type=pathlib.Path); a.add_argument("--english", type=pathlib.Path, required=True)
    a.add_argument("--french", type=pathlib.Path, required=True); a.add_argument("--symbols", type=pathlib.Path, required=True)
    a.add_argument("--keep", type=pathlib.Path, help="sources whose literal addresses must keep their text in place")
    a.add_argument("--interface", type=pathlib.Path, help="interface.tsv; written beside --out with the names of the moves added")
    a.add_argument("--out", type=pathlib.Path, required=True); a.add_argument("-v", action="store_true")
    o = a.parse_args()
    rom = o.rom.read_bytes()
    if hashlib.sha1(rom).hexdigest() != SHA1: sys.exit("This is not the English Emerald cartridge that the 3D graphics need.")
    symbols, sizes = collections.defaultdict(list), {}
    for line in o.symbols.read_text().splitlines():
        p = line.split()
        if len(p) >= 4 and p[0].startswith("08"):
            symbols[p[3]].append(int(p[0], 16)); sizes[int(p[0], 16)] = max(sizes.get(int(p[0], 16), 0), int(p[2], 16))
    starts = sorted({x for v in symbols.values() for x in v})
    fixed = set()
    if o.keep:
        for f in o.keep.rglob("*"):
            if f.suffix in (".c", ".h", ".swift"):
                fixed |= {int(x.replace("_", ""), 16) for x in re.findall(r"0x(08[0-9a-fA-F_]{6,7})\b", f.read_text("utf-8"))}
    fixed = sorted(fixed)
    us, fr = Charmap(o.english / "charmap.txt"), Charmap(o.french / "charmap.txt")
    un, ut = texts(o.english); fn, ft = texts(o.french)
    # Names of places: a JSON list in the English sources, a table in the French ones.
    places = json.loads((o.english / "src/data/region_map/region_map_sections.json").read_text("utf-8"))["map_sections"]
    table = (o.french / "src/data/region_map/region_map_entries.h").read_text("utf-8")
    labels = dict(re.findall(r"\[(MAPSEC_\w+)\]\s*=\s*\{[^}]*?(sMapName_\w+)\s*\}", table))
    spoken = fn["src/data/region_map/region_map_entries.h"]
    un["places"], fn["places"] = {}, {}
    for x in places:
        if "name" in x and labels.get(x["id"]) in spoken:
            key = "sMapName_" + x["id"].removeprefix("MAPSEC_")
            if key not in symbols: key = "sMapName_" + re.sub(r"\W", "_", x["name"])  # shared by several places
            un["places"][key], fn["places"][key] = x["name"] + "$", spoken[labels[x["id"]]]
    # The English program prints the name and then the title of the keyboard.
    fn["src/strings.c"]["gText_PkmnsNickname"] = "{STR_VAR_1}: surnom?$"
    # The English program says "Foe X", the French one "X ennemi". Words that stand well in front of the name.
    for name in ("sText_WildPkmnPrefix", "sText_FoePkmnPrefix"): fn["src/battle_message.c"][name] = "L’ennemi $"
    # With the words in front, "du {name}" would read "du L’ennemi": "de" and "à" stand well before both.
    battle = fn["src/battle_message.c"]
    for name, text in battle.items():
        battle[name] = re.sub(r"\b(du|au)(?=(?: |\\[nlp])+\{B_\w+NAME_WITH_PREFIX\})", lambda m: {"du": "de", "au": "à"}[m[1]], text)
    # Labels that the English sources renamed since. The symbols and the French sources have the older names.
    for f, name, old in (("src/battle_message.c", "sText_GotchaPkmnCaughtPlayer", "sText_GotchaPkmnCaught"),
                         ("src/battle_message.c", "sText_GotchaPkmnCaughtWally", "sText_GotchaPkmnCaught2"),
                         ("src/battle_message.c", "gText_MoveInterfacePPType", "gText_MoveInterfacePpType"),
                         ("src/strings.c", "gText_BoostPP", "gText_BoostPp")):
        un[f][old] = un[f].pop(name)
    fn["src/strings.c"]["gText_MayBrendanMatchCallDesc"] = "VOISINAGE$"  # French has one line for each; English has one.
    french_named = collections.defaultdict(dict)
    for f, d in fn.items():
        for k, v in d.items(): french_named[k][f] = v
    # Labels that only one side renamed: the same number of them in the same file, in the same order.
    for f, d in un.items():
        mine = [k for k in d if k not in french_named]
        theirs = [k for k in fn.get(f, {}) if not any(k in x for x in un.values())]
        if mine and len(mine) == len(theirs):
            for k, other in zip(mine, theirs):
                french_named[k][f] = fn[f][other]
                if o.v: print(f"renamed {k} = {other}")
    count = collections.Counter(); problems = []
    jobs = {}  # address: (old bytes, new bytes, room or None when the text may move)

    def encode(m, text, what):
        try: return m.encode(text)
        except (KeyError, IndexError, ValueError) as e:
            count["cannot encode"] += 1; problems.append(f"{what}: {e!r}"); return None

    for f, d in un.items():
        for name, english in d.items():
            there = french_named.get(name)
            if not there: count["no French text"] += 1; problems.append(f"{f} {name}: no French"); continue
            french = there.get(f) or next(iter(there.values()))
            old, new = encode(us, english, name), encode(fr, french, name)
            if old is None or new is None or old == new: count["same"] += old == new; continue
            places = [x for x in symbols.get(name, []) if rom[x - BASE:x - BASE + len(old)] == old]
            if not places: count["not in the cartridge"] += 1; problems.append(f"{f} {name}: bytes differ"); continue
            for x in places: jobs[x] = (old, new, None); count["named"] += 1

    for f, lists in ut.items():
        other = collections.defaultdict(list)
        for name, entries in ft.get(f, []): other[name].append(entries)
        for name, entries in lists:
            if name not in symbols or not other[name]: count["table without partner"] += len(entries); problems.append(f"{f} table {name}"); continue
            theirs = other[name].pop(0)
            if len(theirs) == len(entries): pairs = list(zip(entries, theirs))
            else:
                known = collections.defaultdict(list)
                for k, v in theirs: known[k].append(v)
                pairs = [((k, v), (k, known[k].pop(0))) for k, v in entries if known[k]]
                count["table of another length"] += 1; problems.append(f"{f} {name}: {len(entries)} {len(theirs)}")
            for begin in symbols[name]:
                size = sizes[begin]; at = begin - BASE; end = at + size
                # Entries of a table are in the order of their designators, which need not be that of the source.
                olds = [encode(us, e[1], name) for e, _ in pairs]
                cursor, trial = at, {}
                for (e, g), old in zip(pairs, olds):
                    if not old: continue
                    p = rom.find(old, cursor, end)
                    if p < 0: p = rom.find(old, at, end)
                    while p >= 0 and p in trial: p = rom.find(old, p + 1, end)
                    if p < 0: count["entry not found"] += 1; continue
                    cursor = p + len(old); new = encode(fr, g[1], name)
                    if new is None: continue
                    q = cursor
                    while q < end and rom[q] == 0: q += 1
                    trial[p] = True
                    if new != old: jobs[p + BASE] = (old, new, q - p); count["table entries"] += 1
    # The 3D interface reads some texts from the middle on. Leave those as they are and give the game a French copy.
    whole = set()
    if fixed:
        order = sorted(jobs)
        for x in fixed:
            i = bisect.bisect_right(order, x) - 1
            if i >= 0 and order[i] < x < order[i] + len(jobs[order[i]][0]) and jobs[order[i]][2] is None: whole.add(order[i])
    count["kept whole for the interface"] = len(whole)
    # Where are the pointers?
    data = np.frombuffer(rom, np.uint8)
    moving = [x for x, (old, new, room) in jobs.items() if room is None and (len(new) > len(old) or x in whole)]
    wanted = np.array(sorted(moving), np.uint32)
    script = (min(symbols["gScriptCmdTable"] + symbols["gStdScripts"]), 0)
    first = min(x for n in symbols for x in symbols[n] if n.endswith("_MapScripts"))
    last = max(symbols.get("gFieldEffectScriptPointers", [0x082DBE74]) + symbols.get("gBattleScriptsForMoveEffects", [0]))
    refs = collections.defaultdict(list)
    for shift in range(4):
        words = np.frombuffer(rom[shift:shift + (len(rom) - shift) // 4 * 4], "<u4")
        for i in np.nonzero(np.isin(words, wanted))[0]:
            place = int(i) * 4 + shift
            if shift == 0 or first <= place + BASE < last: refs[int(words[i])].append(place)
    used = len(rom.rstrip(b"\xff")) ; free = (used + 0x1000) & ~0xFFF
    used_by_text = [(x, x + len(j[0])) for x, j in jobs.items()]
    writes, pool, moves = [], {}, []
    base = free + BASE
    def pinned(x, n):
        i = bisect.bisect_left(fixed, x)
        return i < len(fixed) and fixed[i] < x + n
    for x, (old, new, room) in sorted(jobs.items()):
        if room is not None:
            # Types of moves as part of a sentence: "une capacité NORMAL" in 16 letters.
            for long, short in (("une ", ""), ("capacité", "type")):
                if len(new) > room: new = new.replace(fr.encode(long), fr.encode(short))
            if len(new) > room:
                count["cut"] += 1; problems.append(f"cut {x:08x} {room}"); new = new[:room - 1] + b"\xff"
            writes.append((x - BASE, new + bytes(max(0, len(old) - len(new))))); continue
        if len(new) <= len(old) and x not in whole: writes.append((x - BASE, new)); count["in place"] += 1; continue
        if not refs[x]: count["no pointer, left in English"] += 1; problems.append(f"no pointer {x:08x}"); continue
        if pinned(x, 1) and x not in whole: count["read by address, moved"] += 1; moves.append(x)
        if new not in pool:
            pool[new] = free; writes.append((free, new)); free += len(new)
            if free > len(rom): sys.exit("The French text does not fit")
        for r in refs[x]: writes.append((r, struct.pack("<I", pool[new] + BASE)))
        count["moved"] += 1; count["pointers"] += len(refs[x])
    blob = bytearray(b"SDLANG2\0" + bytes.fromhex(SHA1) + struct.pack("<I", len(writes)))
    for at, b in writes: blob += struct.pack("<II", at, len(b)) + b
    blob += struct.pack("<II", len(moves), base)
    for x in sorted(moves): blob += struct.pack("<III", x, pool[jobs[x][1]] + BASE, len(jobs[x][1]))
    o.out.parent.mkdir(parents=True, exist_ok=True); o.out.write_bytes(blob)
    if o.interface:
        # The banner of an attack shows the name that the 3D interface gives the move.
        key = lambda s: re.sub(r"[^a-z0-9]", "", s.lower())
        table = lambda d: dict(next(e for n, e in d["src/data/text/move_names.h"] if n == "gMoveNames"))
        english, french = table(ut), table(ft)
        called = {key(v): french[k].rstrip("$") for k, v in english.items() if k in french}
        source = (o.keep / "Sources/BattleBeat.swift").read_text("utf-8")
        extra = [f"{raw.title()}\t{called[key(raw)].title()}" for raw in sorted(set(re.findall(r'case \w+ = "([a-z0-9 \-]+)"', source)) | {x.strip() for line in re.findall(r"^\s*case ([a-z]\w*(?:, *\w+)*)$", source, re.M) for x in line.split(",")}) if key(raw) in called]
        (o.out.parent / "interface.tsv").write_text(o.interface.read_text("utf-8").rstrip("\n") + "\n" + "\n".join(extra) + "\n", "utf-8", newline="\n")
        print(len(extra), "names of moves")
    print(dict(count)); print(f"{len(writes)} writes, {len(blob)} bytes, text up to {free + BASE:08x}, cartridge data ended at {used + BASE:08x}")
    if o.v: print("\n".join(problems))


if __name__ == "__main__":
    main()
