import AVFoundation
import Foundation

// Common host-clock origin for all three movies. Keep sensor orientation and
// record rotation per frame so the editor can transform overlays exactly once.
private final class DemoTrack {
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  let adaptor: AVAssetWriterInputPixelBufferAdaptor
  let slots = DispatchSemaphore(value: 3)
  var frames = 0
  var drops = 0
  var last = CMTime.invalid

  init(_ url: URL) throws {
    writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000,
        AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalKey: 30]
    ])
    input.expectsMediaDataInRealTime = true
    adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
      sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
    writer.add(input)
    writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
  }
}

final class DemoRecording {
  private let tracks: [DemoTrack]
  private let queue = DispatchQueue(label: "frisco.demo", qos: .utility)
  private let stream: FileHandle
  private let encoder = JSONEncoder()
  private let folder: URL
  private let origin: Double
  private var failed = false
  private var markers = [String: Double]()
  var onError: (() -> Void)?

  init() throws {
    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Frisco")
    let name = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let destination = root.appendingPathComponent(name + "-" + UUID().uuidString.prefix(6))
    folder = destination
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
    do {
      let url = destination.appendingPathComponent("timeline.ndjson")
      try Data().write(to: url)
      stream = try FileHandle(forWritingTo: url)
      tracks = try ["eye-1", "eye-2", "outward"].map {
        try DemoTrack(destination.appendingPathComponent($0 + ".mov"))
      }
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
    origin = CACurrentMediaTime()
  }

  private func fail() {
    guard !failed else { return }
    failed = true
    DispatchQueue.main.async { self.onError?() }
  }

  private func write(_ entry: Entry) {
    do {
      var data = try encoder.encode(entry)
      data.append(10)
      try stream.write(contentsOf: data)
    } catch { fail() }
  }

  func add(_ entry: Entry) {
    guard entry.time >= origin else { return }
    queue.async { self.write(entry) }
  }

  func mark(_ name: String) {
    let now = CACurrentMediaTime()
    markers[name] = now - origin
    add(Entry(event: name, time: now))
  }

  func drop(_ camera: Int, _ time: Double, _ reason: String) {
    queue.async {
      self.tracks[camera-1].drops += 1
      self.write(Entry(event: "drop", time: time, message: "cam\(camera) \(reason)"))
    }
  }

  func save(_ pixels: CVPixelBuffer, _ frame: Frame) {
    guard frame.time >= origin else { return }
    let track = tracks[frame.camera-1]
    guard track.slots.wait(timeout: .now()) == .success else {
      drop(frame.camera, frame.time, "queue full")
      return
    }
    queue.async { [self] in
      defer { track.slots.signal() }
      let pts = CMTime(seconds: frame.time - origin, preferredTimescale: 60000)
      guard track.writer.status == .writing else { fail(); return }
      guard track.input.isReadyForMoreMediaData, !track.last.isValid || pts > track.last,
            track.adaptor.append(pixels, withPresentationTime: pts) else {
        track.drops += 1
        write(Entry(event: "drop", time: frame.time, frame: frame, message: "encoder busy"))
        if track.writer.status == .failed { fail() }
        return
      }
      track.frames += 1
      track.last = pts
      write(Entry(event: "frame", time: frame.time, frame: frame))
    }
  }

  // Detach all taps first. Drain on stop (including app quit), never during tracking.
  func finish() -> String {
    let duration = CACurrentMediaTime() - origin
    let group = DispatchGroup()
    queue.sync {
      for track in tracks where track.writer.status == .writing {
        guard track.frames > 0 else { track.writer.cancelWriting(); continue }
        track.writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 60000))
        track.input.markAsFinished()
        group.enter()
        track.writer.finishWriting { group.leave() }
      }
    }
    group.wait()
    let complete = !failed && tracks.allSatisfy { $0.writer.status == .completed }
      && markers["syncStart"] != nil && markers["syncEnd"] != nil
    let manifest: [String: Any] = [
      "version": 1, "finished": complete, "origin": origin, "duration": duration,
      "clock": "Core Media host seconds. Movie seconds = timeline time - origin. Markers in movie seconds.",
      "markers": markers, "tracks": ["eye-1.mov", "eye-2.mov", "outward.mov"],
      "counts": tracks.map(\.frames), "drops": tracks.map(\.drops)
    ]
    do {
      try stream.synchronize()
      try stream.close()
      try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
    } catch { return "Recording write failed · Check Movies/Frisco" }
    let drops = tracks.reduce(0) { $0 + $1.drops }
    let status = complete ? "Saved" : "Incomplete recording"
    return "\(status) · Movies/Frisco/\(folder.lastPathComponent) · \(drops) dropped"
  }
}

struct Entry: Encodable {
  let event: String, time: Double
  var frame: Frame?, reading: Reading?, message: String?, pointer: CGPoint?
}
