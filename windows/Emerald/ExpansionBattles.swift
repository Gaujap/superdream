// Bodies for the battles of a game built from pokeemerald-expansion. Species that Emerald knows use its models. For all others a list
// beside the map, hacks/NAME.species, names a folder in "dex" of the graphics or in Dex of the data folder. Without one the cartridge's
// own picture stands in the scene and faces the camera. It is made into a pack of the same format on the player's PC.
import CoreGraphics
import Foundation
import ImageIO
import simd

enum ExpansionBattles {
  private static let environment = ProcessInfo.processInfo.environment
  private static let map = environment["SD_HACK"]

  static let choices: [HostChoice] = map == nil ? [] : [
    HostChoice("hackBattles", "3D battles", ["Off", "On"], standard: 1) { expansionEnable($0 == 1) }
  ]

  // MARK: Models

  /// Number of the species: folder, folder in rare colours.
  private static let folders: [Int32: [String]] = {
    guard let map else { return [:] }
    let file = URL(fileURLWithPath: map).deletingPathExtension().appendingPathExtension("species")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
    var out = [Int32: [String]]()
    for line in text.split(whereSeparator: \.isNewline) {
      let p = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
      guard p.count > 3, let id = Int32(p[0]), !p[3].isEmpty else { continue }
      out[id] = Array(p[3...].prefix(2))
    }
    return out
  }()
  /// The model of a species that Emerald does not have, from any thread.
  static func folder(_ id: Int32, shiny: Bool) -> URL? {
    guard own(id) else { return nil }
    let names = folders[id - Int32(ExpansionOwn)] ?? [], roots = [Duel.directory] + (home.map { [$0.appendingPathComponent("Dex")] } ?? [])
    for name in shiny ? names.reversed() : Array(names.prefix(1)) where !name.isEmpty && !name.contains("..") {
      for root in roots where FileManager.default.fileExists(atPath: root.appendingPathComponent("\(name)/manifest.json").path) { return root.appendingPathComponent(name) }
    }
    return nil
  }
  private static var looks = [String: SpeciesAppearance?]()

  static func own(_ id: Int32) -> Bool { id >= Int32(ExpansionOwn) }

  /// On the game thread. Nil: this battle stays in the game's own picture.
  static func look(_ id: Int32, shiny: Bool) -> SpeciesAppearance? {
    // The option for the models can change between two battles.
    let key = "\(Duel.directory.path)/\(id)/\(shiny)"
    if let known = looks[key] { return known }
    let found = folder(id, shiny: shiny).flatMap(model) ?? board(id, shiny: shiny)
    looks.updateValue(found, forKey: key)
    return found
  }
  private static let home = (environment["SD_BASE"] ?? environment["SD_DATA"]).map { URL(fileURLWithPath: $0) }

  /// The catalog of Emerald keeps the extent of a body, which a pack does not repeat. Read it from the mesh.
  private static func model(_ folder: URL) -> SpeciesAppearance? {
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
      var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let plain = try? JSONDecoder().decode(SpeciesAppearance.Pack.self, from: data),
      let first = SpeciesAppearance(pack: plain, directory: folder) else { return nil }
    let body = BattleStage.body(plain.species, first)
    fields["bounds"] = [[-body.half, 0, -body.back], [body.half, body.ridge.map(\.y).max() ?? body.top.y, body.front]].map { $0.map(Double.init) }
    guard let whole = try? JSONSerialization.data(withJSONObject: fields),
      let pack = try? JSONDecoder().decode(SpeciesAppearance.Pack.self, from: whole) else { return first }
    return SpeciesAppearance(pack: pack, directory: folder) ?? first
  }

  // MARK: Pictures

  private static let side = 64, fine = 256, format = 1
  private static let pixel: Float = 0.030  // of the cartridge, in the world
  private static let prefix = "board-"
  static func isBoard(_ look: SpeciesAppearance?) -> Bool { look?.pack.key.hasPrefix(prefix) == true }

  private static func board(_ id: Int32, shiny: Bool) -> SpeciesAppearance? {
    guard let root = environment["SD_DATA"] else { return nil }
    let key = prefix + "\(id - Int32(ExpansionOwn))" + (shiny ? "-shiny" : "")
    let folder = URL(fileURLWithPath: root).appendingPathComponent("Boards\(format)/\(key)")
    if let ready = model(folder) { return ready }
    guard let front = Picture(id, back: false, shiny: shiny) else { return nil }
    let back = Picture(id, back: true, shiny: shiny) ?? front
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try write([front, back], key: key, id: id, shiny: shiny, to: folder)
    } catch { return nil }
    return model(folder)
  }

  /// The drawing at four times its size with rounded steps, one number of a colour for each point.
  private struct Picture {
    let points: [UInt8]
    let colors: [SIMD3<UInt8>]
    init?(_ id: Int32, back: Bool, shiny: Bool) {
      var pixels = [UInt8](repeating: 0, count: side * side), palette = [UInt16](repeating: 0, count: 16)
      guard expansionPicture(id, back, shiny, &pixels, &palette), pixels.contains(where: { $0 != 0 }) else { return nil }
      var size = side
      while size < fine {
        pixels = Self.doubled(pixels, size)
        size *= 2
      }
      points = pixels
      colors = palette.map { c in
        let v = SIMD3(Int(c & 31), Int(c >> 5 & 31), Int(c >> 10 & 31))
        return SIMD3<UInt8>(truncatingIfNeeded: v &* 255 / 31)
      }
    }
    /// Scale2x: a corner takes the colour that its two sides share.
    private static func doubled(_ p: [UInt8], _ n: Int) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 4 * n * n)
      for y in 0..<n {
        for x in 0..<n {
          let e = p[y * n + x]
          let b = y > 0 ? p[(y - 1) * n + x] : 0, h = y < n - 1 ? p[(y + 1) * n + x] : 0
          let d = x > 0 ? p[y * n + x - 1] : 0, f = x < n - 1 ? p[y * n + x + 1] : 0
          let apart = b != h && d != f, at = 2 * y * 2 * n + 2 * x
          out[at] = apart && d == b ? d : e
          out[at + 1] = apart && b == f ? f : e
          out[at + 2 * n] = apart && d == h ? d : e
          out[at + 2 * n + 1] = apart && h == f ? f : e
        }
      }
      return out
    }
    /// Clear points take the nearest colour, so that no edge mixes with the background.
    func image() -> Data {
      var ink = points, queue = points.indices.filter { points[$0] != 0 }
      while !queue.isEmpty {
        var next = [Int]()
        for i in queue {
          let x = i % fine
          for j in [x > 0 ? i - 1 : -1, x < fine - 1 ? i + 1 : -1, i - fine, i + fine] where ink.indices.contains(j) && ink[j] == 0 {
            ink[j] = ink[i]
            next.append(j)
          }
        }
        queue = next
      }
      var out = Data(capacity: ink.count * 4)
      for i in ink { let c = colors[Int(i)]; out.append(contentsOf: [c.x, c.y, c.z, 255]) }
      return out
    }
    /// The outline as rectangles of equal rows.
    func pieces() -> [(x0: Int, y0: Int, x1: Int, y1: Int)] {
      var done = [(x0: Int, y0: Int, x1: Int, y1: Int)](), open = [(x0: Int, y0: Int, x1: Int, y1: Int)]()
      for y in 0...fine {
        var runs = [(Int, Int)](), x = 0
        while y < fine, x < fine {
          guard points[y * fine + x] != 0 else { x += 1; continue }
          let start = x
          while x < fine, points[y * fine + x] != 0 { x += 1 }
          runs.append((start, x))
        }
        var kept = [(x0: Int, y0: Int, x1: Int, y1: Int)]()
        for var piece in open {
          if let i = runs.firstIndex(where: { $0.0 == piece.x0 && $0.1 == piece.x1 }) {
            runs.remove(at: i)
            piece.y1 = y + 1
            kept.append(piece)
          } else { done.append(piece) }
        }
        open = kept + runs.map { ($0.0, y, $0.1, y + 1) }
      }
      return done
    }
  }

  private static func write(_ pictures: [Picture], key: String, id: Int32, shiny: Bool, to folder: URL) throws {
    var mesh = Data(), chunks = [[String: Any]](), atlases = [[String: Any]]()
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { mesh.append(contentsOf: $0) } }
    for (n, picture) in pictures.enumerated() {
      let pieces = picture.pieces(), ground = pieces.map(\.y1).max() ?? fine
      let left = pieces.map(\.x0).min() ?? 0, right = pieces.map(\.x1).max() ?? fine, step = pixel * Float(side) / Float(fine)
      let vertex = mesh.count
      for p in pieces {
        for (x, y) in [(p.x0, p.y0), (p.x1, p.y0), (p.x1, p.y1), (p.x0, p.y1)] {
          // Seen from the front, +X of a body lies to the right.
          put(Int16((Float(x) - Float(left + right) / 2) * step * 768))
          put(Int16(Float(ground - y) * step * 768))
          put(Int16(0))
          put(Int16(x * 1024 / fine))
          put(Int16(y * 1024 / fine))
          mesh.append(contentsOf: [128, 188, 238, 0, 160, 160, 160, 0, 0, 0])
        }
      }
      let stride = mesh.count - vertex, start = mesh.count
      for i in 0..<UInt32(pieces.count) { for k in [0, 1, 2, 0, 2, 3, 0, 2, 1, 0, 3, 2] as [UInt32] { put(i * 4 + k) } }
      let skin = mesh.count
      for _ in 0..<pieces.count * 4 { mesh.append(contentsOf: [UInt8(n), 0, 0, 0, 255, 0, 0, 0]) }
      chunks.append(["vertex": vertex, "start": start, "stride": stride, "count": pieces.count * 12, "skin": skin, "poses": 1, "tex": n + 1, "actor": 256,
                     "material": 8, "left": -20, "right": 36, "near": -20, "far": 36, "top": 20])
      atlases.append(["file": "t\(n + 1).png", "source": n, "width": fine, "height": fine, "materials": ["body"]])
      try save(picture.image(), to: folder.appendingPathComponent("t\(n + 1).png"))
    }
    let joints = ["PlateA", "PlateB"].map { ["name": $0, "parent": -1, "pivot": [0, 0.5, 0]] as [String: Any] }
    try mesh.write(to: folder.appendingPathComponent("scene.bin"))
    try JSONSerialization.data(withJSONObject: ["bytes": mesh.count, "textures": pictures.count + 1, "chunks": chunks, "rigs": ["256": joints]] as [String: Any])
      .write(to: folder.appendingPathComponent("scene.json"))
    let manifest: [String: Any] = ["key": key, "species": Int(id), "national": 0, "form": "normal", "shiny": shiny, "actor": 256, "heightDm": 10,
      "geometry": key, "joints": 2, "source": "appearance-v4/\(id)", "atlases": atlases]
    try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
  }
  private static func save(_ rgba: Data, to url: URL) throws {
    guard let provider = CGDataProvider(data: rgba as CFData),
      let image = CGImage(width: fine, height: fine, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: fine * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
  }

  /// Once the graphics are there: tell the reader of evolutions which species have a body.
  private static var announced: URL?
  private static func announce() {
    guard announced != Duel.directory else { return }
    announced = Duel.directory
    for id in folders.keys { expansionModel(id, folder(id + Int32(ExpansionOwn), shiny: false) != nil) }
  }

  // MARK: Drawing

  private static var behind = [Int32: Bool]()
  /// Once the camera stands: turn each picture to it, and show the one of the side that it sees.
  static func face(_ poses: inout [Int32: Pose], _ palettes: inout [Int32: [simd_float4x4]], _ looks: [Int32: SpeciesAppearance]?, eye: SIMD4<Float>, time: Double) {
    guard map != nil else { return }
    announce()
    guard let looks else { return }
    for (slot, look) in looks where isBoard(look) {
      guard var pose = poses[slot] else { continue }
      let to = V2(eye.x, eye.z) - pose.position
      let seen = dot(V2(sin(pose.yaw), cos(pose.yaw)), to) / max(0.01, length(to))
      // Keep the side until the camera has clearly gone around.
      let back = behind[slot].map { $0 ? seen < 0.2 : seen < -0.2 } ?? (seen < 0)
      behind[slot] = back
      pose.yaw = atan2(to.x, to.y)
      pose.tilt *= 0.4
      poses[slot] = pose
      let breath = 0.012 * Float(sin(time * 3.1 + Double(slot)))
      let shown = simd_float4x4(diagonal: SIMD4(1 - breath * 0.5, 1 + breath, 1, 1)), hidden = simd_float4x4(diagonal: SIMD4(0, 0, 0, 1))
      palettes[slot] = back ? [hidden, shown] : [shown, hidden]
    }
  }

  // MARK: Words

  /// The name on the banner. A scene that is borrowed from another move must not say that move's name.
  static func title(_ beat: BattleBeat) -> String {
    guard expansionActive(), let id = (1...354).first(where: { BattleBeat.Move.cartridge($0) == beat.move }) else { return beat.move.rawValue.uppercased() }
    var name = [CChar](repeating: 0, count: 64)
    return expansionMoveName(id, &name, 64) ? String(cString: name).uppercased() : beat.move.rawValue.uppercased()
  }
  /// Effects follow the number. A name in another language, or of a later move, says nothing to them.
  static func style(_ move: Int32) -> BattleBeat.Move? { expansionActive() ? BattleBeat.Move.cartridge(move) : nil }
  static var moveMenu: String { expansionMega() ? "Mega Evolution is ready" : "Choose a move" }
}
