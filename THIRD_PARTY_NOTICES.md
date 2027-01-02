# Third-party notices

The platform source license does not replace the terms below. These notices cover the iOS and Windows source distributions. A release of a compiled app also needs the matching source and relink materials for the components it actually contains.

| Component | Terms | Use |
| --- | --- | --- |
| [mGBA 0.10.5](https://github.com/mgba-emu/mgba/tree/0.10.5) | [MPL 2.0](notices/mgba-MPL-2.0.txt) with file-level exceptions | Game Boy and Game Boy Advance emulation. The build fetches a pinned source archive and links the selected objects statically. |
| inih | [BSD-3-Clause](notices/inih-BSD-3-Clause.txt) | Configuration support in the upstream archive. |
| blip_buf 1.1.0 | [LGPL 2.1 or later](notices/blip_buf-LGPL-2.1.txt) | Audio resampling. The linked interface is used by the app driver. |
| MurmurHash3 and CRC routines | Their original public-domain declaration and permissive notice | Bundled mGBA utility code. See the exact notice below. |
| [Draco 1.5.9](https://github.com/google/draco/tree/1.5.9) by Google Inc. and other contributors | [Apache 2.0](https://github.com/google/draco/blob/1.5.9/LICENSE) | Optional on-device decoding of compressed triangle meshes in personal glTF models. See below. |
| Apple platform frameworks including SwiftUI, Core Haptics, CryptoKit, Core Graphics and Metal, SDK zlib and Compression | Supplied separately with the development tools or OS | Apple SDK components are outside the source kit. The app requests system symbols from the OS. |

Read the [full upstream credits and data notes](DEPENDENCY_NOTICES.md) and [source, modifications and relink instructions](DEPENDENCY_REBUILD.md). They cover blip_buf, inih, firmware replacement, hash and CRC code, generated files and the source archive checksum. Retain notices in the source files. Check the final link map when distributing a binary. Inclusion in a static archive does not by itself establish inclusion in the linked executable.

## Optional mesh decoder

Builds that select the personal model importer include the Draco Authors' glTF decoder. The complete upstream license text accompanies these builds as `notices/draco-Apache-2.0.txt`. The license file also contains notices for upstream documentation assets that the app does not use.

Run `python3 -B ios/Tools/draco.py iphoneos` for the device archive or substitute `iphonesimulator` or `macosx`. Setup selects the matching iOS archive automatically. The script verifies the [1.5.9 source archive](https://codeload.github.com/google/draco/tar.gz/refs/tags/1.5.9) against SHA-256 `5b84e0e212ccc7b03ace681760a65a66fe2481a5f54df65154cfc8f0cbb87148`. It enables the glTF profile and locally limits attribute counts and widths in a temporary copy of `compression/attributes/attributes_decoder.cc`. Link `.local/<sdk>/libdracodec.a` with the system C++ runtime. The archive includes the app's own C bridge.

## Windows port dependencies

Windows builds use the same pinned mGBA 0.10.5 (with inih and blip_buf 1.1.0) and optional Draco 1.5.9 sources as iOS, together with the components below. `windows/setup.py` fetches and verifies the third-party libraries into `.local/windows/`.

| Component | Terms | Use |
| --- | --- | --- |
| [SDL3 3.4.22](https://github.com/libsdl-org/SDL/tree/release-3.4.22) | [zlib](notices/sdl3-Zlib.txt) | Windowing, keyboard/gamepad input, and Classic player audio output. Linked dynamically (`SDL3.dll`). |
| [Brotli 1.2.0](https://github.com/google/brotli/tree/v1.2.0) | [MIT](notices/brotli-MIT.txt) | Asset decompression in the Windows `Compression` shim. |
| [LZFSE 1.0](https://github.com/lzfse/lzfse/tree/lzfse-1.0) | [BSD-3-Clause](notices/lzfse-BSD-3-Clause.txt) | Compact pack decompression in the Windows `Compression` shim. |
| [zlib 1.3.1](https://github.com/madler/zlib/tree/v1.3.1) | [zlib](notices/zlib-Zlib.txt) | Deflate compression and decompression in the Windows `zlib` and `Compression` shims. `zlib.h` carries a single marked linker-symbol alteration renaming `crc32` to `sd_zlib_crc32` so it does not collide with mGBA's `crc32`. |
| TweetNaCl-derived Ed25519 verification | Public domain | Field and group arithmetic in `windows/CartridgeUI/native/ed25519.c` (following TweetNaCl 20140427, paired with Windows CNG SHA-512) for verifying signed pack catalogs. |
| [Vulkan SDK and headers](https://vulkan.lunarg.com/) | Apache-2.0 / MIT (per SDK component) | Vulkan 1.3 C headers at compile time and `glslangValidator`, `spirv-opt`, and `spirv-val` during shader builds. At runtime the app loads `vulkan-1.dll` from the installed GPU driver. |
| [Slang](https://github.com/shader-slang/slang) | [Apache-2.0 with LLVM Exception](notices/slang-Apache-2.0.txt) | Build-time shader compiler (`slangc`) used to compile `windows/Shims/QuartzCore/shaders/Compositor.slang` to SPIR-V. Not linked into or redistributed with the executables. |
| Swift for Windows runtime and Foundation | Apache-2.0 with Runtime Library Exception | Supplied by the Swift Windows toolchain; runtime DLLs are bundled in standalone Windows packages. |
| Microsoft Visual C++ Redistributable | Microsoft Software License Terms | MSVC C/C++ runtime DLLs bundled in standalone Windows packages alongside the executables. |

## Tools outside the app

Xcode, its Metal toolchain, XcodeGen, CMake, Python and a shell are build prerequisites. The [Emerald world exporter](tools/emerald-world/README.md) and other authoring and test tools also use Node.js, Three.js 0.180.0 (MIT), Playwright and Playwright Core 1.66.0 (Apache-2.0), NumPy, SciPy, Pillow, skia-python, Blender including its Python modules, FFmpeg, websockets, Ruff and Swift formatting tools. These programs and their packages are not redistributed in the source kits. Preserve their own notices if bundling them separately. The dependency versions for the JavaScript workspace are pinned in its lockfile.

An input's availability, a checksum match or a tool's license does not settle rights to creative output. No third-party game files, personal libraries, Apple SDK or developer signing material are part of the source distribution.
