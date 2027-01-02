// The hour of the day, and a finer finish of the field picture. Everything happens after the title has drawn its daylight
// scene: Ambience.metal reads the picture and its depth, lays the light of the hour over them, and lights the windows.
// The passes are skipped when nothing is asked for, so "Day" with the plain finish is the title's own picture.
import CartridgeUI
import Foundation
import Metal
import MetalCore
import Meadow
import simd

final class Ambience {
  // MARK: Choices
  private enum Clock: Int { case game, computer, day, evening, night }
  nonisolated(unsafe) private static var clock = Clock.computer
  nonisolated(unsafe) private static var fine = true
  static let choices: [HostChoice] = [
    HostChoice("hour", "Time of day", ["The game’s clock", "The computer’s clock", "Day", "Evening", "Night"], standard: 1) { clock = Clock(rawValue: $0)! },
    HostChoice("finish", "Light effects", ["As in the original", "Improved"], standard: 1) { fine = $0 == 1 },
  ]
  // For tests: SD_HOUR=21.5, and SD_MOOD="glow,corners,lamps,mirror" to try other strengths.
  private static let fixed = ProcessInfo.processInfo.environment["SD_HOUR"].flatMap { Float($0) }
  private static let trial = (ProcessInfo.processInfo.environment["SD_MOOD"] ?? "").split(separator: ",").compactMap { Float($0) }

  private static func hour() -> Float {
    if let fixed { return fixed }
    let now = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
    let own = Float(now.hour ?? 12) + Float(now.minute ?? 0) / 60 + Float(now.second ?? 0) / 3600
    switch clock {
    case .computer: return own
    case .game: return (own - shift + 48).truncatingRemainder(dividingBy: 24)
    case .day: return 13
    case .evening: return 19.1
    case .night: return 23
    }
  }
  /// The cartridge keeps how far its wall clock is behind the battery clock, which runs on the time of this computer.
  private static var shift: Float {
    guard let g = gameReadFrame()?.pointee else { return 0 }
    let save = g.word(0x0300_5d90)
    guard (0x0200_0000..<0x0203_f000).contains(save) else { return 0 }
    func signed(_ a: UInt32) -> Float { Float(Int8(truncatingIfNeeded: g.byte(a))) }
    let h = signed(save + 0x9a), m = signed(save + 0x9b)
    return abs(h) < 24 && abs(m) < 60 ? h + m / 60 : 0
  }

  // MARK: The light of an hour
  private struct Light {
    var high, low: V3, color: Float, sky: V3, night, lamps: Float
    static let day = Light(high: V3(1, 1, 1), low: V3(1, 1, 1), color: 1, sky: V3(0.52, 0.78, 1), night: 0, lamps: 0)
    static let evening = Light(high: V3(1.02, 0.70, 0.55), low: V3(0.72, 0.57, 0.80), color: 0.97, sky: V3(0.93, 0.50, 0.33), night: 0.35, lamps: 0.55)
    static let dusk = Light(high: V3(0.62, 0.52, 0.68), low: V3(0.52, 0.50, 0.78), color: 0.92, sky: V3(0.27, 0.22, 0.42), night: 0.75, lamps: 0.95)
    static let night = Light(high: V3(0.23, 0.345, 0.66), low: V3(0.23, 0.35, 0.76), color: 0.78, sky: V3(0.035, 0.065, 0.17), night: 1, lamps: 1)
    static let dawn = Light(high: V3(0.98, 0.82, 0.74), low: V3(0.78, 0.76, 0.98), color: 0.96, sky: V3(0.78, 0.62, 0.66), night: 0.3, lamps: 0.3)
    static let hours: [(Float, Light)] = [(0, night), (4.8, night), (6.4, dawn), (8, day), (17.3, day), (19.1, evening), (20.2, dusk), (21.2, night), (24, night)]
    static func at(_ hour: Float) -> Light {
      let i = max(1, hours.firstIndex { $0.0 >= hour } ?? hours.count - 1), (a, x) = hours[i - 1], (b, y) = hours[i]
      let t = min(1, max(0, (hour - a) / (b - a)))
      return mix(x, y, t * t * (3 - 2 * t))
    }
    static func mix(_ a: Light, _ b: Light, _ t: Float) -> Light {
      Light(high: a.high + (b.high - a.high) * t, low: a.low + (b.low - a.low) * t, color: a.color + (b.color - a.color) * t,
        sky: a.sky + (b.sky - a.sky) * t, night: a.night + (b.night - a.night) * t, lamps: a.lamps + (b.lamps - a.lamps) * t)
    }
  }
  private struct Mood {
    var back = matrix_identity_float4x4, clip = matrix_identity_float4x4
    var eye = V4.zero, high = V4(repeating: 1), low = V4(repeating: 1), sky = V4.zero, use = V4.zero, hero = V4.zero
  }
  private typealias Lamp = Windows.Lamp

  /// Where the picture was taken.
  enum Place { case open, shelter, strange }
  static func place(_ p: EmeraldProfile?, stage: Bool, arena: Encounter.Arena?, outdoors: Bool) -> Place {
    guard let p else { return .strange }
    if !stage, p.caldera.active || p.awakening.active || p.tunnel.active { return .strange }
    let air = p.region.map { !$0.indoor && !$0.name.hasPrefix("Underwater") } ?? true
    return air && outdoors && (!stage || arena == nil || arena == .strandArena || arena == .canopyArena) ? .open : .shelter
  }
  /// The passes need the depth of the scene.
  static var wanted: Bool { fine || clock != .day || fixed != nil }
  /// Water is marked for the mirrors only while the passes run that take the mark off again.
  static var mirrors: Bool { fine && running }
  nonisolated(unsafe) private static var running = false

  private let gpu: RenderDevice, light, shade, bright, spread, finish: MTLRenderPipelineState, pane: MTLRenderPipelineState
  private var lit: MTLTexture?, corners: MTLTexture?, glow: [MTLTexture] = []
  private var shown: Light?, last = 0.0
  private let windows = Windows()

  init(_ gpu: RenderDevice) throws {
    self.gpu = gpu
    func make(_ name: String, _ color: MTLPixelFormat) throws -> MTLRenderPipelineState {
      try gpu.makePipeline(vertex: "screenVertex", fragment: name, samples: 1, color: color, depth: .invalid)
    }
    light = try make("moodLight", .rgba16Float)
    shade = try make("moodShade", .r8Unorm)
    bright = try make("moodBright", .rgba16Float)
    spread = try make("moodSpread", .rgba16Float)
    finish = try make("moodFinish", .bgra8Unorm_srgb)
    pane = try gpu.makePipeline(vertex: "moodPane", fragment: "moodGlow", samples: 1, color: .rgba16Float, depth: .invalid) {
      let c = $0.colorAttachments[0]!
      c.isBlendingEnabled = true
      (c.sourceRGBBlendFactor, c.destinationRGBBlendFactor) = (.one, .oneMinusSourceAlpha)
      (c.sourceAlphaBlendFactor, c.destinationAlphaBlendFactor) = (.zero, .one)
    }
  }

  private func room(_ w: Int, _ h: Int) {
    guard lit?.width != w || lit?.height != h else { return }
    func texture(_ f: MTLPixelFormat, _ k: Int) -> MTLTexture? {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(1, w / k), height: max(1, h / k), mipmapped: false)
      (d.usage, d.storageMode) = ([.renderTarget, .shaderRead], .private)
      return gpu.queue.device.makeTexture(descriptor: d)
    }
    lit = texture(.rgba16Float, 1)
    corners = texture(.r8Unorm, 2)
    glow = [4, 8, 16, 32].compactMap { texture(.rgba16Float, $0) }
  }

  func draw(_ cb: MTLCommandBuffer, _ canvas: RenderCanvas, _ frame: MeadowFrame, place: Place, battle: Bool, hero: V2, parts: [Horizon.Part], town: Windows.Town?, time: Double) {
    Self.running = place != .strange
    guard place != .strange, Self.wanted, let picture = canvas.picture, let depths = canvas.depths else { shown = nil; return }
    var goal = place == .open ? Light.at(Self.hour()) : .day
    // Moves have their own lights and must stay easy to read.
    if battle { goal = Light.mix(.day, goal, 0.72); goal.lamps = 0 }
    let step = Float(min(0.1, max(0, time - last)))
    last = time
    // A new choice in the menu fades in. A door does not.
    shown = shown.map { Light.mix($0, goal, 1 - exp(-4 * step)) } ?? goal
    let now = place == .open ? shown! : goal
    if place != .open { shown = nil }
    guard Self.fine || now.night > 0.002 || simd_distance(now.high, V3(1, 1, 1)) > 0.004 else { return }
    room(picture.width, picture.height)
    guard let lit, let corners, glow.count == 4 else { return }

    var m = Mood()
    (m.clip, m.back) = (frame.clip, frame.clip.inverse)
    m.eye = V4(frame.eye.x, frame.eye.y, frame.eye.z, Float(time.truncatingRemainder(dividingBy: 1024)))
    (m.high, m.low) = (V4(now.high, now.color), V4(now.low, 0))
    m.sky = V4(now.sky, place == .open && !battle ? min(1, now.night * 1.4 + (FreeCamera.away ? 0.8 : 0)) : 0)
    m.use = V4(Self.fine ? 0.55 + 0.35 * now.night : 0, Self.fine ? (battle ? 0.35 : 0.6) : 0, now.lamps, Self.fine && !battle ? 1 : 0)
    for (i, v) in Self.trial.prefix(4).enumerated() { m.use[i] *= v }
    var lamps = [Lamp](), panes: [(MTLBuffer, Int, V2)] = []
    if place == .open, now.lamps > 0.01, !battle {
      (lamps, panes) = windows.near(hero, parts, town, gpu.queue.device)
      // Enough to see who stands close by.
      lamps.append(Lamp(at: V4(hero.x, 1.7, hero.y + 0.5, 5.5), color: V4(0.13, 0.14, 0.17, 0)))
    }
    m.hero = V4(hero.x, hero.y, Float(lamps.count), now.night)

    func pass(_ target: MTLTexture, _ state: MTLRenderPipelineState, _ sources: [MTLTexture], more: (MTLRenderCommandEncoder) -> Void = { _ in }) {
      let p = MTLRenderPassDescriptor()
      p.colorAttachments[0].texture = target
      p.colorAttachments[0].loadAction = .dontCare
      p.colorAttachments[0].storeAction = .store
      let e = cb.makeRenderCommandEncoder(descriptor: p)!
      e.setRenderPipelineState(state)
      e.setFragmentBytes(&m, length: MemoryLayout<Mood>.stride, index: 0)
      for (i, s) in sources.enumerated() { e.setFragmentTexture(s, index: i) }
      more(e)
      e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      if state === light, !panes.isEmpty {
        e.setRenderPipelineState(pane)
        e.setFragmentTexture(depths, index: 0)
        e.setVertexBytes(&m, length: MemoryLayout<Mood>.stride, index: 1)
        for (buffer, count, offset) in panes {
          var shift = V4(offset.x, offset.y, 0, 1)
          e.setVertexBuffer(buffer, offset: 0, index: 0)
          e.setVertexBytes(&shift, length: 16, index: 2)
          e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
        }
      }
      e.endEncoding()
    }
    if m.use.y > 0 { pass(corners, shade, [depths]) }
    if lamps.isEmpty { lamps.append(Lamp(at: .zero, color: .zero)) }
    pass(lit, light, [picture, depths, corners]) { e in
      lamps.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
    }
    pass(glow[0], bright, [lit])
    for i in 1..<4 { pass(glow[i], spread, [glow[i - 1]]) }
    pass(picture, finish, [lit, glow[1], glow[2], glow[3]])
  }
}

/// The glass of the houses and the street lamps, found once in each mesh by colour and by place in a wall.
final class Windows {
  struct Span { let vertex, start, count: Int; let sheet: Bool }
  typealias Town = (offset: V2, vertices: MTLBuffer, panes: [Span])
  struct Lamp { var at, color: V4 }
  private struct Found { var panes = [Float](), lamps = [(at: V3, size: Float)]() }
  private final class Shelf: @unchecked Sendable {
    private let lock = NSLock()
    private var found = [Int32: Found]()
    subscript(_ id: Int32) -> Found? { get { lock.withLock { found[id] } } set { lock.withLock { found[id] = newValue } } }
  }
  private let shelf = Shelf(), queue = DispatchQueue(label: "windows", qos: .utility)
  private var asked = Set<Int32>(), buffers = [Int32: MTLBuffer]()
  private static let warm = V3(1, 0.60, 0.24)

  /// The lamps around the hero, nearest first, and the panes of each map.
  func near(_ hero: V2, _ parts: [Horizon.Part], _ town: Town?, _ device: MTLDevice) -> ([Lamp], [(MTLBuffer, Int, V2)]) {
    var lamps = [(Float, Lamp)](), panes = [(MTLBuffer, Int, V2)]()
    func add(_ key: Int32, _ offset: V2, _ read: @escaping @Sendable () -> Found) {
      if asked.insert(key).inserted {
        let shelf = shelf
        queue.async { shelf[key] = read() }
      }
      guard let f = shelf[key], !f.panes.isEmpty else { return }
      if buffers[key] == nil { buffers[key] = device.makeBuffer(bytes: f.panes, length: f.panes.count * 4, options: .storageModeShared) }
      if let b = buffers[key] { panes.append((b, f.panes.count / 6, offset)) }
      for l in f.lamps {
        let p = l.at + V3(offset.x, 0, offset.y), d = simd_distance(V2(p.x, p.z), hero)
        let share = min(1, max(0, (23 - d) / 5))
        if share > 0 { lamps.append((d, Lamp(at: V4(p, 3.1 + 1.3 * l.size), color: V4(Self.warm * (0.42 + 0.34 * l.size) * share, 0)))) }
      }
    }
    for part in parts where part.map.ground != true && !part.map.indoor {
      let map = part.map
      nonisolated(unsafe) let mesh = part.vertices
      add(map.key, part.offset) { Self.read(map, mesh) }
    }
    if let town {
      nonisolated(unsafe) let mesh = town.vertices
      let spans = town.panes
      add(-1, town.offset) { Self.read(spans, mesh) }
    }
    return (lamps.sorted { $0.0 < $1.0 }.prefix(40).map(\.1), panes)
  }

  private struct Corner { var p, n: V3, color: V3, uv: V2 }
  private static func corner(_ v: UnsafeRawPointer) -> Corner {
    func s(_ o: Int) -> Float { Float(v.loadUnaligned(fromByteOffset: o, as: Int16.self)) }
    func b(_ o: Int) -> Float { Float(v.load(fromByteOffset: o, as: UInt8.self)) }
    let c = V3(b(14), b(15), b(16)) / 160
    return Corner(p: V3(s(0), s(2), s(4)) / 768, n: V3(b(10), b(11), b(12)) - 128, color: c * c, uv: V2(s(6), s(8)) / 1024)
  }
  /// Pale blue glass, or glass and lanterns painted as lit already.
  private static func shines(_ c: V3, _ y: Float) -> Float {
    if y < 2.05, c.z > 0.25, c.z > 1.9 * c.x, c.x > 0.055, c.y > 0.45 * c.z, c.y < 1.45 * c.z { return 1 }
    if c.x > 0.85, c.y > 0.38, c.y < 0.85, c.z < 0.265 * c.x, c.z < 0.15 || c.y > 0.68 { return 0.8 }
    return 0
  }
  private struct Spot { var sum = V3.zero, n = V3.zero, area: Float = 0, panes = [Float]() }
  private static func gather(_ spots: [SIMD3<Int32>: Spot]) -> Found {
    var f = Found()
    // Whole walls and stairs of the same colour are no windows, and neither are single specks.
    for s in spots.values where s.area > 0.012 && s.area < 2.6 {
      f.panes += s.panes
      let middle = s.sum / s.area
      // A lantern has glass on all its sides. It shines all around.
      if middle.y > 1.6, simd_length(s.n) < 0.5 * s.area { f.lamps.append((middle + V3(0, 0.1, 0.2), 1.4)); continue }
      guard s.area > 0.035 else { continue }
      let n = simd_length(s.n) > 0.01 ? simd_normalize(s.n) : V3(0, 0, 1)
      f.lamps.append((middle + n * 0.45, min(1, s.area / 0.5)))
    }
    return f
  }
  private static func put(_ t: (V3, V3, V3), _ n: V3, _ strength: Float, _ spots: inout [SIMD3<Int32>: Spot]) {
    let area = simd_length(simd_cross(t.1 - t.0, t.2 - t.0)) / 2, middle = (t.0 + t.1 + t.2) / 3
    let key = SIMD3<Int32>(Int32((middle.x / 1.1).rounded()), Int32((middle.y / 1.3).rounded()), Int32((middle.z / 1.1).rounded()))
    var s = spots[key] ?? Spot()
    (s.sum, s.n, s.area) = (s.sum + middle * area, s.n + n * area, s.area + area)
    let c = V3(1.0, 0.64, 0.25) * strength
    for p in [t.0, t.1, t.2] { let q = p + n * 0.012; s.panes += [q.x, q.y, q.z, c.x, c.y, c.z] }
    spots[key] = s
  }
  private static func read(_ map: Region, _ mesh: MTLBuffer) -> Found {
    let base = UnsafeRawPointer(mesh.contents())
    var spots = [SIMD3<Int32>: Spot]()
    for c in map.chunks where c.material == 0 && c.top > 1.9 && c.top < 9 {
      let co = cos(c.yaw), si = sin(c.yaw), vertices = base + c.vertex, indices = base + c.start
      func turn(_ p: V3) -> V3 { V3(co * p.x + si * p.z, p.y, co * p.z - si * p.x) }
      for t in stride(from: 0, to: c.count, by: 3) {
        func at(_ i: Int) -> UnsafeRawPointer { vertices + 20 * Int(indices.loadUnaligned(fromByteOffset: 4 * (t + i), as: UInt32.self)) }
        let a = corner(at(0))
        guard abs(a.n.y) < 0.3 * simd_length(a.n) else { continue }
        let y = a.p.y * c.scale
        guard y > 0.5, y < 3.5 else { continue }
        let light = shines(a.color, y)
        guard light > 0 else { continue }
        func place(_ p: V3) -> V3 { turn(p * c.scale) + V3(c.x, c.y ?? 0, c.z) }
        put((place(a.p), place(corner(at(1)).p), place(corner(at(2)).p)), simd_normalize(turn(a.n)), light, &spots)
      }
    }
    return gather(spots)
  }
  /// The first town is a mesh of its own. Its laboratory has glass in the lower right quarter of a sheet.
  private static func read(_ spans: [Span], _ mesh: MTLBuffer) -> Found {
    let base = UnsafeRawPointer(mesh.contents())
    var spots = [SIMD3<Int32>: Spot]()
    for c in spans {
      for t in stride(from: 0, to: c.count, by: 3) {
        func at(_ i: Int) -> Corner { corner(base + c.vertex + 20 * Int((base + c.start).loadUnaligned(fromByteOffset: 4 * (t + i), as: UInt32.self))) }
        let (a, b, d) = (at(0), at(1), at(2)), uv = (a.uv + b.uv + d.uv) / 3
        guard simd_length(a.n) > 0 else { continue }
        let light = c.sheet ? uv.x > 0.5 && uv.y > 0.5 ? 0.9 : 0 : abs(a.n.y) < 0.3 * simd_length(a.n) && a.p.y > 0.5 && a.p.y < 3.5 ? shines(a.color, a.p.y) : 0
        if light > 0 { put((a.p, b.p, d.p), simd_normalize(a.n), light, &spots) }
      }
    }
    return gather(spots)
  }
}
