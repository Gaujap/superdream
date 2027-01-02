// Translates complete lines of the interface where they are drawn, so that the title's own logic keeps its English words.
// The list is a plain file named by SD_INTERFACE. Without it nothing changes.
import CoreGraphics
import Foundation

public enum InterfaceText {
  private static let table: (exact: [String: String], folded: [String: String], patterns: [([String], [String])]) = {
    guard let path = ProcessInfo.processInfo.environment["SD_INTERFACE"], !path.isEmpty,
      let text = try? String(contentsOfFile: path, encoding: .utf8)
    else { return ([:], [:], []) }
    var exact = [String: String](), folded = [String: String](), patterns = [([String], [String])]()
    for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
      let p = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      guard p.count == 2 else { continue }
      if p[0].contains("*") {
        patterns.append((p[0].components(separatedBy: "*"), p[1].components(separatedBy: "*")))
      } else {
        exact[p[0]] = p[1]
        folded[p[0].uppercased()] = p[1].uppercased()
      }
    }
    return (exact, folded, patterns)
  }()
  public static let active = !table.exact.isEmpty
  nonisolated(unsafe) private static var known = [String: String]()
  private static let lock = NSLock()

  public static func translate(_ s: String) -> String {
    guard active, !s.isEmpty, s.utf16.count < 400 else { return s }
    return lock.withLock { () -> String in
      if let done = known[s] { return done }
      if known.count > 4000 { known.removeAll() }
      let result = find(s)
      known[s] = result
      return result
    }
  }

  /// "1′04″" and "5.5 lbs" in metres and kilograms, when the list has "@metric". The cartridge rounded them from those.
  private static func metric(_ s: String) -> String {
    guard table.exact["@metric"] != nil, s.contains("″") || s.contains(" lbs") else { return s }
    var out = s
    while let r = out.range(of: #"[0-9]+′[0-9]{2}″"#, options: .regularExpression) {
      let p = out[r].split(whereSeparator: { "′″".contains($0) }).compactMap { Double($0) }
      out.replaceSubrange(r, with: String(format: "%.1f m", ((p[0] * 12 + p[1]) * 0.254).rounded() / 10).replacingOccurrences(of: ".", with: ","))
    }
    // Berries are measured in inches alone.
    while let r = out.range(of: #"[0-9]+\.[0-9]″"#, options: .regularExpression) {
      let inches = Double(out[r].dropLast()) ?? 0
      out.replaceSubrange(r, with: String(format: "%.1f cm", inches * 2.54).replacingOccurrences(of: ".", with: ","))
    }
    while let r = out.range(of: #"[0-9]+\.[0-9] lbs\.?"#, options: .regularExpression) {
      let pounds = Double(out[r].prefix { $0.isNumber || $0 == "." }) ?? 0
      out.replaceSubrange(r, with: String(format: "%.1f kg", pounds * 0.45359237).replacingOccurrences(of: ".", with: ","))
    }
    return out.replacingOccurrences(of: "??′??″", with: "???,? m").replacingOccurrences(of: "????.? lbs", with: "????,? kg")
  }

  private static func find(_ original: String) -> String {
    let s = metric(original)
    if let hit = table.exact[s] { return hit }
    let capitals = s == s.uppercased() && s != s.lowercased()
    if capitals, let hit = table.folded[s] { return hit }
    let core = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if core != s, !core.isEmpty, let r = s.range(of: core) {
      let inner = find(core)
      if inner != core { return s.replacingCharacters(in: r, with: inner) }
    }
    for (from, to) in table.patterns {
      if let parts = match(s, from), to.count == from.count {
        var out = to[0]
        for (i, part) in parts.enumerated() { out += (table.exact[part] ?? part) + to[i + 1] }
        return out
      }
    }
    return s
  }

  private static func match(_ s: String, _ pieces: [String]) -> [String]? {
    let fixed = pieces.reduce(0, { $0 + $1.count })
    guard s.hasPrefix(pieces[0]), s.hasSuffix(pieces.last!), s.count > fixed else { return nil }
    var rest = s.dropFirst(pieces[0].count), parts = [String]()
    for (i, piece) in pieces.enumerated().dropFirst() {
      if i == pieces.count - 1 {
        parts.append(String(rest.dropLast(piece.count)))
      } else {
        guard let r = rest.range(of: piece) else { return nil }
        parts.append(String(rest[..<r.lowerBound]))
        rest = rest[r.upperBound...]
      }
    }
    return parts.contains("") ? nil : parts
  }

  /// The same look with other words. Mixed styles keep the one at the start.
  public static func translate(_ s: NSAttributedString) -> NSAttributedString {
    guard active, s.length > 0 else { return s }
    let other = translate(s.string)
    return other == s.string ? s : NSAttributedString(string: other, attributes: s.attributes(at: 0, effectiveRange: nil))
  }
}
