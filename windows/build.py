"""Build the Windows port. Usage: python windows/build.py [module ...] [--check] [-j N]

Every directory in windows/Shims/<Name> is one Swift module that stands in for
the Apple framework of that name. Optional parts of a shim directory:
  *.swift            module sources
  deps.txt           names of modules it imports, one per line
  native/*.c|*.cpp   C/C++ compiled into the same static library
  include/           C headers + module.modulemap, visible to this module and importers
  link.txt           extra system libraries, one per line
Two modules are programs: Classic (superdream-classic.exe) and Host
(superdream.exe). They are linked into <out>/bin with the DLLs they need.
Sources below ios/ first pass through transform.py, which rewrites what needs an
Objective-C runtime. Originals stay untouched and diagnostics point to them.
--check only type-checks Swift and writes diagnostics to build/log/<module>.txt.
"""
import argparse, json, os, pathlib, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import draco, transform

REPO = pathlib.Path(__file__).resolve().parents[1]
IOS = REPO / "ios"
SHIMS = REPO / "windows/Shims"
LOCAL = pathlib.Path(os.environ.get("SD_LOCAL", REPO / ".local/windows")).resolve()
OUT = pathlib.Path(os.environ.get("SD_OUT", LOCAL / "build")).resolve()
LOG = OUT / "log"

ZLIB_UNITS = ["adler32.c", "compress.c", "crc32.c", "deflate.c", "inffast.c", "inflate.c", "inftrees.c", "trees.c", "uncompr.c", "zutil.c"]


def environment():
    env_cmd = LOCAL / "env.cmd"
    if not env_cmd.is_file():
        sys.exit(f"{env_cmd} is missing. Run: python windows/setup.py")
    cache = OUT / "env.json"
    if not cache.exists() or env_cmd.stat().st_mtime > cache.stat().st_mtime:
        text = subprocess.run(f'"{env_cmd}" set', shell=True, capture_output=True, text=True, errors="replace").stdout
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps(dict(l.split("=", 1) for l in text.splitlines() if "=" in l)))
    return json.loads(cache.read_text())


def vulkan_dir():
    for candidate in (os.environ.get("VULKAN_SDK"), LOCAL / "vulkan"):
        if candidate and (pathlib.Path(candidate) / "Include/vulkan/vulkan.h").is_file():
            return pathlib.Path(candidate)
    if (LOCAL / "env.cmd").is_file():
        vk = environment().get("VULKAN_SDK")
        if vk and (pathlib.Path(vk) / "Include/vulkan/vulkan.h").is_file():
            return pathlib.Path(vk)
    return LOCAL / "vulkan"


def vulkan_bin():
    return vulkan_dir() / "Bin"


class Module:
    def __init__(self, name, swift=(), native=(), deps=(), include=(), flags=(), cflags=(), link=(), exe=None, files=(), manifest=None, prepare=None):
        self.name, self.swift, self.native = name, list(swift), list(native)
        self.deps, self.include, self.flags = list(deps), list(include), list(flags)
        self.cflags, self.link = list(cflags), list(link)
        self.exe, self.files = exe, list(files)  # program name, files copied beside it
        self.manifest = manifest  # embedded application manifest
        self.prepare = prepare  # called first, to fetch sources


def lines(path):
    return [l.strip() for l in path.read_text().splitlines() if l.strip()] if path.exists() else []


def modules():
    found = {}
    def add(*a, **k):
        m = Module(*a, **k)
        found[m.name] = m
    for d in sorted(p for p in SHIMS.iterdir() if p.is_dir()):
        add(d.name, sorted(d.glob("*.swift")), sorted([*d.glob("native/*.c"), *d.glob("native/*.cpp")]),
            lines(d / "deps.txt"), [d / "include"] if (d / "include").is_dir() else [], link=lines(d / "link.txt"))
    add("zlib", native=[LOCAL / "zlib/src" / f for f in ZLIB_UNITS], include=[LOCAL / "zlib/include"])
    found["Compression"].cflags += ["-I", LOCAL / "brotli/c/include", "-I", LOCAL / "brotli/c", "-I", LOCAL / "lzfse/src"]
    found["Metal"].cflags += ["-I", vulkan_dir() / "Include"]
    shims = list(found)
    core = IOS / "Platform/Core"
    mgba = LOCAL / "mgba/mgba-0.10.5"
    mgba_build = LOCAL / "mgba-build"
    add("Driver", native=[REPO / "windows/Audio/GameSound.c"], include=[core],
        cflags=["-I", mgba / "include", "-I", mgba_build / "include", "-DBUILD_STATIC", "-DHAVE_SETLOCALE", "-DHAVE_STRDUP", "-DM_CORE_GB", "-DM_CORE_GBA", "-DNOMINMAX", "-DUNICODE", "-D_UNICODE", "-DWIN32_LEAN_AND_MEAN"],
        link=[mgba_build / "mgba.lib", "ws2_32", "shlwapi", "shell32", "ole32", "uuid"])
    add("PlatformKit", sorted((IOS / "Platform/Engine").glob("*.swift")), deps=[s for s in shims if s in ("simd", "CryptoKit", "ImageIO", "CoreGraphics", "os")], include=[core])
    for name in ("MetalCore", "Meadow"):
        add(name, sorted((IOS / "Rendering" / name).glob("*.swift")), deps=[s for s in shims if s in ("simd", "Metal")] + (["MetalCore"] if name == "Meadow" else []))
    cartridge = REPO / "windows/CartridgeUI"
    console = IOS / "Console"
    originals = [console / f"{n}.swift" for n in ("Package", "InstalledContent", "ContentStore", "PackDownload", "PersonalArtwork", "Library/DeckShell")]
    add("CartridgeUI", [*sorted(cartridge.glob("*.swift")), *originals], sorted(cartridge.glob("native/*.c")),
        ["PlatformKit", *shims], [core, cartridge / "include"], ["-D", "CONSOLE_MODULE"], link=["bcrypt"])
    glb = IOS / "Import/GLB"
    add("DracoBridge", native=[*draco.UNITS, glb / "DracoBridge.cpp"], include=[glb], cflags=draco.FLAGS, prepare=draco.prepare)
    add("ModelImport", sorted(glb.glob("*.swift")), deps=["DracoBridge"] + [s for s in shims if s not in ("UIKit", "MetalKit", "AVFAudio")])
    emerald = IOS / "Packages/Emerald"
    emerald_win = REPO / "windows/Emerald"
    names = [l for l in lines(emerald / "Sources.txt")]
    support = ["Package.swift", *json.loads((emerald / "package.json").read_text())["support"]]
    add("Emerald", [emerald / "Sources" / n for n in names if n.endswith(".swift")] + [emerald / n for n in support]
        + sorted(emerald_win.glob("*.swift")),
        [emerald_win / "Packs.c" if n == "Packs.c" else emerald / "Sources" / n for n in names if n.endswith(".c")],
        ["CartridgeUI", "PlatformKit", "MetalCore", "Meadow", "ModelImport", *shims], [core, emerald_win / "include"],
        ["-D", "EMERALD_PACKAGE", "-I", emerald / "Sources", "-import-objc-header", emerald_win / "include/GameBridge.h"],
        ["-I", core, "-I", emerald / "Sources"])
    classic, sdl = REPO / "windows/host/classic", LOCAL / "sdl/SDL3-3.4.22"
    windows = ["user32", "gdi32", "bcrypt", "advapi32"]
    host = REPO / "windows/host"
    add("Classic", native=sorted(classic.glob("*.c")), include=[core, sdl / "include"], cflags=found["Driver"].cflags,
        link=[*found["Driver"].link, sdl / "lib/x64/SDL3.lib", *windows], exe="superdream-classic.exe", files=[sdl / "lib/x64/SDL3.dll"])
    add("Host", sorted(host.glob("*.swift")), [*sorted(host.glob("*.c")), classic / "tape.c"],
        ["Emerald", "CartridgeUI", "Driver", "PlatformKit", *shims], [core, host / "include", sdl / "include"],
        link=[sdl / "lib/x64/SDL3.lib", *windows, "comctl32", "comdlg32"], exe="superdream.exe",
        files=[sdl / "lib/x64/SDL3.dll"], manifest=host / "superdream.manifest")
    return found


def closure(mods, name, seen=None):
    seen = {} if seen is None else seen
    for d in mods[name].deps:
        if d in mods and d not in seen:
            closure(mods, d, seen)
            seen[d] = True
    return list(seen)


def run(command, log, env, cwd=None):
    path = next(v for k, v in env.items() if k.upper() == "PATH")
    command = [shutil.which(command[0], path=path) or command[0], *command[1:]]
    p = subprocess.run([str(c) for c in command], env=env, cwd=cwd, capture_output=True, text=True, errors="replace")
    log.parent.mkdir(parents=True, exist_ok=True)
    log.write_text(p.stdout + p.stderr, encoding="utf-8")
    return p.returncode


def newest(paths):
    return max((pathlib.Path(p).stat().st_mtime for p in paths), default=0)


def link(mods, name, objects, env):
    m, folder = mods[name], OUT / "bin"
    folder.mkdir(parents=True, exist_ok=True)
    parts = [mods[d] for d in [name, *reversed(closure(mods, name))]]
    libraries = dict.fromkeys(pathlib.Path(l).as_posix() if "." in str(l) else f"-l{l}" for p in parts for l in p.link)
    archives = [OUT / "lib" / f"{p.name}.lib" for p in parts[1:] if p.swift or p.native]
    flags = ["/SUBSYSTEM:WINDOWS", "/DEBUG", f"/PDB:obj/{name}/{name}.pdb", "/OPT:REF"]
    if m.manifest:
        manifest_copy = OUT / "obj" / name / m.manifest.name
        shutil.copy2(m.manifest, manifest_copy)
        flags += ["/MANIFEST:EMBED", f"/MANIFESTINPUT:obj/{name}/{m.manifest.name}"]
    target = folder / m.exe
    swift = any(p.swift for p in parts)
    if swift:
        flags.append("/ENTRY:mainCRTStartup")  # Swift's @main is a console entry point
    else:
        libraries = [l[2:] + ".lib" if l.startswith("-l") else l for l in libraries]
    words = [*(pathlib.Path(o).as_posix() for o in [*objects, *archives]), *libraries]
    response = OUT / "obj" / name / "link.rsp"
    response.write_text("\n".join(f'"{w}"' for w in words), encoding="utf-8")
    command = ["swiftc", f"@obj/{name}/link.rsp", *(x for f in flags for x in ("-Xlinker", f)), "-o", f"bin/{m.exe}"] if swift else \
        ["link", "/nologo", "/MACHINE:X64", f"@obj/{name}/link.rsp", *flags, f"/OUT:bin/{m.exe}"]
    r = run(command, LOG / f"{name}.link.txt", env, cwd=OUT)
    for f in [] if r else m.files:
        shutil.copy2(f, folder)
    return r, f"linked {target}" if not r else f"link failed, see {LOG / (name + '.link.txt')}"


def build(mods, name, check, jobs, env):
    m = mods[name]
    if m.prepare: m.prepare()
    lib, out = OUT / "lib", OUT / "obj" / name
    lib.mkdir(parents=True, exist_ok=True); out.mkdir(parents=True, exist_ok=True)
    deps = closure(mods, name)
    includes = [i for n in [name, *deps] for i in mods[n].include]
    heads = [h for i in includes for h in pathlib.Path(i).glob("*") if h.is_file()]
    target = OUT / "bin" / m.exe if m.exe else lib / f"{name}.lib"
    sources = [transform.transform(s, OUT / "src") for s in m.swift]
    changed = [transform.__file__] if sources != m.swift else []
    inputs = [*m.swift, *changed, *m.native, *heads, *(lib / f"{d}.lib" for d in deps if (lib / f"{d}.lib").exists())]
    if not check and target.exists() and target.stat().st_mtime > newest(inputs):
        return 0, "up to date"
    objects = []
    def compile_c(src):
        obj = out / (src.name + ".obj")
        objects.append(obj)
        if obj.exists() and obj.stat().st_mtime > newest([src, *heads]):
            return 0
        kind = ["-std=c++20"] if src.suffix in (".cpp", ".cc") else ["-std=gnu17"]
        return run(["clang", "-c", *kind, "-O2", "-D_DLL", "-D_MT", "-Xclang", "--dependent-lib=msvcrt", "-D_CRT_SECURE_NO_WARNINGS", "-D_USE_MATH_DEFINES",
                    *m.cflags, *(x for i in includes for x in ("-I", i)), "-I", src.parent, src, "-o", obj], LOG / f"{name}.{src.name}.txt", env)
    with ThreadPoolExecutor(jobs) as pool:
        bad = [s.name for s, r in zip(m.native, pool.map(compile_c, m.native)) if r]
    if bad and not check:
        return 1, "C/C++ failed: " + ", ".join(bad)
    if m.swift:
        response = out / "sources.rsp"
        response.write_text("\n".join(f'"{s.as_posix()}"' for s in sources), encoding="utf-8")
        flags = ["swiftc", "-swift-version", "5", "-module-name", name, "-parse-as-library", "-static", "-I", lib, "-suppress-warnings",
                 *(x for i in includes for x in ("-I", i)), *m.flags, "-j", str(jobs)]
        if check:
            r = run([*flags, "-typecheck", "-continue-building-after-errors", f"@{response}"], LOG / f"{name}.txt", env)
            count = (LOG / f"{name}.txt").read_text("utf-8").count("error:")
            return r, f"{count} error lines, see {LOG / (name + '.txt')}"
        r = run([*flags, "-O", "-wmo", "-num-threads", str(jobs), "-emit-module", "-emit-module-path", f"lib/{name}.swiftmodule",
                 "-emit-library", "-o", f"obj/{name}/{name}.swift.lib", f"@obj/{name}/sources.rsp"], LOG / f"{name}.txt", env, cwd=OUT)
        if r:
            return r, f"Swift failed, see {LOG / (name + '.txt')}"
        objects.append(out / f"{name}.swift.lib")
    if m.exe:
        return (1, "C/C++ failed: " + ", ".join(bad)) if check and bad else (0, "checked") if check else link(mods, name, objects, env)
    r = run(["lib", "/nologo", f"/out:{target}", *objects], LOG / f"{name}.lib.txt", env)
    return r, "built"


def main():
    a = argparse.ArgumentParser()
    a.add_argument("module", nargs="*"); a.add_argument("--check", action="store_true")
    a.add_argument("-j", type=int, default=4); a.add_argument("--list", action="store_true")
    o = a.parse_args()
    mods, env = modules(), environment()
    if o.list:
        for m in mods.values(): print(m.name, len(m.swift), "swift", len(m.native), "native", m.deps)
        return
    failed = 0
    for name in o.module:
        order = [d for d in closure(mods, name) if mods[d].swift or mods[d].native]
        for d in order:
            r, text = build(mods, d, False, o.j, env)
            if r: print(f"{d}: {text}"); return sys.exit(1)
        r, text = build(mods, name, o.check, o.j, env)
        print(f"{name}: {text}"); failed |= r
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
