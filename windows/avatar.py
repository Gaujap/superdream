"""Makes the optional May avatar (ios/Tools/may_avatar.py) from the installed graphics, and installs it.

  python windows/avatar.py superdream.exe [--data FOLDER] [--keep FOLDER]

The geometry is generated, only the bicycle is read from the installed graphics. Needs numpy, Pillow and brotli.
`superdream.exe --layer FILE` then checks and installs the result as a personal layer of its own.
"""
import argparse, json, os, pathlib, struct, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "ios/Tools"))


def expanded(path):
    """A file of the installed graphics without its block compression. See CompactAsset in InstalledContent.swift."""
    import brotli, numpy as np
    d = path.read_bytes()
    if d[:8] != b"SDBLOCK1": return d
    size, at, out = struct.unpack_from("<I", d, 8)[0], 12, b""
    while len(out) < size:
        mode, n = d[at], struct.unpack_from("<I", d, at + 1)[0]
        body, at, want = d[at + 5:at + 5 + n], at + 5 + n, min(4 << 20, size - len(out))
        if mode: body = brotli.decompress(body)
        if mode == 20:
            a, rows = np.frombuffer(body, np.uint8), want // 20
            body = np.cumsum(a[:rows * 20].reshape(20, rows), axis=1, dtype=np.uint8).T.tobytes() + a[rows * 20:].tobytes()
        if len(body) != want: raise ValueError(f"{path} is damaged")
        out += body
    return out


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("program", type=pathlib.Path); a.add_argument("--data", type=pathlib.Path); a.add_argument("--keep", type=pathlib.Path)
    o = a.parse_args()
    data = o.data or pathlib.Path(os.environ["LOCALAPPDATA"]) / "SuperdreamPort"
    store = next(iter(data.glob("Packs/*/active.json")), None)
    if not store: sys.exit("Start the game once to install the graphics.")
    base = store.parent / "generations" / json.loads(store.read_text())["base"]
    from may_avatar import create_layer
    with tempfile.TemporaryDirectory() as t:
        work, layer = pathlib.Path(t) / "base", o.keep or pathlib.Path(t) / "layer"
        for name in ("90", "91"):
            (work / "humans" / name).mkdir(parents=True)
            for f in (base / "humans" / name).iterdir(): (work / "humans" / name / f.name).write_bytes(expanded(f))
        layer.mkdir()
        create_layer(work, layer)
        # Whole folders are replaced, which only an archive can say.
        import prism_pack as pack
        from may_avatar import REPLACEMENTS, REVISION
        archive = pathlib.Path(t) / "May avatar.prismpack"
        pack.build("overlay", layer, archive, REVISION, base=base, replace=REPLACEMENTS)
        r = subprocess.run([o.program.resolve(), "--layer", archive], env={**os.environ, **({"SD_DATA": str(data.resolve())} if o.data else {})})
    sys.exit(r.returncode)


if __name__ == "__main__": main()
