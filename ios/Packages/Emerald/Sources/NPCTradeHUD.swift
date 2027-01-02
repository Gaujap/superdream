#if canImport(UIKit)
  import MetalKit
  import UIKit

  final class NPCTradeHUD: UIView {
    private let canvas = EvolutionCanvas()
    private let title = EvolutionInk(title: true), speech = EvolutionInk(title: false)
    private let proceed = StartRow(), tap = UIButton(type: .custom)
    private let portrait = UIImageView(), partner = UIImageView()
    private weak var model: NPCTrade?
    private var layout: EvolutionLayout?
    private var requested: SIMD4<Int32>?
    private var scene: NPCTradeScene?
    private var last: NPCTradePage?
    private var drawn: UInt32?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      canvas.isHidden = true
      canvas.isUserInteractionEnabled = false
      canvas.accessibilityElementsHidden = true
      canvas.surface.pixelFormat = .bgra8Unorm_srgb
      canvas.surface.framebufferOnly = true
      canvas.backgroundColor = UIColor(red: 0.04, green: 0.1, blue: 0.17, alpha: 1)
      for picture in [portrait, partner] {
        picture.contentMode = .scaleAspectFit
        canvas.addSubview(picture)
      }
      proceed.configure(title: "Continue", symbol: "a.circle.fill", selected: true)
      tap.isAccessibilityElement = false
      for button in [tap, proceed] {
        button.addAction(UIAction { [weak self] _ in self?.model?.advance() }, for: .touchUpInside)
      }
      for view in [title, speech, tap, proceed] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToSuperview() {
      super.didMoveToSuperview()
      canvas.removeFromSuperview()
      if let parent = superview, let deck = parent.subviews.first(where: { $0 is Controls }) {
        parent.insertSubview(canvas, belowSubview: deck)
      } else if superview != nil {
        insertSubview(canvas, at: 0)
      }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      !proceed.isHidden && (proceed.frame.contains(point) || tap.frame.contains(point))
    }

    func arrange(_ layout: Layout, available: CGRect) {
      frame = layout.screen
      canvas.frame = canvas.superview === self ? bounds : frame
      let area = available.offsetBy(dx: -frame.minX, dy: -frame.minY)
      guard area.width >= 200, area.height >= 165, !bounds.isEmpty else {
        self.layout = nil
        isHidden = true
        canvas.isHidden = true
        return
      }
      let g = EvolutionLayout(bounds: bounds, area: area)
      self.layout = g
      title.frame = g.label
      proceed.frame = g.action
      speech.frame = g.speech
      tap.frame = g.speech
      portrait.frame = CGRect(
        x: area.minX, y: g.label.maxY, width: area.width,
        height: g.speech.minY - g.label.maxY)
      let scale = min(
        traitCollection.displayScale, sqrt(1_800_000 / (bounds.width * bounds.height)))
      canvas.surface.drawableSize = CGSize(
        width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
      drawn = nil
    }

    private func prepare(_ page: NPCTradePage) {
      requested = page.pair
      scene = nil
      last = nil
      drawn = nil
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      canvas.surface.device = device
      DispatchQueue.global(qos: .userInitiated).async { [weak self, root = content] in
        let actor = EvolutionActor()
        let scene = try? NPCTradeScene(device, root: root, page: page, actor: actor.palette)
        DispatchQueue.main.async { [weak self] in
          guard let self, self.requested == page.pair else { return }
          self.scene = scene
        }
      }
    }

    func update(_ input: NPCTrade?) {
      guard let input, let page = input.page else {
        if model == nil && requested == nil { return }
        isHidden = true
        canvas.isHidden = true
        model = nil
        scene = nil
        last = nil
        requested = nil
        portrait.image = nil
        partner.image = nil
        return
      }
      model = input
      if !page.state.offer && requested != page.pair { prepare(page) }
      guard let layout else { return }
      canvas.isHidden = false
      isHidden = false
      let s = page.state
      partner.isHidden = !s.offer
      if s.offer {
        // Show what was requested and offered, never imply that the player
        // has chosen or committed a slot on the way back from the roster.
        if last?.pair != page.pair || last?.state.offer != true {
          portrait.image = UIImage(
            contentsOfFile: RealPokemon.dex(content).appendingPathComponent("\(s.source)/face.png").path)
          partner.image = UIImage(
            contentsOfFile: RealPokemon.dex(content).appendingPathComponent("\(s.target)/face.png").path)
          speech.first.text = page.before + "   ⇄   " + page.after
          speech.second.text = nil
          speech.accessibilityLabel = speech.first.text
          speech.paint()
        }
        title.isHidden = true
        speech.isHidden = false
        proceed.isHidden = true
        tap.isHidden = true
        portrait.isHidden = false
        let span = min(layout.speech.width * 0.4, layout.speech.minY - layout.label.minY)
        let shift = UIAccessibility.isReduceMotionEnabled ? 0 : 0.12 * exp(-CGFloat(page.age) / 5)
        let offset = span * (0.54 + shift)
        let y = (layout.speech.minY + layout.label.minY - span) / 2
        for (picture, x) in [(portrait, -offset), (partner, offset)] {
          picture.frame = CGRect(
            x: layout.speech.midX + x - span / 2, y: y, width: span, height: span)
        }
        last = page
        return
      }
      title.isHidden = false
      if last?.receiving != page.receiving || last?.state.level != s.level {
        let name = page.receiving ? page.after : page.before
        title.first.text = name
        title.second.text = "Lv \(s.level)"
        title.accessibilityLabel = "\(name), level \(s.level)"
        title.paint()
        // Keep a live portrait on the ink while the pack opens.
        if scene == nil {
          let id = page.receiving ? s.target : s.source
          let shiny = page.receiving ? s.receivedShiny : s.shiny
          let key = String(id) + (shiny ? "-shiny" : "")
          portrait.image = UIImage(
            contentsOfFile: RealPokemon.dex(content).appendingPathComponent("\(key)/face.png").path)
          portrait.isHidden = false
        }
      }
      if last?.caption != page.caption {
        speech.isHidden = page.caption.isEmpty
        if !speech.isHidden {
          let lines = page.caption.components(separatedBy: "\n")
          speech.first.text = lines.first
          speech.second.text = lines.count > 1 ? lines[1] : nil
          speech.accessibilityLabel = page.caption
          speech.paint()
        }
      }
      proceed.isHidden = !s.waiting
      tap.isHidden = !s.waiting
      if s.waiting && last?.state.waiting != true {
        proceed.paint(after: 0)
        UIAccessibility.post(notification: .layoutChanged, argument: proceed)
      }
      last = page
      guard let scene, drawn != s.frame, let drawable = canvas.surface.nextDrawable(),
        let cmd = scene.encode(
          page, layout: layout, reduced: UIAccessibility.isReduceMotionEnabled,
          into: drawable.texture)
      else { return }
      cmd.present(drawable)
      cmd.commit()
      drawn = s.frame
      portrait.isHidden = true
    }
  }
#endif
