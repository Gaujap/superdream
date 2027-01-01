/// What a machine without a battery can add. The values here are those of the phone.
public enum RenderQuality {
  /// Pixels of the world for one of the screen, each way. Above one the picture is made larger and averaged down.
  nonisolated(unsafe) public static var detail = 1.0
  /// Shadow maps are this many times as fine. Only read while a game opens.
  nonisolated(unsafe) public static var shadows = 1.0
  /// Most pictures a second, and whether they are also made while the camera rests.
  nonisolated(unsafe) public static var rate = 120
  nonisolated(unsafe) public static var steady = false
}
