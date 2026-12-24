import Foundation

// Times are in seconds on the Core Media host clock, never relative to file write time.
struct Frame: Codable {
  let camera: Int, id: Int, time: Double, arrival: Double, rotated: Bool
  var rawTime: Double?
  var arrivalFallback: Bool?
  var key: String { "cam\(camera)-\(id)" }
  var filename: String { key + (camera == 3 ? ".jpg" : ".png") }
}

struct Reading: Codable {
  let frame: Frame
  var pupil: CGPoint?
  var scene: Scene?
  var shape: Shape?
  var iris: Iris?
}

struct Triple: Codable {
  let world: Reading
  let a: Reading?, b: Reading?
  var time: Double { world.frame.time }
  var frames: [Frame] { [a, b, world].compactMap { $0?.frame } }
  var skew: Double? {
    guard !frames.contains(where: { $0.arrivalFallback == true }), let u = a?.frame.time,
      let v = b?.frame.time
    else { return nil }
    return max(u, v, time) - min(u, v, time)
  }
  var synced: Bool { (skew ?? 1) <= 0.040 }
  var usable: Bool {
    synced && a?.pupil != nil && b?.pupil != nil && world.scene?.projection != nil
  }
  func within(_ from: Double, _ to: Double) -> Bool {
    frames.allSatisfy { $0.time >= from && $0.time <= to }
  }
}

// One decision per scene frame. Never search past a blink to find a better pupil.
struct Matcher {
  // A near-simultaneous eye exposure can release the triple earlier.
  var lowLatency = false
  var streams = [[Reading]](repeating: [], count: 3)
  mutating func add(_ reading: Reading) {
    let i = reading.frame.camera - 1
    // A busy camera can report a skipped frame before the preceding
    // inference completes. Keep each stream in exposure order.
    if let index = streams[i].lastIndex(where: { $0.frame.time <= reading.frame.time }) {
      streams[i].insert(reading, at: index + 1)
    } else {
      streams[i].insert(reading, at: 0)
    }
    if streams[i].count > 90 { streams[i].removeFirst() }
  }
  mutating func drain(_ now: Double, waitForLateEye: Bool = false) -> [Triple] {
    var out = [Triple]()
    while let first = streams[2].first {
      // Release as soon as both eye streams bracket the scene exposure.
      // A short grace period covers an in-flight inference that completes out of order.
      let age = now - first.frame.arrival
      let bracketed = (0...1).allSatisfy { i in
        (streams[i].last?.frame.time ?? -.infinity) >= first.frame.time - (lowLatency ? 0.009 : 0)
      }
      let t = first.frame.time
      func nearest(_ i: Int) -> Reading? {
        streams[i].filter { abs($0.frame.time - t) < 0.080 }.min {
          abs($0.frame.time - t) < abs($1.frame.time - t)
        }
      }
      let a = nearest(0), b = nearest(1)
      // These cameras normally expose every 34 ms. At that cadence the next
      // eye frame cannot improve a match within 15 ms. Require a recent
      // consecutive pair on each stream before skipping the normal wait.
      func settled(_ eye: Reading?, _ i: Int) -> Bool {
        let frames = streams[i]
        guard let eye, eye.frame.arrivalFallback != true, abs(eye.frame.time - t) <= 0.015,
          frames.count >= 2 else { return false }
        let last = frames[frames.count - 1].frame
        let previous = frames[frames.count - 2].frame
        return last.arrivalFallback != true && previous.arrivalFallback != true
          && previous.id + 1 == last.id && (0.032...0.037).contains(last.time - previous.time)
      }
      let ready = lowLatency && first.frame.arrivalFallback != true && settled(a, 0) && settled(b, 1)
      guard ready || age >= (lowLatency ? 0.065 : 0.09)
        || (age >= (lowLatency ? 0.012 : 0.04) && bracketed)
      else { break }
      let triple = Triple(world: first, a: a, b: b)
      // A delayed camera can be one poll behind even at the normal
      // timeout. Extend the deadline by 30 ms if a recent stream may still
      // supply a synchronized exposure. Leave 45 ms for the next render
      // poll before the 200 ms cursor expiry. Never relax the skew limit.
      if waitForLateEye && lowLatency && !bracketed && age < 0.095 && now - t < 0.155,
        first.frame.arrivalFallback != true, !triple.synced,
        (0...1).allSatisfy({ i in
          guard let frame = streams[i].last?.frame else { return false }
          return frame.arrivalFallback != true && frame.time >= t - 0.120
        })
      {
        break
      }
      out.append(triple)
      streams[2].removeFirst()
    }
    return out
  }
}

struct Fix: Codable {
  let a: CGPoint?, b: CGPoint?
  let screen: CGPoint, scene: CGPoint
  let samples: [Triple]
  var irisHold: Bool?
  init?(irisSamples: [Triple], target: CGPoint) {
    let group = irisSamples.filter { $0.synced && $0.surface != nil }
    guard group.count >= 8,
      IrisReference(group, target: target, eye: 0) != nil
        || IrisReference(group, target: target, eye: 1) != nil
    else { return nil }
    let left = group.compactMap { $0.a?.pupil }
    let right = group.compactMap { $0.b?.pupil }
    a = left.count >= 5 ? middle(left) : nil
    b = right.count >= 5 ? middle(right) : nil
    scene = middle(group.map { ($0.world.scene?.projection ?? $0.surface!).camera(target) })
    screen = target
    samples = group
    irisHold = true
  }
  var single: Bool { a == nil || b == nil }
  func pupil(_ eye: Int) -> CGPoint? { eye == 0 ? a : b }
  // Offline fixation aggregates already have one representative per sensor.
  init?(representative v: Triple, target: CGPoint) {
    guard v.usable, let a = v.a?.pupil, let b = v.b?.pupil, let h = v.world.scene?.projection else {
      return nil
    }
    self.a = a
    self.b = b
    screen = target
    scene = h.camera(target)
    samples = [v]
  }
  init?(_ group: [Triple], target: CGPoint, allowSingle: Bool = false) {
    guard group.count >= 12, group.allSatisfy({ $0.synced && $0.world.scene?.projection != nil }),
      Set(group.compactMap { $0.a?.frame.id }).count == group.count,
      Set(group.compactMap { $0.b?.frame.id }).count == group.count,
      Set(group.map { $0.world.frame.id }).count == group.count
    else { return nil }
    let left = group.compactMap { $0.a?.pupil }
    let right = group.compactMap { $0.b?.pupil }
    let targets = group.map { $0.world.scene!.projection!.camera(target) }
    let r = middle(targets)
    func stable(_ v: [CGPoint], _ center: CGPoint, _ bound: Double) -> Bool {
      v.filter { distance($0, center) < bound }.count * 5 >= v.count * 4
    }
    func accepted(_ points: [CGPoint]) -> CGPoint? {
      guard points.count >= (allowSingle ? 10 : group.count) else { return nil }
      let p = middle(points)
      return stable(points, p, 0.020) ? p : nil
    }
    a = accepted(left)
    b = accepted(right)
    guard stable(targets, r, 0.025),
      (a != nil && b != nil) || (allowSingle && (a != nil || b != nil))
    else { return nil }
    scene = r
    screen = target
    samples = group
  }
}

// Fit each eye independently in each coordinate system.
struct EyeMap {
  var x: [Double], y: [Double]
  func predict(_ p: CGPoint) -> CGPoint {
    CGPoint(x: p.x * x[0] + p.y * x[1] + x[2], y: p.x * y[0] + p.y * y[1] + y[2])
  }
  init?(_ input: [CGPoint], _ output: [CGPoint]) {
    var weights = input.map { _ in 1.0 }
    let rows = input.map { [Double($0.x), Double($0.y), 1.0] }
    x = []
    y = []
    for _ in 0..<4 {
      guard let u = solveRows(zip(rows, output).map { $0 + [$1.x] }, weights: weights),
        let v = solveRows(zip(rows, output).map { $0 + [$1.y] }, weights: weights)
      else { return nil }
      x = u
      y = v
      let errors = zip(input, output).map { distance(predict($0), $1) }
      let band = max(0.005, 1.5 * median(errors))
      weights = errors.map { min(1, band / max(1e-6, $0)) }
    }
  }
}

struct Model {
  let direct: [EyeMap], relative: [EyeMap]
  let candidates: Candidates
  init?(_ fixes: [Fix], depth: [Fix] = []) {
    guard fixes.count == 9, fixes.allSatisfy({ $0.a != nil || $0.b != nil }) else { return nil }
    func maps(_ to: KeyPath<Fix, CGPoint>) -> [EyeMap] {
      (0...1).compactMap { eye in
        let subset = fixes.filter { $0.pupil(eye) != nil }
        guard subset.count >= 8 else { return nil }
        return EyeMap(subset.compactMap { $0.pupil(eye) }, subset.map { $0[keyPath: to] })
      }
    }
    direct = maps(\.screen)
    relative = maps(\.scene)
    guard direct.count == 2, relative.count == 2 else { return nil }
    candidates = Candidates(fixes, relative: relative, depth: depth)
    let errors = fixes.map { f in
      let predictions = (0...1).compactMap { eye in f.pupil(eye).map(direct[eye].predict) }
      return distance(f.screen, middle(predictions))
    }
    guard median(errors) < 0.15, errors.max()! < 0.4 else { return nil }
  }
  func estimate(_ v: Triple) -> (fixed: CGPoint, tracked: CGPoint)? {
    guard v.usable, let a = v.a?.pupil, let b = v.b?.pupil, let h = v.world.scene?.projection else {
      return nil
    }
    func blend(_ maps: [EyeMap]) -> CGPoint { middle([maps[0].predict(a), maps[1].predict(b)]) }
    guard let tracked = h.screen(blend(relative)), tracked.x.isFinite, tracked.y.isFinite else {
      return nil
    }
    return (blend(direct), tracked)
  }
}
