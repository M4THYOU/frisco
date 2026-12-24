import AppKit

// TrackingSession owns the camera samples, board geometry and timing. Frisco owns
// the layout and supplies its active Canvas colors when the session opens.
struct CalibrationView {
  let page, ink, muted, accent, line, bubble, success: NSColor

  init(_ palette: [String: NSColor]) {
    page = palette["background"] ?? .white
    ink = palette["ink"] ?? .black
    muted = palette["muted"] ?? .darkGray
    accent = palette["accent"] ?? ink
    line = palette["line"] ?? .lightGray
    bubble = palette["bubble"] ?? .lightGray
    success = palette["success"] ?? accent
  }

  func draw(_ session: TrackingSession, now: Double) {
    let bounds = session.bounds
    let w = bounds.width, h = bounds.height
    page.setFill()
    bounds.fill()
    session.board.draw()
    let camera = session.cameraStatus(now)
    // The two inner tags end at 25.3% and start at 74.7% of the height.
    let scale = min(w / 1300, h / 840)
    func label(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor,
               _ weight: NSFont.Weight = .regular, anchor: CGFloat = 0) {
      let style: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size * scale, weight: weight), .foregroundColor: color,
      ]
      let extent = (value as NSString).size(withAttributes: style)
      (value as NSString).draw(at: CGPoint(x: round(x - anchor * extent.width),
        y: round(y - extent.height / 2)), withAttributes: style)
    }
    func key(_ value: String, _ right: CGFloat, _ y: CGFloat, primary: Bool = false) {
      let width = (primary ? 58.0 : 37.0) * scale
      let rect = CGRect(x: right - width, y: y - 12 * scale, width: width, height: 24 * scale)
      (primary ? accent : bubble).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 6 * scale, yRadius: 6 * scale).fill()
      label(value, rect.midX, y, 13, primary ? page : ink, .medium, anchor: 0.5)
    }
    func disc(_ center: CGPoint, _ radius: CGFloat, _ color: NSColor) {
      color.setFill()
      NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
        width: 2 * radius, height: 2 * radius)).fill()
    }

    if session.phase == .setup {
      let left = w / 2 - 400 * scale, right = w / 2 + 400 * scale
      func row(_ y: CGFloat) -> CGFloat { h / 2 + (y - 195) * scale }
      let connected = session.connectionHint.isEmpty
      let ready = connected && session.canStart(now)
      let tight = ready && camera.problem.isEmpty && session.tightFraming(now)
      label("Calibrate eye tracking", left, row(19), 26, ink, .semibold)
      label("Close", right - 46 * scale, row(19), 14, muted, anchor: 1)
      key("Esc", right, row(19))
      label(tight ? "Move back a little. Keep the top and bottom edges of the screen in Scene 3."
                  : "Center each eye in its preview. Face the screen.",
            left, row(51), 16, tight ? accent : muted)

      var missing = [Int]()
      // A disconnected board is drawn only once. Do not freeze a live image there.
      for (i, preview) in session.previews(now).enumerated() {
        let shot = connected ? preview : nil
        let rect = CGRect(x: left + CGFloat(i) * 272 * scale, y: row(79),
                          width: 256 * scale, height: 192 * scale)
        let radius = 10 * scale
        var found = false
        var state = "Waiting for video"
        if let shot {
          shot.draw(in: rect, radius: radius)
          if i == 2 {
            found = camera.screen
            state = found ? "\(camera.tags) of 10 markers" : "Finding screen"
          } else {
            let (eye, iris) = session.eyePosition(i, shot)
            found = eye != nil
            state = found ? (iris ? "Iris found" : "Pupil found") : "Finding eye"
            if let eye {
              let p = CGPoint(x: rect.minX + eye.x * rect.width, y: rect.minY + eye.y * rect.height)
              let ring = NSBezierPath(ovalIn: CGRect(x: p.x - 8 * scale, y: p.y - 8 * scale,
                                                    width: 16 * scale, height: 16 * scale))
              for (color, width) in [(NSColor.black, 3.5), (.white, 1.5)] {
                color.setStroke()
                ring.lineWidth = width * scale
                ring.stroke()
              }
            } else { missing.append(i + 1) }
          }
        } else {
          bubble.setFill()
          NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
          label("Camera \(i + 1)", rect.midX, rect.midY, 15, muted, anchor: 0.5)
        }
        label(["Eye 1", "Eye 2", "Scene 3"][i], rect.minX, row(292), 15, ink, .medium)
        if shot != nil, let rate = session.frameRate(i) {
          label(rate, rect.maxX, row(292), 13, muted, anchor: 1)
        }
        disc(CGPoint(x: rect.minX + 4 * scale, y: row(314)), 3.5 * scale, found ? success : muted)
        label(state, rect.minX + 14 * scale, row(314), 14, muted)
      }
      line.setFill()
      CGRect(x: left, y: row(338), width: right - left, height: max(1, scale)).fill()
      if ready {
        label("Look at each of the nine dots. Tap Space and keep looking until it moves.",
              left, row(368), 15, ink)
        label("Start calibration", right - 68 * scale, row(368), 15, accent, .semibold, anchor: 1)
        key("Space", right, row(368), primary: true)
      } else {
        let hint = missing.count == 2 ? "Center both eyes in the previews"
          : missing.first.map { "Center your eye in Camera \($0)" }
            ?? (camera.problem.isEmpty ? "Checking stability…" : camera.problem)
        label(connected ? hint : session.connectionHint, left, row(368), 15, accent, .medium)
      }
      label("Live preview only. No images are saved.", w / 2, h * 0.974, 13, muted, anchor: 0.5)
      return
    }

    guard let target = session.target else { return }
    let check = session.phase == .check
    let locked = session.fresh(now)
    label(check ? "Recenter" : "Dot \(session.index + 1) of 9", w / 2, h * 0.03, 17, ink, .semibold, anchor: 0.5)
    label(check ? "Cancel" : "Close", w * 0.81 - 46 * scale, h * 0.03, 14, muted, anchor: 1)
    key("Esc", w * 0.81, h * 0.03)
    let tip = session.holding ? "Keep looking at the dot" : "Hold your head still. Look at the dot and tap Space."
    label(tip, w * 0.38, h * 0.966, 16, ink, .medium, anchor: 0.5)
    let hint = camera.problem.isEmpty ? session.status : camera.problem
    if !hint.isEmpty {
      label(hint, w / 2, h * 0.405, 15, accent, .medium, anchor: 0.5)
    }
    let center = CGPoint(x: w * target.x, y: h * target.y)
    disc(center, 21, line)
    disc(center, 18, page)
    disc(center, 7, locked ? accent : ink)
    let progress = session.holdProgress(now, calibrating: true)
    if progress > 0 {
      let arc = NSBezierPath()
      arc.appendArc(withCenter: center, radius: 19.5, startAngle: -90,
                    endAngle: -90 + 360 * progress, clockwise: false)
      arc.lineWidth = 3
      accent.setStroke()
      arc.stroke()
    }
    session.presented(now)
  }
}
