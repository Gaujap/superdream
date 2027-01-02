import Foundation

/// A screen across the room and a gamepad in the hand: no touch controls, and the original picture as large as it fits.
enum Couch {
  static let on = ProcessInfo.processInfo.environment["SD_COUCH"] != nil
}

/// The battle scenes recognise a few lines of the cartridge by their English words. A French text layer says them in another
/// order, so they are put back into the English pattern for recognition only. What the player reads stays French.
enum Speech {
  static let french = gameLanguageActive()
  /// French move names to English ones, from the two texts of the same table.
  private static let moves: [String: String] = {
    guard french else { return [:] }
    func name(_ at: UInt32, _ read: (UInt32) -> UInt32) -> String {
      var s = ""
      for i in 0..<13 {
        let b = read(at + UInt32(i))
        if b == 0xff { break }
        if b == 0 { s += " " } else if b == 0xae { s += "-" } else if b >= 187 && b <= 212 { s.unicodeScalars.append(Unicode.Scalar(UInt8(b - 187 + 65))) }
        else if b >= 161 && b <= 170 { s += String(b - 161) } else if b == 0xb4 { s += "’" } else if b == 0xad { s += "." }
      }
      return s
    }
    var out = [String: String]()
    for id in UInt32(1)...354 {
      let at = 0x0831_977c + 13 * id
      out[key(name(at, gameReadFrenchByte))] = name(at, gameReadEnglishByte)
    }
    return out
  }()
  private static func key(_ s: String) -> String { s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }

  static func english(_ line: String) -> String {
    guard french else { return line }
    let text = line.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "'", with: "’")
    let foe = text.contains(" sauvage ") || text.contains(" ennemi ") || text.hasPrefix("L’ennemi ") && !text.hasPrefix("L’ennemi est faible!")
    if let r = text.range(of: " utilise ") {
      let end = text.hasSuffix("!"), what = String(text[r.upperBound...].prefix { $0 != "!" })
      return (foe ? "Foe " : "") + text[..<r.lowerBound] + " used " + (moves[key(what)] ?? what) + (end ? "!" : "")
    }
    if let r = text.range(of: " envoie ") { return text[..<r.lowerBound] + " sent out " + text[r.upperBound...] }
    if text.hasPrefix("En avant") || text.hasPrefix("Attaque, ") || text.hasPrefix("L’ennemi est faible!") { return "Go! " + text }
    #if os(Windows)
    if text.hasSuffix("! Go!"), expansionActive() { return "Go! " + text }
    if expansionActive(), let r = text.range(of: " envoyé par ") ?? text.range(of: " envoyés par ") { return text[r.upperBound...].dropLast() + " sent out " + text }
    #endif
    if text.hasPrefix("Que doit") { return "What will" }
    if text.contains("apparaît") || text.contains("apparaissent") { return text + " appeared" }
    if text.hasSuffix(" est K.O.!") { return String(text.dropLast(10)) + " fell!" }
    if foe || text.contains("CARNAREKET"), text.contains("CARNAREKET"), text.hasSuffix("!"), !text.contains("prépare") {
      return (foe ? "Foe " : "") + "X took the DOOM DESIRE attack!"
    }
    return line
  }
}
