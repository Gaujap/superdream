import CoreGraphics
import CoreText
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

// The painting viewer owns its own callback. This panel owns only the
// interaction with the frame or the artist, including the two palette waits.
final class ContestGallery {
  struct Page {
    let state: ContestGalleryState
    let image: CGImage?
    let text: String
    let answers: [String]

    func answer(_ index: Int, in bounds: CGRect) -> CGRect {
      let width = min(180, (bounds.width - 36) / 2)
      return CGRect(
        x: bounds.midX + (index == 0 ? -width - 4 : 4), y: bounds.maxY - 56,
        width: width, height: 46)
    }
  }

  private lazy var catalog = SpeciesAppearance.Catalog(
    directory: RealPokemon.dex(content))
  private var subject: ContestPainting.Subject?
  private(set) var page: Page?
  private var target: Int32?
  private var press = false, tap = false

  func sample() {
    var s = ContestGalleryState()
    guard contestGalleryRead(&s) else { return reset() }
    let next = ContestPainting.Subject(
      species: s.species, personality: s.personality, trainer: s.trainer, category: Int(s.category))
    if subject != next { reset() }
    var image: CGImage?
    if s.species > 0 && !s.covered {
      image = page?.image ?? next.render(catalog)
      guard image != nil else { return reset() }
    }
    if !s.speaking || s.waiting { press = false }
    if !s.speaking { tap = false }
    if s.choice < 0 { target = nil }
    func string<T>(_ value: T) -> String {
      withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    subject = next
    page = Page(
      state: s, image: image, text: string(s.text),
      answers: string(s.answers).split(separator: " ").map(String.init))
  }

  func reset() {
    page = nil
    subject = nil
    cancel()
  }

  private func cancel() {
    press = false
    tap = false
    target = nil
  }

  func down() {
    guard page?.state.speaking == true else { return }
    press = true
    tap = true
  }

  func up() { press = false }

  func choose(_ point: CGPoint, in bounds: CGRect) {
    guard let page, page.state.choice >= 0, target == nil else { return }
    for i in page.answers.indices where page.answer(i, in: bounds).contains(point) {
      target = Int32(i)
    }
  }

  func input(_ pad: Pad) -> Pad {
    guard let s = page?.state, pad.keys | pad.taps | pad.digital == 0 else {
      cancel()
      return pad
    }
    if let target, s.choice >= 0 {
      guard s.ready && s.held == 0 else { return pad }
      if target != s.choice { return Pad(taps: target < s.choice ? 64 : 128) }
      cancel()
      return Pad(taps: 1)
    }
    if s.speaking && (tap || press) {
      if s.waiting && s.held & 1 != 0 { return pad }
      tap = false
      return Pad(keys: 1)
    }
    return pad
  }
}

extension ContestGallery.Page {
  func draw(in c: CGContext, bounds: CGRect) {
    c.saveGState()
    defer { c.restoreGState() }
    c.clip(to: bounds)
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
      CGColor(
        red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    let ink = color(0x101d37)
    let paper = color(0xfff2cd)
    let gold = color(0xffcf75)
    func slab(_ box: CGRect, _ dye: CGColor, _ radius: CGFloat = 0) {
      c.setFillColor(dye)
      c.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
      c.fillPath()
    }
    func type(_ text: String, _ box: CGRect, _ size: CGFloat, _ dye: CGColor) {
      let font = CTFontCreateWithName("AvenirNext-DemiBold" as CFString, size, nil)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): dye,
          ]))
      let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
      c.saveGState()
      c.translateBy(x: box.midX, y: box.midY + size * 0.33)
      c.scaleBy(x: min(1, box.width / max(1, width)), y: -1)
      c.textMatrix = .identity
      c.textPosition = CGPoint(x: -width / 2, y: 0)
      CTLineDraw(line, c)
      c.restoreGState()
    }

    let panel = CGRect(
      x: bounds.minX + 12, y: bounds.maxY - (answers.isEmpty ? 88 : 142),
      width: bounds.width - 24, height: 76)
    let stage = CGRect(
      x: bounds.minX, y: bounds.minY, width: bounds.width,
      height: max(30, panel.minY - bounds.minY))
    slab(bounds, ink)
    slab(stage, color(state.artist ? 0x315464 : 0x36516e))
    for i in -4...4 {
      let x = stage.midX + CGFloat(i) * 88
      slab(
        CGRect(x: x - 42, y: stage.minY, width: 84, height: stage.height), color(0xffffff, 0.055))
    }
    let floor = stage.maxY - stage.height * 0.16
    slab(CGRect(x: stage.minX, y: floor, width: stage.width, height: stage.maxY - floor), ink)
    slab(CGRect(x: stage.minX, y: floor, width: stage.width, height: 3), gold)
    // The artist carries the canvas towards the player, then away down
    // the aisle. Distance comes from both live sprite centres.
    let depth = state.artist ? min(1, max(0, CGFloat(state.distance - 1) / 7)) : 0
    let side = min(410, stage.width * 0.76, stage.height * 0.72) * (1 - depth * 0.45)
    c.saveGState()
    c.translateBy(x: stage.midX, y: stage.midY - stage.height * 0.025)
    c.scaleBy(x: side / 200, y: side / 200)
    let frame = CGRect(x: -100, y: -100, width: 200, height: 200)
    let accent = color([0xd94132, 0x3772ce, 0xe8568a, 0x008779, 0xf6bf39][Int(state.category)])
    if state.artist {
      for direction: CGFloat in [-1, 1] {
        c.saveGState()
        c.rotate(by: direction * -0.22)
        slab(CGRect(x: direction * 38 - 6, y: -110, width: 12, height: 242), color(0xb96d3e), 4)
        c.restoreGState()
      }
      slab(CGRect(x: -116, y: 99, width: 232, height: 10), gold, 3)
    }
    slab(frame.offsetBy(dx: 5, dy: 7), color(0x091326, 0.6), 3)
    if let image {
      c.saveGState()
      c.scaleBy(x: 1, y: -1)
      c.draw(image, in: frame)
      c.restoreGState()
    } else {
      slab(frame, ink)
      slab(frame.insetBy(dx: 2, dy: 2), gold)
      slab(frame.insetBy(dx: 6, dy: 6), color(0x784439))
      slab(frame.insetBy(dx: 10, dy: 10), state.covered ? color(0xb96d3e) : paper)
      if state.covered {
        c.rotate(by: -.pi / 4)
        slab(CGRect(x: -122, y: -6, width: 244, height: 12), color(0x784439), 3)
      } else {
        slab(frame.insetBy(dx: 9, dy: 9), accent)
        slab(frame.insetBy(dx: 14, dy: 14), paper)
        for _ in 0..<4 {
          c.rotate(by: .pi / 2)
          slab(CGRect(x: -95, y: -95, width: 23, height: 23), gold, 5)
          slab(CGRect(x: -92, y: -92, width: 17, height: 17), accent, 8)
        }
      }
    }
    if state.award {
      c.translateBy(x: 83, y: 58)
      for angle: CGFloat in [-0.24, 0.24] {
        c.saveGState()
        c.rotate(by: angle)
        slab(CGRect(x: -6, y: 5, width: 12, height: 34), accent, 2)
        c.restoreGState()
      }
      slab(CGRect(x: -20, y: -20, width: 40, height: 40), ink, 20)
      slab(CGRect(x: -18, y: -18, width: 36, height: 36), gold, 18)
      slab(CGRect(x: -14, y: -14, width: 28, height: 28), accent, 14)
      c.rotate(by: .pi / 4)
      slab(CGRect(x: -7, y: -7, width: 14, height: 14), paper, 2)
    }
    c.restoreGState()
    if !text.isEmpty {
      slab(panel, paper, 12)
      let lines = text.components(separatedBy: "\n")
      let h = 54 / CGFloat(lines.count)
      for (i, line) in lines.enumerated() {
        type(
          line,
          CGRect(
            x: panel.minX + 16, y: panel.minY + 10 + CGFloat(i) * h,
            width: panel.width - 32, height: h), 18, ink)
      }
      if state.waiting {
        slab(CGRect(x: panel.maxX - 22, y: panel.maxY - 14, width: 12, height: 5), ink, 2)
      }
    }
    for (i, label) in answers.enumerated() {
      let box = answer(i, in: bounds)
      slab(box, i == state.choice ? gold : paper, 12)
      type(label, box.insetBy(dx: 6, dy: 0), 18, ink)
    }
    slab(bounds, color(0x091326, CGFloat(state.fade) / 16))
  }
}

#if canImport(UIKit)
  final class ContestGalleryHUD: UIControl {
    private weak var model: ContestGallery?
    private var choosing = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      contentMode = .redraw
      addAction(UIAction { [weak self] _ in self?.model?.down() }, for: .touchDown)
      addAction(
        UIAction { [weak self] _ in self?.model?.up() },
        for: [.touchCancel, .touchUpInside, .touchUpOutside])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      choosing = (model?.page?.state.choice ?? -1) >= 0
      return super.beginTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
      if choosing, let touch { model?.choose(touch.location(in: self), in: bounds) }
      super.endTracking(touch, with: event)
    }

    func arrange(_ layout: Layout, available: CGRect) {
      frame = layout.screen.intersection(available)
    }

    func update(_ model: ContestGallery?) {
      self.model = model
      isHidden = model?.page == nil
      if !isHidden { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
      if let c = UIGraphicsGetCurrentContext() { model?.page?.draw(in: c, bounds: bounds) }
    }
  }
#endif
