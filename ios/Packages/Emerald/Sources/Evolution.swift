import Foundation
import MetalKit
import simd

// Emulation frames, never host uptime. Keep a visual tail for the instant
// Emerald destroys its particle task, including a B in mid-transformation.
struct EvolutionPage {
  let state: EvolutionState
  let name, before, after, text: String
  let age, charge, resolution: Float
  /// Frames of the whole scene as the cartridge plays it at normal speed: the burst falls
  /// on EvolutionPage.burst. Fast printing makes the pictures hurry, never jump.
  let clock: Float
  static let charging: Float = 295, burst: Float = 967
  // Let the lettering go with the palette. The live actor and particles
  // settle into the scene’s night color as the field loader advances.
  var lettering: CGFloat { 1 - CGFloat(state.fade) / 16 }
  var nightfall: CGFloat { 0.32 * (1 - lettering) + 0.08 * CGFloat(state.returning) }
  var result: Bool { state.phase == 15 || state.phase == 16 }
  var species: String { state.transformed ? after : before }

  private static func place(_ phase: Int32) -> Float {
    switch phase {
    case 1: return 0
    case 2: return 22
    case 3: return 126
    case 4: return 177
    case 5: return 240
    default: return charging
    }
  }

  init(_ s: EvolutionState, previous: EvolutionPage?) {
    var s = s
    state = s
    func string<T>(_ buffer: inout T) -> String {
      withUnsafeBytes(of: &buffer) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    name = string(&s.nickname)
    before = string(&s.before)
    after = string(&s.after)
    text = string(&s.text)
    let delta = previous.map { Float(s.frame &- $0.state.frame) } ?? 0
    age = (previous?.age ?? 0) + delta
    if s.cancelled {
      charge = previous?.charge ?? 400
      let start: Float = s.phase == 19 ? 24 : s.phase == 18 ? 2 : s.phase <= 16 ? 75 : 0
      if let previous, previous.state.cancelled { resolution = previous.resolution + delta }
      else { resolution = start }
    } else if s.transformed {
      charge = 672
      let start: Float
      switch s.phase {
      case 9, 10: start = max(0, Float(s.effect) - 672)
      case 11: start = 52
      case 12, 13: start = 236
      case 14: start = 259
      default: start = 319
      }
      if let previous, previous.state.transformed { resolution = previous.resolution + delta }
      else { resolution = start }
    } else {
      charge = Float(s.effect)
      resolution = 0
    }
    let target: Float
    if s.cancelled { target = previous?.clock ?? Self.charging + charge }
    else if s.transformed { target = Self.burst + resolution }
    else if s.effect > 0 || s.phase >= 6 { target = Self.charging + charge }
    else {
      let next = Self.place(s.phase + 1) - 1
      let from = previous.map { $0.state.phase == s.phase ? $0.clock + delta : Self.place(s.phase) }
      target = min(next, from ?? Self.place(s.phase))
    }
    if let previous, !s.transformed {
      clock = previous.clock + min(max(0, target - previous.clock), 5 * max(1, delta))
    } else { clock = target }
  }
}

final class Evolution {
  private(set) var page: EvolutionPage?
  var visible: Bool { page != nil }
  private var pending: Int32 = 0
  private var reading = false

  func reset() {
    page = nil
    pending = 0
    reading = false
  }

  func sample() {
    var s = EvolutionState()
    if !evolutionRead(&s) {
      guard var result = page?.state, evolutionReturn(&result) else {
        reset()
        return
      }
      s = result
    }
    if let p = page?.state, p.slot != s.slot || p.source != s.source || p.target != s.target
      || s.frame &- p.frame > 6
    { reset() }
    page = EvolutionPage(s, previous: page)
    if !s.printing { reading = false }
    if (!s.canCancel && pending == 2) || (!s.waiting && pending == 1) { pending = 0 }
  }

  func cancel() {
    if page?.state.canCancel == true { pending = 2 }
  }

  func advance() {
    if page?.state.waiting == true { pending = 1 }
  }

  func press(_ down: Bool) {
    reading = down && page?.state.printing == true
  }

  func input(_ pad: Pad) -> Pad {
    guard let s = page?.state, pad.keys == 0, pad.taps == 0, pad.digital == 0 else {
      reading = false
      pending = 0
      return pad
    }
    // A held for fast printing must release before a new A can clear a
    // wait. B for cancellation is level-sensitive and goes straight through.
    if pending == 1 && s.held & 1 != 0 { return pad }
    var result = pad
    result.taps = reading ? 1 : pending
    pending = 0
    return result
  }
}

struct EvolutionLayout {
  let label, action, speech: CGRect
  let lens: SIMD4<Float>

  init(bounds: CGRect, area: CGRect) {
    let w = min(568, area.width - 12)
    let x = area.midX - w / 2
    let h = max(44, min(58, area.height * 0.126))
    let wide = w > area.height * 1.3 && w >= 385
    let c = min(wide ? 136 : 154, w * 0.42)
    let y = area.minY + 3
    label = CGRect(x: x + 6, y: y, width: min(wide ? 172 : 244, w - c - 9), height: h)
    action = CGRect(x: x + w - c, y: y, width: c, height: h)
    let bottom = max(56, min(86, area.height * 0.198))
    speech = CGRect(x: x, y: area.maxY - bottom - 4, width: w, height: bottom)
    let top = wide ? label.midY : label.maxY
    let span = min((speech.minY - top) * 0.555, w * 0.52)
    let center = (speech.minY + top) * 0.5
    // Radius in clip coordinates keeps the pool round even on the half display.
    lens = SIMD4(
      Float(2 * area.midX / bounds.width - 1), Float(1 - 2 * center / bounds.height),
      Float(2 * span / bounds.width), Float(2 * span / bounds.height))
  }
}

enum EvolutionFailure: Error { case pack, metal }

// Shared by the evolution stage and the champion induction. A dex pack's
// geometry channel can differ from the cartridge's species number.
struct EvolutionMesh {
  struct Chunk: Decodable {
    let actor, vertex, start, count, tex, stride: Int
    let skin: Int?
  }
  struct Scene: Decodable {
    let bytes: Int
    let chunks: [Chunk]
    let rigs: [String: [RescueJoint]]
  }
  struct Part {
    let buffer: MTLBuffer
    let skin, start, count, textureIndex: Int
    let texture: MTLTexture
    let vertices: Int
    let image: URL
  }
  let species: Int
  let joints: [RescueJoint]
  let parts: [Part]
  let extent: SIMD3<Float>
  /// The Pokédex height in decimetres, 0 when the pack does not say.
  let stature: Float
  let rescue: Bool
  let usesPackRig: Bool
  let scale: Float

  init(_ device: MTLDevice, root: URL, species: Int, shiny: Bool,
       directory: URL? = nil, actor: UInt32? = nil) throws {
    self.species = species
    #if os(Windows)
    let directory = directory ?? ExpansionBattles.folder(Int32(species), shiny: shiny)
    #endif
    let rescue = root.appendingPathComponent("rescue")
    let key = String(species) + (shiny ? "-shiny" : "")
    let useRescue = [277, 280, 283, 288].contains(species) && !shiny && !RealPokemon.active &&
      FileManager.default.fileExists(atPath: rescue.appendingPathComponent("scene.bin").path)
    let dir = directory ?? (useRescue ? rescue : RealPokemon.dex(root).appendingPathComponent(key))
    let scene = try JSONDecoder().decode(Scene.self, from: Data(
      contentsOf: dir.appendingPathComponent("scene.json")))
    // A dex pack names its geometry channel. It is the species number only by chance.
    struct Label: Decodable { let actor, heightDm: Int; let source: String? }
    let label = try? JSONDecoder().decode(Label.self, from: Data(
      contentsOf: (useRescue ? RealPokemon.dex(root).appendingPathComponent(key) : dir).appendingPathComponent("manifest.json")))
    usesPackRig = label?.source == "appearance-v4/\(species)"
    stature = Float(label?.heightDm ?? 0)
    let channel = actor.map(Int.init) ?? (useRescue ? species : label?.actor ?? species)
    let bytes = try Packs.data(dir.appendingPathComponent("scene.bin"))
    var rig = scene.rigs[String(channel)] ?? RealPokemon.joints(dir)
    // A skin whose joints were not kept stands in its bind pose.
    guard scene.bytes == bytes.count, rig.count <= 64,
      rig.enumerated().allSatisfy({ $0.element.parent < $0.offset })
    else { throw EvolutionFailure.pack }
    if !usesPackRig, !rig.isEmpty {
      let parts = scene.chunks.filter { $0.actor == channel }.map {
        ($0.vertex, $0.stride, $0.skin)
      }
      let count = rig.count
      rig[0].surface = bytes.withUnsafeBytes { RigSurface(parts, $0, joints: count) }
    }
    joints = rig
    let loader = MTKTextureLoader(device: device)
    var meshes = [Part]()
    var size = SIMD3<Float>.zero
    for m in scene.chunks where m.actor == channel {
      let n = m.stride / 20
      guard m.vertex >= 0, m.vertex <= bytes.count, n > 0, m.stride <= bytes.count - m.vertex,
        m.stride % 20 == 0, m.start == m.vertex + m.stride,
        m.count > 0, m.count % 3 == 0, m.count <= (bytes.count - m.start) / 4, m.tex >= 0
      else { throw EvolutionFailure.pack }
      let end = m.start + m.count * 4
      let weights = rig.isEmpty ? nil : m.skin
      if let skin = weights {
        guard skin >= 0, skin <= bytes.count, n <= (bytes.count - skin) / 8 else {
          throw EvolutionFailure.pack
        }
      }
      // Copy just this actor's ranges, never the entire meadow.
      let buffer = try bytes.withUnsafeBytes { memory -> MTLBuffer in
        for i in 0..<n {
          let v = m.vertex + 20 * i
          for k in 0..<3 {
            let p = Float(memory.loadUnaligned(fromByteOffset: v + k*2, as: Int16.self)) / 768
            size[k] = max(size[k], abs(p))
          }
          if let skin = weights {
            for k in 0..<4 where Int(memory[skin + 8*i + k]) >= rig.count {
              throw EvolutionFailure.pack
            }
          }
        }
        for i in 0..<m.count where memory.loadUnaligned(
          fromByteOffset: m.start + 4*i, as: UInt32.self) >= n
        { throw EvolutionFailure.pack }
        let drawn = end - m.vertex
        guard let base = memory.baseAddress, let buffer = device.makeBuffer(
          length: drawn + (weights == nil ? 0 : n * 8), options: .storageModeShared)
        else { throw EvolutionFailure.metal }
        memcpy(buffer.contents(), base + m.vertex, drawn)
        // The starters keep their weights apart from their triangles.
        if let skin = weights { memcpy(buffer.contents() + drawn, base + skin, n * 8) }
        return buffer
      }
      // Picture zero is no picture: the vertex colours are the paint.
      let paint = try m.tex == 0 ? Self.blank(device) : loader.newTexture(URL: dir.appendingPathComponent("t\(m.tex).png"),
        options: [.SRGB: true, .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
      meshes.append(Part(buffer: buffer, skin: weights == nil ? 0 : end - m.vertex,
                         start: m.stride, count: m.count, textureIndex: m.tex, texture: paint,
                         vertices: n, image: dir.appendingPathComponent("t\(m.tex).png")))
    }
    guard !meshes.isEmpty, size.y > 0 else { throw EvolutionFailure.pack }
    parts = meshes
    self.rescue = useRescue && directory == nil
    extent = size
    scale = species == 277 ? 0.96 : species == 278 ? 0.956 :
      min(1.42 / size.y, 0.84 / max(size.x, size.z, 0.01))
  }
}

extension EvolutionMesh {
  fileprivate static func blank(_ device: MTLDevice) throws -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
    d.usage = .shaderRead
    guard let image = device.makeTexture(descriptor: d) else { throw EvolutionFailure.metal }
    var white: UInt32 = .max
    image.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
    return image
  }

  // Some skins lay every expression over the same patch and let the battle rig
  // pick one. Nothing picks one here, so keep the resting drawing and fold the
  // rest away. Entries: joint count, the stacked joints, those that stay.
  private static let faces: [Int: (count: Int, stack: ClosedRange<Int>, kept: Set<String>)] = [
    37: (60, 50...57, ["Eyes0"]),
    97: (57, 46...56, ["LSly", "RSly"]),
    281: (54, 48...53, []),
    286: (53, 45...52, ["Eyes0"]),
    298: (20, 11...16, ["Open", "OpenLid"]),
    306: (58, 34...57, ["Open", "OpenLip", "Flat", "FlatLine"]),
    341: (40, 20...39, ["LOpen", "LOpenCrown", "ROpen", "ROpenCrown"]),
    352: (57, 35...56, ["LOpen", "ROpen", "Smile", "SmileLip"]),
    364: (58, 39...57, ["Eyes0", "Mouth0", "Lip0"]),
    409: (60, 46...59, []),
  ]

  func oneFace(_ palette: [simd_float4x4]) -> [simd_float4x4] {
    guard let face = Self.faces[species], joints.count == face.count, palette.count == face.count
    else { return palette }
    var out = palette
    for i in face.stack where !face.kept.contains(joints[i].name) {
      out[i] = simd_float4x4(diagonal: SIMD4(0, 0, 0, 1))
      out[i].columns.3 = palette[i] * SIMD4(joints[i].pivot, 1)
    }
    return out
  }
}

#if canImport(UIKit)
  import UIKit

  private let paper = UIColor(red: 1, green: 0.976, blue: 0.9, alpha: 1)
  private let gold = UIColor(red: 1, green: 0.805, blue: 0.28, alpha: 1)

  final class EvolutionCanvas: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var surface: CAMetalLayer { layer as! CAMetalLayer }
  }

  // Draw at device scale only on a layout change. Two lines have independent
  // width fitting so a long nickname never forces the other line to shrink.
  final class EvolutionInk: UIView {
    let first = UILabel(), second = UILabel()
    let title: Bool
    init(title: Bool) {
      self.title = title
      super.init(frame: .zero)
      isOpaque = false
      isUserInteractionEnabled = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      for line in [first, second] {
        line.textColor = paper
        line.adjustsFontSizeToFitWidth = true
        line.minimumScaleFactor = 0.48
        line.textAlignment = title ? .left : .center
        addSubview(line)
      }
      if title { second.textColor = gold }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
      super.layoutSubviews()
      let w = bounds.width, h = bounds.height
      let size = title ? h * 0.56 : h * 0.296
      first.font = UIFont(name: "AvenirNextCondensed-HeavyItalic", size: size)
        ?? .boldSystemFont(ofSize: size)
      if title {
        let tag = min(w * 0.31, 64)
        first.frame = CGRect(x: 16, y: -1, width: w - tag - 19, height: h)
        second.frame = CGRect(x: w - tag, y: 0, width: tag - 14, height: h)
        second.font = .monospacedDigitSystemFont(ofSize: min(16, h * 0.3), weight: .heavy)
      } else {
        let inset = min(27, w * 0.075)
        first.frame = CGRect(x: inset, y: h * 0.12, width: w - 2 * inset, height: h * 0.4)
        second.frame = CGRect(x: inset, y: h * 0.47, width: w - 2 * inset, height: h * 0.4)
        second.font = .systemFont(ofSize: min(21, h * 0.26), weight: .bold)
      }
    }

    override func draw(_ rect: CGRect) {
      guard let c = UIGraphicsGetCurrentContext() else { return }
      let w = bounds.width, h = bounds.height
      let slab = UIBezierPath()
      slab.move(to: CGPoint(x: 0, y: h - 4))
      slab.addLine(to: CGPoint(x: 7, y: h * 0.61))
      slab.addLine(to: CGPoint(x: 4, y: h * 0.66))
      slab.addLine(to: CGPoint(x: 12, y: 7))
      slab.addQuadCurve(to: CGPoint(x: w, y: 1), controlPoint: CGPoint(x: w * 0.36, y: 1))
      slab.addLine(to: CGPoint(x: w - 10, y: h * 0.42))
      slab.addLine(to: CGPoint(x: w - 6, y: h * 0.38))
      slab.addLine(to: CGPoint(x: w - 13, y: h - 7))
      slab.addQuadCurve(to: CGPoint(x: 0, y: h - 4), controlPoint: CGPoint(x: w * 0.24, y: h - 1))
      slab.close()
      c.saveGState()
      slab.addClip()
      let base = UIColor(red: 0.026, green: 0.052, blue: 0.102, alpha: 0.97)
      let top = UIColor(red: 0.06, green: 0.17, blue: 0.21, alpha: 0.97)
      if let wash = CGGradient(colorsSpace: nil, colors: [top.cgColor, base.cgColor] as CFArray,
                               locations: nil) {
        c.drawLinearGradient(wash, start: .zero, end: CGPoint(x: w * 0.64, y: h),
                             options: .drawsAfterEndLocation)
      }
      c.restoreGState()
      for i in 0..<7 {
        let k = CGFloat(i)
        let y = h - k * 0.83
        let end = w * (0.97 - 0.059 * k)
        let brush = UIBezierPath()
        brush.move(to: CGPoint(x: k * 4, y: y))
        brush.addQuadCurve(to: CGPoint(x: end, y: y - 5),
                           controlPoint: CGPoint(x: w * 0.29, y: y - 3.9))
        brush.addLine(to: CGPoint(x: k * 6 + 27, y: y - 1.6))
        brush.close()
        (i == 1 || i == 2 ? gold : base).setFill()
        brush.fill()
      }
    }

    func paint() {
      guard !UIAccessibility.isReduceMotionEnabled else { return }
      let brush = CABasicAnimation(keyPath: "transform.translation.x")
      brush.fromValue = title ? -26 : 20
      brush.toValue = 0
      brush.duration = 0.32
      brush.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(brush, forKey: "stroke")
      let ink = CABasicAnimation(keyPath: "opacity")
      ink.fromValue = 0
      ink.toValue = 1
      ink.duration = 0.22
      layer.add(ink, forKey: "ink")
    }
  }

  final class EvolutionHUD: UIView {
    private let canvas = EvolutionCanvas()
    /// The night of the scene, before its first picture is ready.
    private let dusk = UIView()
    private let title = EvolutionInk(title: true), caption = EvolutionInk(title: false)
    private let stop = StartRow(), proceed = StartRow()
    private let skip = UIButton(type: .custom)
    private let feedback = UIImpactFeedbackGenerator(style: .medium)
    private weak var model: Evolution?
    private var renderer: EvolutionRenderer?
    private var requestedPair: SIMD3<Int32>?
    private var geometry: EvolutionLayout?
    private var displayed: EvolutionPage?
    private var reduced = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      canvas.isHidden = true
      canvas.isUserInteractionEnabled = false
      dusk.isHidden = true
      dusk.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      canvas.addSubview(dusk)
      canvas.accessibilityElementsHidden = true
      canvas.surface.pixelFormat = .bgra8Unorm_srgb
      canvas.surface.framebufferOnly = true
      title.accessibilityIdentifier = "Evolution species"
      caption.accessibilityIdentifier = "Evolution message"
      stop.configure(title: "Cancel", symbol: "b.circle.fill", selected: true)
      proceed.configure(title: "Continue", symbol: "a.circle.fill", selected: true)
      stop.accessibilityIdentifier = "Cancel evolution"
      stop.accessibilityLabel = "Cancel evolution"
      stop.accessibilityHint = "Presses B to stop evolving."
      proceed.accessibilityIdentifier = "Continue evolution"
      proceed.accessibilityHint = "Presses A to close the message."
      skip.isAccessibilityElement = false
      stop.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)
      proceed.addAction(UIAction { [weak self] _ in self?.advance() }, for: .touchUpInside)
      skip.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        if model?.page?.state.waiting == true { advance() }
        else { model?.press(true) }
      }, for: .touchDown)
      skip.addAction(UIAction { [weak self] _ in self?.model?.press(false) },
                     for: [.touchUpInside, .touchDragExit, .touchUpOutside, .touchCancel])
      for view in [title, caption, skip, stop, proceed] { addSubview(view) }
      EvolutionPaint.warm()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToSuperview() {
      super.didMoveToSuperview()
      canvas.removeFromSuperview()
      // Landscape controls share the screen. Keep their deck above the
      // light, with only the explicit action and dialogue tap above the deck.
      if let parent = superview, let deck = parent.subviews.first(where: { $0 is Controls }) {
        parent.insertSubview(canvas, belowSubview: deck)
      } else if superview != nil {
        insertSubview(canvas, at: 0)
      }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      [stop, proceed, skip].contains { !$0.isHidden && $0.frame.contains(point) }
    }

    override func accessibilityPerformEscape() -> Bool {
      guard model?.page?.state.canCancel == true else { return false }
      cancel()
      return true
    }

    private func cancel() {
      guard model?.page?.state.canCancel == true else { return }
      model?.cancel()
      feedback.impactOccurred(intensity: 0.7)
    }
    private func advance() {
      guard model?.page?.state.waiting == true else { return }
      model?.advance()
      feedback.impactOccurred(intensity: 0.4)
    }

    func arrange(_ layout: Layout, available: CGRect) {
      frame = layout.screen
      canvas.frame = canvas.superview === self ? bounds : frame
      let area = available.offsetBy(dx: -frame.minX, dy: -frame.minY)
      guard area.width >= 200, area.height >= 165, !bounds.isEmpty else {
        geometry = nil
        isHidden = true
        canvas.isHidden = true
        return
      }
      let g = EvolutionLayout(bounds: bounds, area: area)
      geometry = g
      title.frame = g.label
      proceed.frame = g.action
      stop.frame = g.action
      caption.frame = g.speech
      skip.frame = g.speech
      let limit = sqrt(1_800_000 / (bounds.width * bounds.height))
      let scale = min(traitCollection.displayScale, limit)
      canvas.surface.drawableSize = CGSize(width: ceil(bounds.width * scale),
                                           height: ceil(bounds.height * scale))
      displayed = nil
    }

    private func prepare(_ state: EvolutionState, pair: SIMD3<Int32>) {
      requestedPair = pair
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      canvas.surface.device = device
      // Don't stall emulation or the audio queue while Metal prepares the
      // first pipeline. Night falls meanwhile. Without a scene the cartridge shows.
      let night = EvolutionNature(type: Int(state.element)).night
      let c = SIMD3(pow(night.x, 1 / 2.2), pow(night.y, 1 / 2.2), pow(night.z, 1 / 2.2))
      dusk.backgroundColor = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
      dusk.layer.removeAllAnimations()
      dusk.frame = canvas.bounds
      dusk.alpha = 1
      dusk.isHidden = false
      canvas.isHidden = geometry == nil
      DispatchQueue.global(qos: .userInitiated).async { [weak self, root = content] in
        let actor = EvolutionActor()
        let scene = try? EvolutionRenderer(device, root: root, state: state, actor: actor.palette)
        DispatchQueue.main.async { [weak self] in
          guard let self, self.requestedPair == pair else { return }
          self.renderer = scene
          if scene == nil {
            self.canvas.isHidden = true
            self.isHidden = true
          }
        }
      }
    }

    func update(_ input: Evolution?) {
      guard let page = input?.page else {
        guard requestedPair != nil else { return }
        model?.press(false)
        model = nil
        displayed = nil
        requestedPair = nil
        renderer = nil
        isHidden = true
        canvas.isHidden = true
        return
      }
      let s = page.state
      let pair = SIMD3(s.source, s.target, s.shiny ? 1 : 0)
      if input !== model || requestedPair != pair {
        model?.press(false)
        model = input
        displayed = nil
        renderer = nil
        isHidden = true
        canvas.isHidden = true
        prepare(s, pair: pair)
      }
      guard let geometry, renderer != nil || !canvas.isHidden else { return }
      let previous = displayed
      let quiet = UIAccessibility.isReduceMotionEnabled
      guard previous?.state.frame != s.frame || quiet != reduced else { return }
      // The cartridge can already name the actor while Metal loads the pair.
      // Keep the live lettering and input independent of drawable availability.
      displayed = page
      reduced = quiet
      canvas.isHidden = false
      isHidden = false
      title.alpha = page.lettering
      caption.alpha = page.lettering
      if previous?.species != page.species || previous?.state.level != s.level {
        title.first.text = page.species
        title.second.text = "Lv \(s.level)"
        title.accessibilityLabel = "\(page.species), level \(s.level)"
        title.paint()
      }
      let show = !page.text.isEmpty && (s.phase <= 8 || page.result)
      if show && (previous?.text != page.text || caption.isHidden) {
        let lines = page.text.components(separatedBy: "\n")
        caption.first.text = lines.first
        caption.second.text = lines.count > 1 ? lines[1] : nil
        caption.accessibilityLabel = lines.joined(separator: " ")
        if caption.isHidden || previous == nil { caption.paint() }
      }
      caption.isHidden = !show
      stop.isHidden = !s.canCancel
      proceed.isHidden = !s.waiting
      skip.isHidden = !show || !(s.printing || s.waiting)
      if s.canCancel && previous?.state.canCancel != true {
        stop.paint(after: 0)
        UIAccessibility.post(notification: .layoutChanged, argument: stop)
      } else if s.waiting && previous?.state.waiting != true {
        proceed.paint(after: 0)
        UIAccessibility.post(notification: .layoutChanged, argument: caption)
      } else if s.phase == 3 && previous?.state.phase != 3 {
        UIAccessibility.post(notification: .announcement, argument: caption.accessibilityLabel)
      }
      if let previous, !previous.state.transformed && s.transformed {
        feedback.impactOccurred(intensity: 1)
      } else if let previous, !s.transformed && !s.cancelled,
        let beat = (EvolutionScore().beats + [EvolutionScore().heart]).firstIndex(where: { previous.clock < $0 && $0 <= page.clock })
      {
        feedback.impactOccurred(intensity: 0.4 + 0.08 * CGFloat(beat))
      }
      guard let renderer else { return }
      let scene = EvolutionShot(
        page, layout: geometry, cast: renderer.cast,
        size: canvas.surface.drawableSize, reduced: quiet)
      guard let drawable = canvas.surface.nextDrawable(),
        let command = renderer.encode(scene, into: drawable.texture)
      else { return }
      command.present(drawable)
      command.commit()
      if page.nightfall > 0 {
        dusk.layer.removeAllAnimations()
        dusk.alpha = page.nightfall
      } else if !dusk.isHidden && dusk.alpha == 1 {
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) { self.dusk.alpha = 0 }
      }
    }
  }
#endif
