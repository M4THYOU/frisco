import Foundation

/// Display-space filter. Inputs are one synchronized triple after calibration.
/// Pass the same per-eye screen positions that are exported in GazeSample.
struct TemporalGaze {
  private var last:
    (
      time: Double, pose: Projection, ray: CGPoint, measured: CGPoint,
      point: CGPoint, gap: CGPoint?, priorMeasurement: CGPoint
    )?
  private var paired: (time: Double, left: CGPoint, right: CGPoint)?
  private var speed = 0.0
  private var lastSingle: Double?

  mutating func update(
    time t: Double, pose h: Projection, skew: Double, size: CGSize,
    raw: CGPoint, left: CGPoint?, right: CGPoint?, relativeWeight: Double = 0
  ) -> CGPoint {
    let aspect = size.height / size.width
    func delta(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
      CGPoint(x: a.x - b.x, y: a.y - b.y)
    }
    func add(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
      CGPoint(x: a.x + k * b.x, y: a.y + k * b.y)
    }
    func norm(_ a: CGPoint) -> Double { hypot(a.x, a.y * aspect) }
    func low(_ ratio: Double) -> Double {
      let q = ratio * ratio
      return 1 / (1 + q * q)
    }
    let gap = left.flatMap { l in right.map { delta($0, l) } }
    let dt = t - (last?.time ?? t)
    if dt <= 0 || dt >= 0.135 {
      last = nil
      paired = nil
      speed = 0
      lastSingle = nil
    }
    if let left, let right {
      // Keep each eye's actual offset to the fused measurement. The fit
      // can slightly favor one eye, and projection need not be linear.
      func offset(from p: CGPoint) -> CGPoint {
        let d = delta(raw, p)
        let k = min(1, 0.125 / max(1e-9, norm(d)))
        return add(.zero, d, k)
      }
      paired = (t, offset(from: left), offset(from: right))
    } else {
      lastSingle = t
    }
    let image = h.camera(raw)
    var measured = raw
    var point = raw
    if let prev = last {
      let corners = [
        CGPoint(x: 0.1, y: 0.15), CGPoint(x: 0.9, y: 0.15),
        CGPoint(x: 0.1, y: 0.85), CGPoint(x: 0.9, y: 0.85),
      ]
      let travel =
        corners.reduce(0.0) { total, c in
          let shift = delta(h.camera(c), prev.pose.camera(c))
          return total + hypot(shift.x, shift.y * 0.75)
        } / 4
      speed = max(speed * (1 - dt / 0.18), min(2, travel / dt))
      let motion = speed / (speed + 0.55)

      let flow = delta(image, prev.pose.camera(raw))
      // A pose jump without matching eye motion may be a false lock.
      // Limit the timing correction in that case. Use camera aspect here.
      let eye = delta(image, prev.ray)
      let rayMotion = hypot(eye.x, eye.y * 0.75)
      let sceneMotion = hypot(flow.x, flow.y * 0.75)
      let trust = low(sceneMotion / (0.025 + 2 * rayMotion))
      let shift = CGPoint(x: flow.x * (0.014 + skew) / dt, y: flow.y * (0.018 + skew) / dt)
      let k = min(1, 0.10 / max(1e-9, hypot(shift.x, shift.y)))
      if let aligned = h.screen(add(image, shift, -k * trust)), aligned.x.isFinite,
        aligned.y.isFinite
      {
        measured = aligned
      }
      if gap == nil, let paired {
        // Preserve the last binocular offset across a blink or brief head
        // turn. Only the offset is held. The remaining eye still moves.
        // Release it over the next half second if the other eye stays lost.
        let hold = 0.25, release = 0.5
        let fade = max(0, 1 - max(0, t - paired.time - hold) / release)
        measured = add(measured, left == nil ? paired.right : paired.left, fade)
      }

      // Fast, conjugate eye movement passes through as an increment. The
      // absolute position update still converges for slow drifts and pursuit.
      let change = delta(measured, prev.measured)
      var discord = 1.0 / 12
      if let gap, let old = prev.gap { discord = min(discord, norm(delta(gap, old))) }
      let gate = 0.006 + 0.070 * motion + 0.25 * discord
      let step = norm(change)
      let predicted = add(prev.point, change, 1 - low(step / gate))
      let innovation = norm(delta(measured, prev.point))
      // At rest, two steps in the same direction indicate pursuit. Opposing
      // steps cancel, and a head turn reduces trust in the longer interval.
      let span = norm(delta(measured, prev.priorMeasurement)) * low(motion / 0.08)
      let quiet = low(max(step, span) / (0.008 + travel))
      // During a large turn, both the monitor center and the eye ray can
      // move far outside the calibrated field. Reduce the position update
      // there. A glance at the edge of a centered screen keeps its normal
      // response, as do the fast conjugate increments above.
      let center = h.camera(CGPoint(x: 0.5, y: 0.5))
      func offAxis(_ p: CGPoint) -> Double { hypot(p.x - 0.5, (p.y - 0.5) * 0.75) }
      let peripheral = 1 - low(min(offAxis(image), offAxis(center)) / 0.35)
      // Avoid delaying a correction when the pair switches to the relative
      // map after a refit. Bound smoothing even in a sustained turn.
      let turnGain = 1 + 3 * peripheral * (1 - relativeWeight)
      let tau = min(
        1.5, (0.060 + 1.3 * motion * turnGain) * low(innovation / (0.015 + 0.075 * motion)) * quiet)
      var fraction = dt / (dt + tau)
      // When the second eye returns and both agree, shed a stale
      // monocular offset promptly. Fade that extra confidence over time.
      if let gap, let lastSingle {
        let recovery = exp(-(t - lastSingle) / 0.25) * low(norm(gap) / 0.03)
        fraction += (1 - fraction) * recovery
      }
      let next = add(predicted, delta(measured, predicted), fraction)
      // Dampen the current update only. A stable next pose restores the
      // full update without inventing points when the screen is missing.
      let gain = 1 - (1 - trust) * 0.150 / (0.150 + dt)
      point = add(prev.point, delta(next, prev.point), gain)
    }
    last = (t, h, image, measured, point, gap, last?.measured ?? measured)
    return point
  }
}
