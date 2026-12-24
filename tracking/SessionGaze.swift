import Foundation

// Map into a bounded scene coordinate system before fitting curvature. These
// scales are regularizers for the VGA rig, not a measured camera calibration.
private enum Field {
  // Center the curvature on the scene camera's approximate horizontal
  // principal point (326 px), keeping fitted coordinates relative to 320.
  private static let offsetX: CGFloat = 6

  static func unit(_ image: CGPoint) -> CGPoint {
    let x = (image.x - 0.5) * 640 - offsetX
    let y = (image.y - 0.5) * 480
    let z = sqrt(1 + x * x / (515 * 515) + y * y / (700 * 700))
    return CGPoint(x: x / z + offsetX, y: y / z)
  }
  static func image(_ p: CGPoint) -> CGPoint {
    let x = p.x - offsetX
    let z = sqrt(max(0.2, 1 - x * x / (515 * 515) - p.y * p.y / (700 * 700)))
    return CGPoint(x: 0.5 + (x / z + offsetX) / 640, y: 0.5 + p.y / (480 * z))
  }
}

private func mix(_ p: CGPoint, _ q: CGPoint, _ t: Double) -> CGPoint {
  CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
}

extension Iris {
  // A descending upper lid shrinks the visible vertical radius and pushes
  // the center down. Estimate the offset before fitting each eye's mapping.
  func feature(camera: Int, smallPupils: Bool = false) -> CGPoint {
    // The two cameras view the limbus from opposite angles.
    let x = camera == 1 ? 0.10 * (radiusX - 77) : 0
    let y = (smallPupils ? 0.25 : 0.72) * (radiusY - 70) + (camera == 1 ? 0.10 : 0.30) * shear
    return CGPoint(x: center.x + x, y: center.y + y)
  }
}

extension Triple {
  var surface: Projection? { world.scene?.surface?.projection }
  var readyForIris: Bool {
    synced && surface != nil && a?.iris?.usable == true && b?.iris?.usable == true
  }
}

// Each of the nine dots contributes at most one observation per eye. Independent
// medians and the draw/Space windows keep a blink or brief glance from dominating.
struct IrisReference {
  let combinedRim: CGPoint, pupilReady: Bool
  let input: CGPoint, rim: CGPoint, glint: CGPoint, output: CGPoint, support: Double
  let corner: [Double]?
  let spread: Double
  init?(_ samples: [Triple], target: CGPoint, eye: Int, selection: Iris.Selection = .preferLocal,
        smallPupils: Bool = false) {
    var used = Set<Int>()
    var observations = [
      (input: CGPoint, glint: CGPoint, field: CGPoint, iris: Iris, pupilRim: CGPoint?)
    ]()
    for v in samples {
      guard v.synced, let surface = v.surface,
        let r = (eye == 0 ? v.a : v.b), let iris = r.iris?.observation(selection),
        iris.usable, used.insert(r.frame.id).inserted
      else { continue }
      let y = Field.unit(surface.camera(target))
      guard y.x.isFinite && y.y.isFinite else { continue }
      observations.append(
        (iris.feature(r, smallPupils: smallPupils), iris.glint, y, iris, iris.pupilRim(r)))
    }
    guard observations.count >= 5 else { return nil }
    let p = middle(observations.map { $0.input })
    let g = middle(observations.map { $0.glint })
    let q = middle(observations.map { $0.field })
    let stable = observations.filter {
      distance($0.input, p) < 8 && distance($0.glint, g) < 7 && distance($0.field, q) < 28
    }
    guard stable.count >= 5, stable.count * 5 >= observations.count * 3 else { return nil }
    let center = middle(stable.map { $0.input })
    input = center
    rim = middle(stable.map { $0.iris.rimPoint })
    combinedRim = middle(stable.map { $0.pupilRim ?? $0.iris.rimPoint })
    pupilReady = stable.filter { $0.pupilRim != nil }.count * 2 >= stable.count
    // Bound the influence of both individual samples and entire holds.
    spread = min(1, stable.reduce(0.0) { sum, sample in
      let r = distance(sample.input, center)
      return sum + min(4, r * r)
    } / Double(stable.count))
    glint = middle(stable.map { $0.glint })
    output = middle(stable.map { $0.field })
    support = median(stable.map { $0.iris.support })
    let patches = stable.compactMap { $0.iris.corner }.filter { $0.count == Int(EB_PROFILE_COUNT) }
    if patches.count >= 5 {
      corner = (0..<Int(EB_PROFILE_COUNT)).map { i in
        median(patches.map { Double($0[$0.startIndex + i]) })
      }
    } else {
      corner = nil
    }
  }
}

private func relative(_ p: CGPoint, _ glint: CGPoint) -> CGPoint {
  CGPoint(x: p.x - glint.x, y: p.y - glint.y)
}

// The offline scorer can disable components without moving the hold windows
// or changing any input readings.
struct GazeFeatures: OptionSet {
  let rawValue: Int
  static let support = Self(rawValue: 1)
  static let displacement = Self(rawValue: 2)
  static let parallax = Self(rawValue: 4)
  static let slippage = Self(rawValue: 8)
  static let corner = Self(rawValue: 16)
  static let lowContrast = Self(rawValue: 32)
  static let current: Self = [.support, .displacement, .parallax, .slippage, .corner, .lowContrast]
}

// The scene camera is above the eyes. A mapping fitted at one distance
// acquires a vertical offset when the wearer leans closer. Estimate inverse
// depth at the gaze ray, so turning a stationary screen doesn't look like a
// change in distance everywhere. Units are apparent display widths in VGA px.
struct DisplayDepth {
  let x: Double, y: Double, z: Double, span: Double

  init?(_ projection: Projection, size: CGSize) {
    let h = projection.h
    func lengthSquared(_ i: Int) -> Double {
      let u = 640 * h[i] - 320 * h[i + 6]
      let v = 480 * h[i + 3] - 240 * h[i + 6]
      let w = 590 * h[i + 6]  // Approximate focal length shared across layouts.
      return u * u + v * v + w * w
    }
    // Undo foreshortening with the two plane axes. The last row of the
    // inverse homography gives the spatial variation across the display.
    let ratio = size.width / size.height
    let width = sqrt((lengthSquared(0) + lengthSquared(1) * ratio * ratio) / 2)
    let a = h[3] * h[7] - h[4] * h[6]
    let b = h[1] * h[6] - h[0] * h[7]
    let c = h[0] * h[4] - h[1] * h[3]
    let det = a * h[2] + b * h[5] + c
    let divisor = 1 + (h[6] + h[7]) / 2
    guard det > 1e-6, width.isFinite, width > 0, divisor > 1e-6 else { return nil }
    span = width / divisor
    x = width * a / det
    y = width * b / det
    z = width * c / det
  }

  init?(_ fixes: [Fix], size: CGSize) {
    let depths = fixes.flatMap(\.samples).compactMap { sample in
      sample.surface.flatMap { DisplayDepth($0, size: size) }
    }
    guard !depths.isEmpty else { return nil }
    x = median(depths.map(\.x))
    y = median(depths.map(\.y))
    z = median(depths.map(\.z))
    span = median(depths.map(\.span))
  }

  func correction(from reference: DisplayDepth, at point: CGPoint, motion: Double = 0) -> Double {
    let delta = (x - reference.x) * point.x + (y - reference.y) * point.y + z - reference.z
    // Ignore small static mismatches between calibrations. A large change
    // in distance remains meaningful even after the wearer stops moving.
    let change = min(1, max(0, (abs(delta) / reference.span - 0.05) / 0.10))
    // Rig-specific prior for the camera above the eyes. Bound the shift
    // to ten VGA pixels when the inverse depth estimate is unreliable.
    return 0.05 * min(200, max(-200, delta * max(change, motion))) / 480
  }
}

// The fitted curves tend to overshoot at large horizontal angles on this
// VGA rig. Taper only the part beyond 180 px from the optical center. Trust
// this prior less when looking obliquely at the panel. No clamping to the
// display bounds, so rays can still land outside the screen.
struct HorizontalTaper {
  private let trust: Double

  init(_ pose: Projection) {
    let center = pose.camera(CGPoint(x: 0.5, y: 0.5))
    let offAxis = hypot((center.x - 0.5) * 640, (center.y - 0.5) * 480) / 100
    trust = 1 / (1 + offAxis * offAxis)
  }

  // When both sides of a close display are outside the camera image,
  // the fitted curves can extend beyond the sensor in opposite amounts.
  // Ease toward the less extrapolated eye and halve the excess horizontal
  // gain. Use the same correction for both rays. Neither a head turn alone
  // nor agreement on a peripheral fixation triggers this correction.
  static func edgeOffset(
    _ h: Projection, ray: CGPoint, fused: CGPoint, a: CGPoint, b: CGPoint
  ) -> CGPoint {
    let excess = (abs(ray.x - 0.5) - 0.5) * 640
    guard excess > 0 else { return .zero }
    let gap = distance(a, b)
    guard gap > 20 else { return .zero }
    let left = h.camera(CGPoint(x: 0, y: 0.5)).x
    let right = h.camera(CGPoint(x: 1, y: 0.5)).x
    let overhang = min(-left, right - 1)
    guard overhang > 0 else { return .zero }
    let weight = min(1, (gap - 20) / 20) * min(1, excess / 50) * min(1, overhang / 0.10)
    let sign: CGFloat = ray.x < 0.5 ? -1 : 1
    let nearer = sign * a.x < sign * b.x ? a : b
    return CGPoint(x: weight * (nearer.x - fused.x - sign * min(32, excess * 0.5)),
                   y: weight * (nearer.y - fused.y))
  }

  func apply(_ x: Double, inverse: Bool = false) -> Double {
    let excess = abs(x - 0.5) * 640 - 180
    guard excess > 0 else { return x }
    let slope = 0.06 * trust
    // Recentering inverts the same piecewise linear map, including the cap.
    let shift = min(8 * trust, excess * slope / (inverse ? 1 - slope : 1))
    let inward = x < 0.5 ? shift : -shift
    return x + (inverse ? -inward : inward) / 640
  }
}

// Track the change in apparent screen size independently of the gaze ray.
// Looking across a tilted panel should not be mistaken for leaning forward.
struct DepthMotion {
  private var last: (time: Double, span: Double)?
  private var confidence = 0.0

  mutating func update(time: Double, relativeSpan: Double) -> Double {
    defer { last = (time, relativeSpan) }
    guard let last, time > last.time, time - last.time < 0.35 else {
      confidence = 0
      return 0
    }
    let dt = time - last.time
    let rate = abs(relativeSpan - last.span) / dt
    // Fade out over a short hold. Ignore noise below 2% per second.
    confidence = max(confidence * exp(-dt / 2), min(1, (rate - 0.02) / 0.08))
    return confidence
  }
}

private struct RayEstimate {
  let primary: CGPoint, relative: CGPoint?
  let stableRim: CGPoint?
  let verticalInnovation: Double
  let cornerShift: Double?
}

// Work in the calibrated camera field. A sustained change in horizontal
// disparity on this rig predicts vertical drift. Brief changes in vertical
// disparity usually reflect asymmetric iris measurements. Limit their
// influence and keep only the slow correction during blinks or one-eye use.
private struct BinocularDrift {
  private var gap = CGPoint.zero
  private var mismatch = 0.0
  private var innovation = 0.0

  private var slip = 0.0

  mutating func correction(
    _ a: RayEstimate?, _ b: RayEstimate?, dt: Double, leftBias: CGPoint, rightBias: CGPoint
  ) -> CGPoint {
    // A change in horizontal separation can also mean the cameras moved
    // closer to the face. Taper the vertical translation cue in that case.
    let confidence = min(1, max(0, 1 - (leftBias.x - rightBias.x) / 10))
    func cornerCorrection(_ slip: Double) -> Double {
      // Small apparent shifts can be lighting noise. Increase the gain
      // gradually. The slow reflection fit already absorbs common movement,
      // so relax the cap only with persistent asymmetry between the eyes.
      let limit = min(14, 8 + abs(leftBias.y - rightBias.y) / 4)
      let offset = slip * (1.5 + abs(slip) / 4)
      return -confidence * min(limit, max(-limit, offset))
    }
    let k = 1 - exp(-dt)
    guard let a, let b, let l = a.stableRim, let r = b.stableRim, distance(l, r) < 80 else {
      mismatch *= 1 - k
      innovation *= 1 - k
      return CGPoint(x: 0, y: -0.12 * gap.x + cornerCorrection(slip))
    }

    // Both eyes must agree before adapting to a change of fit. Work in
    // sensor pixels and bound even persistent motion to seven pixels.
    if let shift = b.cornerShift, shift.isFinite {
      slip += (1 - exp(-dt / 3)) * (min(7, max(-7, shift)) - slip)
    }
    let current = CGPoint(x: l.x - r.x, y: l.y - r.y)
    gap = mix(gap, current, 1 - exp(-dt / 5))
    let residual = Double(current.y - gap.y)
    let transient = 0.15 * min(30, max(-30, residual))

    // A large change in seating can leave one eye's reflection lagging the
    // other. Wait for persistent disagreement before allowing a correction.
    // Either cue alone, including a large stable gap, cannot trigger it.
    mismatch += k * (residual - mismatch)
    innovation += k * (a.verticalInnovation + b.verticalInnovation - innovation)
    let limit = max(0, abs(mismatch) - 10)
    let correction = min(1, abs(Double(gap.y)) / 30) * min(limit, max(-limit, innovation))
    let drift = min(15, max(-15, correction)) - 0.12 * Double(gap.x)
    return CGPoint(x: transient, y: transient + drift + cornerCorrection(slip))
  }
}

private struct EyePair {
  var a: CGPoint?, b: CGPoint?
  var weight = 0.0
  func fused(_ rightWeight: Double) -> CGPoint? {
    guard let a else { return b }
    guard let b else { return a }
    return mix(a, b, rightWeight)
  }

  // The inverse field becomes steep beyond the calibrated region. Reduce
  // the horizontal gain by half past 1.5 times the VGA half-width. When
  // both eyes are available, soften only the excess they agree on. Apply
  // one shift to all rays to preserve the offset used during eye loss.
  func farShift(ray: CGPoint, correction: CGPoint) -> CGFloat {
    let extent = abs(ray.x - 0.5)
    guard extent > 0.75 else { return 0 }
    let sign: CGFloat = ray.x < 0.5 ? -1 : 1
    func reach(_ p: CGPoint) -> CGFloat {
      let adjusted = CGPoint(x: p.x + correction.x, y: p.y + correction.y)
      return sign * (Field.image(adjusted).x - 0.5)
    }
    var shared = extent
    if let a, let b { shared = min(extent, reach(a), reach(b)) }
    return -0.5 * sign * max(0, shared - 0.75)
  }

  init(_ p: CGPoint, eye: Int) {
    a = eye == 0 ? p : nil
    b = eye == 1 ? p : nil
  }

  init(_ local: ReflectionGaze.Result) {
    a = local.a
    b = local.b
    weight = 1
  }

  init(_ first: RayEstimate?, _ second: RayEstimate?) {
    a = first?.primary
    b = second?.primary
    guard let first, let second, let u = first.relative, let v = second.relative else { return }
    // Both views share one weight. An iris and its glint can translate
    // together when the glasses shift. In that case the two relative
    // predictions often agree much better than the absolute ones.
    let absoluteGap = distance(first.primary, second.primary)
    let relativeGap = distance(u, v)
    let e = max(0, absoluteGap - 25) / 35
    let f = relativeGap / 65
    let soft = 0.85 * (1 - 1 / (1 + e * e)) / (1 + f * f)
    let relief = min(1, (absoluteGap - relativeGap - 45) / 90)
    weight = max(soft, relief)
    a = mix(first.primary, u, weight)
    b = mix(second.primary, v, weight)
  }
}

private struct SessionEye {
  let selection: Iris.Selection
  let smallPupils: Bool
  let lowContrast: ReflectionEye?
  let rim: Curve, reflection: Curve
  let offset: Curve?
  private let expectedGlint: Curve?
  private(set) var translation = CGPoint.zero
  let checkError: Double
  let spread: Double
  let slippage: Bool
  let corner: EyeCornerMotion?
  var bias = CGPoint.zero

  init?(_ fixes: [Fix], eye: Int, features: GazeFeatures, selection: Iris.Selection,
        smallPupils: Bool = false) {
    self.selection = selection
    self.smallPupils = smallPupils
    var dots = fixes.compactMap {
      IrisReference($0.samples, target: $0.screen, eye: eye, selection: selection, smallPupils: smallPupils)
    }
    guard dots.count >= 7 else { return nil }
    // Reject at most one grossly inconsistent hold per eye. A bad hold
    // is in every other hold's training set, so it can inflate the typical
    // error used to judge itself. Recompute that reference without it.
    func errors(_ points: [IrisReference]) -> [Double] {
      points.indices.map { i in
        let others = points.indices.filter { $0 != i }.map { points[$0] }
        guard let m = EyeMap(others.map(\.input), others.map(\.output)) else { return 1e6 }
        return distance(m.predict(points[i].input), points[i].output)
      }
    }
    let residuals = errors(dots)
    checkError = median(residuals)
    guard checkError < 58 else { return nil }
    if dots.count > 7, let worst = residuals.max(), worst > 62,
      let index = residuals.firstIndex(of: worst)
    {
      var others = dots
      others.remove(at: index)
      if worst > 3.5 * median(errors(others)) { dots = others }
    }
    spread = dots.map(\.spread).reduce(0, +) / Double(dots.count)
    let y = dots.map(\.output)
    let support = features.contains(.support) ? dots.map(\.support) : nil
    // The two lid corrections have different residual vertical curvature.
    // These weak priors use VGA pixels. Each eye can depart from its prior.
    let prior = smallPupils ? CGPoint(x: 0.0025, y: -0.015) : CGPoint(x: -0.0025, y: 0.015)
    guard
      let a = Curve(
        dots.map(\.input), y, penalty: 0.60, verticalPrior: prior,
        support: support),
      let b = Curve(dots.map(\.glint), y, penalty: 0.09),
      a.scale > 6, b.scale > 3
    else { return nil }
    slippage = features.contains(.slippage)
    if eye == 1 && features.contains(.corner) {
      corner = EyeCornerMotion(dots.compactMap { dot in dot.corner.map { (dot.input, $0) } })
    } else {
      corner = nil
    }
    lowContrast = ReflectionEye(dots, selection: selection)
    rim = a
    reflection = b
    // Fit the relation between two independently robust dot medians.
    // A degenerate relative map must not disable the absolute map.
    if features.contains(.displacement),
      let map = Curve(dots.map { relative($0.input, $0.glint) }, y, penalty: 2, support: support),
      map.scale > 2
    {
      offset = map
      // The vector from reflection to iris varies with gaze. At the same
      // vector, their common translation mostly measures movement of the
      // camera. Learn this relation from the calibration holds alone.
      expectedGlint = slippage
        ? Curve(dots.map { relative($0.input, $0.glint) }, dots.map(\.glint),
          penalty: 2, support: support) : nil
    } else {
      offset = nil
      expectedGlint = nil
    }
  }

  // Iris and glint translate almost together when this rig is reseated.
  // Correct the two signals with a small differential gain.
  private func inputs(_ f: Iris, reading: Reading) -> (CGPoint, CGPoint) {
    func corrected(_ p: CGPoint, _ gain: Double) -> CGPoint {
      CGPoint(x: p.x - translation.x * gain, y: p.y - translation.y * gain)
    }
    return (corrected(f.feature(reading, smallPupils: smallPupils), 1.02), corrected(f.glint, 0.98))
  }

  func shift(_ r: Reading) -> CGPoint? {
    guard let f = r.iris?.observation(selection), f.usable, let offset, let expectedGlint
    else { return nil }
    // Estimate an absolute translation from the original sensor pair.
    // Applying the previous per-signal gains here would accumulate error
    // on repeated reseats, even on a return to the calibration position.
    let g = f.glint
    let d = relative(f.feature(r, smallPupils: smallPupils), g)
    guard distance(d, offset.origin) < 2.3 * offset.scale else { return nil }
    let next = relative(g, expectedGlint.predict(d, support: f.support))
    return distance(next, .zero) < min(64, 1.8 * rim.scale) ? next : nil
  }

  mutating func move(to offset: CGPoint) {
    // The corner profile belongs to the original camera position. Restore
    // it only if the camera has returned to within one sensor pixel.
    translation = distance(offset, .zero) < 1 ? .zero : offset
    bias = .zero
  }

  mutating func estimate(_ r: Reading?, time: Double, dt: Double) -> RayEstimate? {
    // A recovered highlight can be the other LED. Keep isolated recoveries
    // out of a fit calibrated with the primary reflection.
    guard let r, abs(r.frame.time - time) <= 0.040,
      let f = r.iris?.observation(selection), f.usable
    else { return nil }
    let (feature, glint) = inputs(f, reading: r)
    let radius = distance(rim.origin, feature) / rim.scale
    guard radius < 4 else { return nil }
    let p = rim.predict(feature, support: f.support)
    let g = reflection.predict(glint)
    let dx = p.x - g.x
    let dy = p.y - g.y
    guard p.x.isFinite && p.y.isFinite && g.x.isFinite && g.y.isFinite else { return nil }
    // A sideways glance can exceed the calibration radius while one eye
    // remains usable. Require independent horizontal glint support and
    // keep rejecting extreme vertical excursions, including lid artefacts.
    if radius >= 3.55 {
      guard abs(p.x) > 320, abs(p.y) < 240, abs(dx) < 160 else { return nil }
    }
    // Slippage moves the iris and corneal reflection together in sensor
    // space but by different amounts in gaze space. Learn only their slow
    // disagreement. Outliers and blinks cannot move the baseline.
    let stable = hypot(dx, dy) < (slippage ? 80 : 90)
    if stable {
      bias = mix(bias, CGPoint(x: dx, y: dy), 1 - exp(-dt / 5))
    }
    // Keep a small cross-axis term for this rig. Short horizontal
    // deviations pull slightly toward the reflection estimate.
    let innovation = (slippage ? 0.10 : 0.06) * max(-40, min(40, dx - bias.x))
    let x = p.x + 0.40 * bias.x + (slippage ? 0.08 * bias.y - innovation : innovation)
    // A partially closed lid shortens the ellipse and weakens the rim.
    // Blend toward the calibrated reflection on that axis only. Keep the
    // correction bounded even if the detector picks a different glint.
    let occlusion = slippage ? min(1, max(0, (110 - f.radiusY - f.support) / 20)) : 0
    let y = p.y + 0.80 * bias.y - 0.8 * occlusion * min(40, max(-40, dy - bias.y))
    let direction = offset?.predict(relative(feature, glint), support: f.support)
    return RayEstimate(
      primary: CGPoint(x: x, y: y), relative: direction, stableRim: slippage && stable ? p : nil,
      verticalInnovation: min(40, max(-40, dy - bias.y)),
      cornerShift: translation == .zero ? corner?.shift(f.corner, iris: feature) : nil)
  }
}

// Large changes of fit can invalidate one camera while leaving the other
// nearly untouched. Wait for independent pairs spanning a sustained shift.
// Require a near-axis screen and two relative rays that agree while the
// absolute maps are far apart. A turn alone can also create a large gap.
private struct Reseat {
  private struct Observation {
    let t: Double, aID: Int, bID: Int
    let left: CGPoint, right: CGPoint
  }
  private var recent = [Observation]()

  mutating func update(
    _ v: Triple, _ l: RayEstimate?, _ r: RayEstimate?, left: SessionEye, right: SessionEye
  ) -> (CGPoint, CGPoint)? {
    // A pause or renewed binocular agreement ends a candidate. Otherwise
    // a short burst and one unrelated observation can span the time gate.
    if let last = recent.last, v.time - last.t > 0.20 { recent.removeAll() }
    if let l, let r, distance(l.primary, r.primary) < 80 {
      recent.removeAll()
      return nil
    }
    recent.removeAll { v.time - $0.t > 3 }
    guard let l, let r, let u = l.relative, let w = r.relative,
      distance(l.primary, r.primary) > 150, distance(u, w) < 60,
      max(distance(u, .zero), distance(w, .zero)) < 200,
      let h = v.surface, distance(Field.unit(h.camera(CGPoint(x: 0.5, y: 0.5))), .zero) < 150,
      v.synced, let a = v.a, let b = v.b,
      !recent.contains(where: { $0.aID == a.frame.id || $0.bID == b.frame.id }),
      let x = left.shift(a), let y = right.shift(b)
    else { return nil }

    // A change in the direction or magnitude of the displacement is
    // fresh evidence. Never commit a previous shift on a reversed pair.
    if let last = recent.last, max(distance(last.left, x), distance(last.right, y)) > 10 {
      recent.removeAll()
    }
    recent.append(Observation(t: v.time, aID: a.frame.id, bID: b.frame.id, left: x, right: y))
    // Count distinct exposures and reject scattered movement in sensor
    // pixels. Do not give a single glance enough weight to move the fit.
    guard recent.count >= 20, let first = recent.first, v.time - first.t >= 0.60 else { return nil }
    let p = middle(recent.map(\.left)), q = middle(recent.map(\.right))
    guard max(distance(p, left.translation), distance(q, right.translation)) > 20,
      max(distance(p, x), distance(q, y)) < 5,
      median(recent.map { max(distance($0.left, p), distance($0.right, q)) }) < 5
    else { return nil }
    recent.removeAll()
    return (p, q)
  }
}

struct GazeSample: Codable, Equatable {
  let a: CGPoint?, b: CGPoint?
  let raw: CGPoint, point: CGPoint
  let source: SurfacePose.Source
  // Preserve uncorrected binocular disagreement for diagnosis. Units are
  // logical display points. The filter only sees the corrected pair.
  var originalGap: Double?
  var relativeWeight: Double?
  var single: Bool { a == nil || b == nil }
}

// One calibrated iris can still measure rim-to-reflection separation.
// Keep the original fit near its calibration position. With sustained
// displacement, shift trust to the translation-resistant relative map.
private struct Monocular {
  let eye: Int
  var map: ReflectionEye
  private(set) var absoluteWeight = 1.0
  private var lastCenter: (Double, CGPoint)?
  private var speed = 0.0

  init(_ eye: Int, _ map: ReflectionEye) {
    self.eye = eye
    self.map = map
  }

  mutating func read(_ v: Triple, dt: Double, absolute: RayEstimate?) -> CGPoint? {
    if dt > 0, let h = v.surface {
      let c = h.camera(CGPoint(x: 0.5, y: 0.5))
      if let (t, p) = lastCenter, v.time > t, v.time - t < 0.35 {
        let rate = hypot(640 * (c.x - p.x), 480 * (c.y - p.y)) / (v.time - t)
        speed += (1 - exp(-dt / 0.30)) * (min(500, rate) - speed)
      } else {
        speed = 0
      }
      lastCenter = (v.time, c)
    }
    let left = eye == 0
    guard let ray = map.read(left ? v.a : v.b, time: v.time, dt: dt) else { return nil }
    let s = map.movement
    let u = ray.residual
    // Opposing camera angles reverse the cross-axis terms. Suppress fast
    // vertical residuals during head motion, as in the binocular tracker.
    let dx = -s.x + (left ? 0.70 : -0.70) * s.y
    let dy = 0.25 * s.x + (left ? 0.25 * s.y : 0)
    let fx = (left ? -4.0 : -3.0) * u.x + (left ? 1.25 : -1.25) * u.y
    let fy = (0.25 * u.x + 3 * u.y) / (1 + speed * speed / 1600)
    var p = CGPoint(x: (ray.field.x + dx + fx) * 0.985, y: ray.field.y + dy + fy)
    p.y += (p.y - map.centerY) * min(0.10, max(-0.10, 0.025 + s.y / 500))
    // Fit displacement is smoothed over six seconds. Fade over 2–5 pixels.
    absoluteWeight = absolute == nil ? 0 : min(1, max(0, (5 - distance(s, .zero)) / 3))
    return absolute.map { mix(p, $0.primary, absoluteWeight) } ?? p
  }
}

/// Per-session calibration. Calling code supplies only an exposure triple to
/// predict. No access to the display UI, current task, prompts or test targets.
final class SessionGaze {
  static let holdDuration = 1.1
  private var relative: ReflectionGaze?
  var usesLocalReflection: Bool { relative != nil }
  let smallPupils: Bool
  private var a: SessionEye?
  private var b: SessionEye?
  private var single: Monocular?
  var singleEye: Int? { single?.eye }
  let size: CGSize
  let checkError: Double
  private var lastTime: Double?
  private var temporal = TemporalGaze()
  private var adjustment = CGPoint.zero
  private var drift = BinocularDrift()
  private var seat = Reseat()
  private let depth: DisplayDepth?
  private let rightWeight: Double
  private var depthMotion = DepthMotion()

  convenience init?(
    _ fixes: [Fix], size: CGSize, features: GazeFeatures = .current, recoverMissing: Bool = false
  ) {
    guard fixes.count == 9, size.width > 0, size.height > 0 else { return nil }
    let reviewed = Self.review(fixes, size: size, features: features)
    self.init(fitting: reviewed.holds, size: size, features: features, recoverMissing: recoverMissing)
    if single == nil { adjustment = reviewed.offset }
  }

  // An individual iris fit can disagree with the other eye on an ordinary
  // fixation. Test the binocular prediction against each unseen calibration
  // hold. A sparse or changing light source leaves the original fit intact.
  private static func review(
    _ fixes: [Fix], size: CGSize, features: GazeFeatures
  ) -> (holds: [Fix], offset: CGPoint) {
    let keep = (fixes, CGPoint.zero)
    guard features == .current, fixes.allSatisfy({ $0.irisHold == true }) else { return keep }
    let left = ReflectionGaze.needed(fixes, eye: 0)
    let right = ReflectionGaze.needed(fixes, eye: 1)
    let dim = left || right
    let small = !dim && PupilScale.small(fixes)
    guard dim || small else { return keep }

    var errors = [CGPoint](), shifts = [CGPoint](), agree = [Bool]()
    for i in fixes.indices {
      var training = fixes
      let held = training.remove(at: i)
      guard ReflectionGaze.needed(training, eye: 0) == left,
        ReflectionGaze.needed(training, eye: 1) == right,
        let model = SessionGaze(
          fitting: training, size: size, features: features, recoverMissing: false),
        model.usesLocalReflection == dim, model.smallPupils == small
      else { return keep }

      var rays = [CGPoint](), a = [CGPoint](), b = [CGPoint](), screen = [CGPoint]()
      var seenA = Set<Int>(), seenB = Set<Int>()
      for sample in held.samples {
        guard let h = sample.surface, let estimate = model.estimate(sample),
          let u = estimate.a, let v = estimate.b, let l = sample.a, let r = sample.b,
          !seenA.contains(l.frame.id), !seenB.contains(r.frame.id)
        else { continue }
        seenA.insert(l.frame.id)
        seenB.insert(r.frame.id)
        let expected = Field.unit(h.camera(held.screen))
        func error(_ p: CGPoint) -> CGPoint {
          let q = Field.unit(h.camera(p))
          return CGPoint(x: q.x - expected.x, y: q.y - expected.y)
        }
        rays.append(error(estimate.raw))
        a.append(error(u))
        b.append(error(v))
        screen.append(estimate.raw)
      }
      guard rays.count >= 5 else { return keep }
      let e = middle(rays)
      func supports(_ p: CGPoint) -> Bool {
        p.x * e.x + p.y * e.y > 0.20 * (e.x * e.x + e.y * e.y)
      }
      agree.append(supports(middle(a)) && supports(middle(b)))
      errors.append(e)
      // A whole fixation on the wrong dot can mimic a single noisy
      // sample. Never drag one calibration target onto a neighbor.
      let point = middle(screen)
      guard !training.contains(where: {
        distance($0.screen, point) <= distance(held.screen, point)
      }) else { return keep }
      shifts.append(point)
    }

    // Limit one isolated error only if both eyes point the same way. Clip
    // its influence toward the estimate from the other eight holds. Retain
    // the measured target in the session and preserve the nine-point support.
    let magnitudes = errors.map { distance($0, .zero) }
    let rank = magnitudes.indices.sorted { magnitudes[$0] > magnitudes[$1] }
    let i = rank[0], worst = magnitudes[i], typical = median(magnitudes)
    if agree[i], worst > max(22, 2.5 * typical, 1.6 * magnitudes[rank[1]]) {
      var clipped = fixes
      let target = mix(fixes[i].screen, shifts[i], 1 - 12 / worst)
      guard (0...1).contains(target.x), (0...1).contains(target.y),
        let fit = Fix(irisSamples: fixes[i].samples, target: target)
      else { return keep }
      clipped[i] = fit
      guard let check = SessionGaze(
        fitting: clipped, size: size, features: features, recoverMissing: false),
        check.usesLocalReflection == dim, check.smallPupils == small
      else { return keep }
      return (clipped, .zero)
    }

    // The small-pupil map can retain a common pointing bias. Limit each
    // hold's contribution and cap the correction at three field pixels.
    // Explicit recentering replaces this initial offset.
    guard small, worst < max(20, 2 * typical) else { return keep }
    let center = middle(errors)
    let radius = 1.65 * median(errors.map { distance($0, center) })
    let bounded = errors.map { mix(center, $0, min(1, radius / max(1e-6, distance($0, center)))) }
    let mean = CGPoint(x: bounded.map(\.x).reduce(0, +) / 9, y: bounded.map(\.y).reduce(0, +) / 9)
    return (fixes, mix(.zero, mean, -min(1, 3 / max(1e-6, distance(mean, .zero)))))
  }

  private init?(fitting fixes: [Fix], size: CGSize, features: GazeFeatures, recoverMissing: Bool) {
    // A reflection on just one lens can mask the LED. In mixed light,
    // keep the bright eye on its primary peak whenever both peaks fit.
    let leftDim = ReflectionGaze.needed(fixes, eye: 0)
    let rightDim = ReflectionGaze.needed(fixes, eye: 1)
    let bright: Iris.Selection = leftDim || rightDim ? .preferPrimary : .primaryOnly
    let small = bright == .primaryOnly && features.contains(.lowContrast) && PupilScale.small(fixes)
    smallPupils = small
    // A few holds may have only a local peak. Keep a valid primary-only
    // fit unchanged. If it fails, try the same leave-one-hold-out checks
    // with local observations filling only the missing primary peaks.
    func fit(_ k: Int, dim: Bool) -> SessionEye? {
      if let trusted = SessionEye(
        fixes, eye: k, features: features, selection: dim ? .preferLocal : bright, smallPupils: small)
      {
        return trusted
      }
      guard recoverMissing, bright == .primaryOnly else { return nil }
      return SessionEye(fixes, eye: k, features: features, selection: .preferPrimary, smallPupils: small)
    }
    let l = fit(0, dim: leftDim)
    let r = fit(1, dim: rightDim)
    if let l, let r {
      if features.contains(.lowContrast) && (leftDim || rightDim) {
        relative = ReflectionGaze(l.lowContrast, r.lowContrast)
      }
      checkError = (l.checkError + r.checkError) / 2
      rightWeight = features.contains(.slippage)
        ? Self.weightForRightEye(leftSpread: l.spread, rightSpread: r.spread) : 0.5
    } else {
      guard recoverMissing, let model = l ?? r, let map = model.lowContrast else { return nil }
      single = Monocular(l == nil ? 1 : 0, map)
      checkError = model.checkError
      rightWeight = 0.5
    }
    self.size = size
    depth = features.contains(.parallax) ? DisplayDepth(fixes, size: size) : nil
    a = l
    b = r
  }

  func selectedIris(_ r: Reading?, eye: Int) -> Iris? {
    guard let model = eye == 0 ? a : b else { return nil }
    return r?.iris?.observation(model.selection)
  }

  func acceptsIris(_ r: Reading?, eye: Int) -> Bool {
    selectedIris(r, eye: eye)?.usable == true
  }

  func readyForIris(_ v: Triple) -> Bool {
    guard v.synced, v.surface != nil else { return false }
    if let k = singleEye { return acceptsIris(k == 0 ? v.a : v.b, eye: k) }
    return acceptsIris(v.a, eye: 0) && acceptsIris(v.b, eye: 1)
  }

  // Favor the steadier eye by at most five percentage points. Real gaze
  // motion also contributes to within-hold variation.
  static func weightForRightEye(leftSpread a: Double, rightSpread b: Double) -> Double {
    let relative = (a - b) / max(1e-9, a + b)
    return 0.5 + min(0.05, max(-0.05, 0.20 * relative))
  }

  private func parallax(_ h: Projection, at image: CGPoint, time: Double? = nil) -> Double {
    guard let depth, let current = DisplayDepth(h, size: size) else { return 0 }
    let motion = time.map { depthMotion.update(time: $0, relativeSpan: current.span / depth.span) }
    // The daylight maps need a larger vertical correction with distance.
    // The maximum shift is 10 VGA pixels on the original map, 14 here.
    let gain = single.map { 1.4 - 0.4 * $0.absoluteWeight }
      ?? (relative != nil || smallPupils ? 1.4 : 1.0)
    return gain * current.correction(from: depth, at: image, motion: motion ?? 0)
  }

  // Called only after a deliberate center confirmation. Estimate an
  // additional offset in camera space, never by snapping to visible UI.
  func recenter(_ samples: [Triple]) -> Bool {
    let center = CGPoint(x: 0.5, y: 0.5)
    var ids = Set<Int>()
    let offsets = samples.compactMap { t -> CGPoint? in
      guard let h = t.surface else { return nil }
      var image = h.camera(center)
      // Recenter only on an observed center, where the extreme off-axis
      // gain never applies. A partial edge fit may project it out of view.
      guard (0...1).contains(image.x), (0...1).contains(image.y) else { return nil }
      if depth != nil { image.x = HorizontalTaper(h).apply(image.x, inverse: true) }
      image.y -= parallax(h, at: image)
      let q = Field.unit(image)
      if var local = relative {
        let pair = local.read(t, dt: 0)
        guard t.synced, pair.a != nil, pair.b != nil, let p = pair.fused else { return nil }
        return CGPoint(x: q.x - p.x - pair.offset.x, y: q.y - p.y - pair.offset.y)
      }
      if var mono = single {
        guard t.synced, var model = a ?? b, let r = mono.eye == 0 ? t.a : t.b,
          ids.insert(r.frame.id).inserted
        else { return nil }
        let absolute = model.estimate(r, time: t.time, dt: 0)
        guard let p = mono.read(t, dt: 0, absolute: absolute) else { return nil }
        return CGPoint(x: q.x - p.x, y: q.y - p.y)
      }
      guard var left = a, var right = b, let l = left.estimate(t.a, time: t.time, dt: 0),
        let r = right.estimate(t.b, time: t.time, dt: 0),
        let p = EyePair(l, r).fused(rightWeight) else { return nil }
      var snapshot = drift
      let delta = snapshot.correction(l, r, dt: 0, leftBias: left.bias, rightBias: right.bias)
      return CGPoint(x: q.x - p.x - delta.x, y: q.y - p.y - delta.y)
    }
    guard offsets.count >= 5 else { return false }
    let delta = middle(offsets)
    guard distance(delta, .zero) < 65, median(offsets.map { distance($0, delta) }) < 12 else {
      return false
    }
    seat = Reseat()
    adjustment = delta
    temporal = TemporalGaze()
    depthMotion = DepthMotion()
    return true
  }

  func estimate(_ v: Triple) -> GazeSample? {
    let t = v.time
    if let lastTime, t <= lastTime { return nil }
    let dt = min(0.10, t - (lastTime ?? (t - 0.05)))
    lastTime = t
    guard !v.frames.contains(where: { $0.arrivalFallback == true }),
      v.synced || v.a == nil || v.b == nil
    else { return nil }
    if let observation = relative?.read(v, dt: dt) {
      guard let fused = observation.fused else { return nil }
      return project(v, pair: EyePair(observation), fused: fused, delta: observation.offset,
                     primaryA: observation.originalA, primaryB: observation.originalB)
    }
    if let eye = singleEye {
      let u = a?.estimate(v.a, time: t, dt: dt) ?? b?.estimate(v.b, time: t, dt: dt)
      guard let p = single?.read(v, dt: dt, absolute: u) else { return nil }
      return project(v, pair: EyePair(p, eye: eye), fused: p, delta: .zero,
                     primaryA: nil, primaryB: nil)
    }
    guard var a, var b else { return nil }
    defer {
      self.a = a
      self.b = b
    }
    var u = a.estimate(v.a, time: t, dt: dt)
    var w = b.estimate(v.b, time: t, dt: dt)
    if let (x, y) = seat.update(v, u, w, left: a, right: b) {
      // The old correction and short-term history belong to the old fit.
      a.move(to: x)
      b.move(to: y)
      adjustment = .zero
      drift = BinocularDrift()
      temporal = TemporalGaze()
      depthMotion = DepthMotion()
      u = a.estimate(v.a, time: t, dt: 0)
      w = b.estimate(v.b, time: t, dt: 0)
    }
    let delta = drift.correction(u, w, dt: dt, leftBias: a.bias, rightBias: b.bias)
    let pair = EyePair(u, w)
    guard let fused = pair.fused(rightWeight) else { return nil }
    return project(v, pair: pair, fused: fused, delta: delta, primaryA: u?.primary, primaryB: w?.primary)
  }

  private func project(_ v: Triple, pair: EyePair, fused: CGPoint, delta: CGPoint,
                       primaryA: CGPoint?, primaryB: CGPoint?) -> GazeSample? {
    guard let surface = v.world.scene?.surface else { return nil }
    let t = v.time
    var correction = CGPoint(x: adjustment.x + delta.x, y: adjustment.y + delta.y)
    let h = surface.projection
    var ray = Field.image(CGPoint(x: fused.x + correction.x, y: fused.y + correction.y))
    if relative == nil, let a = pair.a, let b = pair.b, ray.x < 0 || ray.x > 1 {
      let offset = HorizontalTaper.edgeOffset(h, ray: ray, fused: fused, a: a, b: b)
      correction.x += offset.x
      correction.y += offset.y
      ray = Field.image(CGPoint(x: fused.x + correction.x, y: fused.y + correction.y))
    }
    let dy = parallax(h, at: ray, time: t)
    let dx = pair.farShift(ray: ray, correction: correction)
    let taper = depth == nil ? nil : HorizontalTaper(h)
    func display(_ p: CGPoint) -> CGPoint? {
      let adjusted = CGPoint(x: p.x + correction.x, y: p.y + correction.y)
      var image = Field.image(adjusted)
      if let taper { image.x = taper.apply(image.x) }
      image.x += dx
      image.y += dy
      guard let q = h.screen(image), q.x.isFinite, q.y.isFinite else { return nil }
      return q
    }
    guard let raw = display(fused), abs(raw.x - 0.5) < 1.5, abs(raw.y - 0.5) < 1.5 else {
      return nil
    }
    let screenA = pair.a.flatMap(display)
    let screenB = pair.b.flatMap(display)
    var gap: Double?
    if let p = primaryA.flatMap(display), let q = primaryB.flatMap(display) {
      gap = hypot((p.x - q.x) * size.width, (p.y - q.y) * size.height)
    }
    let eyeTimes = [pair.a == nil ? nil : v.a?.frame.time, pair.b == nil ? nil : v.b?.frame.time].compactMap {
      $0
    }
    let point = temporal.update(
      time: t, pose: h, skew: median(eyeTimes) - t, size: size, raw: raw, left: screenA,
      right: screenB, relativeWeight: pair.weight)
    guard point.x.isFinite, point.y.isFinite else { return nil }
    return GazeSample(
      a: screenA, b: screenB, raw: raw, point: point, source: surface.source, originalGap: gap,
      relativeWeight: pair.weight)
  }
}

/// Never substitute an easier hold from another trial.
struct LightCalibration {
  let target: CGPoint, start: Double
  private(set) var batch = [Triple]()
  private(set) var result: Fix?
  var ready: Bool { result != nil }

  private let waitForPair: Bool
  init(_ target: CGPoint, start: Double, waitForPair: Bool = true) {
    self.target = target
    self.start = start
    self.waitForPair = waitForPair
  }

  // A brief saccade inside a stable hold is harmless. A different initial or
  // final fixation can win the median even after the wearer returns to the dot.
  private func moved(_ group: [Triple]) -> Bool {
    for eye in [0, 1] {
      var ids = Set<Int>()
      let points = group.compactMap { sample -> CGPoint? in
        guard let r = eye == 0 ? sample.a : sample.b, let iris = r.iris, iris.usable,
          ids.insert(r.frame.id).inserted
        else { return nil }
        return iris.feature(camera: r.frame.camera)
      }
      guard points.count >= 6 else { continue }
      let center = middle(points)
      if distance(middle(Array(points.prefix(3))), center) >= 8
        || distance(middle(Array(points.suffix(3))), center) >= 8 { return true }
    }
    return false
  }

  private var settling = false
  mutating func add(_ v: Triple) {
    guard !ready, v.time >= start, v.time <= start + 4 else { return }
    if v.synced, v.surface != nil, v.within(start, start + 4) { batch.append(v) }
    // Keep the eight required samples a little longer on sparse streams.
    while let first = batch.first,
      v.time - first.time > 2.5 || (batch.count > 8 && v.time - first.time > (settling ? 1 : 1.65))
    {
      batch.removeFirst()
    }
    guard v.time - start >= (settling ? 1.5 : SessionGaze.holdDuration), batch.count >= 8
    else { return }
    if moved(batch) {
      settling = true
      return
    }
    // When exposures are scarce, give a missing eye a short chance to return.
    // A full-rate hold or a persistent occlusion can still use a single eye.
    if waitForPair, v.time - start < 2, batch.count < 30 {
      guard IrisReference(batch, target: target, eye: 0) != nil,
            IrisReference(batch, target: target, eye: 1) != nil
      else { return }
    }
    result = Fix(irisSamples: batch, target: target)
  }
  mutating func finish() {
    guard !ready, !settling, !moved(batch) else { return }
    result = Fix(irisSamples: batch, target: target)
  }
}
