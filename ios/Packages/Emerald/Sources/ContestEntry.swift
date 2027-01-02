import Foundation
import ImageIO

private func entryText<T>(_ value: T) -> String {
  withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

final class ContestEntry {
  struct Row: Equatable {
    let name, detail: String
    let species, level: Int
  }
  struct Page: Equatable {
    let phase: ContestEntryPhase
    let heading, prompt: String
    let rows: [Row]
    let cursor, hearts, ballot: Int
    let waiting, fading: Bool
    let shade: Int
    var show: Bool { phase == ContestShow }
    var judging: Bool { phase == ContestVote || phase == ContestResult }
    var printing: Bool { phase == ContestCancelPrint }
    var menu: Bool { !show && !judging && !printing }
  }

  private let directory: URL
  private var entries = Array(repeating: ContestEntryRow(), count: 7)
  private(set) var faces = [Int: CGImage]()
  private(set) var page: Page?
  private(set) var clock: UInt32 = 0
  private var opened: UInt32 = 0
  private var target: Int?, remaining = 0
  private var neutral = false, held = false, tapped = false
  var visible: Bool { page != nil }

  init(directory: URL = content) { self.directory = directory }

  func reset() {
    page = nil
    cancel()
  }

  private func cancel() {
    held = false
    tapped = false
    neutral = false
    target = nil
  }

  func sample() {
    var s = ContestEntryState()
    guard contestEntryRead(&s, &entries) else {
      reset()
      return
    }
    let rows = entries.prefix(Int(s.count)).map {
      Row(
        name: entryText($0.name), detail: entryText($0.detail),
        species: Int($0.species), level: Int($0.level))
    }
    if page?.phase != s.phase || page?.rows != rows || s.frame < opened {
      cancel()
      opened = s.frame
      let needed = Set(rows.map(\.species))
      faces = faces.filter { needed.contains($0.key) }
      for id in needed where id > 0 && id != 412 && faces[id] == nil {
        let url = RealPokemon.dex(directory).appendingPathComponent("\(id)/face.png")
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
          faces[id] = image
        }
      }
    }
    clock = s.frame &- opened
    let title = entryText(s.category)
    page = Page(
      phase: s.phase,
      heading: title.isEmpty
        ? cartridgeText(0x082a_51c6, until: 0xad) : title + "   /   " + entryText(s.rank),
      prompt: entryText(s.prompt), rows: rows, cursor: Int(s.cursor),
      hearts: Int(s.hearts), ballot: Int(s.ballot), waiting: s.waiting, fading: s.fading,
      shade: Int(s.shade))
  }

  func press(_ down: Bool) {
    held = down && page?.menu == false
    if held { tapped = true }
  }

  func select(_ index: Int) {
    guard let page, page.menu, index == -1 || page.rows.indices.contains(index) else { return }
    remaining = 48
    target = index
  }

  func input(_ pad: Pad) -> Pad {
    guard let page, pad.keys == 0, pad.taps == 0, pad.digital == 0 else {
      cancel()
      return pad
    }
    if held || tapped {
      tapped = false
      return Pad(taps: 1)
    }
    guard let target, remaining > 0 else { return pad }
    remaining -= 1
    // Give the new multichoice task its opening input delay. Re-read the
    // actual cursor between pulses, including the party's noncontiguous exit.
    if neutral || page.fading || clock < 4 {
      neutral = false
      return pad
    }
    if target == -1 || target == page.cursor {
      cancel()
      return Pad(taps: target == -1 ? 2 : 1)
    }
    neutral = true
    return Pad(taps: target < page.cursor ? 64 : 128)
  }
}
