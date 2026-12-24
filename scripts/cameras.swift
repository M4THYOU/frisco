import AVFoundation
import Foundation

// Discover hardware without starting video. Save explicit assignments only.
let defaults = UserDefaults(suiteName: "com.github.m4thyou.frisco.cameras")!
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}
let devices = AVCaptureDevice.DiscoverySession(
  deviceTypes: [.external], mediaType: .video, position: .unspecified
).devices
let args = Array(CommandLine.arguments.dropFirst())
let ids = devices.map { $0.uniqueID.lowercased() }
switch args.first {
case nil:
  for (index, device) in devices.enumerated() {
    print(ids[index], device.localizedName)
  }
  if devices.isEmpty { print("No external video devices found.") }
  for camera in 1...3 {
    let port = 5 - camera
    let id = defaults.string(forKey: "camera.\(camera)") ?? "0x11\(port)00000c456366"
    let rotated = defaults.object(forKey: "rotate180.port.\(port)") as? Bool ?? (camera == 1)
    print(
      "Camera \(camera)", id, ids.contains(id) ? "connected" : "missing", rotated ? "180°" : "0°")
  }
case "assign":
  let order = args.dropFirst().map { $0.lowercased() }
  guard order.count == 3, Set(order).count == 3, order.allSatisfy(ids.contains)
  else { fail("Pass three distinct connected IDs in order: eye 1, eye 2, outward.") }
  for (index, id) in order.enumerated() { defaults.set(id, forKey: "camera.\(index+1)") }
case "rotate":
  guard args.count == 3, let camera = Int(args[1]), (1...3).contains(camera),
    ["0", "180"].contains(args[2])
  else { fail("Use rotate CAMERA_NUMBER 0|180") }
  defaults.set(args[2] == "180", forKey: "rotate180.port.\(5-camera)")
default: fail("Use no arguments, assign EYE1 EYE2 OUTWARD, or rotate CAMERA_NUMBER 0|180")
}
if !args.isEmpty {
  guard defaults.synchronize() else { fail("Could not save camera preferences.") }
  print("Saved. Reopen Frisco to use the new settings.")
}
