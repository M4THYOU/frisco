import AppKit
import AVFoundation

// Scene exposures can also enter the local 3D fitter. No eye frames cross that boundary.
@objc(FriscoGlasses)
public final class Glasses: NSObject {
  @objc public let scene = SceneReader()
  private let calibration: CalibrationView
  private let feeds: [Feed]
  private let bench: TrackingSession
  private let discovery = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.external], mediaType: .video, position: .unspecified)
  private var nextScan = 0.0
  private var nextDraw = 0.0
  private var drawnPhase: TrackingSession.Phase?
  private var drawnHint = ""
  private var lastSample = 0.0
  private var requesting = false
  private var closed = false
  private var connectedSince = 0.0
  private var retryAt = [Int: Double]()
  @objc public private(set) var recovery = ""
  @objc public private(set) var error = ""
  @objc public private(set) var stage = "setup"
  @objc public private(set) var fresh = false
  @objc public private(set) var valid = false
  @objc public private(set) var point = CGPoint.zero
  @objc public var status: String { bench.status }
  @objc public var needsScreenHint: Bool {
    stage == "tracking" && recovery.isEmpty && bench.needsScreenHint(CACurrentMediaTime())
  }
  @objc public var index: Int { bench.index }
  @objc public var ready: Bool { bench.phase == .setup && bench.connectionHint.isEmpty && bench.canStart(CACurrentMediaTime()) }
  @objc public var holding: Bool { bench.holding }

  @objc public init(width: Int, height: Int, model: String, palette: [String: NSColor]) {
    calibration = CalibrationView(palette)
    let defaults = UserDefaults(suiteName: "com.github.m4thyou.frisco.cameras") ?? .standard
    let url = model.isEmpty ? nil : URL(fileURLWithPath: model, isDirectory: true)
    feeds = [4, 3, 2].enumerated().map {
      Feed(port: $0.element, index: $0.offset + 1, modelURL: url, defaults: defaults)
    }
    bench = TrackingSession(size: CGSize(width: width, height: height),
                      sceneRotated: feeds[2].rotated)
    super.init()
    for feed in feeds { feed.bench = bench }
    observeScene(false)
  }

  // Keep only the most recent exposure per camera while the preview is open.
  private var exposures = [CVPixelBuffer?](repeating: nil, count: 3)
  private lazy var renderer = CIContext(options: [.cacheIntermediates: false])
  private var standalone = false

  private func observeScene(_ preview: Bool) {
    let rotated = feeds[2].rotated
    feeds[2].monitor = { [weak self] buffer, arrival in
      if preview { self?.exposures[2] = buffer }
      self?.scene.receive(buffer, arrival, rotated: rotated)
    }
  }

  @objc public func startPreview(_ standalone: Bool) {
    self.standalone = standalone
    for (i, feed) in feeds.enumerated() {
      if standalone { feed.bench = nil }
      if i < 2 { feed.monitor = { [weak self] buffer, _ in self?.exposures[i] = buffer } }
    }
    observeScene(true)
  }

  @objc public func endPreview() {
    for feed in feeds { feed.monitor = nil }
    exposures = [nil, nil, nil]
    if !closed { observeScene(false) }
  }

  @objc public func preview(_ bytes: UnsafeMutableRawPointer) -> String {
    let now = CACurrentMediaTime()
    if standalone && now >= nextScan {
      nextScan = now + 0.75
      scan(now)
    }
    // Two eye images at half size beside the full resolution scene.
    let regions = [CGRect(x: 640, y: 240, width: 320, height: 240),
                   CGRect(x: 640, y: 0, width: 320, height: 240),
                   CGRect(x: 0, y: 0, width: 640, height: 480)]
    guard let ctx = CGContext(data: bytes, width: 960, height: 480, bitsPerComponent: 8,
        bytesPerRow: 3840, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      return "Cannot display camera feeds."
    }
    ctx.clear(CGRect(x: 0, y: 0, width: 960, height: 480))
    var missing = [String]()
    for (i, feed) in feeds.enumerated() {
      guard let buffer = exposures[i], now - feed.lastFrame < 0.6 else {
        missing.append(String(feed.port))
        continue
      }
      let source = CIImage(cvPixelBuffer: buffer)
      let image = feed.rotated ? source.oriented(.down) : source
      if let frame = renderer.createCGImage(image, from: image.extent) {
        ctx.draw(frame, in: regions[i])
      } else { missing.append(String(feed.port)) }
    }
    if !error.isEmpty { return error }
    if !bench.connectionHint.isEmpty { return bench.connectionHint }
    if let failed = feeds.first(where: { $0.problem != nil }) {
      return "Hub port \(failed.port): " + (failed.problem ?? "")
    }
    return missing.isEmpty ? "" : "Waiting for video on hub ports " + missing.joined(separator: ", ")
  }

  private var calibrated: Bool { bench.phase == .live || bench.phase == .check }

  private func scan(_ now: Double) {
    let devices = discovery.devices
    let missing = feeds.filter { feed in
      !devices.contains { $0.uniqueID.lowercased() == feed.identifier }
    }
    if !missing.isEmpty && !standalone && !calibrated {
      for feed in feeds { feed.refresh([]) }
      connectedSince = 0
      bench.connectionHint = missing.count == 3 ? "Plug in the glasses on the same hub and Mac port"
        : "Check hub ports " + missing.map { String($0.port) }.joined(separator: ", ")
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      if connectedSince == 0 { connectedSince = now }
      bench.connectionHint = ""
      for feed in feeds { feed.refresh(devices, keepCalibration: calibrated) }
    case .notDetermined:
      bench.connectionHint = "Allow camera access to use the glasses"
      if !requesting {
        requesting = true
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
          DispatchQueue.main.async { self?.nextScan = 0 }
        }
      }
    default:
      error = "Allow Frisco in System Settings → Privacy & Security → Camera, then try again."
    }
  }

  // A blocked main queue can delay both polling and delivery. Give queued
  // frames a chance to arrive before restarting only the affected feed.
  private func checkVideo(_ now: Double) {
    recovery = ""
    guard connectedSince > 0 else {
      retryAt.removeAll()
      return
    }
    for feed in feeds {
      let stale = now - max(feed.lastFrame, connectedSince) > (feed.lastFrame == 0 ? 6 : 2)
      guard stale || feed.problem != nil else {
        retryAt[feed.port] = nil
        continue
      }
      guard calibrated else {
        // Delivery runs on the main queue too. A late poll can see a stale
        // timestamp just before the queued frames arrive. Recheck once the
        // queue has had time to drain. Never extend a pending deadline.
        if feed.problem == nil {
          let deadline = retryAt[feed.port] ?? (now + 1)
          retryAt[feed.port] = deadline
          if now < deadline { continue }
        }
        error = "No video from hub port \(feed.port). Check the connection and reopen tracking."
        return
      }
      if bench.phase == .check { bench.cancelOptional(now) }
      recovery = "Waiting for camera on hub port \(feed.port)…"
      if let deadline = retryAt[feed.port] {
        if now >= deadline {
          feed.refresh([], keepCalibration: true)
          feed.refresh(discovery.devices, keepCalibration: true)
          retryAt[feed.port] = now + 6
        }
      } else {
        retryAt[feed.port] = now + 1
      }
    }
  }

  private var demo: DemoRecording?
  @objc public private(set) var demoFailed = false

  @objc public func startDemo() -> String {
    guard !closed, !standalone, bench.phase == .live, demo == nil else {
      return "Calibrate glasses before recording."
    }
    do {
      let take = try DemoRecording()
      demo = take
      demoFailed = false
      take.onError = { [weak self, weak take] in
        if let take, self?.demo === take { self?.demoFailed = true }
      }
      for feed in feeds {
        feed.onExposure = take.save
        feed.onDrop = take.drop
      }
      bench.onReading = { reading in
        guard reading.frame.camera != 3 else { return }
        take.add(Entry(event: "eye", time: reading.frame.time, reading: reading))
      }
      return ""
    } catch { return "Cannot record glasses: " + error.localizedDescription }
  }

  @objc public func markDemo(_ opening: Bool) {
    demo?.mark(opening ? "syncStart" : "syncEnd")
  }

  @objc public func stopDemo() -> String {
    guard let take = demo else { return "" }
    for feed in feeds { feed.onExposure = nil; feed.onDrop = nil }
    bench.onReading = nil
    demo = nil
    demoFailed = false
    return take.finish()
  }

  @objc public func poll() {
    guard !closed else { return }
    let now = CACurrentMediaTime()
    if now >= nextScan {
      nextScan = now + 0.75
      scan(now)
      if !calibrated, connectedSince > 0, let failed = feeds.first(where: { $0.problem != nil }) {
        error = "Camera on hub port \(failed.port) could not start. " + (failed.problem ?? "")
      }
    }
    if !standalone && feeds.contains(where: { $0.detectorFailed }) {
      error = "Cannot load the eye model. Run ./setup pupil or select contrast."
      return
    }
    checkVideo(now)
    bench.tick(now)
    switch bench.phase {
    case .setup: stage = "setup"
    case .calibration: stage = "targets"
    case .check: stage = "refresh"
    case .live:
      stage = "tracking"
      drawnPhase = .live
    default: error = "Glasses disconnected or video changed. Reconnect and start calibration again."
    }
    fresh = false
    valid = false
    guard stage == "tracking", recovery.isEmpty, let t = bench.sampleTime else { return }
    fresh = t > lastSample
    lastSample = t
    if let p = bench.dot, p.x.isFinite, p.y.isFinite {
      point = p
      valid = true
      if fresh { demo?.add(Entry(event: "gaze", time: t, pointer: p)) }
    }
  }

  @objc public func space() {
    guard bench.phase != .live, bench.connectionHint.isEmpty else { return }
    bench.space(CACurrentMediaTime())
    nextDraw = 0
  }
  @objc public func recenter() { bench.recenter(CACurrentMediaTime()) }
  @objc public func cancel() { bench.cancelOptional(CACurrentMediaTime()) }
  @objc public func restore() { bench.restoreCalibration() }
  @objc public func close() {
    _ = stopDemo()
    closed = true
    scene.close()
    endPreview()
    for feed in feeds {
      feed.bench = nil
      feed.refresh([])
    }
  }

  // The Canvas replaces the calibration texture as soon as the fit succeeds.
  @objc public var needsDraw: Bool {
    if bench.phase == .live { return false }
    if drawnPhase != bench.phase || drawnHint != bench.connectionHint { return true }
    return bench.connectionHint.isEmpty && CACurrentMediaTime() >= nextDraw
  }
  @objc public func draw(_ bytes: UnsafeMutableRawPointer) {
    let w = Int(bench.bounds.width), h = Int(bench.bounds.height)
    guard let ctx = CGContext(data: bytes, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      error = "Unable to draw the calibration board."
      return
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    calibration.draw(bench, now: CACurrentMediaTime())
    drawnPhase = bench.phase
    drawnHint = bench.connectionHint
    nextDraw = CACurrentMediaTime() + 1.0 / 20
  }
}
