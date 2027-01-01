// Models that the player supplies. Files in the "Models" folder of the data are converted and installed as a personal layer with
// the iOS console's own code. An emptied folder brings the public artwork back.
import CryptoKit
import Foundation

public struct ModelImport: Sendable {
  public var installed: [String] = [], left: [String] = []
  public init() {}
}

extension GraphicsPack {
  /// Folder for models, made on demand.
  public static var models: URL { Library.directory.appendingPathComponent("Models", isDirectory: true) }
  private static let record = "imported.json"
  private struct Record: Codable { var stamp: String; var layer: String? }

  private static func files() -> [(path: String, url: URL)] {
    let root = models.standardizedFileURL
    guard let scan = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    var out = [(path: String, url: URL)]()
    for case let url as URL in scan where url.pathExtension.lowercased() == "glb" {
      out.append((url.pathComponents.suffix(scan.level).joined(separator: "/"), url))
    }
    return out.sorted { $0.path < $1.path }
  }
  private static func stamp(_ files: [(path: String, url: URL)]) -> String {
    var hash = SHA256()
    for f in files {
      let info = try? FileManager.default.attributesOfItem(atPath: f.url.path)
      hash.update(data: Data("\(f.path)|\(info?[.size] ?? 0)|\((info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)\n".utf8))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  private static func previous() -> Record? {
    try? JSONDecoder().decode(Record.self, from: Data(contentsOf: models.appendingPathComponent(record)))
  }

  /// Whether the folder changed since the last import.
  public static func modelsChanged() -> Bool {
    let files = files(), old = previous()
    return files.isEmpty ? old?.layer != nil : old?.stamp != stamp(files)
  }

  /// `root` is the running generation. Returns what was installed, by the name of each character, and why a file was not.
  public func importModels(_ adapter: any PersonalArtwork, root: URL, progress: @Sendable (Int, Int, String) -> Void) throws -> ModelImport {
    let fm = FileManager.default, files = Self.files(), stamp = Self.stamp(files), old = Self.previous()
    var result = ModelImport(), chosen = [String: URL]()
    let scratch = try temporary().appendingPathComponent("superdream-models-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }
    let names = Dictionary(uniqueKeysWithValues: adapter.slots.map { ($0.id, $0.name + " (" + $0.detail + ")") })
    for (i, file) in files.enumerated() {
      try Task.checkCancellation()
      progress(i, files.count, file.path)
      let found = adapter.propose(file.path)
      guard found.count == 1, let slot = found.first else {
        result.left.append("\(file.path): " + (found.isEmpty ? "name not recognised" : "fits several characters")); continue
      }
      guard chosen[slot] == nil else { result.left.append("\(file.path): another file is used for \(names[slot] ?? slot)"); continue }
      let out = scratch.appendingPathComponent("m\(i)", isDirectory: true)
      do {
        let report = try adapter.convert(Data(contentsOf: file.url), slot: slot, to: out)
        guard report.status != .unsupported else { result.left.append("\(file.path): \(report.note)"); continue }
        chosen[slot] = out
        result.installed.append("\(names[slot] ?? slot): \(report.note)")
      } catch is CancellationError { throw CancellationError() } catch {
        result.left.append("\(file.path): \(error.localizedDescription)")
      }
    }
    progress(files.count, files.count, "")
    var layer = old?.layer
    if let last = layer { _ = try? store.removeOverlay(for: revision, id: last, validate: validate); layer = nil }
    if !chosen.isEmpty {
      guard let base = try InstalledContent.pointer(revision, in: InstalledContent.store(revision, storage: store.storage)) else { throw ContentStore.Failure.missing }
      let input = scratch.appendingPathComponent("artwork", isDirectory: true), pack = scratch.appendingPathComponent("models.dreampack")
      try adapter.assemble(chosen, to: input)
      let info = try store.makePersonal(input, for: revision, expectedGeneration: base.generation, to: pack)
      try store.install(pack, for: revision, expectedKind: .overlay, validate: validate)
      layer = info.layerID
    }
    try fm.createDirectory(at: Self.models, withIntermediateDirectories: true)
    try JSONEncoder().encode(Record(stamp: stamp, layer: layer)).write(to: Self.models.appendingPathComponent(Self.record), options: .atomic)
    let report = (["Installed: \(result.installed.count)"] + result.installed + ["", "Not used: \(result.left.count)"] + result.left).joined(separator: "\r\n")
    try? Data(report.utf8).write(to: Self.models.appendingPathComponent("report.txt"))
    return result
  }
}
