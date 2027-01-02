// The first Pokemon of the party that can fight walks behind the player, with the models and motions of RealPokemon.
// Presentation only, in world coordinates: the cartridge, its collisions and its save never learn of it.
import Foundation
import simd

/// A body ready to walk: its motions, measured away from the game thread.
final class CompanionBody: @unchecked Sendable {
  let url: URL
  private let finished = DispatchGroup()
  private var made: (motion: RealMotion, size: SIMD3<Float>, walk: Float, run: Float, turned: Float)?
  /// Nil until the measure is done, or if the model cannot walk.
  var ready: (motion: RealMotion, size: SIMD3<Float>, walk: Float, run: Float, turned: Float)? {
    finished.wait(timeout: .now()) == .success ? made : nil
  }
  init(_ url: URL, motion: URL) {
    self.url = url
    DispatchQueue.global(qos: .utility).async(group: finished) { [self] in made = Self.measure(url, motion) }
  }
  private struct Scene: Decodable {
    struct Chunk: Decodable { let count, vertex, stride: Int, skin: Int? }
    let chunks: [Chunk]
  }
  private static func measure(_ url: URL, _ place: URL) -> (RealMotion, SIMD3<Float>, Float, Float, Float)? {
    guard let motion = RealMotion(place), motion.clip("stand") != nil, motion.clip("walk") != nil, motion.clip("run") != nil,
      let text = try? Data(contentsOf: url.appendingPathComponent("scene.json")), let scene = try? JSONDecoder().decode(Scene.self, from: text),
      let data = try? Data(contentsOf: url.appendingPathComponent("scene.bin"), options: .mappedIfSafe) else { return nil }
    var points = [(at: SIMD4<Float>, joints: SIMD4<Int>, weights: SIMD4<Float>)]()
    let chunks = scene.chunks.filter { $0.count > 3 && $0.skin != nil }, every = max(1, chunks.reduce(0) { $0 + $1.stride / 20 } / 500)
    data.withUnsafeBytes { raw in
      for c in chunks where c.vertex + c.stride <= raw.count && c.skin! + c.stride / 20 * 8 <= raw.count {
        for i in stride(from: 0, to: c.stride / 20, by: every) {
          let p = raw.loadUnaligned(fromByteOffset: c.vertex + i * 20, as: SIMD3<Int16>.self), s = raw.loadUnaligned(fromByteOffset: c.skin! + i * 8, as: SIMD8<UInt8>.self)
          points.append((SIMD4(Float(p.x) / 768, Float(p.y) / 768, Float(p.z) / 768, 1), SIMD4(Int(s[0]), Int(s[1]), Int(s[2]), Int(s[3])),
                         SIMD4(Float(s[4]), Float(s[5]), Float(s[6]), Float(s[7])) / 255))
        }
      }
    }
    guard !points.isEmpty, points.allSatisfy({ $0.joints.max() < motion.joints }) else { return nil }
    func shape(_ clip: String, _ frame: Int) -> [SIMD3<Float>] {
      let m = motion.blend([.init(name: clip, frame: Float(frame))])
      return points.map { p in
        var v = SIMD4<Float>.zero
        for k in 0..<4 where p.weights[k] > 0 { v += p.weights[k] * (m[p.joints[k]] * p.at) }
        return SIMD3(v.x, v.y, v.z)
      }
    }
    let body = shape("stand", 0)
    let low = body.reduce(body[0]) { simd_min($0, $1) }, high = body.reduce(body[0]) { simd_max($0, $1) }
    /// Tiles a second under the feet that touch the ground.
    func speed(_ clip: String) -> Float {
      let n = motion.clip(clip)!.frames, shapes = (0..<n).map { shape(clip, $0) }
      let floor = shapes.reduce(Float.infinity) { min($0, $1.reduce(.infinity) { min($0, $1.y) }) } + 0.05 * max(0.4, high.y - low.y)
      var steps = [Float]()
      for i in 0..<n {
        let next = shapes[(i + 1) % n], back = shapes[i].indices.filter { shapes[i][$0].y < floor }.map { shapes[i][$0].z - next[$0].z }.sorted()
        if !back.isEmpty { steps.append(back[back.count / 2]) }
      }
      steps.sort()
      return steps.isEmpty ? 0 : max(0, steps[steps.count / 2] * 30)
    }
    /// Some show their joy with the back to the viewer.
    func facing(_ clip: String, _ frame: Int) -> Float {
      let m = motion.blend([.init(name: clip, frame: Float(frame))]).reduce(simd_float4x4(0)) { $0 + $1 }
      return atan2(m[2].x, m[2].z)
    }
    let front = facing("stand", 0), joy = (0..<(motion.clip("cheer")?.frames ?? 1)).map { f in
      let d = motion.clip("cheer") == nil ? 0 : facing("cheer", f) - front
      return atan2(sin(d), cos(d))
    }.sorted { abs($0) < abs($1) }
    let turned = abs(joy[joy.count / 2]) > 1.2 ? joy[joy.count / 2] : 0
    return (motion, high - low, speed("walk"), speed("run"), turned)
  }
}

enum Companion {
  static let id: Int32 = 950
  nonisolated(unsafe) private static var on = false
  static let choice = HostChoice("companion", "Pokémon that follows", ["No", "Yes"], standard: 1) { on = $0 == 1 }

  struct Act { let pack: URL, bones: [simd_float4x4], faces: [V2] }

  // MARK: Who walks

  private struct Lead: Equatable { var species: Int32, personality: UInt32, shiny: Bool, later = false }
  private static let forced: [Lead] = (ProcessInfo.processInfo.environment["SD_FOLLOW"] ?? "").split(separator: ",").compactMap { t in
    Int32(t.filter(\.isNumber)).map { Lead(species: $0, personality: 0, shiny: t.hasSuffix("s")) }
  }
  private static let hacked = ProcessInfo.processInfo.environment["SD_HACK"] != nil
  /// Species of a game with the order of the National Dex, in the order of Emerald.
  nonisolated(unsafe) private static var order: (folder: URL, list: [Int32?])?
  private static func own(_ species: Int32) -> Int32? {
    guard hacked else { return species }
    if order?.folder != Duel.directory {
      struct Index: Decodable { let nationalToInternal: [Int32?] }
      let data = try? Data(contentsOf: Duel.directory.appendingPathComponent("manifest.json"))
      order = (Duel.directory, data.flatMap { try? JSONDecoder().decode(Index.self, from: $0) }?.nationalToInternal ?? [])
    }
    return order!.list.indices.contains(Int(species)) ? order!.list[Int(species)] : nil
  }
  private static func appearance(_ l: Lead) -> SpeciesAppearance? {
    guard l.later else { return Duel.catalog?.lookup(l.species, personality: l.personality, shiny: l.shiny) }
    // pokemon.py names the species that Emerald does not have by their number in the changed game.
    for key in ["x\(l.species)" + (l.shiny ? "-shiny" : ""), "x\(l.species)"] {
      let place = Duel.directory.appendingPathComponent(key)
      guard let data = try? Data(contentsOf: place.appendingPathComponent("manifest.json")), let pack = try? JSONDecoder().decode(SpeciesAppearance.Pack.self, from: data) else { continue }
      if let look = SpeciesAppearance(pack: pack, directory: place) { return look }
    }
    return nil
  }
  private static let growth: [Int] = [0, 0, 0, 0, 0, 0, 1, 1, 2, 3, 2, 3, 1, 1, 2, 3, 2, 3, 1, 1, 2, 3, 2, 3]
  private static let misc: [Int] = [3, 2, 3, 2, 1, 1, 3, 2, 3, 2, 1, 1, 3, 2, 3, 2, 1, 1, 0, 0, 0, 0, 0, 0]
  private static func lead(_ time: Double) -> Lead? {
    if !forced.isEmpty { return forced[Int(time / 8) % forced.count] }
    guard let g = gameReadFrame()?.pointee else { return nil }
    func at(_ i: Int) -> UInt32 { UInt32(32 + 12 * i) }
    for slot in 0..<min(6, g.byte(0x0202_44e9)) {
      let p: UInt32 = 0x0202_44ec + 100 * slot, personality = g.word(p), key = personality ^ g.word(p + 4), k = Int(personality % 24)
      guard g.byte(p + 19) & 7 == 2, g.half(p + 86) > 0 else { continue }  // A sound record, no egg, able to fight.
      guard (g.word(p + at(misc[k]) + 4) ^ key) >> 30 & 1 == 0 else { continue }
      let species = Int32((g.word(p + at(growth[k])) ^ key) & 0xffff), known = own(species)
      guard species > 0 else { return nil }
      return Lead(species: known ?? species, personality: personality, shiny: SpeciesAppearance.isShiny(personality: personality, trainerID: g.word(p + 4)), later: known == nil)
    }
    return nil
  }

  // MARK: How it stands

  /// Those the console holds above the ground, by National Dex: the gap under them, in hundredths of their height.
  private static let floats: [Int32: Float] = [
    12: 47, 15: 33, 17: 37, 18: 36, 22: 50, 41: 65, 42: 99, 49: 25, 63: 15, 70: 44, 71: 9, 72: 26, 73: 19, 74: 59, 81: 99, 82: 53, 91: 32, 92: 69, 93: 39,
    109: 67, 110: 35, 116: 37, 117: 42, 118: 77, 119: 34, 123: 14, 130: 35, 137: 53, 142: 54, 144: 56, 145: 41, 146: 51, 151: 16, 164: 37, 165: 47, 166: 32,
    169: 49, 170: 38, 171: 72, 174: 64, 176: 38, 178: 26, 187: 53, 188: 58, 189: 56, 193: 52, 200: 48, 201: 65, 205: 32, 207: 10, 211: 66, 223: 59, 226: 61,
    227: 70, 230: 43, 233: 52, 249: 9, 251: 62, 267: 25, 269: 50, 277: 90, 278: 99, 279: 42, 284: 71, 291: 55, 292: 56, 318: 35, 319: 11, 320: 31, 329: 99,
    330: 15, 333: 47, 334: 89, 337: 42, 338: 34, 339: 99, 340: 72, 344: 23, 349: 60, 351: 73, 353: 59, 355: 42, 357: 58, 358: 30, 362: 31, 367: 96, 368: 65,
    369: 37, 370: 34, 373: 24, 374: 99, 375: 23, 380: 65, 381: 50, 382: 55, 384: 12, 385: 71,
    397: 36, 398: 84, 414: 42, 415: 99, 416: 28, 425: 40, 426: 22, 429: 27, 430: 64, 436: 88, 437: 32, 455: 27, 456: 42, 457: 24, 458: 99, 462: 23,
    468: 31, 469: 96, 472: 9, 474: 47, 476: 28, 477: 37, 478: 22, 479: 80, 480: 56, 481: 38, 482: 55, 488: 20, 489: 48, 491: 17, 517: 89, 518: 14,
    520: 51, 521: 23, 527: 55, 528: 36, 535: 92, 546: 76, 550: 60, 561: 23, 562: 40, 563: 10, 567: 9, 577: 94, 578: 49, 579: 56, 581: 43, 582: 30,
    583: 16, 584: 18, 589: 32, 592: 30, 593: 23, 594: 22, 599: 49, 600: 27, 601: 36, 602: 99, 603: 32, 604: 98, 605: 45, 606: 43, 608: 11, 609: 32,
    615: 29, 628: 53, 630: 47, 635: 9, 637: 13, 641: 19, 642: 18, 645: 21, 662: 48, 663: 49, 666: 39, 669: 30, 670: 63, 679: 58, 680: 45, 682: 55,
    686: 57, 690: 22, 693: 47, 703: 52, 707: 65, 708: 54, 710: 34, 714: 35, 715: 15, 717: 30, 719: 20, 720: 48, 732: 30, 738: 62, 742: 99, 743: 99,
    746: 99, 764: 26, 779: 63, 787: 13, 788: 22, 789: 54, 790: 99, 793: 19, 798: 43, 800: 9, 803: 82, 804: 17,
  ]
  private struct Frame { var scale: Float, hover: Float, radius: Float, gap: Float }
  private static func frame(_ size: SIMD3<Float>, national: Int32) -> Frame {
    var s = max(0.6, min(1, 0.5 / max(0.1, size.max())))  // The smallest can still be seen.
    let thin = max(size.x, size.y) < 0.5 * size.z
    s = min(s, 1.38 / size.y, (thin ? 2.4 : 1.7) / size.z, 1.7 / size.x)  // The largest still fit in a house.
    let hover = floats[national].map { min(0.55, max(0.1, $0 / 100 * size.y * s)) } ?? 0
    return Frame(scale: s, hover: hover, radius: min(0.7, max(0.2, 0.22 * (size.x + size.z) * s)), gap: min(1.6, max(1, 0.5 + 0.5 * size.z * s)))
  }

  // MARK: The walk

  private struct Crumb { var p: V2, lift: Float = 0, leap = SIMD3<Float>(0, 0, -1) }
  private struct State {
    var map: Int32 = -1, time = 0.0, hero = V2.zero, pace: Float = 0
    var at = V2.zero, speed: Float = 0, yaw: Float = 0, lift: Float = 0, leap = SIMD3<Float>(0, 0, -1)
    var trail = [Crumb]()
    var side: V2?, slide = V2.zero
    var shown: Float = 0, placed = false, calm: Float = 0
    var moving: Float = 0, hurry: Float = 0, cycle: Float = 0, still: Float = 0, look: Float?, glances = 0
    var cheer: Float = -1, wish: Float = -1, pressed = false
    var flash: (at: SIMD3<Float>, age: Float, out: Bool, size: Float)?
    var doors = Set<SIMD2<Int32>>()
    var next = 0.0, lead: Lead?, coming: Lead?
  }
  nonisolated(unsafe) private static var s = State()
  nonisolated(unsafe) private static var body: CompanionBody?
  nonisolated(unsafe) private static var look: SpeciesAppearance?

  /// The places where a Pokemon on the ground next to the player makes no sense, or would spoil a scene.
  private static func allowed(_ f: EmeraldProfile, _ poses: [Int32: Pose], _ hero: Pose) -> Bool {
    switch hero.graphic {
    case 0, 89, 3, 93, 191, 192: break
    default: return false
    }
    if hero.scale < 0.5 || hero.lift > 1 || poses[SurfRide.mount] != nil || poses[FlightArrival.shell] != nil { return false }
    if f.tunnel.active || f.caldera.active || f.awakening.active || f.spring.active || f.mirage.scripted || f.bloom.active { return false }
    if f.cable.shot != nil || f.ferry.riding || f.ferry.camera != nil || f.obstacle.active { return false }
    if f.orbit.active || f.ice.active || f.gates.active || f.trick.map != 0 || f.decorations.active { return false }
    return f.mapID != MovingTruck.map && f.mapID != CableRide.skyway && !CableRide.station(f.mapID) && !HumanCatalog.contestHall(f.mapID)
  }

  private static func wrap(_ a: Float) -> Float { atan2(sin(a), cos(a)) }
  private static func ease(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

  /// Free for the body: no wall, and nobody there.
  private static func free(_ p: V2, _ f: EmeraldProfile, _ poses: [Int32: Pose], rest: Bool) -> Bool {
    guard !f.follow.solid(Int(p.x.rounded()), Int(p.y.rounded())) else { return false }
    if rest, s.doors.contains(SIMD2(Int32(p.x.rounded()), Int32(p.y.rounded()))) { return false }
    return !poses.contains { $0.key != 255 && $0.key != id && $0.value.scale > 0 && simd_distance($0.value.position, p) < (rest ? 0.8 : 0.55) }
  }

  /// A place next to the player: behind, at a side, then anywhere near.
  private static func place(_ hero: Pose, _ f: EmeraldProfile, _ poses: [Int32: Pose], _ gap: Float, long: Float) -> V2? {
    let quarter = (hero.yaw / (.pi / 2)).rounded() * (.pi / 2), here = V2(hero.position.x.rounded(), hero.position.y.rounded())
    // A long body needs a second free tile for its tail. Without any such place it takes what there is.
    for (turn, tail): (Float, Bool) in [true, false].flatMap({ t in [.pi, .pi / 2, -.pi / 2, 0].map { ($0, t) } }) {
      let way = V2(sin(quarter + turn).rounded(), cos(quarter + turn).rounded())
      guard free(here + way, f, poses, rest: true) else { continue }
      let far = here + way * gap
      if tail, long > 1.1, !free(here + way * 2, f, poses, rest: false) { continue }
      return free(far, f, poses, rest: true) ? far : here + way
    }
    return nil
  }

  private static func vanish(at ground: Float) {
    guard let b = body?.ready, let look else { return }
    let k = frame(b.size, national: look.pack.national)
    s.flash = (SIMD3(s.at.x, ground + s.lift + k.hover + 0.5 * b.size.y * k.scale, s.at.y), 0, s.shown < 0.5, min(0.8, max(0.3, k.scale * b.size.max() * 0.5)))
  }

  /// Moves the companion to the moment of this picture. `ready` tells whether its model is on the graphics card, and asks for it if not.
  static func stage(_ f: EmeraldProfile, _ poses: inout [Int32: Pose], _ ground: (V2) -> Float, time: Double, ready: (URL) -> Bool) -> Act? {
    guard on, RealPokemon.active, let folder = RealPokemon.folder else { s = State(); body = nil; look = nil; return nil }
    let passed = time - s.time, dt = Float(min(0.1, max(0, passed)))
    s.time = time
    if let flash = s.flash { s.flash = flash.age > 0.6 ? nil : (flash.at, flash.age + dt, flash.out, flash.size) }
    guard let hero = poses[255] else { return nil }

    if time >= s.next || time < s.next - 1 {
      s.next = time + 0.2
      s.coming = lead(time)
    }
    if s.coming != s.lead, s.shown <= 0 {  // The one that walks now goes back first.
      s.lead = s.coming
      look = s.lead.flatMap(appearance)
      if let look {
        if body?.url != look.directory { body = CompanionBody(look.directory, motion: folder.appendingPathComponent("motion/" + look.directory.lastPathComponent.replacingOccurrences(of: "-shiny", with: ""))) }
      } else { body = nil }
    }

    // Where the player is now, after a border, a warp or a battle.
    if f.mapID != s.map {
      if let link = RegionStream.links(s.map).first(where: { $0.id == f.mapID }), simd_distance(s.hero - V2(link.x, link.z), hero.position) < 1.5 {
        let shift = V2(link.x, link.z)
        s.hero -= shift
        s.at -= shift
        for i in s.trail.indices { s.trail[i].p -= shift }
      } else {
        (s.placed, s.shown, s.flash) = (false, 0, nil)
      }
      s.map = f.mapID
      var xy = [Int32](repeating: 0, count: 32)
      s.doors = Set((0..<Int(townDoors(&xy))).map { SIMD2(xy[2 * $0], xy[2 * $0 + 1]) })
    }
    let step = simd_distance(hero.position, s.hero)
    if step > 1.2 { (s.placed, s.shown, s.pace) = (false, 0, 0) } else if dt > 0 { s.pace += (step / dt - s.pace) * (1 - exp(-16 * dt)) }
    let way = step > 0.0005 && step < 1.2 ? (hero.position - s.hero) / step : .zero
    s.hero = hero.position

    guard let b = body?.ready, let look, ready(look.directory) else { s.shown = 0; s.placed = false; return nil }
    let k = frame(b.size, national: look.pack.national)
    let may = allowed(f, poses, hero) && s.coming == s.lead
    s.calm = may && !gameLocked() && f.sceneOpacity > 0.8 ? s.calm + dt : 0
    if !s.placed {
      s.shown = 0
      guard s.calm > 0.2, hero.leap.z < 0, let spot = place(hero, f, poses, k.gap, long: b.size.z * k.scale) else { return nil }
      (s.at, s.trail, s.speed, s.moving, s.side, s.lift, s.leap) = (spot, [], 0, 0, nil, 0, SIMD3(0, 0, -1))
      s.slide = .zero
      s.yaw = atan2(hero.position.x - spot.x, hero.position.y - spot.y)
      (s.placed, s.still, s.look, s.cheer, s.wish) = (true, 0, nil, -1, -1)
      vanish(at: ground(spot))
    }

    // The path of the player. A loop in it is cut, so that turning back does not drag the companion around.
    if s.trail.last.map({ simd_distance($0.p, hero.position) > 0.04 || ($0.leap.z >= 0) != (hero.leap.z >= 0) }) ?? true {
      if hero.leap.z < 0 {
        var far: Float = 0, i = s.trail.count - 1
        var last = hero.position
        while i >= 0 {
          far += simd_distance(s.trail[i].p, last)
          last = s.trail[i].p
          if s.trail[i].leap.z >= 0 { break }
          if far > 0.5, simd_distance(last, hero.position) < 0.22 { s.trail.removeSubrange((i + 1)...); break }
          i -= 1
        }
      }
      s.trail.append(Crumb(p: hero.position, lift: hero.leap.z >= 0 ? hero.lift : 0, leap: hero.leap))
      if s.trail.count > 400 { s.trail.removeFirst(s.trail.count - 400) }
    }
    var length: Float = 0, air: Float = 0, runup: Float = 0, last = s.at, flying = false
    for c in s.trail {
      let d = simd_distance(c.p, last)
      length += d
      if c.leap.z >= 0 { air += d; flying = true } else if !flying { runup += d }
      last = c.p
    }
    let apart = simd_distance(s.at, hero.position)
    if apart < 0.5, s.leap.z < 0, !flying { s.trail = [Crumb(p: hero.position)]; length = apart }
    let old = s.at
    // Farther behind at speed, so that a sudden stop leaves room to slow down.
    var want = length - k.gap - 0.085 * s.pace
    // A jump over a ledge is made in one go, once there is room behind it.
    let waits = flying && s.leap.z < 0 && (hero.leap.z >= 0 || length - runup - air < 0.85 * k.gap)
    if waits { want = min(want, runup) }
    var goal = max(0, min(max(s.pace * 1.6, 3.2), s.pace + 5 * want))
    if want <= 0, s.pace < 0.3 { goal = 0 }
    if waits { goal = min(goal, 10 * runup) }
    if s.leap.z >= 0 { goal = min(4.4, max(goal, 3.75)) }
    s.speed += min(45 * dt, max(-45 * dt, goal - s.speed))
    var left = s.speed * dt
    while left > 0, let c = s.trail.first {
      let d = simd_distance(c.p, s.at)
      if c.leap.z >= 0, s.leap.z < 0, waits { break }
      if d <= left {
        (s.at, s.lift, s.leap) = (c.p, c.lift, c.leap)
        left -= d
        if s.trail.count == 1 { break }
        s.trail.removeFirst()
      } else {
        let t = left / d
        s.at += (c.p - s.at) * t
        s.lift += (c.lift - s.lift) * t
        if c.leap.z >= 0, s.leap.z >= 0 { s.leap.z += (c.leap.z - s.leap.z) * t } else if c.leap.z >= 0 { s.leap = c.leap } else if s.leap.z >= 0 { s.leap.z += (1 - s.leap.z) * t }
        left = 0
      }
    }

    // It makes way for the player who comes back, and for people who walk through its place.
    var push = V2.zero
    func part(_ from: V2, _ heading: V2, _ room: Float, ahead: Float, _ pace: Float) -> Bool {
      let away = s.at - from, d = simd_length(away)
      guard d < ahead else { return false }
      let across = V2(heading.y, -heading.x), sign: Float = simd_dot(across, away) < 0 ? -1 : 1
      let ways = heading == .zero ? [d > 0.01 ? away / d : V2(1, 0)] : [s.side, across * sign, across * -sign].compactMap { $0 }
      guard let w = ways.first(where: { free(s.at + $0 * 0.5, f, poses, rest: false) }) else { s.side = nil; return d < 0.3 }
      s.side = w
      let short = room - simd_dot(away, w)
      if short > 0 { push = w * min(max(pace, 2.5), short * 14) }
      return false
    }
    var squeezed = false
    if s.leap.z < 0, hero.leap.z < 0 {
      let closing = simd_dot(way, s.at - hero.position) > 0.3 * apart
      if s.pace > 0.3, closing { squeezed = part(hero.position, way, min(0.95, 0.38 + k.radius), ahead: 1.6, s.pace) }
      else if s.pace <= 0.3 || apart > 0.9 { s.side = nil }
      for (other, p) in poses where other >= 1000 && other < 1100 && p.scale > 0 && p.weight > 0.1 {
        if simd_distance(p.position, s.at) < 0.75 { _ = part(p.position, V2(sin(p.yaw), cos(p.yaw)), 0.34 + k.radius * 0.8, ahead: 0.75, 3) }
      }
    }
    s.slide += (push - s.slide) * (1 - exp(-18 * dt))
    if simd_length(s.slide) > 0.02, s.leap.z < 0 { s.at += s.slide * dt }

    // It comes out of its ball and goes back into it.
    let wanted = may && !squeezed, before = s.shown
    s.shown = min(1, max(0, s.shown + (wanted ? dt / 0.32 : -dt / 0.24)))
    if !wanted, before >= 1 { vanish(at: ground(s.at)) }
    if s.shown <= 0, !wanted { s.placed = false; return nil }

    // The animation follows the way really covered.
    let moved = s.at - old, v = dt > 0 ? simd_length(moved) / dt : 0
    s.moving += ((v > 0.25 ? 1 : 0) - s.moving) * (1 - exp(-11 * dt))
    s.still = v > 0.25 ? 0 : s.still + dt
    var aim = s.yaw, turn: Float = 9
    if v > 0.25 {
      aim = atan2(moved.x, moved.y)
      (s.look, s.cheer) = (nil, -1)
    } else {
      // Now and then it looks at the player, or at something else.
      let rest = 2.2 + Float(s.glances) * 5.5
      if s.still > rest {
        s.glances += 1
        let to = atan2(hero.position.x - s.at.x, hero.position.y - s.at.y)
        s.look = s.glances % 3 == 1 ? to : to + 0.75 * sin(Float(s.glances) * 2.4 + Float(look.pack.national))
      }
      if let l = s.look { (aim, turn) = (l, s.cheer >= 0 ? 7 : 3) }
    }
    if s.still == 0 { s.glances = 0 }
    let left2 = wrap(aim - s.yaw), spin = min(turn * dt, max(-turn * dt, left2 * (1 - exp(-10 * dt))))
    s.yaw += spin

    let walk = b.walk * k.scale, run = b.run * k.scale, planted = walk > 0.12
    let swap = planted && run > walk ? max(1, (walk * run).squareRoot() * 1.15) : 4.6
    s.hurry += ((v > (s.hurry > 0.5 ? swap * 0.88 : swap) ? 1 : 0) - s.hurry) * (1 - exp(-9 * dt))
    let n = (walk: Float(b.motion.clip("walk")!.frames), run: Float(b.motion.clip("run")!.frames))
    let own = (1 - s.hurry) * 30 / n.walk + s.hurry * 30 / n.run  // Cycles a second as made.
    let base = (1 - s.hurry) * walk + s.hurry * max(walk, run)
    let feet = max(v, abs(spin) / max(dt, 0.0001) * k.radius * 0.8)
    s.cycle += dt * own * (planted ? min(2.6, feet / max(0.1, base)) : 1 + 0.25 * s.moving)
    s.cycle -= s.cycle.rounded(.down)
    let stepping = max(s.moving, planted ? min(0.7, abs(spin) / max(dt, 0.0001) * 0.5) : 0)

    greet(hero, poses, apart, dt, still: v < 0.1)
    let clock = Float(time.truncatingRemainder(dividingBy: 4096)), stand = RealMotion.Moment(name: "stand", frame: clock * 30, weight: 1 - stepping)
    var mix = [stand, .init(name: "walk", frame: s.cycle * n.walk, weight: stepping * (1 - s.hurry)), .init(name: "run", frame: s.cycle * n.run, weight: stepping * s.hurry)]
    var main = stepping < 0.5 ? mix[0] : s.hurry < 0.5 ? mix[1] : mix[2]
    if s.cheer >= 0, let c = b.motion.clip("cheer") {
      let frame = s.cheer * 30, end = Float(c.frames - 1), w = ease(frame / 6) * (1 - ease((frame - end + 9) / 9))
      for i in mix.indices { mix[i].weight *= 1 - w }
      mix.append(.init(name: "cheer", frame: frame, weight: w))
      if w > 0.5 { main = mix[3] }
    }

    var pose = Pose(position: s.at, yaw: s.yaw - b.turned * (mix.count > 3 ? mix[3].weight : 0))
    let grown = ease(s.shown)
    pose.scale = k.scale * max(0.02, grown)
    pose.lift = s.lift + k.hover * grown + (k.hover > 0 ? 0.03 * sin(clock * 2.3) : 0)
    pose.leap = s.leap
    pose.flash = 0.9 * (1 - grown)
    poses[id] = pose
    RealPokemon.show(id, b.motion, main)
    let blink = (clock + Float(look.pack.national)).truncatingRemainder(dividingBy: 3.7) < 0.11
    let iris = look.materials.contains { $0.isIris }
    return Act(pack: look.directory, bones: b.motion.blend(mix), faces: [.zero] + look.materials.map { m in
      guard let t = m.tiles, !(iris && t.feature == .eyes) else { return .zero }
      let uv = b.motion.face(main, mouth: t.feature == .mouth)
      return uv == .zero && blink && t.feature == .eyes ? t.offset(for: .closed) : uv
    })
  }

  /// A press of A in front of it, when the cartridge has nothing to say there.
  private static func greet(_ hero: Pose, _ poses: [Int32: Pose], _ apart: Float, _ dt: Float, still: Bool) {
    if s.cheer >= 0 { s.cheer += dt; if s.cheer > Float(body?.ready?.motion.clip("cheer")?.frames ?? 0) / 30 { s.cheer = -1 } }
    let held = (gameReadFrame()?.pointee.half(0x0300_22ec) ?? 0) & 1 != 0
    defer { s.pressed = held }
    if gameLocked() { s.wish = -1; return }
    if held, !s.pressed, s.cheer < 0, still, apart < 1.9 {
      let to = s.at - hero.position
      if abs(wrap(atan2(to.x, to.y) - hero.yaw)) < 0.7 { s.wish = 0 }
    }
    guard s.wish >= 0 else { return }
    s.wish += dt
    if s.wish > 0.15 {
      (s.wish, s.cheer) = (-1, still ? 0 : -1)
      s.look = atan2(hero.position.x - s.at.x, hero.position.y - s.at.y)
    }
  }

  /// The light of the ball.
  static func draw(_ ink: inout BattleInk, eye: SIMD4<Float>, quiet: Bool) {
    guard on, !quiet, let f = s.flash else { return }
    typealias V = SIMD3<Float>
    let t = f.age / 0.55
    guard t < 1 else { return }
    let view = simd_normalize(V(eye.x, eye.y, eye.z) - f.at), right = simd_normalize(simd_cross(V(0, 1, 0), view)), up = simd_cross(view, right)
    let spread = f.out ? t * (2 - t) : 1 - t * t, fade = f.out ? 1 - t : sin(.pi * min(1, t + 0.25))
    for i in 0..<12 {
      let a = Float(i) * 2.4, r = f.size * (0.35 + 0.9 * spread * (0.7 + 0.3 * sin(a * 3)))
      let p = f.at + (right * cos(a) + up * sin(a)) * r + view * 0.2, size = (0.035 + 0.02 * sin(a * 5)) * (1 + 0.6 * fade)
      let tint = i % 3 == 0 ? SIMD4<Float>(1, 0.42, 0.36, 0.9 * fade) : SIMD4<Float>(1, 0.97, 0.88, 0.95 * fade)
      ink.quad(p - right * size, p + up * size * 1.7, p + right * size, p - up * size * 1.7, tint, tint)
    }
    var ring = [V](), width = [V]()
    for i in 0...28 {
      let a = Float(i) / 28 * 2 * .pi, n = right * cos(a) + up * sin(a)
      ring.append(f.at + n * (f.size * (0.2 + 0.95 * spread)) + view * 0.15)
      width.append(n * (0.06 * fade))
    }
    ink.strip(ring, width, SIMD4(1, 0.93, 0.8, 0.8 * fade), 1)
  }
}
