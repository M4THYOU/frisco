import CoreVideo
import Foundation

/// Sensor-space observations, before any calibration or temporal filtering.
/// The fitted ellipse describes the outer edge of the iris, not the pupil.
struct Iris: Codable {
  let glint: CGPoint, center: CGPoint
  let contrast: Double, mass: Double
  let radiusX: Double, radiusY: Double, shear: Double
  let support: Double, residual: Double
  // Optional so earlier local session logs remain readable.
  var corner: Data? = nil
  // Present only when a compact peak on the iris replaced the bright reflection.
  var localReflection: Bool? = nil
  // The original sensor fit is retained only on ambiguous exposures. A
  // calibrated session must keep the same light source during wide turns.
  var primaryFit: [Double]? = nil

  enum Selection {
    case primaryOnly, preferPrimary, preferLocal
  }

  func observation(_ selection: Selection) -> Iris? {
    if selection == .preferLocal || localReflection != true { return self }
    guard let primaryFit else { return selection == .preferPrimary ? self : nil }
    return Iris.unpack(primaryFit, corner: corner)
  }

  // Confidence here is independent of the current gaze prediction.
  var usable: Bool {
    support >= 37 && contrast >= 40 && mass >= 300 && residual <= 2.5
      && distance(center, glint) < 0.98 * max(radiusX, radiusY)
  }

  static func detect(_ buffer: CVPixelBuffer, frame: Frame) -> Iris? {
    guard lockSensor(buffer) else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let green = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self) + 1
    var a = [Double](repeating: 0, count: Int(EB_EYE_COUNT))
    var profile = [UInt8](repeating: 0, count: Int(EB_PROFILE_COUNT))
    var primary = [Double](repeating: 0, count: Int(EB_EYE_COUNT))
    guard eb_auto_eye(green, Int32(CVPixelBufferGetBytesPerRow(buffer)), 4,
                      frame.rotated ? 1 : 0, Int32(frame.camera), &a, &profile, &primary) == 1,
      var fit = unpack(a, corner: frame.camera == 2 ? Data(profile) : nil)
    else { return nil }
    if primary[3] > 0 { fit.primaryFit = primary }
    return fit
  }

  private static func unpack(_ a: [Double], corner: Data?) -> Iris? {
    guard a.count == Int(EB_EYE_COUNT), a.allSatisfy(\.isFinite) else { return nil }
    return Iris(glint: CGPoint(x: a[0], y: a[1]), center: CGPoint(x: a[5], y: a[6]),
                contrast: a[2], mass: a[3], radiusX: a[7], radiusY: a[8],
                shear: a[9], support: a[10], residual: a[11], corner: corner,
                localReflection: a[4] == -1 ? true : nil)
  }
}

private func lockSensor(_ buffer: CVPixelBuffer) -> Bool {
  CVPixelBufferGetWidth(buffer) == 640 && CVPixelBufferGetHeight(buffer) == 480
    && CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA
    && CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
}

struct SurfacePose: Codable {
  enum Source: Int, Codable { case tags = 1, partial, borders, dots, displayEdges }
  let projection: Projection
  let source: Source
  let agreement: Double
  var rim: [Double]?
  var clip: [Double]?
}

// Median offsets keep motion blur and a hand crossing one side from
// redefining the monitor. A clipped side keeps its physical prior.
struct DisplayCalibration {
  private var clips = [[Double]]()
  private(set) var clip: [Double]?

  // Only a feature observed at the same location and scale on several
  // tagged frames may cross the handoff. Keep raw images out of the pose.
  mutating func observeClip(_ sample: [Double]) {
    guard sample.count == 2, abs(sample[0]) < 0.84,
          sample[1] > 0.045, sample[1] < 0.22 else { return }
    clips.append(sample)
    if clips.count > 45 { clips.removeFirst() }
    guard clips.count >= 7 else { return }
    let x = clips.map { $0[0] }.sorted()[clips.count / 2]
    let w = clips.map { $0[1] }.sorted()[clips.count / 2]
    let same = clips.filter { abs($0[0] - x) < 0.012 && abs($0[1] - w) < 0.008 }
    clip = same.count >= 7 && same.count * 4 >= clips.count * 3 ? [x, w] : nil
  }
  private var sides = [[Double]](repeating: [], count: 4)
  mutating func observe(_ values: [Double]) -> [Double]? {
    for i in 0..<4 where values[i] >= 0 {
      sides[i].append(values[i])
      if sides[i].count > 45 { sides[i].removeFirst() }
    }
    func median(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
    guard sides.contains(where: { $0.count >= 5 }) else { return nil }
    return sides.map { $0.count >= 5 ? median($0) : -1 }
  }
}

/// Confined to the scene camera's serial inference queue. Never share a prior
/// between displays, orientations, or runs. The original tag fit is preserved.
final class BoardTracker {
  private let board: Board
  private var state: UnsafeMutableRawPointer?
  private var rotated: Bool?
  private let seed: SurfacePose?
  private let learnDisplay: Bool
  private var calibration = DisplayCalibration()
  init(_ board: Board, seed: SurfacePose? = nil, learnDisplay: Bool = false) {
    self.board = board
    self.seed = seed
    self.learnDisplay = learnDisplay
  }

  // Live inference and recorded replay share the same detector selection.
  func read(_ buffer: CVPixelBuffer, frame: Frame, reader: TagReader) -> Scene {
    var scene = board.mode != .tags
      ? Scene(tags: [], board: board)
      : reader.read(buffer, rotated: frame.rotated, board: board)
    let pose = locate(buffer, frame: frame, scene: scene)
    if board.mode != .tags, let pose {
      scene = Scene(projection: pose.projection, optics: nil)
    }
    scene.surface = pose
    return scene
  }
  deinit { eb_release(state) }

  func locate(_ buffer: CVPixelBuffer, frame: Frame, scene: Scene) -> SurfacePose? {
    guard lockSensor(buffer) else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    if frame.rotated != rotated {
      eb_release(state)
      let centers = board.locations.flatMap { [$0.0, $0.1] }
      calibration = DisplayCalibration()
      if board.mode == .edges {
        let hint = rotated == nil ? seed?.projection.h : nil
        let rim = seed?.rim
        state = eb_display(board.size.width, board.size.height, hint?.count == 8 ? hint : nil,
                           rim?.count == 4 ? rim : nil)
        #if FRISCO_FIXED_DOTS
          if learnDisplay {
            eb_fixed(state)
            if hint != nil, let clip = seed?.clip, clip.count == 2 {
              eb_calibrated_clip(state, clip[0], clip[1])
            }
          }
        #endif
      } else if board.compact {
        state = eb_surface(board.size.width, board.size.height, board.cell, nil, centers, 4)
      } else {
        state = eb_surface(board.size.width, board.size.height, board.cell,
                           Board.patterns.flatMap { $0 }, centers, Int32(board.locations.count))
      }
      rotated = frame.rotated
    }
    guard let state else { return nil }
    let grouped = Dictionary(grouping: scene.tags, by: \.id)
    var corners = [Double](repeating: .nan, count: Int(EB_MAX_TAGS) * 8)
    for (id, tags) in grouped where board.locations.indices.contains(id) && tags.count == 1 {
      guard let tag = tags.first, tag.corners.count == 4 else { continue }
      for (i, p) in tag.corners.enumerated() {
        corners[8 * id + 2 * i] = p.x * 640
        corners[8 * id + 2 * i + 1] = p.y * 480
      }
    }
    // All edge samples and the initial fit must be in the original optical space.
    let raw = Board(size: board.size, extended: board.extended, mode: board.mode)
    let direct = Scene(tags: scene.tags, board: raw).projection?.h
      ?? Array(repeating: Double.nan, count: 8)
    let green = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self) + 1
    var v = [Double](repeating: 0, count: 9)
    let mode = eb_track(state, green, Int32(CVPixelBufferGetBytesPerRow(buffer)), 4,
                        frame.rotated ? 1 : 0, frame.time, corners, direct, &v)
    guard let source = SurfacePose.Source(rawValue: Int(mode)), v.allSatisfy(\.isFinite) else { return nil }
    var pose = SurfacePose(projection: Projection(h: Array(v.prefix(8))), source: source, agreement: v[8])
    if learnDisplay && source == .tags {
      var values = [Double](repeating: -1, count: 4)
      eb_measure_rim(state, &values)
      pose.rim = calibration.observe(values)
      #if FRISCO_FIXED_DOTS
        var clip = [Double](repeating: 0, count: 2)
        if eb_measure_clip(state, values[0], &clip) == 1 { calibration.observeClip(clip) }
      #endif
    }
    pose.clip = calibration.clip
    return pose
  }
}
