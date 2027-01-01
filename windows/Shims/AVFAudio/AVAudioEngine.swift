// AVAudioEngine for source nodes that play through the main mixer, over WASAPI.
import WinSDK

public final class AVAudioFormat: Equatable, CustomStringConvertible, @unchecked Sendable {
  public let sampleRate: Double
  public let channelCount: AVAudioChannelCount
  /// Always deinterleaved 32-bit float.
  public var isInterleaved: Bool { false }
  public var isStandard: Bool { true }

  /// Nil for more than two channels, which need a layout on Apple platforms too.
  public init?(standardFormatWithSampleRate sampleRate: Double, channels: AVAudioChannelCount) {
    guard sampleRate > 0, (1...2).contains(channels) else { return nil }
    (self.sampleRate, channelCount) = (sampleRate, channels)
  }
  public static func == (a: AVAudioFormat, b: AVAudioFormat) -> Bool {
    a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
  }
  public var description: String { "<AVAudioFormat: \(channelCount) ch, \(Int(sampleRate)) Hz, Float32, deinterleaved>" }
}

public class AVAudioNode {
  public fileprivate(set) weak var engine: AVAudioEngine?
  fileprivate init() {}
}

/// The level is written by one thread and read by the audio thread.
public class AVAudioMixerNode: AVAudioNode {
  fileprivate let level = UnsafeMutablePointer<Float>.allocate(capacity: 1)
  public override init() {
    super.init()
    level.initialize(to: 1)
  }
  deinit { level.deallocate() }
  public var outputVolume: Float {
    get { level.pointee }
    set { level.pointee = max(0, min(1, newValue)) }
  }
}

public final class AVAudioOutputNode: AVAudioNode {
  /// Seconds from a render call to the speaker. Zero while no device is open.
  public var presentationLatency: TimeInterval { engine?.deviceStatus?.latency ?? 0 }
}

public typealias AVAudioSourceNodeRenderBlock = (
  _ isSilence: UnsafeMutablePointer<ObjCBool>, _ timestamp: UnsafePointer<AudioTimeStamp>, _ frameCount: AVAudioFrameCount,
  _ outputData: UnsafeMutablePointer<AudioBufferList>
) -> OSStatus

public final class AVAudioSourceNode: AVAudioNode {
  fileprivate let block: AVAudioSourceNodeRenderBlock
  fileprivate let format: AVAudioFormat?
  fileprivate let level = UnsafeMutablePointer<Float>.allocate(capacity: 1)

  /// The block runs on the audio thread. It must not wait or allocate.
  public init(renderBlock block: @escaping AVAudioSourceNodeRenderBlock) {
    (self.block, format) = (block, nil)
    level.initialize(to: 1)
    super.init()
  }
  public init(format: AVAudioFormat, renderBlock block: @escaping AVAudioSourceNodeRenderBlock) {
    (self.block, self.format) = (block, format)
    level.initialize(to: 1)
    super.init()
  }
  deinit { level.deallocate() }
  public var volume: Float {
    get { level.pointee }
    set { level.pointee = max(0, min(1, newValue)) }
  }
}

public struct AVAudioError: Error, CustomStringConvertible {
  public let code: Int32
  public let reason: String
  public var description: String { code == 0 ? reason : "\(reason) (0x\(String(UInt32(bitPattern: code), radix: 16)))" }
}

/// Immutable while the audio thread uses it, with all memory allocated up front.
private final class Pull {
  static let limit = 4096  // frames per call of a block, like AUAudioUnit.maximumFramesToRender
  let sources: [(block: AVAudioSourceNodeRenderBlock, level: UnsafeMutablePointer<Float>, node: AVAudioSourceNode)]
  let mixer: AVAudioMixerNode
  let channels: Int
  let list: UnsafeMutableAudioBufferListPointer
  let planes: UnsafeMutablePointer<Float>
  let stamp = UnsafeMutablePointer<AudioTimeStamp>.allocate(capacity: 1)
  let silence = UnsafeMutablePointer<ObjCBool>.allocate(capacity: 1)

  init(_ nodes: [AVAudioSourceNode], _ mixer: AVAudioMixerNode, channels: Int) {
    sources = nodes.map { ($0.block, $0.level, $0) }
    (self.mixer, self.channels) = (mixer, channels)
    list = AudioBufferList.allocate(maximumBuffers: channels)
    planes = .allocate(capacity: channels * Self.limit)
    planes.initialize(repeating: 0, count: channels * Self.limit)
    stamp.initialize(to: AudioTimeStamp())
    stamp.pointee.mRateScalar = 1
    stamp.pointee.mFlags = 3
    silence.initialize(to: false)
  }
  deinit {
    free(list.unsafeMutablePointer)
    planes.deallocate()
    stamp.deallocate()
    silence.deallocate()
  }

  func render(_ output: UnsafeMutablePointer<Float>, _ total: Int) {
    output.update(repeating: 0, count: total * channels)
    var done = 0
    while done < total {
      let count = min(Self.limit, total - done)
      var now = LARGE_INTEGER()
      QueryPerformanceCounter(&now)
      stamp.pointee.mHostTime = UInt64(now.QuadPart)
      for source in sources {
        for channel in 0..<channels {
          list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: planes + channel * Self.limit)
        }
        silence.pointee = false
        let status = source.block(silence, stamp, UInt32(count), list.unsafeMutablePointer)
        guard status == noErr, !silence.pointee.boolValue else { continue }
        let gain = source.level.pointee * mixer.level.pointee * AVAudioEngine.hostVolume
        for channel in 0..<channels {
          guard let plane = list[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
          var at = output + done * channels + channel
          for i in 0..<count {
            at.pointee += plane[i] * gain
            at += channels
          }
        }
      }
      stamp.pointee.mSampleTime += Double(count)
      done += count
    }
  }
}

/// Use from one thread, as on Apple platforms. Only source nodes connected to `mainMixerNode` are heard, and they
/// must share one sample rate, which Windows converts to the device's.
public final class AVAudioEngine {
  public let mainMixerNode = AVAudioMixerNode()
  public let outputNode = AVAudioOutputNode()
  public private(set) var attachedNodes: [AVAudioNode] = []
  private var connections: [(source: AVAudioSourceNode, format: AVAudioFormat)] = []
  private var stream: OpaquePointer?
  private var pull: Pull?

  /// The player's own level, over whatever the program asks for. Not part of Apple's interface.
  nonisolated(unsafe) public static var hostVolume: Float = 1

  public init() {
    mainMixerNode.engine = self
    outputNode.engine = self
  }
  deinit { stop() }

  /// True from start() to stop(), also while Windows has no output device.
  public var isRunning: Bool { stream != nil }
  /// What the device does. Not part of Apple's interface.
  public var deviceStatus: sd_audio_status? { stream.map { sd_audio_state($0) } }

  public func attach(_ node: AVAudioNode) {
    guard !attachedNodes.contains(where: { $0 === node }) else { return }
    node.engine = self
    attachedNodes.append(node)
  }
  public func detach(_ node: AVAudioNode) {
    disconnectNodeOutput(node)
    attachedNodes.removeAll { $0 === node }
    node.engine = nil
  }
  public func connect(_ node: AVAudioNode, to target: AVAudioNode, format: AVAudioFormat?) {
    precondition(node.engine === self && target.engine === self, "Attach the nodes to the engine before connecting them")
    if node === mainMixerNode && target === outputNode { return }  // always so
    guard let source = node as? AVAudioSourceNode, target === mainMixerNode else {
      preconditionFailure("Only connections of source nodes to the main mixer are supported")
    }
    let chosen = source.format ?? format ?? AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    connections.removeAll { $0.source === source }
    connections.append((source, chosen))
    restart()
  }
  public func disconnectNodeOutput(_ node: AVAudioNode) {
    guard connections.contains(where: { $0.source === node }) else { return }
    connections.removeAll { $0.source === node }
    restart()
  }

  public func prepare() {}
  public func start() throws {
    guard stream == nil else { return }
    guard let format = connections.first?.format else { throw AVAudioError(code: 0, reason: "No node is connected to the main mixer") }
    guard connections.allSatisfy({ $0.format == format }) else {
      throw AVAudioError(code: 0, reason: "All source nodes must have the same format")
    }
    let pull = Pull(connections.map(\.source), mainMixerNode, channels: Int(format.channelCount))
    var result: Int32 = 0
    let started = sd_audio_start(format.sampleRate, format.channelCount, { context, samples, frames in
      Unmanaged<Pull>.fromOpaque(context)._withUnsafeGuaranteedRef { $0.render(samples, Int(frames)) }
    }, Unmanaged.passUnretained(pull).toOpaque(), &result)
    guard let started else { throw AVAudioError(code: result, reason: "Windows audio is unavailable") }
    (stream, self.pull) = (started, pull)
  }
  /// Afterwards no render block runs any more.
  public func stop() {
    guard let stream else { return }
    sd_audio_stop(stream)
    (self.stream, pull) = (nil, nil)
  }
  public func pause() { stop() }
  public func reset() {}

  private func restart() {
    guard stream != nil else { return }
    stop()
    try? start()
  }
}
