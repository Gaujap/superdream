// The Windows console has no shelf. These are the parts of ios/Console/Library/Library.swift that titles use.
import CryptoKit
import Foundation
import UIKit
import simd

public struct Cartridge: Sendable {
  public let url: URL, digest: String, title: String
  public internal(set) var study = false
  public internal(set) var rescuePreview = false
  public var slot: String { study ? "study" : digest }

  public init(url: URL, digest: String, title: String) {
    (self.url, self.digest, self.title) = (url, digest, title)
  }
}

public enum Library {
  /// Saves, settings and installed graphics. The classic player uses the same folder, so both share one battery save.
  public static let directory: URL = {
    let environment = ProcessInfo.processInfo.environment
    let url: URL
    if let custom = environment["SD_DATA"], !custom.isEmpty {
      url = URL(fileURLWithPath: custom, isDirectory: true)
    } else if let local = environment["LOCALAPPDATA"], !local.isEmpty {
      url = URL(fileURLWithPath: local, isDirectory: true).appendingPathComponent("SuperdreamPort", isDirectory: true)
    } else {
      url = FileManager.default.temporaryDirectory.appendingPathComponent("SuperdreamPort", isDirectory: true)
    }
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()

  /// Photographs of the handheld, written beside the program by windows/package.py.
  static let hardware: URL = {
    if let custom = ProcessInfo.processInfo.environment["SD_HARDWARE"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true)
    }
    let program = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    return program.deletingLastPathComponent().appendingPathComponent("Hardware", isDirectory: true)
  }()

  public enum Failure: LocalizedError {
    case unsupported
    public var errorDescription: String? {
      "Choose an uncompressed Game Boy, Game Boy Color, or Game Boy Advance cartridge recognized by mGBA."
    }
  }

  public static func identify(_ data: Data) -> String {
    // A game with a map to Emerald passes for it. The host gave it a data folder of its own. See Main.swift.
    if data.count > 16 << 20, ProcessInfo.processInfo.environment["SD_HACK"] != nil { return "f3ae088181bf583e55daf962a92bb46f4f1d07b7" }
    return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

/// Apple's Foundation has these. The port keeps everything it owns in one folder.
extension URL {
  public static var applicationSupportDirectory: URL { Library.directory }
  public static var temporaryDirectory: URL { FileManager.default.temporaryDirectory }
}

@MainActor public protocol ShelfCamera: AnyObject {
  var shelfProjection: simd_float4x4? { get }
  var awaitsProjection: Bool { get }
}

/// Only the iOS shelf opens a game through a transition.
@MainActor public func isOpeningFromLibrary(_ modal: UIViewController?) -> Bool { false }

/// Windows mixes the sound of all programs. There is no session to claim.
public enum GameAudioSession {
  public static func activate() throws {}
}
