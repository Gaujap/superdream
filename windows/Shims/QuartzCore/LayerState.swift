import Foundation

public struct CALayerContentsGravity: RawRepresentable, Hashable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let center = Self(rawValue: "center")
  public static let top = Self(rawValue: "top")
  public static let bottom = Self(rawValue: "bottom")
  public static let left = Self(rawValue: "left")
  public static let right = Self(rawValue: "right")
  public static let topLeft = Self(rawValue: "topLeft")
  public static let topRight = Self(rawValue: "topRight")
  public static let bottomLeft = Self(rawValue: "bottomLeft")
  public static let bottomRight = Self(rawValue: "bottomRight")
  public static let resize = Self(rawValue: "resize")
  public static let resizeAspect = Self(rawValue: "resizeAspect")
  public static let resizeAspectFill = Self(rawValue: "resizeAspectFill")
}
public struct CALayerContentsFilter: RawRepresentable, Hashable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let nearest = Self(rawValue: "nearest")
  public static let linear = Self(rawValue: "linear")
  public static let trilinear = Self(rawValue: "trilinear")
}
public struct CALayerCornerCurve: RawRepresentable, Hashable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let circular = Self(rawValue: "circular")
  public static let continuous = Self(rawValue: "continuous")
}
public struct CALayerContentsFormat: RawRepresentable, Hashable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let RGBA8Uint = Self(rawValue: "RGBA8")
  public static let RGBA16Float = Self(rawValue: "RGBAh")
  public static let gray8Uint = Self(rawValue: "Gray8")
}
public struct CACornerMask: OptionSet, Hashable, Sendable {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let layerMinXMinYCorner = Self(rawValue: 1)
  public static let layerMaxXMinYCorner = Self(rawValue: 2)
  public static let layerMinXMaxYCorner = Self(rawValue: 4)
  public static let layerMaxXMaxYCorner = Self(rawValue: 8)
  static let all = Self(rawValue: 15)
}
public struct CAEdgeAntialiasingMask: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let layerLeftEdge = Self(rawValue: 1)
  public static let layerRightEdge = Self(rawValue: 2)
  public static let layerBottomEdge = Self(rawValue: 4)
  public static let layerTopEdge = Self(rawValue: 8)
}
public struct CAAutoresizingMask: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
}

/// Everything the renderer needs from a plain layer. Copied into each frame's render tree.
struct LayerState {
  var bounds = CGRect.zero
  var position = CGPoint.zero
  var zPosition: CGFloat = 0
  var anchorPoint = CGPoint(x: 0.5, y: 0.5)
  var anchorPointZ: CGFloat = 0
  var transform = CATransform3DIdentity
  var sublayerTransform = CATransform3DIdentity
  var isHidden = false
  var isDoubleSided = true
  var isGeometryFlipped = false
  var opacity: Float = 1
  var allowsGroupOpacity = true
  var masksToBounds = false
  var backgroundColor: CGColor?
  var cornerRadius: CGFloat = 0
  var maskedCorners = CACornerMask.all
  var cornerCurve = CALayerCornerCurve.circular
  var borderWidth: CGFloat = 0
  var borderColor: CGColor? = .black
  var shadowColor: CGColor? = .black
  var shadowOpacity: Float = 0
  var shadowOffset = CGSize(width: 0, height: -3)
  var shadowRadius: CGFloat = 3
  var shadowPath: CGPath?
  var contents: Any?
  var contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
  var contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
  var contentsGravity = CALayerContentsGravity.resize
  var contentsScale: CGFloat = 1
  var magnificationFilter = CALayerContentsFilter.linear
  var minificationFilter = CALayerContentsFilter.linear

  var anchor: CGPoint {
    CGPoint(
      x: bounds.origin.x + bounds.size.width * anchorPoint.x,
      y: bounds.origin.y + bounds.size.height * anchorPoint.y)
  }
  /// From this layer's coordinates to its parent's, without the parent's sublayer transform.
  var local: CATransform3D {
    let a = anchor
    if transform == CATransform3DIdentity {
      return CATransform3DMakeTranslation(position.x - a.x, position.y - a.y, zPosition)
    }
    let t = CATransform3DConcat(CATransform3DMakeTranslation(-a.x, -a.y, -anchorPointZ), transform)
    return CATransform3DConcat(t, CATransform3DMakeTranslation(position.x, position.y, zPosition + anchorPointZ))
  }
  /// The sublayer transform about the anchor point, or nil for the identity.
  var spread: CATransform3D? {
    guard sublayerTransform != CATransform3DIdentity else { return nil }
    let a = anchor
    let t = CATransform3DConcat(CATransform3DMakeTranslation(-a.x, -a.y, 0), sublayerTransform)
    return CATransform3DConcat(t, CATransform3DMakeTranslation(a.x, a.y, 0))
  }
}

/// A plane projection: maps (x, y, 1) columns. Layers flatten their children, so this is all a tree needs.
struct Plane: Equatable {
  // x' = (a x + c y + tx) / w and so on, with w = gx x + gy y + gw
  var a = 1.0, b = 0.0, gx = 0.0
  var c = 0.0, d = 1.0, gy = 0.0
  var tx = 0.0, ty = 0.0, gw = 1.0

  init() {}
  init(_ t: CATransform3D) {
    (a, b, gx) = (Double(t.m11), Double(t.m12), Double(t.m14))
    (c, d, gy) = (Double(t.m21), Double(t.m22), Double(t.m24))
    (tx, ty, gw) = (Double(t.m41), Double(t.m42), Double(t.m44))
  }
  init(_ t: CGAffineTransform) {
    (a, b, c, d) = (Double(t.a), Double(t.b), Double(t.c), Double(t.d))
    (tx, ty) = (Double(t.tx), Double(t.ty))
  }
  /// self first, then o.
  func then(_ o: Plane) -> Plane {
    var r = Plane()
    func row(_ x: Double, _ y: Double, _ w: Double) -> (Double, Double, Double) {
      (x * o.a + y * o.c + w * o.tx, x * o.b + y * o.d + w * o.ty, x * o.gx + y * o.gy + w * o.gw)
    }
    (r.a, r.b, r.gx) = row(a, b, gx)
    (r.c, r.d, r.gy) = row(c, d, gy)
    (r.tx, r.ty, r.gw) = row(tx, ty, gw)
    return r
  }
  var inverse: Plane? {
    let A = d * gw - gy * ty, B = -(b * gw - gx * ty), C = b * gy - gx * d
    let det = a * A + c * B + tx * C
    guard abs(det) > 1e-14, det.isFinite else { return nil }
    var r = Plane()
    let k = 1 / det
    r.a = A * k
    r.b = B * k
    r.gx = C * k
    r.c = -(c * gw - gy * tx) * k
    r.d = (a * gw - gx * tx) * k
    r.gy = -(a * gy - gx * c) * k
    r.tx = (c * ty - d * tx) * k
    r.ty = -(a * ty - b * tx) * k
    r.gw = (a * d - b * c) * k
    return r
  }
  func map(_ p: CGPoint) -> CGPoint {
    let x = Double(p.x), y = Double(p.y), w = gx * x + gy * y + gw
    let k = w != 0 ? 1 / w : 1
    return CGPoint(x: (a * x + c * y + tx) * k, y: (b * x + d * y + ty) * k)
  }
  func map(_ r: CGRect) -> CGRect {
    if isUpright {
      let p = map(r.origin), q = map(CGPoint(x: r.maxX, y: r.maxY))
      return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(q.x - p.x), height: abs(q.y - p.y))
    }
    let ps = [
      CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY),
      CGPoint(x: r.maxX, y: r.maxY),
    ].map { map($0) }
    let x0 = ps.map(\.x).min()!, x1 = ps.map(\.x).max()!, y0 = ps.map(\.y).min()!, y1 = ps.map(\.y).max()!
    return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
  var isUpright: Bool { b == 0 && c == 0 && gx == 0 && gy == 0 }
  var affine: CGAffineTransform {
    CGAffineTransform(
      a: CGFloat(a / gw), b: CGFloat(b / gw), c: CGFloat(c / gw), d: CGFloat(d / gw), tx: CGFloat(tx / gw),
      ty: CGFloat(ty / gw))
  }
  /// The larger of the two stretch factors, for choosing a raster size.
  var magnitude: Double {
    let k = gw != 0 ? 1 / abs(gw) : 1
    let p = (a * a + b * b) * k * k, q = (c * c + d * d) * k * k, r = (a * c + b * d) * k * k
    let m = (p + q) / 2, e = ((p - q) * (p - q) / 4 + r * r).squareRoot()
    return (m + e).squareRoot()
  }
}

// MARK: - Backing

/// A layer's own bitmap. Immutable once drawn. The compositor hangs its texture on it.
public final class BackingStore {
  var context: CGContext?
  public let size: CGSize
  public let scale: CGFloat
  let width, height: Int
  var texture: AnyObject?
  var shadow: Any?
  private var picture: CGImage?
  var readback: (() -> CGImage?)?

  init(context: CGContext, size: CGSize, scale: CGFloat, width: Int, height: Int) {
    (self.context, self.size, self.scale, self.width, self.height) = (context, size, scale, width, height)
  }
  var image: CGImage? {
    if picture == nil { picture = context?.makeImage() ?? readback?() }
    return picture
  }
}

/// Hands a layer its bitmap context only when something asks for it, so a `draw(_:)` that
/// paints nothing costs nothing and leaves the layer without contents.
public final class LazyLayerContext {
  let bounds: CGRect
  let scale: CGFloat
  let recycled: CGContext?
  private(set) var made: CGContext?

  init(bounds: CGRect, scale: CGFloat, recycled: CGContext?) {
    (self.bounds, self.scale, self.recycled) = (bounds, scale, recycled)
  }
  var pixels: (Int, Int) {
    // A hair of rounding error must not add a row of empty pixels.
    (max(1, Int((Double(bounds.width * scale) - 1e-3).rounded(.up))),
     max(1, Int((Double(bounds.height * scale) - 1e-3).rounded(.up))))
  }
  public var context: CGContext? {
    if let made { return made }
    let (w, h) = pixels
    guard w <= 16384, h <= 16384 else { return nil }
    let c: CGContext
    if let recycled {
      c = recycled
      c.reclaim()
      c.clear(CGRect(x: 0, y: 0, width: w, height: h))
    } else {
      guard let fresh = makeBitmapContext(w, h) else { return nil }
      c = fresh
    }
    c.saveGState()
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: scale, y: -scale)
    c.setBaseCTM(c.ctm)
    c.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
    made = c
    return c
  }
  func finish() -> BackingStore? {
    guard let made else { return nil }
    made.restoreGState()
    let (w, h) = pixels
    return BackingStore(context: made, size: bounds.size, scale: scale, width: w, height: h)
  }
}

/// Premultiplied BGRA, the layout of the GPU textures.
func makeBitmapContext(_ w: Int, _ h: Int) -> CGContext? {
  CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
}
