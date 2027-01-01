// The host's view of the graphics installer. Downloads, signature checks, extraction, validation and activation are the
// iOS console's own code (PackDownload.swift, ContentStore.swift, InstalledContent.swift).
import Foundation

public struct GraphicsPack: Sendable {
  /// The iOS app version whose pack format and validators this port was built from.
  static let appVersion = "0.1.0"

  public struct Offer: Sendable {
    let pack: PackDownload
    public var downloadBytes: Int64 { pack.transferBytes }
    /// Space needed while installing.
    public var requiredBytes: Int64 { pack.spaceBytes }
  }

  public enum Failure: LocalizedError {
    case space(Int64)
    public var errorDescription: String? {
      switch self {
      case .space(let bytes): return "The graphics need \(bytes / 1_000_000) MB of free space while they are installed."
      }
    }
  }

  let revision: String
  let store: ContentStore
  let validate: @Sendable (URL) throws -> Void

  @MainActor public init<Title: GamePackage>(for title: Title.Type) {
    revision = Title.revision
    store = ContentStore(storage: Library.directory, assemble: Title.artworkAssembly)
    validate = { try Title.validate($0) }
  }

  init(revision: String, storage: URL, validate: @escaping @Sendable (URL) throws -> Void) {
    self.revision = revision
    store = ContentStore(storage: storage)
    self.validate = validate
  }

  /// The folder to play from, checked against the last validation. Nil before the first installation.
  public func installed() throws -> URL? {
    try InstalledContent.validatedRoot(for: revision, storage: store.storage, validate: validate)
  }

  /// Reads the signed catalog from the project's GitHub releases.
  public func offer() async throws -> Offer? {
    try await PackCatalog.lookup(for: revision).map { Offer(pack: $0) }
  }

  /// `progress` receives downloaded bytes on a background queue. Nothing becomes visible until every check has passed.
  public func install(_ offer: Offer, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
    let folder = try temporary()
    if let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
      Int64(free) < offer.requiredBytes { throw Failure.space(offer.requiredBytes) }
    return try await offer.pack.install(
      in: store, for: revision, directory: folder, protocolClass: nil, progress: progress, validate: validate)
  }

  /// A .prismpack or .dreampack the user already has.
  public func install(file: URL) throws -> URL { try store.install(file, for: revision, validate: validate) }

  /// On the drive of the installation, so that publishing is a rename. Leftovers of a killed run are removed.
  func temporary() throws -> URL {
    let url = store.storage.appendingPathComponent("Downloads", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    for name in try fm.contentsOfDirectory(atPath: url.path) where name.hasPrefix("superdream-") {
      try? fm.removeItem(at: url.appendingPathComponent(name))
    }
    return url
  }
}
