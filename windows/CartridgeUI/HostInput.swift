// Keyboard and gamepad state for the game's pad. The host writes it from window events, and the title merges it into
// its own pad right before every emulated tick, after the touch controls. All calls are on the main thread.
import Foundation
import simd

@MainActor public enum HostInput {
  /// The Game Boy Advance key bits, as in Pad.keys.
  public enum Key {
    public static let a: Int32 = 1, b: Int32 = 2, select: Int32 = 4, start: Int32 = 8
    public static let right: Int32 = 16, left: Int32 = 32, up: Int32 = 64, down: Int32 = 128
    public static let r: Int32 = 256, l: Int32 = 512, directions: Int32 = 240
  }

  private static var held: Int32 = 0  // every source together
  private static var pressed: Int32 = 0  // edges no tick has seen yet
  private static var analog = SIMD2<Float>.zero
  private static var vertical = false  // the axis that was pressed last
  /// The last directions came from buttons or keys, not from a stick.
  public private(set) static var digital = false
  private static var added: Int32 = 0, moved = false
  /// Emulated ticks so far, counted from the first merge.
  public private(set) static var ticks = 0
  /// Automated runs replace the devices: the keys for a tick, counted from 0.
  public static var script: ((Int) -> Int32)?
  /// Set before the title starts to keep the sound device closed.
  nonisolated(unsafe) public static var silent = false

  /// All buttons that are down now. `stick` points right and down and has at most unit length.
  public static func set(_ keys: Int32, stick: SIMD2<Float> = .zero) {
    let new = keys & ~held
    if new & 192 != 0 { vertical = true } else if new & 48 != 0 { vertical = false }
    pressed |= new
    held = keys
    analog = stick
  }

  public static func release() { (held, pressed, analog) = (0, 0, .zero) }

  /// A press shorter than one tick still counts for one tick.
  public static func merge(_ keys: inout Int32, _ taps: inout Int32, _ stick: inout SIMD2<Float>) {
    if let script { set(script(ticks)) }
    ticks += 1
    let now = held | pressed
    let buttons = now & ~Key.directions
    keys = keys & ~added | buttons
    taps |= pressed & ~Key.directions
    added = buttons
    pressed = 0
    // The game derives its four-way pad from the stick, so directions are a full deflection. On a diagonal the axis
    // pressed last is slightly longer, like the on-screen cross.
    func axis(_ positive: Int32, _ negative: Int32) -> Float { (now & positive != 0 ? 1 : 0) - (now & negative != 0 ? 1 : 0) }
    var way = SIMD2<Float>(axis(Key.right, Key.left), axis(Key.down, Key.up))
    if way.x != 0 && way.y != 0 { way *= (vertical ? SIMD2(0.98, 1.02) : SIMD2(1.02, 0.98)) * Float(0.5).squareRoot() }
    digital = way != .zero
    if way == .zero { way = analog }
    if way != .zero { stick = way; moved = true } else if moved { stick = .zero; moved = false }
  }
}

/// What the host's window commands need from a running title.
@MainActor public protocol HostGame: AnyObject {
  /// Changes between the original picture and the 3D scene, with the game's own transition.
  func hostFlip()
  var hostShowsOriginal: Bool { get }
  /// Saves the place and stops clock and sound until GameSession.resume().
  func hostPause()
  /// The name of the present place, for the player's own list. Empty where there is none.
  var hostPlace: String { get }
  /// The live save memory of the cartridge.
  var hostBattery: Data? { get }
}
