import CGNative
import Foundation

public enum CGBlendMode: Int32, Sendable {
  case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight
  case difference, exclusion, hue, saturation, color, luminosity
  case clear, copy, sourceIn, sourceOut, sourceAtop, destinationOver, destinationIn, destinationOut
  case destinationAtop, xor, plusDarker, plusLighter
}
public enum CGInterpolationQuality: Int32, Sendable { case `default`, none, low, high, medium }
public enum CGTextDrawingMode: Int32, Sendable {
  case fill, stroke, fillStroke, invisible, fillClip, strokeClip, fillStrokeClip, clip
}

final class ClipNode {
  let native: OpaquePointer
  init?(_ p: OpaquePointer?) { guard let p else { return nil }; native = p }
  deinit { SDClipRelease(native) }
}

public final class CGContext: @unchecked Sendable {
  struct GState {
    var ctm: CGAffineTransform
    var clip: ClipNode?
    /// Conservative clip bounds in base space.
    var clipBounds: CGRect
    var fill = CGColor.black, stroke = CGColor.black
    var fillSpace = CGColorSpace.deviceRGB, strokeSpace = CGColorSpace.deviceRGB
    var alpha: CGFloat = 1
    var blend = CGBlendMode.normal
    var width: CGFloat = 1, miter: CGFloat = 10
    var cap = CGLineCap.butt, join = CGLineJoin.miter
    var dashPhase: CGFloat = 0, dash = [CGFloat]()
    var antialias = true
    var shadowOffset = CGSize.zero, shadowBlur: CGFloat = 0, shadowColor: CGColor?
    var quality = CGInterpolationQuality.default
    var textMode = CGTextDrawingMode.fill
    var characterSpacing: CGFloat = 0
  }

  public let width, height, bitsPerComponent, bitsPerPixel, bytesPerRow: Int
  public let colorSpace: CGColorSpace?
  public let bitmapInfo: CGBitmapInfo
  public var alphaInfo: CGImageAlphaInfo { bitmapInfo.alpha ?? .none }

  private let canvas: OpaquePointer
  private let memory: UnsafeMutableRawPointer
  private let owned: Bool
  private var exposed: Bool
  private let layout: PixelLayout
  private var g: GState
  private var stack = [GState]()
  /// Base space (bottom-left origin) to rows counted from the top.
  private let flip: CGAffineTransform
  private var base = CGAffineTransform.identity
  private var layerDepth = 0
  private var hiddenLayers = 0
  /// Current path, in base space.
  private var current = PathData()

  public init?(
    data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
    space: CGColorSpace, bitmapInfo: UInt32
  ) {
    let info = CGBitmapInfo(rawValue: bitmapInfo)
    let gray = space.isGray || info.alpha == .alphaOnly
    let bpp = gray ? 8 : 32
    guard width > 0, height > 0, width <= 16384, height <= 16384,
      let layout = PixelLayout(bitsPerComponent: bitsPerComponent, bitsPerPixel: bpp, gray: gray, info: info),
      layout.alpha != Int32(SDAlphaStraight), gray || info.alpha != CGImageAlphaInfo.none,
      bytesPerRow == 0 || bytesPerRow >= width * bpp / 8
    else { return nil }
    let row = bytesPerRow == 0 ? (width * bpp / 8 + 15) & ~15 : bytesPerRow
    let memory: UnsafeMutableRawPointer
    if let data { memory = data } else {
      memory = .allocate(byteCount: row * height, alignment: 16)
      memset(memory, 0, row * height)
    }
    guard let canvas = SDCanvasCreate(memory, Int32(width), Int32(height), Int32(row), layout.format, layout.alpha == Int32(SDAlphaNone) ? 1 : 0) else {
      if data == nil { memory.deallocate() }
      return nil
    }
    self.canvas = canvas; self.memory = memory; owned = data == nil; exposed = data != nil; self.layout = layout
    self.width = width; self.height = height; self.bitsPerComponent = bitsPerComponent
    bitsPerPixel = bpp; self.bytesPerRow = row; colorSpace = space; self.bitmapInfo = info
    flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(height))
    g = GState(ctm: .identity, clip: nil, clipBounds: CGRect(x: 0, y: 0, width: width, height: height))
  }
  public convenience init?(
    data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
    space: CGColorSpace, bitmapInfo: CGBitmapInfo
  ) {
    self.init(
      data: data, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: bytesPerRow,
      space: space, bitmapInfo: bitmapInfo.rawValue)
  }

  deinit {
    while layerDepth > 0 { SDCanvasEndLayer(canvas); layerDepth -= 1 }
    SDCanvasDestroy(canvas)
    if owned { memory.deallocate() }
  }

  // MARK: Memory

  /// The live pixels. Reading this finishes any batched drawing and keeps subsequent draws live in memory.
  public var data: UnsafeMutableRawPointer? { exposed = true; finish(); generation &+= 1; return memory }
  /// Nobody holds the pointer from `data` any more, so drawing may batch again. Keeping it live copies all pixels twice for each
  /// operation, which made every animated menu crawl from its second picture on.
  public func reclaim() { if owned { exposed = false } }
  public func flush() { finish() }
  public func synchronize() { finish() }
  private func finish() { if layerDepth == 0 { SDCanvasSync(canvas) } }
  /// Callers can look at their own memory (or a previously obtained `data` pointer) at any time.
  private func settle() { generation &+= 1; if exposed { finish() } }
  /// Changes with every operation and every look at `data`.
  private(set) var generation = 0

  public func makeImage() -> CGImage? {
    finish()
    return CGImage(
      width: width, height: height, bitsPerPixel: bitsPerPixel, bytesPerRow: bytesPerRow, space: colorSpace,
      info: bitmapInfo, layout: layout, storage: Data(bytes: memory, count: bytesPerRow * height), interpolate: true)
  }

  // MARK: Transforms

  public func saveGState() { stack.append(g) }
  public func restoreGState() { if let top = stack.popLast() { g = top } }
  public var ctm: CGAffineTransform { g.ctm }
  public var userSpaceToDeviceSpaceTransform: CGAffineTransform { g.ctm }
  public func scaleBy(x sx: CGFloat, y sy: CGFloat) { g.ctm = g.ctm.scaledBy(x: sx, y: sy) }
  public func translateBy(x tx: CGFloat, y ty: CGFloat) { g.ctm = g.ctm.translatedBy(x: tx, y: ty) }
  public func rotate(by angle: CGFloat) { g.ctm = g.ctm.rotated(by: angle) }
  public func concatenate(_ transform: CGAffineTransform) { g.ctm = transform.concatenating(g.ctm) }

  /// Declares the current CTM the base space for shadows and patterns, as UIKit does privately after it flips
  /// and scales a context. Shadow offsets and blurs are then in that space. Not in Apple's public API.
  public func setBaseCTM(_ transform: CGAffineTransform) { base = transform }

  public func convertToDeviceSpace(_ point: CGPoint) -> CGPoint { point.applying(g.ctm) }
  public func convertToDeviceSpace(_ size: CGSize) -> CGSize { size.applying(g.ctm) }
  public func convertToDeviceSpace(_ rect: CGRect) -> CGRect { rect.applying(g.ctm) }
  public func convertToUserSpace(_ point: CGPoint) -> CGPoint { point.applying(g.ctm.inverted()) }
  public func convertToUserSpace(_ size: CGSize) -> CGSize { size.applying(g.ctm.inverted()) }
  public func convertToUserSpace(_ rect: CGRect) -> CGRect { rect.applying(g.ctm.inverted()) }

  // MARK: State

  public func setAlpha(_ alpha: CGFloat) { g.alpha = min(1, max(0, alpha)) }
  public func setBlendMode(_ mode: CGBlendMode) { g.blend = mode }
  public func setLineWidth(_ width: CGFloat) { g.width = max(0, width) }
  public func setLineCap(_ cap: CGLineCap) { g.cap = cap }
  public func setLineJoin(_ join: CGLineJoin) { g.join = join }
  public func setMiterLimit(_ limit: CGFloat) { g.miter = limit }
  public func setLineDash(phase: CGFloat, lengths: [CGFloat]) { g.dashPhase = phase; g.dash = lengths }
  public func setFlatness(_ flatness: CGFloat) {}
  public func setShouldAntialias(_ on: Bool) { g.antialias = on }
  public func setAllowsAntialiasing(_ on: Bool) { allowsAntialias = on }
  public func setShouldSmoothFonts(_ on: Bool) {}
  public func setAllowsFontSmoothing(_ on: Bool) {}
  public func setShouldSubpixelPositionFonts(_ on: Bool) {}
  public func setAllowsFontSubpixelPositioning(_ on: Bool) {}
  public func setShouldSubpixelQuantizeFonts(_ on: Bool) {}
  public func setAllowsFontSubpixelQuantization(_ on: Bool) {}
  public func setRenderingIntent(_ intent: CGColorRenderingIntent) {}
  public func setPatternPhase(_ phase: CGSize) {}
  private var allowsAntialias = true
  public var interpolationQuality: CGInterpolationQuality {
    get { g.quality }
    set { g.quality = newValue }
  }

  public func setFillColor(_ color: CGColor) { g.fill = color }
  public func setStrokeColor(_ color: CGColor) { g.stroke = color }
  public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
    g.fill = CGColor(red: red, green: green, blue: blue, alpha: alpha)
  }
  public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
    g.stroke = CGColor(red: red, green: green, blue: blue, alpha: alpha)
  }
  public func setFillColor(gray: CGFloat, alpha: CGFloat) { g.fill = CGColor(gray: gray, alpha: alpha) }
  public func setStrokeColor(gray: CGFloat, alpha: CGFloat) { g.stroke = CGColor(gray: gray, alpha: alpha) }
  public func setFillColorSpace(_ space: CGColorSpace) { g.fillSpace = space; g.fill = Self.black(space) }
  public func setStrokeColorSpace(_ space: CGColorSpace) { g.strokeSpace = space; g.stroke = Self.black(space) }
  public func setFillColor(_ components: UnsafePointer<CGFloat>) {
    if let c = CGColor(colorSpace: g.fillSpace, components: components) { g.fill = c }
  }
  public func setStrokeColor(_ components: UnsafePointer<CGFloat>) {
    if let c = CGColor(colorSpace: g.strokeSpace, components: components) { g.stroke = c }
  }
  private static func black(_ s: CGColorSpace) -> CGColor {
    CGColor(space: s, values: Array(repeating: 0, count: s.numberOfComponents) + [1])
  }
  /// Current colours. Not in Apple's API: text drawing needs them for "foreground colour from context".
  public var currentFillColor: CGColor { g.fill }
  public var currentStrokeColor: CGColor { g.stroke }

  public func setShadow(offset: CGSize, blur: CGFloat, color: CGColor?) {
    g.shadowOffset = offset; g.shadowBlur = max(0, blur); g.shadowColor = color
  }
  public func setShadow(offset: CGSize, blur: CGFloat) {
    setShadow(offset: offset, blur: blur, color: CGColor(gray: 0, alpha: 1 / 3))
  }

  private func state(shadow: Bool = true) -> SDState {
    var s = SDState()
    s.clip = g.clip?.native
    s.alpha = Float(g.alpha)
    s.blend = g.blend.rawValue
    s.aliased = g.antialias && allowsAntialias ? 0 : 1
    if shadow, let c = g.shadowColor, c.alpha > 0 {
      let o = g.shadowOffset.applying(base)
      s.shadow = 1
      s.shadowX = Float(o.width); s.shadowY = Float(-o.height)
      s.shadowSigma = Float(g.shadowBlur * base.meanScale / 2)
      s.shadowColor = (c.sRGBA.x, c.sRGBA.y, c.sRGBA.z, c.sRGBA.w)
    }
    return s
  }

  // MARK: Path

  public func beginPath() { current = PathData() }
  public func move(to p: CGPoint) { current.move(p.applying(g.ctm)) }
  public func addLine(to p: CGPoint) { current.line(p.applying(g.ctm)) }
  public func addLines(between points: [CGPoint]) {
    guard let first = points.first else { return }
    move(to: first)
    for p in points.dropFirst() { addLine(to: p) }
  }
  public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) {
    current.cubic(control1.applying(g.ctm), control2.applying(g.ctm), end.applying(g.ctm))
  }
  public func addQuadCurve(to end: CGPoint, control: CGPoint) {
    current.quad(control.applying(g.ctm), end.applying(g.ctm))
  }
  public func closePath() { current.close() }
  public func addRect(_ rect: CGRect) { current.rect(rect, g.ctm) }
  public func addRects(_ rects: [CGRect]) { for r in rects { addRect(r) } }
  public func addEllipse(in rect: CGRect) { current.ellipse(rect, g.ctm) }
  public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
    current.arc(center, radius, startAngle, endAngle, clockwise, g.ctm)
  }
  public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat) {
    current.tangentArc(from: currentPointOfPath, tangent1End, tangent2End, radius, g.ctm)
  }
  public func addPath(_ path: CGPath) { current.append(path.content, g.ctm) }
  public var isPathEmpty: Bool { current.isEmpty }
  public var currentPointOfPath: CGPoint { current.current.applying(g.ctm.inverted()) }
  public var boundingBoxOfPath: CGRect { user(current).tightBounds }
  public var path: CGPath? { current.isEmpty ? nil : CGPath(content: user(current)) }
  public func pathContains(_ point: CGPoint, mode: CGPathDrawingMode) -> Bool {
    current.contains(point.applying(g.ctm), evenOdd: mode == .eoFill || mode == .eoFillStroke)
  }
  public func replacePathWithStrokedPath() {
    guard g.ctm.isInvertible else { return current = PathData() }
    current = dashed(user(current)).stroked(pen, tolerance: tolerance).applying(g.ctm)
  }
  private func user(_ p: PathData) -> PathData { p.applying(g.ctm.inverted()) }

  // MARK: Painting

  private var pen: SDPen {
    // Zero width still draws the thinnest visible line.
    let thin = 1 / max(g.ctm.meanScale, 1e-6)
    return SDPen(
      width: Double(g.width > 0 ? g.width : thin), miter: Double(g.miter), cap: g.cap.rawValue, join: g.join.rawValue)
  }
  private var tolerance: CGFloat { 0.1 / max(g.ctm.meanScale, 1e-6) }
  private func dashed(_ p: PathData) -> PathData {
    g.dash.isEmpty ? p : p.dashed(phase: g.dashPhase, lengths: g.dash, tolerance: tolerance)
  }

  private func withAffine(_ t: CGAffineTransform, _ body: (UnsafePointer<SDAffine>) -> Void) {
    guard t.a.isFinite, t.b.isFinite, t.c.isFinite, t.d.isFinite, t.tx.isFinite, t.ty.isFinite else { return }
    var m = SDAffine(a: Double(t.a), b: Double(t.b), c: Double(t.c), d: Double(t.d), tx: Double(t.tx), ty: Double(t.ty))
    body(&m)
  }

  /// `p` is mapped to base space by `t`.
  private func fill(_ p: PathData, _ t: CGAffineTransform, evenOdd: Bool, color: CGColor? = nil) {
    guard !p.isEmpty, hiddenLayers == 0 else { return }
    let c = (color ?? g.fill).sRGBA
    guard c.w > 0 || g.blend != .normal else { return }
    var s = state()
    withAffine(t.concatenating(flip)) { m in
      p.withNative { path in
        withUnsafeBytes(of: c) { SDCanvasFill(canvas, &s, path, m, evenOdd ? 1 : 0, $0.bindMemory(to: Float.self).baseAddress!) }
      }
    }
    settle()
  }
  /// `p` is in user space.
  private func stroke(_ p: PathData, width: CGFloat? = nil, color: CGColor? = nil) {
    guard !p.isEmpty, hiddenLayers == 0, g.ctm.isInvertible else { return }
    let c = (color ?? g.stroke).sRGBA
    guard c.w > 0 || g.blend != .normal else { return }
    var s = state()
    var pen = pen
    if let width { pen.width = Double(width) }
    withAffine(g.ctm.concatenating(flip)) { m in
      dashed(p).withNative { path in
        withUnsafeBytes(of: c) { SDCanvasStroke(canvas, &s, path, m, &pen, $0.bindMemory(to: Float.self).baseAddress!) }
      }
    }
    settle()
  }

  public func drawPath(using mode: CGPathDrawingMode) {
    let p = current
    current = PathData()
    if mode != .stroke { fill(p, .identity, evenOdd: mode == .eoFill || mode == .eoFillStroke) }
    if mode != .fill && mode != .eoFill { stroke(user(p)) }
  }
  public func fillPath(using rule: CGPathFillRule = .winding) { drawPath(using: rule == .evenOdd ? .eoFill : .fill) }
  public func strokePath() { drawPath(using: .stroke) }

  private func one(_ body: (inout PathData) -> Void) -> PathData { var p = PathData(); body(&p); return p }
  public func fill(_ rect: CGRect) {
    let r = rect.isInfinite ? boundingBoxOfClipPath : rect
    fill(one { $0.rect(r, .identity) }, g.ctm, evenOdd: false)
  }
  public func fill(_ rects: [CGRect]) {
    fill(one { p in rects.forEach { p.rect($0.standardized, .identity) } }, g.ctm, evenOdd: false)
  }
  public func stroke(_ rect: CGRect) { stroke(one { $0.rect(rect, .identity) }) }
  public func stroke(_ rect: CGRect, width: CGFloat) { stroke(one { $0.rect(rect, .identity) }, width: width) }
  public func fillEllipse(in rect: CGRect) { fill(one { $0.ellipse(rect, .identity) }, g.ctm, evenOdd: false) }
  public func strokeEllipse(in rect: CGRect) { stroke(one { $0.ellipse(rect, .identity) }) }
  public func strokeLineSegments(between points: [CGPoint]) {
    stroke(one { p in
      for i in stride(from: 0, to: points.count - 1, by: 2) { p.move(points[i]); p.line(points[i + 1]) }
    })
  }
  public func clear(_ rect: CGRect) {
    guard hiddenLayers == 0 else { return }
    var s = state(shadow: false)
    let r = rect.isInfinite ? boundingBoxOfClipPath : rect
    withAffine(g.ctm.concatenating(flip)) { m in
      one { $0.rect(r, .identity) }.withNative { SDCanvasClear(canvas, &s, $0, m) }
    }
    settle()
  }

  // MARK: Clipping

  public func clip(using rule: CGPathFillRule = .winding) {
    let p = current
    current = PathData()
    clip(p, .identity, evenOdd: rule == .evenOdd)
  }
  private func clip(_ p: PathData, _ t: CGAffineTransform, evenOdd: Bool) {
    let box = p.applying(t).tightBounds
    g.clipBounds = box.isNull ? CGRect.zero : g.clipBounds.intersection(box)
    if g.clipBounds.isNull { g.clipBounds = .zero }
    withAffine(t.concatenating(flip)) { m in
      if let n = ClipNode(p.withNative { SDClipPath(g.clip?.native, $0, m, evenOdd ? 1 : 0) }) { g.clip = n }
    }
  }
  public func clip(to rect: CGRect) {
    if g.ctm.isAxisAligned || (g.ctm.a == 0 && g.ctm.d == 0) {
      let box = rect.standardized.applying(g.ctm)
      g.clipBounds = g.clipBounds.intersection(box)
      if g.clipBounds.isNull { g.clipBounds = .zero }
      let r = box.applying(flip)
      var pixels = SDRect(x: Double(r.minX), y: Double(r.minY), w: Double(r.width), h: Double(r.height))
      if rect.isNull { pixels = SDRect() }
      if let n = ClipNode(SDClipRect(g.clip?.native, &pixels)) { g.clip = n }
    } else {
      clip(one { $0.rect(rect, .identity) }, g.ctm, evenOdd: false)
    }
  }
  public func clip(to rects: [CGRect]) {
    clip(one { p in rects.forEach { p.rect($0.standardized, .identity) } }, g.ctm, evenOdd: false)
  }
  /// Images with alpha mask by their alpha; opaque ones by brightness (white shows).
  public func clip(to rect: CGRect, mask: CGImage) {
    guard let image = mask.backend() else { return }
    let box = rect.standardized.applying(g.ctm)
    g.clipBounds = g.clipBounds.intersection(box)
    if g.clipBounds.isNull { g.clipBounds = .zero }
    withAffine(placement(mask, rect)) { m in
      if let n = ClipNode(SDClipMask(g.clip?.native, image, m, mask.hasAlpha ? 0 : 1, sample(mask, rect))) { g.clip = n }
    }
  }
  public func resetClip() {
    g.clip = nil
    g.clipBounds = CGRect(x: 0, y: 0, width: width, height: height)
  }
  public var boundingBoxOfClipPath: CGRect {
    g.clipBounds.isEmpty ? .null : g.clipBounds.applying(g.ctm.inverted())
  }

  // MARK: Gradients and images

  public func drawLinearGradient(_ gradient: CGGradient, start: CGPoint, end: CGPoint, options: CGGradientDrawingOptions) {
    guard hiddenLayers == 0, g.ctm.isInvertible else { return }
    var s = state()
    let ends = [Double(start.x), Double(start.y), Double(end.x), Double(end.y)]
    withAffine(g.ctm.concatenating(flip)) {
      SDCanvasLinear(canvas, &s, $0, ends, gradient.stops, Int32(gradient.count), Int32(options.rawValue & 3))
    }
    settle()
  }
  public func drawRadialGradient(
    _ gradient: CGGradient, startCenter: CGPoint, startRadius: CGFloat, endCenter: CGPoint, endRadius: CGFloat,
    options: CGGradientDrawingOptions
  ) {
    guard hiddenLayers == 0, g.ctm.isInvertible else { return }
    var s = state()
    let circles = [startCenter.x, startCenter.y, startRadius, endCenter.x, endCenter.y, endRadius].map { Double($0) }
    withAffine(g.ctm.concatenating(flip)) {
      SDCanvasRadial(canvas, &s, $0, circles, gradient.stops, Int32(gradient.count), Int32(options.rawValue & 3))
    }
    settle()
  }

  /// Image pixels (rows downwards) to canvas pixels, for an image standing upright in `rect`.
  private func placement(_ image: CGImage, _ rect: CGRect) -> CGAffineTransform {
    let r = rect.standardized
    return CGAffineTransform(
      a: r.width / CGFloat(image.width), b: 0, c: 0, d: -r.height / CGFloat(image.height), tx: r.minX, ty: r.maxY
    ).concatenating(g.ctm).concatenating(flip)
  }
  private func sample(_ image: CGImage, _ rect: CGRect) -> Int32 {
    if g.quality == .none || !image.shouldInterpolate { return Int32(SDSampleNearest) }
    let m = placement(image, rect)
    let sx = (m.a * m.a + m.b * m.b).squareRoot(), sy = (m.c * m.c + m.d * m.d).squareRoot()
    // Filtered minification for every quality; cubic enlargement only when asked for.
    if min(sx, sy) < 0.999 || g.quality == .high { return Int32(SDSampleHigh) }
    return Int32(SDSampleLinear)
  }

  public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) {
    guard hiddenLayers == 0, !rect.isNull, rect.width != 0, rect.height != 0, let native = image.backend() else { return }
    if byTiling { return tile(image, rect) }
    var s = state()
    withAffine(placement(image, rect)) { SDCanvasImage(canvas, &s, native, $0, sample(image, rect)) }
    settle()
  }
  private func tile(_ image: CGImage, _ rect: CGRect) {
    let area = boundingBoxOfClipPath, r = rect.standardized
    guard !area.isNull, r.width > 0, r.height > 0 else { return }
    let x0 = ((area.minX - r.minX) / r.width).rounded(.down), x1 = ((area.maxX - r.minX) / r.width).rounded(.up)
    let y0 = ((area.minY - r.minY) / r.height).rounded(.down), y1 = ((area.maxY - r.minY) / r.height).rounded(.up)
    guard (x1 - x0) * (y1 - y0) < 1e6 else { return }
    for y in Int(y0)..<Int(y1) {
      for x in Int(x0)..<Int(x1) { draw(image, in: r.offsetBy(dx: CGFloat(x) * r.width, dy: CGFloat(y) * r.height)) }
    }
  }
  public func draw(_ layer: CGLayer, in rect: CGRect) {
    if let image = layer.image() { draw(image, in: rect) }
  }
  public func draw(_ layer: CGLayer, at point: CGPoint) { draw(layer, in: CGRect(origin: point, size: layer.size)) }

  // MARK: Transparency layers

  public func beginTransparencyLayer(auxiliaryInfo: CFDictionary?) { begin(nil) }
  public func beginTransparencyLayer(in rect: CGRect, auxiliaryInfo: CFDictionary?) { begin(rect) }
  private func begin(_ rect: CGRect?) {
    saveGState()
    if let rect { clip(to: rect) }
    if hiddenLayers > 0 || g.clipBounds.isEmpty { hiddenLayers += 1 } else {
      var s = state()
      let r = g.clipBounds.applying(flip)
      var bounds = SDRect(x: Double(r.minX), y: Double(r.minY), w: Double(r.width), h: Double(r.height))
      SDCanvasBeginLayer(canvas, &s, &bounds)
      layerDepth += 1
      // The group is clipped once, when it is composited.
      g.clip = nil
    }
    g.alpha = 1; g.blend = .normal; g.shadowColor = nil
  }
  public func endTransparencyLayer() {
    if hiddenLayers > 0 { hiddenLayers -= 1 } else if layerDepth > 0 {
      SDCanvasEndLayer(canvas)
      layerDepth -= 1
    } else { return }
    restoreGState()
    settle()
  }

  // MARK: Text

  public var textMatrix = CGAffineTransform.identity
  public var textPosition: CGPoint {
    get { CGPoint(x: textMatrix.tx, y: textMatrix.ty) }
    set { textMatrix.tx = newValue.x; textMatrix.ty = newValue.y }
  }
  public func setTextDrawingMode(_ mode: CGTextDrawingMode) { g.textMode = mode }
  public func setCharacterSpacing(_ spacing: CGFloat) { g.characterSpacing = spacing }
  public var textDrawingMode: CGTextDrawingMode { g.textMode }

  /// Paints outlines given in text space with the text matrix and drawing mode, leaving the current path alone.
  /// Nil colours mean the context's own. Not in Apple's API: this is how CoreText draws.
  public func showOutlines(
    _ path: CGPath, fill color: CGColor? = nil, stroke strokeColor: CGColor? = nil, mode: CGTextDrawingMode? = nil,
    strokeWidth: CGFloat? = nil
  ) {
    let mode = mode ?? g.textMode
    let p = path.content
    guard !p.isEmpty else { return }
    let t = textMatrix.concatenating(g.ctm)
    switch mode {
    case .fill, .fillStroke, .fillClip, .fillStrokeClip: fill(p, t, evenOdd: false, color: color)
    default: break
    }
    switch mode {
    case .stroke, .fillStroke, .strokeClip, .fillStrokeClip:
      stroke(p.applying(textMatrix), width: strokeWidth, color: strokeColor)
    default: break
    }
    if mode.rawValue >= CGTextDrawingMode.fillClip.rawValue { clip(p, t, evenOdd: false) }
  }
}

/// An offscreen drawing with the resolution of the context it was made for.
public final class CGLayer {
  public let context: CGContext?
  public let size: CGSize
  private var cached: CGImage?
  private var generation = -1

  public init?(_ context: CGContext, size: CGSize, auxiliaryInfo: CFDictionary?) {
    let m = context.ctm
    let sx = (m.a * m.a + m.b * m.b).squareRoot(), sy = (m.c * m.c + m.d * m.d).squareRoot()
    let w = (size.width * sx - 1e-6).rounded(.up), h = (size.height * sy - 1e-6).rounded(.up)
    guard w >= 1, h >= 1, w <= 16384, h <= 16384,
      let inner = CGContext(
        data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: .srgbSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    inner.scaleBy(x: w / size.width, y: h / size.height)
    inner.setBaseCTM(inner.ctm)
    self.context = inner
    self.size = size
  }

  func image() -> CGImage? {
    guard let context else { return nil }
    if cached == nil || generation != context.generation {
      generation = context.generation
      cached = context.makeImage()
    }
    return cached
  }
}
