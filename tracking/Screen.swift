import AppKit
import CoreVideo

func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
func median(_ a: [Double]) -> Double {
  precondition(!a.isEmpty)
  let v = a.sorted()
  return (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
}
func middle(_ a: [CGPoint]) -> CGPoint {
  CGPoint(x: median(a.map { Double($0.x) }), y: median(a.map { Double($0.y) }))
}

// Small normalized-coordinate systems only. Solve normal equations by pivoting.
func solveRows(_ data: [[Double]], weights: [Double]? = nil) -> [Double]? {
  guard let width = data.first?.count else { return nil }
  let n = width - 1
  var a = [[Double]](repeating: [Double](repeating: 0, count: width), count: n)
  for (k, row) in data.enumerated() {
    for i in 0..<n {
      let v = row[i] * (weights?[k] ?? 1)
      for j in 0...n { a[i][j] += v * row[j] }
    }
  }
  for i in 0..<n {
    var pivot = i
    for j in i..<n where abs(a[j][i]) > abs(a[pivot][i]) { pivot = j }
    a.swapAt(i, pivot)
    let scale = a[i][i]
    if abs(scale) < 1e-9 { return nil }
    for j in i...n { a[i][j] /= scale }
    for k in 0..<n where k != i {
      let f = a[k][i]
      for j in i...n { a[k][j] -= f * a[i][j] }
    }
  }
  return a.map { $0[n] }
}

struct Projection: Codable {
  // Top-left normalized display coordinates -> top-left scene image coordinates.
  let h: [Double]
  func camera(_ p: CGPoint) -> CGPoint {
    let x = p.x
    let y = p.y
    let z = h[6] * x + h[7] * y + 1
    return CGPoint(x: (h[0] * x + h[1] * y + h[2]) / z, y: (h[3] * x + h[4] * y + h[5]) / z)
  }
  func screen(_ p: CGPoint) -> CGPoint? {
    let a = h[0] - p.x * h[6]
    let b = h[1] - p.x * h[7]
    let c = p.x - h[2]
    let d = h[3] - p.y * h[6]
    let e = h[4] - p.y * h[7]
    let f = p.y - h[5]
    let det = a * e - b * d
    guard abs(det) > 1e-6 else { return nil }
    return CGPoint(x: (c * e - b * f) / det, y: (a * f - c * d) / det)
  }
  static func fit(_ pairs: [(CGPoint, CGPoint)]) -> Projection? {
    var rows = [[Double]]()
    for (p, q) in pairs {
      let x = p.x
      let y = p.y
      let u = q.x
      let v = q.y
      rows.append([x, y, 1, 0, 0, 0, -x * u, -y * u, u])
      rows.append([0, 0, 0, x, y, 1, -x * v, -y * v, v])
    }
    guard let h = solveRows(rows) else { return nil }
    let m = Projection(h: h)
    let corners = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    guard corners.allSatisfy({ (0.40...2.5).contains(h[6] * $0.x + h[7] * $0.y + 1) }) else {
      return nil
    }
    let quad = corners.map(m.camera)
    for i in 0..<4 {
      let a = quad[i]
      let b = quad[(i + 1) % 4]
      let c = quad[(i + 2) % 4]
      guard (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) > 0.02 else { return nil }
    }
    return m
  }
}

struct Board {
  let size: CGSize
  var optics: Optics? = nil
  var extended = false
  static let centers = [
    (0.09, 0.145), (0.35, 0.145), (0.91, 0.145), (0.09, 0.855), (0.65, 0.855), (0.91, 0.855),
  ]
  static let extendedCenters =
    centers + [(0.082, 0.365), (0.918, 0.365), (0.082, 0.635), (0.918, 0.635)]
  enum Mode: String {
    case tags = "tags-v1", dots = "dots-v1", edges = "edges-v1"
  }
  var mode: Mode = .tags
  var compact: Bool { mode == .dots }
  static let dotColors: [[UInt8]] = [
    [225, 47, 50], [40, 63, 234], [219, 193, 40], [34, 189, 217],
  ]
  var layout: String { mode.rawValue }
  var locations: [(Double, Double)] {
    if mode == .edges { return [] }
    guard compact else { return extended ? Self.extendedCenters : Self.centers }
    // Keep one radius of empty space at the side, with a little more
    // vertical clearance for the edge that leaves the camera first.
    let x = 8 * cell / size.width
    let y = round(max(8 * cell, size.height * 0.07)) / size.height
    return [(x, y), (1 - x, y), (x, 1 - y), (1 - x, 1 - y)]
  }
  static let patterns: [[UInt8]] = extendedCenters.indices.map { id in
    var bytes = [UInt8](repeating: 0, count: 64)
    tags_pattern(Int32(id), &bytes)
    return bytes
  }
  var cell: Double {
    let side = compact ? min(size.height * 0.035, size.width * 0.022)
                       : min(size.height * 0.216, size.width * 0.146)
    return max(1, floor(side / 8))
  }
  func rect(_ id: Int) -> CGRect {
    let (x, y) = locations[id]
    return CGRect(
      x: round(x * size.width) - 4 * cell, y: round(y * size.height) - 4 * cell, width: cell * 8,
      height: cell * 8)
  }
  func corners(_ id: Int) -> [CGPoint] {
    let r = rect(id).insetBy(dx: cell, dy: cell)
    return [(r.minX, r.maxY), (r.maxX, r.maxY), (r.maxX, r.minY), (r.minX, r.minY)].map {
      CGPoint(x: $0.0 / size.width, y: $0.1 / size.height)
    }
  }
  func draw(avoiding occupied: [CGRect] = [], dotTint: CGFloat = 1) {
    for id in locations.indices {
      let r = rect(id)
      if occupied.contains(where: { $0.intersects(r) }) { continue }
      if compact {
        let rgb = Self.dotColors[id].map { CGFloat($0) * dotTint / 255 }
        NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1).setFill()
        NSBezierPath(ovalIn: r).fill()
        continue
      }
      NSColor.white.setFill()
      r.fill()
      NSColor.black.setFill()
      for i in 0..<64 where Self.patterns[id][i] == 0 {
        CGRect(
          x: r.minX + CGFloat(i % 8) * cell, y: r.minY + CGFloat(i / 8) * cell, width: cell,
          height: cell
        ).fill()
      }
    }
  }
}

struct Tag: Codable {
  let id: Int
  let margin: Double
  let corners: [CGPoint]

  // The short tag family occasionally decodes a tiny piece of clutter.
  // Check the physical shape of the board code in upright sensor pixels.
  // Four sides should be comparable even with substantial foreshortening.
  var plausibleBoardCode: Bool {
    guard (0..<10).contains(id), corners.count == 4 else { return false }
    let points = corners.map { CGPoint(x: $0.x * 640, y: $0.y * 480) }
    let sides = points.indices.map { distance(points[$0], points[($0 + 1) % 4]) }
    guard let shortest = sides.min(), let longest = sides.max(),
      shortest >= max(12, 0.5 * longest) else { return false }
    // Decoded corners follow a consistent winding. A folded quadrilateral
    // or a grazing sliver cannot be one of the square calibration codes.
    for i in points.indices {
      let a = points[i], b = points[(i + 1) % 4], c = points[(i + 2) % 4]
      let cross = (b.y - a.y) * (c.x - b.x) - (b.x - a.x) * (c.y - b.y)
      if cross < 0.4 * sides[i] * sides[(i + 1) % 4] { return false }
    }
    return true
  }
}
struct Scene: Codable {
  let tags: [Tag]
  let projection: Projection?
  var residual: Double?
  var inlierIDs: [Int]?
  var plane: Plane?
  var surface: SurfacePose?
  // Offline negative control on the original tag recordings. The score
  // uses only the recorded board's surface.
  var dotControlMatched: Bool?
  init(projection: Projection, optics: Optics?) {
    tags = []
    self.projection = projection
    plane = optics.flatMap { Plane(projection, $0) }
  }
  init(tags: [Tag], board: Board) {
    self.tags = tags
    guard board.mode == .tags else { projection = nil; return }
    // Raw detections survive any failure. Fitting is advisory during collection.
    let grouped = Dictionary(grouping: tags, by: \.id)
    let ids = grouped.keys.filter {
      board.locations.indices.contains($0) && grouped[$0]?.count == 1
    }.sorted()
    var pairs = [Int: [(CGPoint, CGPoint)]]()
    for id in ids {
      guard let corners = grouped[id]?.first?.corners, corners.count == 4 else { continue }
      let points: [CGPoint]
      if let profile = board.optics {
        points = corners.compactMap { profile.lens.correct($0) }
      } else {
        points = corners
      }
      if points.count == 4 { pairs[id] = Array(zip(board.corners(id), points)) }
    }
    let usable = ids.filter { pairs[$0] != nil }
    if !board.extended {
      let x = usable.map { board.locations[$0].0 }
      guard usable.count == tags.count, usable.count >= 3,
        usable.contains(where: { $0 < 3 }), usable.contains(where: { $0 >= 3 }),
        x.max()! - x.min()! > 0.48
      else {
        projection = nil
        return
      }
    }
    struct Fit {
      let model: Projection, ids: [Int], rms: Double
    }
    func fit(_ use: [Int]) -> Fit? {
      guard use.count >= 2 else { return nil }
      let x = use.map { board.locations[$0].0 }
      let y = use.map { board.locations[$0].1 }
      let dx = x.max()! - x.min()!
      let dy = y.max()! - y.min()!
      // A pair must span both axes. Each tag contributes four corners.
      // A single broad row can still estimate a plane using its corner heights.
      let limited = use.count == 2 || dy < 0.18 || dx < 0.35
      if use.count == 2 {
        guard dx >= 0.40 && dy >= 0.18 else { return nil }
      } else if !(dx >= 0.24 && dy >= 0.18 || dx >= 0.70) {
        return nil
      }
      let observations = use.flatMap { pairs[$0]! }
      guard let m = Projection.fit(observations) else { return nil }
      let errors = observations.map { p, q -> Double in
        let est = m.camera(p)
        return hypot((est.x - q.x) * 640, (est.y - q.y) * 480)
      }
      let rms = sqrt(errors.map { $0 * $0 }.reduce(0, +) / Double(errors.count))
      guard rms < (limited ? 1.5 : 3.5), errors.max()! < (limited ? 3.5 : 9.0) else { return nil }
      return Fit(model: m, ids: use, rms: rms)
    }
    var chosen = fit(usable)
    if board.extended, chosen == nil, usable.count >= 4 {
      // A single inconsistent tag should not spoil the other visible markers.
      chosen = usable.compactMap { bad in fit(usable.filter { $0 != bad }) }.min { $0.rms < $1.rms }
    }
    projection = chosen?.model
    residual = chosen?.rms
    if board.extended { inlierIDs = chosen?.ids ?? [] }
    if let optics = board.optics, let projection { plane = Plane(projection, optics) }
  }
}

final class TagReader {
  private let state = tags_create()!
  deinit { tags_free(state) }
  func read(_ buffer: CVPixelBuffer, rotated: Bool, board: Board) -> Scene {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return Scene(tags: [], board: board) }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    var a = [Double](repeating: 0, count: 200)
    let count = tags_find(
      state, base, Int32(CVPixelBufferGetWidth(buffer)), Int32(CVPixelBufferGetHeight(buffer)),
      Int32(CVPixelBufferGetBytesPerRow(buffer)), rotated ? 1 : 0, &a)
    var tags = [Tag]()
    for i in 0..<Int(count) {
      let k = i * 10
      var corners = [CGPoint]()
      for j in 0..<4 { corners.append(CGPoint(x: a[k + 2 + j * 2], y: a[k + 3 + j * 2])) }
      tags.append(Tag(id: Int(a[k]), margin: a[k + 1], corners: corners))
    }
    return Scene(tags: tags, board: board)
  }
}
