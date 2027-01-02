// The people of the player's own Alpha Sapphire, made by windows/models/people.py: packs like those of `humans`, and a real run.
// The engine asks here last. Without the folder, or with the option off, everything is as in the original project.
import Foundation
import Meadow
import simd

enum RealPeople {
  nonisolated(unsafe) static var folder: URL?
  nonisolated(unsafe) private static var on = false
  nonisolated(unsafe) private static var cast = [Int32: URL]()
  nonisolated(unsafe) private static var merged: (base: URL, packs: [Int32: URL])?

  static let choice = HostChoice("people", "Characters", ["Superdream", "Alpha Sapphire"], standard: 1) { n in
    if cast.isEmpty, let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("people.json")),
      let names = try? JSONDecoder().decode([String: String].self, from: data)
    {
      for (id, name) in names { if let id = Int32(id) { cast[id] = folder.appendingPathComponent("humans/" + name, isDirectory: true) } }
    }
    on = n == 1 && !cast.isEmpty
    merged = nil
  }

  static var active: Bool { on }
  static func over(_ packs: [Int32: URL]) -> [Int32: URL] {
    guard on else { return packs }
    if let merged, merged.base == content { return merged.packs }
    let all = packs.merging(cast) { $1 }
    merged = (content, all)
    return all
  }

  /// Where the other stages find their `humans`.
  static func home(_ root: URL) -> URL { on ? folder! : root }
  /// They lean over the back of a mount, where the riders of the project sit upright.
  static var seat: Float { on ? 0.15 : 0 }
  static var fighters: URL? { on ? folder?.appendingPathComponent("humans", isDirectory: true) : nil }
  /// Wally, learning to catch.
  static var student: URL? { on ? folder?.appendingPathComponent("humans/wallyPitch", isDirectory: true) : nil }

  /// The body that throws the first ball of a battle, with the track of its hand.
  nonisolated(unsafe) private static var pitchers = [Bool: Any]()
  static func pitcher<T>(_ old: T?, _ load: (URL) -> T?) -> T? {
    guard on, let folder, let port = gameReadFrame()?.pointee else { return old }
    let girl = HumanCatalog.femalePlayer(port)
    if let known = pitchers[girl] { return known as? T ?? old }
    let made = load(folder.appendingPathComponent(girl ? "humans/mayPitch" : "humans/brendanPitch"))
    pitchers[girl] = made ?? false
    return made ?? old
  }

  // The strides of the run lie behind the twelve of the walk: a third of the way, two thirds, and all of it.
  private static let strides = 12, steps = 3
  static func run(_ p: Pose, vertex: Int, start: Int, stride: Int, poses: Int, _ a: inout Int, _ b: inout Int, _ draw: inout MeadowDraw) {
    guard on, p.action.y > 0, poses == strides + 1, start - vertex == stride * (poses + steps * strides) else { return }
    let level = min(1, p.action.y)
    // The shader leans the body and lengthens its stride. These poses already do.
    draw.action.y = 0
    draw.motion.z -= 0.105 * p.action.y
    let step = Int((level * Float(steps)).rounded())
    guard step > 0, p.weight >= 0.97 else { return }
    a += stride * strides * step
    b += stride * strides * step
  }
}
