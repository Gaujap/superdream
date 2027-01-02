import simd

/// What a body is asked to do. The battle rigs do the acting, so every creature
/// cries and leaps in its own way.
struct EvolutionAct {
  var tick = 0
  /// Position on the rig's own cry: 0 rest, 30-100 breath, 100-150 full voice, 210 done.
  var cry: Float?
  /// Frames since it broke out: crouched at 0, off the ground until 34, down again at 70.
  var leap: Float?
  /// Down (positive) and to the side, in radians, on top of everything else.
  var look = SIMD2<Float>.zero
  /// Arms raised in front of the eyes, 0 to 1.
  var hands: Float = 0
}

final class EvolutionActor {
  private let event = Encounter()

  func palette(_ mesh: EvolutionMesh, _ act: EvolutionAct) -> [simd_float4x4] {
    let pose = acted(mesh, act)
    guard act.hands > 0.001 || act.look != .zero, pose.count == mesh.joints.count else { return pose }
    return attend(pose, mesh, act)
  }

  /// Turns the head and lifts the arms of any rig that has them.
  private func attend(_ pose: [simd_float4x4], _ mesh: EvolutionMesh, _ act: EvolutionAct) -> [simd_float4x4] {
    var m = pose
    let joints = mesh.joints
    func at(_ i: Int) -> SIMD3<Float> { let p = m[i] * SIMD4(joints[i].pivot, 1); return SIMD3(p.x, p.y, p.z) }
    func turn(_ i: Int, _ q: simd_quatf) {
      let c = at(i)
      var move = simd_float4x4(q)
      move.columns.3 = SIMD4(c - q.act(c), 1)
      var hangs = [Bool](repeating: false, count: joints.count)
      for j in i..<joints.count {
        hangs[j] = j == i || joints[j].parent >= 0 && hangs[joints[j].parent]
        if hangs[j] { m[j] = move * m[j] }
      }
    }
    func aim(_ i: Int, _ end: Int, _ way: SIMD3<Float>) {
      let now = at(end) - at(i)
      guard length(now) > 0.01 else { return }
      let q = simd_quatf(from: normalize(now), to: normalize(way))
      turn(i, simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), q, act.hands))
    }
    func find(_ side: String, _ parts: [String]) -> Int? {
      joints.firstIndex { j in parts.contains { j.name.hasSuffix(side + $0) } }
    }
    if act.hands > 0.001 {
      for side in ["L", "R"] {
        guard let arm = find(side, ["Arm", "UpperArm"]), let elbow = find(side, ["ForeArm", "Elbow"]),
          let hand = find(side, ["Hand"]), arm < elbow, elbow < hand else { continue }
        let out: Float = at(arm).x < 0 ? -1 : 1
        aim(arm, elbow, SIMD3(0.55 * out, -0.72, 0.50))
        aim(elbow, hand, SIMD3(0.10 * out, 0.16, 0.90))
      }
    }
    if let head = joints.firstIndex(where: { $0.name.hasSuffix("Head") }) {
      turn(head, simd_quatf(angle: act.look.y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: act.look.x, axis: SIMD3(1, 0, 0)))
    }
    return m
  }

  private func acted(_ mesh: EvolutionMesh, _ act: EvolutionAct) -> [simd_float4x4] {
    guard !mesh.joints.isEmpty else { return [matrix_identity_float4x4] }
    let id = Int32(mesh.species)
    event.ally.species = id
    event.ally.hp = 1
    event.foe.species = 0
    event.mode = 4
    event.tick = act.tick
    event.beat = nil
    if let leap = act.leap, leap < 74 {
      event.beat = BattleBeat(move: .tackle, side: 1, age: min(174, 98 + leap * 2.2),
                              contact: leap > 34 ? leap - 34 : nil)
    } else if let cry = act.cry, cry > 0 {
      event.beat = BattleBeat(move: .growl, side: 1, age: cry)
    }
    // A replacement body can have entirely different pivots and joint order.
    // Route it through the same joint-name solver as the battle renderer.
    if let real = RealPokemon.evolving(mesh, act, event) { return real }
    if mesh.usesPackRig {
      let palette = AppearanceMotion(mesh.joints).palette(event, side: 1)
      return mesh.oneFace(act.leap == nil ? palette : home(palette, mesh))
    }
    let own: [simd_float4x4]?
    switch id {
    case 277, 288: own = mesh.rescue ? RescueRig.palette(mesh.joints, id, event) : nil
    case 280: own = mesh.rescue ? TorchicRig.palette(mesh.joints, id, event) : nil
    case 283: own = mesh.rescue ? MudkipRig.palette(mesh.joints, id, event) : nil
    default: own = FighterRigs.bySpecies[id]?(mesh.joints, id, event)
    }
    if let own, own.count == mesh.joints.count { return mesh.oneFace(act.leap == nil ? own : home(own, mesh)) }
    return mesh.oneFace(plain(mesh, act))
  }

  /// Some rigs charge across the battlefield. Here the leap goes straight up out of the bud.
  private func home(_ own: [simd_float4x4], _ mesh: EvolutionMesh) -> [simd_float4x4] {
    var drift = SIMD3<Float>.zero
    for (m, joint) in zip(own, mesh.joints) {
      let p = m * SIMD4(joint.pivot, 1)
      drift += SIMD3(p.x - joint.pivot.x, 0, p.z - joint.pivot.z) / Float(own.count)
    }
    let far = length(drift)
    guard far > 0.08 else { return own }
    drift *= 1 - 0.08 / far
    return own.map { var m = $0; m.columns.3 -= SIMD4(drift, 0); return m }
  }

  /// Creatures without a battle rig: breathing, a glance, a raised head for the cry.
  private func plain(_ mesh: EvolutionMesh, _ act: EvolutionAct) -> [simd_float4x4] {
    let t = Float(act.tick) / 60
    let call = act.cry.map { smooth($0, 66, 94) * (1 - smooth($0, 157, 208)) } ?? 0
    let load = act.cry.map { smooth($0, 28, 62) * (1 - smooth($0, 66, 90)) } ?? 0
    let air = act.leap.map { sin(.pi * min(1, $0 / 70)) } ?? 0
    var result = [simd_float4x4]()
    var spines = 0
    for joint in mesh.joints {
      let name = joint.name
      let side: Float = name.hasPrefix("L") || name.hasPrefix("l_") ? 1 : -1
      var a = SIMD3<Float>.zero
      func has(_ words: String...) -> Bool { words.contains { name.localizedCaseInsensitiveContains($0) } }
      if has("Head") {
        a = SIMD3(0.04 * sin(2.9 * t - 0.8) - 0.24 * call + 0.16 * load, 0.13 * sin(1.3 * t) * (1 - call), 0.05 * sin(1.8 * t))
      } else if has("Jaw", "Mandible", "LowerBeak") {
        a.x = 0.34 * call
      } else if has("Spine", "Chest", "Waist"), spines < 3 {
        spines += 1
        a.x = 0.022 * sin(2.9 * t) - 0.09 * call + 0.08 * load - 0.10 * air
      } else if has("Tail") {
        a = SIMD3(0.05 * sin(2.5 * t), 0.11 * sin(2.2 * t - Float(result.count) * 0.4), 0)
      } else if has("Wing", "Shoulder", "UpperArm") {
        a.z = side * (0.05 * sin(2.9 * t) + 0.20 * call + 0.28 * air)
      } else if has("Ear", "Antenna", "Feeler") {
        a.z = side * (0.06 * sin(3.7 * t) + 0.12 * call)
      }
      let q = simd_quatf(angle: a.y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: a.x, axis: SIMD3(1, 0, 0))
        * simd_quatf(angle: a.z, axis: SIMD3(0, 0, 1))
      var m = simd_float4x4(q)
      m.columns.3 = SIMD4(joint.pivot - q.act(joint.pivot), 1)
      result.append(joint.parent < 0 ? m : result[joint.parent] * m)
    }
    return result
  }
}
