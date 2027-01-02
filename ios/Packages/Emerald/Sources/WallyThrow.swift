import Foundation
import simd

// One draw's unmodified Duel stance, shared by the doll, shell and trail.
// Capture owns the clock and the result. Never advance the throw on draw.
struct WallyThrow {
  static var directory: URL { RealPeople.student ?? content.appendingPathComponent("humans/wallyPitch", isDirectory: true) }
  private typealias V = SIMD3<Float>
  private struct Track: Decodable {
    let frames, run: [Float]
    let grip: [V]
  }
  #if EMERALD_PACKAGE
  private static let trackCache = GenerationValue(loadTrack)
  private static var track: Track? { trackCache.value(at: directory) }
  #else
  private static let track = loadTrack(directory)
  #endif
  private static func loadTrack(_ directory: URL) -> Track? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("grip.json")),
      let keys = try? JSONDecoder().decode(Track.self, from: data),
      keys.frames.count == 13, keys.run.count == 13, keys.grip.count == 13,
      keys.frames[1] == -25, keys.frames[7] == 3,
      zip(keys.frames, keys.frames.dropFirst()).allSatisfy(<)
    else { return nil }
    return keys
  }
  private let base: Pose
  private let keys: Track

  init?(_ stance: Pose) {
    guard stance.graphic == 135, let keys = Self.track else { return nil }
    base = stance
    self.keys = keys
  }

  // Same clamped adjacent pair as Renderer uses for actor 410. Fractional
  // phase drives *both* the root travel and the vertex-space socket.
  private func phase(_ age: Float) -> Float {
    // Stay cupped on both feet through the first visible catch frame.
    // Recover those two ticks across the steps, before the front foot plants.
    let t = age < -25 ? age : max(-25, age - 2 * (1 - smooth(age, -23, -9)))
    let times = keys.frames
    for i in 0..<(times.count - 1) where t < times[i + 1] {
      let u = max(0, (t - times[i]) / (times[i + 1] - times[i]))
      // Ease out of the gather and into the brace, keeping the release
      // interval linear all the way to the fingertips.
      if i == 1 { return 1 + u * u * (2 - u) }
      if i == 10 { return 10 + u * (1 + u * (1 - u)) }
      return Float(i) + u
    }
    return 12
  }

  private func sample(_ phase: Float) -> (actor: Pose, ball: V) {
    let i = min(11, Int(phase)), u = phase - Float(i)
    let travel = keys.run[i] + (keys.run[i + 1] - keys.run[i]) * u
    let hand = keys.grip[i] + (keys.grip[i + 1] - keys.grip[i]) * u
    let c = cos(base.yaw), s = sin(base.yaw)
    var actor = base
    actor.phase = phase
    actor.weight = 1
    actor.position += V2(s, c) * (travel * base.scale)

    // Field.metal scales, pitches about X, lifts, then rotates about Y.
    // Both meshes get the same .012 ground bias in the vertex shader.
    let p = hand * base.scale
    let y = p.y * cos(base.tilt) - p.z * sin(base.tilt)
    let z = p.y * sin(base.tilt) + p.z * cos(base.tilt)
    let point = actor.position + V2(c * p.x + s * z, c * z - s * p.x)
    return (actor, V(point.x, y + base.lift, point.y))
  }

  private func stance(_ t: Float, ready: Float, shake: Float) -> Pose {
    // The printer can take longer with no B taps. Gather once during the
    // line and wait for the cartridge to start the approach at -25.
    if t < -25 { return sample(smooth(ready, 0, keys.frames[1] - keys.frames[0])).actor }
    if t < keys.frames[11] { return sample(phase(t)).actor }
    let hope = smooth(t, keys.frames[11], keys.frames[12])
    let breath = 0.045 * (1 - cos((t - keys.frames[12]) * 0.067))
    let relax = 0.32 * smooth(t, 352, 408)
    return sample(11 + hope * (1 - breath - 0.16 * abs(shake) - relax)).actor
  }

  // Call after Capture has staged 401, including the first visible
  // TutorialWindup frame (-23). Leave the lid, flash and outcome alone.
  func stage(
    _ poses: inout [Int32: Pose], at t: Float, ready: Float, shake: Float, full: Float
  ) {
    poses[8135] = stance(t, ready: ready, shake: shake)
    guard t < 11, var shell = poses[401] else { return }
    let held = 0.54 * base.scale
    shell.scale = held + (full - held) * smooth(t, 3, 11)
    // Cock the seam, then roll it off the index finger. At t=3 the
    // angular speed is already Capture's one revolution in 35 frames.
    let back = min(1, max(0, (3 - t) / 12))
    shell.tilt -= (12 * Float.pi / 35) * back * (2 - back) * smooth(t, -28, -9)
    poses[401] = shell
  }

  func flight(_ age: Float, to hit: SIMD3<Float>) -> SIMD3<Float> {
    if age <= 3 { return sample(phase(age)).ball }
    let start = sample(7).ball
    let velocity = (start - sample(6).ball) / (keys.frames[7] - keys.frames[6])
    if age >= 38 { return hit }
    let u = (age - 3) / 35
    let delta = hit - start
    let carry = velocity * 35 - delta
    // Constant vertical acceleration set by the wrist and target height.
    // Across the ground, ease the off-axis wrist speed into the direct
    // line to the mark. No second kick sideways near the crest.
    let fall = 1 - u
    let drift = fall * fall
    return start + delta * u + V(carry.x * drift, carry.y, carry.z * drift) * (u * fall)
  }

  // Before Capture's pan and BattleLens.follow. See past the near shoulder
  // during the coil. Keep both subjects for the hands coming together,
  // then yield to Capture's close-up as the shell starts to fall.
  func compose(
    _ t: Float, _ aspect: Float, _ focus: inout SIMD3<Float>, _ angle: inout Float,
    _ slope: inout Float, _ zoom: inout Float
  ) {
    let follow = smooth(t, -14, 13)
    let watch = smooth(t, 5, 36)
    let weight = 1 - smooth(t, 69, 104)
    let start = 0.46 + 0.60 * smooth(aspect, 0.75, 1.30) + 0.51 * follow
    let lead = start + (1.84 - start) * watch
    let rise = 0.42 * smooth(t, -2, 14) - 0.31 * smooth(t, 17, 37)
    let center = V(base.position.x, base.lift + 0.87 + rise, base.position.y)
      + V(sin(base.yaw), 0, cos(base.yaw)) * lead
    focus += (center - focus) * weight
    angle += (0.42 - 0.18 * follow - 0.12 * watch - angle) * weight
    slope += (0.21 + 0.15 * watch - slope) * weight
    let size = max(1.32, 1.16 / aspect) + 0.16 * follow
    zoom += (size + (max(1.38, 1.65 / aspect) - size) * watch - zoom) * weight
  }
}
