// Accept one rasterized page on stdin. No paths, URLs, or PDF parsing here.
import Foundation
import ImageIO
import Vision

struct Line: Encodable {
    let text: String
    let x, y, width, height: CGFloat
}

func readPage() throws -> [Line] {
    let limit = 12_000_000
    var png = Data()
    while let part = try FileHandle.standardInput.read(upToCount: 65_536), !part.isEmpty {
        guard png.count + part.count <= limit else { exit(2) }
        png.append(part)
    }
    guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let source = CGImageSourceCreateWithData(png as CFData, nil),
          CGImageSourceGetCount(source) == 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = properties[kCGImagePropertyPixelWidth] as? Int, w > 0,
          let h = properties[kCGImagePropertyPixelHeight] as? Int, h > 0,
          w <= 8_000_000 / h,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { exit(2) }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).prefix(1500).compactMap { observation in
        guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
        let box = observation.boundingBox
        // Vision uses a lower-left origin. CSS starts at top-left.
        return Line(text: String(candidate.string.prefix(1024)), x: box.minX, y: 1 - box.maxY,
                    width: box.width, height: box.height)
    }
}

do {
    FileHandle.standardOutput.write(try JSONEncoder().encode(readPage()))
} catch {
    exit(1)
}
