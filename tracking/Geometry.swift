import Foundation

// Scene-camera axes point right, down, forward. All positions in mm.
// Lens parameters are normalized by sensor width and height, respectively.
struct Vec: Codable {
  let x: Double, y: Double, z: Double
  init(_ x: Double, _ y: Double, _ z: Double) {
    self.x = x
    self.y = y
    self.z = z
  }
  func dot(_ b: Vec) -> Double { x * b.x + y * b.y + z * b.z }
  func cross(_ b: Vec) -> Vec { Vec(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
  var norm: Double { sqrt(dot(self)) }
  static func - (a: Vec, b: Vec) -> Vec { Vec(a.x - b.x, a.y - b.y, a.z - b.z) }
  static func + (a: Vec, b: Vec) -> Vec { Vec(a.x + b.x, a.y + b.y, a.z + b.z) }
  static func * (a: Vec, b: Double) -> Vec { Vec(a.x * b, a.y * b, a.z * b) }
}
struct Lens: Codable {
  let fx: Double, fy: Double, cx: Double, cy: Double
  let k1: Double, k2: Double, p1: Double, p2: Double, k3: Double
  func correct(_ q: CGPoint) -> CGPoint? {
    let u = (Double(q.x) - cx) / fx
    let v = (Double(q.y) - cy) / fy
    var x = u
    var y = v
    for _ in 0..<24 {
      let r = x * x + y * y
      let s = 1 + r * (k1 + r * (k2 + r * k3))
      guard s > 0.15, r < 16 else { return nil }
      let dx = 2 * p1 * x * y + p2 * (r + 2 * x * x)
      let dy = 2 * p2 * x * y + p1 * (r + 2 * y * y)
      if hypot(x * s + dx - u, y * s + dy - v) < 0.00005 {
        return CGPoint(x: x * fx + cx, y: y * fy + cy)
      }
      x = (u - dx) / s
      y = (v - dy) / s
    }
    return nil
  }
}

struct Optics: Codable {
  let lens: Lens
  let widthMM: Double, heightMM: Double
  let origins: [Vec]?
  let size: CGSize
  let rotated: Bool

}
struct Plane: Codable {
  let corner: Vec, right: Vec, down: Vec
  let width: Double, height: Double
  let eyes: [Vec]?
  init?(_ projection: Projection, _ profile: Optics) {
    let k = profile.lens
    let h = projection.h
    width = profile.widthMM
    height = profile.heightMM
    eyes = profile.origins
    guard width > 0, height > 0, k.fx > 0, k.fy > 0 else { return nil }
    func axis(_ i: Int) -> Vec {
      Vec((h[i] - k.cx * h[i + 6]) / k.fx, (h[i + 3] - k.cy * h[i + 6]) / k.fy, h[i + 6])
    }
    let a = axis(0) * (1 / width)
    let b = axis(1) * (1 / height)
    let scale = 2 / (a.norm + b.norm)
    guard abs(a.norm * scale - 1) < 0.05, abs(a.dot(b) * scale * scale) < 0.10 else { return nil }
    right = a * (1 / a.norm)
    let d = b - right * b.dot(right)
    down = d * (1 / d.norm)
    corner = Vec((h[2] - k.cx) / k.fx, (h[5] - k.cy) / k.fy, 1) * scale
    guard right.cross(down).dot(corner) > 0 else { return nil }
    for p in [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)] {
      let t = position(p)
      guard t.z > 0,
        distance(
          projection.camera(p), CGPoint(x: k.fx * t.x / t.z + k.cx, y: k.fy * t.y / t.z + k.cy))
          < 0.022
      else { return nil }
    }
  }
  func position(_ p: CGPoint) -> Vec {
    corner + right * (Double(p.x) * width) + down * (Double(p.y) * height)
  }
  func direction(_ p: CGPoint, eye: Int) -> CGPoint? {
    guard let eyes, eyes.indices.contains(eye) else { return nil }
    let d = position(p) - eyes[eye]
    guard d.z > 0 else { return nil }
    return CGPoint(x: d.x / d.z, y: d.y / d.z)
  }
  func hit(_ slope: CGPoint, eye: Int) -> CGPoint? {
    guard let eyes, eyes.indices.contains(eye) else { return nil }
    let o = eyes[eye]
    let n = right.cross(down)
    let ray = Vec(slope.x, slope.y, 1)
    let cosine = n.dot(ray)
    guard cosine > 0.05 else { return nil }
    let t = n.dot(corner - o) / cosine
    guard t > 0 else { return nil }
    let v = (o + ray * t) - corner
    return CGPoint(x: v.dot(right) / width, y: v.dot(down) / height)
  }
}
