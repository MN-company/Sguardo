import Foundation
import GazeCore

/// The moving phase of calibration: the user follows a dot around a circle.
///
/// Why it belongs *inside* the calibration and not in a separate diagnostic screen:
///
/// 1. **The static grid cannot see lag or gain.** Every lattice point is still, so a pipeline
///    that reports the gaze 80 ms late, or a mapping that under-shoots by 10%, fits those points
///    perfectly and is still wrong the moment the eyes move. Following a dot is the only way to
///    measure either.
/// 2. **It is the cheapest place to say so.** During calibration the user is already holding
///    still and looking where they are told; four more seconds cost nothing and happen once.
/// 3. **The result is actionable.** A measured gain is a correction to apply now, and a measured
///    lag is a reason to tell the user their camera is delivering stale frames — both useless as
///    a number on a diagnostic page nobody opens.
///
/// The phase runs after the lattice and before the independent verification, so the verification
/// measures the mapping *with* the pursuit correction in place: if the correction is wrong, the
/// verification fails and says so, instead of it being discovered later during real use.
extension Model {

    /// Called instead of `refitCalibration` when the lattice is complete.
    /// Returns true when the flow moved on.
    @discardableResult
    func beginPursuitPhase() -> Bool {
        guard !demo else { return false }
        pursuitSamples.removeAll(keepingCapacity: true)
        pursuitStart = nil
        pursuitResult = nil
        pursuitActive = true
        calibrating = true
        // A fresh filter: the pursuit is a fast movement, and any history from the static grid
        // would lag the very quantity being measured.
        pursuitFilter.reset()
        targets = []
        target = MotionCheck.circleTarget(at: 0)
        calibrationProgress = 0
        calibrationMessage = "Ultima parte: segui il punto con gli occhi per un giro · Spazio mette in pausa"
        DiagnosticLog.shared.info(.calibration, "pursuit_begin", [:])
        return true
    }

    /// Called from `receive` while `pursuitActive`. `raw` is the uncorrected prediction, which is
    /// exactly what the pursuit measurement needs: it must not be fed a correction derived from
    /// the quantity it is measuring.
    func collectPursuit(_ raw: Point, time: Double) {
        guard pursuitActive else { return }
        if pursuitStart == nil {
            pursuitStart = time
        }
        let elapsed = time - (pursuitStart ?? time)
        let progress = min(1, elapsed / MotionCheck.circleDuration)
        calibrationProgress = progress
        target = MotionCheck.circleTarget(at: progress)
        // Two frames of settling so the first sample is not the saccade towards the dot.
        if progress > 0.02 {
            pursuitSamples.append((time: time, target: target,
                                   reported: pursuitFilter.update(raw, time: time)))
        }
        guard progress >= 1 else { return }
        finishPursuitPhase()
    }

    private func finishPursuitPhase() {
        guard pursuitActive else { return }
        pursuitActive = false
        calibrationProgress = 0
        let result = MotionCheck.evaluatePursuit(samples: pursuitSamples)
        pursuitResult = result
        pursuitSamples.removeAll(keepingCapacity: true)
        DiagnosticLog.shared.info(.calibration, "pursuit_result", [
            "valid": result.isValid,
            "latency_ms": (result.latency * 1000).rounded(),
            "gain": (result.gain * 10000).rounded() / 10000,
            "phase_deg": (result.phase * 10).rounded() / 10,
            "residual": (result.residual * 10000).rounded() / 10000,
            "samples": result.samples
        ])
        stats.log("calibration_pursuit", [
            "valid": result.isValid,
            "latency_ms": Int((result.latency * 1000).rounded()),
            "gain": round(result.gain * 10000) / 10000,
            "residual": round(result.residual * 10000) / 10000
        ])
        applyPursuitCorrection(result)
        // The grid is complete: fit, then continue to the independent verification as before.
        _ = refitCalibration()
    }

    /// Turns the measured gain and lag into something that acts.
    ///
    /// Gain: a mapping that under-shoots by 8% can be divided by 0.92 and it is *corrected*, not
    /// merely reported. The correction is bounded hard, because a bad pursuit (the user looked
    /// away, a blink) produces a gain near zero and dividing by it would be catastrophic.
    ///
    /// Lag: it cannot be corrected by moving the pointer — the future is not known — so it is
    /// stored as a diagnostic and surfaced as advice. Measured lag is reported in milliseconds
    /// and, past 90 ms, attributed to the camera rather than to the eye, because that is what it
    /// means at 30 fps.
    private func applyPursuitCorrection(_ result: MotionCheck.Pursuit) {
        guard result.isValid,
              result.gain.isFinite,
              result.gain > 0.75, result.gain < 1.35 else {
            pursuitNote = result.isValid
                ? String(format: "Movimento fuori intervallo (ampiezza %.0f%%): nessuna correzione", result.gain * 100)
                : "Movimento non misurato: nessuna correzione"
            return
        }
        guard let correction = pursuitGainCorrection(current: pursuitGainFactor, measured: result.gain) else {
            pursuitNote = "Correzione di ampiezza non applicabile"
            return
        }
        pursuitGainFactor = correction
        var note = String(format: "Ampiezza corretta: %.0f%% → %.0f%%", result.gain * 100, 100.0)
        if result.latency > 0.09 {
            note += String(format: " · ritardo %.0f ms: la webcam consegna fotogrammi vecchi", result.latency * 1000)
        } else {
            note += String(format: " · ritardo %.0f ms", result.latency * 1000)
        }
        pursuitNote = note
        DiagnosticLog.shared.info(.calibration, "pursuit_correction", [
            "measured_gain": result.gain, "applied_divisor": correction
        ])
    }

    /// The scalar to divide the prediction by, blended with what was already in force.
    ///
    /// Blending, not replacing: this is one measurement of four seconds, and it should nudge the
    /// mapping, not define it. Bounded to one application per calibration so it cannot wind up.
    private func pursuitGainCorrection(current: Double, measured: Double) -> Double? {
        guard measured.isFinite, measured > 0.75, measured < 1.35,
              current.isFinite, current >= 0.75, current <= 1.35 else { return nil }
        // Only correct the part that is clearly wrong: differences under 4% are within the
        // measurement's own uncertainty and correcting them would add noise.
        guard abs(measured - 1) > 0.04 else { return current }
        let target = 1 / measured
        return max(0.75, min(1.35, (current + target) / 2))
    }

    func cancelPursuitPhase() {
        pursuitActive = false
        pursuitSamples.removeAll(keepingCapacity: true)
        pursuitStart = nil
        calibrationProgress = 0
        target = MotionCheck.circleTarget(at: 0)
    }
}
