@_exported import CoreGraphics
import Foundation
import IIONative

public let kCGImagePropertyPixelWidth: CFString = "PixelWidth"
public let kCGImagePropertyPixelHeight: CFString = "PixelHeight"
public let kCGImagePropertyDepth: CFString = "Depth"
public let kCGImagePropertyHasAlpha: CFString = "HasAlpha"
public let kCGImagePropertyIsIndexed: CFString = "IsIndexed"
public let kCGImagePropertyColorModel: CFString = "ColorModel"
public let kCGImagePropertyColorModelRGB: CFString = "RGB"
public let kCGImagePropertyColorModelGray: CFString = "Gray"
public let kCGImagePropertyOrientation: CFString = "Orientation"
public let kCGImagePropertyDPIWidth: CFString = "DPIWidth"
public let kCGImagePropertyDPIHeight: CFString = "DPIHeight"
public let kCGImageSourceShouldCache: CFString = "kCGImageSourceShouldCache"
public let kCGImageSourceShouldCacheImmediately: CFString = "kCGImageSourceShouldCacheImmediately"
public let kCGImageSourceShouldAllowFloat: CFString = "kCGImageSourceShouldAllowFloat"
public let kCGImageSourceTypeIdentifierHint: CFString = "kCGImageSourceTypeIdentifierHint"
public let kCGImageSourceCreateThumbnailFromImageAlways: CFString = "kCGImageSourceCreateThumbnailFromImageAlways"
public let kCGImageSourceCreateThumbnailFromImageIfAbsent: CFString = "kCGImageSourceCreateThumbnailFromImageIfAbsent"
public let kCGImageSourceCreateThumbnailWithTransform: CFString = "kCGImageSourceCreateThumbnailWithTransform"
public let kCGImageSourceThumbnailMaxPixelSize: CFString = "kCGImageSourceThumbnailMaxPixelSize"
public let kCGImageDestinationLossyCompressionQuality: CFString = "kCGImageDestinationLossyCompressionQuality"

public enum CGImageSourceStatus: Int32, Sendable {
  case statusUnexpectedEOF = -5
  case statusInvalidData, statusUnknownType, statusReadingHeader, statusIncomplete, statusComplete
}

public final class CGImageSource: @unchecked Sendable {
  private let bytes: NSData
  private let decoder: OpaquePointer?
  private let lock = NSLock()
  private var decoded = [Int: CGImage]()
  private var failed = Set<Int>()
  let type: Int32
  let count: Int

  init?(_ data: Data) {
    guard !data.isEmpty else { return nil }
    bytes = NSData(data: data)
    decoder = SDDecoderCreate(bytes.bytes, bytes.length)
    type = decoder.map { SDDecoderType($0) } ?? 0
    count = decoder.map { Int(SDDecoderCount($0)) } ?? 0
  }
  deinit { if let decoder { SDDecoderDestroy(decoder) } }

  var identifier: String? {
    switch Int(type) {
    case SDImagePNG: return "public.png"
    case SDImageJPEG: return "public.jpeg"
    case SDImageGIF: return "com.compuserve.gif"
    case SDImageBMP: return "com.microsoft.bmp"
    case SDImageTIFF: return "public.tiff"
    default: return nil
    }
  }

  func info(_ index: Int) -> SDFrameInfo? {
    lock.lock(); defer { lock.unlock() }
    var f = SDFrameInfo()
    guard let decoder, index >= 0, index < count, SDDecoderFrame(decoder, Int32(index), &f) != 0 else { return nil }
    return f
  }

  func image(_ index: Int, limit: Int? = nil, orient: Bool = false) -> CGImage? {
    guard let f = info(index), let decoder else { return nil }
    lock.lock(); defer { lock.unlock() }
    let plain = limit == nil && !orient
    if plain, let hit = decoded[index] { return hit }
    var (w, h) = (Int(f.width), Int(f.height))
    if orient, f.orientation > 4 { swap(&w, &h) }
    if let limit, max(w, h) > limit {
      let k = Double(limit) / Double(max(w, h))
      (w, h) = (max(1, Int((Double(w) * k).rounded())), max(1, Int((Double(h) * k).rounded())))
    }
    guard w <= 1 << 15, h <= 1 << 15 else { return nil }
    var pixels = Data(count: w * h * 4)
    let ok = pixels.withUnsafeMutableBytes {
      SDDecoderPixels(decoder, Int32(index), Int32(w), Int32(h), orient ? f.orientation : 1, $0.baseAddress!, Int32(w * 4))
    }
    guard ok != 0 else { failed.insert(index); return nil }
    let image = CGImage(premultipliedRGBA: pixels, width: w, height: h, opaque: f.hasAlpha == 0, utType: identifier)
    if plain { decoded[index] = image }
    return image
  }

  /// Truncated or damaged files still have a readable header, so completeness needs the pixels.
  func status(_ index: Int) -> CGImageSourceStatus {
    guard decoder != nil else { return .statusUnknownType }
    guard index >= 0, index < count else { return .statusInvalidData }
    return image(index) == nil ? .statusIncomplete : .statusComplete
  }
}

public func CGImageSourceCreateWithData(_ data: CFData, _ options: CFDictionary?) -> CGImageSource? { CGImageSource(data) }
/// The host may put another picture in the place of a file.
nonisolated(unsafe) public var hostPicture: (String) -> String? = { _ in nil }

public func CGImageSourceCreateWithURL(_ url: CFURL, _ options: CFDictionary?) -> CGImageSource? {
  if let other = hostPicture((url as URL).path) { return CGImageSourceCreateWithURL(URL(fileURLWithPath: other) as CFURL, options) }
  return (try? Data(contentsOf: url)).flatMap { CGImageSource($0) }
}
public func CGImageSourceGetCount(_ source: CGImageSource) -> Int { source.count }
public func CGImageSourceGetType(_ source: CGImageSource) -> CFString? { source.identifier }
public func CGImageSourceGetStatus(_ source: CGImageSource) -> CGImageSourceStatus { source.status(0) }
public func CGImageSourceGetStatusAtIndex(_ source: CGImageSource, _ index: Int) -> CGImageSourceStatus { source.status(index) }
public func CGImageSourceGetPrimaryImageIndex(_ source: CGImageSource) -> Int { 0 }

public func CGImageSourceCopyPropertiesAtIndex(_ source: CGImageSource, _ index: Int, _ options: CFDictionary?) -> CFDictionary? {
  guard let f = source.info(index) else { return nil }
  var p: CFDictionary = [
    kCGImagePropertyPixelWidth: Int(f.width), kCGImagePropertyPixelHeight: Int(f.height),
    kCGImagePropertyDepth: Int(f.depth),
    kCGImagePropertyColorModel: f.gray != 0 ? kCGImagePropertyColorModelGray : kCGImagePropertyColorModelRGB,
  ]
  if f.hasAlpha != 0 { p[kCGImagePropertyHasAlpha] = true }
  if f.indexed != 0 { p[kCGImagePropertyIsIndexed] = true }
  if f.orientation != 1 { p[kCGImagePropertyOrientation] = Int(f.orientation) }
  if f.dpiX > 0 { p[kCGImagePropertyDPIWidth] = f.dpiX; p[kCGImagePropertyDPIHeight] = f.dpiY }
  return p
}

public func CGImageSourceCreateImageAtIndex(_ source: CGImageSource, _ index: Int, _ options: CFDictionary?) -> CGImage? {
  source.image(index)
}
public func CGImageSourceCreateThumbnailAtIndex(_ source: CGImageSource, _ index: Int, _ options: CFDictionary?) -> CGImage? {
  // Embedded thumbnails are never used, so without one of the create options there is nothing to return.
  let on = { (k: CFString) in (options?[k] as? Bool) ?? false }
  guard on(kCGImageSourceCreateThumbnailFromImageAlways) || on(kCGImageSourceCreateThumbnailFromImageIfAbsent) else { return nil }
  let limit = options?[kCGImageSourceThumbnailMaxPixelSize]
  let size = (limit as? Int) ?? (limit as? Double).map { Int($0) } ?? (limit as? CGFloat).map { Int($0) }
  return source.image(index, limit: size ?? .max, orient: on(kCGImageSourceCreateThumbnailWithTransform))
}

/// PNG and JPEG, one image.
public final class CGImageDestination {
  enum Sink { case data(NSMutableData), url(URL) }
  let sink: Sink
  let type: Int32
  var image: CGImage?
  var quality = 0.9
  init?(_ sink: Sink, _ type: CFString) {
    switch type {
    case "public.png": self.type = Int32(SDImagePNG)
    case "public.jpeg": self.type = Int32(SDImageJPEG)
    default: return nil
    }
    self.sink = sink
  }
  func write() -> Bool {
    guard let image else { return false }
    let opaque: Bool
    switch image.alphaInfo {
    case .none, .noneSkipLast, .noneSkipFirst: opaque = true
    default: opaque = false
    }
    var length = 0
    let p = image.premultipliedRGBA().withUnsafeBytes {
      SDEncode($0.baseAddress!, Int32(image.width), Int32(image.height), Int32(image.width * 4), type, opaque ? 1 : 0, quality, &length)
    }
    guard let p else { return false }
    defer { SDEncodedFree(p) }
    switch sink {
    case .data(let d): d.append(p, length: length); return true
    case .url(let u): return (try? Data(bytes: p, count: length).write(to: u)) != nil
    }
  }
}
public func CGImageDestinationCreateWithData(
  _ data: CFMutableData, _ type: CFString, _ count: Int, _ options: CFDictionary?
) -> CGImageDestination? { CGImageDestination(.data(data), type) }
public func CGImageDestinationCreateWithURL(
  _ url: CFURL, _ type: CFString, _ count: Int, _ options: CFDictionary?
) -> CGImageDestination? { CGImageDestination(.url(url), type) }
public func CGImageDestinationAddImage(_ destination: CGImageDestination, _ image: CGImage, _ properties: CFDictionary?) {
  destination.image = image
  if let q = properties?[kCGImageDestinationLossyCompressionQuality] as? Double { destination.quality = q }
}
public func CGImageDestinationFinalize(_ destination: CGImageDestination) -> Bool { destination.write() }
