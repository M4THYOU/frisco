import Foundation

// A constricted pupil is useful evidence even when a room reflection never
// masks the LED. Decide once at calibration. Require agreement across eyes
// and targets so a blink or a dark page cannot change the map mid-session.
enum PupilScale {
  static func small(_ fixes: [Fix]) -> Bool {
    for eye in 0...1 {
      var small = 0
      for fix in fixes {
        var ids = Set<Int>()
        let diameters = fix.samples.compactMap { sample -> Double? in
          guard sample.synced, sample.surface != nil, let r = eye == 0 ? sample.a : sample.b,
            let f = r.iris?.observation(.primaryOnly), f.usable,
            let p = r.pupil, let shape = r.shape, shape.confidence > 0.65, shape.minor > 23,
            shape.major < 75, f.radiusX > 0, f.radiusY > 0,
            hypot(p.x * 640 - f.center.x, p.y * 480 - f.center.y) < 16,
            ids.insert(r.frame.id).inserted
          else { return nil }
          // Ratio of the area-equivalent pupil and iris diameters.
          return sqrt(shape.major * shape.minor / (4 * f.radiusX * f.radiusY))
        }
        if diameters.count >= 5 && median(diameters) < 0.31 { small += 1 }
      }
      if small < 5 { return false }
    }
    return true
  }
}

extension Iris {
  // The normal eyelid correction overcompensates on the bright-room
  // development fits. The left pupil can stabilize the vertical coordinate
  // when it agrees with the rim. Bound its contribution to 2.8 pixels.
  func feature(_ r: Reading, smallPupils: Bool) -> CGPoint {
    let base = feature(camera: r.frame.camera, smallPupils: smallPupils)
    guard smallPupils else { return base }
    var y = base.y
    if r.frame.camera == 1, let p = r.pupil, let shape = r.shape,
      shape.major < 65, shape.minor > 23, shape.confidence > 0.65,
      abs(p.x * 640 - base.x + 4) < 12, abs(p.y * 480 - y + 5) < 12
    {
      y += 0.35 * max(-8, min(8, p.y * 480 - y + 5))
    }
    return CGPoint(x: base.x, y: y)
  }

  // When ambient light hides the LED in one camera, small vertical changes in
  // visible iris radius dominate the relative measurement. Compensate for lid
  // occlusion before subtracting the reflection. Inputs are upright VGA pixels.
  var rimPoint: CGPoint {
    CGPoint(
      x: center.x - 0.20 * (radiusX - 77),
      y: center.y + 0.90 * (radiusY - 70) + 0.15 * shear)
  }

  // On camera 2 the pupil provides an independent vertical cue when the
  // eyelid hides part of the rim. Both offsets are in upright VGA pixels.
  // Reject large, low-confidence or geometrically inconsistent detections.
  func pupilRim(_ reading: Reading) -> CGPoint? {
    guard reading.frame.camera == 2, let p = reading.pupil, let shape = reading.shape,
      shape.major < 65, shape.minor > 23, shape.confidence > 0.65
    else { return nil }
    let rim = rimPoint
    let dy = p.y * 480 - rim.y + 5
    guard abs(p.x * 640 - rim.x - 4) < 8, abs(dy) < 8 else { return nil }
    // This bounds the correction to 2.4 sensor pixels even on dropout.
    return CGPoint(x: rim.x, y: rim.y + 0.30 * dy)
  }
}

// Map the separation of the iris and its reflection into the scene camera.
// Both move together when the glasses move on the face. Fit only the same
// steady, outlier-checked calibration holds used for the absolute maps.
struct ReflectionEye {
  // Same horizontal scale as Field. The two cameras have mirrored angles
  // and distinct vertical positions. Gains below are rig-specific priors
  // measured on development footage. They never use a live screen target.
  private static let span = 515.0
  private let selection: Iris.Selection
  private let usePupil: Bool
  private let direction: Curve
  let centerY: Double
  private let reflection: Curve
  private(set) var movement = CGPoint.zero

  init?(_ dots: [IrisReference], selection: Iris.Selection) {
    self.selection = selection
    // Use the same feature at calibration and at runtime. If pupil
    // measurements are generally unavailable, retain the original map.
    let blend = dots.filter(\.pupilReady).count >= 6
    usePupil = blend
    let separation = dots.map { dot in
      let rim = blend ? dot.combinedRim : dot.rim
      return CGPoint(x: rim.x - dot.glint.x, y: rim.y - dot.glint.y)
    }
    // Fit in an expanded field, then limit extrapolation during wide turns.
    guard dots.allSatisfy({ abs($0.output.x) < 440 }) else { return nil }
    let field = dots.map { CGPoint(x: Self.span * atanh($0.output.x / Self.span), y: $0.output.y) }
    centerY = median(dots.map { Double($0.output.y) })
    guard let model = Curve(separation, field, penalty: 1.5, verticalPrior: CGPoint(x: 0, y: 0.12)),
      model.scale > 2, let expected = Curve(separation, dots.map(\.glint), penalty: 2)
    else { return nil }
    direction = model
    reflection = expected
  }

  struct Ray {
    let field, residual: CGPoint
  }

  mutating func read(_ r: Reading?, time: Double, dt: Double) -> Ray? {
    guard let r, abs(r.frame.time - time) <= 0.040, let f = r.iris?.observation(selection), f.usable
    else { return nil }
    let rim = usePupil ? (f.pupilRim(r) ?? f.rimPoint) : f.rimPoint
    let d = CGPoint(x: rim.x - f.glint.x, y: rim.y - f.glint.y)
    let radius = distance(d, direction.origin) / direction.scale
    guard radius < 3.5 else { return nil }
    let g = reflection.predict(d)
    let shift = CGPoint(x: f.glint.x - g.x, y: f.glint.y - g.y)
    // Track sustained displacement on a six-second timescale. A blink or
    // an extreme gaze angle must not pull the estimate of the glasses fit.
    guard distance(shift, .zero) < 55 else { return nil }
    if radius < 2.8 {
      let k = 1 - exp(-dt / 6)
      movement.x += k * (shift.x - movement.x)
      movement.y += k * (shift.y - movement.y)
    }
    let cap = min(1, 12 / max(1e-6, distance(shift, movement)))
    let residual = CGPoint(x: cap * (shift.x - movement.x), y: cap * (shift.y - movement.y))
    let p = direction.predict(d)
    return Ray(field: CGPoint(x: Self.span * tanh(p.x / Self.span), y: p.y), residual: residual)
  }
}

struct ReflectionGaze {
  // Require persistent evidence on one camera. An isolated recovery after
  // a blink must not switch a whole session to the low-contrast mapping.
  static func needed(_ fixes: [Fix], eye: Int) -> Bool {
    let dim = fixes.filter { fix in
      var ids = Set<Int>()
      let frames = fix.samples.compactMap { sample -> Iris? in
        guard let r = eye == 0 ? sample.a : sample.b, let f = r.iris, f.usable,
          sample.synced, sample.surface != nil, ids.insert(r.frame.id).inserted
        else { return nil }
        return f
      }
      let recovered = frames.filter { $0.localReflection == true }.count
      return recovered >= 5 && recovered * 2 >= frames.count
    }
    return dim.count >= 4
  }

  private var left, right: ReflectionEye
  private var last: (Double, CGPoint)?
  private var speed = 0.0
  private var gap = CGPoint.zero

  init?(_ first: ReflectionEye?, _ second: ReflectionEye?) {
    guard let first, let second else { return nil }
    left = first
    right = second
  }

  struct Result {
    let a, b: CGPoint?
    let originalA, originalB: CGPoint?
    var offset: CGPoint
    var fused: CGPoint? {
      guard let a else { return b }
      guard let b else { return a }
      return CGPoint(x: 0.4 * a.x + 0.6 * b.x, y: 0.6 * a.y + 0.4 * b.y)
    }
  }

  mutating func read(_ v: Triple, dt: Double) -> Result {
    let a = left.read(v.a, time: v.time, dt: dt)
    let b = right.read(v.b, time: v.time, dt: dt)
    if let h = v.surface {
      let c = h.camera(CGPoint(x: 0.5, y: 0.5))
      if let (t, p) = last, v.time > t, v.time - t < 0.35 {
        let rate = hypot(640 * (c.x - p.x), 480 * (c.y - p.y)) / (v.time - t)
        speed += (1 - exp(-dt / 0.30)) * (min(500, rate) - speed)
      } else if dt > 0 {
        speed = 0
      }
      last = (v.time, c)
    }
    // Opposing camera angles give the two vertical displacements opposite
    // horizontal effects. Trust the rapid vertical residual less in motion.
    let u = a?.residual ?? .zero
    let w = b?.residual ?? .zero
    let l = left.movement
    let r = right.movement
    let vertical = 0.55 + 1.35 / (1 + speed * speed / 1600)
    let dx = -0.50 * l.x + 0.40 * l.y - 1.25 * r.x - 0.65 * r.y
    let dy = -0.50 * r.x
    let shift = CGPoint(
      x: dx - 1.6 * (u.x + w.x) + 0.45 * u.y - 0.8 * w.y,
      y: dy + vertical * (1.25 * u.y + 0.8 * w.y - 0.5 * w.x))

    // Learn the slow difference between the two calibrated rays. Apply
    // opposite offsets that cancel in a pair and stay useful during a blink.
    if let a, let b, distance(a.field, b.field) < 100 {
      let k = 1 - exp(-dt / 6)
      gap.x += k * (b.field.x - a.field.x - gap.x)
      gap.y += k * (b.field.y - a.field.y - gap.y)
    }
    let first = a.map { CGPoint(x: $0.field.x + 0.45 * gap.x, y: $0.field.y + 0.30 * gap.y) }
    let second = b.map { CGPoint(x: $0.field.x - 0.30 * gap.x, y: $0.field.y - 0.45 * gap.y) }
    var pair = Result(a: first, b: second, originalA: a?.field, originalB: b?.field, offset: shift)
    // The relative map slightly overshoots horizontally and compresses
    // vertically across repeated calibrations. Correct the two scales in
    // camera coordinates. A change in seating also affects vertical scale.
    if let ray = pair.fused {
      let center = (left.centerY + right.centerY) / 2
      pair.offset.x -= 0.015 * (ray.x + shift.x)
      pair.offset.y += (ray.y + shift.y - center) * min(0.1, max(-0.1, 0.025 + r.y / 500))
    }
    return pair
  }
}
