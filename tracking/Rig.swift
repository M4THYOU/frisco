import CoreVideo
import Foundation

struct Rig: Codable {
  var optics: Optics?
  // Positive means a later reported timestamp for the same optical event.
  var delay: [Double]?
  static func load(_ root: URL, size: CGSize, rotated: Bool) -> Rig {
    let file = root.appendingPathComponent("rig.json")
    guard let data = try? Data(contentsOf: file),
      var rig = try? JSONDecoder().decode(Rig.self, from: data)
    else { return Rig() }
    if let o = rig.optics,
      o.size != size || rotated != o.rotated || o.widthMM <= 0 || o.heightMM <= 0 || o.lens.fx <= 0
        || o.lens.fy <= 0 || abs(o.widthMM / o.heightMM - Double(size.width / size.height)) > 0.03
    {
      rig.optics = nil
    }
    if let lag = rig.delay,
      lag.count != 3 || lag.contains(where: { abs($0) > 0.12 }) || lag.last != 0
    {
      rig.delay = nil
    }
    return rig
  }
  func stamp(_ f: Frame) -> Frame {
    guard let delay else { return f }
    return Frame(
      camera: f.camera, id: f.id, time: f.time - delay[f.camera - 1], arrival: f.arrival,
      rotated: f.rotated, rawTime: f.time)
  }
}
