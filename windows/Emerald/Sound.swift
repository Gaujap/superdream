// The choices for the sounds that windows/audio.py takes from Alpha Sapphire. Without its folder they change nothing.
import CartridgeUI
import Foundation

@MainActor enum ReplacedSound {
  static let music = HostChoice("music", "Music", ["Game Boy", "Alpha Sapphire"], standard: 1) { apply(music: $0 == 1) }
  static let cries = HostChoice("cries", "Cries", ["Game Boy", "Alpha Sapphire"], standard: 1) { apply(cries: $0 == 1) }

  private static var wanted = (music: false, cries: false)
  private static let found: Bool = {
    let environment = ProcessInfo.processInfo.environment
    let base = environment["SD_BASE"].map { URL(fileURLWithPath: $0) } ?? Library.directory
    return soundFolder(environment["SD_AUDIO"] ?? base.appendingPathComponent("Audio").path)
  }()
  private static func apply(music: Bool? = nil, cries: Bool? = nil) {
    wanted = (music ?? wanted.music, cries ?? wanted.cries)
    if found { soundReplace(wanted.music, wanted.cries) }
  }
}
