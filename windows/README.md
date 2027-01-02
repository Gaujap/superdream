# superdream on Windows

Two programs share one data folder:

- `superdream.exe` runs the iOS app's own code for Pokémon Emerald (English) with 3D graphics, over the frameworks in
  `windows/Shims`. It needs a graphics card with a Vulkan 1.3 driver.
- `superdream-classic.exe` shows the original picture of any Game Boy, Game Boy Color or Game Boy Advance game. It uses only
  the emulator bridge in `ios/Console/Core.c` and SDL3. The launcher opens it for every game that has no 3D version.

No cartridge image is included or downloaded. You need your own.

## Build

Prerequisites on 64-bit Windows 10 or 11: Visual Studio Build Tools (MSVC x64) with CMake, Swift 6.4+ for Windows, the
Vulkan 1.3 SDK, and Python 3.10+.

From the repository root:

```sh
python windows/setup.py                     # fetches & verifies third-party libs into .local/windows/ and builds mGBA
python windows/build.py Classic Host -j 8   # builds superdream-classic.exe and superdream.exe
python windows/shaders/build.py             # compiles Metal shaders and the compositor to SPIR-V
python windows/package.py --zip             # builds a standalone folder and ZIP
```

`windows/setup.py` downloads and verifies the pinned mGBA, SDL3, zlib, Brotli, LZFSE and Slang dependencies into
`.local/windows/`. `SD_OUT` selects an alternate build directory. `package.py` converts the handheld HEIC photographs to
PNG and needs Pillow and `pillow-heif` (`python -m pip install pillow pillow-heif`).

To run from the build folder without packaging:

```sh
python windows/package.py --hardware .local/windows/hardware   # once: photographs of the handheld as PNG
```

Then run `superdream.exe` with `SD_SHADERS`, `SD_HARDWARE`, and optionally `SD_CONTENT` pointing to your compiled shaders,
hardware directory, and local unpacked graphics directory (if not using the downloaded pack).

## Keys

| | Both programs |
| --- | --- |
| Arrows, WASD, D-pad, stick | Move |
| Right stick, its click, triggers | While walking: turn the camera, bring it home, zoom |
| X / Z | A / B. Gamepads follow the printed letters; without letters the right button is A |
| Q / E, triggers, shoulders | L / R |
| Enter, Backspace or right Shift | Start, Select |
| Tab / F3 | Fast forward (`superdream.exe`: hold Tab or press F3 to toggle 4×; classic: hold Tab) |
| F2 | A and S become L and R, arrows move |
| F8 | Keep running in the background, or pause |
| F11, Alt+Enter | Full screen |
| F12 | Screenshot, in `Screenshots` of the data folder |
| Ctrl+O, drag and drop | Open another game |

In `superdream.exe`, hold `Tab` or press `F3` to toggle 4× fast forward, `F1` changes between the original and the 3D
picture, `Esc` pauses, and the mouse or a touch screen works like a finger on iOS. In the classic player `F1` lists all
keys: states (`F5`/`F9`, slots `F6`/`F7`, undo `Shift+F9`), fast forward (`Tab`), volume (`-` and `=`), picture size
(`F10`), pause (`P`) and restart (`Ctrl+R`).

## Gamepad only

`superdream.exe game.gba --fullscreen` needs no keyboard. R3 changes between the original and the 3D picture (held for that while the free camera is in use), L3 toggles 4x
fast forward. Hold L1 + R1 + Select + Start, or the guide button with Start, for 0.6 s to leave. The guide button with Select, or the
touchpad of a DualSense, opens a pause menu for the picture (sharpness, shadows, rate), the volume and the speed, and five places to save and load at any time. Dialogs answer to the D-pad, A and B. `--fullscreen` also hides the touch controls and
gives the original picture the whole height. After a reset of the graphics card the program starts again where it was. `superdream.exe --install`
downloads and verifies the graphics without a dialog.

`windows/language/hack.py` does the same for a changed Emerald with public sources: it translates what the two games share. The result
belongs beside the map, as `hacks/NAME.text`.

The battles of a game built from pokeemerald-expansion have a reader of their own, `windows/Emerald/include/ExpansionBattle.h`. It tells
them in the words of Emerald, and the 3D scene stays as it is. `windows/language/expansion.py` writes the one table that it needs,
`ExpansionTable.h`, from the public sources. What the reader does not know (link battles, the Safari zone, the Frontier, the bag and the
team) shows the game's own picture. "3D battles" in the pause menu turns it off.

Species without a model in Emerald come from `hacks/NAME.species`, which the same script begins. Each line has the number of the species
in that game, its national number, its name, and then a folder below `dex` of the graphics, or below `Dex` of the data folder, and one for
its rare colours. Such a folder is a pack like all others, with a `manifest.json` of its own. Without one the picture of the cartridge
stands in the scene and turns to the camera. It is made on the player's computer, in `Boards1` of the game's data folder.

`python windows/avatar.py superdream.exe` generates the optional May avatar from the installed graphics and adds it as a layer.

## Data

Everything is below `%LOCALAPPDATA%\SuperdreamPort`, or the folder in `SD_DATA`. `<sha1>` identifies the game.

| | |
| --- | --- |
| `<sha1>.sav` | The cartridge's battery save. Both programs use the same file |
| `<sha1>-v1.state` | The exact place at the last exit. Ignored and set aside when the `.sav` is newer |
| `SaveBackups/<sha1>/` | The last ten distinct saves, copied when a game opens |
| `States/<sha1>/` | Save states of the classic player |
| `Packs/` | Installed 3D graphics, about 750 MB |
| `Models/` | Put your own `.glb` models here, named `25.glb` or `Pikachu.glb`. The next start installs them and writes `report.txt` |
| `Places/<sha1>/` | Places kept from the pause menu, each a state with its battery save. 0 is the moment before the last loading |
| `picture.json` | What the pause menu changes |
| `superdream.json`, `classic.ini` | Settings and the last game |

The battery save is written while you play, shortly after the game saves, so it survives a crash of the program.
The graphics come from the project's GitHub releases. The signed catalog, every part and every file are verified
with the iOS app's own installer before they are used.

## Automated runs

```sh
superdream-classic game.gba --frames 600 --input walk.tape --screenshot out.png     # no window, as fast as possible
superdream game.gba --frames 600 --keys walk.tape --screenshot out.png --size 1280x720
```

A tape is text: `120 A+RIGHT` holds those keys from frame 120, `130 -` releases them. Both programs count emulated frames.
`--windowed` runs in real time in a window with sound. `--help` lists the rest.

## Tests

```sh
python windows/host/tests/sunseed.py .local/windows/roms                        # builds two homebrew test games (MIT Sunseed + battery)
python windows/host/tests/classic_live.py <bin-dir> .local/windows/roms         # opens windows for about a minute
python windows/shaders/tests/run.py                                             # GPU-vs-CPU shader compiler tests (needs vulkan, numpy)
python windows/Shims/Metal/tests/build.py                                       # Metal/Vulkan shim tests
python windows/Shims/UIKit/tests/build.py                                       # UIKit/QuartzCore shim tests
python windows/CartridgeUI/tests/run.py PACK_DIR SCRATCH_DIR CONTENT_DIR --network   # installer, signatures, saves
```

`PACK_DIR` holds `base.prismpack`, `packs.json` and `packs.json.sig`; `--download` also downloads the whole pack.

## Distribution

Read [LICENSING.md](../LICENSING.md), [TRADEMARKS.md](../TRADEMARKS.md) and
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) first. The Emerald code and graphics are for noncommercial use,
and the superdream name is reserved: a build that you pass on needs a name of its own.
[INTEGRATION.md](INTEGRATION.md) explains how the iOS sources are adapted.

## Music and cries of Alpha Sapphire

`python windows/audio.py "Pokemon Alpha Sapphire.cci"` takes them from your own decrypted copy of the game. Then the pause menu offers them under
**More options**. See [`Audio/README.md`](Audio/README.md).

`python windows/models/people.py --game "Pokemon Alpha Sapphire.cci" --out <data folder>/People` does the same for the people: the two heroes
with their own walk, run, bicycles, surfing, fishing and throw, and everyone in Hoenn who has a counterpart. The pause menu then offers them under
"Characters". Who has none keeps the model of the project. Opponents wait and throw at the opening of a battle (`windows/Emerald/RealOpponent.swift`).
