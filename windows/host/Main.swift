// superdream.exe
import CartridgeUI
import Emerald
import Foundation
import HostNative

@main struct Superdream {
  @MainActor static func main() {
    hostAttachConsole()
    setvbuf(stdout, nil, _IONBF, 0)
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--help") { print(Options.usage); return }
    var automatic = false
    do {
      let options = try Options(arguments)
      automatic = options.frames > 0 || options.install
      try run(options)
    } catch {
      print("superdream: \(error.localizedDescription)")
      if !automatic { _ = ask("superdream cannot continue", error.localizedDescription, icon: .error, ["Close"]) }
      exit(1)
    }
    exit(0)  // Background work of the title does not outlive its window.
  }

  /// The same signed download as the launcher's dialog, for unattended setup.
  @MainActor private static func install() throws {
    let pack = GraphicsPack(for: EmeraldPackage.self)
    let done = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var error: Error?; var root: URL? }
    let box = Box()
    Task.detached {
      do {
        if let ready = try pack.installed() { box.root = ready } else {
          guard let offer = try await pack.offer() else { throw Problem("No graphics are offered for this version.") }
          print("downloading \(offer.downloadBytes / 1_000_000) MB")
          box.root = try await pack.install(offer) { _ in }
        }
      } catch { box.error = error }
      done.signal()
    }
    done.wait()
    if let error = box.error { throw error }
    print("installed \(box.root?.path ?? "")")
  }

  @MainActor private static func run(_ options: Options) throws {
    let automatic = options.frames > 0
    guard hostStart() else { throw Problem("Windows video is unavailable.") }
    defer { hostEnd() }
    let name = Library.identify(Data(Library.directory.path.lowercased().utf8))
    guard hostClaim("Local\\superdream-" + name) else { throw Problem("superdream is already running with the same saves.") }
    if options.install { return try install() }
    var launcher = Launcher(settings: .load(), automatic: automatic)
    var path = options.rom
    while let game = try launcher.cartridge(path), let content = try launcher.graphics(for: game) {
      let player = try Player(game, content: content, options: options, settings: launcher.settings)
      let next = try player.run()
      launcher.settings = player.settings
      if !automatic { launcher.settings.save() }
      guard case .open(let other) = next else { return }
      path = other
    }
  }
}
