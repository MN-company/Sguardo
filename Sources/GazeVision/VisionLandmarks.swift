import CoreVideo
import ImageIO
import Vision
import GazeCore


/// Shared pixel-buffer entry point for the webcam and offline evaluation.
public enum VisionLandmarks {
    /// Opt-in: compute the head pose with the rectangles request before the landmarks pass.
    ///
    /// Off by default. The landmarks request alone never fills `yaw`/`pitch`/`roll` (the Vision
    /// header attributes them to `VNDetectFaceRectanglesRequest`), so every observation so far
    /// carried a placeholder pose. The rectangles pass costs one extra detector per frame; its
    /// effect on latency and on the fit is a real-session measurement that has not been made,
    /// so the switch is explicit and reversible.
    public static let poseFromRectanglesKey = "sguardo.vision.poseFromRectangles"

    /// - Parameter preferLargestFace: when true, several faces are allowed and the largest,
    ///   most confident one is used (carer or bystander in frame). When false the scene is
    ///   refused as ambiguous, so the tracker never switches to another person by accident.
    public static func observation(in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up,
                                   time: Double, preferLargestFace: Bool = false,
                                   poseFromRectangles: Bool = false) -> Observation? {
        let request=VNDetectFaceLandmarksRequest()
        do {
            let handler = VNImageRequestHandler(cvPixelBuffer:buffer,orientation:orientation)
            // Stage one, only when the pose is wanted: the rectangles request is the one that
            // estimates the pose, and its observations are the documented input for landmarks.
            // With the flag off this branch is not entered and the path is the historical one.
            var poseCarriers: [VNFaceObservation] = []
            if poseFromRectangles {
                let rectangles = VNDetectFaceRectanglesRequest()
                try handler.perform([rectangles])
                poseCarriers = rectangles.results ?? []
                guard !poseCarriers.isEmpty else { return nil }
                request.inputFaceObservations = poseCarriers
            }
            try handler.perform([request])
            guard let faces=request.results, !faces.isEmpty else { return nil }
            let face: VNFaceObservation?
            if preferLargestFace {
                face = faces
                    .filter { $0.confidence > 0.55 }
                    .max { lhs, rhs in
                        lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
                    }
            } else {
                // Refuse ambiguous multiple faces instead of switching users.
                face = faces.count == 1 ? faces.first : nil
            }
            guard let face, face.confidence > 0.55, let l=face.landmarks,
                  let le=l.leftEye, let re=l.rightEye,
                  let lp=l.leftPupil, let rp=l.rightPupil else { return nil }
            // Vision documents nil as "the angle hasn't been computed". That is a different
            // statement from zero, which means a level head, and the two were conflated by
            // `?? 0`: the fit then saw three columns of exact zeros and the guard compared
            // placeholder to placeholder forever. The pose is taken from the rectangles
            // observation that *is* the selected face: the landmarks request answers its
            // input observations one to one, in order, so the indices line up by construction.
            // (An index-based match is what makes multi-face with the flag on keep working.)
            let faceIndex = faces.firstIndex(where: { $0 === face })
            let carrier = faceIndex.flatMap { poseCarriers.indices.contains($0) ? poseCarriers[$0] : nil }
            let yawNumber = carrier?.yaw ?? face.yaw
            let pitchNumber = carrier?.pitch ?? face.pitch
            let rollNumber = carrier?.roll ?? face.roll
            let poseAvailable = yawNumber != nil && pitchNumber != nil && rollNumber != nil
            let yaw = yawNumber?.doubleValue ?? 0, pitch = pitchNumber?.doubleValue ?? 0, roll = rollNumber?.doubleValue ?? 0
            guard abs(yaw)<0.75, abs(pitch)<0.65, abs(roll)<0.5 else { return nil }
            func relative(_ pupil: VNFaceLandmarkRegion2D,_ eye: VNFaceLandmarkRegion2D)->(Double,Double,Double)? {
                let xs=eye.normalizedPoints.map{Double($0.x)}, ys=eye.normalizedPoints.map{Double($0.y)}
                guard let xmin=xs.min(), let xmax=xs.max(), let ymin=ys.min(), let ymax=ys.max(),
                      xmax-xmin > 0.015, ymax-ymin > 0.003, pupil.pointCount > 0 else { return nil }
                let px=pupil.normalizedPoints.map{Double($0.x)}.reduce(0,+)/Double(pupil.pointCount)
                let py=pupil.normalizedPoints.map{Double($0.y)}.reduce(0,+)/Double(pupil.pointCount)
                let ex=xs.reduce(0,+)/Double(xs.count)
                let ey=ys.reduce(0,+)/Double(ys.count)
                let width=xmax-xmin
                let height=ymax-ymin
                let aspect=height/width
                guard aspect > 0.08 else { return nil }
                // Scale vertical offset by a width-floored denominator so squinting/blinking does not inflate vertical gaze.
                let vScale=max(height, width * 0.35)
                return ((px-ex)/width + 0.5, (py-ey)/vScale + 0.5, aspect)
            }
            guard let a=relative(lp,le), let b=relative(rp,re) else { return nil }
            // Eye coordinates plus explicit head pose/translation/scale regressors.
            // Vision pupil estimates are NOT an IR pupil measurement.
            // 12th feature: the mean eyelid opening, as a separate regressor.
            //
            // Measured on the EOTT video (3678 eye samples): the eyelid opening correlates
            // with the vertical target at -0.67, stronger than the pupil landmark itself at
            // -0.43, while head pitch does not move at all. A linear model over pupil offset
            // therefore cannot separate "looked down" from "squinted": the opening has to be
            // its own column so the fit can attribute the effect to it.
            //
            // Note this is *not* the same as dividing by the opening. On the same video the
            // `max(height, 0.35*width)` floor never engaged (0 of 3678 samples), so the old
            // normalisation was already linear; the distortion was in the missing regressor.
            let eyelid = (a.2 + b.2) / 2
            let f=[1,a.0-0.5,a.1-0.5,b.0-0.5,b.1-0.5,yaw,pitch,roll,Double(face.boundingBox.midX)-0.5,Double(face.boundingBox.midY)-0.5,Double(face.boundingBox.width)-0.4,eyelid-0.27]
            // The face box and the eye landmarks in *image* coordinates travel with the
            // observation: they are what a second-pass crop needs. Deriving a crop from the
            // pupil/eye ratios (features 1-4) is wrong — those are ratios, and they move when
            // the gaze moves while the face stays still.
            let box = face.boundingBox
            let eyeLandmarks = EyeGeometry(
                leftEye: (face.landmarks?.leftEye?.normalizedPoints ?? []).map { CGPoint(x: $0.x, y: $0.y) },
                rightEye: (face.landmarks?.rightEye?.normalizedPoints ?? []).map { CGPoint(x: $0.x, y: $0.y) },
                faceBox: CGRect(x: box.origin.x, y: box.origin.y, width: box.size.width, height: box.size.height))
            return Observation(f, time: time, quality: Double(face.confidence),
                               eyeGeometry: eyeLandmarks, poseAvailable: poseAvailable)
        } catch { return nil }
    }
}
