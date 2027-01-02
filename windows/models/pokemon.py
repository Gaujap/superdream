"""Builds a folder with the real Pokemon of a 3DS game for this port: the same packs as the `dex` folder of the content, plus motions.

  python windows/models/pokemon.py --game "Ultra" --content <installed content> --out <folder> [--only 252,255] [--jobs 8]

Everything it writes comes from the game of the player. It stays on the player's computer.
"""
import argparse, hashlib, json, pathlib, shutil, struct, sys
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import gf, rom3ds

ARCHIVE = "/a/0/9/4"; FILES = 9
# clip: (file of the group, entry). The first that exists is used.
CLIPS = {"idle": [(4, 0)], "land": [(4, 3)], "attack": [(4, 8), (4, 9), (4, 12)], "special": [(4, 12), (4, 13), (4, 8)], "hurt": [(4, 16)], "faint": [(4, 17)],
         "walk": [(6, 2), (6, 3)], "run": [(6, 3), (6, 2)], "cheer": [(5, 8), (5, 6)], "sleep": [(5, 7), (5, 5)], "stand": [(6, 0), (4, 0)]}
LOOPS = {"idle", "walk", "run", "sleep", "stand"}
STEP = 1 / 4096  # of a stored matrix element


def rotation(v, axis):
    v = np.asarray(v, "f8")
    if axis:
        a = np.linalg.norm(v, axis=-1); k = v / np.maximum(a, 1e-12)[..., None]; a = a * 2; c, s = np.cos(a), np.sin(a); t = 1 - c; x, y, z = k[..., 0], k[..., 1], k[..., 2]
        m = [[t*x*x+c, t*x*y-s*z, t*x*z+s*y], [t*x*y+s*z, t*y*y+c, t*y*z-s*x], [t*x*z-s*y, t*y*z+s*x, t*z*z+c]]
        return np.stack([np.stack(r, -1) for r in m], -2)
    (cx, cy, cz), (sx, sy, sz) = np.moveaxis(np.cos(v), -1, 0), np.moveaxis(np.sin(v), -1, 0)
    m = [[cy*cz, sx*sy*cz-cx*sz, cx*sy*cz+sx*sz], [cy*sz, sx*sy*sz+cx*cz, cx*sy*sz-sx*cz], [-sy, sx*cy, cx*cy]]
    return np.stack([np.stack(r, -1) for r in m], -2)


def pose(bones, motion=None):
    """World matrices [frames, bones, 4, 4]."""
    n = motion["frames"] + 1 if motion else 1; out = np.zeros((n, len(bones), 4, 4)); at = {b["name"]: i for i, b in enumerate(bones)}
    for i, b in enumerate(bones):
        v = np.tile(np.array(b["scale"] + b["rotation"] + b["translation"]), (n, 1)); axis = False
        if motion and b["name"] in motion["bones"]:
            axis, c = motion["bones"][b["name"]]; turned = any(x is not None for x in c[3:6]); axis = axis and turned
            if axis: v[:, 3:6] = 0
            for k, x in enumerate(c):
                if x is not None: v[:, k] = x
        m = np.zeros((n, 4, 4)); m[:, :3, :3] = rotation(v[:, 3:6], axis) * v[:, None, :3]; m[:, :3, 3] = v[:, 6:]; m[:, 3, 3] = 1
        out[:, i] = out[:, at[b["parent"]]] @ m if b["parent"] in at else m
    return out


def kind(mat):
    f, n = mat["fragment"], mat["name"]
    if "Iris" in f or "Iris" in n: return "iris"
    if f.startswith("Fire"): return "fire"
    return "body"


def flame(mat, mats, tex, solid, size=128):
    """A silhouette with the two colours of the part that the game draws through it."""
    a = [tex[u["texture"]] for u in mat["units"] if u["texture"] in tex and "Dummy" not in u["texture"]]
    if not a: return None
    h, w = a[0].shape[:2]; s = max(1, size // max(h, w)); shape = a[0][..., 0].astype("f4")
    for b in a[1:]:
        if b.shape == a[0].shape: shape = np.minimum(shape, b[..., 0]) if b is a[-1] and "A3" in mat["units"][-1]["texture"] else np.maximum(shape, b[..., 0])
    shape = np.asarray(Image.fromarray(shape.astype("u1")).resize((w*s, h*s), Image.BICUBIC)); key = mat["name"].replace("FireCore", "").replace("FireGeom", "")
    pick = [x for x in mats if x["fragment"].startswith("FireSten") and x["name"].replace("FireSten", "") == key] or [x for x in mats if x["fragment"].startswith("FireSten")]
    top, base = (pick[0]["colors"][3, :3].astype("f4"), pick[0]["colors"][4, :3].astype("f4")) if pick else (np.array([255, 90, 30.]), np.array([250, 210, 40.]))
    if base.sum() > top.sum() and top[0] > 200: top = np.maximum(top, [255, 96, 24])
    k = np.linspace(1, 0, h*s)[:, None, None]; k = np.clip((k - .1) / .75, 0, 1); k = k * k * (3 - 2 * k); out = np.empty((h*s, w*s, 4), "u1"); out[..., :3] = np.clip(base * (1 - k) + top * k, 0, 255); out[..., 3] = 255 if solid else shape
    if not solid: out[:3, :, 3] = out[-3:, :, 3] = 0  # The picture repeats.
    return out


def blending(mat): return mat["commands"].get(0x101, [0x1010000])[-1]
def dropped(mat): return mat["fragment"].startswith("FireSten") or blending(mat) >> 20 & 15 in (0, 1) and blending(mat) != 0x1010000 or "FireCore_ghos" in mat["fragment"] or "uniran_Cell" in mat["fragment"] or mat["name"] == "BodyAErase"
def blended(mat): return mat["commands"].get(0x101, [0x1010000])[-1] not in (0x1010000,)
def tested(mat): return mat["commands"].get(0x104, [0x10])[-1] & 1


def unroll(t, wrap):
    if wrap[0] == 3: t = np.concatenate([t, t[:, ::-1]], 1)
    if wrap[1] == 3: t = np.concatenate([t[::-1], t], 0)
    return t


def atlas_uv(u, unit):
    """Coordinates in the unrolled image, top down."""
    q = (u[:, :2].astype("f8") - unit["move"]) * unit["scale"]
    if unit["rotation"]: c, s = np.cos(unit["rotation"]), np.sin(unit["rotation"]); q = q @ np.array([[c, s], [-s, c]])
    for k in (0, 1):
        if unit["wrap"][k] == 3: q[:, k] /= 2
        elif unit["wrap"][k] < 2: q[:, k] = np.clip(q[:, k], 0.002, 0.998)
    q[:, 1] = 1 - q[:, 1]; return q - np.floor(q.mean(0))


def sample(t, x, y):
    h, w = t.shape[:2]; x, y = x * w - .5, y * h - .5; i, j = np.floor(x).astype(int), np.floor(y).astype(int); a, b = (x - i)[..., None], (y - j)[..., None]
    g = lambda p, q: t[q % h, p % w].astype("f4"); return (g(i, j)*(1-a) + g(i+1, j)*a)*(1-b) + (g(i, j+1)*(1-a) + g(i+1, j+1)*a)*b


def irises(image, eye, m, tex):
    """Paints the separate iris into every cell of the eye sheet, under the mask of the lids."""
    unit = eye["units"][0]
    image = np.repeat(np.repeat(image, 2, 0), 2, 1) if image.shape[1] < 512 else image; h, w = image.shape[:2]; out = image.astype("f4")
    byname = {x["name"]: x for x in m["materials"]}; covered = False
    for x in m["meshes"]:
        mat = byname[x["material"]]
        if kind(mat) != "iris" or not mat["units"] or mat["units"][0]["texture"] not in tex: continue
        u = x["uv0"][:, :2]; lo, hi = u.min(0), u.max(0); U, V = np.meshgrid(np.linspace(lo[0], hi[0], int((hi[0]-lo[0])*w*2)+2), np.linspace(lo[1], hi[1], int((hi[1]-lo[1])*h*2)+2))
        iu = mat["units"][0]; iris = unroll(tex[iu["texture"]], iu["wrap"]); p = np.stack([U.ravel(), V.ravel()], 1); c = sample(iris, *atlas_uv(p, iu).T)
        mask = tex.get(mat["units"][2]["texture"]) if len(mat["units"]) > 2 else None; base = atlas_uv(p, unit)
        for col in (0, .5):
            for row in (0, .25, .5, .75):
                q = (base + [col, row]) % 1; a = c[:, 3] / 255
                if mask is not None:
                    mu = mat["units"][2]; r = (p - np.array(mu["move"]) - [-col, 0]) * mu["scale"]; a = a * sample(mask, r[:, 0], 1 - r[:, 1] + row * mu["scale"][1] / (1 if mu["scale"][1] <= 1 else mu["scale"][1]))[:, 3] / 255
                i, j = (q[:, 0] * w).astype(int) % w, (q[:, 1] * h).astype(int) % h; out[j, i, :3] += (c[:, :3] - out[j, i, :3]) * a[:, None]; covered = True
    return np.clip(out, 0, 255).astype("u1") if covered else image


def build(job):
    national, form, group, rows, game, content, out = job
    fs = rom3ds.RomFS(game); g = rom3ds.Garc(fs, ARCHIVE); b = 1 + FILES * group; home = 1 + FILES * struct.unpack_from("<H", g[0], 4 * (national - 1))[0]
    def file(k):
        """A form may leave out what it shares with the first one."""
        x = g[b + k]; return x if x[:2] == b"PC" and len(x) > 200 and (k or gf.container(x)[0]) else g[home + k]
    m = gf.model(gf.container(file(0))[0]); bones = m["bones"]
    sheets = [dict(gf.texture(d) for d in gf.container(file(k)) if d[:4] == b"\x13\x12\x04\x15") for k in (1, 2)]
    packs = {}; motions = {}
    for name, options in CLIPS.items():
        for place, entry in options:
            c = packs[place] if place in packs else packs.setdefault(place, gf.container(file(place))); x = gf.motion(c[entry]) if entry < len(c) else None
            if x and x["bones"]: motions[name] = x; break
    bind = pose(bones)[0]; undo = np.linalg.inv(bind); idle = pose(bones, motions.get("idle"))[0]; P = idle @ undo
    # A folded wing may be a mesh of its own, and the open one shrunk to nothing. Such joints stand as the nearest sound one.
    at = {x["name"]: i for i, x in enumerate(bones)}; parent = [at.get(x["parent"], -1) for x in bones]; gone = np.linalg.det(P[:, :3, :3]) < .03; gone |= np.linalg.svd(P[:, :3, :3], compute_uv=False)[:, -1] < .12
    for i in range(len(bones)):
        if gone[i] and parent[i] >= 0: P[i] = P[parent[i]]; idle[i] = P[i] @ bind[i]
    # Only parts that show in the standing pose. An open mouth replaces the closed one when a motion asks for it.
    shown = motions["idle"]["visible"] if "idle" in motions else {}; ever = {n for x in motions.values() for n, v in x["visible"].items() if v.any()}
    mats = {x["name"]: x for x in m["materials"]}; parts = []; lift = .004 * float(np.ptp(np.concatenate([y["position"] for y in m["meshes"]])[:, 1]))
    for x in m["meshes"]:
        mat = mats[x["material"]]; k = kind(mat)
        if k == "iris" or dropped(mat) or (rows[0]["national"], x["material"]) == (189, "BodyB") or not mat["units"] or not len(x["indices"]): continue
        w = x["weights"].astype("f8") if "weights" in x else None; B = x.get("bones"); pal = np.array(x["palette"] or [0]); n = len(x["position"])
        if B is None: B = np.zeros((n, 1), int)
        if w is None: w = np.ones((n, 1))
        if w.max() > 1.5: w = w / 255
        k4 = min(B.shape[1], w.shape[1], 4); B = pal[np.clip(B[:, :k4].astype(int), 0, len(pal) - 1)]; w = w[:, :k4]; s = w.sum(1, keepdims=True); w = np.where(s > 0, w / np.maximum(s, 1e-9), np.eye(1, k4))
        S = np.einsum("nk,nkij->nij", w, P[B]); p = np.einsum("nij,nj->ni", S[:, :3, :3], x["position"]) + S[:, :3, 3]
        q = np.einsum("nij,nj->ni", S[:, :3, :3], x["normal"][:, :3]); q /= np.maximum(np.linalg.norm(q, axis=1, keepdims=True), 1e-9)
        c = np.ones((n, 3))
        if k == "body" and blended(mat): p = p + q * lift  # A decal lies on the skin.
        if x["material"].startswith("FireGeom"): x, p, q, c, B, w = puffs(x, p, B, w, rows[0]["national"], float(np.ptp(np.concatenate([y["position"] for y in m["meshes"]])[:, 1])))
        parts.append({"name": x["name"], "mat": mat, "p": p, "n": q, "c": c, "uv": atlas_uv(x["uv0"], mat["units"][0]), "i": x["indices"], "b": B, "w": w, "kind": k,
                      "hidden": x["name"] in shown and not shown[x["name"]][0] or (w * gone[B]).sum() > .6 * n, "ever": x["name"] not in shown or x["name"] in ever})
    parts = [x for x in parts if x["ever"]]; seen = [x for x in parts if not x["hidden"]] or parts
    every = np.concatenate([x["p"] for x in seen]); low, high = every.min(0), every.max(0); size = high - low; height = rows[0]["heightDm"] or max(1, size[1] / 10)  # The model is in centimetres.
    base = np.linalg.inv(idle); some = [x for x in seen if x["kind"] == "body"] or seen; n = sum(len(x["p"]) for x in some); pick = np.arange(0, n, max(1, n // 500)); sp = np.concatenate([x["p"] for x in some])[pick]
    def four(v): return np.pad(v, ((0, 0), (0, 4 - v.shape[1])))
    sb, sw = (np.concatenate([four(x[k]) for x in some])[pick] for k in ("b", "w")); moves = {k: pose(bones, x) @ base for k, x in motions.items()}; reach = {}
    for k, W in moves.items(): y = np.einsum("nk,fnkj,nj->fn", sw, W[:, sb.astype(int), 1, :], np.pad(sp, ((0, 0), (0, 1)), constant_values=1)); reach[k] = y.min(1), y.max(1)
    full = min(1.9 * size[1], max([size[1]] + [.8 * float((reach[k][1] - reach[k][0]).max()) for k in ("hurt",) if k in reach]))  # A coiled snake is longer than it looks.
    tall = min(2.65, 1.12 * (height / 4) ** .43); scale = min(tall / full, max(2.55, tall * 1.85) / max(size[0], size[2])); guide = rows[0].get("bounds"); scale = min(scale, 1.1 * max(guide[1][k] - guide[0][k] for k in range(3)) / max(size)) if guide else scale; floats = min(max(0, low[1]), .35 * size[1]); center = np.array([(low[0]+high[0])/2, low[1] - floats, (low[2]+high[2])/2])
    # Bones that carry weight. Past 64 the lightest joins its parent.
    load = np.zeros(len(bones))
    for x in parts: np.add.at(load, x["b"], x["w"])
    into = list(range(len(bones)))
    used = {i for i in range(len(bones)) if load[i] > 0}
    while len(used) > 63:
        i = min(used, key=lambda i: load[i] if parent[i] >= 0 else 1e9); q = parent[i]
        while q >= 0 and q not in used and parent[q] >= 0: q = parent[q]
        if q not in used: q = min(used - {i}, key=lambda j: np.linalg.norm(idle[i, :3, 3] - idle[j, :3, 3]))
        into = [q if t == i else t for t in into]; load[q] += load[i]; used.discard(i)
    names = sorted(used); slot = np.array([names.index(into[i]) if into[i] in used else 0 for i in range(len(bones))])
    data = bytearray(); chunks = []; order = []; hidden = []
    for x in parts:
        key = sheet(x)
        if key not in order: order.append(key)
        v = np.zeros(len(x["p"]), dtype=[("p", "<i2", 3), ("uv", "<i2", 2), ("n", "u1", 3), ("z", "u1"), ("c", "u1", 3), ("y", "u1"), ("x", "u1", 2)]); assert v.dtype.itemsize == 20
        v["p"] = np.floor((x["p"] - center) * scale * 768 + .5); v["uv"] = np.clip(np.floor(x["uv"] * 1024 + .5), -32768, 32767); v["n"] = np.clip(np.round(128 + 127 * x["n"]), 0, 255); v["c"] = np.clip(np.round(160 * np.sqrt(x["c"])), 0, 255)
        W = np.zeros((len(v), 4), "u1"); J = np.zeros((len(v), 4), "u1"); k = x["w"].shape[1]; r = np.round(x["w"] * 255).astype(int); r[np.arange(len(v)), r.argmax(1)] += 255 - r.sum(1); W[:, :k] = r; J[:, :k] = np.where(r > 0, slot[x["b"]], 0)
        o = np.argsort(-W.astype(int), 1, kind="stable"); W, J = np.take_along_axis(W, o, 1), np.take_along_axis(J, o, 1)
        start = len(data); data += v.tobytes(); ind = len(data); data += np.concatenate([[0, 0, 0], x["i"]]).astype("<u4").tobytes(); skin = len(data); data += np.concatenate([J, W], 1).tobytes()
        chunks.append({"vertex": start, "start": ind, "count": 3 if x["hidden"] else len(x["i"]) + 3, "stride": len(v) * 20, "poses": 1, "tex": order.index(key) + 1, "actor": rows[0]["actor"], "material": 8, "left": -20, "right": 36, "near": -20, "far": 36, "top": 20, "skin": skin})
        hidden.append(x["name"])
    # Motions, as the change from the standing pose, in the units of the engine.
    C = np.eye(4); C[:3, :3] *= scale; C[:3, 3] = -center * scale; D = np.linalg.inv(C); clips = {}; blob = bytearray(); eye = next((x["name"] for x in m["materials"] if "Eye" in x["name"] and kind(x) == "body"), None); mouth = next((x["name"] for x in m["materials"] if "Mouth" in x["name"] and kind(x) == "body"), None)
    for name, x in motions.items():
        M = (C @ moves[name] @ D)[:, names, :3]; M[:, :, 1, 3] += np.maximum(0, (center[1] - reach[name][0]) * scale - .015)[:, None]  # Nobody sinks into the ground.
        M = M[:-1] if name in LOOPS and len(M) > 2 else M; f = len(M); peak = np.abs(M).max()
        step = max(STEP, float(peak) / 32700); q = np.round(M / step).astype("<i2"); faces = np.zeros((f, 4), "<f4")
        for mn, unit, c in x["materials"]:
            for k, want in ((0, eye), (2, mouth)):
                if mn == want and unit == 0:
                    rest = mats[mn]["units"][0]
                    if c[3] is not None: faces[:, k] = (rest["move"][0] - c[3][:f]) * (rest["scale"][0] / (2 if rest["wrap"][0] == 3 else 1))
                    if c[4] is not None: faces[:, k+1] = (c[4][:f] - rest["move"][1]) * (rest["scale"][1] / (2 if rest["wrap"][1] == 3 else 1))
        show = np.stack([x["visible"].get(n, np.ones(f + 1, "u1"))[:f] if n in x["visible"] else np.full(f, 1 if n not in shown else shown[n][0]) for n in hidden], 1).astype("u1")
        clips[name] = {"frames": f, "loop": name in LOOPS, "matrices": len(blob), "step": step}; blob += q.tobytes(); blob += b"\0" * (-len(blob) % 4)
        clips[name]["faces"] = len(blob); blob += faces.tobytes()
        if not show.all(): clips[name]["shown"] = len(blob); blob += show.tobytes(); blob += b"\0" * (-len(blob) % 4)
        if name in ("attack", "special"):
            # The blow lands where the head and the limbs are farthest forward, going fast.
            z = (M[..., 2, 3] + M[..., 2, 2] * ((idle[names, 2, 3] - center[2]) * scale) + M[..., 2, 1] * ((idle[names, 1, 3] - center[1]) * scale) + M[..., 2, 0] * ((idle[names, 0, 3] - center[0]) * scale)); clips[name]["hit"] = int(np.argmax(np.percentile(z, 90, axis=1)))
    out = pathlib.Path(out); md = out / "motion"; md.mkdir(parents=True, exist_ok=True); key0 = rows[0]["key"]
    (md / f"{key0}.bin").write_bytes(blob); (md / f"{key0}.json").write_text(json.dumps({"joints": len(names), "counts": [len(x["i"]) + 3 for x in parts], "clips": clips}))
    bounds = [((low - center) * scale).tolist(), ((high - center) * scale).tolist()]; done = []
    for row in rows:
        tex = sheets[1 if row["shiny"] else 0]; tex = {**sheets[0], **tex}; folder = out / row["key"]; folder.mkdir(parents=True, exist_ok=True); atlases = []; images = []
        for i, (name, wrap, k, which) in enumerate(order):
            mat = mats[which] if which else next(x for x in m["materials"] if x["units"] and x["units"][0]["texture"] == name and tuple(x["units"][0]["wrap"]) == wrap and kind(x) == k and not dropped(x)); t = unroll(tex.get(name, np.full((8, 8, 4), 200, "u1")), wrap).copy()
            if k == "fire": f = flame(mat, m["materials"], tex, which.startswith("FireGeom")); t = unroll(f, wrap) if f is not None else t
            elif "Abetbeton" in mat["fragment"]: k2 = t[..., :1] / 255; t[..., :3] = (np.array([70, 138, 112]) * (1 - k2) + np.array([236, 214, 96]) * k2).astype("u1"); t[..., 3] = 255
            elif not blended(mat) and not tested(mat): t[..., 3] = 255
            elif "Patch" in mat["fragment"]: t = patch(t, mat, tex)
            elif blended(mat): thin = ((t[..., 3] > 8) & (t[..., 3] < 170)).mean() > .2; t[..., 3] = np.where((t[..., 3] > 24) | thin, 255, 0)
            if "Eye" in name: t = irises(t, mat, m, tex)
            Image.fromarray(deepen(t) if k == "body" else t).save(folder / f"t{i+1}.png", compress_level=4); images.append(t); stem = name.replace(".tga", "")
            atlases.append({"file": f"t{i+1}.png", "source": i, "name": stem + ".png", "width": t.shape[1], "height": t.shape[0], "materials": ["eyes" if "Eye" in name and wrap[0] == 3 else "mouth" if "Mouth" in name else k]})
        (folder / "scene.bin").write_bytes(data); scene = {"bytes": len(data), "textures": len(order) + 1, "chunks": chunks, "rigs": {}}; (folder / "scene.json").write_text(json.dumps(scene))
        pack = {**{k: row[k] for k in ("key", "species", "national", "form", "shiny", "actor", "heightDm")}, "geometry": hashlib.sha256(bytes(data) + (b"shiny" if row["shiny"] else b"")).hexdigest(), "joints": 0, "source": source(row)}
        if pack["source"].startswith("appearance"): pack["joints"] = 6
        if row.get("baseGeometry") and pack["source"].startswith("appearance"): pack["baseGeometry"] = "real"
        (folder / "manifest.json").write_text(json.dumps({**pack, "atlases": atlases})); portrait(parts, images, order, folder / "face.png"); done.append({**pack, "bounds": bounds})
    return done


def patch(t, mat, tex):
    """One of the four spots of Spinda."""
    u = mat["units"][1]; m = tex[u["texture"]]; n = 256; U, V = np.meshgrid((np.arange(n) + .5) / n, 1 - (np.arange(n) + .5) / n); q = (np.stack([U, V], -1) - u["move"]) * u["scale"]; h, w = m.shape[:2]
    inside = ((q > 0) & (q < 1)).all(-1); q = np.clip(q, 0, .999); a = m[((1 - q[..., 1]) * h).astype(int).clip(0, h - 1), (q[..., 0] * w).astype(int), 0]; o = np.empty((n, n, 4), "u1"); o[..., :3] = t[..., :3].mean((0, 1)); o[..., 3] = np.where(inside, a, 0); return o


def puffs(x, p, B, w, seed, tall):
    """The console draws smoke from single points. Here each one becomes a soft ball."""
    rng = np.random.default_rng(seed); k = np.unique(x["indices"]); k = k[p[k, 2] < np.median(p[k, 2])] if seed == 92 else k; U, V = np.meshgrid(np.linspace(0, 2*np.pi, 11), np.linspace(0, np.pi, 7)); s = np.stack([np.sin(V)*np.cos(U), np.cos(V), np.sin(V)*np.sin(U)], -1).reshape(-1, 3); g = len(s)
    a = (np.arange(6)[:, None] * 11 + np.arange(10)).ravel(); f = np.concatenate([np.stack([a, a+1, a+11], 1), np.stack([a+1, a+12, a+11], 1)]); size = tall * .055 * rng.uniform(.7, 1.3, len(k))
    P = (p[k, None] + s * size[:, None, None]).reshape(-1, 3); v = (s[:, 1] * .3 + .5); uv = np.tile(np.stack([np.full(g, .5), v], 1), (len(k), 1)); i = (f[None] + np.arange(len(k))[:, None, None] * g).reshape(-1)
    return {**x, "uv0": uv, "indices": i}, P, np.tile(s, (len(k), 1)), np.ones((len(P), 3)), np.repeat(B[k], g, 0), np.repeat(w[k], g, 0)


DEPTH = 1.5


def deepen(t):
    """The console tones these pictures down with its own light. Here the sun is brighter."""
    o = t.copy(); c = t[..., :3] / 255; g = (c @ [.3, .59, .11])[..., None]; o[..., :3] = np.clip((g + (c - g) * (1 + .25 * (DEPTH - 1) / .4)), 0, 1) ** DEPTH * 255 + .5; return o


def sheet(x):
    """What tells one picture from another: flames also by their material, which has their colours."""
    u = x["mat"]["units"][0]; special = x["kind"] == "fire" or blended(x["mat"]) or tested(x["mat"]); return u["texture"], tuple(u["wrap"]), x["kind"], x["mat"]["name"] if special else ""


def source(row):
    n = row["national"]
    if row["key"][0] == "x": return ("shiny/" if row["shiny"] else "regular/") + f"{n}.glb"
    if n == 386 and row["form"] != "normal": return f"multiShinyForm/Deoxys_{row['form'].capitalize()}_Form.glb" if row["shiny"] else f"multiform/386-{['normal','attack','defense','speed'].index(row['form'])}.glb"
    return ("shiny/" if row["shiny"] else "regular/") + f"{n}.glb"


def _raster(P, N, UV, tri, tex, im, depth, light):
    S = im.shape[0]; h, w = tex.shape[:2]
    for a, b, c in tri:
        x0, y0, x1, y1, x2, y2 = P[a, 0], P[a, 1], P[b, 0], P[b, 1], P[c, 0], P[c, 1]; area = (x1-x0)*(y2-y0) - (x2-x0)*(y1-y0)
        if abs(area) < 1e-9: continue
        for y in range(max(0, int(min(y0, y1, y2))), min(S, int(max(y0, y1, y2)) + 2)):
            for x in range(max(0, int(min(x0, x1, x2))), min(S, int(max(x0, x1, x2)) + 2)):
                u = ((x-x0)*(y2-y0) - (x2-x0)*(y-y0)) / area; v = ((x1-x0)*(y-y0) - (x-x0)*(y1-y0)) / area; q = 1 - u - v
                if u < 0 or v < 0 or q < 0: continue
                z = q*P[a, 2] + u*P[b, 2] + v*P[c, 2]
                if z <= depth[y, x]: continue
                s = tex[int((q*UV[a, 1] + u*UV[b, 1] + v*UV[c, 1]) % 1 * h) % h, int((q*UV[a, 0] + u*UV[b, 0] + v*UV[c, 0]) % 1 * w) % w]
                if s[3] < 110: continue
                l = 0.
                for k in range(3): l += (q*N[a, k] + u*N[b, k] + v*N[c, k]) * light[k]
                l = min(1.08, max(.6, .78 + .3 * l)); depth[y, x] = z
                for k in range(3): im[y, x, k] = min(255., s[k] * l)
                im[y, x, 3] = 255


try:
    from numba import njit
    _raster = njit(cache=True)(_raster)
except ImportError: sys.exit("This tool needs numba: pip install numba")


def portrait(parts, images, order, file, size=256):
    """A small picture for the menus."""
    S = size * 3; parts = [x for x in parts if not x["hidden"]]; y, z = np.radians(-28), np.radians(10)
    R = np.array([[1, 0, 0], [0, np.cos(z), -np.sin(z)], [0, np.sin(z), np.cos(z)]]) @ np.array([[np.cos(y), 0, np.sin(y)], [0, 1, 0], [-np.sin(y), 0, np.cos(y)]])
    Q = [x["p"] @ R.T for x in parts]; every = np.concatenate([q[np.unique(x["i"])] for q, x in zip(Q, parts)]); lo, hi = every.min(0), every.max(0); s = S * .92 / max(hi[0]-lo[0], hi[1]-lo[1])
    im = np.zeros((S, S, 4), "f8"); depth = np.full((S, S), -1e9)
    for q, x in zip(Q, parts):
        P = np.stack([(q[:, 0] - (lo[0]+hi[0])/2) * s + S/2, S/2 - (q[:, 1] - (lo[1]+hi[1])/2) * s, q[:, 2]], 1)
        _raster(P, x["n"] @ R.T, x["uv"].astype("f8"), x["i"].reshape(-1, 3).astype("i8"), images[order.index(sheet(x))], im, depth, np.array([-.4, .7, .6]))
    im[..., :3] *= im[..., 3:] / 255; a = im.reshape(size, 3, size, 3, 4).mean((1, 3)); a[..., :3] /= np.maximum(a[..., 3:] / 255, 1e-3); Image.fromarray(np.clip(a, 0, 255).astype("u1")).save(file)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); p.add_argument("--game", default="Ultra"); p.add_argument("--content", required=True); p.add_argument("--out", required=True); p.add_argument("--only", default=""); p.add_argument("--hack", default="", help="a list of species made by expansion.py: also build those, and name their folders in it"); p.add_argument("--jobs", type=int, default=8); o = p.parse_args()
    old = json.loads((pathlib.Path(o.content) / "dex/manifest.json").read_text("utf-8")); fs = rom3ds.RomFS(o.game); ix = rom3ds.Garc(fs, ARCHIVE)[0]; only = {int(x) for x in o.only.split(",") if x}; sets = {}
    for row in old["packs"].values():
        if only and row["national"] not in only: continue
        sets.setdefault((row["national"], row["form"]), []).append(row)
    jobs = []
    for (n, form), rows in sets.items():
        start, count, _ = struct.unpack_from("<HBB", ix, 4 * (n - 1)); k = 0
        if n == 386: k = ["normal", "attack", "defense", "speed"].index(form)
        elif n in (201, 351) and form != "normal": continue  # These keep the models of the project.
        elif n == 201: continue
        jobs.append((n, form, start + k, sorted(rows, key=lambda r: r["shiny"]), o.game, o.content, o.out))
    if o.hack: jobs = hack(o, ix, only)
    packs = {}; bad = []
    with ProcessPoolExecutor(o.jobs) as pool:
        for job, f in [(j, pool.submit(build, j)) for j in jobs]:
            try: packs.update({r["key"]: r for r in f.result()})
            except Exception as e: bad.append((job[0], repr(e)))
    out = pathlib.Path(o.out); known = out / "packs.json"; packs = {**(json.loads(known.read_text()) if known.exists() else {}), **packs}; known.write_text(json.dumps(packs)); print(len(packs), "packs, failed:", bad); finish(out, pathlib.Path(o.content) / "dex", old, packs)


def hack(o, ix, only):
    """The later species and forms that a changed game has. Their folders are called x and the number of the species there."""
    file = pathlib.Path(o.hack); lines = file.read_text("utf-8").splitlines(); rows = [l.split("\t") for l in lines]; kin = {}; jobs = []; out = []
    for r in rows:
        if r[0].isdigit(): kin.setdefault(int(r[1]), []).append(r[2])
    for r in rows:
        if not r[0].isdigit(): out.append("\t".join(r)); continue
        n, name = int(r[1]), r[2]; known = (r + ["", ""])[3]; form = None
        if 0 < n <= 807 and n != 442 and not known.strip("x").split("-")[0].isdigit() or known.startswith("x") and n != 442:
            start, count, kind = struct.unpack_from("<HBB", ix, 4 * (n - 1)); first = 1 + (kind >> 1 & 1); more = kind & 4; at = kin[n].index(name) + (n < 387)
            if "galarian" in name or "hisuian" in name or "paldean" in name: form = None
            elif name.endswith("_mega_y"): form = first + 1 if more else None
            elif name.endswith(("_mega", "_mega_x", "_primal", "_alolan", "_zen_mode")): form = first if more else None
            elif n == 25: form = first + at - 7 if "_cap" in name and first + at - 7 < count else 0
            elif name.endswith("_female"): form = 1 if kind & 2 else 0
            elif at == 0 or name.endswith(("_own_tempo", "_active")): form = 0
            elif more and at < count - (kind >> 1 & 1): form = first + at - 1
        if form is None: out.append("\t".join(r if n != 442 else r[:3] + [""])); continue
        key = f"x{r[0]}"; out.append("\t".join([r[0], r[1], name, key, key + "-shiny"]))
        if only and n not in only: continue
        row = {"species": n, "national": n, "form": "normal", "actor": 256, "heightDm": 0}; jobs.append((n, name, start + form, [{**row, "key": key, "shiny": False}, {**row, "key": key + "-shiny", "shiny": True}], o.game, o.content, o.out))
    file.write_text("\n".join(out) + "\n", "utf-8", newline="\n"); return jobs


def finish(out, dex, old, packs):
    """The table of all species. What the game does not have keeps the pack of the project."""
    rows = dict(old["packs"]); templates = dict(old.get("templates") or {})
    for key, row in packs.items():
        if key[0] == "x": continue
        if rows[key]["source"].startswith("appearance"): templates[key] = templates.get(key, rows[key])
        rows[key] = row
    for key in rows:
        if key not in packs and not (out / key).exists() and (dex / key).exists(): shutil.copytree(dex / key, out / key)
    # Forms of the project stand on its base model.
    roots = {str(r["species"]) for k, r in rows.items() if k not in packs and k != str(r["species"])}
    (out / "manifest.json").write_text(json.dumps({**old, "packs": rows, "templates": {k: v for k, v in templates.items() if k in roots}}))


if __name__ == "__main__": main()
