"""python windows/Audio/tests/build.py OUT.exe   builds play.c with the flags of the Driver module."""
import pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2]))
import build
m, env = build.modules()["Driver"], build.environment()
here = pathlib.Path(__file__).resolve().parent
log = build.OUT / "log/play.txt"
libraries = [pathlib.Path(l).as_posix() if "." in str(l) else f"-l{l}" for l in m.link]
r = build.run(["clang", "-std=gnu17", "-O2", "-D_DLL", "-D_MT", "-nostdlib", "-lmsvcrt", "-lucrt", "-lvcruntime", "-lkernel32", "-luser32", "-ladvapi32", "-loldnames", "-D_CRT_SECURE_NO_WARNINGS", "-D_USE_MATH_DEFINES", *m.cflags,
               *(x for i in m.include for x in ("-I", i)), here / "play.c", "-o", sys.argv[1], *libraries], log, env)
print(log.read_text("utf-8")[-3000:])
sys.exit(r)
