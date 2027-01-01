// Finds the game and the graphics. Nothing here needs the 3D window.
import CartridgeUI
import Emerald
import Foundation
import HostNative

@MainActor struct Launcher {
  var settings: Settings
  let automatic: Bool

  /// An absolute path with forward slashes, as Foundation prefers.
  static func url(_ path: String) -> URL { URL(fileURLWithPath: path.replacingOccurrences(of: "\\", with: "/")).standardizedFileURL }

  private static func digest(_ url: URL) -> String? {
    guard ["gba", "gbc", "gb"].contains(url.pathExtension.lowercased()),
      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (192...33_554_432).contains(size),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return Library.identify(data)
  }

  /// The remembered game, or the supported one beside the program or in the data folder.
  private func known() -> URL? {
    if let rom = settings.rom, FileManager.default.fileExists(atPath: rom) { return URL(fileURLWithPath: rom) }
    let places = [Bundle.main.bundleURL, Library.directory, Library.directory.appendingPathComponent("Games")]
    for place in places {
      let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
      if let match = files.first(where: { $0.pathExtension.lowercased() == "gba" && Self.digest($0) == EmeraldPackage.revision }) { return match }
    }
    return nil
  }

  /// Nil when the user gives up, or when the classic player took over.
  mutating func cartridge(_ path: String?) throws -> Cartridge? {
    var next = path.map(Self.url) ?? known()
    while true {
      guard let url = next else {
        let answer = ask("Choose your game", """
          superdream plays a Game Boy Advance cartridge image that you own. Pokémon Emerald (English) gets 3D graphics. \
          All other Game Boy games run in the classic player.
          """, ["Choose a game file\n.gba, .gbc or .gb", "Quit"])
        guard answer == 0, let chosen = pick() else { return nil }
        next = Self.url(chosen)
        continue
      }
      guard let digest = Self.digest(url) else {
        if automatic { throw Problem("Cannot read a game from \(url.path)") }
        guard ask("This file cannot be played", "\(url.path)\n\nChoose an uncompressed .gba, .gbc or .gb file.", icon: .warning, ["Choose another…", "Quit"]) == 0
        else { return nil }
        settings.rom = nil
        next = pick().map(Self.url)
        continue
      }
      settings.rom = url.path
      if !automatic { settings.save() }
      let hacked = ProcessInfo.processInfo.environment["SD_HACK"] != nil
      guard digest == EmeraldPackage.revision || hacked else {
        try Self.classic(url)
        return nil
      }
      return Cartridge(url: url, digest: EmeraldPackage.revision, title: EmeraldPackage.label)
    }
  }

  static func classic(_ rom: URL) throws {
    let program = Bundle.main.bundleURL.appendingPathComponent("superdream-classic.exe").path.replacingOccurrences(of: "/", with: "\\")
    guard hostLaunch(program, rom.path.replacingOccurrences(of: "/", with: "\\")) else {
      throw Problem("superdream-classic.exe is missing from the program's folder.")
    }
  }

  /// Installs what the player put into the Models folder since the last time. A failure leaves the graphics as they are.
  private func models(_ pack: GraphicsPack, _ game: Cartridge, _ root: URL) -> URL {
    guard !automatic || ProcessInfo.processInfo.environment["SD_MODELS"] != nil, GraphicsPack.modelsChanged(),
      ProcessInfo.processInfo.environment["SD_HACK"] == nil else { return root }
    do {
      let result = try perform("Preparing your models") { work in
        guard let adapter = try EmeraldPackage.personalArtwork(rom: game.url, root: root) else { return ModelImport() }
        return try pack.importModels(adapter, root: root) { done, total, name in
          work.report(Double(done) / Double(max(1, total)), name.isEmpty ? "Installing…" : name)
        }
      }
      let text = ProcessInfo.processInfo.environment["SD_INTERFACE"] == nil
        ? "\(result.installed.count) installed, \(result.left.count) not used. Details are in report.txt in the Models folder."
        : "\(result.installed.count) installé(s), \(result.left.count) non utilisé(s). Le détail est dans report.txt, dans le dossier Models."
      if automatic { print(text) } else { _ = ask("Your models", text, ["Continue"]) }
      return try pack.installed() ?? root
    } catch {
      if automatic { print("models: \(error)") } else if !(error is CancellationError) { _ = ask("Your models were not installed", error.localizedDescription, icon: .error, ["Continue"]) }
      return root
    }
  }

  /// The folder with the graphics. Installs them first if the user agrees. Nil: play in the classic player, or quit.
  func graphics(for game: Cartridge) throws -> URL? {
    if let custom = ProcessInfo.processInfo.environment["SD_CONTENT"], !custom.isEmpty {
      let url = Self.url(custom)
      guard FileManager.default.fileExists(atPath: url.appendingPathComponent("scene.json").path) else {
        throw Problem("SD_CONTENT has no graphics: \(url.path)")
      }
      return url
    }
    let pack = GraphicsPack(for: EmeraldPackage.self)
    do {
      if let ready = try perform("Checking the graphics", { work in
        work.report(nil, "This takes longer after an update.")
        return try pack.installed()
      }) { return models(pack, game, ready) }
    } catch is CancellationError {
      return nil
    } catch {
      if automatic { throw error }
      guard ask("The installed graphics are damaged", "\(error.localizedDescription)\n\nInstalling them again does not touch your saves.", icon: .warning, ["Install again", "Quit"]) == 0
      else { return nil }
    }
    guard !automatic else { throw Problem("The graphics are not installed. Set SD_CONTENT or start the program once without --frames.") }
    while true {
      do {
        let offer = try? perform("Looking for the graphics") { _ in try await pack.offer() }
        let megabytes = offer.map { "\($0.downloadBytes / 1_000_000) MB from the project's GitHub page. Needs \($0.requiredBytes / 1_000_000) MB of space." }
        let answer = ask("Install the 3D graphics", "They are made by the superdream project and contain nothing from the cartridge.",
          ["Download\n" + (megabytes ?? "GitHub cannot be reached at the moment. Try again."), "Use a file\nA .prismpack that you already have", "Play without them\nThe original picture, in the classic player"])
        switch answer {
        case 0:
          guard let offer else { continue }
          return try perform("Downloading the graphics") { work in
            let total = offer.downloadBytes, start = Date()
            work.report(0, "Connecting…")
            return try await pack.install(offer) { done in
              let speed = Double(done) / max(0.1, Date().timeIntervalSince(start))
              let left = Int(Double(total - done) / max(1, speed))
              work.report(Double(done) / Double(total), done == total ? "Checking every file…"
                : "\(done / 1_000_000) of \(total / 1_000_000) MB, \(left >= 90 ? "\((left + 30) / 60) minutes" : "\(left) seconds") left")
            }
          }
        case 1:
          guard let path = pick(pack: true) else { continue }
          let file = Self.url(path)
          return try perform("Installing the graphics") { work in
            work.report(nil, "Unpacking and checking every file. This takes about a minute.")
            return try pack.install(file: file)
          }
        case 2:
          try Self.classic(game.url)
          return nil
        default: return nil
        }
      } catch is CancellationError {
        continue
      } catch {
        guard ask("The graphics were not installed", error.localizedDescription, icon: .error, ["Try again", "Quit"]) == 0 else { return nil }
      }
    }
  }
}
