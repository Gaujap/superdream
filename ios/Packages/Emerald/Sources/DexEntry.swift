import CoreGraphics
import CoreText
import Foundation
import ImageIO

#if canImport(UIKit)
  import UIKit
#endif

// The capture script owns registration. In particular the returning sprite
// still belongs here after the windows and their task have been freed.
final class DexEntry {
  struct Page {
    let state: DexEntryState
    let face: CGImage
    let start: UInt32

    var age: UInt32 { state.frame &- start }
    var ready: Bool { state.registration.ready && state.registration.held == 0 }
    var name: String { Duel.text(state.registration.subject) }
    var heading: String { Duel.text(state.heading) }
    var number: String { String(format: "№%03d", state.registration.number) }
    var category: String {
      let kind = Duel.text(state.registration.category), pokemon = Duel.text(state.suffix)
      return Speech.french ? pokemon + " " + kind : kind + " " + pokemon
    }
    var types: String {
      [Duel.text(state.primary), Duel.text(state.secondary)].filter { !$0.isEmpty }.joined(
        separator: " / ")
    }
    var height: String {
      let n = state.registration.inches
      return String(format: "%d′%02d″", n / 12, n % 12)
    }
    var weight: String {
      let n = state.registration.tenthsLb
      return "\(n / 10).\(n % 10) " + Duel.text(state.pounds)
    }
    var lines: [String] { Duel.text(state.text).components(separatedBy: "\n") }
    var stats: [DexEntryStat] {
      [
        state.health, state.attack, state.defense, state.specialAttack, state.specialDefense,
        state.speed,
      ]
    }
    var spoken: String {
      let feet = state.registration.inches / 12
      let inches = state.registration.inches % 12
      let measure =
        "\(feet) \(feet == 1 ? "foot" : "feet") \(inches) \(inches == 1 ? "inch" : "inches")"
      let body = Duel.text(state.text).replacingOccurrences(of: "-\n", with: "-")
        .replacingOccurrences(of: "\n", with: " ")
      let detail = stats.enumerated().map { i, stat in
        Duel.text(stat.label) + " " + (i == 0 ? "\(state.hp) of " : "") + String(stat.value)
      }
      return
        ([
          "Number \(state.registration.number)", category, types, "Level \(state.level)",
          "Height " + measure, "Weight " + weight,
        ] + detail + [body]).joined(separator: ", ")
    }
  }

  private(set) var page: Page?
  var visible: Bool { page != nil }
  private var pending: Int32 = 0

  // Load the same painted bust as Party. Never substitute the regular bust
  // for a shiny or another Unown letter. The live OBJ has the exact palette.
  private func portrait(_ s: DexEntryState) -> CGImage? {
    let id = s.registration.species
    let shiny = SpeciesAppearance.isShiny(personality: s.personality, trainerID: s.trainerID)
    var paths = [URL]()
    if shiny || id == 201 {
      if let look = Duel.catalog?.lookup(id, personality: s.personality, shiny: shiny) {
        paths.append(look.directory.appendingPathComponent("face.png"))
      }
    } else {
      paths.append(content.appendingPathComponent("dex/\(id)/face.png"))
      paths.append(content.appendingPathComponent("rescue/face\(id).png"))
    }
    for url in paths where FileManager.default.fileExists(atPath: url.path) {
      if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let art = CGImageSourceCreateImageAtIndex(source, 0, nil)
      {
        return art
      }
    }
    var pixels = [UInt32](repeating: 0, count: 4096)
    guard openingFront(id, &pixels), pixels.contains(where: { $0 != 0 }),
      let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData)
    else { return nil }
    return CGImage(
      width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  func sample() {
    var s = DexEntryState()
    guard dexEntryRead(&s) else {
      reset()
      return
    }
    if let old = page, s.frame &- old.state.frame <= 3,
      s.personality == old.state.personality, s.trainerID == old.state.trainerID,
      s.registration.species == old.state.registration.species
    {
      page = Page(state: s, face: old.face, start: old.start)
    } else {
      reset()
      guard let face = portrait(s) else { return }
      // A cold restore at the prompt or halfway home is already past the reveal.
      let elapsed = s.registration.ready || s.leaving ? UInt32(36) : 0
      page = Page(state: s, face: face, start: s.frame &- elapsed)
    }
    if page?.ready != true { pending = 0 }
  }

  func reset() {
    pending = 0
    page = nil
  }

  @discardableResult
  fileprivate func advance(back: Bool = false) -> Bool {
    guard page?.ready == true, pending == 0 else { return false }
    pending = back ? 2 : 1
    return true
  }

  func input(_ pad: Pad) -> Pad {
    defer { pending = 0 }
    guard pending != 0, page?.ready == true, pad.keys | pad.taps | pad.digital == 0 else {
      return pad
    }
    var next = pad
    next.taps = pending
    return next
  }
}

private struct EntryLayout {
  let card, banner, portrait, facts, stats, paper: CGRect

  init(_ safe: CGRect) {
    let w = min(680, safe.width - 12, safe.height * 1.78)
    let h = min(720, safe.height - 8, w * 1.4)
    card = CGRect(x: safe.midX - w / 2, y: safe.midY - h / 2, width: w, height: h)
    let mast = min(w * 0.15, h * 0.133)
    let band = min(w * 0.19, h * 0.174)
    let foot = min(w * 0.35, h * 0.294)
    banner = CGRect(x: card.minX, y: card.minY, width: w, height: mast)
    paper = CGRect(x: card.minX, y: card.maxY - foot, width: w, height: foot)
    stats = CGRect(x: card.minX, y: paper.minY - band, width: w, height: band)
    let room = stats.minY - banner.maxY
    let size = min(w * 0.43, room)
    let cx = card.minX + w * 0.222
    let cy = banner.maxY + room / 2
    portrait = CGRect(x: cx - size / 2, y: cy - size / 2, width: size, height: size)
    let height = min(room, w * 0.46)
    facts = CGRect(x: card.minX + w * 0.453, y: cy - height / 2, width: w * 0.515, height: height)
  }
}

// Timed entirely in cartridge frames. Only the independent glints and
// breathing loop repeat. Moving back to battle follows the actual OBJ.
private struct EntryMotion {
  let reveal, slide, bars, travel, lift, turn, pulse, scale, light: CGFloat

  init(_ page: DexEntry.Page, reduced: Bool) {
    func ease(_ x: CGFloat) -> CGFloat {
      let t = min(1, max(0, x))
      return t * t * (3 - 2 * t)
    }
    let t = CGFloat(page.age)
    let progress = CGFloat(page.state.registration.exitProgress)
    let enter = reduced ? 1 : ease((t + 3) / 21)
    let leave = ease(progress / 0.61)
    reveal = enter * (1 - leave)
    slide = reduced ? 0 : 1 - reveal
    bars = reduced ? 1 : ease(t / 24) * (1 - leave)
    travel = reduced ? 0 : ease(progress)
    light = CGFloat(page.state.registration.opacity)
    let breath = reduced ? 0 : sin(t * .pi / 81) * (1 - travel)
    let spring = reduced ? 0 : sin(.pi * ease((t - 8) / 23)) * (1 - travel)
    lift = 0.015 * breath + 0.031 * spring
    turn = 0.022 * breath - 0.22 * (1 - enter) + 0.035 * spring
    scale = 0.72 + enter * 0.28 + spring * 0.044 - travel * 0.19
    pulse = reduced ? 0 : sin(t * .pi / 44)
  }

  func medal(in layout: EntryLayout) -> CGRect {
    let p = layout.portrait
    let card = layout.card
    return p.offsetBy(dx: (card.midX - p.midX) * travel, dy: (card.midY - p.midY) * travel)
  }
}

private struct EntryInk {
  let c: CGContext
  let page: DexEntry.Page
  let motion: EntryMotion
  private let ink = 0x081524, cream = 0xfff7df, gold = 0xffd052, mint = 0x85f5cd
  private let display = "AvenirNextCondensed-HeavyItalic"
  private let bold = "AvenirNext-Bold"
  private let narrow = "AvenirNextCondensed-Bold"

  private func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
      red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
      blue: CGFloat(rgb & 255) / 255, alpha: alpha)
  }

  private func wash(_ r: CGRect, _ a: Int, _ b: Int) {
    let gradient = CGGradient(
      colorsSpace: nil, colors: [color(a), color(b)] as CFArray, locations: nil)!
    c.drawLinearGradient(
      gradient, start: r.origin, end: CGPoint(x: r.midX, y: r.maxY),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  }

  private func cut(_ rgb: Int, _ coords: CGFloat...) {
    c.setFillColor(color(rgb))
    c.move(to: CGPoint(x: coords[0], y: coords[1]))
    for i in stride(from: 2, to: coords.count, by: 2) {
      c.addLine(to: CGPoint(x: coords[i], y: coords[i + 1]))
    }
    c.fillPath()
  }

  private func round(_ r: CGFloat) -> CGRect {
    CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
  }

  private func ring(
    _ r: CGFloat, _ width: CGFloat, _ rgb: Int, _ alpha: CGFloat = 1,
    from: CGFloat = 0, to: CGFloat = 2 * .pi
  ) {
    c.setStrokeColor(color(rgb, alpha))
    c.setLineWidth(width)
    c.addArc(center: .zero, radius: r, startAngle: from, endAngle: to, clockwise: false)
    c.strokePath()
  }

  private func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ rgb: Int) {
    cut(
      rgb, x, y - r, x + r * 0.21, y - r * 0.20, x + r * 0.78, y, x + r * 0.19, y + r * 0.20,
      x, y + r, x - r * 0.19, y + r * 0.20, x - r * 0.78, y, x - r * 0.21, y - r * 0.20)
  }

  private func line(_ text: String, _ font: String, _ size: CGFloat, _ rgb: Int) -> CTLine {
    CTLineCreateWithAttributedString(
      NSAttributedString(
        string: text,
        attributes: [
          .init(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
          .init(kCTForegroundColorAttributeName as String): color(rgb),
        ]))
  }

  // Include italic overhang and accents when fitting the display face.
  private func label(
    _ text: String, _ font: String, _ size: CGFloat, _ rgb: Int,
    _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, left: Bool = false
  ) {
    let run = line(text, font, size, rgb)
    let b = CTLineGetBoundsWithOptions(run, .useGlyphPathBounds)
    guard b.width > 0 else { return }
    let fit = min(1, width / b.width)
    c.saveGState()
    c.translateBy(x: x - fit * b.minX + (left ? 0 : (width - fit * b.width) / 2), y: y + b.midY)
    c.scaleBy(x: fit, y: -1)
    c.textMatrix = .identity
    c.textPosition = .zero
    CTLineDraw(run, c)
    c.restoreGState()
  }

  // Bristles at the trailing edge, thin strokes picked up underneath.
  private func brush(_ w: CGFloat, _ h: CGFloat, _ top: Int, _ bottom: Int, _ trim: Int) {
    let d = min(16, h * 0.24)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: d, y: 5))
    path.addQuadCurve(to: CGPoint(x: w, y: 1), control: CGPoint(x: w * 0.42, y: 0))
    path.addLine(to: CGPoint(x: w - d, y: h * 0.36))
    path.addLine(to: CGPoint(x: w - d * 0.38, y: h * 0.32))
    path.addLine(to: CGPoint(x: w - d * 1.5, y: h - 5))
    path.addQuadCurve(to: CGPoint(x: 1, y: h - 2), control: CGPoint(x: w * 0.45, y: h - 6))
    path.addLine(to: CGPoint(x: d, y: h * 0.49))
    path.addLine(to: CGPoint(x: 2, y: h * 0.54))
    path.closeSubpath()
    c.saveGState()
    c.addPath(path)
    c.clip()
    wash(CGRect(x: 0, y: 0, width: w, height: h), top, bottom)
    c.restoreGState()
    cut(trim, 0, h, d, h - 4, w * 0.79, h - 6, w * 0.38, h - 3, w * 0.52, h - 3)
    cut(trim, w * 0.58, 3, w - d, 0, w * 0.71, 3)
  }

  private func banner(_ w: CGFloat, _ h: CGFloat) {
    let tab = w * 0.22
    brush(w - tab * 0.78, h, 0xfc493e, 0xc60e36, gold)
    cut(gold, w - tab + 5, 5, w, 2, w - 12, h - 5, w - tab - 6, h - 3)
    let d = h * 0.54
    c.saveGState()
    c.translateBy(x: d, y: h / 2)
    c.rotate(by: -0.30)
    c.setFillColor(color(cream))
    c.fillEllipse(in: round(d * 0.47))
    c.setFillColor(color(ink))
    c.fill(CGRect(x: -d / 2, y: -d * 0.07, width: d, height: d * 0.14))
    c.fillEllipse(in: round(d * 0.22))
    c.setFillColor(color(gold))
    c.fillEllipse(in: round(d * 0.114))
    c.restoreGState()
    label(
      page.heading, display, min(h * 0.49, w * 0.058), cream, d * 1.75, h * 0.5,
      w - tab - d * 1.75 - 10)
    label(page.number, display, min(h * 0.54, w * 0.069), ink, w - tab + 5, h * 0.48, tab - 20)
  }

  private func facts(_ w: CGFloat, _ h: CGFloat) {
    let row = h * 0.165
    let typeWidth = min(w * 0.68, max(w * 0.39, CGFloat(page.types.count) * row * 0.31 + 14))
    let top = h * 0.06
    cut(mint, 2, top + 1, typeWidth, top - 1, typeWidth - 5, top + row - 1, -3, top + row)
    label(page.types, narrow, row * 0.75, ink, 5, top + row * 0.49, typeWidth - 14)
    let x = typeWidth + w * 0.05
    label("Lv. \(page.state.level)", display, row * 0.93, gold, x, top + row / 2, w - x, left: true)
    label(page.name, display, h * 0.353, cream, 0, h * 0.405, w, left: true)
    label(page.category, narrow, h * 0.129, mint, 0, h * 0.615, w, left: true)
    cut(0x46777b, 0, h * 0.735, w, h * 0.716, w * 0.21, h * 0.744)
    for i in 0...1 {
      let start = i == 0 ? CGFloat.zero : w * 0.45
      let field = i == 0 ? Duel.text(page.state.ht) : Duel.text(page.state.wt)
      label(field, display, h * 0.105, gold, start, h * 0.855, w * 0.105, left: true)
      label(
        i == 0 ? page.height : page.weight, bold, h * 0.116, cream,
        start + w * 0.13, h * 0.855, w * (i == 0 ? 0.286 : 0.42), left: true)
    }
  }

  private func stats(_ w: CGFloat, _ h: CGFloat) {
    brush(w, h, 0x164554, 0x0c2438, 0x44bbaa)
    let values = page.stats
    let best = CGFloat(values.map(\.value).max() ?? 1)
    let step = (w - 26) / 6
    for (i, stat) in values.enumerated() {
      let x = 13 + CGFloat(i) * step
      let width = step * 0.82
      let hot = i == 0
      let text = hot ? "\(page.state.hp)/\(stat.value)" : String(stat.value)
      label(Duel.text(stat.label), narrow, h * 0.237, mint, x + 2, h * 0.28, step - 4)
      label(text, bold, h * 0.32, cream, x + 2, h * 0.57, step - 4)
      let bar = CGRect(
        x: x + (step - width) / 2, y: h * 0.77, width: width, height: max(2, h * 0.046))
      c.setFillColor(color(ink))
      c.fill(bar)
      c.setFillColor(color(hot ? gold : mint))
      let t = min(1, max(0, motion.bars * 1.5 - CGFloat(i) * 0.10))
      let length = CGFloat(hot ? page.state.hp : stat.value) / best
      c.fill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * length * t, height: bar.height))
    }
  }

  private func paper(_ w: CGFloat, _ h: CGFloat, pressed: Bool) {
    brush(w, h, 0xfffbed, 0xffedc7, gold)
    let margin = min(27, w * 0.061)
    let side = min(h * 0.29, w * 0.084)
    let x = w - margin - side / 2
    let space = x - side * 0.71 - margin
    // Fit all four original lines as a single block. Keep the cartridge's
    // hyphens and give even the shortest line the same size and baseline.
    let pitch = (h - 16) / 4
    let font = pitch > space / 12 ? "AvenirNextCondensed-DemiBold" : "AvenirNext-DemiBold"
    let runs = page.lines.map { line($0, font, pitch * 0.855, ink) }
    let widest = runs.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 1
    let fit = min(1, space / widest)
    c.saveGState()
    c.translateBy(x: margin, y: h / 2)
    c.scaleBy(x: fit, y: -max(fit, 0.80))
    c.textMatrix = .identity
    for (i, run) in runs.enumerated() {
      c.textPosition = CGPoint(x: 0, y: (1.5 - CGFloat(i)) * pitch - pitch * 0.258)
      CTLineDraw(run, c)
    }
    c.restoreGState()
    // Four 8x8 tiles. Some species have no footprint.
    c.setFillColor(color(0x32615d))
    let pixel = side / 16
    withUnsafeBytes(of: page.state.footprint) { bits in
      for y in 0..<16 {
        for u in 0..<16 {
          let index = (y / 8 * 2 + u / 8) * 8 + y % 8
          if bits[index] & (1 << (u % 8)) != 0 {
            c.fill(
              CGRect(
                x: x + CGFloat(u - 8) * pixel, y: h * 0.13 + CGFloat(y) * pixel,
                width: pixel + 0.3, height: pixel + 0.3))
          }
        }
      }
    }
    guard page.ready else { return }
    c.saveGState()
    c.translateBy(x: x, y: h * 0.70 + (pressed ? 2 : 0))
    let r = side * 0.48
    c.setFillColor(color(ink))
    c.fillEllipse(in: round(r).offsetBy(dx: 0, dy: pressed ? 0 : 2))
    c.setFillColor(color(pressed ? 0xab1432 : 0xd8203b))
    c.fillEllipse(in: round(r))
    label("A", bold, r * 1.36, cream, -r, 0, r * 2)
    c.restoreGState()
  }

  func plate(_ layout: EntryLayout, in bounds: CGRect, pressed: Bool) {
    wash(bounds, 0x105459, 0x060e20)
    let p = layout.portrait
    let r = p.width * 0.92
    c.saveGState()
    c.translateBy(x: p.midX, y: p.midY)
    c.rotate(by: -0.29)
    for base in [CGFloat.zero, .pi] {
      ring(r, r * 0.14, mint, 0.06, from: base + 0.08, to: base + .pi - 0.08)
    }
    c.setFillColor(color(mint, 0.06))
    c.fill(CGRect(x: -r * 1.3, y: -r * 0.04, width: r * 2.6, height: r * 0.08))
    c.restoreGState()
    let offset = motion.slide
    func place(_ box: CGRect, _ dx: CGFloat, _ dy: CGFloat, _ paint: (CGFloat, CGFloat) -> Void) {
      c.saveGState()
      c.translateBy(x: box.minX + offset * dx, y: box.minY + offset * dy)
      if motion.reveal < 1 {
        c.setAlpha(motion.reveal)
        c.beginTransparencyLayer(in: CGRect(origin: .zero, size: box.size), auxiliaryInfo: nil)
      }
      paint(box.width, box.height)
      if motion.reveal < 1 { c.endTransparencyLayer() }
      c.restoreGState()
    }
    guard motion.reveal > 0 else { return }
    place(layout.banner, -p.width * 0.42, 0, banner)
    place(layout.facts, p.width * 0.39, 0, facts)
    place(layout.stats, -p.width * 0.22, 0, stats)
    place(layout.paper, 0, p.height * 0.20) { paper($0, $1, pressed: pressed) }
    // Fade from black inside the panel so the cartridge's simultaneous
    // fade can't ghost a second copy of the lettering through the artwork.
    if motion.light < 1 {
      c.setFillColor(color(0, 1 - motion.light))
      c.fill(bounds)
    }
  }

  // Draw this small layer independently while the copy stays at rest.
  func medal(in bounds: CGRect) {
    c.saveGState()
    c.translateBy(x: bounds.midX, y: bounds.midY)
    let r = bounds.width * 0.42 * motion.scale
    c.setFillColor(color(ink, 0.84))
    c.fillEllipse(in: round(r * 1.04).offsetBy(dx: 0, dy: 4))
    ring(r * 1.02, r * 0.055, gold, from: 0.26, to: 3.57)
    ring(r * 1.02, r * 0.04, mint, from: 3.71, to: 6.39)
    ring(r * 1.10, 1, mint, 0.61, from: 3.28, to: 5.41)
    c.saveGState()
    c.rotate(by: motion.turn * 2)
    for i in 0..<48 {
      if (3...15).contains(i) || (22...26).contains(i) {
        c.setFillColor(color(i % 4 == 0 ? gold : mint, 0.82))
        c.fill(CGRect(x: -0.75, y: r * 1.07, width: 1.5, height: r * (i % 4 == 0 ? 0.085 : 0.04)))
      }
      c.rotate(by: .pi / 24)
    }
    c.restoreGState()
    c.saveGState()
    c.addEllipse(in: round(r * 0.956))
    c.clip()
    wash(round(r), 0xfff6c2, 0xee9949)
    // Split sunlight behind the bust stays anchored to the aperture.
    c.saveGState()
    c.rotate(by: -0.32)
    ring(r * 0.70, r * 0.26, cream, 0.40)
    c.setFillColor(color(cream, 0.46))
    c.fill(CGRect(x: -r, y: -r * 0.07, width: r * 2, height: r * 0.14))
    c.restoreGState()
    let obj = page.face.width == 64
    let d = r * (obj ? 1.84 : 1.89)
    let aspect = CGFloat(page.face.width) / CGFloat(page.face.height)
    let w = d * min(1, aspect)
    let h = d / max(1, aspect)
    c.translateBy(x: 0, y: r * ((obj ? 0 : 0.072) - motion.lift))
    c.rotate(by: motion.turn)
    c.scaleBy(x: 1, y: -1)
    c.interpolationQuality = obj ? .none : .high
    c.setShadow(offset: CGSize(width: 1, height: 3), blur: 4, color: color(ink, 0.34))
    c.draw(page.face, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    c.restoreGState()
    ring(r * 0.96, 1.5, cream)
    star(r * 0.81, -r * 0.74, r * (0.17 + motion.pulse * 0.042), gold)
    star(r * 0.61, -r * 0.96, r * (0.074 - motion.pulse * 0.021), cream)
    star(-r * 0.86, r * 0.53, r * (0.126 - motion.pulse * 0.038), cream)
    c.restoreGState()
  }
}

#if canImport(UIKit)
  private final class EntryMedal: UIView {
    var paint: ((CGContext) -> Void)?
    override func draw(_ rect: CGRect) {
      if let c = UIGraphicsGetCurrentContext() { paint?(c) }
    }
  }

  final class DexEntryHUD: UIControl {
    private weak var model: DexEntry?
    private var page: DexEntry.Page?
    private var layout: EntryLayout?
    private var motion: EntryMotion?
    private let medal = EntryMedal()
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      isOpaque = false
      clipsToBounds = true
      isAccessibilityElement = true
      accessibilityIdentifier = "Pokédex registration"
      medal.isOpaque = false
      medal.isUserInteractionEnabled = false
      medal.contentMode = .redraw
      medal.paint = { [weak self] c in
        guard let self, let page, let motion else { return }
        EntryInk(c: c, page: page, motion: motion).medal(in: medal.bounds)
      }
      addSubview(medal)
      addAction(UIAction { [weak self] _ in self?.submit() }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      isEnabled && layout?.card.contains(point) == true
    }

    @discardableResult private func submit(back: Bool = false) -> Bool {
      guard isEnabled, model?.advance(back: back) == true else { return false }
      feedback.impactOccurred(intensity: 0.52)
      return true
    }

    override func accessibilityActivate() -> Bool { submit() }
    override func accessibilityPerformEscape() -> Bool { submit(back: true) }

    func arrange(_ layout: Layout, available: CGRect) {
      // Leave the landscape thumb tracks and both hinge orientations alone.
      frame = layout.mode == .field ? available : layout.screen
      let safe = available.offsetBy(dx: -frame.minX, dy: -frame.minY).intersection(bounds)
      self.layout = safe.width >= 44 && safe.height >= 44 ? EntryLayout(safe) : nil
      if let motion, let layout = self.layout { medal.frame = motion.medal(in: layout) }
      setNeedsDisplay()
    }

    func update(_ model: DexEntry?) {
      guard let model, let next = model.page, let layout else {
        guard !isHidden else { return }
        cancelTracking(with: nil)
        isHidden = true
        self.model = nil
        page = nil
        motion = nil
        return
      }
      let fresh = self.model !== model || page?.face !== next.face
      let m = EntryMotion(next, reduced: UIAccessibility.isReduceMotionEnabled)
      let ready = next.ready
      let changed = fresh || page?.ready != ready
      if changed {
        cancelTracking(with: nil)
        isEnabled = ready
        accessibilityTraits = ready ? .button : [.button, .notEnabled]
        accessibilityHint = ready ? "Continue to the nickname question." : nil
      }
      if fresh {
        accessibilityLabel = next.heading + " " + next.name
        accessibilityValue = next.spoken
      }
      if changed || motion?.bars != m.bars || motion?.reveal != m.reveal || motion?.light != m.light
      {
        setNeedsDisplay()
      }
      if fresh || motion?.pulse != m.pulse || motion?.scale != m.scale || motion?.turn != m.turn {
        medal.setNeedsDisplay()
      }
      self.model = model
      self.page = next
      motion = m
      medal.frame = m.medal(in: layout)
      medal.alpha = m.light
      isHidden = false
      if changed && ready && UIAccessibility.isVoiceOverRunning {
        UIAccessibility.post(notification: .screenChanged, argument: self)
      }
    }

    override func draw(_ rect: CGRect) {
      guard let c = UIGraphicsGetCurrentContext(), let page, let motion, let layout else { return }
      EntryInk(c: c, page: page, motion: motion).plate(layout, in: bounds, pressed: isHighlighted)
    }
  }
#endif
