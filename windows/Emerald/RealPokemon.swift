// The Pokemon of the player's own 3DS game, made by windows/models/pokemon.py: packs like those of `dex`, and motions next to them.
// The engine asks here first. Without the folder, or with the option off, everything is as in the original project.
import Foundation
import ImageIO
import simd

final class RealMotion {
  struct Clip: Decodable { let frames: Int; let step: Float; let loop: Bool; let matrices, faces: Int; let shown, hit: Int? }
  private struct Index: Decodable { let joints: Int; let counts: [Int]; let clips: [String: Clip] }
  private let index: Index, data: Data
  init?(_ base: URL) {
    guard let j = try? Data(contentsOf: base.appendingPathExtension("json")), let i = try? JSONDecoder().decode(Index.self, from: j),
      let d = try? Data(contentsOf: base.appendingPathExtension("bin"), options: .mappedIfSafe), (1...64).contains(i.joints),
      i.clips.values.allSatisfy({ c in
        c.frames > 0 && c.matrices + c.frames * i.joints * 24 <= d.count && c.faces + c.frames * 16 <= d.count
          && (c.shown ?? 0) + c.frames * i.counts.count <= d.count
      }), i.clips["idle"] != nil
    else { return nil }
    (index, data) = (i, d)
  }
  var joints: Int { index.joints }
  func clip(_ name: String) -> Clip? { index.clips[name] }

  /// A moment of a clip, 30 frames a second, and how much it counts over the standing motion.
  struct Moment { var name: String, frame: Float, weight: Float = 1 }

  private func frames(_ c: Clip, _ t: Float) -> (Int, Int, Float) {
    let n = Float(c.frames)
    let x = c.loop ? t - (t / n).rounded(.down) * n : min(n - 1, max(0, t))
    let a = min(c.frames - 1, Int(x))
    return (a, c.loop ? (a + 1) % c.frames : min(c.frames - 1, a + 1), x - Float(a))
  }
  private func add(_ m: Moment, _ weight: Float, _ out: inout [simd_float4x4]) {
    guard weight > 0, let c = index.clips[m.name] else { return }
    let (a, b, k) = frames(c, m.frame), n = index.joints
    let all = decoded(m.name, c)
    for (f, w) in [(a, (1 - k) * weight), (b, k * weight)] where w > 0 {
      for j in 0..<n { out[j] += w * all[f * n + j] }
    }
  }
  // The stage asks for several moments of each fighter in every picture.
  private var clips = [String: [simd_float4x4]]()
  private func decoded(_ name: String, _ c: Clip) -> [simd_float4x4] {
    if let known = clips[name] { return known }
    let count = c.frames * index.joints, step = c.step
    let all = data.withUnsafeBytes { raw in
      (0..<count).map { i in
        func row(_ r: Int) -> SIMD4<Float> {
          let v = raw.loadUnaligned(fromByteOffset: c.matrices + i * 24 + r * 8, as: SIMD4<Int16>.self)
          return SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) * step
        }
        return simd_float4x4(rows: [row(0), row(1), row(2), .zero])
      }
    }
    clips[name] = all
    return all
  }
  func palette(_ idle: Moment, _ act: Moment?) -> [simd_float4x4] {
    var out = [simd_float4x4](repeating: simd_float4x4(diagonal: SIMD4(0, 0, 0, 1)), count: index.joints)
    let w = act.flatMap { index.clips[$0.name] == nil ? nil : $0.weight } ?? 0
    add(idle, 1 - w, &out)
    if let act { add(act, w, &out) }
    return out
  }
  /// Several moments at once. Their weights add up to one.
  func blend(_ moments: [Moment]) -> [simd_float4x4] {
    var out = [simd_float4x4](repeating: simd_float4x4(diagonal: SIMD4(0, 0, 0, 1)), count: index.joints)
    for m in moments { add(m, m.weight, &out) }
    return out
  }
  func face(_ m: Moment, mouth: Bool) -> SIMD2<Float> {
    guard let c = index.clips[m.name] else { return .zero }
    let at = c.faces + frames(c, m.frame).0 * 16 + (mouth ? 8 : 0)
    return data.withUnsafeBytes { SIMD2($0.loadUnaligned(fromByteOffset: at, as: Float.self), $0.loadUnaligned(fromByteOffset: at + 4, as: Float.self)) }
  }
  func count(_ part: Int, _ m: Moment) -> Int? { index.counts.indices.contains(part) ? shows(part, m) ? index.counts[part] : 3 : nil }
  private func shows(_ part: Int, _ m: Moment) -> Bool {
    guard part < index.counts.count, let c = index.clips[m.name], let s = c.shown else { return true }
    return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in raw[s + frames(c, m.frame).0 * index.counts.count + part] != 0 }
  }
}

enum RealPokemon {
  nonisolated(unsafe) static var folder: URL?
  nonisolated(unsafe) private static var on = false
  nonisolated(unsafe) private static var motions = [String: RealMotion?]()
  nonisolated(unsafe) private static var acts = [Int32: (motion: RealMotion, now: RealMotion.Moment)]()

  static let choice = HostChoice("pokemon", "3D Pokémon", ["Superdream", "Real models"], standard: 1) { n in
    on = n == 1 && folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) } == true
    hostPicture = face
  }
  static var active: Bool { on }
  /// Menus name the portraits of the content by their path: dex/25/face.png or rescue/face25.png.
  private static func face(_ path: String) -> String? {
    guard on, let folder, path.hasSuffix(".png") else { return nil }
    let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).suffix(3), last = parts.last ?? "", up = parts.dropLast().last ?? ""
    let key = last == "face.png" && parts.first == "dex" ? String(up) : up == "rescue" && last.hasPrefix("face") ? String(last.dropFirst(4).dropLast(4)) : ""
    let mine = folder.appendingPathComponent(key + "/face.png").path
    return !key.isEmpty && mine != path && FileManager.default.fileExists(atPath: mine) ? mine : nil
  }
  /// The folder with the packs of the species: this one, or the one of the content.
  static func dex(_ content: URL) -> URL { on ? folder! : content.appendingPathComponent("dex", isDirectory: true) }

  static func motion(_ pack: URL) -> RealMotion? {
    guard on, let folder else { return nil }
    let key = pack.lastPathComponent.replacingOccurrences(of: "-shiny", with: "")
    if let known = motions[key] { return known }
    let made = RealMotion(folder.appendingPathComponent("motion/" + key))
    motions.updateValue(made, forKey: key)
    return made
  }

  // What the fighter does now.
  private static func smooth(_ x: Float, _ a: Float, _ b: Float) -> Float {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
  }
  /// The age of a performance at which its blow comes (BattleBeat.ripe with the lead of the printer).
  private static func ripe(_ b: BattleBeat) -> Float {
    switch b.move {
    case .absorb: return 222
    case .rockTomb: return 241
    case .rockThrow: return 172
    case .quickAttack, .machPunch: return 144
    case .surf, .aeroblast: return 150
    case .leafBlade: return 172
    case .frenzyPlant: return 166
    case .outrage: return 182
    default: return 198
    }
  }
  static func act(_ m: RealMotion, _ id: Int32, _ event: Encounter) -> RealMotion.Moment? {
    let ally = id == event.ally.species
    func played(_ name: String, _ frame: Float, speed: Float = 1) -> RealMotion.Moment? {
      guard let c = m.clip(name) else { return nil }
      let end = Float(c.frames - 1)
      guard frame > 0, frame < end else { return nil }
      return .init(name: name, frame: frame, weight: smooth(frame, 0, 5) * (1 - smooth(frame, end - 7, end)))
    }
    if event.inBattle, let b = event.shot {
      if (b.side > 0) == ally {
        let name = b.ranged ? "special" : "attack"
        guard let c = m.clip(name) else { return nil }
        let hit = Float(c.hit ?? c.frames / 2)
        if let own = b.own { return played(name, hit + own / 2) }
        if b.missed { return played(name, hit + (b.age - 92) / 2) }
        if b.status { return played(name, hit + (b.age - 112) / 2) }
        return played(name, b.contact != nil ? hit + max(0, b.impact) / 2 : min(hit, hit + (b.performanceAge - ripe(b)) / 2))
      }
      if b.impact >= 0, !b.missed {
        if b.knockout {
          guard let c = m.clip("faint") else { return .init(name: "topple", frame: b.impact) }
          // The fall fits in the time the scene gives it.
          let start: Float = b.collapse ? 30 : 0, t = b.impact - start
          return .init(name: "faint", frame: min(Float(c.frames - 1), t * max(0.5, Float(c.frames) / (b.collapse ? 46 : 56))), weight: smooth(t, 0, 7))
        }
        return played("hurt", 1 + b.impact / 2)
      }
      return nil
    }
    if ally, event.sending { return played("land", (event.throwTime - 68) / 2) }
    if !ally, let t = event.foeThrow { return played("land", (Float(t) - 46) / 2) }
    return nil
  }
  private static func idle(_ id: Int32, _ tick: Int) -> RealMotion.Moment { .init(name: "idle", frame: Float(tick) / 2 + Float(id % 17) * 3) }

  /// The joints of a fighter. A pure reading of the event, so the stage may also ask about moments to come.
  static func palette(_ m: RealMotion, _ id: Int32, _ event: Encounter) -> [simd_float4x4] {
    let now = act(m, id, event)
    guard let now, now.name == "topple" else { return m.palette(idle(id, event.tick), now) }
    // A body without a fall of its own rolls over.
    let t = smooth(now.frame, 6, 34), roll = simd_float4x4(simd_quatf(angle: 1.5 * t * t, axis: SIMD3(0, 0, 1)))
    return m.palette(.init(name: "idle", frame: 0), nil).map { var a = roll * $0; a[3].y += 0.3 * t; return a }
  }
  static func play(_ slot: Int32, _ m: RealMotion, _ id: Int32, _ event: Encounter) -> [simd_float4x4] {
    acts[slot] = (m, act(m, id, event) ?? idle(id, event.tick))
    return palette(m, id, event)
  }
  /// The starters and the wild Pokemon of Route 101 stand in a scene of their own, without a battle of the usual kind.
  static func rescued(_ poses: [Int32: Pose]) -> [Int32: Int32] {
    var out = [Int32: Int32]()
    for id: Int32 in [277, 280, 283, 288] where poses[id] != nil { out[id] = id }
    return out
  }
  static func look(_ id: Int32, _ event: Encounter) -> SpeciesAppearance? { on && !event.duel.active ? Duel.catalog?.lookup(id) : nil }
  static func forget() { if !acts.isEmpty { acts.removeAll(keepingCapacity: true) } }
  /// The expression drawn for a motion. Nil while the fighter only stands: the engine makes it blink.
  static func face(_ pack: URL, _ id: Int32, _ event: Encounter, mouth: Bool) -> SIMD2<Float>? {
    guard let m = motion(pack), let now = act(m, id, event), m.clip(now.name) != nil else { return nil }
    return m.face(now, mouth: mouth)
  }
  /// A body outside of a battle, with the moment that decides which of its parts show.
  static func show(_ slot: Int32, _ m: RealMotion, _ now: RealMotion.Moment) { acts[slot] = (m, now) }
  /// Mouths come as separate parts, open or closed. A hidden part keeps one empty triangle.
  static func count(_ slot: Int32, _ part: Int, _ count: Int) -> Int {
    guard let a = acts[slot] else { return count }
    return a.motion.count(part, a.now) ?? count
  }

  // The other stages that show a body. They know a real one by the name of its joints.
  private static let name = "real:"
  static func joints(_ pack: URL) -> [RescueJoint] {
    guard let m = motion(pack) else { return [] }
    return (0..<m.joints).map { RescueJoint(name: name + pack.lastPathComponent, parent: $0 == 0 ? -1 : 0, pivot: .zero) }
  }
  private static func motion(_ mesh: EvolutionMesh) -> RealMotion? {
    guard let n = mesh.joints.first?.name, n.hasPrefix(name), let folder else { return nil }
    return motion(folder.appendingPathComponent(String(n.dropFirst(name.count))))
  }
  static func evolving(_ mesh: EvolutionMesh, _ act: EvolutionAct, _ event: Encounter) -> [simd_float4x4]? {
    guard let m = motion(mesh) else { return nil }
    let still = idle(Int32(mesh.species), act.tick)
    guard let t = act.leap ?? act.cry.map({ $0 - 30 }), t > 0, let c = m.clip("cheer") else { return m.palette(still, nil) }
    let end = Float(c.frames - 1), f = min(end, t / 2)
    return m.palette(still, .init(name: "cheer", frame: f, weight: smooth(f, 0, 5) * (1 - smooth(f, end - 8, end))))
  }
  static func saluting(_ mesh: EvolutionMesh, _ t: Float, _ salute: Float) -> [simd_float4x4]? {
    guard let m = motion(mesh) else { return nil }
    return m.palette(.init(name: "idle", frame: t * 30), .init(name: "cheer", frame: salute * 24, weight: salute * 0.9))
  }

  /// The catalog of the content. The awakening of the legends was authored for its bodies.
  static var authored: SpeciesAppearance.Catalog? {
    guard on else { return Duel.catalog }
    let place = content.appendingPathComponent("dex", isDirectory: true)
    if let known = original, known.0 == place { return known.1 }
    original = (place, SpeciesAppearance.Catalog(directory: place))
    return original?.1
  }
  nonisolated(unsafe) private static var original: (URL, SpeciesAppearance.Catalog?)?
}
