import Foundation

// Measure movement of the glasses relative to the face. Camera 2 has a
// clear view of the nasal corner on this rig. Fit only to the accepted
// calibration holds, with no display coordinates or task information.
// At runtime the calculation is one small dot product per usable reading.
struct EyeCornerMotion {
  private let origin: CGPoint
  private let kernel: [(bin: Int, weight: Double)]
  private let expected: [Double]

  private static func position(_ p: CGPoint, from origin: CGPoint) -> [Double] {
    [Double(p.x - origin.x) / 48, Double(p.y - origin.y) / 48, 1]
  }

  private static func dot(_ a: [Double], _ b: [Double]) -> Double {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
  }

  init?(_ references: [(CGPoint, [Double])]) {
    let width = Int(EB_PROFILE_WIDTH), height = Int(EB_PROFILE_HEIGHT)
    let n = width * height
    guard references.count >= 7, references.allSatisfy({ $0.1.count == n }) else { return nil }
    let center = middle(references.map { $0.0 })
    let positions = references.map { Self.position($0.0, from: center) }
    var fit = [[Double]]()
    var noise = [Double]()
    // Eyelid shape and brightness also vary with gaze. Regress these out
    // before measuring vertical translation of stable facial texture.
    for i in 0..<n {
      var rows = positions.indices.map { positions[$0] + [references[$0].1[i]] }
      rows += [[sqrt(0.1), 0, 0, 0], [0, sqrt(0.1), 0, 0]]
      guard let f = solveRows(rows) else { return nil }
      fit.append(f)
      noise.append(median(positions.indices.map {
        abs(references[$0].1[i] - Self.dot(f, positions[$0]))
      }))
    }

    var bins = [Int](), weights = [Double](), rows = [[Double]]()
    for i in 0..<n {
      let x = i % width, y = i / width
      let u = Double(EB_PROFILE_X) + (Double(x) + 0.5) * Double(EB_PROFILE_DX) - center.x
      let v = Double(EB_PROFILE_Y) + (Double(y) + 0.5) * Double(EB_PROFILE_DY) - center.y
      let mean = fit[i][2]
      // Exclude the moving iris, distant frame, shadows and reflections.
      guard u > 112, u < 276, abs(v) < 68, hypot(u / 80, v / 70) < 3.45,
        mean > 63, mean < 223
      else { continue }
      func gradient(_ step: Int, _ atStart: Bool, _ atEnd: Bool) -> Double {
        let a = fit[atStart ? i : i - step][2]
        let b = fit[atEnd ? i : i + step][2]
        return (b - a) / (atStart || atEnd ? 1 : 2)
      }
      let dx = gradient(1, x == 0, x == width - 1)
      let dy = gradient(width, y == 0, y == height - 1)
      guard dx * dx + dy * dy > 1.2 else { continue }
      bins.append(i)
      weights.append(1 / (16 + noise[i] * noise[i]))
      rows.append([1, (mean - 145) / 20, -dy])
    }

    // Project out brightness and contrast from the vertical gradient.
    // Flat or poorly constrained patches simply disable this optional cue.
    guard bins.count >= 10, let gain = solveRows(
      rows + [[sqrt(0.15), 0, 0], [0, sqrt(0.10), 0]], weights: weights + [1, 1])
    else { return nil }
    let q = rows.indices.map { i in
      weights[i] * (rows[i][2] - gain[0] - gain[1] * rows[i][1])
    }
    let energy = rows.indices.reduce(0.0) { $0 + q[$1] * rows[$1][2] }
    guard energy > 1 else { return nil }
    let scale = Double(EB_PROFILE_DY) / (0.03 + energy)
    let filter = bins.indices.map { (bin: bins[$0], weight: q[$0] * scale) }
    kernel = filter
    expected = (0..<3).map { axis in
      filter.reduce(0.0) { $0 + $1.weight * fit[$1.bin][axis] }
    }
    origin = center
  }

  func shift(_ data: Data?, iris: CGPoint) -> Double? {
    guard let data, data.count == Int(EB_PROFILE_COUNT) else { return nil }
    let measured = kernel.reduce(0.0) {
      $0 + $1.weight * Double(data[data.startIndex + $1.bin])
    }
    return measured - Self.dot(expected, Self.position(iris, from: origin))
  }
}
