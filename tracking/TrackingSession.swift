import AppKit

protocol CaptureSink: AnyObject {
  var board: Board { get }
  var tracker: BoardTracker { get }
  var rig: Rig { get }
  var listening: Bool { get }
  func preview(_ buffer: CVPixelBuffer, _ frame: Frame)
  func receive(_ reading: Reading)
  func stop(_ reason: String, at now: Double)
}
final class TrackingSession: NSView, CaptureSink {
  var listening: Bool { phase != .stopped }
  enum Phase: String { case setup, calibration, check, live, stopped }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  private(set) var board: Board
  let rig: Rig, sceneRotated: Bool
  var matcher = Matcher(lowLatency: true)
  private var displaySeed: SurfacePose?
  private(set) var phase = Phase.setup {
    didSet {
      let mode: Board.Mode = phase == .live ? .edges : .tags
      if board.mode != mode {
        // The last physical calibration locates the display. A new tracker
        // must corroborate it in the current image before returning a pose.
        board.mode = mode
        tracker = BoardTracker(board, seed: displaySeed, learnDisplay: true)
        matcher = Matcher(lowLatency: true)
        latest = nil
        screenLost = nil
        dot = nil
      }
    }
  }
  private var fixes = [Fix]()
  lazy var tracker = BoardTracker(board, learnDisplay: true)
  private var preferIris = false
  private var irisPreview = false
  private var gaze: SessionGaze?
  private var light: LightCalibration?
  private var model: Model?
  private var latest: Triple?
  private var screenLost: Double?

  // A short loss of the outline is normal during a head turn. Give a
  // brief hint only while fresh scene frames keep missing the display.
  func needsScreenHint(_ now: Double) -> Bool {
    guard let start = screenLost, let frame = latest, now - frame.time < 0.35
    else { return false }
    return (1.5..<6.5).contains(frame.time - start)
  }
  var sampleTime: Double? { latest?.time }
  var holding: Bool { start != nil }
  var status: String { message }
  var connectionHint = ""
  private var batch = [Triple]()
  private var start: Double?
  private var message = ""
  private(set) var dot: CGPoint?
  private var correction: Recenter?
  private var displayPending = false
  private var locks = [Double]()
  private var irisLocks = [(time: Double, a: Int, b: Int)]()
  static let grid = [0.16, 0.50, 0.84].flatMap { y in
    [0.22, 0.50, 0.78].map { CGPoint(x: $0, y: y) }
  }
  var index: Int { phase == .calibration ? fixes.count : 0 }
  var target: CGPoint? {
    if phase == .check { return CGPoint(x: 0.5, y: 0.5) }
    return phase == .calibration && index < 9 ? Self.grid[index] : nil
  }
  init(size: CGSize, sceneRotated: Bool) {
    self.sceneRotated = sceneRotated
    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Frisco")
    rig = Rig.load(root, size: size, rotated: sceneRotated)
    board = Board(size: size, optics: rig.optics, extended: true)
    super.init(frame: CGRect(origin: .zero, size: size))
  }
  required init?(coder: NSCoder) { fatalError() }
  func show(_ now: Double) { displayPending = target != nil }
  func presented(_ now: Double) { displayPending = false }
  // Show each camera even when the tracker cannot assemble a synchronized triple.
  private(set) var liveStrip: CameraStrip? = CameraStrip()
  private var observations = [[Reading]](repeating: [], count: 3)
  private var arrivals = [[Double]](repeating: [], count: 3)
  func preview(_ buffer: CVPixelBuffer, _ frame: Frame) {
    guard phase == .setup else { return }
    let i = frame.camera - 1
    arrivals[i].removeAll { frame.arrival - $0 > 1 }
    arrivals[i].append(frame.arrival)
    liveStrip?.live(buffer, frame)
  }
  func previews(_ now: Double) -> [CameraStrip.Preview?] {
    guard let liveStrip else { return [] }
    return liveStrip.snapshot().map { shot in
      guard let shot, now - shot.frame.arrival < 0.6 else { return nil }
      return shot
    }
  }
  var onReading: ((Reading) -> Void)?
  func receive(_ r: Reading) {
    onReading?(r)
    if phase == .setup {
      let i = r.frame.camera - 1
      observations[i].removeAll { r.frame.arrival - $0.frame.arrival > 0.6 }
      observations[i].append(r)
    }
    matcher.add(r)
  }
  // Setup chooses a capture method. The completed fit determines which
  // observations can actually recenter the live tracker.
  private var irisMode: Bool {
    switch phase {
    case .setup: return false
    case .check: return gaze != nil
    case .live: return irisPreview
    default: return preferIris || irisPreview
    }
  }
  private func pairedIris(_ v: Triple) -> Bool {
    if phase == .check || (irisPreview && gaze?.singleEye != nil) {
      return gaze?.readyForIris(v) == true
    }
    return v.readyForIris
  }
  func fresh(_ now: Double) -> Bool {
    guard let v = latest, now - v.time < 0.35 else { return false }
    if phase == .setup { return v.readyForIris || v.usable }
    return irisMode ? pairedIris(v) : v.usable
  }
  // A single paired iris reading amid steady pupils must not select the
  // iris-only capture path. Keep the four-frame check across both methods.
  private func irisLock(_ now: Double, since: Double = -.infinity) -> Bool {
    guard let last = irisLocks.last, now - last.time < 0.35 else { return false }
    return irisLocks.contains {
      $0.time >= since && now - $0.time < 0.65 && $0.a != last.a && $0.b != last.b
    }
  }
  func canStart(_ now: Double) -> Bool {
    fresh(now) && locks.filter { now - $0 < 0.65 }.count >= 4
      && (irisLock(now) || latest?.usable == true)
  }
  // Surface poses are fitted in the raw Scene 3 preview, even with a lens profile.
  // Require repeated measurements so a passing tilt doesn't trigger the setup tip.
  static func tightFraming(_ readings: [Reading], now: Double) -> Bool {
    // A cropped corner is common. With both sides off camera, leave room
    // above the top bezel and keep the bottom edge visible. A measured
    // clip already supplies an anchor for this close view.
    let tight = readings.suffix(8).filter { reading in
      guard now - reading.frame.arrival < 0.45, let pose = reading.scene?.surface,
        pose.clip == nil, pose.source == .tags || pose.source == .partial
      else { return false }
      let p = pose.projection
      return p.camera(CGPoint(x: 0, y: 0.5)).x < 0
        && p.camera(CGPoint(x: 1, y: 0.5)).x > 1
        && (p.camera(CGPoint(x: 0.5, y: 0)).y < 0.05
          || p.camera(CGPoint(x: 0.5, y: 1)).y > 1)
    }
    return tight.count >= 6
  }
  func space(_ now: Double) {
    guard start == nil, !displayPending else { return }
    switch phase {
    case .setup:
      guard canStart(now) else {
        message = "Waiting for steady eye and screen tracking"
        return
      }
      preferIris = irisLock(now)
      tracker = BoardTracker(board, learnDisplay: true)
      matcher = Matcher(lowLatency: true)
      message = ""
      liveStrip = nil
      observations.removeAll()
      arrivals.removeAll()
      phase = .calibration
      show(now)
    case .calibration, .check:
      guard target != nil else { return }
      start = now + 0.20
      if irisMode && (phase == .calibration || phase == .check), let target {
        // A one-eye recenter cannot acquire a second calibrated eye.
        light = LightCalibration(
          target, start: now + 0.20, waitForPair: phase != .check || gaze?.singleEye == nil)
      }
      batch.removeAll()
      message = ""
    default: break
    }
  }
  func restoreCalibration() {
    guard phase == .live else { return }
    correction = nil
    gaze = SessionGaze(fixes, size: board.size, recoverMissing: true)
    dot = nil
    message = "Original calibration restored"
  }
  func recenter(_ now: Double) {
    if phase == .live {
      phase = .check
      irisLocks.removeAll()
      message = ""
      dot = nil
      show(now)
    }
  }
  func cancelOptional(_ now: Double) {
    if phase == .check {
      message = ""
      start = nil
      light = nil
      batch.removeAll()
      irisPreview = gaze != nil
      phase = .live
      show(now)
    }
  }
  func stop(_ reason: String, at now: Double) {
    guard phase != .setup else { return }
    message = reason + "  •  " + message
    phase = .stopped
    needsDisplay = true
  }
  func tick(_ now: Double) {
    if phase == .stopped { return }
    let mode = board.mode
    for v in matcher.drain(now, waitForLateEye: true) {
      consume(v, now: now)
      if board.mode != mode { break }
    }
    if now - (latest?.time ?? 0) > 0.20 { dot = nil }
    if let start, phase == .calibration || phase == .check, now - start > 4 {
      light = nil
      self.start = nil
      batch.removeAll()
      message = "Hold timed out  •  Tap Space to retry"
    }
  }
  func consume(_ v: Triple, now: Double) {
    if let prev = latest, v.time <= prev.time { return }
    locks.removeAll { now - $0 > 0.65 }
    irisLocks.removeAll { now - $0.time > 0.65 }
    let paired = pairedIris(v)
    if paired, let a = v.a, let b = v.b {
      irisLocks.append((v.time, a.frame.id, b.frame.id))
    }
    if paired || v.usable { locks.append(v.time) }
    if board.mode == .edges && v.surface == nil && v.world.scene != nil {
      if screenLost == nil || v.time - (latest?.time ?? 0) > 0.35 { screenLost = v.time }
    } else {
      screenLost = nil
    }
    latest = v
    if board.mode == .tags, var pose = v.world.scene?.surface {
      if pose.rim == nil { pose.rim = displaySeed?.rim }
      displaySeed = pose
    }
    let selected = model?.candidates.estimate(correction?.apply(v) ?? v, method: .curve)
    let trackedGaze = gaze?.estimate(v)
    if phase == .live {
      dot = irisPreview ? trackedGaze?.point : selected?.point
      if board.mode == .edges && v.surface == nil { dot = nil }
    }
    guard let start, let target, v.time >= start else { return }
    guard phase == .calibration || phase == .check else { return }
    // The first real target can supply a better view than the setup previews.
    // Promote only on fresh, repeated pairs taken after the Space gate.
    if phase == .calibration, fixes.isEmpty, !preferIris, paired, irisLock(now, since: start) {
      preferIris = true
      batch.removeAll()
      light = LightCalibration(target, start: start)
    }
    if let hold = light {
      // Keep distinct synchronized samples with every calibrated eye
      // present. A binocular session still requires both eyes.
      if phase == .check {
        guard paired, let gaze, var a = v.a, var b = v.b,
          !hold.batch.contains(where: {
            $0.a?.frame.id == a.frame.id || $0.b?.frame.id == b.frame.id
          })
        else { return }
        a.iris = gaze.selectedIris(v.a, eye: 0)
        b.iris = gaze.selectedIris(v.b, eye: 1)
        light?.add(Triple(world: v.world, a: a, b: b))
      } else {
        light?.add(v)
      }
      guard let fix = light?.result else { return }
      light = nil
      accept(fix, now: now)
      return
    }
    guard v.synced, v.world.scene?.projection != nil, v.a?.pupil != nil || v.b?.pupil != nil,
      v.within(start, start + 4)
    else { return }
    if let last = batch.last, v.time - last.time > 0.45 { batch.removeAll() }
    batch.removeAll { v.time - $0.time > 2.2 }
    if batch.contains(where: { $0.a?.frame.id == v.a?.frame.id || $0.b?.frame.id == v.b?.frame.id })
    {
      return
    }
    batch.append(v)
    if batch.count > 12 { batch.removeFirst() }
    let allow =
      phase == .calibration && v.time - start > 1.3 && !fixes.contains(where: { $0.single })
    guard
      let fix = Fix(batch, target: target)
        ?? (allow ? Fix(batch, target: target, allowSingle: true) : nil),
      fix.single || batch.allSatisfy(\.usable)
    else { return }
    accept(fix, now: now)
  }
  private func accept(_ fix: Fix, now: Double) {
    if phase == .check {
      self.start = nil
      batch.removeAll()
      let candidate = Recenter(fixes, anchor: fix)
      phase = .live
      let accepted = gaze?.recenter(fix.samples) ?? (candidate != nil)
      irisPreview = gaze != nil
      if accepted {
        correction = candidate
      }
      message = accepted ? "Recentered" : "Recenter rejected. Previous calibration kept."
      show(now)
      return
    }
    fixes.append(fix)
    self.start = nil
    batch.removeAll()
    if fixes.count == 9 {
      model = Model(fixes)
      gaze = SessionGaze(fixes, size: board.size, recoverMissing: true)
      irisPreview = gaze != nil
      if gaze != nil || model != nil {
        phase = .live
        if let eye = gaze?.singleEye {
          message = "Tracking with Camera \(eye + 1) only"
        } else if gaze == nil {
          message = "Using pupil tracking. Check the pointer before you select."
        }
      } else {
        fixes.removeAll()
        message = "Poor fit  •  Recenter and repeat the nine dots"
      }
    }
    show(now)
  }
  func cameraStatus(_ now: Double) -> (tags: Int, screen: Bool, problem: String, borders: Bool) {
    let current = latest.flatMap { now - $0.time < 0.35 ? $0 : nil }
    let tags = current?.world.scene?.tags.count ?? 0
    let screen =
      current.map { v in
        let surface = v.surface != nil
        let projection = v.world.scene?.projection != nil
        guard phase == .setup else { return irisMode ? surface : projection }
        // A pupil pair needs a tag projection. An iris pair needs a surface.
        let irises = v.a?.iris?.usable == true && v.b?.iris?.usable == true
        let pupils = v.a?.pupil != nil && v.b?.pupil != nil
        if !irises && !pupils { return surface || projection }
        return (irises && surface) || (pupils && projection)
      } ?? false
    // A blink can interrupt a single reading without interrupting a hold.
    // Debounce only the hint. Setup, accepted samples and the pointer still
    // require fresh evidence from the cameras.
    let briefLoss =
      irisMode && (phase == .calibration || phase == .check)
      && irisLocks.contains { now - $0.time < 0.35 }
    let problem: String
    if let current {
      if !screen {
        problem = "Recenter the screen in Camera 3"
      } else if !current.synced {
        problem = "Waiting for synchronized frames"
      } else if fresh(now) || briefLoss {
        problem = ""
      } else if irisMode, let eye = gaze?.singleEye {
        problem = "Center your eye in Camera \(eye + 1)"
      } else {
        func found(_ r: Reading?, eye: Int) -> Bool {
          if phase == .setup { return r?.pupil != nil || r?.iris?.usable == true }
          guard irisMode else { return r?.pupil != nil }
          if phase == .check, let gaze { return gaze.acceptsIris(r, eye: eye) }
          return r?.iris?.usable == true
        }
        let a = found(current.a, eye: 0)
        let b = found(current.b, eye: 1)
        if a && b {
          problem = "Adjust the glasses until both eyes track together"
        } else {
          problem = a == b ? "Keep both eyes in view" : "Center your eye in Camera \(a ? 2 : 1)"
        }
      }
    } else {
      problem = "Waiting for Camera 3"
    }
    return (tags, screen, problem, current?.world.scene?.surface?.source == .borders)
  }
  func eyePosition(_ i: Int, _ shot: CameraStrip.Preview) -> (CGPoint?, Bool) {
    let r = observations[i].filter {
      $0.frame.rotated == shot.frame.rotated && abs($0.frame.arrival - shot.frame.arrival) < 0.08
    }.min { abs($0.frame.id - shot.frame.id) < abs($1.frame.id - shot.frame.id) }
    let iris = r?.iris.flatMap { $0.usable ? $0 : nil }
    let point = iris.map { CGPoint(x: $0.center.x / 640, y: $0.center.y / 480) } ?? r?.pupil
    return (point, iris != nil)
  }
  func frameRate(_ i: Int) -> String? {
    let times = arrivals[i]
    guard let first = times.first, let last = times.last, last > first else { return nil }
    return String(format: "%.0f fps", Double(times.count - 1) / (last - first))
  }
  func tightFraming(_ now: Double) -> Bool { Self.tightFraming(observations[2], now: now) }
  func holdProgress(_ now: Double, calibrating: Bool) -> Double {
    let elapsed = max(0, now - (start ?? now))
    guard calibrating else { return min(1, elapsed / 2) }
    guard let light else { return min(0.95, Double(batch.count) / 12) }
    // The timer alone cannot complete a sparse, moving or empty hold.
    let visible = light.batch.filter { $0.a?.iris?.usable == true || $0.b?.iris?.usable == true }
    return min(
      0.95, elapsed / SessionGaze.holdDuration, Double(light.batch.count) / 8,
      Double(visible.count) / 5)
  }
}
