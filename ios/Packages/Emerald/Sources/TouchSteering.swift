import simd

// The floating stick on top of the free walk. A nudge only turns, a release
// brings the traveller to rest in the middle of a tile, and the cartridge
// then faces the way the picture does. Every step is still a normal key.
struct TouchSteering {
  // Stick lengths. Below `turn` the traveller looks without walking.
  static let live: Float = 0.13, turn: Float = 0.2

  var enabled = false
  var rest: V2?
  fileprivate(set) var settling = false
  fileprivate var heading = V2.zero
  fileprivate var held = 0, idle = 0, waiting = 0, stuck = 0
  fileprivate var last = V2.zero

  // Ask for the next step as soon as releasing the stick would finish it.
  // That gives a held direction a head start without committing an extra tile.
  func destination(from position: V2) -> V2? {
    guard enabled, !settling else { return FreeWalk.goal(self) }
    return position + heading * 0.24
  }

  fileprivate mutating func reach(for point: V2, from position: V2) -> V2 {
    let d = point - position
    let far = simd_length(d)
    guard far > 0.004 else { return point }
    return position + d * (min(far, max(0.022, min(0.095, far * 0.24))) / far)
  }
}

extension Follow {
  mutating func steer(_ pad: Pad, from hero: FieldActor, running: Bool) {
    walking = 0
    touch.settling = false
    let r = simd_length(pad.stick)
    let taps = r > TouchSteering.live && pad.keys & 2 != 0 ? pad.taps & ~2 : pad.taps
    if taps != 0 { pending = taps }
    if taps & 1 != 0 { FreeWalk.aim(&self, from: hero) }
    guard r > TouchSteering.live, pending == 0 else {
      touch.held = 0
      return settle()
    }
    let d = pad.stick / r
    let old = face
    aim(d)
    FreeWalk.look(d, self)
    touch.held = touch.held > 0 ? touch.held + 1 : old == face ? 6 : 1
    // Give a flick five frames to be only a turn, as on the cartridge.
    guard r >= TouchSteering.turn, touch.held > 5 || FreeWalk.quick(r) else {
      touch.heading = .zero
      portal = nil
      return settle()
    }
    touch.rest = nil
    touch.heading = d
    stride(d, r, from: hero, sprint: running && pad.keys & 2 != 0)
  }

  // Keep the current facing until the other axis clearly wins.
  private mutating func aim(_ d: V2) {
    let across = face > 2
    let sideways = abs(d.x) > abs(d.y) * (across ? 0.8 : 1.25)
    face = sideways ? (d.x > 0 ? 4 : 3) : (d.y > 0 ? 1 : 2)
  }

  private mutating func settle() {
    guard portal == nil else { return }
    touch.settling = true
    if touch.rest == nil {
      touch.rest = FreeWalk.tile(self) ?? haven()
      touch.waiting = 0
    }
    if let rest = touch.rest { position = FreeWalk.on ? FreeWalk.coast(self, rest) : touch.reach(for: rest, from: position) }
    if pending == 0 { touch.heading = .zero }
  }

  // A stride already under way finishes forward. Never slide back a step.
  private func haven() -> V2 {
    let lead = position + touch.heading * 0.24
    for point in [lead, position] {
      let tile = V2(point.x.rounded(), point.y.rounded())
      if !solid(Int(tile.x), Int(tile.y)),
        !others.contains(where: { Float($0.tx) == tile.x && Float($0.tz) == tile.y }),
        !doors.contains(tile)
      { return tile }
    }
    return position
  }

  // After the route has caught up. The tile the cartridge stands on is the
  // only honest resting place, for instance below a bridge or at a shore.
  mutating func turn(_ a: FieldActor) -> Int32 {
    guard touch.enabled, touch.settling else {
      touch.idle = 0
      return 0
    }
    let tile = V2(Float(a.tx), Float(a.tz))
    if touch.rest != tile {
      touch.waiting += 1
      if touch.waiting > 3 { touch.rest = tile }
    }
    let busy = (8...11).contains(a.action) || (33...36).contains(a.action)
    guard a.face != face, (1...4).contains(face), !busy else {
      touch.idle = 0
      return 0
    }
    touch.idle += 1
    guard touch.idle > 1 else { return 0 }
    touch.idle = 0
    return directions[Int(face - 1)].1
  }

  // The map can promise a tile the cartridge refuses, such as another level of
  // a bridge. Give way to where the traveller really stands.
  mutating func recover(_ a: FieldActor) {
    let tile = V2(Float(a.tx), Float(a.tz))
    let moving = tile != touch.last || a.phase < 1
    touch.stuck = touch.settling && !moving && touch.rest != tile ? touch.stuck + 1 : 0
    touch.last = tile
    if touch.stuck > 16 { touch.rest = tile; touch.stuck = 0 }
  }

  // Ledges, mats and boulders look like walls to the free walk.
  func passage(_ a: FieldActor) -> Int32? {
    guard touch.enabled, walking != 0, pending == 0, portal == nil, a.phase >= 1,
      simd_distance(position, V2(a.x, a.z)) < 0.8
    else { return nil }
    let axis = V2(directions[Int(face - 1)].0)
    let offset = position - V2(a.x, a.z)
    let along = simd_dot(offset, axis)
    let aside = simd_length(offset - axis * along)
    guard simd_dot(touch.heading, axis) > 0.8, along > 0.12, along < 0.62, aside < 0.42,
      touchPassage(face)
    else { return nil }
    return walking
  }

  // Act from the tile under the traveller's feet.
  mutating func interact(_ target: TouchTarget, from tile: V2) {
    if (1...4).contains(target.face) { face = target.face }
    touch.rest = tile
    touch.waiting = 0
    touch.heading = .zero
    if target.kind == TouchEnter {
      position = V2(Float(target.x), Float(target.z) + 0.73)
      portal = V2(Float(target.x), Float(target.z) + 1)
    } else {
      portal = nil
      pending = target.key
    }
  }
}

extension Pose {
  // Sliding into place must not swing the body towards the slide.
  mutating func settle(from old: Float, facing: Int32) {
    let turn = Self.angle(facing) - old
    yaw = old + atan2(sin(turn), cos(turn)) * 0.3
  }
}
