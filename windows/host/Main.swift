// superdream.exe
import CartridgeUI
import Emerald
import Foundation
import HostNative
import Metal

@main struct Superdream {
  @MainActor static func main() {
    hostAttachConsole()
    setvbuf(stdout, nil, _IONBF, 0)
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--help") { print(Options.usage); return }
    var automatic = false
    do {
      let options = try Options(arguments)
      automatic = options.frames > 0 || options.install || options.layer != nil
      try run(options)
    } catch {
      print("superdream: \(error.localizedDescription)")
      if !automatic { _ = ask("superdream cannot continue", error.localizedDescription, icon: .error, ["Close"]) }
      leave(1)
    }
    leave(0)  // Background work of the title does not outlive its window.
  }

  private static func leave(_ code: Int32) {
    hostUnclaim()
    metalWaitUntilIdle()
    metalSavePipelineCache()
    hostExit(code)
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
      let base = (environment["SD_BASE"] ?? environment["SD_DATA"]).map(Launcher.url) ?? Launcher.url(environment["LOCALAPPDATA"] ?? "").appendingPathComponent("SuperdreamPort")
      if environment["SD_CONTENT"] == nil {
        // The generation that Emerald plays, with the player's own models.
        let store = base.appendingPathComponent("Packs/\(EmeraldPackage.revision)")
        let active = (try? Data(contentsOf: store.appendingPathComponent("active.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard let pack = (active?["generation"] as? String).map({ store.appendingPathComponent("generations/" + $0) }),
          fm.fileExists(atPath: pack.appendingPathComponent("scene.json").path) else { throw Problem("Start Emerald once to install the graphics.") }
        hostSetEnvironment("SD_CONTENT", pack.path)
      }
      let own = base.appendingPathComponent("Hacks/" + file.deletingPathExtension().lastPathComponent)
      try fm.createDirectory(at: own, withIntermediateDirectories: true)
      hostSetEnvironment("SD_BASE", base.path)
      hostSetEnvironment("SD_DATA", own.path)
      hostSetEnvironment("SD_HACK", file.path)
      let text = file.deletingPathExtension().appendingPathExtension("text").path
      if !options.english, environment["SD_LANGUAGE"] == nil, fm.fileExists(atPath: text) {
        hostSetEnvironment("SD_LANGUAGE", text)
        hostSetEnvironment("SD_INTERFACE", Bundle.main.bundleURL.appendingPathComponent("language/interface.tsv").path)
      }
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

  /// A line in "problems.txt" of the data folder.
  private static func note(_ text: String) {
    let file = Library.directory.appendingPathComponent("problems.txt"), line = "\(Date()) \(text)\n"
    let old = (try? Data(contentsOf: file)) ?? Data()
    try? (old.suffix(20000) + Data(line.utf8)).write(to: file)
  }

  @MainActor private static func run(_ options: Options) throws {
    let automatic = options.frames > 0
    if options.fullscreen { hostSetEnvironment("SD_COUCH", "1") }
    try hack(options)
    if !options.english, ProcessInfo.processInfo.environment["SD_HACK"] == nil {
      // Text in another language, when the player has made one. See windows/language.
      let folder = Bundle.main.bundleURL.appendingPathComponent("language")
      for (name, file) in [("SD_LANGUAGE", "text.bin"), ("SD_INTERFACE", "interface.tsv")] {
        let path = folder.appendingPathComponent(file).path
        if ProcessInfo.processInfo.environment[name] == nil, FileManager.default.fileExists(atPath: path) { hostSetEnvironment(name, path) }
      }
    }
    Library.directory.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { hostWatchCrashes($0) }
    guard hostStart() else { throw Problem("Windows video is unavailable.") }
    defer { hostEnd() }
    let name = Library.identify(Data(Library.directory.path.lowercased().utf8))
    var claimed = hostClaim("Local\\superdream-" + name)
    for _ in 0..<40 where !claimed && ProcessInfo.processInfo.environment["SD_RESET"] != nil {
      Thread.sleep(forTimeInterval: 0.25)
      claimed = hostClaim("Local\\superdream-" + name)
    }
    if !claimed, !automatic, hostShowOther() { return }
    guard claimed else { throw Problem("superdream is already running with the same saves.") }
    if options.install { return try install() }
    if let layer = options.layer {
      _ = try GraphicsPack(for: EmeraldPackage.self).install(file: Launcher.url(layer))
      return print("installed \(layer)")
    }
    var launcher = Launcher(settings: .load(), automatic: automatic)
    var path = options.rom
    while let game = try launcher.cartridge(path), let content = try launcher.graphics(for: game) {
      let player = try Player(game, content: content, options: options, settings: launcher.settings)
      let next = try player.run()
      launcher.settings = player.settings
      if !automatic { launcher.settings.save() }
      if player.broken {
        // Twice within two minutes: the scene itself is at fault. Come back in the original picture, which R3 changes again.
        let now = Date().timeIntervalSince1970, last = Double(ProcessInfo.processInfo.environment["SD_RESET"] ?? "") ?? 0
        hostSetEnvironment("SD_PLAIN", now - last < 120 ? "1" : "0")
        hostSetEnvironment("SD_RESET", String(now))
        note("graphics card reset at tick \(HostInput.ticks)")
        _ = hostRelaunch()
        return
      }
      guard case .open(let other) = next else { return }
      path = other
    }
  }
}
