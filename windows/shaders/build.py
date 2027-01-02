"""Compiles every Metal shader of the game to SPIR-V for the Windows port.

  python windows/shaders/build.py [-j 4] [--only NAME ...] [--force] [--no-opt] [--out DIR]

.metal source -> clang -E -> msl/parser.py -> msl/emit.py (typed, one GLSL shader per entry point)
              -> glslangValidator -> spirv-opt -> spirv-val -> .local/windows/shaders/<function>.spv + shaders.json

Nothing is converted by hand: membership comes from ios/Packages/Emerald/Sources.txt and ios/Rendering/Meadow, and
Metal source that Swift files pass to makeLibrary(source:) is found and compiled as well. Errors carry the original
file and line. Intermediate GLSL is kept in .local/windows/shaders-work/glsl. Compiled shaders are cached by the hash of their GLSL.

shaders.json extends the contract in windows/INTEGRATION.md. Besides what is described there, a function may have
  constants[].definedId   specialization id of a bool to set when the constant was supplied
  threadgroupConstants    specialization ids of the kernel's threadgroup size, default "threadgroup"
  subgroupSize            required SIMD width
  framebufferFetch        [{color, binding}]: textures holding a copy of colour attachments, and
  spvMultisampled         the variant to use when the render target is multisampled
and "libraries" holds runtime-compiled sources: {fnv1a64 of the UTF-8 source, 16 hex digits: {"functions": {...}}}.
See msl/link.py for the push constant layout of kernels.
"""
import argparse, hashlib, json, os, pathlib, re, shutil, subprocess, sys, time
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
IOS = REPO / "ios"
LOCAL = pathlib.Path(os.environ.get("SD_LOCAL", REPO / ".local/windows")).resolve()
WORK = LOCAL / "shaders-work"
DEFAULT_OUT = pathlib.Path(os.environ.get("SD_SHADERS", LOCAL / "shaders"))
# What Xcode defines for iOS 18 with the default language version (Metal 3.2)
DEFINES = {"__METAL__": 1, "__METAL_VERSION__": 320, "__METAL_IOS__": 1, "__HAVE_BFLOAT__": 1, "__APPLE__": 1}
sys.path.insert(0, str(HERE))
from msl.link import Program            # noqa: E402
from msl.parser import Unit             # noqa: E402
from msl.types import CompileError      # noqa: E402
from msl.values import evaluate         # noqa: E402


def vulkan_bin():
    for candidate in (os.environ.get("VULKAN_SDK"), LOCAL / "vulkan"):
        if candidate and (pathlib.Path(candidate) / "Bin/glslangValidator.exe").is_file():
            return pathlib.Path(candidate) / "Bin"
    env_cmd = LOCAL / "env.cmd"
    if env_cmd.is_file():
        m = re.search(r'^set "VULKAN_SDK=(.+)"$', env_cmd.read_text("utf-8", errors="replace"), re.M)
        if m and (pathlib.Path(m[1]) / "Bin/glslangValidator.exe").is_file():
            return pathlib.Path(m[1]) / "Bin"
    found = shutil.which("glslangValidator")
    if found:
        return pathlib.Path(found).parent
    sys.exit("Vulkan SDK shader tools not found. Run: python windows/setup.py")


def slangc_exe():
    local = LOCAL / "slang/bin/slangc.exe"
    if local.is_file():
        return local
    found = shutil.which("slangc")
    if found:
        return pathlib.Path(found)
    sys.exit("slangc.exe not found. Run: python windows/setup.py")


def clang():
    swift_root = pathlib.Path(os.environ.get("SWIFT_HOME", pathlib.Path.home() / "AppData/Local/Programs/Swift"))
    found = shutil.which("clang") or next(iter(sorted((swift_root / "Toolchains").glob("*/usr/bin/clang.exe"), reverse=True)), None)
    if not found: sys.exit("clang was not found; install the Swift toolchain")
    return str(found)


def metal_files():
    emerald = IOS / "Packages/Emerald"
    names = [l.strip() for l in (emerald / "Sources.txt").read_text("utf-8").splitlines()]
    return [emerald / "Sources" / n for n in names if n.endswith(".metal")] + sorted((IOS / "Rendering/Meadow").glob("*.metal")) + sorted((REPO / "windows/Emerald").glob("*.metal"))


def include_paths():
    return [HERE / "include", IOS / "Rendering/MetalCore", IOS / "Rendering/Meadow"]


def relative(path):
    path = pathlib.Path(path)
    return path.relative_to(REPO).as_posix() if path.is_relative_to(REPO) else path.as_posix()


def preprocess(source, text=None, extra=()):
    """Runs the C++ preprocessor only; macros and line markers are all that is needed from clang."""
    cmd = [clang(), "-E", "-x", "c++", "-undef", "-nostdinc", "-Wno-everything", *(f"-D{k}={v}" for k, v in DEFINES.items()),
           *(x for p in [*include_paths(), *extra] for x in ("-I", str(p))), "-" if text is not None else str(source)]
    p = subprocess.run(cmd, input=text, capture_output=True, text=True, encoding="utf-8")
    if p.returncode: raise CompileError(f"preprocessing {relative(source)} failed\n{p.stderr}")
    repo = str(REPO).replace("\\", "/") + "/"
    # markers name files relative to the repository, so messages and cache keys do not depend on the checkout
    return re.sub(r'^(# \d+ ")([^"]*)', lambda m: m[1] + (relative(source) if m[2] in ("<stdin>",) else m[2].replace("\\\\", "/").replace("\\", "/").replace(repo, "")), p.stdout, flags=re.M)


def fnv1a64(text):
    h = 0xcbf29ce484222325
    for b in text.encode(): h = (h ^ b) * 0x100000001b3 & 0xffffffffffffffff
    return f"{h:016x}"


def swift_libraries():
    """Metal source in Swift multi-line string literals: [(file, line of the first source line, text)]."""
    out = []
    files = [p for p in sorted((IOS / "Packages/Emerald").rglob("*.swift"))]
    for path in files:
        swift = path.read_text("utf-8")
        for m in re.finditer(r'"""[ \t]*\n(.*?)\n([ \t]*)"""', swift, re.S):
            if "#include <metal_stdlib>" not in m[1]: continue
            if re.search(r"(?<!\\)\\(?![\\nt\"])", m[1]): raise CompileError("Metal source with string interpolation cannot be compiled ahead of time", (relative(path), swift.count("\n", 0, m.start()) + 2))
            lines = [l[len(m[2]):] if l.startswith(m[2]) else l.lstrip() for l in m[1].split("\n")]
            text = "\n".join(lines).replace("\\\\", "\\").replace('\\"', '"')
            out.append((path, swift.count("\n", 0, m.start()) + 2, text))
    return out


# ---- worker processes
_program = None


def load(units):
    """Parse all translation units of one library: [(name, preprocessed text)]."""
    global _program
    _program = Program([Unit(text, name, evaluate) for name, text in units])
    return _program


def tool(name, *args):
    p = subprocess.run([str(vulkan_bin() / f"{name}.exe"), *map(str, args)], capture_output=True, text=True, errors="replace")
    return p.returncode, (p.stdout + p.stderr).strip()


def compile_entry(job):
    """Translate and compile one entry point of the loaded program."""
    index, prefix, optimize, out = job
    f = _program.entries[index]
    name = prefix + f.name
    try:
        text, info = _program.entry(f)
        if "framebufferFetch" in info:
            other, _ = _program.entry(f, True)
            _, _, error, _ = finish(f, name + ".ms", other, info, optimize, out)
            if error: return name, None, error, False
            info["spvMultisampled"] = info["spv"]
    except CompileError as e: return name, None, str(e), False
    return finish(f, name, text, info, optimize, out)


def finish(f, name, text, info, optimize, out):
    """GLSL to validated SPIR-V: (name, shaders.json record, error, came from the cache)."""
    info["spv"] = name + ".spv"
    suffix = {"vertex": "vert", "fragment": "frag", "kernel": "comp"}[f.stage]
    glsl, spv = WORK / "glsl" / f"{name}.{suffix}", pathlib.Path(out) / f"{name}.spv"
    key = hashlib.sha256((PIPELINE + str(optimize) + text).encode()).hexdigest()
    cached = WORK / "cache" / f"{key}.spv"
    if cached.exists():
        if not spv.exists() or spv.read_bytes() != cached.read_bytes(): shutil.copyfile(cached, spv)
        return name, info, "", True
    glsl.write_text(text, encoding="utf-8", newline="\n")
    raw, done = WORK / "cache" / f"{key}.raw", WORK / "cache" / f"{key}.new"
    code, log = tool("glslangValidator", "-V", "--target-env", "vulkan1.3", "-S", suffix, "-o", raw, glsl)
    if code: return name, None, f"glslang rejected {glsl}\n" + "\n".join(l for l in log.splitlines() if "ERROR" in l)[:3000], False
    for input in ([raw, done] if optimize else [raw]):
        if input is done:
            code, log = tool("spirv-opt", "--target-env=vulkan1.3", "--scalar-block-layout", "-O", raw, "-o", done)
            if code: return name, None, f"spirv-opt failed for {glsl}\n{log[:2000]}", False
        code, log = tool("spirv-val", "--target-env", "vulkan1.3", "--scalar-block-layout", input)
        if code: return name, None, f"spirv-val rejected {input} ({glsl})\n{log[:2000]}", False
    if optimize: raw.unlink()
    (done if optimize else raw).replace(cached)
    shutil.copyfile(cached, spv)
    return name, info, "", False


PIPELINE = "1"


def build_library(units, jobs, optimize, out, prefix="", only=None):
    """Returns (functions, errors, cached count, program statistics)."""
    program = load(units)
    picked = [i for i, f in enumerate(program.entries) if not only or f.name in only]
    names = [program.entries[i].name for i in picked]
    errors = [f"error: function '{n}' is defined more than once" for n in sorted({n for n in names if names.count(n) > 1})]
    work = [(i, prefix, optimize, str(out)) for i in picked]
    if jobs > 1 and len(work) > 8:
        with ProcessPoolExecutor(jobs, initializer=load, initargs=(units,)) as pool: results = list(pool.map(compile_entry, work, chunksize=2))
    else: results = [compile_entry(w) for w in work]
    functions = {n[len(prefix):]: info for n, info, error, _ in results if info}
    errors += [error for _, _, error, _ in results if error]
    return functions, errors, sum(r[3] for r in results), sum(u.asserts for u in program.units)


def modules(record):
    """All SPIR-V files named by shaders.json."""
    functions = [f for l in [record, *record.get("libraries", {}).values()] for f in l["functions"].values()]
    return {f[k] for f in functions for k in ("spv", "spvMultisampled") if k in f}


def main():
    a = argparse.ArgumentParser()
    a.add_argument("-j", type=int, default=4); a.add_argument("--only", nargs="*"); a.add_argument("--force", action="store_true")
    a.add_argument("--no-opt", action="store_true"); a.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    o = a.parse_args()
    start = time.time()
    for d in (o.out, WORK / "glsl", WORK / "cache"): d.mkdir(parents=True, exist_ok=True)
    if o.force: shutil.rmtree(WORK / "cache"); (WORK / "cache").mkdir()
    try:
        files = metal_files()
        with ThreadPoolExecutor(o.j) as pool: units = list(zip(map(relative, files), pool.map(preprocess, files)))
        inline = [(p, preprocess(p, "\n" * (line - 1) + text), text) for p, line, text in swift_libraries()]
        compositor_dir = REPO / "windows/Shims/QuartzCore/shaders"
        compositor_src = [compositor_dir / n for n in ("Compositor.slang", "Compositor.json") if (compositor_dir / n).exists()]
        tools = b"".join(p.read_bytes() for p in sorted([HERE / "build.py", *HERE.glob("msl/*.py"), *compositor_src]))
        stamp = hashlib.sha256(tools + repr((units, [i[1:] for i in inline], o.only, o.no_opt)).encode()).hexdigest()
        record = o.out / "shaders.json"
        if record.exists() and not o.force and not o.only:
            old = json.loads(record.read_text("utf-8"))
            every = modules(old)
            if old.get("stamp") == stamp and all((o.out / s).exists() for s in every):
                return print(f"shaders: {len(every)} up to date ({time.time() - start:.1f} s)")
        functions, errors, cached, asserts = build_library(units, o.j, not o.no_opt, o.out, only=o.only)
        if compositor_dir.is_dir() and not o.only:
            slangc = slangc_exe()
            for entry, stage in (("ca_vertex", "vertex"), ("ca_fragment", "fragment")):
                spv = o.out / f"{entry}.spv"
                p = subprocess.run([str(slangc), str(compositor_dir / "Compositor.slang"), "-target", "spirv",
                                    "-profile", "spirv_1_6", "-entry", entry, "-stage", stage,
                                    *([] if o.no_opt else ["-O2"]), "-o", str(spv)], capture_output=True, text=True, errors="replace")
                if p.returncode:
                    errors.append(f"slangc failed for {entry}\n{p.stdout}{p.stderr}")
                else:
                    code, log = tool("spirv-val", "--target-env", "vulkan1.3", "--scalar-block-layout", spv)
                    if code: errors.append(f"spirv-val rejected {spv}\n{log[:2000]}")
            functions.update(json.loads((compositor_dir / "Compositor.json").read_text("utf-8"))["functions"])
        libraries = {}
        for path, text, source in inline:
            fs, e, c, n = build_library([(relative(path), text)], o.j, not o.no_opt, o.out, path.stem + "_", o.only)
            libraries[fnv1a64(source)] = {"source": relative(path), "functions": fs}
            errors += e; cached += c; asserts += n
    except CompileError as e:
        sys.exit(str(e))
    total = len(functions) + sum(len(l["functions"]) for l in libraries.values())
    stages = [f["stage"] for l in [{"functions": functions}, *libraries.values()] for f in l["functions"].values()]
    print("\n".join(errors[:60]))
    print(f"shaders: {total} compiled and validated ({', '.join(f'{stages.count(s)} {s}' for s in ('vertex', 'fragment', 'kernel'))}), "
          f"{cached} from cache, {len(errors)} failed, {asserts} static assertions checked, {len(files) + len(inline)} files ({time.time() - start:.1f} s)")
    if errors: sys.exit(1)
    if not o.only:
        keep = modules({"functions": functions, "libraries": libraries})
        for p in o.out.glob("*.spv"):
            if p.name not in keep: p.unlink()
        record.write_text(json.dumps({"stamp": stamp, "functions": functions, "libraries": libraries}, indent=1), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
