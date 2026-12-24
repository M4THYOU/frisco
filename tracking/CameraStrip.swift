import AppKit
import CoreImage

final class CameraStrip {
  struct Preview {
    let image: CGImage
    let frame: Frame
    func draw(in rect: CGRect, radius: CGFloat) {
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
      if frame.rotated {
        let flip = NSAffineTransform()
        flip.translateX(by: 2 * rect.midX, yBy: 2 * rect.midY)
        flip.scaleX(by: -1, yBy: -1)
        flip.concat()
      }
      let thumb = NSImage(cgImage: image, size: rect.size)
      thumb.draw(
        in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
      NSGraphicsContext.restoreGraphicsState()
    }
  }
  private let worker = DispatchQueue(label: "bench.thumbnails", qos: .utility)
  private let lock = NSLock()
  private var images = [Preview?](repeating: nil, count: 3)
  private var busy = [false, false, false]
  private var previous = [Double](repeating: -.infinity, count: 3)
  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  func snapshot() -> [Preview?] {
    lock.lock()
    defer { lock.unlock() }
    return images
  }
  private func enqueue(_ frame: Frame, image: @escaping () -> CGImage?) {
    let i = frame.camera - 1
    guard frame.arrival - previous[i] >= 0.065 else { return }
    lock.lock()
    if busy[i] {
      lock.unlock()
      return
    }
    busy[i] = true
    previous[i] = frame.arrival
    lock.unlock()
    worker.async { [self] in
      let preview = autoreleasepool { image().map { Preview(image: $0, frame: frame) } }
      lock.lock()
      images[i] = preview
      busy[i] = false
      lock.unlock()
    }
  }
  func live(_ buffer: CVPixelBuffer, _ frame: Frame) {
    enqueue(frame) { [self] in
      let image = CIImage(cvPixelBuffer: buffer).transformed(
        by: CGAffineTransform(scaleX: 0.625, y: 0.625))
      return context.createCGImage(image, from: image.extent)
    }
  }
}
