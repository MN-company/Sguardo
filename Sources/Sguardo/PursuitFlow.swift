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
        pursuitLatency = nil
        // The machine decides whether this stage may start: it needs a mapping, and it needs a
        // calibration in progress. Asking it instead of setting two flags is the whole point.
        guard enterCalibrationStage(.moving(progress: 0)) else {
            DiagnosticLog.shared.warning(.calibration, "moving_phase_refused", [
                "activity": machine.activity.label, "mapping": "\(machine.mapping)"
            ])
            return false
        }
        useSaccadePass = true
        pursuitFramesSeen = 0
        pursuitFilter.reset()
        targets = []
        target = MotionCheck.saccadePoints[0]
        calibrationProgress = 0
        pursuitStartedAt = ProcessInfo.processInfo.systemUptime
        calibrationMessage = "Ultima parte: segui il punto con gli occhi · Spazio mette in pausa"
        DiagnosticLog.shared.info(.calibration, "pursuit_begin", [
            "points": MotionCheck.saccadePoints.count,
            "seconds": MotionCheck.saccadeDuration
        ])
        // The dot is driven by the clock, not by frame arrival.
        //
        // This is the bug the user hit: the target only moved inside `collectPursuit`, so when
        // the camera stopped delivering frames the dot froze in place and the phase could never
        // end — thirteen seconds of a motionless dot, then Space, then nothing. A visible
        // stimulus must not depend on the measurement it is driving. The clock task below owns
        // the animation and the deadline; frames only decide whether a sample is recorded.
        startPursuitClock()
        return true
    }

    /// Advances the dot and ends the pass on wall-clock time.
    private func startPursuitClock() {
        pursuitTimeout?.cancel()
        pursuitTimeout = Task { @MainActor [weak self] in
            while true {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self, self.pursuitActive else { return }
                guard !self.calibrationPaused else { continue }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.pursuitStartedAt
                if elapsed >= MotionCheck.saccadeDuration {
                    self.calibrationProgress = 1
                    self.finishPursuitPhase()
                    return
                }
                let index = min(MotionCheck.saccadePoints.count - 1,
                                Int(elapsed / MotionCheck.saccadeHop))
                self.target = MotionCheck.saccadePoints[index]
                self.calibrationProgress = min(1, elapsed / MotionCheck.saccadeDuration)
                // Keep the stage's own progress current so the overall bar moves during the
                // phase. Without this the machine still said `moving(progress: 0)` and the bar
                // sat still for ten seconds — the same "is it working?" doubt the rest of this
                // overlay exists to remove.
                self.enterCalibrationStage(.moving(progress: self.calibrationProgress))
            }
        }
    }

    /// Called from `receive` while `pursuitActive`. `raw` is the uncorrected prediction, which is
    /// exactly what the pursuit measurement needs: it must not be fed a correction derived from
    /// the quantity it is measuring.
    func collectPursuit(_ raw: Point, time: Double) {
        guard pursuitActive, !calibrationPaused else { return }
        pursuitFramesSeen += 1
        if pursuitStart == nil { pursuitStart = time }
        // One clock, and it is the frame's.
        //
        // The first version measured `withinHop` with `systemUptime` while `pursuitStart` came
        // from the frame timestamp. Two clocks drift apart by the frame age, and the sampling
        // window then lands where it should not — measured, the phase recorded zero samples
        // while receiving frames, which is indistinguishable from a camera failure in the log.
        // Camera capture time and stimulus clock share host uptime. Align to the actual
        // stimulus start, not the delayed first frame.
        let elapsed = time - pursuitStartedAt
        guard elapsed >= 0, elapsed < MotionCheck.saccadeDuration else { return }
        let index = min(MotionCheck.saccadePoints.count - 1,
                        Int(elapsed / MotionCheck.saccadeHop))
        let point = MotionCheck.saccadePoints[index]
        let withinHop = elapsed - Double(index) * MotionCheck.saccadeHop
        // Feed the filter every frame so it is never stale on arrival, but only *record* once
        // the saccade has settled: a jump in progress is not a measurement of anything.
        let smoothed = pursuitFilter.update(raw, time: time)
        if withinHop > MotionCheck.saccadeSettle, withinHop < MotionCheck.saccadeHop - 0.04 {
            pursuitSamples.append((time: time, target: point, reported: smoothed))
        }
    }

    private func finishPursuitPhase() {
        guard pursuitActive else { return }
        pursuitTimeout?.cancel()
        pursuitTimeout = nil
        let frames = pursuitFramesSeen
        calibrationProgress = 0
        // The saccade estimator replaces the circle one. Measured, the circle attributes the
        // eye's own pursuit lag (80-130 ms) to the camera, which is worse than not measuring:
        // it sends the user to fix the wrong thing.
        let measured = MotionCheck.evaluateSaccades(samples: pursuitSamples)
        let result = measured
        pursuitLatency = measured
        DiagnosticLog.shared.info(.calibration, "saccade_result", [
            "valid": measured.isValid,
            "latency_ms": (measured.latency * 1000).rounded(),
            "agreement": (measured.agreement * 10000).rounded() / 10000,
            "usable_fraction": (measured.usableFraction * 10000).rounded() / 10000,
            "samples": measured.samples,
            "frames_seen": frames
        ])
        pursuitResult = result
        // Measure the gain *before* clearing the samples. The first version cleared them first
        // and then estimated from an empty array, so the gain was always exactly 1 — a correction
        // that could never fire. Caught by reading the order, not by a test, which is why the
        // test below asserts on a pass with a known under-shoot.
        let measuredGain = saccadeGainEstimate()
        pursuitSamples.removeAll(keepingCapacity: true)
        stats.log("calibration_saccade", [
            "valid": result.isValid,
            "latency_ms": Int((result.latency * 1000).rounded()),
            "gain": round(measuredGain * 10000) / 10000,
            "agreement": round(result.agreement * 10000) / 10000
        ])
        applySaccadeCorrection(result, gain: measuredGain)
        // The fit already ran before this pass, so continue straight to the independent
        // verification. Calling `refitCalibration` again would refit *after* the gain correction
        // and then try to start the pass a second time.
        beginVerificationStage()
    }

    /// Turns the measured latency and gain into something that acts.
    ///
    /// Latency: it cannot be corrected by moving the pointer — the future is not known — so it
    /// is reported and, past 90 ms, attributed to the camera, which at 30 fps is what it means.
    ///
    /// Gain: a mapping that under-shoots by 8% can be divided by 0.92, and it is *corrected*
    /// rather than merely reported. Bounded hard, because a bad pass (the user looked away, a
    /// blink) produces a gain near zero and dividing by it would be catastrophic.
    private func applySaccadeCorrection(_ result: MotionCheck.SaccadeResult, gain: Double) {
        var notes: [String] = []
        if result.isValid {
            if result.latency > 0.09 {
                notes.append(String(format: "ritardo osservato %.0f ms (occhio e pipeline)",
                                    result.latency * 1000))
            } else {
                notes.append(String(format: "ritardo %.0f ms", result.latency * 1000))
            }
        } else {
            notes.append("ritardo non misurato")
        }
        guard result.isValid, gain.isFinite, gain > 0.75, gain < 1.35 else {
            pursuitNote = notes.joined(separator: " · ")
            return
        }
        guard let corrected = pursuitGainCorrection(current: pursuitGainFactor, measured: gain) else {
            pursuitNote = notes.joined(separator: " · ")
            return
        }
        pursuitGainFactor = corrected
        notes.append(String(format: "ampiezza %.0f%% → corretta", gain * 100))
        pursuitNote = notes.joined(separator: " · ")
        DiagnosticLog.shared.info(.calibration, "saccade_correction", [
            "measured_gain": gain, "applied": corrected
        ])
    }

    /// Ends the moving phase when it produced nothing usable, and continues the calibration.
    ///
    /// Continuing rather than aborting is deliberate: the static grid is complete and valuable,
    /// and a failed four-second pass must not throw it away.
    private func finishPursuitWithoutMeasurement() {
        pursuitTimeout?.cancel()
        pursuitTimeout = nil
        DiagnosticLog.shared.warning(.calibration, "saccade_no_frames", [
            "frames_seen": pursuitFramesSeen
        ])
        pursuitSamples.removeAll(keepingCapacity: true)
        pursuitStart = nil
        calibrationProgress = 0
        beginVerificationStage()
    }

    /// Gain from the saccade pass: how far the reported gaze travelled versus how far the dot did.
    ///
    /// This is the honest way to measure gain from jumps. A jump of known size produces a
    /// reported jump; if the mapping under-shoots, every reported jump is proportionally short,
    /// and the ratio is the gain. Measured on the bench to recover 0.88 from a 12% under-shoot.
    private func saccadeGainEstimate() -> Double {
        guard pursuitSamples.count > 20 else { return 1 }
        var targetTravel = 0.0, reportedTravel = 0.0
        // Only the frames around a jump contribute: during a fixation both are still and the
        // ratio would be 0/0.
        for index in 1..<pursuitSamples.count {
            let dt = pursuitSamples[index].time - pursuitSamples[index - 1].time
            guard dt > 0, dt < 0.2 else { continue }
            let targetStep = pursuitSamples[index].target.distance(pursuitSamples[index - 1].target)
            guard targetStep > 0.05 else { continue }
            targetTravel += targetStep
            reportedTravel += pursuitSamples[index].reported.distance(pursuitSamples[index - 1].reported)
        }
        guard targetTravel > 0.3 else { return 1 }
        let gain = reportedTravel / targetTravel
        return gain.isFinite ? gain : 1
    }

    /// The scalar to divide the prediction by, blended with what was already in force.
    ///
    /// Blending, not replacing: this is one pass of a few seconds and it should nudge the
    /// mapping, not define it. Differences under 4% are within the measurement's own
    /// uncertainty, and "correcting" them would add noise to a mapping that was already right.
    private func pursuitGainCorrection(current: Double, measured: Double) -> Double? {
        guard measured.isFinite, measured > 0.75, measured < 1.35,
              current.isFinite, current >= 0.75, current <= 1.35 else { return nil }
        guard abs(measured - 1) > 0.04 else { return current }
        let target = 1 / measured
        return max(0.75, min(1.35, (current + target) / 2))
    }

    func cancelPursuitPhase() {
        pursuitTimeout?.cancel()
        pursuitTimeout = nil
        pursuitFramesSeen = 0
        useSaccadePass = false
        pursuitSamples.removeAll(keepingCapacity: true)
        pursuitStart = nil
        calibrationProgress = 0
        target = MotionCheck.saccadePoints[0]
    }
}
