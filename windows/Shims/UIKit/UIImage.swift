import Foundation
import ImageIO

open class UIImage: NSObject, @unchecked Sendable {
  public enum Orientation: Int, Sendable { case up, down, left, right, upMirrored, downMirrored, leftMirrored, rightMirrored }
  public enum RenderingMode: Int, Sendable { case automatic, alwaysOriginal, alwaysTemplate }
  public enum ResizingMode: Int, Sendable { case tile, stretch }
  public enum SymbolScale: Int, Sendable { case `default` = -1, unspecified = 0, small, medium, large }
  public enum SymbolWeight: Int, Sendable {
    case unspecified, ultraLight, thin, light, regular, medium, semibold, bold, heavy, black
    var font: UIFont.Weight { [.regular, .ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black][rawValue] }
  }
  open class Configuration: NSObject, @unchecked Sendable {}
  public final class SymbolConfiguration: Configuration, @unchecked Sendable {
    var size: CGFloat?, weight: UIFont.Weight?, scale: SymbolScale?
    init(_ s: CGFloat?, _ w: UIFont.Weight?, _ k: SymbolScale?) { (size, weight, scale) = (s, w, k) }
    public convenience init(pointSize: CGFloat) { self.init(pointSize, nil, nil) }
    public convenience init(pointSize: CGFloat, weight: SymbolWeight) { self.init(pointSize, weight.font, nil) }
    public convenience init(pointSize: CGFloat, weight: SymbolWeight, scale: SymbolScale) { self.init(pointSize, weight.font, scale) }
    public convenience init(weight: SymbolWeight) { self.init(nil, weight.font, nil) }
    public convenience init(scale: SymbolScale) { self.init(nil, nil, scale) }
    public convenience init(font: UIFont) { self.init(font.pointSize, nil, nil) }
    public convenience init(textStyle: UIFont.TextStyle) { self.init(UIFont.preferredFont(forTextStyle: textStyle).pointSize, nil, nil) }
    public func applying(_ o: Configuration) -> Self {
      guard let o = o as? SymbolConfiguration else { return self }
      return SymbolConfiguration(o.size ?? size, o.weight ?? weight, o.scale ?? scale) as! Self
    }
  }
  struct Symbol {
    let name: String, steps: [Symbols.Step], size: CGFloat, weight: UIFont.Weight, configuration: SymbolConfiguration
    var unit: CGFloat { size * 1.22 / 24 }
  }

  private let bitmap: CGImage?
  let symbol: Symbol?
  public let scale: CGFloat
  public let size: CGSize
  public let imageOrientation: Orientation
  public private(set) var renderingMode = RenderingMode.automatic
  public private(set) var capInsets = UIEdgeInsets.zero
  public private(set) var resizingMode = ResizingMode.tile
  public private(set) var alignmentRectInsets = UIEdgeInsets.zero
  private var tint: UIColor?
  private let lock = NSLock()
  private var made = [CGColor: CGImage]()

  private init(_ b: CGImage?, _ s: Symbol?, _ scale: CGFloat, _ o: Orientation) {
    (bitmap, symbol, self.scale, imageOrientation) = (b, s, scale, o)
    if let s {
      let box = Symbols.box(s.steps, s.weight)
      size = CGSize(width: (box.width * s.unit * scale).rounded(.up) / scale, height: (box.height * s.unit * scale).rounded(.up) / scale)
    } else if let b {
      let w = CGFloat(b.width) / scale, h = CGFloat(b.height) / scale
      size = [.left, .right, .leftMirrored, .rightMirrored].contains(o) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    } else {
      size = .zero
    }
  }
  private convenience init(copy o: UIImage) {
    self.init(o.bitmap, o.symbol, o.scale, o.imageOrientation)
    (renderingMode, capInsets, resizingMode, tint) = (o.renderingMode, o.capInsets, o.resizingMode, o.tint)
  }
  public override convenience init() { self.init(nil, nil, 1, .up) }
  public convenience init(cgImage: CGImage) { self.init(cgImage, nil, 1, .up) }
  public convenience init(cgImage: CGImage, scale: CGFloat, orientation: Orientation) { self.init(cgImage, nil, max(0.01, scale), orientation) }
  public convenience init?(data: Data) { self.init(data: data, scale: 1) }
  public convenience init?(data: Data, scale: CGFloat) {
    guard let s = CGImageSourceCreateWithData(data as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    self.init(i, nil, scale, .up)
  }
  public convenience init?(contentsOfFile file: String) {
    let path = hostPicture(file) ?? file
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    self.init(data: d, scale: path.contains("@3x.") ? 3 : path.contains("@2x.") ? 2 : 1)
  }
  /// Looks beside the executable. There are no asset catalogues on Windows.
  public convenience init?(named name: String) {
    let at = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0 }
    for dir in at { for end in ["", ".png", "@2x.png", ".jpg"] {
      let p = dir.appendingPathComponent(name + end).path
      if !p.hasSuffix("/"), FileManager.default.fileExists(atPath: p), let d = try? Data(contentsOf: URL(fileURLWithPath: p)) {
        self.init(data: d, scale: end.hasPrefix("@2x") ? 2 : 1)
        return
      }
    } }
    return nil
  }
  public convenience init?(systemName name: String) { self.init(systemName: name, withConfiguration: nil) }
  public convenience init?(systemName name: String, withConfiguration c: Configuration?) {
    guard let steps = Symbols.steps(name) else {
      NSLog("UIImage: there is no drawing for the system symbol %@", name)
      return nil
    }
    let s = c as? SymbolConfiguration ?? SymbolConfiguration(nil, nil, nil)
    let k: CGFloat = s.scale == .small ? 0.8 : s.scale == .large ? 1.27 : 1
    self.init(nil, Symbol(name: name, steps: steps, size: (s.size ?? 17) * k, weight: s.weight ?? .regular, configuration: s), ScreenInfo.scale, .up)
  }

  public var isSymbolImage: Bool { symbol != nil }
  public var configuration: Configuration? { symbol?.configuration }
  /// A symbol is drawn in black, or in the colour it was given.
  open var cgImage: CGImage? { bitmap ?? drawn(tint?.cgColor ?? .black) }
  var isTemplate: Bool { renderingMode == .alwaysTemplate || renderingMode == .automatic && symbol != nil }

  public func withRenderingMode(_ m: RenderingMode) -> UIImage { let c = UIImage(copy: self); c.renderingMode = m; return c }
  public func withTintColor(_ color: UIColor) -> UIImage { withTintColor(color, renderingMode: isTemplate ? .alwaysTemplate : .alwaysOriginal) }
  public func withTintColor(_ color: UIColor, renderingMode m: RenderingMode) -> UIImage {
    let c = UIImage(copy: self)
    (c.tint, c.renderingMode) = (color, m)
    return c
  }
  public func withConfiguration(_ c: Configuration) -> UIImage { applyingSymbolConfiguration(c as? SymbolConfiguration) ?? self }
  public func applyingSymbolConfiguration(_ c: SymbolConfiguration?) -> UIImage? {
    guard let symbol, let c, let n = UIImage(systemName: symbol.name, withConfiguration: symbol.configuration.applying(c)) else { return self }
    (n.tint, n.renderingMode) = (tint, renderingMode)
    return n
  }
  public func resizableImage(withCapInsets i: UIEdgeInsets) -> UIImage { resizableImage(withCapInsets: i, resizingMode: .tile) }
  public func resizableImage(withCapInsets i: UIEdgeInsets, resizingMode m: ResizingMode) -> UIImage {
    let c = UIImage(copy: self)
    (c.capInsets, c.resizingMode) = (i, m)
    return c
  }
  public func stretchableImage(withLeftCapWidth l: Int, topCapHeight t: Int) -> UIImage {
    resizableImage(withCapInsets: UIEdgeInsets(top: CGFloat(t), left: CGFloat(l), bottom: size.height - CGFloat(t) - 1, right: size.width - CGFloat(l) - 1))
  }
  public func preparingForDisplay() -> UIImage? { self }
  public func imageFlippedForRightToLeftLayoutDirection() -> UIImage { self }
  public func withHorizontallyFlippedOrientation() -> UIImage {
    bitmap.map { UIImage($0, nil, scale, [.upMirrored, .downMirrored, .leftMirrored, .rightMirrored, .up, .down, .left, .right][imageOrientation.rawValue]) } ?? self
  }

  /// The upright picture in one colour, or as it is.
  func shown(tint colour: CGColor?) -> CGImage? {
    let c = tint?.cgColor ?? colour
    if symbol != nil { return drawn(c ?? .black) }
    guard isTemplate || tint != nil, let c else { return upright }
    return drawn(c)
  }
  private var upright: CGImage? { imageOrientation == .up ? bitmap : drawn(nil) }
  private static let plain = CGColor(gray: -1, alpha: 0)

  private func drawn(_ colour: CGColor?) -> CGImage? {
    lock.lock()
    defer { lock.unlock() }
    let key = colour ?? Self.plain
    if let i = made[key] { return i }
    guard let c = makeDrawingContext(CGRect(origin: .zero, size: size), scale, opaque: false) else { return nil }
    if let symbol {
      let box = Symbols.box(symbol.steps, symbol.weight)
      c.scaleBy(x: symbol.unit, y: symbol.unit)
      c.translateBy(x: -box.minX, y: 0)
      if let colour, colour.alpha < 1 { c.setAlpha(colour.alpha) }
      Symbols.draw(symbol.steps, symbol.weight, colour ?? .black, in: c)
    } else if let bitmap {
      paint(bitmap, CGRect(origin: .zero, size: size), c)
      if let colour {
        c.setBlendMode(.sourceIn)
        c.setFillColor(colour)
        c.fill(CGRect(origin: .zero, size: size))
      }
    }
    let i = c.makeImage()
    if made.count > 8 { made = [:] }
    made[key] = i
    return i
  }
  /// Draws the bitmap the way it was stored, turned upright.
  private func paint(_ b: CGImage, _ r: CGRect, _ c: CGContext) {
    c.saveGState()
    c.translateBy(x: r.midX, y: r.midY)
    var w = r.width, h = r.height
    switch imageOrientation {
    case .down, .downMirrored: c.rotate(by: .pi)
    case .left, .leftMirrored: c.rotate(by: -.pi / 2); swap(&w, &h)
    case .right, .rightMirrored: c.rotate(by: .pi / 2); swap(&w, &h)
    default: break
    }
    if imageOrientation.rawValue >= 4 { c.scaleBy(x: -1, y: 1) }
    c.scaleBy(x: 1, y: -1)
    c.draw(b, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    c.restoreGState()
  }

  open func draw(at p: CGPoint) { draw(in: CGRect(origin: p, size: size)) }
  open func draw(at p: CGPoint, blendMode: CGBlendMode, alpha: CGFloat) { draw(in: CGRect(origin: p, size: size), blendMode: blendMode, alpha: alpha) }
  open func draw(in r: CGRect) { draw(in: r, blendMode: .normal, alpha: 1) }
  open func draw(in r: CGRect, blendMode: CGBlendMode, alpha: CGFloat) {
    guard let c = UIGraphicsGetCurrentContext(), r.width > 0, r.height > 0, size.width > 0, size.height > 0 else { return }
    c.saveGState()
    if blendMode != .normal { c.setBlendMode(blendMode) }
    if alpha != 1 { c.setAlpha(alpha) }
    if let symbol {
      let box = Symbols.box(symbol.steps, symbol.weight)
      c.translateBy(x: r.minX, y: r.minY)
      c.scaleBy(x: r.width / box.width, y: r.height / box.height)
      c.translateBy(x: -box.minX, y: 0)
      Symbols.draw(symbol.steps, symbol.weight, tint?.cgColor ?? .black, in: c)
    } else if let i = shown(tint: nil) {
      for (from, to) in pieces(r) {
        let px = CGRect(x: from.minX * scale, y: from.minY * scale, width: from.width * scale, height: from.height * scale)
        guard let part = from.size == size ? i : i.cropping(to: px) else { continue }
        c.saveGState()
        c.translateBy(x: to.minX, y: to.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(part, in: CGRect(origin: .zero, size: to.size))
        c.restoreGState()
      }
    }
    c.restoreGState()
  }
  /// The nine parts of a picture with caps.
  private func pieces(_ r: CGRect) -> [(CGRect, CGRect)] {
    guard capInsets != .zero, r.size != size else { return [(CGRect(origin: .zero, size: size), r)] }
    let i = capInsets
    func cut(_ a: CGFloat, _ b: CGFloat, _ from: CGFloat, _ lo: CGFloat, _ to: CGFloat) -> [(CGFloat, CGFloat, CGFloat, CGFloat)] {
      let k = a + b > to ? to / (a + b) : 1
      return [(0, a, lo, a * k), (a, from - a - b, lo + a * k, to - (a + b) * k), (from - b, b, lo + to - b * k, b * k)].filter { $0.1 > 0 && $0.3 > 0 }
    }
    return cut(i.top, i.bottom, size.height, r.minY, r.height).flatMap { y in
      cut(i.left, i.right, size.width, r.minX, r.width).map { x in
        (CGRect(x: x.0, y: y.0, width: x.1, height: y.1), CGRect(x: x.2, y: y.2, width: x.3, height: y.3))
      }
    }
  }
  public func pngData() -> Data? { encoded("public.png", nil) }
  public func jpegData(compressionQuality q: CGFloat) -> Data? { encoded("public.jpeg", [kCGImageDestinationLossyCompressionQuality: q]) }
  private func encoded(_ type: String, _ options: [String: Any]?) -> Data? {
    guard let i = upright ?? cgImage else { return nil }
    let d = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(d, type, 1, nil) else { return nil }
    CGImageDestinationAddImage(out, i, options as CFDictionary?)
    return CGImageDestinationFinalize(out) ? d as Data : nil
  }
}

@preconcurrency @MainActor open class UIImageView: UIView {
  open var image: UIImage? { didSet { if image !== oldValue { changed() } } }
  open var highlightedImage: UIImage? { didSet { if isHighlighted { changed() } } }
  open var isHighlighted = false { didSet { if isHighlighted != oldValue, highlightedImage != nil { changed() } } }
  public var preferredSymbolConfiguration: UIImage.SymbolConfiguration? { didSet { changed() } }
  public var animationImages: [UIImage]?
  public var animationDuration: TimeInterval = 0
  private var timer: FrameTicker.Token?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
  }
  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    isUserInteractionEnabled = false
  }
  public convenience init(image: UIImage?) {
    self.init(frame: CGRect(origin: .zero, size: image?.size ?? .zero))
    self.image = image
    changed()
  }
  public convenience init(image: UIImage?, highlightedImage: UIImage?) {
    self.init(image: image)
    self.highlightedImage = highlightedImage
  }
  private var current: UIImage? {
    let i = isHighlighted ? highlightedImage ?? image : image
    guard let p = preferredSymbolConfiguration, let i, let s = i.symbol else { return i }
    // The image's own settings win over the view's.
    return UIImage(systemName: s.name, withConfiguration: p.applying(s.configuration)) ?? i
  }
  private func changed() {
    let i = current
    layer.contents = i?.shown(tint: i?.isTemplate == true ? tintColor.cgColor : nil)
    refit()
    invalidateIntrinsicContentSize()
  }
  /// The contents have their own scale, which says how large they are when they are not stretched.
  private func refit() {
    guard let i = current else { return }
    layer.contentsScale = i.scale
    let c = i.capInsets, s = i.size
    if c == .zero || s.width <= 0 || s.height <= 0 {
      layer.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
    } else {
      layer.contentsCenter = CGRect(
        x: c.left / s.width, y: c.top / s.height, width: max(0, s.width - c.left - c.right) / s.width, height: max(0, s.height - c.top - c.bottom) / s.height)
    }
  }
  open override var contentScaleFactor: CGFloat { get { layer.contentsScale } set { refit() } }
  open override func tintColorDidChange() {
    super.tintColorDidChange()
    if current?.isTemplate == true { changed() }
  }
  override func traitsChanged(_ old: UITraitCollection) {
    super.traitsChanged(old)
    changed()
  }
  override func adoptScale(_ s: CGFloat) {
    if image?.scale != s, let i = image?.symbol, let sharp = UIImage(systemName: i.name, withConfiguration: i.configuration) { image = sharp.carrying(image!) }
    for v in subviews { v.adoptScale(s) }
  }
  open override var intrinsicContentSize: CGSize { current?.size ?? CGSize(width: -1, height: -1) }
  open override func sizeThatFits(_ size: CGSize) -> CGSize { current?.size ?? .zero }

  public var isAnimating: Bool { timer != nil }
  public func startAnimating() {
    guard let all = animationImages, !all.isEmpty, timer == nil else { return }
    let length = animationDuration > 0 ? animationDuration : Double(all.count) / 30, start = CACurrentMediaTime()
    timer = FrameTicker.add { [weak self] now in
      self?.layer.contents = all[Int((now - start) / length * Double(all.count)) % all.count].shown(tint: nil)
    }
  }
  public func stopAnimating() {
    timer = nil
    changed()
  }
}
extension UIImage {
  func carrying(_ o: UIImage) -> UIImage {
    let c = withRenderingMode(o.renderingMode)
    c.tint = o.tint
    return c
  }
}
