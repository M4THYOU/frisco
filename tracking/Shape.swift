import Foundation

// Moment-equivalent ellipse, in upright sensor pixels. Angle measured clockwise from +x.
struct Shape: Codable {
  let major: Double, minor: Double, angle: Double, confidence: Double
  func scaled(x: Double, y: Double, peak: Double) -> Shape {
    let c = cos(angle)
    let s = sin(angle)
    let u = pow(major / 4, 2)
    let v = pow(minor / 4, 2)
    return Shape(
      xx: (u * c * c + v * s * s) * x * x, yy: (u * s * s + v * c * c) * y * y,
      xy: (u - v) * c * s * x * y, confidence: confidence * min(1, peak / 0.8))
  }
  init(xx: Double, yy: Double, xy: Double, confidence: Double) {
    let d = hypot(xx - yy, 2 * xy)
    major = 4 * sqrt(max(0, (xx + yy + d) / 2))
    minor = 4 * sqrt(max(0, (xx + yy - d) / 2))
    angle = 0.5 * atan2(2 * xy, xx - yy)
    self.confidence = max(0, min(1, confidence))
  }
}

func agrees(_ p: CGPoint, _ q: CGPoint) -> Bool {
  hypot(p.x - q.x, p.y - q.y) < 0.16
}
