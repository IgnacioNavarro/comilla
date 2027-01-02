import CoreVideo
import Foundation
import Vision

/// One normalized mouth crop for lip reading.
nonisolated struct MouthFrame: Sendable {
    /// Presentation time of the source frame, in seconds.
    let time: Double
    /// Square row-major grayscale bytes (full range). The mouth is centered, upright and unmirrored.
    let pixels: Data
    /// Inner lip gap divided by mouth width. Use it to gate movement, not as a model input.
    let openness: Double

    static let side = 88
    /// Learning a face needs a small border, so that it can shift the picture.
    static let learningSide = 96

    var image: CGImage? {
        let side = Int(Double(pixels.count).squareRoot())
        guard let source = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: [], provider: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

/// Finds the face in a frame with Apple Vision and cuts a normalized mouth crop.
///
/// The crop follows the auto_avsr preprocessing (`video_process.py`): a similarity transform maps
/// the eyes and the mouth onto the 20-words mean face (eyes 54.3 px apart, mouth 63.9 px below
/// their midpoint), then a square patch is cut around the mouth. Rotation and scale come from
/// landmarks averaged over a short trailing window, so talking and landmark noise do not shake the
/// crop. Translation follows the current frame, as in the reference.
///
/// Not thread-safe. Use one instance per frame stream, from one queue at a time.
nonisolated final class MouthTracker {
    /// Reference points in the 256x256 mean face: image-left eye, image-right eye, mouth center.
    private static let reference: [SIMD2<Double>] = [
        [102.07394306, 94.27230352],
        [156.36130542, 93.57815605],
        [129.31337323, 157.82299635],
    ]
    /// Trailing smoothing window. auto_avsr uses ±6 frames at 25 fps (0.24 s each side).
    private static let window = 0.24
    /// A longer gap between frames starts a new track.
    private static let maxGap = 0.5

    private let side: Int
    private let request: VNDetectFaceLandmarksRequest
    private var history: [(time: Double, points: [SIMD2<Double>])] = []

    init(side: Int = MouthFrame.side) {
        self.side = side
        request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
    }

    /// Returns the mouth crop for one frame, or nil when no usable face is visible.
    /// Supported formats: 420f, 420v and 32BGRA.
    func frame(_ pixelBuffer: CVPixelBuffer, time: Double) -> MouthFrame? {
        guard let face = detect(pixelBuffer) else {
            history.removeAll()
            return nil
        }

        if let last = history.last, time <= last.time || time - last.time > Self.maxGap {
            history.removeAll()
        }
        history.append((time, face.anchors))
        history.removeAll { time - $0.time > Self.window }

        // Average the anchors over the window, then move them onto the current frame (as auto_avsr does).
        var smoothed = [SIMD2<Double>](repeating: .zero, count: 3)
        for entry in history {
            for i in 0..<3 { smoothed[i] += entry.points[i] }
        }
        let count = Double(history.count)
        let shift = mean(face.anchors) - mean(smoothed) / count
        smoothed = smoothed.map { $0 / count + shift }

        let transform = Similarity(from: smoothed, to: Self.reference)
        let center = transform.apply(smoothed[2])
        guard let pixels = crop(pixelBuffer, center: center, transform: transform) else { return nil }

        let inner = face.innerLips.map { transform.apply($0) }
        let outer = face.outerLips.map { transform.apply($0) }
        let width = extent(outer.map(\.x))
        guard width > 0 else { return nil }
        let openness = extent(inner.map(\.y)) / width

        return MouthFrame(time: time, pixels: pixels, openness: openness)
    }

    // MARK: - Landmarks

    private struct Face {
        /// Image-left eye, image-right eye, mouth center. Top-left origin, pixels.
        var anchors: [SIMD2<Double>]
        var innerLips: [SIMD2<Double>]
        var outerLips: [SIMD2<Double>]
    }

    private func detect(_ pixelBuffer: CVPixelBuffer) -> Face? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        do { try handler.perform([request]) } catch { return nil }

        guard request.results?.count == 1, let observation = request.results?.first,
              let landmarks = observation.landmarks,
              let eyeA = landmarks.leftEye, let eyeB = landmarks.rightEye,
              let outer = landmarks.outerLips, let inner = landmarks.innerLips
        else { return nil }

        let size = CGSize(width: width, height: height)
        func points(_ region: VNFaceLandmarkRegion2D) -> [SIMD2<Double>] {
            region.pointsInImage(imageSize: size).map { [Double($0.x), Double(height) - Double($0.y)] }
        }
        let outerPoints = points(outer), innerPoints = points(inner)
        guard outerPoints.count >= 2, innerPoints.count >= 2 else { return nil }

        var left = mean(points(eyeA)), right = mean(points(eyeB))
        let mouth = mean(outerPoints + innerPoints)
        // Order the eyes so that the mouth lies below the eye line in an upright, unmirrored face.
        let cross = (right - left).x * (mouth - left).y - (right - left).y * (mouth - left).x
        if cross < 0 { swap(&left, &right) }

        let inImage = mouth.x >= 0 && mouth.y >= 0 && mouth.x <= Double(width) && mouth.y <= Double(height)
        guard inImage, simd_length(right - left) >= 1 else { return nil }
        return Face(anchors: [left, right, mouth], innerLips: innerPoints, outerLips: outerPoints)
    }

    // MARK: - Crop

    /// Samples the patch around `center` (reference coordinates) with bilinear filtering.
    /// Pixels outside the frame are black, as with cv2.BORDER_CONSTANT.
    private func crop(_ pixelBuffer: CVPixelBuffer, center: SIMD2<Double>, transform: Similarity) -> Data? {
        guard let luma = Luma(pixelBuffer) else { return nil }
        defer { luma.unlock() }

        let origin = center - Double(side) / 2
        var data = Data(count: side * side)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt8.self)
            for row in 0..<side {
                for column in 0..<side {
                    // Vision coordinates put pixel centers at +0.5.
                    let source = transform.invert(origin + [Double(column) + 0.5, Double(row) + 0.5]) - 0.5
                    out[row * side + column] = luma.sample(source)
                }
            }
        }
        return data
    }
}

// MARK: - Helpers

/// x' = [a -b; b a] x + t, fitted by least squares (no reflection).
private nonisolated struct Similarity {
    var a: Double, b: Double, t: SIMD2<Double>

    init(from source: [SIMD2<Double>], to target: [SIMD2<Double>]) {
        let sourceMean = mean(source), targetMean = mean(target)
        var dot = 0.0, crossSum = 0.0, norm = 0.0
        for (s, d) in zip(source, target) {
            let p = s - sourceMean, q = d - targetMean
            dot += p.x * q.x + p.y * q.y
            crossSum += p.x * q.y - p.y * q.x
            norm += p.x * p.x + p.y * p.y
        }
        a = norm > 0 ? dot / norm : 1
        b = norm > 0 ? crossSum / norm : 0
        t = targetMean - [a * sourceMean.x - b * sourceMean.y, b * sourceMean.x + a * sourceMean.y]
    }

    func apply(_ p: SIMD2<Double>) -> SIMD2<Double> {
        [a * p.x - b * p.y + t.x, b * p.x + a * p.y + t.y]
    }

    func invert(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let q = p - t, scale = a * a + b * b
        return [(a * q.x + b * q.y) / scale, (-b * q.x + a * q.y) / scale]
    }
}

/// Read-only grayscale access to a locked pixel buffer.
private nonisolated struct Luma {
    private enum Format { case fullRangeY, videoRangeY, bgra }

    let buffer: CVPixelBuffer
    private let base: UnsafePointer<UInt8>
    private let stride: Int, width: Int, height: Int
    private let format: Format

    init?(_ buffer: CVPixelBuffer) {
        let format: Format
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: format = .fullRangeY
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: format = .videoRangeY
        case kCVPixelFormatType_32BGRA: format = .bgra
        default: return nil
        }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        let planar = format != .bgra
        let address = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        guard let address else {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            return nil
        }
        self.buffer = buffer
        self.format = format
        base = UnsafePointer(address.assumingMemoryBound(to: UInt8.self))
        stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
    }

    func unlock() { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

    /// Bilinear sample at pixel-index coordinates; 0 outside the frame.
    func sample(_ p: SIMD2<Double>) -> UInt8 {
        let x0 = Int(p.x.rounded(.down)), y0 = Int(p.y.rounded(.down))
        let fx = p.x - Double(x0), fy = p.y - Double(y0)
        let top = value(x0, y0) * (1 - fx) + value(x0 + 1, y0) * fx
        let bottom = value(x0, y0 + 1) * (1 - fx) + value(x0 + 1, y0 + 1) * fx
        return UInt8(min(255, max(0, (top * (1 - fy) + bottom * fy).rounded())))
    }

    private func value(_ x: Int, _ y: Int) -> Double {
        guard x >= 0, y >= 0, x < width, y < height else { return 0 }
        switch format {
        case .fullRangeY:
            return Double(base[y * stride + x])
        case .videoRangeY:
            return (Double(base[y * stride + x]) - 16) * 255 / 219
        case .bgra:
            let pixel = base + y * stride + x * 4
            // Same weights as cv2.COLOR_RGB2GRAY.
            return 0.114 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.299 * Double(pixel[2])
        }
    }
}

private nonisolated func mean(_ points: [SIMD2<Double>]) -> SIMD2<Double> {
    points.isEmpty ? .zero : points.reduce(.zero, +) / Double(points.count)
}

private nonisolated func extent(_ values: [Double]) -> Double {
    guard let low = values.min(), let high = values.max() else { return 0 }
    return high - low
}
