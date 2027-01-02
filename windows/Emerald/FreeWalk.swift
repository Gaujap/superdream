// Walking without the grid showing: the player stops where the stick is let go and keeps the way they look, gathers and loses
// speed, runs on a full push, and rides along rounded paths. The cartridge still walks from tile to tile with ordinary keys.
import CartridgeUI
import Foundation
import simd

/// Used on the main thread only, where the title ticks.
enum FreeWalk {
  nonisolated(unsafe) private(set) static var on = false
  nonisolated(unsafe) private static var full = false
  static let choices: [HostChoice] = [
    HostChoice("walk", "Moving around", ["As in the original", "Off the grid"], standard: 1) { on = $0 == 1; if !on { forget() } },
    HostChoice("run", "Running", ["With B", "Stick pushed fully"], standard: 1) { full = $0 == 1 },
  ]
  /// How far from the middle of the cartridge's tile the player may rest.
  private static let slack: Float = 0.6

  nonisolated(unsafe) private static var hero = FieldActor()
  nonisolated(unsafe) private static var velocity = V2.zero
  /// The way the body looks, as long as the cartridge faces the matching side.
  nonisolated(unsafe) private static var way: (angle: Float, face: Int32)?
  nonisolated(unsafe) private static var before: V2?
  private static func forget() { (velocity, way, before, trail, slip, course, hurry, assist) = (.zero, nil, nil, [], .zero, nil, 0, 0) }
  private static func wrap(_ a: Float) -> Float { atan2(sin(a), cos(a)) }

  // MARK: The pad
  // SD_STICK="300:0.7,-0.7 360:0,0": the left stick from a tick on. SD_WALK_LOG=1 writes every tick.
  nonisolated(unsafe) private static var script: [(tick: Int, stick: V2)] = (ProcessInfo.processInfo.environment["SD_STICK"] ?? "").split(separator: " ").compactMap {
    let p = $0.split(separator: ":"), v = p.last?.split(separator: ",").compactMap { Float($0) } ?? []
    return p.count == 2 && v.count == 2 ? Int(p[0]).map { ($0, V2(v[0], v[1])) } : nil
  }
  private static let scripted = ProcessInfo.processInfo.environment["SD_STICK"] != nil
  private static let logs = ProcessInfo.processInfo.environment["SD_WALK_LOG"] != nil
  nonisolated(unsafe) private static var forced = V2.zero, raw = V2.zero, fast = false, buttons = false, tick = 0
  nonisolated(unsafe) private static var axis: Int32 = 0, tile = SIMD2<Int32>.zero, debt = V2.zero

  /// Before the camera turns the stick.
  @MainActor static func read(_ stick: inout V2) {
    while let s = script.first, HostInput.ticks >= s.tick { script.removeFirst(); forced = s.stick }
    if scripted, forced != .zero || !HostInput.digital { stick = forced }
    raw = stick
    (buttons, tick) = (HostInput.digital && !(scripted && forced != .zero), HostInput.ticks)
  }
  /// After the camera turned it.
  @MainActor static func steer(_ keys: inout Int32, _ taps: inout Int32, _ stick: inout V2, living: Bool, stage: TouchPilot.Stage, field: EmeraldProfile?) {
    guard living, stage == .walking, let field, !field.tiled else { (fast, axis) = (false, 0); return }
    let r = simd_length(stick)
    if field.walksFreely {
      axis = 0
      fast = full && !buttons && r > (fast ? 0.9 : 0.98)
      if fast {  // B now slows down.
        if keys & 2 != 0 { keys &= ~2 } else { keys |= 2 }
        taps &= ~2
      }
      return
    }
    fast = false
    guard on, hero.cycling || hero.surfing, r > 0.42 else { (axis, debt) = (0, .zero); return }
    let c = cos(FreeCamera.angle), s = sin(FreeCamera.angle)
    let d = V2(c * raw.x + s * raw.y, c * raw.y - s * raw.x)
    stick = V2(directions.first { $0.1 == ride(d, field.follow) }!.0)
  }
  /// A slanted way is a stair of tiles. The next step goes to the side that lags behind most.
  private static func ride(_ d: V2, _ f: Follow) -> Int32 {
    let a = simd_abs(d), here = SIMD2(hero.tx, hero.tz)
    guard min(a.x, a.y) > 0.42 * max(a.x, a.y) else {
      (debt, axis) = (.zero, TouchPilot.cardinal(d, holding: axis))
      tile = here
      return axis
    }
    let across: Int32 = d.x > 0 ? 16 : 32, along: Int32 = d.y > 0 ? 128 : 64
    if here == tile, axis == across || axis == along { return axis }
    if axis != across && axis != along { debt = .zero }
    tile = here
    debt += a / (a.x + a.y)
    func clear(_ key: Int32) -> Bool {
      let p = here &+ directions.first { $0.1 == key }!.0
      guard !f.solid(Int(p.x), Int(p.y)), here.x >= 0, here.y >= 0, Int(here.x) < f.width, Int(here.y) < f.height,
        !f.others.contains(where: { $0.tx == p.x && $0.tz == p.y }) else { return false }
      // Never up a bank, a bridge or ashore by chance.
      let level = f.cells[Int(p.x) + Int(p.y) * f.width] >> 12, own = f.cells[Int(here.x) + Int(here.y) * f.width] >> 12
      return level == own || !hero.surfing && (level == 0 || own == 0)
    }
    let first = debt.x > debt.y ? across : along, second = first == across ? along : across
    axis = clear(first) ? first : clear(second) ? second : a.x > a.y ? across : along
    if axis == across { debt.x -= 1 } else { debt.y -= 1 }
    debt = simd_clamp(debt, V2(repeating: -1), V2(repeating: 1))
    return axis
  }

  // MARK: On foot
  /// The cartridge runs to keep up with a slanted walk.
  nonisolated(unsafe) private(set) static var hurry: Int32 = 0
  nonisolated(unsafe) private static var ran = 0, assist = 0

  static func look(_ d: V2, _ f: Follow) { if on { way = (atan2(d.x, d.y), f.face) } }
  /// A stick needs no time to only turn: a short push is a short way.
  static func quick(_ r: Float) -> Bool { on && !buttons && r > 0.5 }

  static func pace(_ delta: V2, _ d: V2, _ most: Float, sprint: Bool, from hero: FieldActor) -> V2 {
    guard on else { return delta }
    ran = hero.running ? 14 : max(0, ran - 1)
    let a = simd_abs(d), slanted = min(a.x, a.y) > 0.25
    hurry = slanted && !sprint ? 2 : 0
    assist = hurry != 0 ? 10 : max(0, assist - 1)
    var goal = delta
    // Two tiles for one slanted step: with the running shoes the cartridge makes up for it. At a run only the lead can.
    if slanted { goal *= sprint ? min(a.x + a.y, 1.15) : ran > 0 ? a.x + a.y : 1 }
    let change = goal - velocity, size = simd_length(change), room = most * 0.3
    velocity = size > room ? velocity + change * (room / size) : goal
    return velocity
  }
  /// The gait on the picture while the cartridge runs only to keep up.
  static func gait(_ a: FieldActor) -> FieldActor {
    guard on, assist > 0, a.id == 255, a.running else { return a }
    var b = a
    b.action -= 45
    return b
  }

  static func tile(_ f: Follow) -> V2? {
    guard on else { return nil }
    let tile = V2(Float(hero.tx), Float(hero.tz)), off = simd_abs(f.position + velocity * 1.5 - tile)
    return max(off.x, off.y) <= slack ? tile : nil
  }
  static func goal(_ t: TouchSteering) -> V2? { on && t.enabled && t.settling ? t.rest : nil }
  /// Comes to a stop near the cartridge's tile.
  static func coast(_ f: Follow, _ rest: V2) -> V2 {
    velocity *= 0.6
    if simd_length(velocity) < 0.002 { velocity = .zero }
    let p = f.project(f.position + velocity)
    let d = simd_clamp(p, rest - slack, rest + slack) - p, far = simd_length(d)
    return far < 0.004 ? p + d : p + d * (min(far, max(0.022, min(0.095, far * 0.24))) / far)
  }
  /// True where this decides how the body stands.
  static func face(_ pose: inout Pose, from yaw: Float, _ f: Follow) -> Bool {
    let step = pose.position - (before ?? pose.position), r = simd_length(step)
    before = pose.position
    guard on, let w = way, w.face == f.face, pose.cycling.costume == nil else { return false }
    if !f.touch.settling, f.walking != 0, r > 0.012, r < 0.5, abs(wrap(atan2(step.x, step.y) - Pose.angle(f.face))) < 0.95 { way = (atan2(step.x, step.y), f.face); return true }
    pose.yaw = yaw + wrap(w.angle - yaw) * 0.42
    return true
  }

  /// A: what the player looks at on the picture, and the tile from which the cartridge can reach it.
  static func aim(_ f: inout Follow, from hero: FieldActor) {
    guard on, f.portal == nil else { return }
    let p = f.position, look = way.flatMap { $0.face == f.face ? $0.angle : nil } ?? Pose.angle(f.face), d = V2(sin(look), cos(look))
    func someone(_ t: SIMD2<Int32>) -> Bool { f.others.contains { $0.tx == t.x && $0.tz == t.y } }
    func wall(_ t: SIMD2<Int32>) -> Bool { f.solid(Int(t.x), Int(t.y)) }
    var field = TouchField()
    let known = touchFieldRead(&field) ? [field.around.0, field.around.1, field.around.2, field.around.3] : []
    let here = SIMD2(Int32(p.x.rounded()), Int32(p.y.rounded()))
    var best: (score: Float, stand: V2, at: V2, face: Int32)?
    for z: Int32 in -3...3 {
      for x: Int32 in -3...3 {
        let t = here &+ SIMD2(x, z), person = someone(t)
        guard person || wall(t) else { continue }
        let at = V2(t), to = at - p, far = simd_length(to), sight = far > 0.01 ? simd_dot(to / far, d) : 1
        let gap = person ? max(0, far - 0.4) : simd_length(simd_clamp(p, at - 0.5, at + 0.5) - p)
        for (i, side) in directions.enumerated() {
          let one = t &- side.0, two = one &- side.0
          let across = person && wall(one) && !someone(one)  // over a counter
          let stand = across ? two : one
          guard sight > (across ? 0.8 : 0.5), gap < (across ? 2.4 : 0.95), simd_dot(V2(side.0), d) > 0.3, !wall(stand), !someone(stand) else { continue }
          let off = simd_abs(V2(stand) - p)
          guard max(off.x, off.y) <= 1 else { continue }
          var score = 0.6 * gap - sight + 0.35 * simd_length(off) - (person ? 0.3 : 0)
          if stand.x == hero.tx, stand.y == hero.tz {
            score -= 0.15
            if known.indices.contains(i), known[i].kind != TouchNothing, known[i].kind != TouchEnter { score -= 0.6 }
          }
          if best == nil || score < best!.score { best = (score, V2(stand), at, Int32(i + 1)) }
        }
      }
    }
    guard let best else { return }
    f.face = best.face
    f.touch.rest = best.stand
    way = (atan2(best.at.x - p.x, best.at.y - p.y), best.face)
  }

  // MARK: While the cartridge holds the field
  nonisolated(unsafe) private static var start: SIMD2<Int32>?, left = false
  /// What stays of the distance to the cartridge's place. A talk or a menu moves nobody, a scene that walks does.
  static func hold(_ hero: FieldActor, _ settle: V2, locked: Bool, others: [FieldActor]) -> Float {
    velocity = .zero
    guard on, locked, !hero.cycling, !hero.surfing, !hero.vaulting else { start = nil; return 0.75 }
    let here = SIMD2(hero.tx, hero.tz), p = V2(hero.x, hero.z) + settle
    if start == nil { (start, left) = (here, false) }
    if start != here || hero.phase < 1 || (29...32).contains(hero.action) { left = true }
    return left || others.contains { simd_distance(V2($0.x, $0.z), p) < 0.52 } ? 0.75 : 1
  }
  static func resume(_ f: inout Follow, _ settle: V2, known: Bool) {
    start = nil
    if on, known { f.position += settle }
  }

  // MARK: Bikes and water
  nonisolated(unsafe) private static var trail = [V2](), span: Float = 0, still = 0, jet = false, map: Int32 = -1
  /// The distance that is left when a scene takes over.
  nonisolated(unsafe) private(set) static var slip = V2.zero
  /// The way of a ride.
  nonisolated(unsafe) private(set) static var course: Float?

  /// Every tick, once the title knows where the player is.
  static func sample(_ f: inout Follow, _ a: FieldActor, locked: Bool, map id: Int32) {
    defer {
      if logs { FileHandle.standardError.write(Data(String(format: "walk %d map %x at %.3f %.3f tile %d %d real %.3f %.3f face %d/%d act %d gfx %d lock %d way %.2f course %.2f\n", tick, Int(id), f.position.x, f.position.y, a.tx, a.tz, a.x, a.z, f.face, a.face, a.action, Int(a.graphic), locked ? 1 : 0, way?.angle ?? 9, course ?? 9).utf8)) }
    }
    hero = a
    guard on, a.cycling || a.surfing, !locked else {
      (trail, course, span) = ([], nil, 0)
      slip *= 0.75
      // The cartridge may need a way around something. Drift back to it instead of a jump at the title's limit of 1.95.
      let apart = V2(a.x, a.z) - f.position, far = simd_length(apart)
      if on, !locked, far > 1.4, far < 2.5 { f.position += apart * ((far - 1.4) * 0.4 / far) }
      return
    }
    let real = V2(a.x, a.z)
    if let last = trail.last, simd_distance(last, real) > 0.9 || id != map {
      // Over a border the same place has other numbers.
      let shift = real - last
      for i in trail.indices { trail[i] += shift }
      before.map { before = $0 + shift }
    }
    map = id
    if trail.isEmpty {
      let p = before ?? real, near = simd_distance(p, real)
      trail = near < 1 && near > 0.01 ? [p, real] : [real]
      span = near < 1 ? 2 * near : 0
    }
    let step = simd_distance(trail.last!, real), trick = a.vaulting || (66...69).contains(a.action) || (100...135).contains(a.action)
    if step > 0.001 { trail.append(real); still = 0 } else { still += 1 }
    if trick { span *= 0.78 } else if step > 0.001 {
      let most: Float = debt != .zero ? 2 : 1.2  // Two tiles even out a stair.
      span = span < most ? min(most, span + step) : max(most, span - 0.4 * step)
    } else if still > 2 { span *= 0.84 }
    // The middle of the last stretch of the path.
    var sum = V2.zero, rest = span, i = trail.count - 1
    while i > 0, rest > 0 {
      let d = trail[i - 1] - trail[i], r = simd_length(d), used = min(r, rest)
      if r > 0 { sum += (trail[i] + d * (0.5 * used / r)) * used }
      rest -= used
      i -= 1
    }
    let covered = span - rest, p = covered > 0.002 ? sum / covered : real
    if i > 0 { trail.removeFirst(i) }
    let moved = p - (before ?? p), r = simd_length(moved)
    if r > 0.008, r < 0.6 { let now = atan2(moved.x, moved.y); course = course.map { $0 + wrap(now - $0) * 0.3 } ?? now }
    if let c = course, trick || step <= 0.001 && still > 2 && abs(wrap(c - Pose.angle(a.face))) > 0.9 { course = nil }
    (before, f.position, slip) = (p, p, p - real)
  }
  /// Where the mount swims. A current or a jump has its own path, which this joins softly.
  static func boat(_ a: FieldActor, current: V2?) -> V2 {
    guard on, let current else { jet = false; return current ?? V2(a.x, a.z) + slip }
    if !jet { slip = V2(a.x, a.z) + slip - current } else { slip *= 0.85 }
    jet = true
    (trail, before) = ([V2(a.x, a.z)], current + slip)
    span = 0
    return current + slip
  }
}
