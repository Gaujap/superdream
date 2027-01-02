// Options that parts of this port add to the pause menu, on a page of their own. A part declares its choice in its own file and
// adds one line to `all`. The host draws, remembers and applies them, so nothing else has to change.
import Foundation

public struct HostChoice: Sendable {
  public let id, title: String
  public let values: [String]
  public let standard: Int
  public let apply: @MainActor @Sendable (Int) -> Void
  public init(_ id: String, _ title: String, _ values: [String], standard: Int = 0, apply: @escaping @MainActor @Sendable (Int) -> Void) {
    (self.id, self.title, self.values, self.standard, self.apply) = (id, title, values, standard, apply)
  }
}

@MainActor public enum HostChoices {
  /// One line for each part, in the order of the menu.
  public static let all: [HostChoice] = [
    RealPokemon.choice, Companion.choice, RealPeople.choice,
    ReplacedSound.music, ReplacedSound.cries,
  ] + ExpansionBattles.choices
  public static let all: [HostChoice] = FreeCamera.choices + Ambience.choices + [
  ]

  private static var chosen = [String: Int]()
  private static var file: URL?
  /// Reads and applies the remembered values. Called before a game opens. SD_CHOICES="id=1,other=0" overrides them in tests.
  public static func load(_ url: URL) {
    file = url
    RealPokemon.folder = ProcessInfo.processInfo.environment["SD_POKEMON"].map { URL(fileURLWithPath: $0) } ?? url.deletingLastPathComponent().appendingPathComponent("Pokemon")
    RealPeople.folder = ProcessInfo.processInfo.environment["SD_PEOPLE"].map { URL(fileURLWithPath: $0) } ?? url.deletingLastPathComponent().appendingPathComponent("People")
    chosen = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))) ?? [:]
    for pair in (ProcessInfo.processInfo.environment["SD_CHOICES"] ?? "").split(separator: ",") {
      let p = pair.split(separator: "=")
      if p.count == 2, let n = Int(p[1]) { chosen[String(p[0])] = n }
    }
    for c in all { c.apply(value(c)) }
  }
  public static func value(_ c: HostChoice) -> Int {
    let n = chosen[c.id] ?? c.standard
    return c.values.indices.contains(n) ? n : c.standard
  }
  public static func step(_ c: HostChoice, _ by: Int) {
    let n = (value(c) + by + c.values.count) % c.values.count
    chosen[c.id] = n
    c.apply(n)
  }
  public static func save() {
    guard let file else { return }
    try? JSONEncoder().encode(chosen).write(to: file, options: .atomic)
  }
}
