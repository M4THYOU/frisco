import AppKit
import CoreML
import CoreVideo

// Normalized image coordinates with origin at top left.
struct Pupil {
  var center: CGPoint
  var size: CGSize
  var shape: Shape?

  static func locate(_ mask: MLMultiArray, relaxed: Bool = false) -> Pupil? {
    let n = 112
    guard mask.shape.map({ $0.intValue }) == [1, 2, n, n], mask.dataType == .float32 else {
      return nil
    }
    let p = mask.dataPointer.assumingMemoryBound(to: Float.self)
    let row = mask.strides[2].intValue
    let col = mask.strides[3].intValue
    var active = [Bool](repeating: false, count: n * n)
    for y in 0..<n {
      for x in 0..<n { active[y * n + x] = p[y * row + x * col] > 0.55 }
    }
    // Reject isolated mask fragments and elongated eyelid-like regions.
    var largest = 0
    var result: Pupil?
    for i in active.indices where active[i] {
      active[i] = false
      var pixels = [i]
      var head = 0
      var sx = 0
      var sy = 0
      var left = n
      var right = 0
      var top = n
      var bottom = 0
      var strength: Float = 0
      while head < pixels.count {
        let k = pixels[head]
        let x = k % n
        let y = k / n
        head += 1
        sx += x
        sy += y
        left = min(left, x)
        right = max(right, x)
        top = min(top, y)
        bottom = max(bottom, y)
        strength += p[y * row + x * col]
        for j in [k - 1, k + 1, k - n, k + n]
        where j >= 0 && j < n * n && active[j] && abs(j % n - x) <= 1 {
          active[j] = false
          pixels.append(j)
        }
      }
      let count = pixels.count
      let w = right - left + 1
      let h = bottom - top + 1
      guard count > largest, (22...2100).contains(count),
        strength > (relaxed ? 0.68 : 0.73) * Float(count),
        w >= 4, h >= 4, w <= h * (relaxed ? 3 : 2), h <= w * 3, count * 2 >= w * h,
        left > 0, top > 0, right < n - 1, bottom < n - 1
      else { continue }
      // A pupil needs surrounding eye tissue, not just a dark disk.
      let eye = p.advanced(by: mask.strides[1].intValue)
      var support = 0
      let dx = max(3, w / 2)
      let dy = max(3, h / 2)
      for y in max(0, top - dy)...min(n - 1, bottom + dy) {
        for x in max(0, left - dx)...min(n - 1, right + dx) {
          if (x < left || x > right || y < top || y > bottom) && eye[y * row + x * col] > 0.6 {
            support += 1
          }
        }
      }
      guard support * (relaxed ? 4 : 2) >= count else { continue }
      let mx = Double(sx) / Double(count)
      let my = Double(sy) / Double(count)
      var xx = 0.0
      var yy = 0.0
      var xy = 0.0
      for k in pixels {
        let x = Double(k % n) - mx
        let y = Double(k / n) - my
        xx += x * x
        yy += y * y
        xy += x * y
      }
      let m = Double(count)
      let fill = m / Double(w * h)
      let quality = Double(strength) / m * min(1, Double(support) / m) * min(1, fill / 0.75)
      let shape = Shape(xx: xx / m, yy: yy / m, xy: xy / m, confidence: quality)
      largest = count
      result = Pupil(
        center: CGPoint(
          x: (Double(sx) / Double(count) + 0.5) / 112, y: (Double(sy) / Double(count) + 0.5) / 112),
        size: CGSize(width: Double(w) / 112, height: Double(h) / 112), shape: shape)
    }
    return result
  }
}

// Each eye owns a detector. Coordinates are normalized in the upright frame.
// Return nil for an uncertain observation. The feed handles temporal agreement.
protocol PupilDetector {
  func detect(_ frame: CVPixelBuffer, rotated: Bool, anchor: CGPoint?) throws -> Pupil?
}

enum Detectors {
  static func make(_ url: URL?) throws -> any PupilDetector {
    if let url { return try CoreMLDetector(url: url) }
    return ContrastDetector()
  }
}

final class CoreMLDetector: PupilDetector {
  let model: MLModel
  let input: MLMultiArray
  init(url: URL) throws {
    model = try MLModel(contentsOf: url, configuration: MLModelConfiguration())
    guard
      let image = model.modelDescription.inputDescriptionsByName["grey"]?.multiArrayConstraint,
      image.dataType == .float32, image.shape.map({ $0.intValue }) == [1, 1, 224, 224],
      let output = model.modelDescription.outputDescriptionsByName["masks"]?.multiArrayConstraint,
      output.dataType == .float32, output.shape.map({ $0.intValue }) == [1, 2, 112, 112]
    else {
      throw CocoaError(.coderReadCorrupt)
    }
    input = try MLMultiArray(shape: [1, 1, 224, 224], dataType: .float32)
  }
  func detect(_ frame: CVPixelBuffer, rotated: Bool, anchor: CGPoint? = nil) throws -> Pupil? {
    if let a = anchor {
      // Square crop in sensor pixels preserves pupil geometry.
      let roi = CGRect(
        x: min(0.40, max(0, a.x - 0.30)), y: min(0.20, max(0, a.y - 0.40)), width: 0.60,
        height: 0.80)
      if let p = try infer(frame, rotated, roi, normalize: true) { return p }
    }
    return try infer(frame, rotated, CGRect(x: 0, y: 0, width: 1, height: 1), normalize: false)
  }
  private func infer(_ frame: CVPixelBuffer, _ rotated: Bool, _ roi: CGRect, normalize: Bool) throws
    -> Pupil?
  {
    guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
    else { throw CocoaError(.coderReadCorrupt) }
    do {
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      guard let src = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else {
        return nil
      }
      let stride = CVPixelBufferGetBytesPerRow(frame)
      let width = CVPixelBufferGetWidth(frame)
      let height = CVPixelBufferGetHeight(frame)
      let dst = input.dataPointer.assumingMemoryBound(to: Float.self)
      let x0 = Int(roi.minX * CGFloat(width))
      let y0 = Int(roi.minY * CGFloat(height))
      let w = Int(roi.width * CGFloat(width))
      let h = Int(roi.height * CGFloat(height))
      var histogram = [Int](repeating: 0, count: 256)
      for y in 0..<224 {
        let v = y0 + (2 * y + 1) * h / 448
        let row = (rotated ? height - 1 - v : v) * stride
        for x in 0..<224 {
          let u = x0 + (2 * x + 1) * w / 448
          let value = src[row + (rotated ? width - 1 - u : u) * 4 + 1]
          histogram[Int(value)] += 1
          dst[y * 224 + x] = Float(value) / 255
        }
      }
      if normalize {
        func quantile(_ threshold: Int) -> Float {
          var total = 0
          for i in 0..<256 {
            total += histogram[i]
            if total >= threshold { return Float(i) / 255 }
          }
          return 1
        }
        let low = quantile(500)
        let high = quantile(47500)
        guard high - low > 0.11 else { return nil }
        for i in 0..<(224 * 224) {
          dst[i] = max(0, min(1, 0.06 + (dst[i] - low) * 0.76 / (high - low)))
        }
      }
    }
    let request = try MLDictionaryFeatureProvider(dictionary: ["grey": input])
    guard
      let masks = try model.prediction(from: request).featureValue(for: "masks")?.multiArrayValue
    else { throw CocoaError(.coderReadCorrupt) }
    guard var pupil = Pupil.locate(masks, relaxed: true) else { return nil }
    // Reject black, featureless objects without a corneal reflection.
    let luma = input.dataPointer.assumingMemoryBound(to: Float.self)
    let cx = Int(pupil.center.x * 224)
    let cy = Int(pupil.center.y * 224)
    let radius = Int(max(pupil.size.width, pupil.size.height) * 112) + 8
    var peak: Float = 0
    for y in max(0, cy - radius)...min(223, cy + radius) {
      for x in max(0, cx - radius)...min(223, cx + radius) { peak = max(peak, luma[y * 224 + x]) }
    }
    guard peak > 0.72 || (peak > 0.45 && (pupil.shape?.confidence ?? 0) > 0.6) else {
      return nil
    }
    pupil.shape = pupil.shape?.scaled(
      x: Double(CVPixelBufferGetWidth(frame)) * Double(roi.width) / 112,
      y: Double(CVPixelBufferGetHeight(frame)) * Double(roi.height) / 112, peak: Double(peak))
    pupil.center.x = roi.minX + roi.width * pupil.center.x
    pupil.center.y = roi.minY + roi.height * pupil.center.y
    pupil.size.width *= roi.width
    pupil.size.height *= roi.height
    return pupil
  }
}

// Independent dark-pupil detector. No model, network, or saved calibration required.
// Work in upright sensor coordinates and reject cropped or eyelid-shaped components.
struct ContrastDetector: PupilDetector {
  func detect(_ frame: CVPixelBuffer, rotated: Bool, anchor: CGPoint?) throws -> Pupil? {
    guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
    else { throw CocoaError(.coderReadCorrupt) }
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    guard let src = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else {
      return nil
    }
    let w = CVPixelBufferGetWidth(frame)
    let h = CVPixelBufferGetHeight(frame)
    let stride = CVPixelBufferGetBytesPerRow(frame)
    let cols = w / 4
    let rows = h / 4
    var values = [Int](repeating: 0, count: cols * rows)
    var histogram = [Int](repeating: 0, count: 256)
    for y in 0..<rows {
      let row = (rotated ? h - 3 - y * 4 : y * 4 + 2) * stride
      for x in 0..<cols {
        let i = row + (rotated ? w - 3 - x * 4 : x * 4 + 2) * 4 + 1
        let v =
          (Int(src[i]) + Int(src[i + 4]) + Int(src[i + stride]) + Int(src[i + stride + 4])) / 4
        values[y * cols + x] = v
        histogram[v] += 1
      }
    }
    func percentile(_ count: Int) -> Int {
      var total = 0
      for i in histogram.indices {
        total += histogram[i]
        if total >= count { return i }
      }
      return 255
    }
    let dark = percentile(20)
    let contrast = percentile(values.count / 2) - dark
    guard contrast >= 30 else { return nil }
    let limit = dark + min(30, contrast / 3)
    var pending = values.map { $0 < limit }
    var best: Pupil?
    var quality = 0.0
    for seed in pending.indices where pending[seed] {
      var queue = [seed]
      var head = 0
      pending[seed] = false
      var left = cols
      var right = 0
      var top = rows
      var bottom = 0
      var sx = 0
      var sy = 0
      var xx = 0
      var yy = 0
      var xy = 0
      while head < queue.count {
        let k = queue[head]
        let x = k % cols
        let y = k / cols
        head += 1
        left = min(left, x)
        right = max(right, x)
        top = min(top, y)
        bottom = max(bottom, y)
        sx += x
        sy += y
        xx += x * x
        yy += y * y
        xy += x * y
        for j in [k - 1, k + 1, k - cols, k + cols]
        where pending.indices.contains(j)
          && pending[j] && abs(j % cols - x) <= 1
        {
          pending[j] = false
          queue.append(j)
        }
      }
      let width = right - left + 1
      let height = bottom - top + 1
      guard (25...2400).contains(head), width <= 2 * height, height <= 2 * width,
        left > 1, right < cols - 2, top > 1, bottom < rows - 2
      else { continue }
      let n = Double(head)
      let fill = n / Double(width * height)
      guard fill > 0.52 && fill < 0.95 else { continue }
      let mx = Double(sx) / n
      let my = Double(sy) / n
      let center = CGPoint(x: (mx + 0.5) / Double(cols), y: (my + 0.5) / Double(rows))
      let score =
        sqrt(n) * fill / (1 + 5 * (anchor.map { hypot(center.x - $0.x, center.y - $0.y) } ?? 0))
      guard score > quality else { continue }
      quality = score
      best = Pupil(
        center: center,
        size: CGSize(width: Double(width) / Double(cols), height: Double(height) / Double(rows)),
        shape: Shape(
          xx: 16 * (Double(xx) / n - mx * mx), yy: 16 * (Double(yy) / n - my * my),
          xy: 16 * (Double(xy) / n - mx * my), confidence: fill))
    }
    return best
  }
}
