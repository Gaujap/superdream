// The title's connections to the Windows host. build.py compiles this into the Emerald module.
import CartridgeUI
import Foundation
import UIKit

extension GameController: HostGame {
  func hostFlip() {
    guard game != nil, presentedViewController == nil else { return }
    flip()
  }
  var hostShowsOriginal: Bool { game?.original ?? false }
  func hostPause() { pause() }
  var hostPlace: String {
    guard let g = gameReadFrame()?.pointee, g.advanced, g.crc32 == 0x1f1c_08fb else { return "" }
    // The same table as the summary of the game's own save window.
    let section = g.byte(0x0203_732c)
    let text = section == 0x56 ? 0x085e_c9d8 : section == 0x57 ? 0x085e_c9d2 : section <= 212 ? g.word(0x085a_147c + section * 8 + 4) : 0
    return text >> 24 == 8 ? cartridgeText(text).capitalized : ""
  }
  var hostBattery: Data? {
    let size = gameReadSize(GameSaveData)
    guard size > 0 else { return nil }
    var data = Data(count: size)
    return data.withUnsafeMutableBytes { gameReadCopy(GameSaveData, 0, $0.baseAddress, size) } ? data : nil
  }
}

extension ProcessInfo {
  public var isLowPowerModeEnabled: Bool { false }
}

// Replaces the Objective-C NSString wrappers in CartridgeText.h (NS_SWIFT_NAME).
func cartridgeText(_ address: UInt32, until stop: UInt8) -> String {
  var buffer = [UInt8](repeating: 0, count: 192)
  let count = emeraldMenuText(address, stop, &buffer, buffer.count)
  guard count > 0 else { return "" }
  return String(bytes: buffer.prefix(count), encoding: .utf8) ?? ""
}

func cartridgeText(_ address: UInt32) -> String {
  cartridgeText(address, until: 0xff)
}
