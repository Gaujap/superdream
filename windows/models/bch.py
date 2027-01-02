"""Readers for the older model files of the 3DS games (BCH) and the motions that come with them (GF1). Format notes: SPICA by gdkchan."""
import struct
import numpy as np
import gf

ATTRIBUTES = ["position", "normal", "tangent", "color", "uv0", "uv1", "uv2", "bones", "weights"]
# The formats of the GPU, as the numbers gf.texture knows.
FORMATS = {0: 4, 1: 3, 2: 0x17, 3: 2, 4: 0x16, 5: 0x23, 6: 0x24, 7: 0x25, 8: 0x26, 9: 0x27, 10: 0x28, 11: 0x29, 12: 0x2a, 13: 0x2b}
TABLES = ["models", "materials", "shaders", "textures", "luts", "lights", "cameras", "fogs", "skeletal", "material", "visibility"]


class File:
    """A BCH with its pointers made absolute."""
    def __init__(s, b):
        assert b[:4] == b"BCH\0"; b = bytearray(b); s.old = old = b[4]; h = list(struct.unpack_from("<16I", b, 8)); new = old >= 0x21
        contents, strings, cmds, raw = h[:4]; ext = h[4] if new else 0; rel = h[4 + new]; size = h[(11 if new else 9)]
        s.contents = contents; place = [contents, strings, cmds, cmds, raw, raw, raw, raw | 1 << 31, raw, ext, ext, ext, ext | 1 << 31, ext, 0, 0]
        for (v,) in struct.iter_unpack("<I", bytes(b[rel:rel + size])):
            at, target, source = v & 0x1ffffff, v >> 25 & 15, v >> 29
            if 7 < old < 0x21 and target >= 6: target -= 1
            elif old < 7 and target >= 3: target += 1
            p = place[source] + (at if target == 1 else at * 4)
            if p + 4 <= len(b): struct.pack_into("<I", b, p, struct.unpack_from("<I", b, p)[0] + place[target] & 0xffffffff)
        s.b = bytes(b)
    def get(s, p, f): v = struct.unpack_from("<" + f, s.b, p); return v if len(v) > 1 else v[0]
    def text(s, p): return s.b[p:s.b.index(b"\0", p)].decode("ascii", "replace") if p else ""
    def words(s, p): at, n = s.get(p, "2I"); return s.get(at, f"{n}I") if n > 1 else (s.get(at, "I"),) if n else ()
    def table(s, name): at, n, _ = s.get(s.contents + 12 * TABLES.index(name), "3I"); return [s.get(at + 4 * i, "I") for i in range(n)]


def uniforms(words):
    """The constants a command list gives to the vertex shader."""
    out, p, at, float32, data = {}, 0, None, False, []
    while p + 1 < len(words):
        v, h = words[p], words[p+1]; p += 2; i, more, step = h & 0xffff, h >> 20 & 0x7ff, h >> 31; vals = [v, *words[p:p + more]]; p += more + (more & 1)
        for k, w in enumerate(vals):
            r = i + (k if step else 0)
            if r == 0x2c0: at, float32, data = w & 0xff, w >> 31, []
            elif 0x2c1 <= r <= 0x2c8 and at is not None:
                data.append(w)
                if float32 and len(data) == 4: out[at] = struct.unpack("<4f", struct.pack("<4I", *data[::-1])); at += 1; data = []
                elif not float32 and len(data) == 3:
                    a, b, c = data; out[at] = tuple(gf.f24(x) for x in (c & 0xffffff, (c >> 24 | b << 8) & 0xffffff, (b >> 16 | a << 16) & 0xffffff, a >> 8)); at += 1; data = []
    return out


def models(f):
    return [model(f, p) for p in f.table("models")]


def model(f, p):
    flags, scaling, _ = f.get(p, "BBH"); q = p + 4 + 48; mats, n, _, meshes, count = f.get(q, "5I"); q += 20 + 32 + (8 if f.old >= 7 else 0)
    bones, total, _ = f.get(q, "3I"); q += 12; vis, nodes, name, shown, _ = f.get(q, "5I")
    m = {"name": f.text(name), "scaling": scaling, "bones": [], "materials": [material(f, mats + i * (0x2c if f.old >= 0x21 else 0x58)) for i in range(n)], "meshes": []}
    for i in range(total):
        at = bones + 100 * i; fl, parent = f.get(at, "Ih"); v = f.get(at + 8, "21f")
        m["bones"].append({"name": f.text(f.get(at + 92, "I")), "parent": parent, "flags": fl, "scale": v[:3], "rotation": v[3:6], "translation": v[6:9], "inverse": np.vstack([np.array(v[9:]).reshape(3, 4), [0, 0, 0, 1]])})
    names = tree(f, vis and f.get(q + 16, "I"), shown)
    for i in range(count):
        for x in mesh(f, meshes + 56 * i):
            x["node_name"] = names[x["node"]] if x["node"] < len(names) else ""; x["visible"] = not vis or bool(f.b[vis + x["node"] // 8] >> x["node"] % 8 & 1); m["meshes"].append(x)
    return m


def tree(f, p, n):
    return [f.text(f.get(p + 12 + 12 * i + 8, "I")) for i in range(n)] if p and n else []


def material(f, p):
    params = f.get(p, "I"); old = f.old < 0x21; names = f.get(p + (72 if old else 28), "4I"); m = {"name": f.text(names[3]), "units": []}
    config = gf.commands(f.words(p + 16)).get(0x80, [0])[-1]; wraps = p + 24 if old else f.get(p + 24, "I")
    for i in range(3):
        if not config >> i & 1 or not names[i]: continue
        fl, kind, mapping, _ = f.get(params + 0x0c + 24 * i, "4B"); v = f.get(params + 0x10 + 24 * i, "5f"); w = f.get(wraps + 16 * i, "3B")
        m["units"].append({"texture": f.text(names[i]), "unit": i, "mapping": mapping, "kind": kind, "scale": v[:2], "rotation": v[2], "move": v[3:], "wrap": w[1:]})
    c = params + 0x58; m["colors"] = np.frombuffer(f.b, "u1", 48, c).reshape(12, 4)
    m["params"] = params; m["commands"] = {}
    for q in range(params + 0x90, params + 0x140, 4):  # The list of the fragment stage, known by the texture combiners it sets.
        at, n = f.get(q, "2I")
        if 8 < n < 400 and at + 4 * n <= len(f.b) and at % 4 == 0 and at:
            x = gf.commands(f.get(at, f"{n}I"))
            if 0xc0 in x or 0x100 in x: m["commands"] = x; break
    return m


def mesh(f, p):
    mat, kind, _, node, key = f.get(p, "HBBHH"); a = f.words(p + 8); subs, n = f.get(p + 16, "2I"); c = gf.commands(a); u = uniforms(a)
    fmt = c[0x201][0] | c[0x202][0] << 32; order = c[0x204][0] | (c[0x205][0] & 0xffff) << 32; stride = c[0x205][0] >> 16 & 255; perm = c[0x2bb][0] | c.get(0x2bc, [0])[0] << 32
    total = (c[0x242][0] & 15) + 1 if 0x242 in c else c[0x205][0] >> 28; at = c[0x203][0]; s7, s8 = u.get(7, (1,) * 4), u.get(8, (1,) * 4); scale = dict(zip(ATTRIBUTES, [*s7, *s8[:3], 1, s8[3]])); x = {"material": mat, "node": node, "layer": key >> 8 & 3, "priority": key & 255}
    parts = []
    for i in range(n):
        q = subs + 52 * i; skin, k = f.get(q, "HH"); pal = f.get(q + 4, "20H")[:k]; d = gf.commands(f.words(q + 44)); addr = d[0x227][0]; cnt = d[0x228][0]; wide = addr >> 31
        ind = np.frombuffer(f.b, "<u2" if wide else "u1", cnt, addr & 0x7fffffff).astype("i4"); prim = [v >> 8 & 3 for v in d.get(0x25e, [0])][0]
        if prim == 1: t = np.stack([ind[:-2], ind[1:-1], ind[2:]], 1); t[1::2] = t[1::2][:, [1, 0, 2]]; ind = t[(t[:, 0] != t[:, 1]) & (t[:, 1] != t[:, 2]) & (t[:, 0] != t[:, 2])].reshape(-1)
        parts.append((skin, pal, ind))
    count = max(int(i.max()) + 1 if len(i) else 0 for _, _, i in parts); v = np.frombuffer(f.b, "u1", count * stride, at).reshape(count, stride); pos = 0
    fixed = {}
    for i, a3 in zip(c.get(0x232, []), zip(c.get(0x233, []), c.get(0x234, []), c.get(0x235, []))):
        a0, b0, c0 = a3; fixed[i] = [gf.f24(w) for w in (c0 & 0xffffff, (c0 >> 24 | b0 << 8) & 0xffffff, (b0 >> 16 | a0 << 16) & 0xffffff, a0 >> 8)]
    for i in range(total):
        if fmt >> 48 + i & 1:
            name = perm >> 4 * i & 15
            if name < 9 and i in fixed: x[ATTRIBUTES[name]] = np.tile(np.array(fixed[i], "f4"), (count, 1))
            continue
        s = order >> 4 * i & 15
        if s > 11: pos += (s - 11) * 4; continue
        g = fmt >> 4 * s & 15; kind = gf.KINDS[g & 3]; k = (g >> 2) + 1; w = np.dtype(kind).itemsize; pos = (pos + w - 1) // w * w; name = ATTRIBUTES[perm >> 4 * s & 15] if perm >> 4 * s & 15 < 9 else f"user{perm >> 4*s & 15}"
        d = np.frombuffer(v[:, pos:pos + w * k].tobytes(), kind).reshape(count, k); pos += w * k; x[name] = d.copy() if name == "bones" else d.astype("f4") * scale.get(name, 1)
    if 6 in u and "position" in x: x["position"] = x["position"] + np.array(u[6][:3], "f4")
    return [{**x, "skin": s, "palette": list(p), "indices": i} for s, p, i in parts]


def textures(f):
    out = {}
    for p in f.table("textures"):
        c = gf.commands(f.words(p)); size, at = c[0x82][0], c[0x85][0]; h, w = size & 0x7ff, size >> 16 & 0x7ff; fmt = f.get(p + 24, "B"); name = f.text(f.get(p + 28, "I")); out[name] = picture(f.b[at:], w, h, FORMATS[fmt])
    return out


def picture(raw, w, h, fmt):
    """Lends gf.texture a header."""
    head = struct.pack("<2I", 0x15041213, 0) + b"texture\0" + struct.pack("<2I", 0, 0) + struct.pack("<I", len(raw)) + b"\0" * 12 + b"\0" * 64 + struct.pack("<4H", w, h, fmt, 1) + b"\0" * 16
    return gf.texture(head + raw)[1]


# Motions of the field characters
def motions(b):
    """{number: motion}. A motion gives, for each bone, nine curves: translation, rotation, scale."""
    n, head = struct.unpack_from("<2I", b); r = gf.R(b, head); count, _ = r.get("2B"); bones = [{"name": "Origin", "parent": -1, "flags": 0}]
    for _ in range(count - 1): p, f, _ = r.get("3B"); bones.append({"parent": p, "flags": f})
    for x in bones[1:]: e = b.index(b"\0", r.p); x["name"] = b[r.p:e].decode("ascii", "replace"); r.p = e + 1
    r.p = r.p + 3 & ~3; out = {}
    for x in bones: v = r.get("7f"); x["translation"], x["quaternion"] = v[:3], v[3:]
    for i in range(1, n):
        at = struct.unpack_from("<I", b, 4 + 4 * i)[0]
        if at: out[i - 1] = motion(gf.R(b, at), bones)
    return bones, out


def motion(r, bones):
    n, frames = r.get("2H"); codes = []
    while len(codes) < n: a, b, c = r.get("3B"); v = a | b << 8 | c << 16; codes += [v >> 3 * k & 7 for k in range(8)]
    codes = codes[:n]; wide = frames > 255
    if wide: r.p += r.p & 1
    keys = []
    for _ in range(sum(c > 5 for c in codes)): k = r.get("H" if wide else "B"); t = np.frombuffer(r.b, "<u2" if wide else "u1", k, r.p); r.p += k * (2 if wide else 1); keys.append(np.concatenate([[0], t, [frames]]).astype("f8"))
    r.p = r.p + 3 & ~3; out = {}; e = 0; keys = iter(keys); x = np.arange(frames + 1)
    for c in codes[2:]:
        if c == 1: e += 3; continue
        if e // 9 >= len(bones): break
        if c < 5: v = np.full(frames + 1, [0, 0, .5, 1, -.5][c] * np.pi)
        elif c == 5: v = np.full(frames + 1, r.get("f"))
        else:
            t = next(keys); k = len(t); q = np.frombuffer(r.b, "<f4", k * (c - 5), r.p).reshape(k, c - 5).astype("f8"); r.p += 4 * q.size
            if c == 6: v = np.interp(x, t, q[:, 0])
            else:
                i = np.clip(np.searchsorted(t, x, "right") - 1, 0, k - 2); d = np.maximum(t[i+1] - t[i], 1e-9); u = np.clip((x - t[i]) / d, 0, 1); m = q[:, 1] / 30
                v = (2*u**3 - 3*u*u + 1)*q[i, 0] + (u**3 - 2*u*u + u)*d*m[i] + (3*u*u - 2*u**3)*q[i+1, 0] + (u**3 - u*u)*d*m[i+1]
        out.setdefault(bones[e // 9]["name"], [None] * 9)[e % 9] = v; e += 1
    return {"frames": frames, "bones": out, "feet": any(x["flags"] & 8 for x in bones), "own": True, "size": 1}


def rotation(v):
    (cx, cy, cz), (sx, sy, sz) = np.cos(v), np.sin(v)
    return np.array([[cy*cz, sx*sy*cz-cx*sz, cx*sy*cz+sx*sz], [cy*sz, sx*sy*sz+cx*cz, cx*sy*sz-sx*cz], [-sy, sx*cy, cx*cy]])


def place(r, t, s=(1, 1, 1)): m = np.eye(4); m[:3, :3] = rotation(np.asarray(r, "f8")) * np.asarray(s); m[:3, 3] = t; return m


def pose(bones, x=None, t=0., over=None):
    """World matrices at a moment. The feet of the two heroes are given in the world, and their knees follow."""
    def at(c, rest): i = int(t); k = t - i; return rest if c is None else c[i] * (1 - k) + c[min(i + 1, len(c) - 1)] * k
    curves = x["bones"] if x else {}; out = []; local = []; where = {b["name"]: i for i, b in enumerate(bones)}
    for b in bones:
        c = curves.get(b["name"], [None] * 9); tr, ro, sc = ([at(c[o + k], rest[k]) for k in range(3)] for o, rest in ((0, b["translation"]), (3, b["rotation"]), (6, b["scale"])))
        if x and not x["own"]: tr = tr if b["name"] == "Waist" else b["translation"]  # A motion lent by another body keeps the lengths of this one.
        if over and b["name"] in over: ro = over[b["name"]](ro)
        local.append((ro, tr, sc)); m = place(ro, tr, sc); out.append(out[b["parent"]] @ m if b["parent"] >= 0 else m)
    for side in "LR" if x and x["feet"] else "":
        a, b, c = (where.get(side + n) for n in ("Thigh", "Leg", "Foot"))
        if a is None or side + "Foot" not in curves or curves[side + "Foot"][0] is None: continue
        goal = np.array(local[c][1]) * x["size"]; u, v = (np.linalg.norm(bones[k]["translation"]) for k in (b, c)); o = out[a][:3, 3]; d = min(np.linalg.norm(goal - o), (u + v) * .9999)
        knee = np.pi - np.arccos(np.clip((u*u + v*v - d*d) / (2*u*v), -1, 1)); leg = place([0, knee, 0], bones[b]["translation"]); p = (out[a] @ leg @ place([0, 0, 0], bones[c]["translation"]))[:3, 3] - o
        p, q = p / np.linalg.norm(p), (goal - o) / np.linalg.norm(goal - o); w = np.cross(p, q); K = np.array([[0, -w[2], w[1]], [w[2], 0, -w[0]], [-w[1], w[0], 0]]); out[a][:3, :3] = (np.eye(3) + K + K @ K / (1 + p @ q)) @ out[a][:3, :3]
        out[b] = out[a] @ leg; out[c] = out[b] @ place(local[c][0], bones[c]["translation"]); below = {c}
        for i, e in enumerate(bones):
            if e["parent"] in below: out[i] = out[e["parent"]] @ place(*local[i]); below.add(i)
    return np.array(out)


def skinned(m, W):
    """Positions and normals of every mesh."""
    out = []
    for x in m["meshes"]:
        pal = x["palette"] or [0]; M = np.array([W[j] @ (m["bones"][j]["inverse"] if x["skin"] == 1 else np.eye(4)) for j in pal]); n = len(x["position"])
        if x.get("weights") is not None and len(pal) > 1:
            k = min(x["bones"].shape[1], x["weights"].shape[1]); B, w = np.clip(x["bones"][:, :k].astype(int), 0, len(pal) - 1), x["weights"][:, :k].astype("f8")
        else: B, w = np.clip(x["bones"][:, :1].astype(int), 0, len(pal) - 1) if "bones" in x else np.zeros((n, 1), int), np.ones((n, 1))
        w = w / np.maximum(w.sum(1, keepdims=True), 1e-9); S = np.einsum("nk,nkij->nij", w, M[B]); p = np.einsum("nij,nj->ni", S[:, :3, :3], x["position"]) + S[:, :3, 3]; q = np.einsum("nij,nj->ni", S[:, :3, :3], x["normal"][:, :3])
        out.append((p, q / np.maximum(np.linalg.norm(q, axis=1, keepdims=True), 1e-9)))
    return out


LIMBS = {"Shoulder": "ArmA", "ArmA": "ForeArm", "ForeArm": "Hand", "Thigh": "Leg", "Leg": "Foot"}


def borrowed(mine, theirs, W):
    """The pose of one body on another: every bone turns as much as theirs, counted from limbs that point the same way."""
    a, b = ({x["name"]: i for i, x in enumerate(k)} for k in (mine, theirs)); A, B = ([np.linalg.inv(x["inverse"]) for x in k] for k in (mine, theirs)); turn = {}; out = []
    size = A[a["Waist"]][1, 3] / B[b["Waist"]][1, 3]
    for n in (s + k for s in "LR" for k in LIMBS):
        e = n[0] + LIMBS[n[1:]]
        if not all(k in d for k in (n, e) for d in (a, b)): continue
        p, q = (M[d[e]][:3, 3] - M[d[n]][:3, 3] for M, d in ((A, a), (B, b))); p, q = p / np.linalg.norm(p), q / np.linalg.norm(q); w = np.cross(p, q); K = np.array([[0, -w[2], w[1]], [w[2], 0, -w[0]], [-w[1], w[0], 0]]); turn[n] = np.eye(3) + K + K @ K / (1 + p @ q)
    for s in "LR": turn[s + "Hand"] = turn.get(s + "ForeArm", np.eye(3))
    for i, x in enumerate(mine):
        n, up = x["name"], x["parent"]; m = (out[up] if up >= 0 else np.eye(4)) @ place(x["rotation"], x["translation"], x["scale"])
        if n in b: m[:3, :3] = W[b[n]][:3, :3] @ B[b[n]][:3, :3].T @ turn.get(n, np.eye(3)) @ A[i][:3, :3]
        if n == "Waist": m[:3, 3] = A[i][:3, 3] + (W[b[n]][:3, 3] - B[b[n]][:3, 3]) * size
        out.append(m)
    return np.array(out)
