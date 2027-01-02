"""Mechanical source rewrites for compilers without an Objective-C runtime.

build.py runs this over the iOS sources. Originals are never touched: results go
to <out>/src/<path below ios/> and carry #sourceLocation, so diagnostics, crash
traces and #file name the original file. Every rewrite keeps the line count.
Usage for inspection: python windows/transform.py ios/Packages/Emerald/Sources/App.swift

General rewrites
  @objc                      removed
  #selector(name)            Selector(action: { target, sender in (target as! Self).name(sender as! Type) })
                             The parameter type is read from the method's declaration in the same file.
  perform(#selector(f), with: nil, afterDelay: t)   a weak main-queue block
  if #available(iOS N, *) {} removed, with the else branch kept. On Windows `*` would
                             otherwise select the newest iOS API.
  import Foundation          also imports Darwin where a file uses POSIX calls or autoreleasepool.
                             Apple's Foundation re-exports both.
PATCHES holds the few changes that are specific to one file. Each must match
as often as it says (once by default), so that an upstream change fails the build instead of passing silently.
"""
import pathlib, re, sys

IOS = pathlib.Path(__file__).resolve().parents[1] / "ios"

KEYS = '''      #if targetEnvironment(macCatalyst)
        MacKeys.merge(&game.pad)
      #endif
'''

PATCHES = {
    "Packages/Emerald/Sources/App.swift": [
        # SwiftUI only serves the standalone app target; import simd for simd_float4x4/simd_quatf/simd_length.
        ("import SwiftUI\n", "import simd\n"),
        # windows/Emerald/Windows.swift reads it for the host.
        ("  private var game: Session?, renderer", "  private(set) var game: Session?, renderer"),
        # A turning camera earns the pictures of a walk. See windows/Emerald/FreeCamera.swift.
        ("moving: walking || strike,", "moving: walking || strike || FreeCamera.moving,"),
        # The Mac build merges a hardware keyboard here, after the touch pilot and before the tick.
        (KEYS, '''        var _k = game.pad.keys, _t = game.pad.taps, _s = game.pad.stick
        HostInput.merge(&_k, &_t, &_s); FreeWalk.read(&_s); FreeCamera.steer(&_s, buttons: HostInput.digital, living: living, stage: stage, covered: covered, field: field); FreeWalk.steer(&_k, &_t, &_s, living: living, stage: stage, field: field)
        (game.pad.keys, game.pad.taps, game.pad.stick) = (_k, _t, _s)
'''),
    ],
    "Packages/Emerald/Sources/Audio.swift": [
        ("guard !engine.isRunning, ", "guard !engine.isRunning, !HostInput.silent, "),
    ],
    "Packages/Emerald/Sources/FootAudio.swift": [
        ("#if os(iOS)\n", "#if os(iOS) || os(Windows)\n"),
    ],
    "Packages/Emerald/Sources/Tactile.swift": [
        ("#if os(iOS)\n", "#if os(iOS) || os(Windows)\n", 3),
    ],
    "Packages/Emerald/Sources/TransformGroups.swift": [
        # C `long` is 32-bit (Int32) on Windows LLP64 vs 64-bit (Int) on Apple LP64.
        ("TransformRun(start: $0.key, count: Int32($0.value))",
         "TransformRun(start: .init($0.key), count: Int32($0.value))", 2),
        ("key.vertex, runs,", ".init(key.vertex), runs,"),
        ("transformSettle(map, bytes, total)", "transformSettle(map, bytes, .init(total))"),
    ],
    "Console/ContentStore.swift": [
        # On Windows FileHandle takes the descriptor over and closes it, so metadata comes from the handle.
        ("fstat(stream.fileDescriptor, &info)", "fstat(stream, &info)"),
        ("fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,\n        Loose(",
         "fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG,\n        Loose("),
        ("fstat(fd, &info)", "fstat(stream, &info)", 2),
    ],
    "Console/PackDownload.swift": [
        ("import Foundation\n", "import Foundation; import FoundationNetworking\n"),
        # A plain Windows program has no Info.plist.
        ('"CFBundleShortVersionString") as? String ?? "0.0.0"', '"CFBundleShortVersionString") as? String ?? GraphicsPack.appVersion'),
    ],
    "Console/Library/DeckShell.swift": [
        # package.py stores the photographs as PNG. Windows has no HEIF decoder of its own.
        ('".png" : ".heic"', '".png" : ".png"'),
        ('"/rest.heic"', '"/rest.png"'),
    ],
}


POSIX = re.compile(r"\b(?:autoreleasepool|mmap|munmap|getpagesize|utimes|O_RDONLY)\b|\bstat\(\)")


def block_end(text, start):
    """Index after the brace that closes the one at `start`, skipping strings and comments."""
    depth, i = 0, start
    while i < len(text):
        c = text[i]
        if text.startswith("//", i):
            i = text.find("\n", i)
            continue
        if text.startswith('"""', i):
            i = text.index('"""', i + 3) + 3
            continue
        if c == '"':
            i += 1
            while text[i] != '"':
                i += 2 if text[i] == "\\" else 1
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    raise ValueError("unbalanced braces")


def drop_available(text):
    pattern = re.compile(r"if #available\(iOS [0-9.]+, \*\) (?=\{)")
    while m := pattern.search(text):
        end = block_end(text, m.end())
        blank = "\n" * text.count("\n", m.start(), end)
        other = re.compile(r"\s*else\s*(?=\{)").match(text, end)
        if other:
            stop = block_end(text, other.end())
            text = text[:m.start()] + blank + "do " + text[other.end():stop] + text[stop:]
        else:
            text = text[:m.start()] + blank + text[end:]
    return text


def parameter(text, name):
    found = re.findall(r"@objc[^\n]*?\bfunc " + name + r"\(([^)]*)\)", text) or re.findall(r"\bfunc " + name + r"\(([^)]*)\)", text)
    if len(set(found)) != 1:
        raise ValueError(f"#selector({name}): {len(found)} declarations")
    return found[0].strip()


def selector(text, name, declarations):
    arguments = []
    for i, p in enumerate(p for p in parameter(declarations, name).split(",") if p.strip()):
        labels, kind = p.split(":")
        label = labels.split()[0]
        value = f"sender as! {kind.strip()}" if i == 0 else f"{kind.strip()}.current!"
        arguments.append(value if label == "_" else f"{label}: {value}")
    use = "sender" if arguments else "_"
    return f"Selector(action: {{ target, {use} in (target as! Self).{name}({', '.join(arguments)}) }})"


def rewrite(text, relative):
    for old, new, *times in PATCHES.get(relative, []):
        times = times[0] if times else 1
        if text.count(old) != times:
            raise ValueError(f"{relative}: patch matches {text.count(old)} times, expected {times}: {old.strip()[:60]}")
        if old.count("\n") != new.count("\n"):
            raise ValueError(f"{relative}: patch changes the line count: {old.strip()[:60]}")
        text = text.replace(old, new)
    original = text
    if POSIX.search(text) and "import Darwin" not in text:
        text = text.replace("import Foundation\n", "import Foundation; import Darwin\n", 1)
    text = drop_available(text)
    text = re.sub(r"\bperform\(#selector\((\w+)\), with: nil, afterDelay: ([0-9.]+)\)",
                  r"DispatchQueue.main.asyncAfter(deadline: .now() + \2) { [weak self] in self?.\1() }", text)
    text = re.sub(r"#selector\((\w+)(?:\([^)]*\))?\)", lambda m: selector(text, m[1], original), text)
    text = re.sub(r"@objc(?:\(\w+\))?[ \t]+", "", text)
    if text.count("\n") != original.count("\n"):
        raise ValueError(f"{relative}: line count changed")
    return text


def transform(source, folder):
    """Writes the rewritten copy if it differs and returns its path. Files that need no change are used as they are."""
    source = pathlib.Path(source)
    if source.suffix != ".swift" or IOS not in source.parents:
        return source
    relative = source.relative_to(IOS).as_posix()
    text = source.read_text(encoding="utf-8")
    result = rewrite(text, relative)
    if result == text:
        return source
    target = pathlib.Path(folder) / relative
    # Plain file names keep #file and #fileID identical to the original.
    result = f'#sourceLocation(file: "{source.as_posix()}", line: 1)\n{result}'
    if not target.exists() or target.read_text(encoding="utf-8") != result:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(result, encoding="utf-8", newline="\n")
    return target


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    for name in sys.argv[1:]:
        path = pathlib.Path(name).resolve()
        print(rewrite(path.read_text(encoding="utf-8"), path.relative_to(IOS).as_posix()))
