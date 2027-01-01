import Metal
import Foundation
#if canImport(MetalFX) && !targetEnvironment(simulator)
  import MetalFX
#endif

/// The picture of the world before the lens. Four samples a pixel live only in
/// tile memory. The size is that of the screen. If the GPU cannot keep up it
/// drops in small steps and MetalFX restores the edges.
public final class RenderCanvas {
  public let samples: Int
  public private(set) var density = 1.0
  public private(set) var picture: MTLTexture?
  public private(set) var crisp: MTLTexture?
  public private(set) var depths: MTLTexture?, half: [MTLTexture]?  // For depth of field
  private let device: MTLDevice
  private var color: MTLTexture?, depth: MTLTexture?
  private var width = 0, height = 0
  private let lock = NSLock()
  private var wanted = 1.0, late = 0, early = 0, count = 0
  private var tiled = true, retained = false
  #if canImport(MetalFX) && !targetEnvironment(simulator)
    private var scaler: MTLFXSpatialScaler?
  #endif
  public init(_ device: MTLDevice, samples: Int? = nil) {
    self.device = device
    self.samples = samples ?? (device.supportsTextureSampleCount(4) ? 4 : 1)
    precondition(device.supportsTextureSampleCount(self.samples))
    #if targetEnvironment(simulator)
      tiled = false
    #endif
  }
  public func pass(width: Int, height: Int, deep: Bool) -> MTLRenderPassDescriptor {
    lock.lock()
    let density = wanted * RenderQuality.detail, tiled = self.tiled
    lock.unlock()
    if width != self.width || height != self.height || density != self.density || tiled == retained {
      (self.width, self.height, self.density, retained) = (width, height, density, !tiled)
      make()
    }
    let pass = MTLRenderPassDescriptor()
    let target = pass.colorAttachments[0]!
    target.texture = color ?? picture
    target.resolveTexture = color == nil ? nil : picture
    target.loadAction = .clear
    target.storeAction = color == nil ? .store : .multisampleResolve
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
    if deep && depths == nil { makeDeep() }
    if deep && samples > 1 {
      // The nearest sample, so that the smooth rim of a sharp thing stays sharp.
      pass.depthAttachment.resolveTexture = depths
      pass.depthAttachment.depthResolveFilter = .min
      pass.depthAttachment.storeAction = .multisampleResolve
    } else if deep {
      pass.depthAttachment.texture = depths
      pass.depthAttachment.storeAction = .store
    }
    return pass
  }
  private func makeDeep() {
    guard let picture else { return }
    func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture? {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
      (d.usage, d.storageMode) = ([.renderTarget, .shaderRead], .private)
      return device.makeTexture(descriptor: d)
    }
    depths = texture(.depth32Float, picture.width, picture.height)
    let parts = (0..<3).compactMap { _ in texture(.rgba16Float, (picture.width + 1) / 2, (picture.height + 1) / 2) }
    half = parts.count == 3 ? parts : nil
  }
  private func make() {
    (depths, half) = (nil, nil)
    let w = Int((Double(width) * density).rounded()), h = Int((Double(height) * density).rounded())
    func texture(_ format: MTLPixelFormat, samples: Int = 1, w: Int, h: Int, mips: Bool = false) -> MTLTexture? {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: mips)
      d.usage = samples > 1 || format == .depth32Float ? .renderTarget : [.renderTarget, .shaderRead]
      d.storageMode = .private
      if samples > 1 { (d.textureType, d.sampleCount) = (.type2DMultisample, samples) }
      if d.usage == .renderTarget && !retained { d.storageMode = .memoryless }
      return device.makeTexture(descriptor: d)
    }
    picture = texture(.bgra8Unorm_srgb, w: w, h: h, mips: true)
    color = samples > 1 ? texture(.bgra8Unorm_srgb, samples: samples, w: w, h: h) : nil
    depth = texture(.depth32Float, samples: samples, w: w, h: h)
    crisp = picture
    #if canImport(MetalFX) && !targetEnvironment(simulator)
      scaler = nil
      if density < 1, MTLFXSpatialScalerDescriptor.supportsDevice(device) {
        let d = MTLFXSpatialScalerDescriptor()
        (d.inputWidth, d.inputHeight, d.outputWidth, d.outputHeight) = (w, h, width, height)
        d.colorTextureFormat = .bgra8Unorm_srgb
        d.outputTextureFormat = .bgra8Unorm_srgb
        d.colorProcessingMode = .perceptual
        if let scaler = d.makeSpatialScaler(device: device),
          let large = texture(.bgra8Unorm_srgb, w: width, h: height)
        {
          self.scaler = scaler
          scaler.colorTexture = picture
          scaler.outputTexture = large
          crisp = large
        }
      }
    #endif
  }
  public func enlarge(_ buffer: MTLCommandBuffer) {
    #if canImport(MetalFX) && !targetEnvironment(simulator)
      scaler?.encode(commandBuffer: buffer)
    #endif
  }
  /// The least share of the screen's pixels each way.
  private static let floor = 0.7
  private var ended = 0.0, span = 0.0, busy = 0.0, patience = 600, since = Int.max
  /// Runs on a Metal thread. A twentieth of the density goes after one second below 55 pictures,
  /// or two below 58.5, with the GPU at work. The time of one picture on the GPU overlaps with
  /// the next and says little while the phone is cool, as it then lowers its clock. On a hot one it
  /// runs into the limit before pictures are lost, so there two such seconds are enough. Ten good
  /// seconds give a step back, or more after a vain try, but not while hot. A bad one takes two.
  func report(_ buffer: MTLCommandBuffer) {
    #if targetEnvironment(macCatalyst)
      if buffer.error == nil { return }
    #endif
    lock.lock()
    defer { lock.unlock() }
    if let error = buffer.error as NSError? {
      // Too much geometry for one tile pass. Keep the samples in memory instead.
      if error.code == Int(MTLCommandBufferError.memoryless.rawValue) { tiled = false }
      return
    }
    let gap = buffer.gpuEndTime - ended
    ended = buffer.gpuEndTime
    guard gap > 0, gap < 0.1 else { return }  // The app was away, or a map was being loaded
    count += 1
    (span, busy) = (span + gap, busy + buffer.gpuEndTime - buffer.gpuStartTime)
    if since < Int.max { since += 1 }
    guard count >= 60 else { return }
    let mean = span / 60, work = busy / 60
    let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    if work > 0.013 && mean > 0.0171 || hot && work > 0.0162 {
      (late, early) = (late + (mean > 0.0182 ? 2 : 1), max(0, early - 120))
      if late > 1, wanted > Self.floor {
        if since < 300 { patience = min(7200, patience * 2) }
        (wanted, since, late) = (max(Self.floor, wanted - 0.05), Int.max, 0)
      }
    } else { (late, early) = (0, early + 60) }
    (count, span, busy) = (0, 0, 0)
    if early >= patience, wanted < 1, !hot { (wanted, early, since) = (min(1, wanted + 0.05), 0, 0) }
  }
}
