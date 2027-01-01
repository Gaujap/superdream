// The pause menu of the Windows host, in the look of the title's own menus. The host moves the cursor and owns the values.
import Foundation
import MetalCore
import UIKit

private let chalk = UIColor(red: 1, green: 0.977, blue: 0.916, alpha: 1)
private let yellow = UIColor(red: 1, green: 0.812, blue: 0.295, alpha: 1)
private func type(_ size: CGFloat) -> UIFont { UIFont(name: "AvenirNextCondensed-HeavyItalic", size: size) ?? .boldSystemFont(ofSize: size) }

public struct PauseItem {
  public let title: String
  /// Nil for a command. Otherwise the choice that left and right change.
  public var value: String?
  public init(_ title: String, _ value: String? = nil) { (self.title, self.value) = (title, value) }
}

private final class PauseRow: UIView {
  let title = UILabel(), value = UILabel()
  var selected = false { didSet { if selected != oldValue { setNeedsDisplay() } } }
  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    contentMode = .redraw
    for l in [title, value] {
      l.textColor = chalk
      l.adjustsFontSizeToFitWidth = true
      addSubview(l)
    }
    value.textAlignment = .right
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    let w = bounds.width, h = bounds.height
    (title.font, value.font) = (type(min(25, h * 0.5)), type(min(21, h * 0.43)))
    title.frame = CGRect(x: 26, y: 0, width: w * (value.text == nil ? 0.85 : 0.5), height: h - 2)
    value.frame = CGRect(x: w * 0.52, y: 0, width: w * 0.48 - 28, height: h - 2)
  }
  override func draw(_ rect: CGRect) {
    let w = bounds.width, h = bounds.height
    guard w > 50, h > 16, let c = UIGraphicsGetCurrentContext() else { return }
    let p = UIBezierPath()
    p.move(to: CGPoint(x: 13, y: 4))
    p.addQuadCurve(to: CGPoint(x: w - 3, y: 1), controlPoint: CGPoint(x: w * 0.42, y: 0))
    p.addLine(to: CGPoint(x: w - 9, y: h * 0.36))
    p.addLine(to: CGPoint(x: w - 6, y: h * 0.33))
    p.addLine(to: CGPoint(x: w - 15, y: h - 6))
    p.addQuadCurve(to: CGPoint(x: 2, y: h - 2), controlPoint: CGPoint(x: w * 0.44, y: h - 4))
    p.addLine(to: CGPoint(x: 7, y: h * 0.68))
    p.addLine(to: CGPoint(x: 4, y: h * 0.7))
    p.close()
    let colors = selected
      ? [UIColor(red: 1, green: 0.25, blue: 0.18, alpha: 1), UIColor(red: 0.84, green: 0.044, blue: 0.18, alpha: 1)]
      : [UIColor(red: 0.055, green: 0.119, blue: 0.173, alpha: 0.97), UIColor(red: 0.027, green: 0.055, blue: 0.097, alpha: 0.96)]
    c.saveGState()
    p.addClip()
    if let g = CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil) {
      c.drawLinearGradient(g, start: .zero, end: CGPoint(x: w * 0.69, y: h), options: .drawsAfterEndLocation)
    }
    c.restoreGState()
  }
}

@MainActor public final class PausePanel: UIView {
  private let heading = UILabel(), hint = UILabel()
  private var rows = [PauseRow]()
  public private(set) var cursor = 0
  public private(set) var items = [PauseItem]()
  /// A row that the mouse pressed.
  public var pressed: ((Int, Bool) -> Void)?

  public init(_ title: String, _ hint: String) {
    super.init(frame: .zero)
    backgroundColor = UIColor(red: 0.01, green: 0.02, blue: 0.05, alpha: 0.72)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    heading.text = title.uppercased()
    heading.textColor = yellow
    self.hint.text = hint
    self.hint.textColor = chalk.withAlphaComponent(0.75)
    self.hint.textAlignment = .center
    self.hint.numberOfLines = 2
    for l in [heading, self.hint] { addSubview(l) }
  }
  required init?(coder: NSCoder) { fatalError() }

  public func show(_ items: [PauseItem], cursor: Int) {
    self.items = items
    self.cursor = max(0, min(items.count - 1, cursor))
    while rows.count < items.count { let r = PauseRow(); rows.append(r); addSubview(r) }
    for (i, r) in rows.enumerated() {
      r.isHidden = i >= items.count
      guard i < items.count else { continue }
      r.title.text = items[i].title
      r.value.text = items[i].value.map { "‹  \($0)  ›" }
      r.value.textColor = i == self.cursor ? chalk : yellow
      r.selected = i == self.cursor
    }
    setNeedsLayout()
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    let w = min(470, bounds.width - 40), x = (bounds.width - w) / 2
    let shown = CGFloat(max(1, items.count)), h = min(44, (bounds.height - 110) / shown)
    let top = (bounds.height - h * shown) / 2 + 8
    heading.font = type(34)
    heading.frame = CGRect(x: x + 14, y: top - 48, width: w, height: 42)
    hint.font = UIFont.systemFont(ofSize: 13)
    hint.frame = CGRect(x: 20, y: top + h * shown + 8, width: bounds.width - 40, height: 36)
    for (i, r) in rows.enumerated() where i < items.count { r.frame = CGRect(x: x, y: top + CGFloat(i) * h, width: w, height: h - 3) }
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let t = touches.first else { return }
    let at = t.location(in: self)
    if let i = rows.firstIndex(where: { !$0.isHidden && $0.frame.contains(at) }) {
      pressed?(i, at.x < rows[i].frame.minX + rows[i].frame.width * 0.68)
    }
  }
}

/// The picture settings of the host. Shadows are only read while a game opens.
@MainActor public func hostQuality(detail: Double, shadows: Double?, rate: Int) {
  RenderQuality.detail = detail
  if let shadows { RenderQuality.shadows = shadows }
  (RenderQuality.rate, RenderQuality.steady) = (rate, rate > 120)
}
