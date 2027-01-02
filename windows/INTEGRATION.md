# How the iOS sources become a Windows program

`build.py` compiles the original files. Those that need a change first pass through [`transform.py`](transform.py), which writes
a copy to `<SD_OUT>/src` and keeps every line number, so diagnostics name the original file and line. Nothing below `ios/` is
edited. A patch that no longer matches its source stops the build.

## Who owns what

| Part | Where |
| --- | --- |
| Entry point, window, clock, input, launcher | `windows/host/*.swift`, SDL and dialogs in `*.c` |
| Classic player | `windows/host/classic` |
| `CartridgeUI` | `windows/CartridgeUI` plus the originals `Package`, `InstalledContent`, `ContentStore`, `PackDownload`, `PersonalArtwork` and `Library/DeckShell` from `ios/Console` |
| Music and cries of Alpha Sapphire | `windows/Audio`, which wraps `ios/Console/Core.c` in the Driver module |
| Additions to the title | `windows/Emerald/*.swift`, compiled into the Emerald module |

`superdream.exe`: `Launcher` finds the game and the graphics, `Player` opens the window, calls `metalAttachWindow`, then
`EmeraldPackage.makeController(for:content:openShelf:)`, and drives `HostWindow`.

## How a frame runs

1. `Player.turn` takes window events and passes pointers to `HostWindow.touch`, keys to `HostInput.set`.
2. `RunLoop.main.run(mode:before:)` serves the main queue, main-actor tasks and timers. Without it asset loading never reports back.
3. `HostWindow.frame(time:)` fires display links, settles layout and animations, composites and presents. In FIFO mode
   presenting waits for the display, which paces the loop. The title limits its link to 60 Hz itself and raises it to at most 120 Hz
   while the camera moves (`FieldCadence`), if `UIScreen.maximumFramesPerSecond` allows.
4. `GameController.tick` asks `audio.clock` (`AudioSync`) how many cartridge frames are due since the last link timestamp: 59.73 Hz
   on any display, at most 4 at once. For each it sets the pad, calls `HostInput.merge`, then `Session.tick` (`gameStep`).
   `screen.draw()` renders through `Renderer.present`.

**Clocks.** The link's `timestamp`, `CACurrentMediaTime` and the audio thread's deadline must be one monotonic clock in seconds
(`AudioSync.Preroll` compares them). Automated runs replace it through `_caMediaTimeOverride` and keep the sound device closed.

**Sound.** `AVAudioSourceNode`'s block runs on the device thread and only drains `gameAudio` and the footstep mixer. It may ask
for any count. 48 kHz stereo float. Pausing stops the engine, and no block may run after `stop()` returns.

**Input.** In the free 3D field the pad is rebuilt every tick from the touch pilot, elsewhere it persists. The Mac build merges a
hardware keyboard between the two and the tick (`MacKeys.merge`, whose source is not in the repository). `HostInput.merge` takes
that place. Walking reads only `pad.stick`, so directions become a stick of unit length (right and down are positive);
buttons go to `pad.keys`, and press edges to `pad.taps`. It removes only what it added itself, so touch and keys work together.

**Pause and exit.** `UIApplication.willResignActiveNotification` saves the place, stops the sound and pauses the link;
`didBecomeActiveNotification` continues. `GameSession.endSession()` must run before the process ends, otherwise the exact
place is lost (the battery save is not, it is flushed during play).

**Graphics folder.** Files ending in `.bin` may be stored in compressed blocks (`SDBLOCK1`). The title expands them while loading.
An installed pack is therefore about 750 MB and an unpacked content directory about 3.9 GB. Both work.

## Shim architecture

Apple frameworks are replaced by Swift modules of the same name under `windows/Shims/<Name>`, so `import UIKit`,
`import Metal`, etc., compile unchanged. Apple's public API is the contract between modules for the surface the app uses.

- **Toolchain & target.** Swift 6.4 (language mode 5), `x86_64-unknown-windows-msvc`. There is no Objective-C runtime
  (`@objc`, `#selector`, `dynamic`, `perform` are handled by `transform.py`). Where an API takes a selector,
  `public struct Selector { public let action: (AnyObject, Any?) -> Void }` is declared in `QuartzCore`.
- **Foundation & CoreFoundation bridging.** Foundation on Windows already provides `CGFloat`, `CGPoint`, `CGSize`,
  `CGRect`, `NSLock`, `NSCache`, `NSAttributedString`, `NSLog` and `NSCoder`. `CoreGraphics` re-exports `Foundation` and
  defines toll-free bridging typealiases (`CFString = String`, `CFData = Data`, `CFURL = URL`, `CFArray = [Any]`,
  `CFDictionary = [String: Any]`, `CFTimeInterval = Double`); CF string constants are `String`.
- **Module dependency order.** `simd` < `CoreGraphics` < `ImageIO`, `CoreText` < `Metal` < `QuartzCore` < `UIKit`,
  `MetalKit`. `CAMetalLayer` is declared in `QuartzCore`.

## GPU contract (Metal shim, shader compiler, host)

The `Metal` shim targets Vulkan 1.3 with buffer device address, push descriptors, dynamic rendering, 16-bit and 8-bit
storage, `shaderFloat16` and scalar block layout.

- **Offline compilation.** `windows/shaders/build.py` translates Metal shaders into `<shader dir>/<function>.spv`
  (SPIR-V entry point `main`; Metal `function_constant` indices map to Vulkan specialization constant IDs) and writes one
  `shaders.json`. The QuartzCore compositor (`windows/Shims/QuartzCore/shaders/Compositor.slang`) is compiled with Slang
  into the same directory.
- **Buffers.** Every Metal buffer argument `[[buffer(N)]]` is passed as a 64-bit device address. Push constants are
  `{ uint64 vertexOrComputeTable; uint64 fragmentTable }` (16 bytes, visible to all stages). Each table is a GPU array of
  31 `uint64` addresses indexed by `N`. `setVertexBytes` and siblings suballocate from a per-frame ring. In-memory struct
  layouts match Metal (`float3` occupies 16 bytes; `packed_*` types do not).
- **Textures.** Push descriptor set 0: vertex or compute texture `N` maps to binding `N`; fragment texture `N` maps to
  binding `32 + N`. Sampled textures use `SAMPLED_IMAGE`; `access::write`/`read_write` textures use `STORAGE_IMAGE`.
- **Samplers.** `constexpr` samplers in shaders and `[[sampler(N)]]` arguments map to `SAMPLER` bindings `64+`
  (vertex/compute) and `96+` (fragment), assigned by the shader compiler. `shaders.json` records their sampler state or
  the Metal sampler index for API-supplied samplers.
- **Clip space & coordinates.** Metal's y-up clip space is preserved using a negative-height Vulkan viewport while keeping
  Metal's winding semantics. Depth is `0...1` and texture origin is top-left in both APIs.
- **`shaders.json` schema.** Top-level `{"functions": {name: ...}, "libraries": {fnv1a64Hex: {"functions": ...}}}`.
  Each function entry has `stage` (`vertex|fragment|kernel`), `spv`, `buffers` (`[N...]`),
  `textures` (`[{"index", "binding", "kind": "sampled|storage", "dim", "sample"}]`),
  `samplers` (`[{"binding", "index": null|N, "min", "mag", "mip", "address", "compare", "maxAnisotropy", "normalized"}]`),
  `threadgroup` (`[x, y, z]`) and `constants` (`[{"id", "type", "definedId"?}]`). Functions may also include
  `threadgroupConstants`, `subgroupSize`, `framebufferFetch` (`[{"color", "binding"}]`), and `spvMultisampled`.
- **Lookup & presentation.** Shaders are loaded from `SD_SHADERS`, falling back to `<exe dir>/shaders`. The host creates
  an SDL3 window and drives presentation through `Metal`'s package hooks:
  `metalAttachWindow(hinstance:hwnd:width:height:)`, `metalResizeWindow(width:height:)`, and `metalPresent(_:)`.
  The UIKit/QuartzCore compositor draws the layer tree (including `CAMetalLayer` contents) into the presented texture.

## 2D and UIKit contract

CoreGraphics bitmaps are premultiplied. `CGContext` renders with Direct2D into WIC bitmaps, text layout and rendering use
DirectWrite, and image decoding uses WIC. `UIView` subclasses draw through `CALayer` as on iOS: `draw(_:)` populates the
layer's backing bitmap at `contentsScale`. `QuartzCore` owns the layer tree, implicit and explicit animations, and the
Metal-backed compositor that renders the tree.

## Rewrites by rule

| Site | Rewrite |
| --- | --- |
| `@objc` on a method (39 in Emerald) | removed |
| `#selector(f)`, `#selector(f(_:))` (41) | `Selector(action: { target, sender in (target as! Self).f(sender as! T) })`, with `T` read from the declaration of `f` |
| `#selector(pick(_:event:))`, `FrontierPassHUD.swift:96` | as above with `event: UIEvent.current!`. **UIKit must set `UIEvent.current` while a control sends its actions.** |
| `perform(#selector(f), with: nil, afterDelay: t)`, `Controls.swift:248`, `ControlStick.swift:79` | `DispatchQueue.main.asyncAfter` with a weak `self` |
| `if #available(iOS 27.1, *)`, `App.swift:330, 571` | removed: `*` would select the folding-phone API on Windows |
| `import Foundation` in files with POSIX calls or `autoreleasepool` | also imports `Darwin`, which Apple's Foundation re-exports |

Selector sites: `PersonalPreview` 227, 231, 232, 240; `App` 335, 338, 340; `BerryHUD` 229; `ConditionFX` 192, 193, 194, 196; `ContestEntryHUD`
296, 298, 300; `Controls` 123, 125, 221, 248; `ControlStick` 39, 79, 150; `EasyChatHUD` 136; `EncounterHUD` 469, 501; `FactoryHUD`
153; `FlyHUD` 58; `FrontierPassHUD` 96; `HallReplayHUD` 40; `IndexBook` 830; `MuseumDesk` 502; `NavPages` 1350, 1372; `PairedBattle` 828;
`PCItems` 743; `RibbonSelection` 48; `SavePrompt` 486; `StorageHUD` 275, 656; `Tactile` 40, 42 (iOS only).

## Patches to single files

| File | Change |
| --- | --- |
| `App.swift` | `import SwiftUI` becomes `import simd`; `MacKeys` becomes `HostInput`; `game` is readable in the module, for `windows/Emerald/Windows.swift` |
| `Audio.swift` | `start()` respects `HostInput.silent` |
| `FootAudio.swift` | `#if os(iOS)` becomes `#if os(iOS) \|\| os(Windows)` so `FootAudio.sample(_:)` compiles on Windows |
| `Tactile.swift` | `#if os(iOS)` becomes `#if os(iOS) \|\| os(Windows)` so `Tactile` methods compile against the CoreHaptics/UIKit shims |
| `TransformGroups.swift` | narrows `Int` arguments to `Int32` where `TransformReader.h` uses C `long` (32-bit on Windows LLP64) |
| `ContentStore.swift` | `fstat` asks the `FileHandle`, because Foundation closes the descriptor it was made from on Windows |
| `PackDownload.swift` | imports `FoundationNetworking`; the app version comes from `GraphicsPack.appVersion`, since there is no Info.plist |
| `DeckShell.swift` | photographs are `.png`. `package.py` converts them |

In addition, `build.py` replaces `ios/Packages/Emerald/Sources/Packs.c` (which uses `<arm_neon.h>`) with the portable C implementation in `windows/Emerald/Packs.c`, and uses `windows/Emerald/include/GameBridge.h` so `emeraldMenuText` from `CartridgeText.h` is imported into Swift while `windows/Emerald/Windows.swift` supplies `cartridgeText(_:)` / `cartridgeText(_:until:)` and `ProcessInfo.isLowPowerModeEnabled`.

## Left as they are

- `required init?(coder: NSCoder) { fatalError() }` (162 lines): Foundation on Windows has `NSCoder`. They compile whether or not
  `UIView` declares the initializer as required.
- `autoreleasepool` (`PersonalGLBArt.swift:139`, `Packs.swift:49`, `InstalledContent`, `ContentStore`): the Darwin shim calls the body.
- `#if targetEnvironment(macCatalyst)` (38) is false. That drops the studio tools and the Mac capture path.
- `#if canImport(MetalFX)` (`RenderCanvas.swift`) is false without a shim of that name, which selects the renderer's own upscaling.
- `NotificationCenter.addObserver(_:selector:name:object:)`, missing in Windows' Foundation, comes from the UIKit shim.

## File semantics in CartridgeUI

`Posix.swift` shadows `stat`, `lstat`, `fstat`, `open`, `realpath`, `renamex_np` and `clonefile` inside that module. ucrt's versions have
32-bit sizes, no file identity and no change time, all of which the installer's receipts use. Junctions and symbolic links count as
links and are refused like on iOS. Ed25519 is in `native/ed25519.c`, because Windows' CryptoKit shim has hashes only.
