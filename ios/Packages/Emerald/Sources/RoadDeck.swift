import simd

// Each sample describes the live cartridge actors. Apply the grade to the
// presentation copy only, so the next gait or jump starts at local zero.
struct RoadDeck {
  static let map = Int32(RoadDeckMap)
  private var levels = [RoadDeckLevel](repeating: .init(), count: Int(RoadDeckCount))
  private(set) var active = false

  // The same F tile can host a surfer, a pedestrian or an elevated rider.
  // A zero stair cell is neutral. Resolve its approach from the object
  // before consulting the endpoints, even when the sprite has stopped.
  private static func floor(_ level: RoadDeckLevel) -> UInt8 {
    if level.current != 0 && level.current != 15 { return level.current }
    if level.previous != 0 && level.previous != 15 { return level.previous }
    let destination = level.destination >> 12
    if destination != 0 && destination != 15 { return UInt8(destination) }
    let origin = level.origin >> 12
    return origin == 15 ? 0 : UInt8(origin)
  }

  var heroLevel: UInt8 { active ? Self.floor(levels[0]) : 0 }

  mutating func sample(map: Int32) {
    active = map == Self.map && roadDeckRead(&levels)
  }

  func separates(_ actor: FieldActor) -> Bool {
    guard active, actor.id > 0, actor.id < RoadDeckCount else { return false }
    let level = Self.floor(levels[Int(actor.id)])
    let hero = heroLevel
    return level != 0 && hero != 0 && level != hero
  }

  // Leave the shore grid intact. A walker can pass east-west through F
  // but cannot turn north onto a level-4 lane. The bottom stair retains
  // 4 when descending, so permit its exit onto the level-3 landing.
  func blocks(_ cell: UInt16) -> Bool {
    guard active else { return false }
    let elevation = cell >> 12
    if elevation == 0 || elevation == 15 || cell & 1023 == 0x2d4 { return false }
    if elevation == 3 && levels[0].destination & 1023 == 0x2d4 { return false }
    let hero = heroLevel
    return hero != 0 && elevation != hero
  }

  // 0.25.mjs tread(), relative to the .012 sole offset in fieldVertex.
  // Evaluate at the presented point, not the committed destination. Both
  // mouths face south. The south apron starts one tile before its 2d4s.
  private static func lift(_ p: V2, upper: Bool) -> Float {
    let top: Float = 0.067 - 0.012
    if p.x > 20.4 && p.x < 22.6 && p.y >= 9.5 && p.y <= 14.5 {
      return max(0, top - 0.056 * roadDeckEase((p.y - 10.5) / 3))
    }
    if p.x > 27.4 && p.x < 29.6 && p.y >= 87.5 && p.y <= 92.5 {
      return max(0, top - 0.056 * roadDeckEase((p.y - 87.5) / 4))
    }
    return upper ? top : 0
  }

  // Move the existing lens vertically with the support. Preserve its
  // building tilt, edge bias, handoff lead and FOV. Exclude gait and hops.
  func camera(at p: V2, clip: inout simd_float4x4, eye: inout SIMD4<Float>) {
    guard active else { return }
    let height = Self.lift(p, upper: heroLevel == 4)
    eye.y += height
    clip.columns.3 -= clip.columns.1 * height
  }

  // Feather the cool underside across the approaches, including the two
  // stretches of open grating over Surf. Use continuous distance to the
  // union so that elbows and the joins between boards don't pulse.
  private static func shade(_ p: V2, water: Bool) -> Float {
    func span(_ x: Float, _ z: Float, _ w: Float, _ d: Float) -> Float {
      let dx = max(0, abs(p.x - x) - w)
      let dz = max(0, abs(p.y - z) - d)
      return dx * dx + dz * dz
    }
    let gap: Float
    if water {
      gap = min(
        span(27, 26, 1.5, 3.5), span(19.5, 30.5, 11, 1), span(12, 34.5, 1.5, 3),
        span(17, 75.5, 1.5, 1), span(21.5, 77.5, 8, 1), span(28, 81, 1.5, 2.5),
        span(28.5, 84.5, 7, 1))
    } else {
      gap = min(span(27, 15, 1.5, 0.5), span(12, 40, 1.5, 1.5), span(17, 70, 1.5, 1.5))
    }
    return 1 - roadDeckEase(sqrt(gap) / 1.03)
  }

  // Draw.expression.xy belongs to the texture atlas. zw is unused by
  // Field.metal. Tag only this region's material-1 batches, never a linked
  // neighbour. Aperture follows the lower hero, not the nearest NPC.
  func surface(material: UInt32) -> SIMD4<Float> {
    guard active, material == 1 else { return .zero }
    return SIMD4(0, 0, 2, heroLevel == 4 ? 0 : 1)
  }

  func place(_ pose: inout Pose, id: Int32, expression: inout SIMD4<Float>) {
    guard active else { return }
    let level: UInt8
    if id == 255 || id == SurfRide.mount || id == Companion.id {
      level = heroLevel
    } else if id > 1000 && id < 1000 + RoadDeckCount {
      level = Self.floor(levels[Int(id - 1000)])
    } else {
      return
    }
    let p = pose.position
    let upper = level == 4
    expression.z = upper ? 1 : -1
    expression.w = upper ? 0 : Self.shade(p, water: level == 1)
    guard level == 3 || upper else { return }

    // Keep stride/ride's jump, wheelie pivot, crank and mount intact.
    // Fit the two rolling contacts to the grade, then blend to the rear
    // tyre as the front comes up. fieldVertex's positive pitch lowers +Z.
    if let bike = pose.cycling.costume {
      let acro = bike == 63 || bike == 91 || bike == 102 || bike == 107
      let girl = bike == 90 || bike == 91 || bike == 106 || bike == 107
      let base: Float = (acro ? 0.944 : 1.041) * (girl ? 1.64 : 1.78) / 1.76 * pose.scale
      let dz = cos(pose.yaw) * base * 0.5
      let rear = Self.lift(p - V2(0, dz), upper: upper)
      let front = Self.lift(p + V2(0, dz), upper: upper)
      pose.lift += rear + (front - rear) * 0.5 * (1 - pose.cycling.wheelie)
      pose.tilt += atan2(rear - front, base)
    } else {
      pose.lift += Self.lift(p, upper: upper)
    }
  }
}
