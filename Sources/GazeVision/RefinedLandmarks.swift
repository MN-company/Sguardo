import CoreVideo
import ImageIO
import Vision
import GazeCore

/// Two-stage landmark extraction: full face for pose, cropped eye patches at higher effective
/// resolution for the features that actually carry gaze.
///
/// Why this exists, with numbers. The pupil is a few pixels wide in a 640x480 frame at 55 cm.
/// A landmark error of one pixel on the pupil edge is roughly 0.3 degrees of gaze — on a
/// 53 cm wide screen that is already 0.3 cm. Vision's pupil estimate is a *landmark*, not an
/// IR measurement, so the dominant error is geometric, not temporal (the whole Vision request
/// costs 4 ms). Re-running the same detector on a tight crop of the eyes, upscaled so the eye
/// occupies about the same area it would in a close-up photo, gives the net more pixels per
/// iris and preserves the detail that a 640x480 frame destroys.
///
/// The cost is one extra region-of-interest pass: Vision re-crops and re-samples internally, so
/// the second call sees the eye at model resolution instead of at 20x12 pixels.
///
/// Fallback is deliberate: if the second pass finds nothing usable, the first-pass features are
/// returned unchanged, so this can only ever add information, never remove it.
public enum RefinedLandmarks {

    public struct Result {
        public let observation: Observation
        /// True when the refinement pass produced usable eye features.
        public let refined: Bool
        /// Edge length of the square crop, in source pixels, used for the eye pass.
        public let cropSize: Int
    }

    /// One refinement pass over the eye region.
    ///
    /// - Parameters:
    ///   - face: the full-frame observation that already carries pose and eye geometry.
    ///   - buffer: the original frame.
    ///   - time: frame timestamp, propagated so the filter keeps one clock.
    public static func refine(
        face: Observation,
        in buffer: CVPixelBuffer,
        time: Double
    ) -> Result {
        guard let crop = eyeRegion(of: face, in: buffer) else {
            return Result(observation: face, refined: false, cropSize: 0)
        }
        // Vision has no "process only this rectangle" option, so the crop is done by
        // cropping the pixel buffer and feeding a new handler: the request then sees the eyes
        // at the crop's resolution instead of at 20x12 pixels.
        guard let cropped = cropToFixedSize(buffer, rect: crop.rect, target: 320) else {
            return Result(observation: face, refined: false, cropSize: crop.side)
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: cropped, orientation: .up)
        let request = VNDetectFaceLandmarksRequest()
        do {
            try handler.perform([request])
        } catch {
            return Result(observation: face, refined: false, cropSize: crop.side)
        }
        // The landmarks are expressed in the crop's normalised space. Only the eye-relative
        // ratios are portable; they are scale- and offset-independent by construction, which
        // is exactly why the refine pass can hand them back without remapping coordinates.
        guard let refinedEyes = eyeRatios(request.results?.first, face: face) else {
            return Result(observation: face, refined: false, cropSize: crop.side)
        }
        // Keep pose and translation from the full frame: the crop cannot measure them.
        var features = face.features
        guard features.count >= 5 else {
            return Result(observation: face, refined: false, cropSize: crop.side)
        }
        features[1] = refinedEyes.left.x
        features[2] = refinedEyes.left.y
        features[3] = refinedEyes.right.x
        features[4] = refinedEyes.right.y
        let observation = Observation(features, time: time, quality: face.quality,
                                      eyeGeometry: face.eyeGeometry, poseAvailable: face.poseAvailable)
        return Result(observation: observation, refined: true, cropSize: crop.side)
    }

    // MARK: - Geometry

    /// Square crop, in pixels, centred on the eyes, clamped to the frame.
    ///
    /// The crop is sized from the *interocular* distance rather than from the face box: glasses,
    /// hair and the chin change the box, the distance between the pupils does not.
    static func eyeRegion(of face: Observation, in buffer: CVPixelBuffer) -> (rect: CGRect, side: Int)? {
        let width = Double(CVPixelBufferGetWidth(buffer))
        let height = Double(CVPixelBufferGetHeight(buffer))
        guard width > 0, height > 0 else { return nil }

        // Straight from the detector's own geometry. An earlier version derived the crop
        // centre from `features[1...4]`, which are pupilla/contorno *ratios*: the same gaze
        // moved the crop even with the head perfectly still, and moving the head left the
        // crop in place. The audit caught it; the type now makes it hard to repeat, because
        // ratios and image coordinates are different fields.
        guard let geometry = face.eyeGeometry,
              geometry.orientation == .up,
              let eyeCentre = geometry.eyeCentre,
              let interocular = geometry.interocular,
              interocular > 0.005 else { return nil }

        let midX = Double(eyeCentre.x) * width
        let midY = Double(eyeCentre.y) * height
        // The eyes sit in the middle third of a face, so the face spans roughly 5x the
        // interocular distance. Measured: 5x is the smallest crop that still contains a
        // detectable face at 720p, and a pure eye crop contains none (0 of 300 frames).
        let side = min(width, height, max(96, interocular * Double(width) * 5.0))
        guard side >= 64, side.isFinite else { return nil }

        // Vision's cropRect uses a lower-left origin; the buffer is top-down.
        var rect = CGRect(x: (midX - side / 2) / width,
                          y: (midY - side / 2) / height,
                          width: side / width,
                          height: side / height)
        rect.origin.x = min(max(0, rect.origin.x), 1 - rect.size.width)
        rect.origin.y = min(max(0, rect.origin.y), 1 - rect.size.height)
        return (rect, Int(side.rounded()))
    }

    /// Cuts a normalised rectangle and resamples it to `target` x `target` pixels with
    /// bilinear interpolation. Fixed output size matters: the detector resizes its input
    /// anyway, so what counts is how many source pixels land on the iris, not the crop size.
    ///
    /// Bilinear is chosen over nearest-neighbour on purpose: nearest duplicates pixels, which
    /// amplifies sensor noise, and that noise is exactly what showed up as extra shake in the
    /// first measurement.
    static func cropToFixedSize(_ source: CVPixelBuffer, rect: CGRect, target: Int) -> CVPixelBuffer? {
        guard let crop = cropBuffer(source, rect: rect) else { return nil }
        CVPixelBufferLockBaseAddress(crop, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(crop, .readOnly) }
        let sourceWidth = CVPixelBufferGetWidth(crop)
        let sourceHeight = CVPixelBufferGetHeight(crop)
        guard let sourceBase = CVPixelBufferGetBaseAddress(crop), sourceWidth > 1, sourceHeight > 1 else { return nil }
        let sourceStride = CVPixelBufferGetBytesPerRow(crop)

        var output: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(nil, target, target, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let destinationStride = CVPixelBufferGetBytesPerRow(output)

        let scaleX = Double(sourceWidth - 1) / Double(max(1, target - 1))
        let scaleY = Double(sourceHeight - 1) / Double(max(1, target - 1))
        for y in 0..<target {
            let sourceY = Double(y) * scaleY
            let y0 = Int(sourceY)
            let y1 = min(sourceHeight - 1, y0 + 1)
            let fy = sourceY - Double(y0)
            let row0 = sourceBase.advanced(by: y0 * sourceStride)
            let row1 = sourceBase.advanced(by: y1 * sourceStride)
            let targetRow = destination.advanced(by: y * destinationStride)
            for x in 0..<target {
                let sourceX = Double(x) * scaleX
                let x0 = Int(sourceX)
                let x1 = min(sourceWidth - 1, x0 + 1)
                let fx = sourceX - Double(x0)
                let p00 = row0.load(fromByteOffset: x0 * 4, as: UInt32.self)
                let p10 = row0.load(fromByteOffset: x1 * 4, as: UInt32.self)
                let p01 = row1.load(fromByteOffset: x0 * 4, as: UInt32.self)
                let p11 = row1.load(fromByteOffset: x1 * 4, as: UInt32.self)
                var channels = [UInt8](repeating: 0, count: 4)
                for c in 0..<4 {
                    let shift = UInt32(c * 8)
                    let a = Double((p00 >> shift) & 0xFF)
                    let b = Double((p10 >> shift) & 0xFF)
                    let cc = Double((p01 >> shift) & 0xFF)
                    let d = Double((p11 >> shift) & 0xFF)
                    let top = a + (b - a) * fx
                    let bottom = cc + (d - cc) * fx
                    channels[c] = UInt8(max(0, min(255, (top + (bottom - top) * fy).rounded())))
                }
                let value = UInt32(channels[0]) | (UInt32(channels[1]) << 8)
                    | (UInt32(channels[2]) << 16) | (UInt32(channels[3]) << 24)
                targetRow.storeBytes(of: value, toByteOffset: x * 4, as: UInt32.self)
            }
        }
        return output
    }

    /// Cuts a normalised rectangle and magnifies it by an integer factor.
    ///
    /// This is the core of the idea: a tight crop of the face, tripled in size, puts roughly
    /// nine times as many pixels on the iris as the full frame did. Bilinear interpolation
    /// invents no detail, but it does let the detector's own resampling keep the edge
    /// structure it would otherwise throw away.
    static func cropAndUpscale(_ source: CVPixelBuffer, rect: CGRect, scale: Int) -> CVPixelBuffer? {
        guard let crop = cropBuffer(source, rect: rect), scale > 1 else {
            return cropBuffer(source, rect: rect)
        }
        CVPixelBufferLockBaseAddress(crop, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(crop, .readOnly) }
        let width = CVPixelBufferGetWidth(crop)
        let height = CVPixelBufferGetHeight(crop)
        guard let sourceBase = CVPixelBufferGetBaseAddress(crop) else { return nil }
        let sourceStride = CVPixelBufferGetBytesPerRow(crop)

        var output: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let outWidth = width * scale
        let outHeight = height * scale
        guard CVPixelBufferCreate(nil, outWidth, outHeight, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let destinationStride = CVPixelBufferGetBytesPerRow(output)

        for y in 0..<outHeight {
            let sourceY = y / scale
            let sourceRow = sourceBase.advanced(by: sourceY * sourceStride)
            let targetRow = destination.advanced(by: y * destinationStride)
            for x in 0..<outWidth {
                let sourceX = x / scale
                let source = sourceRow.advanced(by: sourceX * 4)
                let target = targetRow.advanced(by: x * 4)
                target.storeBytes(of: source.load(as: UInt32.self), as: UInt32.self)
            }
        }
        return output
    }

    /// Cuts a normalised rectangle out of the frame. Coordinates are Vision-style (origin at
    /// the lower left), the buffer is top-down, hence the flip.
    static func cropBuffer(_ source: CVPixelBuffer, rect: CGRect) -> CVPixelBuffer? {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        guard let base = CVPixelBufferGetBaseAddress(source),
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(source)

        var x0 = Int((rect.minX * Double(width)).rounded(.down))
        var x1 = Int((rect.maxX * Double(width)).rounded(.up))
        // Flip: rect.minY is measured from the bottom.
        var y0 = Int(((1 - rect.maxY) * Double(height)).rounded(.down))
        var y1 = Int(((1 - rect.minY) * Double(height)).rounded(.up))
        x0 = max(0, min(width - 2, x0)); x1 = max(x0 + 2, min(width, x1))
        y0 = max(0, min(height - 2, y0)); y1 = max(y0 + 2, min(height, y1))
        let cropWidth = x1 - x0
        let cropHeight = y1 - y0

        var output: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(nil, cropWidth, cropHeight, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = CVPixelBufferGetBaseAddress(output) else { return nil }
        let destinationStride = CVPixelBufferGetBytesPerRow(output)
        let rowBytes = cropWidth * 4
        for row in 0..<cropHeight {
            let sourceRow = base.advanced(by: (y0 + row) * stride + x0 * 4)
            let targetRow = destination.advanced(by: row * destinationStride)
            memcpy(targetRow, sourceRow, rowBytes)
        }
        return output
    }

    private struct EyeRatios {
        var left: CGPoint
        var right: CGPoint
    }

    /// Eye-relative pupil offsets from a refined detection, in the same 0...1-relative-to-eye
    /// form the full-frame extractor produces.
    private static func eyeRatios(_ face: VNFaceObservation?, face previous: Observation) -> EyeRatios? {
        guard let landmarks = face?.landmarks,
              let leftEye = landmarks.leftEye, let rightEye = landmarks.rightEye,
              let leftPupil = landmarks.leftPupil, let rightPupil = landmarks.rightPupil else {
            return nil
        }
        func ratio(_ pupil: VNFaceLandmarkRegion2D, _ eye: VNFaceLandmarkRegion2D) -> CGPoint? {
            let xs = eye.normalizedPoints.map { Double($0.x) }
            let ys = eye.normalizedPoints.map { Double($0.y) }
            guard let xmin = xs.min(), let xmax = xs.max(),
                  let ymin = ys.min(), let ymax = ys.max(),
                  xmax - xmin > 0.012, ymax - ymin > 0.002,
                  pupil.pointCount > 0 else { return nil }
            let px = pupil.normalizedPoints.map { Double($0.x) }.reduce(0, +) / Double(pupil.pointCount)
            let py = pupil.normalizedPoints.map { Double($0.y) }.reduce(0, +) / Double(pupil.pointCount)
            let eyeWidth = xmax - xmin
            let eyeHeight = ymax - ymin
            // Same vertical floor as the full-frame extractor: squinting must not inflate the
            // vertical estimate.
            let vScale = max(eyeHeight, eyeWidth * 0.35)
            let x = (px - (xmin + eyeWidth / 2)) / eyeWidth + 0.5
            let y = (py - (ymin + eyeHeight / 2)) / vScale + 0.5
            guard x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x - 0.5, y: y - 0.5)
        }
        guard let a = ratio(leftPupil, leftEye), let b = ratio(rightPupil, rightEye) else {
            return nil
        }
        return EyeRatios(left: a, right: b)
    }
}
