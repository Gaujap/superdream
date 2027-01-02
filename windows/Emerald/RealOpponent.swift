// The other trainer at the opening of a single battle, where the project leaves the field empty: waits, throws, and stays behind
// the Pokemon until the camera turns to the player. Part of the choice "Characters". Made by windows/models/people.py.
import Foundation
import simd

enum RealOpponent {
  private typealias V = SIMD2<Float>
  private struct Act: Decodable { let idle, throwing, release: Int; let hands: [[Float]], tall: Float
    enum CodingKeys: String, CodingKey { case idle, throwing = "throw", release, hands, tall }
    var sound: Bool { idle > 0 && throwing > 4 && (4..<throwing).contains(release) && hands.count == throwing && hands.allSatisfy { $0.count == 3 } }
  }
  // Field looks for the pictures of trainers, as the maps of the cartridge dress them. Swimmers stay away from dry speeches.
  private static let looks: [Int32: Int32] = [
    0: 55, 1: 117, 2: 20, 3: 33, 4: 66, 5: 39, 6: 118, 8: 119, 9: 21, 10: 117, 11: 44, 12: 118, 13: 195, 14: 40, 15: 20, 16: 55, 18: 53, 19: 54,
    20: 34, 21: 20, 22: 45, 23: 15, 24: 22, 25: 39, 26: 120, 27: 66, 28: 66, 29: 31, 30: 32, 31: 39, 32: 65, 33: 37, 34: 47, 35: 48, 36: 121,
    37: 122, 38: 123, 39: 124, 40: 125, 41: 126, 42: 127, 43: 128, 44: 129, 45: 130, 47: 218, 48: 38, 49: 14, 51: 25, 52: 18, 53: 35, 54: 133,
    55: 50, 56: 56, 57: 57, 58: 51, 59: 52, 62: 33, 63: 5, 64: 14, 65: 34, 68: 49, 69: 119, 70: 135, 71: 100, 72: 105, 73: 36, 74: 31, 75: 32,
    76: 196, 77: 47, 81: 134, 82: 70, 83: 71, 85: 72, 87: 75, 88: 234, 89: 230, 90: 231, 91: 100, 92: 105,
  ]
  static func cast(_ f: BattleFrame) -> [Int32] { (f.count == 2 ? look(f.opponent.portrait) : nil).map { [$0] } ?? [] }
  private static func look(_ portrait: Int32) -> Int32? {
    guard RealPeople.active, let id = looks[portrait], HumanCatalog.url(for: 8135, map: 0, live: id) != nil else { return nil }
    return id
  }

  nonisolated(unsafe) private static var portrait: Int32?
  nonisolated(unsafe) private static var body: (pack: URL, act: Act)?
  nonisolated(unsafe) private static var last = Int.max
  /// Ticks of the entrance at which the first line began, then the call, and the ball flew.
  nonisolated(unsafe) private static var spoke: Int?
  nonisolated(unsafe) private static var called: Int?
  nonisolated(unsafe) private static var thrown: Int?
  nonisolated(unsafe) private static var here = false
  static var pack: URL? { here ? body?.pack : nil }

  private static let mark = V(11.04, 14.22), stand = V(12.42, 13.86)
  private static let flight: Float = 32  // ticks until the ball of the project opens
  private static let swing: Float = 14

  private static func begin(_ f: BattleFrame) {
    (spoke, called, thrown, body) = (nil, nil, nil, nil)
    portrait = f.trainer && f.count == 2 ? f.opponent.portrait : nil
    guard let portrait, let folder = RealPeople.fighters?.appendingPathComponent("fight\(portrait)", isDirectory: true),
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("scene.bin").path),
      let data = try? Data(contentsOf: folder.appendingPathComponent("act.json")),
      let act = try? JSONDecoder().decode(Act.self, from: data), act.sound
    else { return }
    body = (folder, act)
  }

  /// Called for every picture. Only the ticks of the battle move the trainer.
  static func stage(_ e: Encounter, _ poses: inout [Int32: Pose]) {
    here = false
    guard RealPeople.active, e.inBattle, e.duel.active, e.trainerOpening, e.finish == nil, e.take == nil, !e.calm, e.releaseFrame < 62, e.mode == 3 else {
      portrait = nil
      last = Int.max
      return
    }
    var f = BattleFrame()
    guard battleRead(&f) else { return }
    if e.entrance < last { begin(f) }
    last = e.entrance
    guard let portrait, f.trainer, f.count == 2, f.opponent.portrait == portrait else { return }
    let now = e.entrance, line = f.printerOwner == 1 ? f.battlers.1.stringID : f.battlers.0.stringID
    if spoke == nil, line == 0 { spoke = now }
    if called == nil, line == 1 { called = now }  // "... sent out ..."
    if thrown == nil, let age = e.foeThrow, age >= 0 { (called, thrown) = (called ?? now, now - age) }

    var p = Pose(position: stand, scale: 1.04, yaw: -0.42)
    let age = thrown.map { Float(now - $0) }
    let ready = smooth(Float(now - (called ?? now)), 0, 40)
    p.yaw -= 0.72 * ready * (1 - smooth(age ?? 0, 60, 110))
    guard let act = body?.act else {
      // Without a throw of their own they only watch.
      guard let id = look(portrait) else { return }
      p.graphic = id
      poses[8135] = p
      here = true
      return
    }
    let n = Float(act.idle), go = Float(act.release), all = Float(act.idle + act.throwing)
    // Three frames of thirty lie between two poses of the wait, two between those of the throw.
    func wait(_ t: Int) -> Float { (Float(t) / 6).truncatingRemainder(dividingBy: n) }
    var at = wait(now)
    var wound: Float?
    if let called {
      let from = wait(called), back = from < n / 2, way = back ? from : n - from, rest = way / 0.5
      let t = Float(now - called)
      at = t < rest ? (back ? from - t * 0.5 : from + t * 0.5) : n
      if t >= rest { wound = min(go - 3, (t - rest) / 4) }
    }
    if let thrown, let called, let age {
      let from = wait(called), rest = min(from, n - from) / 0.5
      let start = max(0, min(go - 3, (Float(thrown - called) - rest) / 4))
      wound = age < swing ? start + (go - start) * age / swing : go + (age - swing) / 4
      if let w = wound, w >= Float(act.throwing) - 1 {
        at = wait(Int((w - Float(act.throwing) + 1) * 4))
        wound = nil
      }
    }
    if let wound { at = n + wound }
    // Pose 0 is the standing one of the format. The others follow, and the last leads to the first.
    (p.weight, p.phase) = (1, 2 * .pi * min(at, all - 1) / all)
    poses[8135] = p
    here = true

    // The ball of the project comes from outside the picture. It starts in the hand instead.
    func hand(_ w: Float) -> SIMD3<Float> {
      let i = max(0, min(act.throwing - 2, Int(w))), u = min(1, max(0, w - Float(i)))
      let h = mix(SIMD3<Float>(act.hands[i]), SIMD3<Float>(act.hands[i + 1]), t: u) * p.scale
      return SIMD3(p.position.x + h.x * cos(p.yaw) + h.z * sin(p.yaw), h.y, p.position.y + h.z * cos(p.yaw) - h.x * sin(p.yaw))
    }
    if let w = wound, age.map({ $0 < swing }) ?? true {
      let h = hand(w)
      poses[e.foeBall] = Pose(position: V(h.x, h.z), lift: h.y, scale: 0.62 * smooth(w, 1, 5), action: SIMD4(0, 1, 0, 0), yaw: p.yaw)
    } else if let age, age < flight, var ball = poses[e.foeBall] {
      let h = hand(go), u = (age - swing) / (flight - swing)
      ball.position = V(h.x, h.z) + (mark - V(h.x, h.z)) * u
      ball.lift = h.y + (0.73 - h.y) * u + 0.9 * u * (1 - u)
      ball.scale = 0.62 + 0.17 * u
      poses[e.foeBall] = ball
    }
  }

  /// Changed games hurry through their lines. There the camera turns with the first one.
  static func pan(_ travel: Float) -> Float {
    guard here, expansionActive(), let spoke else { return travel }
    return max(travel, smooth(Float(last - spoke), 0, 52))
  }
  /// The camera of the opening looks at the mark of the Pokemon. The trainer stands behind it.
  static func frame(_ travel: Float, _ center: inout SIMD3<Float>, _ size: inout Float) {
    guard here, last < Int.max else { return }
    let w = travel * (1 - smooth(thrown.map { Float(last - $0) } ?? 0, swing, flight + 8))
    let tall = min(2.2, max(1.2, (body?.act.tall ?? 1.5) * 1.04)), over = max(0, tall - 1.45)
    center += (SIMD3(stand.x - 0.1, 0.24 + 0.47 * tall, stand.y) - center) * w
    size += (0.56 + 0.5 * tall - size) * w
    center.y += 0.42 * over * (travel - w)
    size += 0.75 * over * (travel - w)
  }
}
