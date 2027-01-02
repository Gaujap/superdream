"""Takes the music and the cries of Pokémon Alpha Sapphire from your own copy of the game, for the option in the pause menu.

    python windows/audio.py "Pokemon Alpha Sapphire.cci" [--out FOLDER]

The game file must be decrypted (.cci, .3ds or .cxi). Without --out the sounds go to the folder "Audio" beside your saves. Nothing is
decoded or changed: the sound data is copied into small files with the numbers of Emerald's songs and the National Dex. audio_songs.tsv
says which piece replaces which. Only Python is needed.

A file: "SDA1", then rate, samples, loop start, looped, channels, gain (float), bytes of each channel. For each channel 16 coefficients,
the decoder's state at the start and at the loop, and two unused bytes. Then the DSP-ADPCM data of each channel.
"""
import argparse, os, pathlib, struct, sys

HERE = pathlib.Path(__file__).resolve().parent
PROGRAM = 0x000400000011C500  # Alpha Sapphire, every region
CRIES, FIRST_CRY = "/a/1/0/0", 3776


class Game:
    """The files inside a 3DS game."""
    def __init__(self, path):
        f = self.f = open(path, "rb")
        f.seek(0x100)
        kind = f.read(4)
        base = 0
        if kind == b"NCSD":
            f.seek(0x120)
            base = struct.unpack("<I", f.read(4))[0] * 0x200
        f.seek(base + 0x100)
        head = f.read(0x100)
        if head[:4] != b"NCCH": raise SystemExit("This is not a game file of the 3DS.")
        self.program = struct.unpack_from("<Q", head, 0x18)[0]
        if not head[0x8F] & 4: raise SystemExit("This game file is encrypted. Decrypt it first.")
        r = base + struct.unpack_from("<I", head, 0xB0)[0] * 0x200
        f.seek(r)
        ivfc = f.read(0x60)
        level = r + (0x60 + struct.unpack_from("<I", ivfc, 8)[0] + 0xFFF) // 0x1000 * 0x1000
        f.seek(level)
        q = struct.unpack("<10I", f.read(40))
        f.seek(level + q[3]); folders = f.read(q[4])
        f.seek(level + q[7]); files = f.read(q[8])
        self.data, self.files = level + q[9], {}
        todo = [(0, "")]
        while todo:
            at, parent = todo.pop()
            _, sibling, child, file, _, n = struct.unpack_from("<6I", folders, at)
            path = parent + "/" + folders[at + 24:at + 24 + n].decode("utf-16-le") if n else parent
            if sibling != 0xFFFFFFFF: todo.append((sibling, parent))
            if child != 0xFFFFFFFF: todo.append((child, path))
            while file != 0xFFFFFFFF:
                _, after, start, size, _, n = struct.unpack_from("<IIQQII", files, file)
                self.files[path + "/" + files[file + 32:file + 32 + n].decode("utf-16-le")] = (start, size)
                file = after

    def read(self, path, start=0, size=None):
        at, n = self.files[path]
        self.f.seek(self.data + at + start)
        return self.f.read(n - start if size is None else size)

    def archive(self, path):
        """Start and size of every entry of a GARC."""
        head = self.read(path, 0, 0x40)
        size, data = struct.unpack_from("<I", head, 4)[0], struct.unpack_from("<I", head, 16)[0]
        part, n = struct.unpack("<IH", self.read(path, size + 4, 6))
        offsets = struct.unpack(f"<{n}I", self.read(path, size + 12, 4 * n))
        table = self.read(path, size + part + 12, struct.unpack("<I", self.read(path, size + part + 4, 4))[0] - 12)
        out = []
        for o in offsets:
            start, _, length = struct.unpack_from("<III", table, o + 4)
            out.append((data + start, length))
        return out


def pack(rate, samples, loop, looped, channels, gain):
    """channels: (48 bytes of coefficients and state, sound data)"""
    size = (samples + 13) // 14 * 8
    assert all(len(h) == 48 and len(d) > size - 8 for h, d in channels) and (not looped or loop < samples and loop % 14 == 0)
    return struct.pack("<4s5IfI", b"SDA1", rate, samples, loop if looped else 0, looped, len(channels), gain, size) + b"".join(h for h, _ in channels) + b"".join(d[:size].ljust(size, b"\0") for _, d in channels)


def reference(data, at):
    kind, offset = struct.unpack_from("<HxxI", data, at)
    return kind, offset


def stream(data, gain=1.0):
    """A .bcstm file with DSP-ADPCM."""
    assert data[:4] == b"CSTM" and data[4:6] == b"\xff\xfe"
    parts = {k: o for k, o in (reference(data, 0x14 + 12 * i) for i in range(struct.unpack_from("<H", data, 0x10)[0]))}
    info = parts[0x4000] + 8
    at = info + reference(data, info)[1]
    codec, looped, count, _, rate, loop, samples, blocks, size, per, last, _, padded = struct.unpack_from("<4B9I", data, at)
    start = parts[0x4002] + 8 + reference(data, at + 0x30)[1]
    assert codec == 2, "another codec"
    table = info + reference(data, info + 16)[1]
    heads = []
    for c in range(count):
        entry = table + reference(data, table + 4 + 8 * c)[1]
        entry += reference(data, entry)[1]
        heads.append(data[entry:entry + 46] + b"\0\0")
    row = size * count
    sound = [b"".join(data[start + b * row + c * size:][:size] for b in range(blocks - 1)) + data[start + (blocks - 1) * row + c * padded:][:last] for c in range(count)]
    return pack(rate, samples, loop, looped, list(zip(heads, sound)), gain)


def wave(data, gain=1.0):
    """A .bcwav file with DSP-ADPCM."""
    assert data[:4] == b"CWAV"
    parts = {k: o for k, o in (reference(data, 0x14 + 12 * i) for i in range(struct.unpack_from("<H", data, 0x10)[0]))}
    info = parts[0x7000] + 8
    codec, looped, rate, loop, samples = struct.unpack_from("<BBxxIII", data, info)
    assert codec == 2, "another codec"
    table, channels = info + 0x14, []
    for c in range(struct.unpack_from("<I", data, table)[0]):
        entry = table + reference(data, table + 4 + 8 * c)[1]
        sound = parts[0x7001] + 8 + reference(data, entry)[1]
        state = entry + reference(data, entry + 8)[1]
        channels.append((data[state:state + 46] + b"\0\0", data[sound:]))
    return pack(rate, samples, loop, looped, channels, gain)


def first_wave(archive):
    """The first sound of a .bcwar file."""
    assert archive[:4] == b"CWAR"
    parts = {k: o for k, o in (reference(archive, 0x14 + 12 * i) for i in range(struct.unpack_from("<H", archive, 0x10)[0]))}
    return archive[parts[0x6801] + 8 + reference(archive, parts[0x6800] + 12)[1]:]


def songs():
    """(number in Emerald, name there, file in Alpha Sapphire, gain)"""
    for line in (HERE / "audio_songs.tsv").read_text("utf-8").splitlines():
        if line and not line.startswith("#"):
            number, name, source, gain = line.split("\t")[:4]
            yield int(number), name, source, float(gain)


def cries():
    """(number in the National Dex, place in the archive, gain)"""
    for line in (HERE / "audio_cries.tsv").read_text("utf-8").splitlines():
        if line and not line.startswith("#"):
            number, place, gain = line.split("\t")[:3]
            yield int(number), int(place), float(gain)


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("game"); a.add_argument("--out")
    o = a.parse_args()
    out = pathlib.Path(o.out) if o.out else pathlib.Path(os.environ["LOCALAPPDATA"]) / "SuperdreamPort/Audio"
    game = Game(o.game)
    if game.program != PROGRAM: raise SystemExit("This is not Pokémon Alpha Sapphire.")
    out.mkdir(parents=True, exist_ok=True)
    wanted, total = {}, 0
    def write(name, data):
        nonlocal total
        part = out / (name + ".new")
        part.write_bytes(data)
        part.replace(out / name)
        wanted[name] = total = total + len(data)
    for number, _, source, gain in songs():
        write(f"m{number}.sda", stream(game.read(f"/sound/{source}.dspadpcm.bcstm"), gain))
    entries = game.archive(CRIES)
    for number, place, gain in cries():
        write(f"c{number}.sda", wave(first_wave(game.read(CRIES, *entries[FIRST_CRY + place])), gain))
    for old in out.glob("[mc]*.sda"):  # from an earlier version of the tables
        if old.name not in wanted: old.unlink()
    print(f"{len(wanted)} sounds, {total / 1e6:.0f} MB in {out}")


if __name__ == "__main__":
    main()
