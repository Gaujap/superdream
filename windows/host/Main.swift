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

  /// A game built from changed sources of Emerald, when a map of it lies in the folder "hacks". It keeps its saves apart and uses
  /// the graphics of Emerald. Runs before anything asks for the data folder.
  @MainActor private static func hack(_ options: Options) throws {
    guard let rom = options.rom, let data = try? Data(contentsOf: Launcher.url(rom)), data.count > 16 << 20 else { return }
    let digest = Library.identify(data), folder = Bundle.main.bundleURL.appendingPathComponent("hacks"), fm = FileManager.default
    for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "map" {
      guard let handle = try? FileHandle(forReadingFrom: file), let head = try handle.read(upToCount: 28), head.count == 28,
        head.dropFirst(8).map({ String(format: "%02x", $0) }).joined() == digest else { continue }
      let environment = ProcessInfo.processInfo.environment
      let base = environment["SD_DATA"].map(Launcher.url) ?? Launcher.url(environment["LOCALAPPDATA"] ?? "").appendingPathComponent("SuperdreamPort")
      if environment["SD_CONTENT"] == nil {
        let packs = base.appendingPathComponent("Packs/\(EmeraldPackage.revision)/generations")
        guard let pack = try fm.contentsOfDirectory(at: packs, includingPropertiesForKeys: nil).first(where: {
          fm.fileExists(atPath: $0.appendingPathComponent("scene.json").path) }) else { throw Problem("Start Emerald once to install the graphics.") }
        hostSetEnvironment("SD_CONTENT", pack.path)
      }
      let own = base.appendingPathComponent("Hacks/" + file.deletingPathExtension().lastPathComponent)
      try fm.createDirectory(at: own, withIntermediateDirectories: true)
      hostSetEnvironment("SD_DATA", own.path)
      hostSetEnvironment("SD_HACK", file.path)
      return
    }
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
    try hack(options)
    if !options.english, ProcessInfo.processInfo.environment["SD_HACK"] == nil {
      // Text in another language, when the player has made one. See windows/language.
      let folder = Bundle.main.bundleURL.appendingPathComponent("language")
      for (name, file) in [("SD_LANGUAGE", "text.bin"), ("SD_INTERFACE", "interface.tsv")] {
        let path = folder.appendingPathComponent(file).path
        if ProcessInfo.processInfo.environment[name] == nil, FileManager.default.fileExists(atPath: path) { hostSetEnvironment(name, path) }
      }
    }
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
