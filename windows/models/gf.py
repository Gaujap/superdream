"""Readers for the models, textures and motions of the 3DS games (GFModel, GFTexture, GFMotion). Format notes: SPICA by gdkchan."""
import struct
import numpy as np


def container(b):
    n = struct.unpack_from("<H", b, 2)[0]; o = struct.unpack_from(f"<{n+1}I", b, 4)
    return [b[x:y] for x, y in zip(o, o[1:])]


class R:
    def __init__(s, b, p=0): s.b, s.p = b, p
    def get(s, f):
        v = struct.unpack_from("<" + f, s.b, s.p); s.p += struct.calcsize("<" + f); return v if len(v) > 1 else v[0]
    def text(s, n): v = s.b[s.p:s.p+n].split(b"\0")[0].decode("ascii", "replace"); s.p += n; return v
    def small(s): return s.text(s.get("B"))
    def pad(s): s.p = (s.p + 15) & ~15
    def section(s): name = s.text(8); n, _ = s.get("2I"); return name, n, s.p


def commands(words):
    out, p = {}, 0; seq = []
    while p + 1 < len(words):
        v, h = words[p], words[p+1]; p += 2; i, more, step = h & 0xffff, h >> 20 & 0x7ff, h >> 31
        seq.append((i, v))
        for k in range(more): seq.append((i + (k + 1 if step else 0), words[p])); p += 1
        p += p & 1
    for i, v in seq: out.setdefault(i, []).append(v)
    return out


def f24(v):
    if not v & 0x7fffff: return 0.0
    return struct.unpack("<f", struct.pack("<I", ((v >> 16 & 0x7f) + 64) << 23 | (v & 0xffff) << 7 | (v >> 23 & 1) << 31))[0]


KINDS = {0: "i1", 1: "u1", 2: "<i2", 3: "<f4"}
NAMES = ["position", "normal", "tangent", "color", "uv0", "uv1", "uv2", "bones", "weights"]
SCALES = {"normal": 1/127, "tangent": 1/127, "color": 1/255, "weights": 1/255}


def model(b):
    r = R(b); magic, _ = r.get("2I"); assert magic == 0x15122117, hex(magic); r.pad(); r.section()
    def table(): return [(r.get("I"), r.text(0x40)) for _ in range(r.get("I"))]
    shaders, textures, materials, meshes = table(), table(), table(), table()
    m = {"textures": [t[1] for t in textures], "box": r.get("8f"), "transform": np.array(r.get("16f")).reshape(4, 4)}
    n, o = r.get("2I"); r.p += 8 + n + o
    bones = r.get("I"); r.p += 12; m["bones"] = []
    for _ in range(bones):
        name, parent, flags = r.small(), r.small(), r.get("B"); v = r.get("9f")
        m["bones"].append({"name": name, "parent": parent, "flags": flags, "scale": v[:3], "rotation": v[3:6], "translation": v[6:]})
    r.pad(); n, size = r.get("2I"); r.pad(); r.p += n * (16 + size); r.pad()
    m["materials"] = [material(r) for _ in materials]; m["meshes"] = [x for _ in meshes for x in mesh(r)]
    return m


def material(r):
    _, size, at = r.section()
    def name(): r.get("I"); return r.small()
    m = {"name": name(), "shader": name(), "vertex": name(), "fragment": name()}; r.p += 12 + 4
    m["bump"] = r.get("b"); m["constants"] = r.get("6B"); r.get("B")
    m["colors"] = np.frombuffer(r.b, "u1", 48, r.p).reshape(12, 4); r.p += 48
    r.p += 4 * 4 + 16 + 8 + 12 + 24 + 4 + 16
    m["units"] = []; n = r.get("I")
    if n > 3: raise ValueError(f"{m['name']}: {n} texture units")
    for _ in range(n):
        u = {"texture": name()}; u["unit"], u["mapping"] = r.get("2B"); u["scale"] = r.get("2f"); u["rotation"] = r.get("f"); u["move"] = r.get("2f")
        u["wrap"] = r.get("2I"); r.get("3I"); m["units"].append(u)
    r.pad(); n, m["priority"], _, m["layer"] = r.get("4I"); r.p += 16
    m["commands"] = commands(struct.unpack_from(f"<{n//4}I", r.b, r.p)); r.p = at + size; return m


def mesh(r):
    _, size, at = r.section(); r.get("I"); name = r.text(0x40); r.get("I"); r.get("8f"); count, _ = r.get("2I"); r.p += 16; lists = []
    while True:
        n, i, total, _ = r.get("4I"); lists.append(commands(struct.unpack_from(f"<{n//4}I", r.b, r.p))); r.p += n
        if i >= total - 1: break
    subs = []
    for _ in range(count):
        r.get("I"); mat = r.text(r.get("I")); n = r.get("B"); pal = r.b[r.p:r.p+n]; r.p += 31; subs.append((mat, list(pal), *r.get("4I")))
    out = []
    for k, (mat, pal, verts, inds, vsize, isize) in enumerate(subs):
        a, c = lists[k*3], lists[k*3+2]; stride = a[0x205][0] >> 16 & 255
        v = np.frombuffer(r.b, "u1", verts * stride, r.p).reshape(verts, stride); r.p += vsize
        raw = r.b[r.p:r.p+isize]; r.p += isize
        fmt = a[0x201][0] | a[0x202][0] << 32; order = a[0x204][0] | (a[0x205][0] & 0xffff) << 32
        perm = a.get(0x2bb, [0])[0] | a.get(0x2bc, [0])[0] << 32; total = a[0x205][0] >> 28; x = {"name": name, "material": mat, "palette": pal}; p = 0
        for i in range(total):
            s = order >> 4 * i & 15
            if s > 11: p += (s - 11) * 4; continue
            f = fmt >> 4 * s & 15; kind, n = KINDS[f & 3], (f >> 2) + 1; w = np.dtype(kind).itemsize
            if w > 1: p = (p + w - 1) // w * w
            d = np.frombuffer(v[:, p:p+w*n].tobytes(), kind).reshape(verts, n); p += w * n; key = NAMES[perm >> 4 * s & 15]
            x[key] = d.copy() if key == "bones" else d.astype("f4") * (SCALES.get(key, 1) if w == 1 else 1)
        # Attributes that are the same for all vertices.
        idx, dat = a.get(0x232, []), [w for q in (0x233, 0x234, 0x235) for w in a.get(q, [])]
        fixed = list(zip(a.get(0x233, []), a.get(0x234, []), a.get(0x235, [])))
        for i, q in zip(idx, fixed):
            w = [f24(q[2] & 0xffffff), f24((q[2] >> 24 | q[1] << 8) & 0xffffff), f24((q[1] >> 16 | q[0] << 16) & 0xffffff), f24(q[0] >> 8)]
            key = NAMES[perm >> 4 * i & 15]
            if key not in x: x[key] = np.tile(np.array(w, "f4") , (verts, 1)); x[key + "_fixed"] = True
        wide = c[0x227][0] >> 31; x["indices"] = np.frombuffer(raw, "<u2" if wide else "u1")[:inds].astype("i4"); x["primitive"] = c.get(0x25e, [0])[0] >> 8 & 3
        i = x["indices"]
        if x["primitive"] == 1 and len(i) > 2:  # A strip.
            q = np.stack([i[:-2], i[1:-1], i[2:]], 1); q[1::2] = q[1::2][:, [1, 0, 2]]; i = q[(q[:, 0] != q[:, 1]) & (q[:, 1] != q[:, 2]) & (q[:, 0] != q[:, 2])].reshape(-1)
        elif x["primitive"] == 2 and len(i) > 2: i = np.stack([np.full(len(i) - 2, i[0]), i[1:-1], i[2:]], 1).reshape(-1)
        x["indices"] = i; out.append(x)
    r.p = at + size; return out


# Textures
ORDER = np.array([sum(((x >> b & 1) << 2*b) | ((y >> b & 1) << 2*b+1) for b in range(3)) for y in range(8) for x in range(8)])
ETC = np.array([[2, 8], [5, 17], [9, 29], [13, 42], [18, 60], [24, 80], [33, 106], [47, 183]])


def untile(d, w, h):
    t = d.reshape(h//8, w//8, 64, -1)[:, :, ORDER]; return t.reshape(h//8, w//8, 8, 8, -1).swapaxes(1, 2).reshape(h, w, -1)


def etc(raw, w, h, alpha):
    q = np.frombuffer(raw, "<u8")[:w*h//16*(2 if alpha else 1)]; a = q[::2] if alpha else None; c = q[1::2] if alpha else q; n = len(c)
    g = lambda s, k: (c >> np.uint64(s) & np.uint64((1 << k) - 1)).astype("i4")
    diff, flip = g(33, 1), g(32, 1); base = np.zeros((n, 2, 3), "i4")
    for i, s in enumerate((56, 48, 40)):
        v5, d3 = g(s+3, 5), g(s, 3); d3 = np.where(d3 > 3, d3 - 8, d3); e = np.clip(v5 + d3, 0, 31); f = lambda v: v << 3 | v >> 2
        base[:, 0, i] = np.where(diff, f(v5), g(s+4, 4) * 17); base[:, 1, i] = np.where(diff, f(e), g(s, 4) * 17)
    table = np.stack([g(37, 3), g(34, 3)], 1); out = np.zeros((n, 4, 4, 4), "u1"); out[..., 3] = 255
    for y in range(4):
        for x in range(4):
            k = x*4 + y; half = np.where(flip, y >= 2, x >= 2).astype(int); sign, big = g(k+16, 1), g(k, 1)
            m = ETC[table[np.arange(n), half], big] * np.where(sign, -1, 1)
            out[:, y, x, :3] = np.clip(base[np.arange(n), half] + m[:, None], 0, 255)
            if alpha: out[:, y, x, 3] = (a >> np.uint64(4*k) & np.uint64(15)).astype("i4") * 17
    z = out.reshape(h//8, w//8, 2, 2, 4, 4, 4).transpose(0, 2, 4, 1, 3, 5, 6); return z.reshape(h, w, 4)


def texture(b):
    r = R(b); magic, _ = r.get("2I"); assert magic == 0x15041213, hex(magic); r.section(); n = r.get("I"); r.p += 12; name = r.text(0x40)
    w, h, f, _ = r.get("4H"); r.p += 16; raw = b[r.p:r.p+n]
    if f in (0x2a, 0x2b): return name, etc(raw, w, h, f == 0x2b)
    bits = {2: 16, 3: 24, 4: 32, 0x16: 16, 0x17: 16, 0x23: 16, 0x24: 16, 0x25: 8, 0x26: 8, 0x27: 8, 0x28: 4, 0x29: 4}[f]
    d = np.frombuffer(raw, "u1")[:w*h*bits//8]
    if bits == 4: d = np.stack([d & 15, d >> 4], 1).reshape(-1)
    t = untile(d, w, h).astype("i4"); o = np.full((h, w, 4), 255, "i4")
    if bits == 16: v = t[..., 0] | t[..., 1] << 8
    if f == 2: o[..., 0], o[..., 1], o[..., 2] = (v >> 11) * 255 // 31, (v >> 5 & 63) * 255 // 63, (v & 31) * 255 // 31
    elif f == 3: o[..., :3] = t[..., ::-1]
    elif f == 4: o[:] = t[..., ::-1]
    elif f == 0x16: o[:] = np.stack([v >> 12, v >> 8 & 15, v >> 4 & 15, v & 15], -1) * 17
    elif f == 0x17: o[..., 0], o[..., 1], o[..., 2], o[..., 3] = (v >> 11) * 255 // 31, (v >> 6 & 31) * 255 // 31, (v >> 1 & 31) * 255 // 31, (v & 1) * 255
    elif f == 0x23: o[..., :3], o[..., 3] = t[..., 1:2], t[..., 0]
    elif f == 0x24: o[..., 0], o[..., 1] = t[..., 1], t[..., 0]
    elif f == 0x25: o[..., :3] = t
    elif f == 0x26: o[..., 3] = t[..., 0]
    elif f == 0x27: o[..., :3], o[..., 3] = (t >> 4) * 17, (t[..., 0] & 15) * 17
    elif f == 0x28: o[..., :3] = t * 17
    else: o[..., 3] = t[..., 0] * 17
    return name, o.astype("u1")


# Motions
def curve(r, kind, frames):
    """Values at each frame, or None when the motion does not touch this element."""
    if kind == 3: return np.full(frames + 1, r.get("f"))
    if kind not in (4, 5): return None
    n = r.get("I"); wide = frames > 255; t = np.frombuffer(r.b, "<u2" if wide else "u1", n, r.p).astype("f8"); r.p += n * (2 if wide else 1); r.p = (r.p + 3) & ~3
    if kind & 1: q = np.frombuffer(r.b, "<f4", 2*n, r.p).reshape(n, 2).astype("f8"); r.p += 8*n
    else:
        vs, vo, ss, so = r.get("4f"); q = np.frombuffer(r.b, "<u2", 2*n, r.p).reshape(n, 2) / 65535 * [vs, ss] + [vo, so]; r.p += 4*n
    x = np.arange(frames + 1); i = np.clip(np.searchsorted(t, x, "right") - 1, 0, max(n - 2, 0))
    if n == 1: return np.full(frames + 1, q[0, 0])
    a, b = t[i], t[i+1]; d = np.maximum(b - a, 1e-9); u = np.clip((x - a) / d, 0, 1); v0, m0, v1, m1 = q[i, 0], q[i, 1], q[i+1, 0], q[i+1, 1]
    return (2*u**3 - 3*u*u + 1)*v0 + (u**3 - 2*u*u + u)*d*m0 + (3*u*u - 2*u**3)*v1 + (u**3 - u*u)*d*m1


def motion(b):
    if len(b) < 20: return None
    magic, n = struct.unpack_from("<2I", b)
    if magic != 0x00060000: return None
    s = {k: (size, at) for k, size, at in (struct.unpack_from("<3I", b, 8 + 12*i) for i in range(n))}; r = R(b, s[0][1])
    frames, loop, _ = r.get("IHH"); m = {"frames": frames, "loop": loop & 1, "bones": {}, "materials": [], "visible": {}}
    def names(): c, size = r.get("iI"); p = r.p; v = [r.small() for _ in range(c)]; r.p = p + size; return v
    if 1 in s:
        r.p = s[1][1]
        for name in names():
            flags, size = r.get("2I"); end = r.p + size; m["bones"][name] = (not flags >> 31, [curve(r, flags >> 3*k & 7, frames) for k in range(9)]); r.p = end
    if 3 in s:
        r.p = s[3][1]; n, size = r.get("iI"); counts = r.get(f"{n}I") if n > 1 else (r.get("I"),); p = r.p; nm = [r.small() for _ in range(n)]; r.p = p + size
        for name, c in zip(nm, counts):
            for _ in range(c):
                unit, flags, size = r.get("3I"); end = r.p + size; m["materials"].append((name, unit, [curve(r, flags >> 3*k & 7, frames) for k in range(5)])); r.p = end
    if 6 in s:
        r.p = s[6][1]
        for name in names(): bits = np.frombuffer(r.b, "u1", (frames + 8) // 8, r.p); r.p += (frames + 8) // 8; m["visible"][name] = np.unpackbits(bits, bitorder="little")[:frames + 1]
    return m
