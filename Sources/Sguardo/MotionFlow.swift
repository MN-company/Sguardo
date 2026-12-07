import Foundation
import GazeCore

/// Moving-target verification: the one test that measures pipeline lag.
///
/// Static calibration points cannot see lag — when the eye holds still, a delayed report and
/// a correct report are identical. The lag only shows while the gaze travels, and on the
/// synthetic bench an 80 ms lag costs 2.7% of the screen. This flow asks the user to follow a
/// dot across the board once, then reports the measured lag in milliseconds.
extension Model {
    func beginMotionCheck() {
        guard !demo else {
            page = "calibration"
            status = "La verifica del movimento richiede la webcam."
            return
        }
        resetTracking()
        motionSamples.removeAll(keepingCapacity: true)
        motionStart = nil
        motionActive = true
        calibrating = true
        motionResult = nil
        page = "motion"
        calibrationMessage = "Segui il punto con gli occhi, senza muovere la testa"
        stats.log("motion_check_started", [:])
    }

    /// Called from `receive` while the dot is moving. The raw gaze is recorded together with
    /// where the dot was at that instant, which is exactly what `MotionCheck` needs.
    func collectMotion(_ raw: Point, time: Double) {
        guard motionActive else { return }
        if motionStart == nil {
            motionStart = time
            calibrationMessage = "Segui il punto con gli occhi, senza muovere la testa"
        }
        let elapsed = time - (motionStart ?? time)
        let progress = min(1, elapsed / MotionCheck.duration)
        calibrationProgress = progress
        target = MotionCheck.target(at: progress)
        if progress >= 0.12 { motionSamples.append((time: time, target: target, reported: raw)) }
        guard progress >= 1 else { return }
        finishMotionCheck()
    }

    func finishMotionCheck() {
        guard motionActive else { return }
        motionActive = false
        calibrationProgress = 0
        calibrating = false
        page = "motion"
        let result = MotionCheck.evaluate(samples: motionSamples)
        motionResult = result
        stats.log("motion_check", [
            "valid": result.isValid,
            "latency_ms": Int((result.latency * 1000).rounded()),
            "residual": (result.residual * 10000).rounded() / 10000,
            "samples": result.sampleCount
        ])
        if result.isValid {
            status = "Movimento verificato · \(result.summary)"
            // A large lag is actionable: it usually means the frame is old, not that the
            // eyes are slow. Say which change fixes it.
            if result.latency > 0.09 {
                calibrationMessage = "Ritardo alto: la webcam consegna fotogrammi vecchi. Chiudi altre app che usano la camera."
            } else {
                calibrationMessage = "Ritardo nella norma per una webcam a 30 fps."
            }
        } else {
            status = "Movimento non misurato: servono più campioni validi."
            calibrationMessage = "Riprova seguendo il punto senza perdere il viso."
        }
    }

    func cancelMotionCheck() {
        motionActive = false
        motionSamples.removeAll(keepingCapacity: true)
        motionStart = nil
        calibrationProgress = 0
        calibrating = false
        page = "calibration"
    }
}
