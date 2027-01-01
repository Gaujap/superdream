import MetalVK

// Additions for the Windows host and for tests. None of these exist on Apple's platforms.

public enum MetalPresentMode: Int32, Sendable { case fifo, mailbox, immediate }

/// Opens a swapchain on a window. False, with the reason in the log, if the card cannot draw there.
@discardableResult
public func metalAttachWindow(hinstance: UnsafeMutableRawPointer, hwnd: UnsafeMutableRawPointer, width: Int, height: Int) -> Bool {
  var done = false
  let reason = text { done = mvk_attach_window(hinstance, hwnd, Int32(clamping: width), Int32(clamping: height), $0, $1) != 0 }
  if !done { NSLog("Metal: %@", reason) }
  return done
}
/// Call this before the window is destroyed.
public func metalDetachWindow() { mvk_detach_window() }
public func metalResizeWindow(width: Int, height: Int) { mvk_resize_window(Int32(clamping: width), Int32(clamping: height)) }
/// FIFO waits for the display and never tears. Mailbox does not wait.
public func metalSetPresentMode(_ mode: MetalPresentMode) { mvk_set_present_mode(mode.rawValue) }

/// Shows a texture in the window, after all work committed so far. Its bytes are taken to be coded for an
/// sRGB screen, whatever the format says, except that float formats are linear. Another size is scaled.
/// In FIFO mode this waits for the display. False if the window is minimised or not attached.
@discardableResult
public func metalPresent(_ texture: MTLTexture) -> Bool { mvk_present(raw(texture)) != 0 }

/// Errors reported by the validation layer so far. It runs with SD_VALIDATE=1, or =sync for hazards as well.
public var metalValidationErrorCount: Int { Int(mvk_validation_errors()) }
/// The clock of gpuStartTime and gpuEndTime: seconds of QueryPerformanceCounter.
public func metalCurrentTime() -> Double { mvk_now() }
public func metalWaitUntilIdle() { mvk_wait_idle() }
public func metalSavePipelineCache() { mvk_save_pipeline_cache() }
/// Fills the smaller levels from the first. Takes effect in order with replace(region:), before the next commit.
/// The driver reset the graphics card. Nothing that this process draws will appear again.
public func metalLost() -> Bool { mvk_lost() != 0 }
public func metalMakeMipmaps(_ texture: MTLTexture) { mvk_texture_make_mipmaps(raw(texture)) }

/// A decoded picture: rows from the top, one byte a channel, alpha not multiplied.
public struct MetalImage {
  public let width, height, channels: Int, bytes: Data
  public init?(path: String) { self.init { mvk_image_decode(path, nil, 0, $0, $1, $2) } }
  public init?(data: Data) { self.init { w, h, c in data.withUnsafeBytes { mvk_image_decode(nil, $0.baseAddress, $0.count, w, h, c) } } }
  private init?(_ decode: (UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<UInt8>?) {
    var w: Int32 = 0, h: Int32 = 0, c: Int32 = 0
    guard let p = decode(&w, &h, &c) else { return nil }
    (width, height, channels) = (Int(w), Int(h), Int(c))
    bytes = Data(bytesNoCopy: p, count: width * height * channels, deallocator: .custom { p, _ in mvk_free(p) })
  }
}

/// Writes one level of a texture as a PNG, after all work committed so far. Linear float colour is coded as sRGB,
/// depth becomes grey. Alpha is dropped unless asked for.
@discardableResult
public func metalSavePNG(_ texture: MTLTexture, to path: String, level: Int = 0, slice: Int = 0, alpha: Bool = false) -> Bool {
  let w = max(1, texture.width >> level), h = max(1, texture.height >> level)
  let size: Int
  switch texture.pixelFormat {
  case .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .depth32Float, .r32Float: size = 4
  case .rgba16Float: size = 8
  case .rgba32Float: size = 16
  case .r8Unorm: size = 1
  case .depth16Unorm: size = 2
  default: return false
  }
  var source = [UInt8](repeating: 0, count: w * h * size), out = [UInt8](repeating: 255, count: w * h * 4)
  source.withUnsafeMutableBytes {
    texture.getBytes($0.baseAddress!, bytesPerRow: w * size, bytesPerImage: w * h * size, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level, slice: slice)
  }
  func coded(_ v: Float) -> UInt8 {
    let v = min(1, max(0, v.isNaN ? 0 : v))
    return UInt8((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255 + 0.5)
  }
  func plain(_ v: Float) -> UInt8 { UInt8(min(1, max(0, v.isNaN ? 0 : v)) * 255 + 0.5) }
  source.withUnsafeBytes { s in
    for i in 0..<w * h {
      let p = (b: i * 4, g: i * 4 + 1, r: i * 4 + 2, a: i * 4 + 3)
      switch texture.pixelFormat {
      case .bgra8Unorm, .bgra8Unorm_srgb: (out[p.b], out[p.g], out[p.r], out[p.a]) = (s[i * 4], s[i * 4 + 1], s[i * 4 + 2], s[i * 4 + 3])
      case .rgba8Unorm, .rgba8Unorm_srgb: (out[p.r], out[p.g], out[p.b], out[p.a]) = (s[i * 4], s[i * 4 + 1], s[i * 4 + 2], s[i * 4 + 3])
      case .rgba16Float:
        let c = s.load(fromByteOffset: i * 8, as: SIMD4<UInt16>.self)
        (out[p.r], out[p.g], out[p.b], out[p.a]) = (coded(half(c.x)), coded(half(c.y)), coded(half(c.z)), plain(half(c.w)))
      case .rgba32Float:
        let c = s.load(fromByteOffset: i * 16, as: SIMD4<Float>.self)
        (out[p.r], out[p.g], out[p.b], out[p.a]) = (coded(c.x), coded(c.y), coded(c.z), plain(c.w))
      default:
        let v = size == 1 ? s[i] : size == 2 ? UInt8(s.load(fromByteOffset: i * 2, as: UInt16.self) >> 8) : plain(s.load(fromByteOffset: i * 4, as: Float.self))
        (out[p.b], out[p.g], out[p.r]) = (v, v, v)
      }
      if !alpha { out[p.a] = 255 }
    }
  }
  return mvk_png_write(path, Int32(w), Int32(h), out, w * 4) != 0
}
private func half(_ bits: UInt16) -> Float {
  let sign: Float = bits >> 15 == 0 ? 1 : -1, exponent = Int(bits >> 10 & 31), fraction = Float(bits & 1023)
  if exponent == 0 { return sign * fraction * 0x1p-24 }
  if exponent == 31 { return fraction == 0 ? sign * .infinity : .nan }
  return sign * (1 + fraction / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
}
