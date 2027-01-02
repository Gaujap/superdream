// The player's own camera while walking: the right stick turns it about the hero, the triggers zoom, a click brings it home.
// The title composes its usual view first. This moves that view as a rigid body, so at home the picture is exactly the title's own.
import CartridgeUI
import Foundation
import Meadow
import Metal
import simd

/// Used on the main thread only, where the title draws and ticks.
public enum FreeCamera {
  // MARK: Choices
  nonisolated(unsafe) private(set) static var on = false
  nonisolated(unsafe) private static var speed: Float = 1, flipX: Float = 1, flipY: Float = 1
  static let choices: [HostChoice] = [
    HostChoice("camera", "Camera", ["Classic", "Free"], standard: 1) { on = $0 == 1; if !on { home() } },
    HostChoice("cameraSpeed", "Camera speed", ["Slow", "Normal", "Fast"], standard: 1) { speed = [0.6, 1, 1.6][$0] },
    HostChoice("cameraInvert", "Invert the camera", ["No", "Up and down", "Left and right", "Both"]) {
      (flipX, flipY) = ($0 >= 2 ? -1 : 1, $0 & 1 == 1 ? -1 : 1)
    },
  ]

  // MARK: Input
  /// True while the stick belongs to the camera: the host then keeps the triggers and the click from the game.
  public static var takesInput: Bool { on && walking && !special }
  nonisolated(unsafe) private static var stick = V2.zero, pull: Float = 0
  /// `stick` points right and down, `zoom` above 0 comes closer.
  public static func input(_ s: SIMD2<Float>, zoom: Float) { (stick, pull) = (s, zoom) }
  /// Back to the title's own view, along the shortest way.
  public static func home() { (wish.yaw, wish.lift, wish.zoom) = ((wish.yaw / (2 * .pi)).rounded() * 2 * .pi, 0, 1) }
  /// Extra pictures are worth it while the view turns.
  nonisolated(unsafe) static private(set) var moving = false
  /// Away from the title's view: what the title keeps from picture to picture must be drawn anew.
  nonisolated(unsafe) static private(set) var away = false

  // SD_CAMERA="300:1,0 360:0,0 400:0,0,1 460:home": at tick 300 the stick to the right, later the zoom, a click.
  nonisolated(unsafe) private static var script: [(tick: Int, move: [Float]?)] = (ProcessInfo.processInfo.environment["SD_CAMERA"] ?? "").split(separator: " ").compactMap {
    let p = $0.split(separator: ":")
    guard p.count == 2, let t = Int(p[0]) else { return nil }
    return (t, p[1] == "home" ? nil : p[1].split(separator: ",").compactMap { Float($0) })
  }

  // MARK: Each tick of the cartridge
  nonisolated(unsafe) private static var walking = false, special = false, covered = false, idle = 0, quarter: Float = 0
  /// How far the picture is turned.
  static var angle: Float { now.yaw * blend }
  /// Called after the pad is put together. Directions follow the picture: freely on foot, in quarter turns where the
  /// cartridge only knows four directions.
  @MainActor static func steer(_ pad: inout V2, buttons: Bool, living: Bool, stage: TouchPilot.Stage, covered hidden: Bool, field: EmeraldProfile?) {
    while let s = script.first, HostInput.ticks >= s.tick {
      script.removeFirst()
      if let m = s.move, m.count > 1 { input(V2(m[0], m[1]), zoom: m.count > 2 ? m[2] : 0) } else { home() }
    }
    walking = living && stage == .walking && !hidden
    covered = hidden
    // A door or an item locks the field for a moment. A scene locks it for longer.
    idle = living && stage != .transition ? 0 : idle + 1
    guard on, walking, !special, pad != .zero else {
      if pad == .zero { quarter = (now.yaw * blend / (.pi / 2)).rounded() }
      return
    }
    var turn = now.yaw * blend
    if buttons || field?.walksFreely != true {
      // Hold on to the present quarter until the picture clearly belongs to another.
      let q = turn / (.pi / 2)
      if abs(q - quarter) > 0.62 { quarter = q.rounded() }
      turn = quarter * .pi / 2
    }
    let c = cos(turn), s = sin(turn)
    pad = V2(c * pad.x + s * pad.y, c * pad.y - s * pad.x)
  }

  // MARK: Each picture
  private struct View { var yaw: Float = 0, lift: Float = 0, zoom: Float = 1 }
  nonisolated(unsafe) private static var wish = View(), now = View(), rate = V2.zero
  nonisolated(unsafe) private static var blend: Float = 0, over: Float = 0, last = 0.0, place: Int32 = -1
  private static let grounds = Skyline()

  /// The title's own shots, which the player does not turn: turning bridges, gyms with their own lens, rides, eruptions.
  private static func stages(_ p: EmeraldProfile?, _ frame: MeadowFrame, _ poses: [Int32: Pose]) -> Bool {
    guard let p else { return true }
    return frame.eye.w == 0.75 || p.gates.active && p.mapID == AirGate.map || p.orbit.active && p.mapID == OrbitGym.map || p.ice.upstairs
      || p.tunnel.active || p.caldera.active || p.awakening.active || p.decorations.active || poses[FlightArrival.shell] != nil
  }

  /// Moves the finished field view.
  static func turn(_ frame: inout MeadowFrame, at hero: V2, map: Region?, parts: [(map: Region, vertices: MTLBuffer, offset: V2)], profile: EmeraldProfile?, poses: [Int32: Pose], time: Double) {
    let step = Float(min(0.1, max(0, time - last)))
    last = time
    let id = map?.id ?? Region.town
    if id != place {
      // A walk over a border keeps the view. A door begins anew.
      if map?.indoor == true || !RegionStream.links(place).contains(where: { $0.id == id }) { (wish, now, over) = (View(), View(), 0) }
      place = id
    }
    special = stages(profile, frame, poses)
    guard on else { (blend, moving, away) = (0, false, false); return }
    let indoor = map?.indoor == true
    let limit = !indoor ? outside : cave(id) ? around : inside
    if walking && !special {
      let r = simd_length(stick), push = r > 0.01 ? stick / r * pow(min(r, 1), 1.6) : .zero
      rate += (V2(push.x * flipX, push.y * flipY) * V2(2.3, 1.3) * speed - rate) * (1 - exp(-14 * step))
      wish.yaw -= rate.x * step
      wish.lift += rate.y * step
      wish.zoom *= exp(-pull * 1.1 * step)
    } else { rate = .zero }
    wish.yaw = min(limit.yaw, max(-limit.yaw, wish.yaw))
    wish.zoom = min(limit.zoom.upperBound, max(limit.zoom.lowerBound, wish.zoom))
    let pivot = V3(hero.x, 0.96, hero.y - 0.64)
    let eye = V3(frame.eye.x, frame.eye.y, frame.eye.z)
    let own = atan2(eye.y - pivot.y, max(0.01, eye.z - pivot.z)), far = simd_length(V2(eye.y - pivot.y, eye.z - pivot.z))
    wish.lift = min(limit.tilt.upperBound - own, max(min(0, limit.tilt.lowerBound - own), wish.lift))
    let ease = 1 - exp(-11 * step)
    let before = now
    now.yaw += (wish.yaw - now.yaw) * ease
    now.lift += (wish.lift - now.lift) * ease
    now.zoom += (wish.zoom - now.zoom) * ease
    let wanted: Float = special || idle > 30 ? 0 : 1
    blend += max(-1.6 * step, min(1.6 * step, wanted - blend))
    let share = blend * blend * (3 - 2 * blend)
    var yaw = now.yaw * share
    if abs(yaw) < 1e-4 { yaw = 0 }
    let zoom = 1 + (now.zoom - 1) * share
    var tilt = own + now.lift * share
    // Houses and rocks between the eye and the hero: look over them.
    grounds.want(parts.map { ($0.map, $0.vertices) })
    let turned = min(1, max(abs(yaw) / 0.2, abs(now.lift * share) / 0.2, abs(zoom - 1) / 0.2))
    var need: Float = 0
    if turned > 0 {
      let clear = grounds.tilt(over: hero, toward: V2(sin(yaw), cos(yaw)), from: tilt, far: far * zoom, upTo: limit.tilt.upperBound, parts)
      need = (clear - tilt) * turned
    }
    over += (need - over) * (1 - exp(-(need > over ? 7 : 2.2) * step))
    if over < 1e-4 { over = 0 }
    tilt += over
    moving = on && (simd_length(rate) > 0.01 || abs(now.yaw - before.yaw) + abs(now.lift - before.lift) + abs(now.zoom - before.zoom) > 2e-4 || blend > 0 && blend < 1 || abs(need - over) > 0.01)
    away = yaw != 0 || abs(tilt - own) > 1e-4 || abs(zoom - 1) > 1e-4
    guard away else { return }

    // The camera's own motion in the world: closer or further, up about the pivot, then around the hero.
    let back = (eye - V3(eye.x, pivot.y, pivot.z)) * (zoom - 1)
    // The title leans sideways towards the middle of a map. Turned, that lean has no meaning.
    let lean = V3((hero.x - eye.x) * min(1, abs(yaw) / 0.6), 0, 0)
    let a = tilt - own
    let move = around(V3(hero.x, 0, hero.y), simd_quatf(angle: yaw, axis: V3(0, 1, 0)))
      * around(pivot, simd_quatf(angle: -a, axis: V3(1, 0, 0))) * shift(back + lean)
    frame.clip = frame.clip * move.inverse
    let e = move * V4(eye, 1)
    frame.eye = V4(e.x, e.y, e.z, frame.eye.w)
  }
  private static func shift(_ d: V3) -> simd_float4x4 {
    simd_float4x4(rows: [V4(1, 0, 0, d.x), V4(0, 1, 0, d.y), V4(0, 0, 1, d.z), V4(0, 0, 0, 1)])
  }
  private static func around(_ p: V3, _ q: simd_quatf) -> simd_float4x4 { shift(p) * simd_float4x4(q) * shift(-p) }

  private struct Limits { let yaw: Float, tilt: ClosedRange<Float>, zoom: ClosedRange<Float> }
  private static let free = ProcessInfo.processInfo.environment["SD_CAMERA_FREE"] == "1"
  private static let outside = Limits(yaw: .infinity, tilt: 0.54...1.36, zoom: 0.5...1.4)
  /// Caves are rock on every side. Rooms are open to the south, and only their far wall is made to be seen.
  private static let around = Limits(yaw: .infinity, tilt: 0.6...1.36, zoom: 0.5...1.15)
  private static func cave(_ id: Int32) -> Bool {
    free || id & 255 == 24 && [0...4, 7...10, 14...20, 27...53, 67...73, 83...83, 86...100].contains { $0.contains(id >> 8) }
  }
  private static let inside = Limits(yaw: 1.4, tilt: 0.6...1.36, zoom: 0.5...1.15)
}

/// How high the solid things of each map stand, in half tiles. Read from the meshes once, off the main thread.
private final class Skyline: @unchecked Sendable {
  struct Grid { let width, height: Int; let top: [Float] }
  private let lock = NSLock(), queue = DispatchQueue(label: "skyline", qos: .utility)
  private var grids = [Int32: Grid](), asked = Set<Int32>()
  private static let margin = 4

  func want(_ maps: [(Region, MTLBuffer)]) {
    let keys = Set(maps.map(\.0.key))
    guard !keys.isSubset(of: asked) || asked.count > 24 else { return }
    lock.withLock { grids = grids.filter { keys.contains($0.key) } }
    let fresh = maps.filter { !asked.contains($0.0.key) }
    asked = keys
    for (map, mesh) in fresh where map.ground != true && map.light != true {
      queue.async { [self] in
        let g = Self.read(map, mesh)
        lock.withLock { grids[map.key] = g }
      }
    }
  }

  private static func read(_ map: Region, _ mesh: MTLBuffer) -> Grid {
    let w = (map.width + 2 * margin) * 2, h = (map.height + 2 * margin) * 2
    var top = [Float](repeating: 0, count: w * h)
    let base = UnsafeRawPointer(mesh.contents())
    for c in map.chunks where c.material == 0 && c.top + (c.y ?? 0) > 1.1 {
      let co = cos(c.yaw), si = sin(c.yaw), vertices = base + c.vertex, indices = base + c.start
      func point(_ i: Int) -> V3 {
        let v = vertices + 20 * Int(indices.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))
        let p = V3(Float(v.loadUnaligned(as: Int16.self)), Float(v.loadUnaligned(fromByteOffset: 2, as: Int16.self)), Float(v.loadUnaligned(fromByteOffset: 4, as: Int16.self))) * (c.scale / 768)
        // As in place() of Mesh.h.
        return V3(co * p.x + si * p.z + c.x, p.y + (c.y ?? 0), co * p.z - si * p.x + c.z)
      }
      for t in stride(from: 0, to: c.count, by: 3) {
        let p = (point(t), point(t + 1), point(t + 2))
        let high = max(p.0.y, p.1.y, p.2.y)
        guard high > 1.1 else { continue }
        func cell(_ v: Float) -> Int { Int(((v + 0.5 + Float(margin)) * 2).rounded(.down)) }
        let x0 = max(0, cell(min(p.0.x, p.1.x, p.2.x))), x1 = min(w - 1, cell(max(p.0.x, p.1.x, p.2.x)))
        let z0 = max(0, cell(min(p.0.z, p.1.z, p.2.z))), z1 = min(h - 1, cell(max(p.0.z, p.1.z, p.2.z)))
        guard x0 <= x1, z0 <= z1 else { continue }
        if x1 - x0 <= 1 && z1 - z0 <= 1 {
          for z in z0...z1 { for x in x0...x1 { top[z * w + x] = max(top[z * w + x], high) } }
          continue
        }
        // A large face: its height at each cell that it covers.
        let a = V2(p.1.x - p.0.x, p.1.z - p.0.z), b = V2(p.2.x - p.0.x, p.2.z - p.0.z), d = a.x * b.y - a.y * b.x
        for z in z0...z1 { for x in x0...x1 {
          var y = high
          if abs(d) > 1e-4 {
            let q = V2((Float(x) + 0.5) / 2 - 0.5 - Float(margin) - p.0.x, (Float(z) + 0.5) / 2 - 0.5 - Float(margin) - p.0.z)
            let u = (q.x * b.y - q.y * b.x) / d, v = (a.x * q.y - a.y * q.x) / d
            guard u > -0.3, v > -0.3, u + v < 1.3 else { continue }
            y = min(high, p.0.y + u * (p.1.y - p.0.y) + v * (p.2.y - p.0.y))
          }
          if y > 1.1 { top[z * w + x] = max(top[z * w + x], y) }
        } }
      }
    }
    return Grid(width: w, height: h, top: top)
  }

  private func height(_ p: V2, _ parts: [(Grid, V2)]) -> Float {
    var y: Float = 0
    for (g, o) in parts {
      let x = Int(((p.x - o.x + 0.5 + Float(Self.margin)) * 2).rounded(.down)), z = Int(((p.y - o.y + 0.5 + Float(Self.margin)) * 2).rounded(.down))
      if x >= 0, z >= 0, x < g.width, z < g.height { y = max(y, g.top[z * g.width + x]) }
    }
    return y
  }

  /// The lowest tilt from `low` at which nothing solid stands between the hero's head and the eye.
  func tilt(over hero: V2, toward d: V2, from low: Float, far: Float, upTo high: Float, _ parts: [(map: Region, vertices: MTLBuffer, offset: V2)]) -> Float {
    let known = lock.withLock { parts.compactMap { p in grids[p.map.key].map { ($0, p.offset) } } }
    guard !known.isEmpty else { return low }
    let side = V2(d.y, -d.x)
    var tilt = low
    var s: Float = 0.7
    while s < far * cos(tilt) + 0.6 {
      for w: Float in [-0.35, 0, 0.35] {
        let y = height(hero + d * s + side * w, known)
        if y > 0.9 { tilt = max(tilt, atan2(y + 0.25 - 0.9, s)) }
      }
      s += 0.25
    }
    return min(high, tilt)
  }
}
