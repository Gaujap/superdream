import Foundation

public enum NSTextAlignment: Int, Sendable { case left, center, right, justified, natural }
public enum NSLineBreakMode: Int, Sendable { case byWordWrapping, byCharWrapping, byClipping, byTruncatingHead, byTruncatingTail, byTruncatingMiddle }
public enum UIBaselineAdjustment: Int, Sendable { case alignBaselines, alignCenters, none }
public enum NSWritingDirection: Int, Sendable { case natural = -1, leftToRight, rightToLeft }
public struct NSUnderlineStyle: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let single = Self(rawValue: 1)
  public static let thick = Self(rawValue: 2)
  public static let double = Self(rawValue: 9)
  public static let patternDot = Self(rawValue: 0x100)
  public static let patternDash = Self(rawValue: 0x200)
  public static let byWord = Self(rawValue: 0x8000)
}

extension NSAttributedString.Key {
  public static let font = Self("NSFont")
  public static let foregroundColor = Self("NSColor")
  public static let backgroundColor = Self("NSBackgroundColor")
  public static let kern = Self("NSKern")
  public static let tracking = Self("CTTracking")
  public static let paragraphStyle = Self("NSParagraphStyle")
  public static let strokeWidth = Self("NSStrokeWidth")
  public static let strokeColor = Self("NSStrokeColor")
  public static let baselineOffset = Self("NSBaselineOffset")
  public static let underlineStyle = Self("NSUnderline")
  public static let underlineColor = Self("NSUnderlineColor")
  public static let strikethroughStyle = Self("NSStrikethrough")
  public static let strikethroughColor = Self("NSStrikethroughColor")
  public static let shadow = Self("NSShadow")
  public static let link = Self("NSLink")
  public static let obliqueness = Self("NSObliqueness")
  public static let ligature = Self("NSLigature")
}

open class NSParagraphStyle: NSObject, @unchecked Sendable {
  public static var `default`: NSParagraphStyle { NSParagraphStyle() }
  public fileprivate(set) var _alignment = NSTextAlignment.natural
  public fileprivate(set) var _mode = NSLineBreakMode.byWordWrapping
  fileprivate var n = [CGFloat](repeating: 0, count: 9)
  open var alignment: NSTextAlignment { _alignment }
  open var lineBreakMode: NSLineBreakMode { _mode }
  open var lineSpacing: CGFloat { n[0] }
  open var paragraphSpacing: CGFloat { n[1] }
  open var paragraphSpacingBefore: CGFloat { n[2] }
  open var firstLineHeadIndent: CGFloat { n[3] }
  open var headIndent: CGFloat { n[4] }
  open var tailIndent: CGFloat { n[5] }
  open var minimumLineHeight: CGFloat { n[6] }
  open var maximumLineHeight: CGFloat { n[7] }
  open var lineHeightMultiple: CGFloat { n[8] }
  fileprivate func take(_ o: NSParagraphStyle) { (_alignment, _mode, n) = (o._alignment, o._mode, o.n) }
  open override func copy() -> Any { let c = NSParagraphStyle(); c.take(self); return c }
  open override func mutableCopy() -> Any { let c = NSMutableParagraphStyle(); c.take(self); return c }
  open override func isEqual(_ object: Any?) -> Bool {
    guard let o = object as? NSParagraphStyle else { return false }
    return o._alignment == _alignment && o._mode == _mode && o.n == n
  }
  open override var hash: Int { n.hashValue ^ _mode.rawValue << 4 ^ _alignment.rawValue }
}
public final class NSMutableParagraphStyle: NSParagraphStyle {
  public override var alignment: NSTextAlignment { get { _alignment } set { _alignment = newValue } }
  public override var lineBreakMode: NSLineBreakMode { get { _mode } set { _mode = newValue } }
  public override var lineSpacing: CGFloat { get { n[0] } set { n[0] = newValue } }
  public override var paragraphSpacing: CGFloat { get { n[1] } set { n[1] = newValue } }
  public override var paragraphSpacingBefore: CGFloat { get { n[2] } set { n[2] = newValue } }
  public override var firstLineHeadIndent: CGFloat { get { n[3] } set { n[3] = newValue } }
  public override var headIndent: CGFloat { get { n[4] } set { n[4] = newValue } }
  public override var tailIndent: CGFloat { get { n[5] } set { n[5] = newValue } }
  public override var minimumLineHeight: CGFloat { get { n[6] } set { n[6] = newValue } }
  public override var maximumLineHeight: CGFloat { get { n[7] } set { n[7] = newValue } }
  public override var lineHeightMultiple: CGFloat { get { n[8] } set { n[8] = newValue } }
  public func setParagraphStyle(_ o: NSParagraphStyle) { take(o) }
}
public final class NSShadow: NSObject, @unchecked Sendable {
  public var shadowOffset = CGSize.zero
  public var shadowBlurRadius: CGFloat = 0
  public var shadowColor: Any? = UIColor(white: 0, alpha: 1 / 3)
}

// MARK: - AttributedString / AttributeContainer bridge

extension AttributeScopes {
  public struct UIKitAttributes: AttributeScope {
    public enum FontAttribute: AttributedStringKey {
      public typealias Value = UIFont
      public static let name = "NSFont"
    }
    public enum ForegroundColorAttribute: AttributedStringKey {
      public typealias Value = UIColor
      public static let name = "NSColor"
    }
    public enum BackgroundColorAttribute: AttributedStringKey {
      public typealias Value = UIColor
      public static let name = "NSBackgroundColor"
    }
    public enum ParagraphStyleAttribute: AttributedStringKey {
      public typealias Value = NSParagraphStyle
      public static let name = "NSParagraphStyle"
    }
    public enum KernAttribute: AttributedStringKey {
      public typealias Value = CGFloat
      public static let name = "NSKern"
    }
    public enum TrackingAttribute: AttributedStringKey {
      public typealias Value = CGFloat
      public static let name = "CTTracking"
    }
    public enum StrokeColorAttribute: AttributedStringKey {
      public typealias Value = UIColor
      public static let name = "NSStrokeColor"
    }
    public enum StrokeWidthAttribute: AttributedStringKey {
      public typealias Value = CGFloat
      public static let name = "NSStrokeWidth"
    }
    public enum UnderlineStyleAttribute: AttributedStringKey {
      public typealias Value = NSUnderlineStyle
      public static let name = "NSUnderline"
    }
    public enum UnderlineColorAttribute: AttributedStringKey {
      public typealias Value = UIColor
      public static let name = "NSUnderlineColor"
    }
    public enum StrikethroughStyleAttribute: AttributedStringKey {
      public typealias Value = NSUnderlineStyle
      public static let name = "NSStrikethrough"
    }
    public enum StrikethroughColorAttribute: AttributedStringKey {
      public typealias Value = UIColor
      public static let name = "NSStrikethroughColor"
    }
    public enum BaselineOffsetAttribute: AttributedStringKey {
      public typealias Value = CGFloat
      public static let name = "NSBaselineOffset"
    }
    public enum ShadowAttribute: AttributedStringKey {
      public typealias Value = NSShadow
      public static let name = "NSShadow"
    }
    public enum ObliquenessAttribute: AttributedStringKey {
      public typealias Value = CGFloat
      public static let name = "NSObliqueness"
    }
    public enum LigatureAttribute: AttributedStringKey {
      public typealias Value = Int
      public static let name = "NSLigature"
    }
    public let font: FontAttribute
    public let foregroundColor: ForegroundColorAttribute
    public let backgroundColor: BackgroundColorAttribute
    public let paragraphStyle: ParagraphStyleAttribute
    public let kern: KernAttribute
    public let tracking: TrackingAttribute
    public let strokeColor: StrokeColorAttribute
    public let strokeWidth: StrokeWidthAttribute
    public let underlineStyle: UnderlineStyleAttribute
    public let underlineColor: UnderlineColorAttribute
    public let strikethroughStyle: StrikethroughStyleAttribute
    public let strikethroughColor: StrikethroughColorAttribute
    public let baselineOffset: BaselineOffsetAttribute
    public let shadow: ShadowAttribute
    public let obliqueness: ObliquenessAttribute
    public let ligature: LigatureAttribute
  }
  public var uiKit: UIKitAttributes.Type { UIKitAttributes.self }
}

extension AttributeDynamicLookup {
  public subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.UIKitAttributes, T>) -> T {
    self[T.self]
  }
}

extension AttributeContainer {
  public init(_ dictionary: [NSAttributedString.Key: Any]) {
    self.init()
    typealias U = AttributeScopes.UIKitAttributes
    func number(_ v: Any) -> CGFloat? {
      switch v {
      case let x as CGFloat: return x
      case let x as Double: return CGFloat(x)
      case let x as Float: return CGFloat(x)
      case let x as Int: return CGFloat(x)
      case let x as NSNumber: return CGFloat(x.doubleValue)
      default: return nil
      }
    }
    func color(_ v: Any) -> UIColor? {
      (v as? UIColor) ?? (v as? CGColor).map { UIColor(cgColor: $0) }
    }
    func underline(_ v: Any) -> NSUnderlineStyle? {
      (v as? NSUnderlineStyle) ?? (v as? Int).map { NSUnderlineStyle(rawValue: $0) }
        ?? (v as? NSNumber).map { NSUnderlineStyle(rawValue: $0.intValue) }
    }
    for (k, v) in dictionary {
      switch k {
      case .font: if let f = v as? UIFont { self[U.FontAttribute.self] = f }
      case .foregroundColor: if let c = color(v) { self[U.ForegroundColorAttribute.self] = c }
      case .backgroundColor: if let c = color(v) { self[U.BackgroundColorAttribute.self] = c }
      case .paragraphStyle: if let p = v as? NSParagraphStyle { self[U.ParagraphStyleAttribute.self] = p }
      case .kern: if let n = number(v) { self[U.KernAttribute.self] = n }
      case .tracking: if let n = number(v) { self[U.TrackingAttribute.self] = n }
      case .strokeColor: if let c = color(v) { self[U.StrokeColorAttribute.self] = c }
      case .strokeWidth: if let n = number(v) { self[U.StrokeWidthAttribute.self] = n }
      case .underlineStyle: if let u = underline(v) { self[U.UnderlineStyleAttribute.self] = u }
      case .underlineColor: if let c = color(v) { self[U.UnderlineColorAttribute.self] = c }
      case .strikethroughStyle: if let u = underline(v) { self[U.StrikethroughStyleAttribute.self] = u }
      case .strikethroughColor: if let c = color(v) { self[U.StrikethroughColorAttribute.self] = c }
      case .baselineOffset: if let n = number(v) { self[U.BaselineOffsetAttribute.self] = n }
      case .shadow: if let s = v as? NSShadow { self[U.ShadowAttribute.self] = s }
      case .obliqueness: if let n = number(v) { self[U.ObliquenessAttribute.self] = n }
      case .ligature:
        if let n = (v as? Int) ?? (v as? NSNumber)?.intValue { self[U.LigatureAttribute.self] = n }
      default: break
      }
    }
  }
}

extension AttributedString {
  var nsAttributedString: NSAttributedString {
    typealias U = AttributeScopes.UIKitAttributes
    let out = NSMutableAttributedString(string: "")
    for run in runs {
      var attrs = [NSAttributedString.Key: Any]()
      if let v = run[U.FontAttribute.self] { attrs[.font] = v }
      if let v = run[U.ForegroundColorAttribute.self] { attrs[.foregroundColor] = v }
      if let v = run[U.BackgroundColorAttribute.self] { attrs[.backgroundColor] = v }
      if let v = run[U.ParagraphStyleAttribute.self] { attrs[.paragraphStyle] = v }
      if let v = run[U.KernAttribute.self] { attrs[.kern] = v }
      if let v = run[U.TrackingAttribute.self] { attrs[.tracking] = v }
      if let v = run[U.StrokeColorAttribute.self] { attrs[.strokeColor] = v }
      if let v = run[U.StrokeWidthAttribute.self] { attrs[.strokeWidth] = v }
      if let v = run[U.UnderlineStyleAttribute.self] { attrs[.underlineStyle] = v.rawValue }
      if let v = run[U.UnderlineColorAttribute.self] { attrs[.underlineColor] = v }
      if let v = run[U.StrikethroughStyleAttribute.self] { attrs[.strikethroughStyle] = v.rawValue }
      if let v = run[U.StrikethroughColorAttribute.self] { attrs[.strikethroughColor] = v }
      if let v = run[U.BaselineOffsetAttribute.self] { attrs[.baselineOffset] = v }
      if let v = run[U.ShadowAttribute.self] { attrs[.shadow] = v }
      if let v = run[U.ObliquenessAttribute.self] { attrs[.obliqueness] = v }
      if let v = run[U.LigatureAttribute.self] { attrs[.ligature] = v }
      out.append(NSAttributedString(string: String(self[run.range].characters), attributes: attrs))
    }
    return out
  }
}

// MARK: - Laying out

/// Lines of text set within a width.
struct TextLayout {
  struct Line { let line: CTLine, x, width, top, height, baseline: CGFloat }
  private(set) var lines = [Line]()
  private(set) var size = CGSize.zero
  /// Whether some of the text was left out.
  private(set) var clipped = false
  private let shadow: NSShadow?
  private var backs = [(CGRect, CGColor)]()

  init(
    _ text: NSAttributedString, width: CGFloat, height: CGFloat = .greatestFiniteMagnitude, limit: Int = 0, mode: NSLineBreakMode? = nil,
    alignment: NSTextAlignment? = nil
  ) {
    let text = InterfaceText.translate(text)
    let whole = text.string as NSString, total = whole.length
    shadow = total > 0 ? text.attribute(.shadow, at: 0, effectiveRange: nil) as? NSShadow : nil
    guard total > 0 else { return }
    let setter = CTTypesetterCreateWithAttributedString(text)
    var at = 0, y: CGFloat = 0, wide: CGFloat = 0, newParagraph = true, gapAfter: CGFloat = 0
    var placed = [(line: CTLine, width: CGFloat, top: CGFloat, height: CGFloat, base: CGFloat, style: NSParagraphStyle, indent: CGFloat, range: NSRange)]()
    while at < total {
      let style = text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle ?? .default
      let mode = mode ?? style.lineBreakMode
      let indent = newParagraph ? style.firstLineHeadIndent : style.headIndent
      let room = max(0, (style.tailIndent > 0 ? min(width, style.tailIndent) : width + style.tailIndent) - indent)
      let last = limit > 0 && placed.count == limit - 1
      var n: Int
      if mode == .byClipping || limit == 1 || last && mode.rawValue >= 2 {
        n = CTTypesetterSuggestLineBreak(setter, at, 1e9)
      } else if mode == .byCharWrapping {
        n = CTTypesetterSuggestClusterBreak(setter, at, Double(room))
      } else {
        n = CTTypesetterSuggestLineBreak(setter, at, Double(room))
      }
      n = max(1, min(n, total - at))
      var line = CTTypesetterCreateLine(setter, CFRange(location: at, length: n))
      var up: CGFloat = 0, down: CGFloat = 0, gap: CGFloat = 0
      var w = CGFloat(CTLineGetTypographicBounds(line, &up, &down, &gap)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
      let more = last && at + n < total
      if more { clipped = true }
      if w > room + 0.01 || more && mode.rawValue >= 3 {
        clipped = true
        if mode.rawValue >= 3 {
          line = Self.shorten(text, NSRange(location: at, length: more ? total - at : n), mode, room)
          w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
      }
      var tall = up + down
      if style.lineHeightMultiple > 0 { tall *= style.lineHeightMultiple }
      if style.minimumLineHeight > 0 { tall = max(tall, style.minimumLineHeight) }
      if style.maximumLineHeight > 0 { tall = min(tall, style.maximumLineHeight) }
      let top = placed.isEmpty ? 0 : y + gapAfter + (newParagraph ? style.paragraphSpacingBefore : 0)
      if !placed.isEmpty, top + tall > height + 0.5 {
        clipped = true
        break
      }
      // Extra height goes above the letters, as in TextKit.
      placed.append((line, w, top, tall, top + tall - down, style, indent, NSRange(location: at, length: n)))
      y = top + tall
      wide = max(wide, w + indent)
      at += n
      let c = whole.character(at: at - 1)
      newParagraph = [10, 13, 0x2028, 0x2029].contains(c)
      gapAfter = gap + style.lineSpacing + (newParagraph ? style.paragraphSpacing : 0)
      if limit > 0, placed.count == limit { break }
      if at == total, newParagraph, limit == 0 || placed.count < limit { y += gapAfter + tall }
    }
    size = CGSize(width: wide, height: y)
    let span = width < 1e6 ? width : wide
    for p in placed {
      var a = alignment ?? p.style.alignment
      if a == .natural || a == .justified { a = .left }
      let x = a == .left ? p.indent : a == .right ? span - p.width : (span + p.indent - p.width) / 2
      lines.append(Line(line: p.line, x: x, width: p.width, top: p.top, height: p.height, baseline: p.base))
      let (back, top, height) = (text, p.top, p.height)
      back.enumerateAttribute(.backgroundColor, in: p.range, options: []) { v, r, _ in
        guard let c = v as? CGColorConvertible else { return }
        let l = CTLineGetOffsetForStringIndex(p.line, r.location - p.range.location, nil)
        let e = CTLineGetOffsetForStringIndex(p.line, NSMaxRange(r) - p.range.location, nil)
        backs.append((CGRect(x: x + l, y: top, width: e - l, height: height), c.cgColor))
      }
    }
  }
  private static func shorten(_ text: NSAttributedString, _ range: NSRange, _ mode: NSLineBreakMode, _ room: CGFloat) -> CTLine {
    let all = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range)), s = all.mutableString
    // A shortened line swallows line ends.
    for i in stride(from: s.length - 1, through: 0, by: -1) where [10, 13, 0x2028, 0x2029].contains(s.character(at: i)) {
      s.replaceCharacters(in: NSRange(location: i, length: 1), with: i == s.length - 1 ? "" : " ")
    }
    let n = all.length
    func attempt(_ keep: Int) -> CTLine {
      let r = NSMutableAttributedString(attributedString: all)
      var cut: NSRange
      switch mode {
      case .byTruncatingHead: cut = NSRange(location: 0, length: n - keep)
      case .byTruncatingMiddle: cut = NSRange(location: (keep + 1) / 2, length: n - keep)
      default:
        cut = NSRange(location: keep, length: n - keep)
        while cut.location > 0, s.character(at: cut.location - 1) == 32 { cut.location -= 1; cut.length += 1 }
      }
      guard cut.length > 0 else { return CTLineCreateWithAttributedString(all) }
      // Never splits a character in two.
      let a = s.rangeOfComposedCharacterSequence(at: cut.location).location
      let e = NSMaxRange(cut) >= n ? n : NSMaxRange(s.rangeOfComposedCharacterSequence(at: NSMaxRange(cut) - 1))
      r.replaceCharacters(in: NSRange(location: a, length: e - a), with: NSAttributedString(string: "\u{2026}", attributes: all.attributes(at: a, effectiveRange: nil)))
      return CTLineCreateWithAttributedString(r)
    }
    guard n > 0 else { return CTLineCreateWithAttributedString(all) }
    var lo = 0, hi = n
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if CTLineGetTypographicBounds(attempt(mid), nil, nil, nil) <= Double(room) + 0.01 { lo = mid } else { hi = mid - 1 }
    }
    return attempt(lo)
  }

  func draw(at o: CGPoint, in c: CGContext) {
    c.saveGState()
    for (r, colour) in backs {
      c.setFillColor(colour)
      c.fill(r.offsetBy(dx: o.x, dy: o.y))
    }
    if let shadow {
      c.setShadow(
        offset: shadow.shadowOffset, blur: shadow.shadowBlurRadius,
        color: (shadow.shadowColor as? CGColorConvertible)?.cgColor ?? shadow.shadowColor as? CGColor ?? CGColor(gray: 0, alpha: 1 / 3))
    }
    for l in lines {
      c.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: o.x + l.x, ty: o.y + l.baseline)
      CTLineDraw(l.line, c)
    }
    c.restoreGState()
  }
}

extension NSAttributedString {
  /// isEqual(to:) of Foundation on Windows traps as soon as both strings are the same, for example when a label with a coloured
  /// name is laid out again.
  func sameLook(as other: NSAttributedString) -> Bool {
    guard length == other.length, string == other.string else { return false }
    func same(_ a: Any, _ b: Any) -> Bool {
      if let x = a as? AnyHashable, let y = b as? AnyHashable { return x == y }
      return (a as AnyObject) === (b as AnyObject)
    }
    var at = 0
    while at < length {
      var r = NSRange(), q = NSRange()
      let x = attributes(at: at, effectiveRange: &r), y = other.attributes(at: at, effectiveRange: &q)
      guard x.count == y.count, x.allSatisfy({ k, v in y[k].map { same(v, $0) } ?? false }) else { return false }
      at = max(at + 1, min(NSMaxRange(r), NSMaxRange(q)))
    }
    return true
  }
}

// MARK: - Drawing strings

public struct NSStringDrawingOptions: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let usesLineFragmentOrigin = Self(rawValue: 1)
  public static let usesFontLeading = Self(rawValue: 2)
  public static let usesDeviceMetrics = Self(rawValue: 8)
  public static let truncatesLastVisibleLine = Self(rawValue: 32)
}
public final class NSStringDrawingContext: NSObject {
  public var minimumScaleFactor: CGFloat = 0
  public var actualScaleFactor: CGFloat { 1 }
  public var totalBounds = CGRect.zero
}
extension NSAttributedString {
  public func size() -> CGSize { TextLayout(self, width: 1e9).size }
  public func draw(at p: CGPoint) {
    if let c = UIGraphicsGetCurrentContext() { TextLayout(self, width: 1e9).draw(at: p, in: c) }
  }
  public func draw(in r: CGRect) {
    guard let c = UIGraphicsGetCurrentContext() else { return }
    c.saveGState()
    c.clip(to: r.insetBy(dx: -r.width - 1000, dy: 0))
    TextLayout(self, width: r.width, height: r.height).draw(at: r.origin, in: c)
    c.restoreGState()
  }
  public func draw(with r: CGRect, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) {
    if options.contains(.usesLineFragmentOrigin) { return draw(in: r) }
    guard let c = UIGraphicsGetCurrentContext() else { return }
    let l = TextLayout(self, width: 1e9, limit: 1)
    l.draw(at: CGPoint(x: r.minX, y: r.minY - (l.lines.first?.baseline ?? 0)), in: c)
  }
  public func boundingRect(with s: CGSize, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) -> CGRect {
    let wrap = options.contains(.usesLineFragmentOrigin)
    let l = TextLayout(self, width: wrap && s.width > 0 ? s.width : 1e9, height: wrap && s.height > 0 ? s.height : .greatestFiniteMagnitude, limit: wrap ? 0 : 1)
    return CGRect(x: 0, y: wrap ? 0 : -(l.lines.first?.baseline ?? 0), width: l.size.width, height: l.size.height)
  }
}
extension NSString {
  private func styled(_ a: [NSAttributedString.Key: Any]?) -> NSAttributedString { NSAttributedString(string: self as String, attributes: a) }
  public func size(withAttributes a: [NSAttributedString.Key: Any]? = nil) -> CGSize { styled(a).size() }
  public func draw(at p: CGPoint, withAttributes a: [NSAttributedString.Key: Any]? = nil) { styled(a).draw(at: p) }
  public func draw(in r: CGRect, withAttributes a: [NSAttributedString.Key: Any]? = nil) { styled(a).draw(in: r) }
  public func draw(
    with r: CGRect, options: NSStringDrawingOptions = [], attributes a: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?
  ) { styled(a).draw(with: r, options: options, context: context) }
  public func boundingRect(
    with s: CGSize, options: NSStringDrawingOptions = [], attributes a: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?
  ) -> CGRect { styled(a).boundingRect(with: s, options: options, context: context) }
}
/// On Apple's platforms a String reaches these through NSString.
extension String {
  public func size(withAttributes a: [NSAttributedString.Key: Any]? = nil) -> CGSize { (self as NSString).size(withAttributes: a) }
  public func draw(at p: CGPoint, withAttributes a: [NSAttributedString.Key: Any]? = nil) { (self as NSString).draw(at: p, withAttributes: a) }
  public func draw(in r: CGRect, withAttributes a: [NSAttributedString.Key: Any]? = nil) { (self as NSString).draw(in: r, withAttributes: a) }
  public func boundingRect(
    with s: CGSize, options: NSStringDrawingOptions = [], attributes a: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?
  ) -> CGRect { (self as NSString).boundingRect(with: s, options: options, attributes: a, context: context) }
}

// MARK: - Label

@preconcurrency @MainActor open class UILabel: UIView {
  private var plain: String?, rich: NSAttributedString?
  open var text: String? {
    get { rich?.string ?? plain }
    set {
      if rich == nil, newValue == plain { return }
      (plain, rich) = (newValue, nil)
      changed()
    }
  }
  open var attributedText: NSAttributedString? {
    get { rich ?? plain.map { NSAttributedString(string: $0, attributes: [.font: font!, .foregroundColor: textColor!]) } }
    set {
      if let newValue, let rich, newValue.sameLook(as: rich) { return }
      (plain, rich) = (newValue == nil ? nil : plain, newValue?.copy() as? NSAttributedString)
      changed()
    }
  }
  open var font: UIFont! = .systemFont(ofSize: 17) {
    didSet {
      if font == nil { font = .systemFont(ofSize: 17) }
      if font != oldValue { changed() }
    }
  }
  open var textColor: UIColor! = .label {
    didSet {
      if textColor == nil { textColor = .label }
      if textColor != oldValue { setNeedsDisplay() }
    }
  }
  open var textAlignment = NSTextAlignment.natural { didSet { if textAlignment != oldValue { setNeedsDisplay() } } }
  open var lineBreakMode = NSLineBreakMode.byTruncatingTail { didSet { if lineBreakMode != oldValue { changed() } } }
  open var numberOfLines = 1 { didSet { if numberOfLines != oldValue { changed() } } }
  open var adjustsFontSizeToFitWidth = false { didSet { if adjustsFontSizeToFitWidth != oldValue { setNeedsDisplay() } } }
  open var minimumScaleFactor: CGFloat = 0 { didSet { if minimumScaleFactor != oldValue { setNeedsDisplay() } } }
  open var baselineAdjustment = UIBaselineAdjustment.alignBaselines { didSet { if baselineAdjustment != oldValue { setNeedsDisplay() } } }
  open var allowsDefaultTighteningForTruncation = false
  open var adjustsFontForContentSizeCategory = false
  open var shadowColor: UIColor? { didSet { if shadowColor != oldValue { setNeedsDisplay() } } }
  open var shadowOffset = CGSize(width: 0, height: -1) { didSet { if shadowOffset != oldValue { setNeedsDisplay() } } }
  open var highlightedTextColor: UIColor? { didSet { if isHighlighted { setNeedsDisplay() } } }
  open var isHighlighted = false { didSet { if isHighlighted != oldValue, highlightedTextColor != nil { setNeedsDisplay() } } }
  open var isEnabled = true { didSet { if isEnabled != oldValue { setNeedsDisplay() } } }
  open var preferredMaxLayoutWidth: CGFloat = 0 { didSet { if preferredMaxLayoutWidth != oldValue { invalidateIntrinsicContentSize() } } }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    prepare()
  }
  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    prepare()
  }
  private func prepare() {
    isUserInteractionEnabled = false
    contentMode = .redraw
    hugging = (UILayoutPriority(251), UILayoutPriority(251))
  }
  private func changed() {
    measured = nil
    setNeedsDisplay()
    invalidateIntrinsicContentSize()
  }

  /// The text with the label's settings filled in where it has none of its own.
  private func styled(colour: UIColor?, scale: CGFloat) -> NSAttributedString? {
    guard let s = rich ?? plain.map({ NSAttributedString(string: $0) }), s.length > 0 else { return nil }
    let m = NSMutableAttributedString(attributedString: s)
    m.enumerateAttributes(in: NSRange(location: 0, length: s.length), options: []) { a, r, _ in
      var add = [NSAttributedString.Key: Any]()
      if a[.font] == nil { add[.font] = scale == 1 ? font! : font.withSize(font.pointSize * scale) }
      else if scale != 1, let f = a[.font] as? UIFont { add[.font] = f.withSize(f.pointSize * scale) }
      if scale != 1, let k = (a[.kern] as? NSNumber)?.doubleValue ?? (a[.kern] as? CGFloat).map(Double.init) { add[.kern] = k * Double(scale) }
      if let colour, a[.foregroundColor] == nil && a[NSAttributedString.Key(kCTForegroundColorAttributeName)] == nil { add[.foregroundColor] = colour }
      if !add.isEmpty { m.addAttributes(add, range: r) }
    }
    return m
  }
  private func lay(_ s: NSAttributedString, _ size: CGSize) -> TextLayout {
    TextLayout(s, width: size.width, height: size.height, limit: numberOfLines, mode: rich == nil || numberOfLines == 1 ? lineBreakMode : nil, alignment: textAlignment == .natural ? nil : textAlignment)
  }
  private var measured: (CGSize, CGSize)?
  open override func sizeThatFits(_ size: CGSize) -> CGSize {
    let room = CGSize(width: size.width > 0 ? size.width : 1e9, height: .greatestFiniteMagnitude)
    if let (r, s) = measured, r == room { return s }
    guard let t = styled(colour: nil, scale: 1) else { return .zero }
    let u = lay(t, room).size, k = ScreenInfo.scale
    let s = CGSize(width: min(room.width, (u.width * k - 0.01).rounded(.up) / k), height: (u.height * k - 0.01).rounded(.up) / k)
    measured = (room, s)
    return s
  }
  open override var intrinsicContentSize: CGSize {
    sizeThatFits(CGSize(width: numberOfLines == 1 ? 0 : preferredMaxLayoutWidth, height: 0))
  }
  open func textRect(forBounds b: CGRect, limitedToNumberOfLines n: Int) -> CGRect {
    guard let t = styled(colour: nil, scale: 1) else { return CGRect(origin: b.origin, size: .zero) }
    let s = TextLayout(t, width: b.width, height: b.height, limit: n, mode: rich == nil ? lineBreakMode : nil).size
    return CGRect(x: b.minX, y: b.minY + max(0, (b.height - s.height) / 2), width: min(b.width, s.width.rounded(.up)), height: s.height.rounded(.up))
  }
  open func drawText(in r: CGRect) {
    guard let c = UIGraphicsGetCurrentContext() else { return }
    var colour: UIColor = isHighlighted ? highlightedTextColor ?? textColor : textColor
    if !isEnabled { colour = colour.withAlphaComponent(colour.cgColor.alpha * 0.4) }
    guard var t = styled(colour: colour, scale: 1) else { return }
    var l = lay(t, r.size), full: CGFloat?
    if adjustsFontSizeToFitWidth, l.clipped || l.size.width > r.width {
      let first = l
      // Halving finds the largest size that fits, to within a hundredth.
      var lo = max(0.1, minimumScaleFactor), hi: CGFloat = 1
      func fits(_ k: CGFloat) -> Bool {
        t = styled(colour: colour, scale: k)!
        l = lay(t, r.size)
        return !l.clipped && l.size.width <= r.width + 0.01
      }
      if fits(lo) {
        while hi - lo > 0.01 { let m = (lo + hi) / 2; if fits(m) { lo = m } else { hi = m } }
        _ = fits(lo)
      }
      if baselineAdjustment != .alignCenters, l.lines.count == 1, let a = first.lines.first {
        full = r.minY + (r.height - first.size.height) / 2 + a.baseline
      }
    }
    var o = CGPoint(x: r.minX, y: r.minY + max(0, (r.height - l.size.height) / 2))
    if let full { o.y = full - l.lines[0].baseline } else { o.y = (o.y * layer.contentsScale).rounded() / layer.contentsScale }
    if let shadowColor {
      c.saveGState()
      c.setShadow(offset: shadowOffset, blur: 0, color: shadowColor.cgColor)
      l.draw(at: o, in: c)
      c.restoreGState()
    } else {
      l.draw(at: o, in: c)
    }
  }
  open override func draw(_ rect: CGRect) { if text?.isEmpty == false { drawText(in: bounds) } }
  override func traitsChanged(_ old: UITraitCollection) {
    super.traitsChanged(old)
    changed()
  }
}
