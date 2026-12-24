import AppKit
import AVFoundation

// Reads *only* the forward-facing camera. Preview and gaze share their existing
// Feed with this reader. A voice-only look opens just the glasses scene port.
@objc(FriscoSceneReader)
public final class SceneReader: NSObject {
  private let queue = DispatchQueue(label: "frisco.scene", qos: .userInitiated)
  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private var owned: Feed?
  private var busy = false
  private var closed = false
  private var requested = 0.0
  private var last = 0.0
  private var jpeg: Data?
  @objc public private(set) var time = 0.0
  @objc public private(set) var error = ""

  // A normal dictation must never cause a permission dialog. A confirmed
  // scan may request access, but only when the correct USB camera is present.
  @objc public func open(_ explicit: Bool) {
    let defaults = UserDefaults(suiteName: "com.github.m4thyou.frisco.cameras") ?? .standard
    let feed = Feed(port: 2, index: 3, defaults: defaults)
    let devices = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
    guard devices.contains(where: { $0.uniqueID.lowercased() == feed.identifier }) else {
      error = "Connect the scene camera on hub port 2 and try again."
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      owned = feed
      let rotated = feed.rotated
      feed.monitor = { [weak self] buffer, arrival in
        self?.receive(buffer, arrival, rotated: rotated)
      }
      feed.refresh(devices)
    case .notDetermined where explicit:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
        DispatchQueue.main.async {
          guard let self, !self.closed else { return }
          self.open(false)
        }
      }
    default:
      error = "Allow Frisco to use the camera in System Settings, then try again."
    }
  }

  // Feed.consume and the Godot bridge both run on the main thread. At most
  // one buffer is being encoded and one completed exposure is waiting.
  func receive(_ buffer: CVPixelBuffer, _ arrival: Double, rotated: Bool) {
    guard !closed, !busy, arrival - requested < 0.35, arrival - last >= 0.045,
          CVPixelBufferGetWidth(buffer) == 640, CVPixelBufferGetHeight(buffer) == 480 else { return }
    last = arrival
    busy = true
    queue.async { [self] in
      let image = CIImage(cvPixelBuffer: buffer)
      let bytes = context.jpegRepresentation(
        of: rotated ? image.oriented(.down) : image, colorSpace: CGColorSpaceCreateDeviceRGB(),
        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.94])
      DispatchQueue.main.async { [self] in
        busy = false
        if !closed {
          jpeg = bytes
          time = arrival
        }
      }
    }
  }

  @objc public func take() -> Data? {
    requested = CACurrentMediaTime()
    if let problem = owned?.problem { error = problem }
    defer { jpeg = nil }
    return requested - time < 0.4 ? jpeg : nil
  }

  @objc public func close() {
    closed = true
    jpeg = nil
    owned?.monitor = nil
    owned?.refresh([])
    owned = nil
  }
}
