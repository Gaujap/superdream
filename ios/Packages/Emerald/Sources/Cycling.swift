import simd

extension FieldActor {
  var cycling: Bool {
    switch graphic {
    case 1, 63, 90, 91, 101, 102, 106, 107: return true
    default: return false
    }
  }
}

struct Cycling {
  var costume: Int32?
  var mount: Float = 0
  var crank: Float = 0
  var previous: V2?
  var wheelie: Float = 0
}

extension Pose {
  // During a real bike move the cartridge controls every tile, including
  // coasting, forced slopes, B tricks, side hops and direction reversals.
  // Ride phase follows distance travelled, independent of the input cadence.
  mutating func ride(_ a: FieldActor, toward p: V2, facing: Int32, from oldGraphic: Int32?) -> Bool
  {
    let active = a.cycling
    if active {
      if cycling.costume == nil {
        // An already mounted traveller crossing a route or resuming a
        // checkpoint must not replay the mount.
        cycling.mount = oldGraphic == nil ? 1 : 0
      }
      cycling.costume = Int32(a.graphic)
    }
    guard let bike = cycling.costume else { return false }
    if !active && (cycling.mount <= 0 || (a.graphic != 0 && a.graphic != 89)) {
      cycling = Cycling()
      lift = 0
      tilt = 0
      phase = 0
      weight = 0
      return false
    }
    let acro = bike == 63 || bike == 91 || bike == 102 || bike == 107
    let size = scale
    let dist = distance(p, cycling.previous ?? p)
    cycling.previous = p
    let rolling = dist > 0.001 && dist < 0.55
    // Ease to the closest horizontal pedal position before planting a foot.
    let coast = cycling.crank > 0.5 ? cycling.crank - 1 : cycling.crank
    if active {
      cycling.mount = min(1, cycling.mount + (rolling ? 0.176 : 0.079))
    } else if abs(coast) < 0.02 {
      cycling.mount = max(0, cycling.mount - 0.095)
    }
    let sideHop = acro && (66...69).contains(a.action)
    let trick = acro && ((100...107).contains(a.action) || (112...135).contains(a.action))
    let hop = acro && (112...123).contains(a.action)
    let jump = hop || sideHop || a.vaulting
    let air: Float = jump ? max(0, 4 * a.phase * (1 - a.phase)) : 0
    let turn = ((a.id == 255 ? FreeWalk.course : nil) ?? Self.angle(facing)) - yaw
    yaw += atan2(sin(turn), cos(turn)) * (sideHop ? 0.18 : 0.38)
    cycling.wheelie += ((trick ? 1 : 0) - cycling.wheelie) * 0.22
    // Rotate about the rear hub rather than putting the tire through the road.
    let rear: Float = acro ? 0.3776 : 0.4164
    let radius: Float = acro ? 0.2416 : 0.2696
    tilt =
      (-0.61 + 0.073 * air) * cycling.wheelie + (a.vaulting ? 0.19 * air * (2 * a.phase - 1) : 0)
    let pivot = (1 - cos(tilt)) * radius - sin(tilt) * rear
    lift = air * (a.vaulting ? 0.79 : 0.39) + size * max(0, pivot)
    let shift = -rear * (1 - cos(tilt)) - sin(tilt) * radius
    position = p + V2(sin(yaw), cos(yaw)) * (size * shift)
    if active && rolling && !jump && cycling.mount == 1 {
      let rotation = dist / (4 * .pi * radius * size)
      cycling.crank = (cycling.crank + rotation).truncatingRemainder(dividingBy: 1)
    } else if !active {
      let next = coast * 0.51
      cycling.crank = next < 0 ? next + 1 : next
    }
    // The arc contains five mount intervals, then twelve rolling samples
    // with a duplicate endpoint. Leave frame 0 as the seated rest pose.
    let arc = cycling.mount < 1 ? 5 * cycling.mount : 5 + 12 * cycling.crank
    phase = 2 * .pi * arc / 18
    graphic = bike
    weight = 1
    action = .zero
    return true
  }
}
