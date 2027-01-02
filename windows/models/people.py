"""Builds a folder with the people of Alpha Sapphire for this port: packs like those of the `humans` folder of the content.

  python windows/models/people.py --game Alpha --out <folder> [--only 0,89] [--jobs 8] [--sheet picture.png]

Everything it writes comes from the game of the player. It stays on the player's computer.
"""
import argparse, json, pathlib, sys
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import bch, gf, rom3ds
from pokemon import atlas_uv, tested, unroll

FIELD, BATTLE = "/a/0/2/1", "/a/1/3/3"
BRENDAN, MAY = 172, 171
# Field graphic of Emerald: file of the field models. Who has no sure counterpart is not here and keeps the model of the project.
CAST = {5: 245, 6: 272, 7: 41, 8: 39, 9: 45, 10: 305, 11: 336, 12: 337, 13: 343, 14: 322, 15: 225, 16: 328, 17: 341, 18: 256, 19: 340, 20: 342, 21: 262, 22: 263, 23: 48, 24: 69, 25: 255, 26: 85, 27: 94, 28: 302, 29: 338, 30: 339,
        31: 223, 32: 224, 33: 50, 34: 46, 35: 218, 36: 220, 37: 244, 38: 221, 39: 238, 40: 243, 42: 346, 43: 345, 44: 236, 45: 252, 46: 310, 47: 219, 48: 231, 49: 232, 50: 239, 51: 257, 52: 237, 53: 228, 54: 227, 55: 233, 56: 258, 58: 298, 64: 179,
        65: 51, 66: 333, 68: 264, 69: 249, 83: 299, 84: 300, 85: 303, 99: 84, 110: 265, 115: 307, 116: 320, 117: 204, 118: 205, 119: 199, 120: 200, 121: 183, 122: 184, 123: 185, 124: 186, 125: 187, 126: 188, 127: 189, 128: 190, 129: 191,
        130: 192, 131: 194, 132: 193, 133: 195, 134: 182, 135: 180, 189: 321, 190: 308, 195: 201, 196: 196, 213: 347, 215: 280}
SAME = {136: 11, 139: 30, 227: 58, 100: 0, 101: 1, 102: 63, 103: 2, 104: 3, 105: 89, 106: 90, 107: 91, 108: 92, 109: 93, 191: 0, 192: 89, 193: 0, 194: 89, 216: 0, 217: 89, 235: 0, 236: 89}
# The heroes have more costumes: (body of Brendan, of May, kind).
HEROES = {"walk": (0, 89), "mach": (1, 90), "acro": (63, 91), "surf": (2, 92), "call": (3, 93), "dive": (111, 112), "fish": (137, 138), "pitch": ("brendanPitch", "mayPitch")}
# Picture of an opponent in Emerald: field graphic of that opponent. Who has a large body of their own comes first.
LARGE = {13: 50, 70: 35, 71: 25, 72: 20, 76: 45, 81: 40, 91: 25, 92: 20}
OPPONENTS = {0: 55, 1: 117, 2: 20, 3: 33, 4: 66, 5: 39, 6: 118, 7: 42, 8: 119, 9: 21, 10: 117, 11: 44, 12: 118, 14: 40, 15: 20, 16: 55, 18: 53, 19: 54, 20: 34, 21: 20, 22: 45, 23: 15, 24: 22, 25: 39, 26: 120, 27: 66, 28: 66, 29: 31, 30: 32,
             31: 39, 32: 65, 33: 37, 34: 47, 35: 48, 36: 121, 37: 122, 38: 123, 39: 124, 40: 125, 41: 126, 42: 127, 43: 128, 44: 129, 45: 130, 48: 38, 49: 14, 50: 47, 51: 25, 52: 18, 53: 35, 54: 133, 55: 50, 58: 51, 59: 52, 60: 42, 61: 43,
             62: 33, 63: 5, 64: 14, 65: 34, 66: 43, 68: 49, 69: 119, 73: 36, 74: 31, 75: 32, 77: 47}
WOMEN = {14, 18, 20, 22, 32, 34, 40, 43, 45, 47, 52, 53, 118, 120, 122, 123, 125, 128, 130}; BOYS = {5, 15, 31, 35, 36, 37, 38, 54}  # They move like May and like Brendan, the men like Steven.
HEIGHT = 1.53  # of Brendan, in the engine. Everyone else keeps their size next to him.
WATER = {42: .97, 43: .97, 213: .72}  # How deep the engine sinks the swimmers. Theirs float at zero.
HIDDEN = {"sw_parts01", "sw_parts03", "sw_parts04", "sw_parts05"}  # Bracelet, goggles, diving mask, other shoes.


class Body:
    def __init__(s, fs, path, i, lent=None):
        g = rom3ds.Garc(fs, path); d = g[i]; c = [d] if d[:3] == b"BCH" else gf.container(d); f = bch.File(c[0]); s.m = bch.models(f)[0]; s.textures = bch.textures(f); s.motions = bch.motions(c[1])[1] if len(c) > 1 else {}
        mats = s.m["materials"]; s.m["meshes"] = [x for x in s.m["meshes"] if x["visible"] and len(x["indices"]) and "uv0" in x and x["node_name"] not in HIDDEN and s.unit(mats[x["material"]])]
        s.names = [b["name"] for b in s.m["bones"]]; s.own = dict(s.motions)
        if lent:
            k = s.high("Waist") / lent.high("Waist")
            for n, x in lent.motions.items():
                if n not in s.motions: s.motions[n] = {**x, "own": False, "size": k, "bones": {b: [c * k if c is not None and j < 3 else c for j, c in enumerate(v)] if b == "Waist" else v for b, v in x["bones"].items()}}
    def unit(s, mat): return next((u for u in mat["units"] if u["texture"] in s.textures and "dummy" not in u["texture"]), None)
    def high(s, bone): return bch.pose(s.m["bones"])[s.names.index(bone)][1, 3]
    def frame(s, n, t, over=None): return bch.pose(s.m["bones"], s.motions.get(n), t, over)
    def shape(s, n, t, over=None): return skin(s.m, s.frame(n, t, over))
    def joint(s, W, name): return W[s.names.index(name)][:3, 3]
    def first(s, n):
        """The moment of a stride at which the left foot lands, in front."""
        return int(np.argmax([s.joint(s.frame(n, t), "LFoot")[2] for t in range(s.motions[n]["frames"])]))


def skin(m, W): q = bch.skinned(m, W); return np.concatenate([a for a, _ in q]), np.concatenate([b for _, b in q])
def mix(a, b, k): return tuple(x * (1 - k) + y * k for x, y in zip(a, b))
def move(a, v): return a[0] + np.asarray(v), a[1]


def cycle(b, n, count=12):
    f = b.motions[n]["frames"]; s = b.first(n); return [b.shape(n, (s + f * i / count) % f) for i in range(count)]


def walker(b, run=False):
    """Standing, then a stride of twelve poses. The running strides come after those, one third of the way, two thirds, all."""
    stand = b.shape(0, 0); walk = cycle(b, 2) if 2 in b.motions else [stand] * 12; out = [stand, *walk]
    if run: fast = cycle(b, 4); out += [mix(w, f, k) for k in (1/3, 2/3, 1) for w, f in zip(walk, fast)]
    return out


def rider(b, n):
    """Seated, five steps to mount, then a turn of the pedals whose last pose repeats the first."""
    turn = cycle(b, n); stand = b.shape(0, 0); return [turn[0], *(mix(stand, turn[0], k) for k in np.linspace(0, 1, 6)), *turn[1:], turn[0]]


def seated(b, n, scale):
    """On the back of the mount. The engine expects the hips at this height."""
    f = b.motions[n]["frames"]; stand = b.shape(0, 0); out = []
    for i in range(12): W = b.frame(n, f * i / 12); out.append(move(skin(b.m, W), (0, .60 / scale - b.joint(W, "Waist")[1], 0)))
    return stand, out


def tube(a, b, r0, r1, n=8):
    d = b - a; L = np.linalg.norm(d); d = d / L; u = np.cross(d, [1, 0, 0]); u /= np.linalg.norm(u); v = np.cross(d, u); t = np.linspace(0, 2*np.pi, n, endpoint=False); c = np.outer(np.cos(t), u) + np.outer(np.sin(t), v)
    i = np.arange(n); j = (i + 1) % n; return np.concatenate([a + c * r0, b + c * r1]), np.concatenate([c, c]), np.concatenate([np.stack([i, j, i + n], 1), np.stack([j, j + n, i + n], 1)]).reshape(-1)


def angler(b, scale):
    """Waiting, then the pull. The engine draws the line from the two places where the rod must end."""
    out = []; rods = []
    for n, t, tip in ((173, 0, (-.231, .937, 1.224)), (179, 9, (-.266, 1.331, .999))):
        W = b.frame(n, t); out.append(skin(b.m, W)); a = (b.joint(W, "RHandEX") + b.joint(W, "LHandEX")) / 2; tip = np.array(tip) / scale; d = (tip - a) / np.linalg.norm(tip - a)
        p = [tube(a - d * 3, a + d * 2.5, .45, .42), tube(a + d * 2.5, tip, .2, .06)]; k = np.cumsum([0] + [len(q[0]) for q in p]); rods.append((np.concatenate([q[0] for q in p]), np.concatenate([q[1] for q in p]), np.concatenate([q[2] + o for q, o in zip(p, k)])))
    return [out[0]] + [out[1]] * 12, ([rods[0]] + [rods[1]] * 12)


def smooth(x, a, b): t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)


def pitcher(b, scale):
    """The throw of the battle. The ball leaves the hand at the seventh pose, and the last one stays on the field. The engine bends this body as it did its own; that is taken out first."""
    ticks = [0, 6, 12, 18, 22, 26, 30, 34, 38, 42, 46, 50, 54]; times = [46, 50, 58, 64, 66.5, 68.5, 71, 73, 75, 77, 79, 80, 82]; out = []; grip = []; seen = used(b)
    for k, t in zip(ticks, times):
        W = b.frame(1, t); p, q = skin(b.m, W); rest = {50: .5, 54: 1}.get(k); p, q = mix((p, q), b.shape(4, 0), rest) if rest else (p, q); hand = b.joint(W, "RHandEX") * scale; p = p * scale; low = p[seen, 1].min(); p[:, 1] -= low; hand[1] -= low; drive = smooth(k, 14, 32) * (1 - smooth(k, 36, 58))
        def undo(v): y = v[:, 1] + smooth(v[:, 1], .04, .78) * .045 * drive; z = v[:, 2] - smooth(y, .13, 1.34) * .13 * drive - smooth(np.abs(v[:, 0]), .07, .19) * (1 - smooth(v[:, 1], .2, .81)) * np.sign(v[:, 0]) * (.09 + .11 * drive); return np.stack([v[:, 0], y, z], 1)
        out.append((undo(p) / scale, q)); hand[2] -= .13 * drive * smooth(hand[1], .13, 1.34); grip.append(hand.tolist())
    return out, grip


def student(b, scale):
    """Wally learns to catch. When each pose comes, how far he has run and where his hand is stand next to the pack."""
    frames = [-59, -25, -18, -13, -9, -6, 0, 3, 6, 11, 20, 36, 65]; times = [11, 20, 25, 27, 29, 31, 34, 35.5, 37, 39, 22, 15, 4]; run = [0, 0, .05, .12, .22, .32, .42, .46, .5, .52, .55, .55, .55]; out = []; grip = []
    for t in times: W = b.frame(1, t); p, q = skin(b.m, W); low = p[used(b), 1].min(); out.append(move((p, q), (0, -low, 0))); grip.append(((b.joint(W, "RHandEX") - [0, low, 0]) * scale).tolist())
    return out, {"frames": frames, "run": run, "grip": grip}


def opponent(b, by):
    """Waiting in a loop, then the throw, then back. `by` moves the same way and is often the same body."""
    for x in b.m["meshes"]:  # Nobody throws with a rod or a net in hand.
        held = [k for k, n in enumerate(x["palette"]) if b.names[n] in ("FishingRod", "ButterflyNet")]
        if held: t = x["indices"].reshape(-1, 3); grip = (np.isin(x["bones"][:, :1], held) if len(x["palette"]) > 1 else np.ones((len(x["position"]), 1), bool))[:, 0]; x["indices"] = t[~grip[t].any(1)].reshape(-1)
    b.m["meshes"] = [x for x in b.m["meshes"] if len(x["indices"])]; seen = used(b); wait, end = (by.motions[n]["frames"] for n in (0, 1)); pose = lambda n, t: bch.pose(by.m["bones"], by.motions[n], t)
    reach = {s: np.array([by.joint(pose(1, t), s + "HandEX")[2] for t in range(0, end, 2)]) for s in "RL"}; side = max("RL", key=lambda s: reach[s].max() - reach[s].min()); go = 4 + int(np.argmax(np.diff(reach[side][4:]))) + 1
    def shape(n, t): W = pose(n, t); W = W if b is by else bch.borrowed(b.m["bones"], by.m["bones"], W); p, q = skin(b.m, W); low = p[seen, 1].min(); return move((p, q), (0, -low, 0)), b.joint(W, side + ("HandEX" if side + "HandEX" in b.names else "Hand")) - [0, low, 0]
    out = [shape(0, t) for t in range(0, wait, 3)]; act = [shape(1, t) for t in range(0, end, 2)]; idle, n = len(out), len(act)
    for i in range(3): k = (i + 1) / 4; act[i] = (mix(out[0][0], act[i][0], k), act[i][1]); act[n-1-i] = (mix(out[0][0], act[n-1-i][0], k), act[n-1-i][1])
    return [x for x, _ in out + act], {"idle": idle, "throw": n, "release": go}, [h for _, h in act]


def used(b): return np.unique(np.concatenate([x["indices"] + o for x, o in zip(b.m["meshes"], np.cumsum([0] + [len(x["position"]) for x in b.m["meshes"]]))]))


def write(folder, b, poses, scale, actor=1, count=None, extra=None, light=None, **more):
    """`extra`: a part of its own with plain colours, one shape for each pose."""
    light = light or (160 if actor > 1 else 146); folder.mkdir(parents=True, exist_ok=True); mats = b.m["materials"]; sheets = []; groups = {}; at = 0
    for x in b.m["meshes"]:
        u = b.unit(mats[x["material"]]); key = (u["texture"], tuple(w == 3 for w in u["wrap"]), bool(tested(mats[x["material"]]))); groups.setdefault(key, []).append((x, u, at)); at += len(x["position"])
    data = bytearray(); chunks = []; count = count or len(poses)
    def chunk(uv, shapes, index, tex, tint=light):
        v = np.zeros(len(uv), dtype=[("p", "<i2", 3), ("uv", "<i2", 2), ("n", "u1", 3), ("z", "u1"), ("c", "u1", 3), ("y", "u1"), ("x", "u1", 2)]); v["uv"] = np.clip(np.floor(uv * 1024 + .5), -32768, 32767); v["c"] = tint; start = len(data)
        for p, n in shapes: v["p"] = np.round(p * scale * 768); v["n"] = np.clip(np.round(128 + 127 * n), 0, 255); data.extend(v.tobytes())
        chunks.append({"vertex": start, "start": len(data), "count": len(index), "stride": len(v) * 20, "poses": count, "tex": tex, "actor": actor, "material": 8, "left": -1, "right": 1, "near": -1, "far": 1.5, "top": 1.95}); data.extend(index.astype("<u4").tobytes())
    for (name, mirror, cut), parts in groups.items():
        wrap = [3 if k else w for k, w in zip(mirror, parts[0][1]["wrap"])]; pick = np.concatenate([np.arange(a, a + len(x["position"])) for x, _, a in parts]); index = np.concatenate([x["indices"] + o for (x, _, _), o in zip(parts, np.cumsum([0] + [len(x["position"]) for x, _, _ in parts]))])
        keep, back = np.unique(index, return_inverse=True); pick = pick[keep]; uv = np.concatenate([atlas_uv(x["uv0"], u) for x, u, _ in parts])[keep]; sheets.append(name); chunk(uv, [(p[pick], n[pick]) for p, n in poses], back.reshape(-1), len(sheets))
        t = unroll(b.textures[name], wrap).copy(); t[..., 3] = t[..., 3] if cut else 255; Image.fromarray(smoothed(t)).save(folder / f"t{len(sheets)}.png", compress_level=6)
    if extra: chunk(np.zeros((len(extra[0][0]), 2)), [(p, n) for p, n, _ in extra], extra[0][2], 0, np.concatenate([np.tile([60, 54, 54], (16, 1)), np.tile([150, 74, 44], (16, 1))]))
    (folder / "scene.bin").write_bytes(data); (folder / "scene.json").write_text(json.dumps({"bytes": len(data), "textures": len(sheets) + 1, "chunks": chunks, "rigs": {}, **more}))


def smoothed(t):
    """The pictures are small. Enlarged here, the edges of the eyes stay round where the graphics card would blur them."""
    h, w = t.shape[:2]; k = 4 if max(h, w) <= 256 else 2; pad = 8; p = np.pad(t, ((pad, pad), (pad, pad), (0, 0)), "edge"); a = np.asarray(Image.fromarray(p).resize((p.shape[1]*k, p.shape[0]*k), Image.BICUBIC)).astype("f4"); soft = np.asarray(Image.fromarray(np.clip(a, 0, 255).astype("u1")).resize((p.shape[1]*k//2, p.shape[0]*k//2), Image.BOX).resize((p.shape[1]*k, p.shape[0]*k), Image.BICUBIC)).astype("f4")
    a = np.clip(a + (a - soft) * .6, 0, 255).astype("u1"); return a[pad*k:-pad*k, pad*k:-pad*k]


LARGE_HEIGHT = {35: 1.02, 40: 1.24, 45: 1.24, 50: 1.27}
def fighter(fs, i): b = Body(fs, BATTLE, i); b.motions = bch.motions(gf.container(rom3ds.Garc(fs, BATTLE)[i + 2])[0])[1]; return b
def tall(b): return skin(b.m, bch.pose(b.m["bones"]))[0][used(b), 1].max()


def build(job):
    kind, name, file, game, out = job; fs = rom3ds.RomFS(game); hero = Body(fs, FIELD, BRENDAN); scale = HEIGHT / hero.shape(0, 0)[0][:, 1].max(); out = pathlib.Path(out) / "humans" / str(name); more = {"graphics": name} if isinstance(name, int) else {}
    if kind == "person": b = Body(fs, FIELD, file, Body(fs, FIELD, 218)); up = (0, WATER.get(name, 0) / scale, 0); write(out, b, [move(x, up) for x in walker(b)], scale); return name
    if kind == "student": b = fighter(fs, file); size = HEIGHT * 1.02 / tall(b); poses, track = student(b, size); write(out, b, poses, size, actor=8135); (out / "grip.json").write_text(json.dumps(track)); return name
    if kind == "opponent":
        if name in LARGE: b = by = fighter(fs, file); size = HEIGHT * LARGE_HEIGHT.get(file, 1.06) / tall(b)
        else: g = OPPONENTS[name]; by = fighter(fs, 20 if g in WOMEN else 25 if g in BOYS else 40); b = Body(fs, FIELD, file); size = scale
        poses, act, hands = opponent(b, by); out = out.parent / f"fight{name}"; write(out, b, [poses[0], *poses], size, light=190); (out / "act.json").write_text(json.dumps({**act, "tall": float(poses[0][0][used(b), 1].max() * size), "hands": [(h * size).tolist() for h in hands]})); return out.name
    boy = file == BRENDAN; b = hero if boy else Body(fs, FIELD, MAY, hero)
    if kind == "walk": write(out, b, walker(b, True), scale, count=13, **more)
    elif kind in ("mach", "acro"): b = Body(fs, FIELD, 317 if boy else 316); write(out, b, rider(b, 4 if kind == "mach" else 2), scale, **more)
    elif kind == "surf": stand, ride = seated(b, 39, scale); write(out, b, [ride[0], *(mix(stand, ride[0], k) for k in np.linspace(0, 1, 6)), *ride[1:], ride[0]], scale, **more)
    elif kind == "dive": b = Body(fs, FIELD, 176 if boy else 175, b); _, ride = seated(b, 39, scale); write(out, b, [ride[0], *ride], scale)
    elif kind == "call": times = [0, 3, 6, 9, 12, 21, 21, 30, 33, 36, 39, 42]; write(out, b, [b.shape(0, 0), *(b.shape(116, t) for t in times)], scale)
    elif kind == "fish": poses, rod = angler(b, scale); write(out, b, poses, scale, extra=rod)
    elif kind == "pitch": b = fighter(fs, 25 if boy else 20); size = HEIGHT * 1.06 / tall(b); poses, grip = pitcher(b, size); write(out, b, poses, size, actor=410, grip=grip)
    return name


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); p.add_argument("--game", default="Alpha"); p.add_argument("--out", required=True); p.add_argument("--only", default=""); p.add_argument("--jobs", type=int, default=8); o = p.parse_args(); only = set(o.only.split(",")) - {""}
    jobs = [("person", n, f, o.game, o.out) for n, f in CAST.items()] + [(k, pair[i], (BRENDAN, MAY)[i], o.game, o.out) for k, pair in HEROES.items() for i in (0, 1)] + [("student", "wallyPitch", 30, o.game, o.out)] + [("opponent", p, LARGE.get(p) or CAST[OPPONENTS[p]], o.game, o.out) for p in {**OPPONENTS, **LARGE}]; jobs = [j for j in jobs if not only or str(j[1]) in only or j[0] in only]; bad = []
    with ProcessPoolExecutor(o.jobs) as pool:
        for j, f in [(j, pool.submit(build, j)) for j in jobs]:
            try: f.result()
            except Exception as e: bad.append((j[1], repr(e)))
    out = pathlib.Path(o.out); made = {int(d.name) for d in (out / "humans").iterdir() if d.name.isdigit()}
    (out / "people.json").write_text(json.dumps({**{str(n): str(n) for n in sorted(made)}, **{str(a): str(b) for a, b in SAME.items() if b in made}})); print(len(jobs) - len(bad), "made, failed:", bad)


if __name__ == "__main__": main()
