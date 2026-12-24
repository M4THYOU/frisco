import AVFoundation
import AppKit

final class Feed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  weak var bench: CaptureSink?
  let identifier: String
  let rotated: Bool
  private var serial = 0
  private var lastTime = 0.0
  var monitor: ((CVPixelBuffer, Double) -> Void)?
  // Optional, non-gating tap. A slow consumer must never suppress inference.
  var onExposure: ((CVPixelBuffer, Frame) -> Void)?
  var onDrop: ((Int, Double, String) -> Void)?
  private lazy var reader = TagReader()
  private let inference = DispatchQueue(label: "pupil", qos: .userInitiated)
  private var detector: (any PupilDetector)?
  private(set) var detectorFailed = false
  private var busy = false
  private var previous: Pupil?
  let session = AVCaptureSession()
  let output = AVCaptureVideoDataOutput()
  let queue: DispatchQueue
  var problem: String?
  let port: Int
  private(set) var lastFrame = 0.0

  init(port: Int, index: Int, modelURL: URL? = nil, defaults: UserDefaults = .standard) {
    self.port = port
    identifier =
      defaults.string(forKey: "camera.\(index)")?.lowercased() ?? "0x11\(port)00000c456366"
    rotated = defaults.object(forKey: "rotate180.port.\(port)") as? Bool ?? (index == 1)
    queue = DispatchQueue(label: "camera.\(port)")
    super.init()
    if index <= 2 {
      inference.async { [self] in
        do {
          let ready = try Detectors.make(modelURL)
          DispatchQueue.main.async { self.detector = ready }
        } catch {
          DispatchQueue.main.async { self.detectorFailed = true }
        }
      }
    }
  }

  private var attached: AVCaptureDevice?
  func refresh(_ devices: [AVCaptureDevice], keepCalibration: Bool = false) {
    let device = devices.first { $0.uniqueID.lowercased() == identifier }
    if attached?.isConnected == true && device != nil { return }
    if attached != nil {
      attached = nil
      previous = nil
      lastFrame = 0
      lastTime = 0
      if !keepCalibration { bench?.stop("Camera disconnected", at: CACurrentMediaTime()) }
      queue.async { [self] in
        session.stopRunning()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
      }
    }
    guard let device else {
      problem = "Camera missing"
      return
    }
    attached = device
    problem = nil
    start(device)
  }
  private func start(_ device: AVCaptureDevice) {
    queue.async { [self] in
      do {
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
          DispatchQueue.main.async { self.problem = "Input unavailable" }
          return
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
          DispatchQueue.main.async { self.problem = "Output unavailable" }
          return
        }
        session.addOutput(output)
        let formats = device.formats.filter {
          let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
          return d.width == 640 && d.height == 480
            && $0.videoSupportedFrameRateRanges.contains {
              $0.maxFrameRate >= 30 && $0.minFrameRate <= 30
            }
        }
        if let format = formats.first(where: {
          CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCMVideoCodecType_JPEG
        }) ?? formats.first {
          try device.lockForConfiguration()
          device.activeFormat = format
          device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
          device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
          device.unlockForConfiguration()
        }
        session.startRunning()
      } catch { DispatchQueue.main.async { self.problem = error.localizedDescription } }
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
    let arrival = CACurrentMediaTime()
    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
    let time =
      session.synchronizationClock.map {
        CMSyncConvertTime(pts, from: $0, to: CMClockGetHostTimeClock()).seconds
      } ?? .nan
    DispatchQueue.main.async { [self] in
      consume(buffer, time: time, arrival: arrival)
    }
  }

  func consume(_ buffer: CVPixelBuffer, time: Double, arrival: Double) {
    lastFrame = arrival
    monitor?(buffer, arrival)
    if monitor != nil && bench == nil { return }
    let active = bench.flatMap { $0.listening ? $0 : nil }
    let camera = 5 - port
    serial += 1
    guard time.isFinite, time > lastTime, arrival - time < 0.25, arrival - time > -0.01 else {
      onDrop?(camera, arrival, "invalid timestamp")
      // An arrival-only timestamp can supply a preview,
      // never a synchronized gaze estimate.
      let frame = Frame(
        camera: camera, id: serial, time: arrival, arrival: arrival,
        rotated: rotated, rawTime: time.isFinite ? time : nil,
        arrivalFallback: true)
      active?.preview(buffer, frame)
      return
    }
    lastTime = time
    let stamp = Frame(
      camera: camera, id: serial, time: time, arrival: arrival,
      rotated: rotated)
    if let active, CVPixelBufferGetWidth(buffer) != 640 || CVPixelBufferGetHeight(buffer) != 480 {
      problem = "Expected 640 × 480 video"
      active.stop("Camera resolution changed", at: arrival)
      active.receive(Reading(frame: stamp))
      return
    }
    let frame = active?.rig.stamp(stamp) ?? stamp
    onExposure?(buffer, frame)
    active?.preview(buffer, frame)
    track(buffer, frame: frame, sink: active)
  }

  func captureOutput(
    _ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    let now = CACurrentMediaTime()
    DispatchQueue.main.async {
      self.onDrop?(5 - self.port, now, "AVFoundation")
    }
  }

  // One outstanding inference per camera. A missed inference is a missing
  // observation even if the raw frame was successfully saved for replay.
  private func track(_ buffer: CVPixelBuffer, frame: Frame, sink: CaptureSink?) {
    let rotated = frame.rotated
    guard !busy else {
      sink?.receive(Reading(frame: frame))
      return
    }
    if port == 2 {
      guard let sink else { return }
      busy = true
      let tracker = sink.tracker
      inference.async { [self] in
        let scene = tracker.read(buffer, frame: frame, reader: reader)
        let observation = Reading(frame: frame, scene: scene)
        DispatchQueue.main.async {
          self.busy = false
          // Calibration may have finished while the old board was in flight.
          guard sink.tracker === tracker else { return }
          sink.receive(observation)
        }
      }
      return
    }
    let detector = self.detector
    busy = true
    let anchor =
      previous?.center ?? (port == 4 ? CGPoint(x: 0.49, y: 0.48) : CGPoint(x: 0.36, y: 0.61))
    let start = CACurrentMediaTime()
    inference.async { [self] in
      let iris = Iris.detect(buffer, frame: frame)
      let result = Result { try detector?.detect(buffer, rotated: rotated, anchor: anchor) }
      DispatchQueue.main.async { [self] in
        busy = false
        let candidate = try? result.get()
        let stable = candidate.flatMap { pupil in
          previous.map { agrees(pupil.center, $0.center) } == true
            && CACurrentMediaTime() - start < 0.2 ? pupil : nil
        }
        previous = candidate
        sink?.receive(
          Reading(frame: frame, pupil: stable?.center, shape: stable?.shape, iris: iris))
      }
    }
  }
}
