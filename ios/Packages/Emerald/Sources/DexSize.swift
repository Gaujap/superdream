import CoreGraphics
import Foundation

// A single ink print from the registered model. The dex thumbnails are
// cropped to the face, so they cannot be used as full-height silhouettes.
final class DexSize {
  private struct Scene: Decodable {
    struct Chunk: Decodable { let vertex, stride, start, count: Int }
    let bytes: Int
    let chunks: [Chunk]
  }

  private var catalog: SpeciesAppearance.Catalog?
  private var source: URL?
  private var species: Int32?
  private var personality: UInt32?
  private var printImage: CGImage?

  private func project(_ directory: URL) -> CGImage? {
    guard let json = try? Data(contentsOf: directory.appendingPathComponent("scene.json")),
      let scene = try? JSONDecoder().decode(Scene.self, from: json),
      let data = try? Packs.data(directory.appendingPathComponent("scene.bin")),
      scene.bytes == data.count
    else { return nil }
    let path = CGMutablePath()
    for m in scene.chunks {
      guard m.vertex >= 0, m.vertex <= data.count, m.stride > 0,
        m.stride <= data.count - m.vertex, m.stride % 20 == 0,
        m.start >= m.vertex + m.stride, m.start <= data.count,
        m.count > 0, m.count % 3 == 0, m.count <= (data.count - m.start) / 4
      else { return nil }
      let valid = data.withUnsafeBytes { bytes -> Bool in
        func point(_ i: Int) -> CGPoint? {
          let index = Int(bytes.loadUnaligned(fromByteOffset: m.start + 4 * i, as: UInt32.self))
          guard index < m.stride / 20 else { return nil }
          func axis(_ offset: Int) -> CGFloat {
            CGFloat(
              bytes.loadUnaligned(fromByteOffset: m.vertex + index * 20 + offset, as: Int16.self))
          }
          return CGPoint(x: axis(0) * 0.22 + axis(4) * 0.976, y: axis(2))
        }
        for i in stride(from: 0, to: m.count, by: 3) {
          guard let a = point(i), let b = point(i + 1), let c = point(i + 2) else { return false }
          // Keep one winding so projected front and back faces never cancel.
          guard (b.x - a.x) * (c.y - a.y) > (b.y - a.y) * (c.x - a.x) else { continue }
          path.move(to: a)
          path.addLine(to: b)
          path.addLine(to: c)
          path.closeSubpath()
        }
        return true
      }
      guard valid else { return nil }
    }
    let box = path.boundingBox
    guard !box.isEmpty else { return nil }
    let factor = 512 / max(box.width, box.height)
    guard
      let bitmap = CGContext(
        data: nil, width: max(1, Int(ceil(box.width * factor))),
        height: max(1, Int(ceil(box.height * factor))), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    bitmap.scaleBy(x: factor, y: factor)
    bitmap.translateBy(x: -box.minX, y: -box.minY)
    bitmap.addPath(path)
    bitmap.setFillColor(red: 0.50, green: 0.96, blue: 0.83, alpha: 1)
    bitmap.fillPath()
    return bitmap.makeImage()
  }

  static func caption(_ s: DexViewerState) -> String {
    guard s.loaded else { return "" }
    let h = s.comparison.inches
    return String(format: "%d′%02d″   /   TRAINER", h / 12, h % 12)
  }

  // Plate coordinates have a downward y axis. GBA affine coefficients
  // specify source pixels per screen pixel, in 8.8 fixed point.
  private static func span(_ f: DexFigure) -> ClosedRange<CGFloat> {
    func y(_ row: Int32) -> CGFloat {
      56 + CGFloat(f.offset) + CGFloat(row - 32) * 256 / CGFloat(f.scale)
    }
    return y(f.top)...y(f.bottom)
  }

  func draw(_ c: CGContext, _ bounds: CGRect, _ state: DexViewerState, root: URL) {
    if state.loaded
      && (source != root || species != state.species || personality != state.comparison.personality)
    {
      if source != root {
        source = root
        catalog = SpeciesAppearance.Catalog(directory: RealPokemon.dex(root))
      }
      species = state.species
      personality = state.comparison.personality
      printImage = catalog?.lookup(state.species, personality: personality).flatMap {
        project($0.directory)
      }
    }
    c.saveGState()
    defer { c.restoreGState() }
    let unit = min(bounds.width / 164, bounds.height / 84)
    c.translateBy(x: bounds.midX, y: bounds.midY)
    c.scaleBy(x: unit, y: unit)
    c.translateBy(x: -120, y: -56)
    c.setLineWidth(0.45)
    for y in stride(from: 24, through: 88, by: 8) {
      c.setStrokeColor(red: 0.50, green: 0.96, blue: 0.83, alpha: y == 88 ? 0.8 : 0.18)
      c.move(to: CGPoint(x: 44, y: y))
      c.addLine(to: CGPoint(x: 196, y: y))
      c.strokePath()
    }
    guard state.loaded else { return }
    let subject = Self.span(state.comparison.subject)
    let trainer = Self.span(state.comparison.trainer)
    func bracket(_ x: CGFloat, _ range: ClosedRange<CGFloat>, _ tick: CGFloat) {
      c.setStrokeColor(red: 1, green: 0.977, blue: 0.9, alpha: 0.8)
      c.setLineWidth(0.8)
      c.move(to: CGPoint(x: x + tick, y: range.lowerBound))
      c.addLine(to: CGPoint(x: x, y: range.lowerBound))
      c.addLine(to: CGPoint(x: x, y: range.upperBound))
      c.addLine(to: CGPoint(x: x + tick, y: range.upperBound))
      c.strokePath()
    }
    bracket(48, subject, 4)
    bracket(192, trainer, -4)
    if let image = printImage {
      let h = subject.upperBound - subject.lowerBound
      let w = min(78, h * CGFloat(image.width) / CGFloat(image.height))
      c.saveGState()
      c.translateBy(x: 88, y: subject.upperBound)
      c.scaleBy(x: 1, y: -1)
      c.draw(image, in: CGRect(x: -w / 2, y: 0, width: w, height: h))
      c.restoreGState()
    } else {
      // No matching body pack. Keep the measured height legible.
      c.setFillColor(red: 0.50, green: 0.96, blue: 0.83, alpha: 1)
      c.fill(
        CGRect(
          x: 84, y: subject.lowerBound, width: 8,
          height: subject.upperBound - subject.lowerBound))
    }
    let scale = (trainer.upperBound - trainer.lowerBound) / 64
    c.translateBy(x: 152, y: trainer.lowerBound)
    c.scaleBy(x: scale, y: scale)
    c.setFillColor(red: 1, green: 0.82, blue: 0.32, alpha: 1)
    func cut(_ points: [(CGFloat, CGFloat)]) {
      c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
      c.closePath()
      c.fillPath()
    }
    // Cap, head, shoulder bag, jacket and boots, cut as one amber silhouette.
    c.fillEllipse(in: CGRect(x: -6, y: 0, width: 13, height: 12))
    cut([(-6, 5), (-7, 9), (-6, 9), (-5, 13), (1, 13), (4, 7)])
    cut([(3, 5), (7, 6), (9, 9), (6, 9), (7, 12), (3, 11)])
    cut([(-12, 6), (-5, 3), (3, 3), (6, 7)])
    if state.comparison.female {
      cut([(3, 6), (9, 7), (14, 16), (8, 15), (5, 12), (4, 17), (1, 10)])
    }
    c.addPath(
      CGPath(
        roundedRect: CGRect(x: 5, y: 17, width: 9, height: 16),
        cornerWidth: 3, cornerHeight: 3, transform: nil))
    c.fillPath()
    cut([
      (-3, 11), (3, 11), (4, 13), (7, 13), (6, 16), (9, 19), (7, 31), (9, 36),
      (7, 37), (9, 46), (7, 47), (9, 57), (10, 58), (10, 64), (-1, 64), (-1, 62),
      (4, 59), (2, 48), (1, 48), (0, 43), (-4, 49), (-5, 49), (-7, 58), (-6, 59),
      (-7, 64), (-17, 64), (-17, 62), (-12, 59), (-10, 48), (-12, 47), (-7, 37),
      (-8, 36), (-6, 28), (-7, 22), (-10, 30), (-9, 35), (-11, 37), (-14, 31),
      (-12, 23), (-13, 22), (-10, 17), (-4, 14),
    ])
  }
}
