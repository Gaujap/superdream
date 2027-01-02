// Places that the player keeps by hand: the exact state together with the battery save of the same moment, so that neither can
// belong to another time. Loading one first keeps the present as place 0.
import CartridgeUI
import Foundation
import enum PlatformKit.QuickResume

struct Places {
  static let count = 5
  let digest: String
  private var folder: URL { Library.directory.appendingPathComponent("Places/" + digest, isDirectory: true) }
  private var save: URL { Library.directory.appendingPathComponent(digest + ".sav") }
  private var resume: URL { Library.directory.appendingPathComponent(digest + "-v1.state") }
  private func file(_ i: Int, _ kind: String) -> URL { folder.appendingPathComponent("\(i).\(kind)") }

  struct Note: Codable { var date: Date; var place: String }
  func note(_ i: Int) -> Note? {
    guard FileManager.default.fileExists(atPath: file(i, "state").path), FileManager.default.fileExists(atPath: file(i, "sav").path) else { return nil }
    return (try? JSONDecoder().decode(Note.self, from: Data(contentsOf: file(i, "json")))) ?? Note(date: .distantPast, place: "")
  }

  /// The game must be paused, which has just written its state. `battery` is the live save memory of the cartridge.
  func keep(_ i: Int, place: String, battery: Data?) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let state = try Data(contentsOf: resume)
    var saved = (try? Data(contentsOf: save)) ?? Data()
    // The file follows the memory with a short delay, and ends with the clock.
    if let battery, !battery.isEmpty {
      if saved.count >= battery.count { saved.replaceSubrange(0..<battery.count, with: battery) } else { saved = battery }
    }
    // The note last: without the two others it is not shown.
    try? FileManager.default.removeItem(at: file(i, "json"))
    try saved.write(to: file(i, "sav"), options: .atomic)
    try QuickResume.write(state, to: file(i, "state"), save: file(i, "sav"))
    try JSONEncoder().encode(Note(date: Date(), place: place)).write(to: file(i, "json"), options: .atomic)
  }

  /// Only after the game was closed. It opens again at that place.
  func bring(_ i: Int) throws {
    let state = try Data(contentsOf: file(i, "state")), battery = try Data(contentsOf: file(i, "sav"))
    try battery.write(to: save, options: .atomic)
    try QuickResume.write(state, to: resume, save: save)
  }
}
