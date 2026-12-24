import Foundation

// Scale pupil coordinates before penalizing curvature. The linear part is unpenalized.
struct Curve {
  let origin: CGPoint
  let scale: Double
  private let typicalSupport: Double?
  let x: [Double], y: [Double]
  static func features(_ p: CGPoint, _ center: CGPoint, _ scale: Double, _ support: Double? = nil)
    -> [Double]
  {
    let a = Double(p.x - center.x) / scale
    let b = Double(p.y - center.y) / scale
    var values = [1, a, b, a * a, a * b, b * b]
    if let s = support {
      // Visible rim changes with eyelid position. Keep the influence of
      // incomplete arcs small, especially beyond the calibration area.
      values += [s, s * min(1.4, max(-1.4, a)), s * min(1.4, max(-1.4, b))]
    }
    return values
  }
  init?(
    _ p: [CGPoint], _ q: [CGPoint], penalty: Double, verticalPrior: CGPoint = .zero,
    support: [Double]? = nil
  ) {
    guard p.count >= 3, p.count == q.count, (support?.count ?? p.count) == p.count else {
      return nil
    }
    let center = middle(p)
    let radius = max(0.001, median(p.map { distance($0, center) }))
    origin = center
    scale = radius
    let typical = support.map(median)
    typicalSupport = typical
    let z = p.indices.map { i in
      Self.features(p[i], center, radius, typical.map { support![i] - $0 })
    }
    let n = z[0].count
    var ridge = [[Double]]()
    // A nonzero prior is specific to the iris estimator. The first three
    // (translation and linear) terms always come entirely from this session.
    for i in 3..<n {
      var row = [Double](repeating: 0, count: n + 1)
      row[i] = i < 6 ? sqrt(penalty) : 8
      ridge.append(row)
    }
    var vertical = ridge
    vertical[0][n] = sqrt(penalty) * verticalPrior.x * radius * radius
    vertical[2][n] = sqrt(penalty) * verticalPrior.y * radius * radius
    guard let a = solveRows(zip(z, q).map { $0 + [Double($1.x)] } + ridge),
      let b = solveRows(zip(z, q).map { $0 + [Double($1.y)] } + vertical)
    else { return nil }
    x = a
    y = b
  }
  func predict(_ p: CGPoint, support: Double? = nil) -> CGPoint {
    let v = Self.features(p, origin, scale, typicalSupport.map { (support ?? $0) - $0 })
    return CGPoint(x: zip(v, x).map(*).reduce(0, +), y: zip(v, y).map(*).reduce(0, +))
  }
}
enum Method: String, Codable, CaseIterable {
  case weighted, curve, regularized, ray, curvedRay
}
struct Estimate {
  var a: CGPoint?, b: CGPoint?
  var point: CGPoint?
  var single: Bool { (a == nil) != (b == nil) }
}
struct EyeFit {
  let linear: EyeMap
  let light: Curve?, strong: Curve?
  var ray: EyeMap?, curved: Curve?
  let error: Double
  let minor: Double?
  init(_ points: [Fix], eye: Int, defaultMap: EyeMap, depth: [Fix]) {
    let fixes = points.filter { $0.pupil(eye) != nil }
    let p = fixes.compactMap { $0.pupil(eye) }
    let q = fixes.map(\.scene)
    let available = Array(fixes.indices)
    // Check each fixation against a model fitted without it. Remove at most
    // one grossly inconsistent dot, independently for each eye.
    let residuals = available.map { i -> Double in
      let indices = available.filter { $0 != i }
      guard let m = EyeMap(indices.map { p[$0] }, indices.map { q[$0] }) else { return 1 }
      return distance(q[i], m.predict(p[i]))
    }
    let typical = median(residuals)
    error = max(0.006, typical)
    var good = available
    if let worst = residuals.max(), worst > max(0.04, typical * 3), good.count > 7 {
      good.remove(at: residuals.firstIndex(of: worst)!)
    }
    let diameters = good.flatMap { fixes[$0].samples }.compactMap {
      (eye == 0 ? $0.a : $0.b)?.shape?.minor
    }
    minor = diameters.isEmpty ? nil : median(diameters)
    let input = good.map { p[$0] }
    let output = good.map { q[$0] }
    linear = EyeMap(input, output) ?? defaultMap
    light = Curve(input, output, penalty: 0.1)
    strong = Curve(input, output, penalty: 1.0)
    let rayFixes = good.map { fixes[$0] } + depth.filter { $0.pupil(eye) != nil }
    let rayInput = rayFixes.compactMap { $0.pupil(eye) }
    let slopes = rayFixes.compactMap { f -> CGPoint? in
      let v = f.samples.compactMap { $0.world.scene?.plane?.direction(f.screen, eye: eye) }
      return v.count * 2 < f.samples.count ? nil : middle(v)
    }
    if slopes.count == rayInput.count {
      ray = EyeMap(rayInput, slopes)
      curved = Curve(rayInput, slopes, penalty: 1)
    }
  }
  func predict(_ r: Reading?, world: Reading, method: Method) -> (CGPoint, Double)? {
    guard let r, let p = r.pupil, abs(r.frame.time - world.frame.time) <= 0.04,
      let h = world.scene?.projection
    else { return nil }
    var weight = 1.0
    if let s = r.shape {
      weight = max(0.15, s.confidence)
      if let minor {
        let ratio = s.minor / minor
        guard ratio > 0.60, ratio < 2.25 else { return nil }
        weight *= min(1, ratio * ratio)
      }
    }
    let hit: CGPoint?
    switch method {
    case .weighted: hit = h.screen(linear.predict(p))
    case .curve: hit = light.flatMap { h.screen($0.predict(p)) }
    case .regularized: hit = strong.flatMap { h.screen($0.predict(p)) }
    case .ray, .curvedRay:
      let slope = method == .ray ? ray?.predict(p) : curved?.predict(p)
      hit = slope.flatMap { world.scene?.plane?.hit($0, eye: r.frame.camera - 1) }
    }
    guard let hit, hit.x.isFinite, hit.y.isFinite else { return nil }
    return (hit, weight)
  }
}
struct Candidates {
  let a: EyeFit, b: EyeFit
  init(_ fixes: [Fix], relative: [EyeMap], depth: [Fix]) {
    a = EyeFit(fixes, eye: 0, defaultMap: relative[0], depth: depth)
    b = EyeFit(fixes, eye: 1, defaultMap: relative[1], depth: depth)
  }
  func estimate(_ v: Triple, method: Method) -> Estimate {
    let l = a.predict(v.a, world: v.world, method: method)
    let r = b.predict(v.b, world: v.world, method: method)
    var result = Estimate(a: l?.0, b: r?.0)
    guard let l, let r else {
      result.point = l?.0 ?? r?.0
      return result
    }
    guard v.synced else { return result }
    let ratio = min(3, max(1.0 / 3.0, b.error / a.error))
    let w = ratio * l.1 / (ratio * l.1 + r.1)
    if distance(l.0, r.0) > 0.24 {
      if w > 0.75 {
        result.b = nil
        result.point = l.0
      } else if w < 0.25 {
        result.a = nil
        result.point = r.0
      }
    } else {
      result.point = CGPoint(x: w * l.0.x + (1 - w) * r.0.x, y: w * l.0.y + (1 - w) * r.0.y)
    }
    return result
  }
}

// Optional explicit center fixation. Correct each pupil in sensor coordinates
// before prediction. Never infer drift from validation targets.
struct Recenter {
  let da: CGPoint, db: CGPoint
  private static func minus(_ p: CGPoint, _ q: CGPoint) -> CGPoint {
    CGPoint(x: p.x - q.x, y: p.y - q.y)
  }
  init?(_ fixes: [Fix], anchor: Fix?) {
    guard let anchor, let a = anchor.a, let b = anchor.b else { return nil }
    func inverse(_ i: Int) -> CGPoint? {
      let f = fixes.filter { $0.pupil(i) != nil }
      return Curve(f.map(\.scene), f.compactMap { $0.pupil(i) }, penalty: 0.1)?.predict(
        anchor.scene)
    }
    guard let x = inverse(0), let y = inverse(1), distance(x, a) < 0.05, distance(y, b) < 0.05
    else { return nil }
    da = Self.minus(a, x)
    db = Self.minus(b, y)
  }
  func apply(_ v: Triple) -> Triple {
    func shift(_ sample: Reading?, by offset: CGPoint) -> Reading? {
      guard var r = sample, let p = r.pupil else { return sample }
      r.pupil = Self.minus(p, offset)
      return r
    }
    return Triple(world: v.world, a: shift(v.a, by: da), b: shift(v.b, by: db))
  }
}
