import CoreGraphics
import CoreText
import Foundation
import ImageIO

#if canImport(UIKit)
  import UIKit
#endif

final class ContestPainting {
  struct Subject: Equatable {
    let species: Int32
    let personality, trainer: UInt32
    let category: Int
  }

  struct Page {
    let subject: Subject
    let print: CGImage
    let lines: [String]
    let fade: Int
    let ready: Bool
  }

  private lazy var catalog = SpeciesAppearance.Catalog(
    directory: RealPokemon.dex(content))
  private(set) var page: Page?
  private var dismiss = false

  func sample() {
    var s = ContestPaintingState()
    guard contestPaintingRead(&s) else { return reset() }
    let subject = Subject(
      species: s.species, personality: s.personality, trainer: s.trainer,
      category: Int(s.category))
    let art: CGImage
    if let page, page.subject == subject {
      art = page.print
    } else {
      reset()
      guard let image = subject.render(catalog) else { return }
      art = image
    }
    func line<T>(_ field: T) -> String {
      withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    let lines = [line(s.first), line(s.second)].filter { !$0.isEmpty }
    if !s.ready || page?.lines != lines { dismiss = false }
    page = Page(subject: subject, print: art, lines: lines, fade: Int(s.fade), ready: s.ready)
  }

  func reset() {
    page = nil
    dismiss = false
  }

  func back() { dismiss = page?.ready == true }

  func input(_ pad: Pad) -> Pad {
    defer { dismiss = false }
    guard dismiss, pad.keys == 0, pad.digital == 0, pad.taps == 0 else { return pad }
    return Pad(taps: 2)
  }
}

private func pigment(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

extension ContestPainting.Subject {
  func render(_ catalog: SpeciesAppearance.Catalog?) -> CGImage? {
    let rare = SpeciesAppearance.isShiny(personality: personality, trainerID: trainer)
    guard let pack = catalog?.lookup(species, personality: personality, shiny: rare),
      let source = CGImageSourceCreateWithURL(
        pack.directory.appendingPathComponent("face.png") as CFURL, nil),
      let face = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return paint(face)
  }

  // Print once per winner. Only the transparent face comes from the dex pack.
  // Work y-up here so the portrait and the mat share one image transform.
  fileprivate func paint(_ face: CGImage) -> CGImage? {
    let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
    guard
      let c = CGContext(
        data: nil, width: 768, height: 768, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap)
    else { return nil }
    c.scaleBy(x: 3, y: 3)
    let ink = pigment(0x101d37)
    let gold = pigment(0xffcf75)
    let paper = pigment(0xfff2cd)
    let hue = [0xd94132, 0x3772ce, 0xe8568a, 0x008779, 0xb16629][category]
    let frame = CGRect(x: 0, y: 0, width: 256, height: 256)
    func mat(_ inset: CGFloat, _ color: CGColor) {
      c.setFillColor(color)
      c.fill(frame.insetBy(dx: inset, dy: inset))
    }
    mat(0, ink)
    mat(2, gold)
    mat(4, pigment(0x784439))
    mat(7, paper)
    mat(9, ink)
    mat(11, pigment(hue))
    for x in [7, 249] {
      for y in [7, 249] {
        c.setFillColor(gold)
        c.fillEllipse(in: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
      }
    }
    c.clip(to: frame.insetBy(dx: 11, dy: 11))
    c.setFillColor(pigment(0xffefbb, 0.56))
    c.fillEllipse(in: CGRect(x: 27, y: 22, width: 198, height: 198))
    c.saveGState()
    c.translateBy(x: 128, y: 124)
    c.setStrokeColor(pigment(0xfff3dc, 0.65))
    c.setLineWidth(2)
    switch category {
    case 0:  // Speed lines
      for _ in 0..<24 {
        c.rotate(by: .pi / 12)
        c.move(to: CGPoint(x: -6, y: 180))
        c.addLine(to: CGPoint(x: 0, y: 64))
        c.addLine(to: CGPoint(x: 12, y: 180))
        c.fillPath()
      }
    case 1:  // Scalloped waves
      for row in -5...5 {
        for x in -3...3 {
          for r in [20, 25, 30] {
            c.addArc(
              center: CGPoint(x: x * 60 + (row & 1) * 30, y: row * 26),
              radius: CGFloat(r), startAngle: 0, endAngle: .pi, clockwise: false)
            c.strokePath()
          }
        }
      }
    case 2:  // Five-petal blossoms
      for row in -3...3 {
        for x in -3...3 {
          c.saveGState()
          c.translateBy(x: CGFloat(x * 46 + (row & 1) * 23), y: CGFloat(row * 42))
          for _ in 0..<5 {
            c.rotate(by: .pi * 2 / 5)
            c.fillEllipse(in: CGRect(x: -4, y: 2, width: 8, height: 12))
          }
          c.restoreGState()
        }
      }
    case 3:  // Engraved lattice
      c.rotate(by: .pi / 4)
      for _ in 0..<2 {
        c.rotate(by: .pi / 2)
        for x in stride(from: -160, through: 160, by: 28) {
          c.stroke(CGRect(x: x, y: -180, width: 5, height: 360))
        }
      }
    default:  // Broad dry strokes
      c.rotate(by: -.pi / 5)
      for y in stride(from: -160, through: 160, by: 32) {
        c.fill(CGRect(x: -180, y: y, width: 360, height: 11))
        c.fill(CGRect(x: -180, y: y + 13, width: 360, height: 2))
      }
    }
    c.restoreGState()

    // Register a dark keyline underneath the colour plate.
    let box = frame.insetBy(dx: 11, dy: 11)
    c.saveGState()
    c.clip(to: box.offsetBy(dx: -3, dy: -3), mask: face)
    mat(0, ink)
    c.restoreGState()
    c.draw(face, in: box)
    c.clip(to: box, mask: face)
    c.setBlendMode([.hardLight, .softLight, .screen, .color, .multiply][category])
    mat(0, pigment(hue, category == 3 ? 0.7 : 0.32))
    c.setBlendMode(.multiply)
    c.setFillColor(pigment(0x423043, category == 4 ? 0.26 : 0.09))
    c.rotate(by: .pi / 5)
    for y in stride(from: -160, through: 240, by: 3) {
      c.fill(CGRect(x: 0, y: CGFloat(y), width: 370, height: 0.7))
    }
    return c.makeImage()
  }
}

extension ContestPainting.Page {
  func draw(in c: CGContext, bounds: CGRect) {
    c.saveGState()
    defer { c.restoreGState() }
    let night = pigment(0x091326)
    c.setFillColor(night)
    c.fill(bounds)
    let width = bounds.width - 32
    let size = min(21, bounds.height * 0.058, width / 18)
    let label = lines.isEmpty ? 0 : size * CGFloat(lines.count + 1) * 1.25
    let side = min(width, bounds.height - label - 36, 530)
    guard side > 0 else { return }
    c.translateBy(x: bounds.midX, y: bounds.midY + (side - label) / 2)
    c.scaleBy(x: 1, y: -1)
    c.draw(print, in: CGRect(x: -side / 2, y: 0, width: side, height: side))
    for (i, text) in lines.enumerated() {
      let font = CTFontCreateWithName("AvenirNextCondensed-HeavyItalic" as CFString, size, nil)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): pigment(i == 0 ? 0xfff2cd : 0x83f6da),
          ]))
      let length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
      c.saveGState()
      c.translateBy(x: 0, y: -size * (1.65 + CGFloat(i) * 1.25))
      c.scaleBy(x: min(1, width / max(1, length)), y: 1)
      c.textMatrix = .identity
      c.textPosition = CGPoint(x: -length / 2, y: 0)
      CTLineDraw(line, c)
      c.restoreGState()
    }
    c.setFillColor(pigment(0x091326, min(1, CGFloat(fade) / 16)))
    c.fill(c.boundingBoxOfClipPath)
  }
}

#if canImport(UIKit)
  final class ContestPaintingHUD: UIControl {
    private weak var model: ContestPainting?
    private var page: ContestPainting.Page?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityHint = "Return"
      addAction(UIAction { [weak self] _ in self?.model?.back() }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }

    func arrange(_ layout: Layout, available: CGRect) {
      frame = layout.screen.intersection(available)
    }

    func update(_ model: ContestPainting?) {
      self.model = model
      let next = model?.page
      guard
        page?.print !== next?.print || page?.fade != next?.fade || page?.ready != next?.ready
          || page?.lines != next?.lines
      else { return }
      page = next
      isHidden = next == nil
      isEnabled = next?.ready == true
      accessibilityLabel = next?.lines.joined(separator: ". ")
      if accessibilityLabel == "" { accessibilityLabel = "Contest portrait" }
      setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
      if let c = UIGraphicsGetCurrentContext() { page?.draw(in: c, bounds: bounds) }
    }
  }
#endif
