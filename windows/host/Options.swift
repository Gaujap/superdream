// Command line and remembered settings.
import AVFAudio
import CartridgeUI
import Emerald
import Foundation

struct Options {
  var rom: String?
  /// Emulated frames before the program ends. Runs without a visible window on a clock of its own.
  var frames = 0
  var screenshot: String?
  var keys: String?
  var width = 0, height = 0
  var scale = 0.0
  var layer: String?
  var original = false, windowed = false, fullscreen = false, install = false, english = false, every = 0

  static let usage = """
    superdream [game.gba] [options]
      --frames N          end after N emulated frames, without a window or sound
      --screenshot PNG    save the last picture
      --every N           also save every Nth picture, as PNG-000N.png
      --keys TAPE         play a tape: lines of "frame KEY+KEY", or "frame -"
      --size WxH          picture size in pixels
      --scale K           pixels per point of the interface
      --original          begin with the original picture
      --fullscreen        begin in full screen, and do not open the menu when a gamepad disconnects
      --english           ignore the language folder beside the program
      --install           download and verify the graphics without any dialog, then end
      --layer PACK        install personal artwork, then end. See windows/avatar.py
      --windowed          run --frames in real time, in a window with sound
    Environment: SD_CONTENT (extracted graphics), SD_DATA (saves and settings), SD_SHADERS, SD_HARDWARE

    """

  init(_ arguments: [String]) throws {
    var rest = arguments[...]
    func value(_ name: String) throws -> String {
      guard let v = rest.popFirst() else { throw Problem("\(name) needs a value") }
      return v
    }
    func number(_ name: String) throws -> Int {
      guard let n = Int(try value(name)), n > 0 else { throw Problem("\(name) needs a positive number") }
      return n
    }
    while let a = rest.popFirst() {
      switch a {
      case "--frames": frames = try number(a)
      case "--screenshot": screenshot = try value(a)
      case "--every": every = try number(a)
      case "--keys": keys = try value(a)
      case "--size":
        let parts = try value(a).split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts.allSatisfy({ (64...8192).contains($0) }) else { throw Problem("--size needs WIDTHxHEIGHT") }
        (width, height) = (parts[0], parts[1])
      case "--scale":
        guard let k = Double(try value(a)), (0.5...8).contains(k) else { throw Problem("--scale needs a number from 0.5 to 8") }
        scale = k
      case "--original": original = true
      case "--windowed": windowed = true
      case "--fullscreen": fullscreen = true
      case "--install": install = true
      case "--layer": layer = try value(a)
      case "--english": english = true
      // The title reads some options of the iOS app itself, such as -UITest and -Touch.
      case _ where a.hasPrefix("--"): throw Problem("Unknown option \(a)")
      case _ where a.hasPrefix("-"): break
      default: rom = a
      }
    }
  }
}

struct Problem: LocalizedError {
  let text: String
  init(_ text: String) { self.text = text }
  var errorDescription: String? { text }
}

/// What the pause menu changes. One file for every game, beside Emerald's saves.
struct Quality: Codable {
  var detail = 1, shadows = 1, rate = 2, volume = 100, turbo = 4
  static let details: [(name: String, value: Double)] = [("Normal", 1), ("High", 1.5), ("Highest", 2)]
  static let shades: [(name: String, value: Double)] = [("Normal", 1), ("Fine", 2), ("Finest", 2.56)]
  static let rates: [(name: String, value: Int)] = [("60 pictures/s", 60), ("120 pictures/s", 120), ("All the screen can show", 1000)]

  /// Shared by all games: the data folder of Emerald.
  static var folder: URL { ProcessInfo.processInfo.environment["SD_BASE"].map(Launcher.url) ?? Library.directory }
  private static var file: URL { folder.appendingPathComponent("picture.json") }
  static func load() -> Quality {
    var q = (try? JSONDecoder().decode(Quality.self, from: Data(contentsOf: file))) ?? Quality()
    (q.detail, q.shadows, q.rate) = (min(max(q.detail, 0), 2), min(max(q.shadows, 0), 2), min(max(q.rate, 0), 2))
    (q.volume, q.turbo) = (min(max(q.volume, 0), 100), q.turbo == 2 ? 2 : 4)
    return q
  }
  func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }
  @MainActor func apply(opening: Bool) {
    hostQuality(detail: Self.details[detail].value, shadows: opening ? Self.shades[shadows].value : nil, rate: Self.rates[rate].value)
    AVAudioEngine.hostVolume = Float(volume * volume) / 10000
  }
}

struct Settings: Codable {
  var rom: String?
  var fullscreen = false
  var pauseUnfocused = true
  /// W, A, S and D walk. Otherwise A and S are the shoulder buttons.
  var letters = true
  var window: [Int]?

  private static var file: URL { Library.directory.appendingPathComponent("superdream.json") }
  static func load() -> Settings {
    (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))) ?? Settings()
  }
  func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? encoder.encode(self).write(to: Self.file, options: .atomic)
  }
}
