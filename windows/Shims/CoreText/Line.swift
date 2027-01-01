import CTNative
import Foundation

// Raw values are Apple's. UIKit's NSAttributedString.Key.font, .kern, .paragraphStyle, .strokeWidth, .strokeColor,
// .baselineOffset, .underlineStyle and .strikethroughStyle must be "NSFont", "NSKern", "NSParagraphStyle", "NSStrokeWidth",
// "NSStrokeColor", "NSBaselineOffset", "NSUnderline" and "NSStrikethrough" (.strikethroughStyle); .foregroundColor is "NSColor".
public let kCTFontAttributeName: CFString = "NSFont"
public let kCTForegroundColorAttributeName: CFString = "CTForegroundColor"
public let kCTForegroundColorFromContextAttributeName: CFString = "CTForegroundColorFromContext"
public let kCTKernAttributeName: CFString = "NSKern"
public let kCTTrackingAttributeName: CFString = "CTTracking"
public let kCTParagraphStyleAttributeName: CFString = "NSParagraphStyle"
public let kCTStrokeWidthAttributeName: CFString = "NSStrokeWidth"
public let kCTStrokeColorAttributeName: CFString = "CTStrokeColor"
public let kCTUnderlineStyleAttributeName: CFString = "NSUnderline"
public let kCTBaselineOffsetAttributeName: CFString = "NSBaselineOffset"

/// For font types that are not CTFont subclasses.
public protocol CTFontConvertible { var ctFont: CTFont { get } }

public struct CTLineBoundsOptions: OptionSet, Sendable {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let excludeTypographicLeading = CTLineBoundsOptions(rawValue: 1)
  public static let excludeTypographicShifts = CTLineBoundsOptions(rawValue: 2)
  public static let useHangingPunctuation = CTLineBoundsOptions(rawValue: 4)
  public static let useGlyphPathBounds = CTLineBoundsOptions(rawValue: 8)
  public static let useOpticalBounds = CTLineBoundsOptions(rawValue: 16)
  public static let includeLanguageExtents = CTLineBoundsOptions(rawValue: 32)
}

private func number(_ v: Any?) -> CGFloat? {
  switch v {
  case nil: return nil
  case let v as CGFloat: return v
  case let v as Double: return CGFloat(v)
  case let v as Float: return CGFloat(v)
  case let v as Int: return CGFloat(v)
  case let v as NSNumber: return CGFloat(v.doubleValue)
  default: return nil
  }
}
private func flag(_ v: Any?) -> Bool { (v as? Bool) ?? (number(v).map { $0 != 0 } ?? false) }
private func color(_ v: Any?) -> CGColor? { (v as? CGColor) ?? (v as? CGColorConvertible)?.cgColor }

/// A shaped stretch of text with one set of attributes.
final class TextRun {
  let font: CTFont
  let count: Int
  let native: OpaquePointer
  let width: CGFloat
  let x: CGFloat
  let fill, strokeColor: CGColor?
  let strokeWidth, rise: CGFloat
  let underline, strike: Bool
  private var path: CGPath?

  init?(_ text: ArraySlice<UInt16>, _ a: [NSAttributedString.Key: Any], x: CGFloat) {
    let value = { (k: CFString) in a[NSAttributedString.Key(k)] }
    let given = value(kCTFontAttributeName)
    font = (given as? CTFont) ?? (given as? CTFontConvertible)?.ctFont ?? CTFont(name: "HelveticaNeue", size: 12)
    let fromContext = flag(value(kCTForegroundColorFromContextAttributeName))
    fill = fromContext ? nil : color(value(kCTForegroundColorAttributeName)) ?? color(value("NSColor")) ?? .black
    strokeColor = color(value(kCTStrokeColorAttributeName)) ?? color(value("NSStrokeColor")) ?? fill
    strokeWidth = number(value(kCTStrokeWidthAttributeName)) ?? 0
    rise = number(value(kCTBaselineOffsetAttributeName)) ?? 0
    underline = (number(value(kCTUnderlineStyleAttributeName)) ?? 0) != 0
    strike = (number(value("NSStrikethrough")) ?? 0) != 0
    let spacing = (number(value(kCTKernAttributeName)) ?? 0) + (number(value(kCTTrackingAttributeName)) ?? 0)
    count = text.count
    let (face, size) = (font.face.native, Double(font.ctSize))
    guard let run = text.withUnsafeBufferPointer({
      SDRunCreate(face, $0.baseAddress, Int32($0.count), size, Double(spacing))
    }) else { return nil }
    native = run
    width = CGFloat(SDRunWidth(run))
    self.x = x
  }
  deinit { SDRunDestroy(native) }

  func offset(_ i: Int) -> CGFloat { CGFloat(SDRunOffsets(native)[max(0, min(count, i))]) }

  /// Glyph outlines in line coordinates, y up, baseline at 0.
  func outline() -> CGPath {
    if let path { return path }
    var verbs: UnsafePointer<UInt8>?, points: UnsafePointer<Double>?
    var n: Int32 = 0, m: Int32 = 0
    SDRunOutline(native, &verbs, &n, &points, &m)
    let p = CGPath(verbs: UnsafeBufferPointer(start: verbs, count: Int(n)), points: UnsafeBufferPointer(start: points, count: Int(m) * 2), dx: x, dy: rise)
    path = p
    return p
  }
}

public final class CTLine: @unchecked Sendable {
  let runs: [TextRun]
  let count: Int
  let width, ascent, descent, leading, trailing: CGFloat
  /// CTLine is immutable and shared between threads on Apple's systems; only the outline cache needs guarding.
  private let lock = NSLock()

  init(_ string: NSAttributedString) {
    let text = Array(string.string.utf16)
    var runs = [TextRun]()
    var x: CGFloat = 0
    var (up, down, gap): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
    string.enumerateAttributes(in: NSRange(location: 0, length: text.count), options: []) { a, range, _ in
      guard let run = TextRun(text[range.location..<range.location + range.length], a, x: x) else { return }
      runs.append(run)
      x += run.width
      up = max(up, CTFontGetAscent(run.font) + run.rise); down = max(down, CTFontGetDescent(run.font) - run.rise)
      gap = max(gap, CTFontGetLeading(run.font))
    }
    self.runs = runs
    count = text.count
    width = x; ascent = up; descent = down; leading = gap
    var end = text.count
    while end > 0, [0x20, 0x09, 0x0A, 0x0D, 0x3000].contains(text[end - 1]) { end -= 1 }
    trailing = end == text.count ? 0 : x - CTLine.offset(runs, end, width: x)
  }

  static func offset(_ runs: [TextRun], _ index: Int, width: CGFloat) -> CGFloat {
    var at = 0
    for r in runs {
      if index < at + r.count { return r.x + r.offset(index - at) }
      at += r.count
    }
    return width
  }
  func offset(_ index: Int) -> CGFloat { index <= 0 ? 0 : Self.offset(runs, index, width: width) }

  var inkBounds: CGRect {
    lock.lock(); defer { lock.unlock() }
    return runs.reduce(CGRect.null) { box, run in
      let p = run.outline()
      return p.isEmpty ? box : box.union(p.boundingBoxOfPath)
    }
  }

  func draw(_ c: CGContext) {
    lock.lock(); defer { lock.unlock() }
    for run in runs {
      let p = run.outline()
      if run.strokeWidth != 0 {
        // Percent of the font size; negative fills as well.
        c.showOutlines(
          p, fill: run.fill, stroke: run.strokeColor, mode: run.strokeWidth < 0 ? .fillStroke : .stroke,
          strokeWidth: abs(run.strokeWidth) / 100 * run.font.ctSize)
      } else {
        // Stroked text takes the run's colour too unless it comes from the context, except that an explicit
        // foreground colour only ever replaces the fill.
        c.showOutlines(p, fill: run.fill)
      }
      for (on, y) in [(run.underline, CTFontGetUnderlinePosition(run.font)), (run.strike, CTFontGetXHeight(run.font) / 2)] where on {
        let t = max(CTFontGetUnderlineThickness(run.font), 0.5)
        c.showOutlines(
          CGPath(rect: CGRect(x: run.x, y: y + run.rise - t / 2, width: run.width, height: t), transform: nil), fill: run.fill, mode: .fill)
      }
    }
    let t = c.textMatrix
    c.textPosition = CGPoint(x: t.a * width + t.tx, y: t.b * width + t.ty)
  }
}

public func CTLineCreateWithAttributedString(_ string: CFAttributedString) -> CTLine { CTLine(InterfaceText.translate(string)) }
public func CTLineDraw(_ line: CTLine, _ context: CGContext) { line.draw(context) }
@discardableResult
public func CTLineGetTypographicBounds(
  _ line: CTLine, _ ascent: UnsafeMutablePointer<CGFloat>?, _ descent: UnsafeMutablePointer<CGFloat>?,
  _ leading: UnsafeMutablePointer<CGFloat>?
) -> Double {
  ascent?.pointee = line.ascent; descent?.pointee = line.descent; leading?.pointee = line.leading
  return Double(line.width)
}
public func CTLineGetBoundsWithOptions(_ line: CTLine, _ options: CTLineBoundsOptions) -> CGRect {
  if options.contains(.useGlyphPathBounds) || options.contains(.useOpticalBounds) { return line.inkBounds }
  let gap = options.contains(.excludeTypographicLeading) ? 0 : line.leading
  return CGRect(x: 0, y: -line.descent - gap, width: line.width, height: line.ascent + line.descent + gap)
}
public func CTLineGetImageBounds(_ line: CTLine, _ context: CGContext?) -> CGRect {
  let box = line.inkBounds
  guard let context, !box.isNull else { return box }
  return box.applying(context.textMatrix)
}
public func CTLineGetTrailingWhitespaceWidth(_ line: CTLine) -> Double { Double(line.trailing) }
public func CTLineGetStringRange(_ line: CTLine) -> CFRange { CFRange(location: 0, length: line.count) }
public func CTLineGetGlyphCount(_ line: CTLine) -> CFIndex { line.count }
@discardableResult
public func CTLineGetOffsetForStringIndex(
  _ line: CTLine, _ charIndex: CFIndex, _ secondaryOffset: UnsafeMutablePointer<CGFloat>?
) -> CGFloat {
  let x = line.offset(charIndex)
  secondaryOffset?.pointee = x
  return x
}
public func CTLineGetStringIndexForPosition(_ line: CTLine, _ position: CGPoint) -> CFIndex {
  var best = 0
  for i in 0...line.count where abs(line.offset(i) - position.x) < abs(line.offset(best) - position.x) { best = i }
  return best
}

public final class CTTypesetter: @unchecked Sendable {
  let string: NSAttributedString
  let line: CTLine
  let flags: [UInt8]
  init(_ string: NSAttributedString) {
    self.string = string
    line = CTLine(string)
    let text = Array(string.string.utf16)
    var flags = [UInt8](repeating: 0, count: text.count)
    SDTextBreaks(text, Int32(text.count), &flags)
    self.flags = flags
  }

  /// Length of the longest line from `start` no wider than `width`, not counting white space at its end.
  func suggest(_ start: Int, _ width: Double, words: Bool) -> Int {
    guard start < flags.count else { return 0 }
    let origin = line.offset(start)
    let limit = CGFloat(width) + 1e-3
    var fit = 0, candidate = 0
    for i in start..<flags.count {
      if flags[i] & 2 == 0, line.offset(i + 1) - origin > limit { break }
      fit = i + 1 - start
      if flags[i] & 4 != 0 { return fit }
      if flags[i] & 1 != 0 { candidate = fit }
    }
    if start + fit == flags.count { return fit }
    if words, candidate > 0 { return candidate }
    // Nothing fits: take whole characters, and at least one so that callers always advance.
    let text = string.string as NSString
    if fit > 0 {
      let r = text.rangeOfComposedCharacterSequence(at: start + fit)
      if r.location > start { return r.location - start }
    }
    return max(1, NSMaxRange(text.rangeOfComposedCharacterSequence(at: start)) - start)
  }
}

public func CTTypesetterCreateWithAttributedString(_ string: CFAttributedString) -> CTTypesetter { CTTypesetter(string) }
public func CTTypesetterSuggestLineBreak(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double) -> CFIndex {
  typesetter.suggest(startIndex, width, words: true)
}
public func CTTypesetterSuggestClusterBreak(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double) -> CFIndex {
  typesetter.suggest(startIndex, width, words: false)
}
/// A zero length means to the end, as in Core Text.
public func CTTypesetterCreateLine(_ typesetter: CTTypesetter, _ range: CFRange) -> CTLine {
  let n = range.length == 0 ? typesetter.flags.count - range.location : range.length
  return CTLine(typesetter.string.attributedSubstring(from: NSRange(location: range.location, length: n)))
}
