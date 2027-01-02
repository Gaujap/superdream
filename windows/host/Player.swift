// The running title: window, clock, input and the few keys that belong to the host.
import CartridgeUI
import CoreText
import Emerald
import Foundation
import HostNative
import Metal
import QuartzCore
import UIKit

@MainActor final class Player {
  enum Next { case quit, open(String) }

  private(set) var settings: Settings
  private let options: Options
  private let game: Cartridge
  private let controller: UIViewController & GameSession
  private let stage: HostWindow
  private var next: Next?
  private var focused = true, shown = true, resigned = false, menu = false, automatic: Bool
  private var turboToggle = false
  /// From the start: a game that was loaded from the menu must not get the button that chose it.
  private var turnOver = false, settling = true
  private var quality = Quality.load(), opened = 0
  private var realLast = 0.0, virtualClock = 0.0
  private var scale = 1.0
  private var size = (width: Int32(0), height: Int32(0))
  private static weak var current: Player?

  init(_ game: Cartridge, content: URL, options: Options, settings: Settings) throws {
    (self.game, self.options, self.settings) = (game, options, settings)
    automatic = options.frames > 0
    var width = Int32(options.width), height = Int32(options.height)
    if width == 0, let w = settings.window, w.count == 2, !automatic { (width, height) = (Int32(w[0]), Int32(w[1])) }
    if width == 0 { automatic ? (width, height) = (1280, 720) : hostPreferredSize(&width, &height, 16 / 9) }
    guard hostOpen("superdream", width, height, (settings.fullscreen || options.fullscreen) && !automatic, automatic && !options.windowed) else {
      throw Problem("The window could not be opened.")
    }
    var w: Int32 = 0, h: Int32 = 0
    hostSize(&w, &h)
    size = (w, h)
    guard let handle = hostHandle(), metalAttachWindow(hinstance: hostInstance(), hwnd: handle, width: Int(size.width), height: Int(size.height)) else {
      hostClose()
      throw Problem("The 3D graphics need a graphics card with a current Vulkan 1.3 driver.")
    }
    if automatic, !options.windowed {
      _caMediaTimeOverride = 1000
      HostInput.silent = true
    }
    if let keys = options.keys {
      var tape = Tape()
      guard tapeLoad(&tape, keys) else { throw Problem("Cannot read the tape \(keys)") }
      HostInput.script = { frame in withUnsafePointer(to: &tape) { t in tapeKeys(t, Int32(frame)) } }
    }
    opened = quality.shadows
    quality.apply(opening: true)
    HostChoices.load(Quality.folder.appendingPathComponent("choices.json"))
    scale = options.scale > 0 ? options.scale : Self.scale(for: size.height)
    var shelf: (() -> Void)?
    controller = EmeraldPackage.makeController(for: game, content: content) { shelf?() }
    stage = HostWindow(
      rootViewController: controller, size: CGSize(width: Double(size.width) / scale, height: Double(size.height) / scale), scale: scale)
    stage.presents = !automatic || options.windowed
    shelf = { [weak self] in self?.menu = true }
  }

  /// The title lays its interface out in points for a hand-held screen. About 480 points of height suit a monitor.
  private static func scale(for height: Int32) -> Double { max(1, (Double(height) / 480 * 4).rounded() / 4) }

  // MARK: Loop

  func run() throws -> Next {
    Self.current = self
    hostWhileResizing { MainActor.assumeIsolated { Player.current?.step() } }
    defer {
      hostWhileResizing(nil)
      metalWaitUntilIdle()
      metalDetachWindow()
      hostClose()
    }
    if options.original || ProcessInfo.processInfo.environment["SD_PLAIN"] == "1" { (controller as? HostGame)?.hostFlip() }
    if automatic { try rehearse() } else { while next == nil { turn() } }
    if !automatic {
      var w: Int32 = 0, h: Int32 = 0
      hostSize(&w, &h)
      if !hostFullscreen(), w > 0 { settings.window = [Int(w), Int(h)] }
      HostInput.release()
    }
    do { try controller.endSession() } catch {
      if automatic { throw error }
      // The battery save is already on disk. Only the exact place is lost.
      _ = ask("Your exact place could not be stored", "Progress that you saved inside the game is safe.\n\n\(error.localizedDescription)", icon: .warning, ["Close"])
    }
    if let i = wanted {
      do { try places.bring(i) } catch { _ = ask("The place was not loaded", error.localizedDescription, icon: .warning, ["Close"]) }
    }
    return next ?? .quit
  }

  /// The graphics card was reset. The game itself is unharmed, so its place is kept and the program starts again.
  private(set) var broken = false
  private func turn() {
    if metalLost() { broken = true; next = .quit; return }
    var event = HostEvent()
    while hostPoll(&event) { handle(event) }
    readDevices()
    if menu { menu = false; showMenu() }
    steer()
    if let file = Self.pace { measure(file) }
    if shown && !resigned { step() } else {
      drain()
      hostWait(50)
    }
  }

  /// SD_PACE names a file that gets a line each second: cartridge frames, pictures, the longest turn and the state.
  private static let pace = ProcessInfo.processInfo.environment["SD_PACE"]
  private var counted = (begin: 0.0, last: 0.0, ticks: 0, turns: 0, worst: 0.0, log: "")
  private func measure(_ file: String) {
    let now = hostTime()
    if counted.begin == 0 { counted = (now, now, HostInput.ticks, 0, 0, "") }
    counted.worst = max(counted.worst, now - counted.last); counted.last = now; counted.turns += 1
    guard now - counted.begin >= 1 else { return }
    counted.log += String(format: "tick %d: %.1f frames/s, %.1f turns/s, longest %.1f ms, refresh %.0f, focused %d resigned %d turbo %d\n", HostInput.ticks,
      Double(HostInput.ticks - counted.ticks) / (now - counted.begin), Double(counted.turns) / (now - counted.begin), counted.worst * 1000, Double(hostRefresh()), focused ? 1 : 0, resigned ? 1 : 0, turboToggle ? 1 : 0)
    try? Data(counted.log.utf8).write(to: URL(fileURLWithPath: file))
    (counted.begin, counted.ticks, counted.turns, counted.worst) = (now, HostInput.ticks, 0, 0)
  }

  /// Main queue, main actor and timers. A date of now would sleep until the next tick of the system clock, 15 ms.
  private func drain() { _ = RunLoop.main.run(mode: .default, before: .distantPast) }

  private func step() {
    fit()
    // The window may have moved to another display. Automated runs draw each cartridge frame once.
    stage.maximumFramesPerSecond = automatic && !options.windowed ? Int(ProcessInfo.processInfo.environment["SD_RATE"] ?? "") ?? 60 : Int(hostRefresh().rounded())
    drain()
    if !automatic {
      let now = hostTime()
      if realLast == 0 {
        realLast = now
        virtualClock = CACurrentMediaTime()
      } else {
        let dt = max(0, min(now - realLast, 0.1))
        realLast = now
        let turbo = focused && (hostTurbo() || turboToggle)
        virtualClock += dt * (turbo ? Double(quality.turbo) : 1.0)
      }
      _caMediaTimeOverride = virtualClock
      stage.frame(time: virtualClock)
    } else {
      stage.frame(time: CACurrentMediaTime())
    }
  }

  private func fit() {
    var w: Int32 = 0, h: Int32 = 0
    hostSize(&w, &h)
    guard w > 0, h > 0, w != size.width || h != size.height else { return }
    size = (w, h)
    if options.scale == 0 { scale = Self.scale(for: h) }
    metalResizeWindow(width: Int(w), height: Int(h))
    stage.resize(CGSize(width: Double(w) / scale, height: Double(h) / scale), scale: scale)
  }

  private func readDevices() {
    guard HostInput.script == nil || panel != nil else { return }
    guard focused, panel == nil else { FreeCamera.input(.zero, zoom: 0); return HostInput.release() }
    var x: Float = 0, y: Float = 0
    camera()
    let keys = hostKeys(settings.letters, !FreeCamera.takesInput, &x, &y)
    if settling {
      guard keys == 0 else { return HostInput.release() }
      settling = false
    }
    HostInput.set(keys, stick: SIMD2(x, y))
  }

  /// The right stick turns the view. Its click brings the view home, held it changes the picture as it does everywhere else.
  private var clicked = 0.0
  private func camera() {
    var x: Float = 0, y: Float = 0, zoom: Float = 0
    let down = hostCamera(&x, &y, &zoom)
    FreeCamera.input(SIMD2(x, y), zoom: zoom)
    if clicked > 0, !down { FreeCamera.home(); clicked = 0 }
    if clicked > 0, hostTime() - clicked > 0.6 { clicked = 0; (controller as? HostGame)?.hostFlip() }
  }

  // MARK: Events

  private func handle(_ e: HostEvent) {
    switch Int(e.kind) {
    case HostQuit: next = .quit
    case HostFocus: focused = e.code != 0; activity()
    case HostShown: shown = e.code != 0; activity()
    case HostPointer:
      let phases: [UITouch.Phase] = [.began, .moved, .ended, .cancelled]
      stage.touch(id: Int(e.pointer), phase: phases[Int(e.code)], at: CGPoint(x: Double(e.x) / scale, y: Double(e.y) / scale))
    case HostWheel:
      let at = CGPoint(x: Double(e.x) / scale, y: Double(e.y) / scale)
      if e.modifiers & 2 != 0 { stage.zoom(at: at, by: exp(Double(e.down) / 400)) } else {
        stage.scroll(at: at, by: CGPoint(x: Double(e.across) / scale, y: Double(e.down) / scale))
      }
    case HostDrop: if let path = e.path { open(String(cString: path)) }
    // A sleeping wireless pad must not open a dialog that only a mouse can close.
    case HostMenu: menu = true
    case HostPadGone: HostInput.release(); if !options.fullscreen { menu = true }
    case HostKey: key(e.code, shift: e.modifiers & 1 != 0, control: e.modifiers & 2 != 0, alt: e.modifiers & 4 != 0)
    default: break
    }
  }

  /// The title saves its place, silences its sound and stops its clock through the same notifications as on iOS.
  private func activity() {
    let rest = !shown || !focused && settings.pauseUnfocused
    guard rest != resigned else { return }
    resigned = rest
    if rest { stage.cancelTouches() }
    NotificationCenter.default.post(
      name: rest ? UIApplication.willResignActiveNotification : UIApplication.didBecomeActiveNotification, object: nil)
  }

  private func key(_ code: Int32, shift: Bool, control: Bool, alt: Bool) {
    enum Code { static let f1: Int32 = 0x4000_003a, stick: Int32 = 0x4000_0069, enter: Int32 = 13, escape: Int32 = 27, o: Int32 = 111 }
    switch code {
    case Code.f1 where panel != nil: break
    case Code.f1: (controller as? HostGame)?.hostFlip()
    case Code.stick: if panel == nil { if FreeCamera.takesInput { clicked = hostTime() } else { (controller as? HostGame)?.hostFlip() } }
    case Code.f1 + 1: settings.letters.toggle()
    case Code.f1 + 2: turboToggle.toggle()
    case Code.f1 + 7: settings.pauseUnfocused.toggle(); activity()
    case Code.f1 + 10: fullscreen(!hostFullscreen())
    case Code.f1 + 11: picture()
    case Code.enter where alt: fullscreen(!hostFullscreen())
    case Code.enter: if panel == nil { stage.confirm() }
    case Code.escape: if panel != nil || stage.cancel() { break } else if hostFullscreen(), !options.fullscreen { fullscreen(false) } else { menu = true }
    case Code.o where control: menu = false; chooseGame()
    default: break
    }
  }

  private func fullscreen(_ on: Bool) {
    hostSetFullscreen(on)
    settings.fullscreen = on
  }

  private func open(_ path: String) { next = .open(path) }

  private func paused(_ body: () -> Void) {
    HostInput.release()
    (controller as? HostGame)?.hostPause()
    body()
    if next == nil { controller.resume() }
    settling = true  // The button that closed a dialog is not meant for the game.
    hostRaise()
  }
  private func chooseGame() {
    paused { if let path = pick(from: game.url.deletingLastPathComponent().path) { open(path) } }
  }

  // MARK: Pause menu

  private var panel: PausePanel?
  private var held = 0, repeatAt = 0.0
  /// The place that the two rows show, the row that waits for a second press, and the place to open after the game was closed.
  private var place = (keep: 1, bring: 1), armed: Row?, wanted: Int?, done = false
  private lazy var places = Places(digest: game.slot)
  private var described = [Int: String]()
  private func describe(_ i: Int) -> String {
    if let text = described[i] { return text }
    let name = i == 0 ? InterfaceText.translate("Before loading") : "\(i)"
    var text = name + "  ·  " + InterfaceText.translate("empty")
    if let n = places.note(i) {
      let d = Calendar.current.dateComponents([.day, .month, .hour, .minute], from: n.date)
      let when = String(format: "%02d/%02d %02d:%02d", d.day ?? 0, d.month ?? 0, d.hour ?? 0, d.minute ?? 0)
      text = [name, n.place, when].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
    described[i] = text
    return text
  }
  private func keepPlace() throws {
    let host = controller as? HostGame
    try places.keep(place.keep, place: host?.hostPlace ?? "", battery: host?.hostBattery)
    described[place.keep] = nil
  }
  private enum Row: Equatable { case go, keep, bring, look, detail, shadows, rate, volume, turbo, more, other, leave, choice(Int), back }
  private var second = false  // the page with the choices of HostChoices
  private var rows: [Row] {
    if second { return HostChoices.all.indices.map { .choice($0) } + [.back] }
    return [.go, .keep, .bring, .look, .detail, .shadows, .rate, .volume, .turbo] + (HostChoices.all.isEmpty ? [] : [.more])
      + (options.fullscreen ? [] : [.other]) + [.leave]
  }
  private func turn(_ page: Bool) {
    second = page
    if let panel { draw(panel, page ? 0 : rows.firstIndex(of: .more) ?? 0) }
  }

  private func showMenu() {
    guard panel == nil else { return closeMenu() }
    HostInput.release()
    (controller as? HostGame)?.hostPause()
    let hint = options.fullscreen
      ? "A: choose    Left and right: change    B: back to the game\nR3: camera home, held: original or 3D picture    L3: fast forward"
      : "Enter: choose    Left and right: change    Esc: back to the game\nF1: original or 3D picture    F3: fast forward    F11: full screen    F12: screenshot"
    let p = PausePanel(InterfaceText.translate("Paused"), hint.split(separator: "\n").map { InterfaceText.translate(String($0)) }.joined(separator: "\n"))
    p.frame = controller.view.bounds
    p.pressed = { [weak self] i, back in
      guard let self, let p = self.panel, self.rows.indices.contains(i) else { return }
      self.draw(p, i)
      p.items[i].value == nil ? self.choose(self.rows[i]) : self.change(self.rows[i], back ? -1 : 1)
    }
    controller.view.addSubview(p)
    panel = p
    (armed, done, described, second) = (nil, false, [:], false)
    held = Int(hostMenuKeys())
    draw(p, 0)
  }

  private func closeMenu() {
    guard let p = panel else { return }
    p.removeFromSuperview()
    panel = nil
    settings.save()
    quality.save()
    HostChoices.save()
    settling = true  // The button that closed the menu is not meant for the game.
    if next != nil { return }
    // Shadow maps are made while a game opens.
    if quality.shadows != opened { return open(game.url.path) }
    controller.resume()
    if turnOver { turnOver = false; (controller as? HostGame)?.hostFlip() }
  }

  private func draw(_ p: PausePanel, _ cursor: Int) {
    func t(_ s: String) -> String { InterfaceText.translate(s) }
    p.show(rows.map { row in
      switch row {
      case .go: PauseItem(t("Continue"))
      case .keep: PauseItem(t("Save here"), armed == .keep ? t("A again: replace") : done ? "\(place.keep)  ·  " + t("saved") : describe(place.keep))
      case .bring: PauseItem(t("Load"), armed == .bring ? t("A again: load") : describe(place.bring))
      case .look: PauseItem(t("Picture"), t((controller as? HostGame)?.hostShowsOriginal == true ? "Original" : "3D"))
      case .detail: PauseItem(t("Sharpness"), t(Quality.details[quality.detail].name))
      case .shadows: PauseItem(t("Shadows"), t(Quality.shades[quality.shadows].name))
      case .rate: PauseItem(t("Smoothness"), t(Quality.rates[quality.rate].name))
      case .volume: PauseItem(t("Volume"), "\(quality.volume) %")
      case .turbo: PauseItem(t("Fast forward"), "×\(quality.turbo)")
      case .other: PauseItem(t("Open another game…"))
      case .leave: PauseItem(t("Leave the game"))
      case .more: PauseItem(t("More options  ›"))
      case .back: PauseItem(t("‹  Back"))
      case .choice(let i): PauseItem(t(HostChoices.all[i].title), t(HostChoices.all[i].values[HostChoices.value(HostChoices.all[i])]))
      }
    }, cursor: cursor)
  }

  private func choose(_ row: Row) {
    func confirmed() -> Bool {
      if armed == row { armed = nil; return true }
      armed = row
      if let panel { draw(panel, panel.cursor) }
      return false
    }
    switch row {
    case .go: closeMenu()
    case .more: turn(true)
    case .back: turn(false)
    case .keep:
      guard !done, places.note(place.keep) == nil || confirmed() else { return }
      do { try keepPlace(); done = true; place.bring = place.keep } catch { _ = ask("The place was not saved", error.localizedDescription, icon: .warning, ["Close"]) }
      if let panel { draw(panel, panel.cursor) }
    case .bring:
      guard places.note(place.bring) != nil, confirmed() else { return }
      do {
        // The present becomes place 0, except when that is the one to load.
        let host = controller as? HostGame
        if place.bring != 0 { try places.keep(0, place: host?.hostPlace ?? "", battery: host?.hostBattery) }
        wanted = place.bring
        open(game.url.path)
        closeMenu()
      } catch { _ = ask("The place was not loaded", error.localizedDescription, icon: .warning, ["Close"]) }
    case .leave: next = .quit; closeMenu()
    case .other:
      if let path = pick(from: game.url.deletingLastPathComponent().path) { open(path) }
      closeMenu()
    default: change(row, 1)
    }
  }

  private func change(_ row: Row, _ by: Int) {
    func step(_ now: Int, _ count: Int) -> Int { (now + by + count) % count }
    switch row {
    case .keep: place.keep = 1 + step(place.keep - 1, Places.count); done = false
    case .bring: place.bring = step(place.bring, Places.count + 1)
    case .look: turnOver = true; return closeMenu()
    case .detail: quality.detail = step(quality.detail, Quality.details.count)
    case .shadows: quality.shadows = step(quality.shadows, Quality.shades.count)
    case .rate: quality.rate = step(quality.rate, Quality.rates.count)
    case .volume: quality.volume = max(0, min(100, quality.volume + 10 * by))
    case .turbo: quality.turbo = quality.turbo == 2 ? 4 : 2
    case .choice(let i): HostChoices.step(HostChoices.all[i], by)
    default: return
    }
    quality.apply(opening: false)
    if let panel { draw(panel, panel.cursor) }
  }

  /// One step at a press, then again and again while it is held.
  private func steer() {
    guard let p = panel, focused else { return }
    let now = hostTime(), keys = Int(hostMenuKeys())
    var fresh = keys & ~held
    if fresh != 0 { repeatAt = now + 0.4 } else if keys & 15 != 0, keys == held, now >= repeatAt { (fresh, repeatAt) = (keys & 15, now + 0.11) }
    held = keys
    if fresh & 47 != 0 { armed = nil }
    if fresh & 32 != 0 { return second ? turn(false) : closeMenu() }
    if fresh & 16 != 0 { return choose(rows[p.cursor]) }
    if fresh & 3 != 0 { draw(p, (p.cursor + (fresh & 2 != 0 ? 1 : rows.count - 1)) % rows.count) }
    if fresh & 12 != 0 { change(rows[p.cursor], fresh & 8 != 0 ? 1 : -1) }
  }

  private func picture() {
    let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: Date())
    let name = String(format: "%04d-%02d-%02d %02d-%02d-%02d-%03d.png", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!, c.nanosecond! / 1_000_000)
    let folder = Library.directory.appendingPathComponent("Screenshots")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = save(folder.appendingPathComponent(name).path)
  }
  @discardableResult private func save(_ path: String) -> Bool {
    guard let texture = stage.texture else { return false }
    return metalSavePNG(texture, to: path)
  }

  // MARK: Automated runs

  private func rehearse() throws {
    let begin = Date(), rate = Double(ProcessInfo.processInfo.environment["SD_RATE"] ?? "") ?? 60  // Pictures a second.
    var media = CACurrentMediaTime(), last = HostInput.ticks, moved = Date(), worst = 0.0, pictures = 0
    while HostInput.ticks < options.frames {
      let start = Date()
      var event = HostEvent()
      while hostPoll(&event) { if Int(event.kind) == HostQuit { throw Problem("Closed after \(HostInput.ticks) frames") } }
      if !options.windowed {
        media += 1 / rate
        _caMediaTimeOverride = media
      }
      step()
      if metalLost() { throw Problem("The graphics card was reset after frame \(HostInput.ticks)") }
      pictures += 1
      if HostInput.ticks != last {
        last = HostInput.ticks
        moved = Date()
        if options.every > 0, last % options.every == 0, let path = options.screenshot {
          save(path.replacingOccurrences(of: ".png", with: String(format: "-%05d.png", last)))
        }
      } else {
        // Scenes load on other threads in real time. Give them the processor instead of racing the clock ahead.
        if !options.windowed { Thread.sleep(forTimeInterval: 0.004) }
        if Date().timeIntervalSince(moved) > 90 { save(options.screenshot ?? "stuck.png"); throw Problem("No progress after frame \(last)") }
      }
      let spent = Date().timeIntervalSince(start)
      if last > 60 { worst = max(worst, spent) }
    }
    if let page = ProcessInfo.processInfo.environment["SD_PANEL"] {  // The last picture shows the pause menu, or with 2 its second page.
      showMenu()
      turn(page == "2")
      for _ in 0..<10 { media += 1 / 60; _caMediaTimeOverride = media; step() }
    }
    if let path = options.screenshot, !save(path) { throw Problem("Cannot write \(path)") }
    let seconds = Date().timeIntervalSince(begin)
    print(String(format: "frames %d in %.2f s (%.2f Hz), %d pictures (%.1f per second), longest %.1f ms, %dx%d at scale %.2f",
      last, seconds, Double(last) / seconds, pictures, Double(pictures) / seconds, worst * 1000, size.width, size.height, scale))
  }
}
