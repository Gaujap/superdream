"""Reads the files of a decrypted 3DS game (.cci). Nothing that comes out of it belongs in a repository."""
import glob, os, struct

def jeu(nom):
    """A path, or a part of the name of a game in the folder SD_3DS."""
    return nom if os.path.isfile(nom) else glob.glob(glob.escape(os.environ.get("SD_3DS", os.path.expanduser("~/Games/3DS/Jeux"))) + f"/*{nom}*.cci")[0]


class RomFS:
    def __init__(self, nom):
        self.f = f = open(jeu(nom), "rb"); f.seek(0x120); b = struct.unpack("<I", f.read(4))[0] * 0x200
        f.seek(b + 0x1B0); r = b + struct.unpack("<I", f.read(4))[0] * 0x200; f.seek(r); h = f.read(0x60)
        self.base = l3 = r + (0x60 + struct.unpack_from("<I", h, 8)[0] + 0xfff) // 0x1000 * 0x1000
        f.seek(l3); q = struct.unpack("<10I", f.read(40)); f.seek(l3 + q[7]); F = f.read(q[8]); f.seek(l3 + q[3]); D = f.read(q[4]); self.data = l3 + q[9]; self.files = {}
        pile = [(0, "")]
        while pile:
            o, p = pile.pop(); _, sb, c, fi, _, nl = struct.unpack_from("<6I", D, o); nm = D[o+24:o+24+nl].decode("utf-16-le"); q2 = p + "/" + nm if nm else p
            if sb != 0xffffffff: pile.append((sb, p))
            if c != 0xffffffff: pile.append((c, q2))
            while fi != 0xffffffff:
                _, s2, do, dl, _, ln = struct.unpack_from("<IIQQII", F, fi); self.files[q2 + "/" + F[fi+32:fi+32+ln].decode("utf-16-le")] = (do, dl); fi = s2
    def read(self, path, start=0, size=None):
        o, n = self.files[path]; self.f.seek(self.data + o + start); return self.f.read(n - start if size is None else size)


class Garc:
    """Archive GARC dans un RomFS. g[i] : premier sous-fichier, décompressé."""
    def __init__(self, fs, path):
        self.fs, self.path = fs, path; h = fs.read(path, 0, 0x40); assert h[:4] == b"CRAG", h[:8]
        hs, _, ver, _, self.data = struct.unpack_from("<IHHII", h, 4); fatb_o = hs
        fato = fs.read(path, hs, 12); fs_size, n = struct.unpack_from("<IH", fato, 4); offs = struct.unpack(f"<{n}I", fs.read(path, hs + 12, 4 * n))
        fb = hs + fs_size; fbs = struct.unpack_from("<I", fs.read(path, fb, 12), 4)[0]; B = fs.read(path, fb + 12, fbs - 12); self.e = []
        for o in offs:
            bits = struct.unpack_from("<I", B, o)[0]; o += 4; s = []
            for b in range(32):
                if bits >> b & 1: s.append(struct.unpack_from("<III", B, o)); o += 12
            self.e.append(s)
    def __len__(self): return len(self.e)
    def raw(self, i, k=0): a, _, n = self.e[i][k]; return self.fs.read(self.path, self.data + a, n)
    def __getitem__(self, i):
        d = self.raw(i); return lz11(d) if d[:1] == b"\x11" else d


def _lz11(d, out, p):
    n, o = len(out), 0
    while o < n:
        fl = d[p]; p += 1
        for b in range(7, -1, -1):
            if o >= n: break
            if not fl >> b & 1: out[o] = d[p]; o += 1; p += 1; continue
            a = int(d[p]); q = a >> 4
            if q == 0: l = ((a & 15) << 4 | int(d[p+1]) >> 4) + 0x11; s = ((int(d[p+1]) & 15) << 8 | int(d[p+2])) + 1; p += 3
            elif q == 1: l = ((a & 15) << 12 | int(d[p+1]) << 4 | int(d[p+2]) >> 4) + 0x111; s = ((int(d[p+2]) & 15) << 8 | int(d[p+3])) + 1; p += 4
            else: l = q + 1; s = ((a & 15) << 8 | int(d[p+1])) + 1; p += 2
            for _ in range(min(l, n - o)): out[o] = out[o - s]; o += 1


try:
    from numba import njit
    _lz11 = njit(cache=True)(_lz11)
except ImportError: pass  # About a hundred times slower, but the same result.


def lz11(d):
    import numpy as np
    n = d[1] | d[2] << 8 | d[3] << 16; p = 4
    if not n: n = struct.unpack_from("<I", d, 4)[0]; p = 8
    out = np.empty(n, np.uint8); _lz11(np.frombuffer(d, np.uint8), out, p); return out.tobytes()
