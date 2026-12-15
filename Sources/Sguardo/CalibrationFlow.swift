import Foundation
import GazeCore

extension Model {
    func beginCalibration() {
        guard !demo else { return }
        // One entry point, and the machine decides. `startCalibration` refuses while any flow
        // owns the camera, which is what stopped the four-calibrations-in-700-ms loop where
        // `beginCalibration` was called by the resize its own white panel caused.
        guard beginActivityCalibration() else {
            DiagnosticLog.shared.info(.calibration, "begin_refused", [
                "current": machine.activity.label
            ])
            return
        }
        calibrationFailure = nil
        calibrationFailureRates = []
        precision = "Non misurata"
        DiagnosticLog.shared.info(.calibration, "begin",
                                  ["grid": CalibrationQuality.calibrationGrid.count,
                                   "verification": CalibrationQuality.targets.count,
                                   "page": page])
        driftTimeout?.cancel()
        driftTimeout = nil
        driftAnchor = nil
        recheckingSavedCalibration = false
        driftAttempts = 0
        fitAttempts = 0
        cancelPursuitPhase()
        pursuitGainFactor = 1
        pursuitNote = ""
        firstAnchorSamples.removeAll()
        driftTransform = .identity
        residualField = nil
        residualFieldNote = ""
        calibrationRetry?.cancel()
        calibrationRetry = nil
        compactVerificationDeadline = nil
        setMappingState(.unavailable)
        validation = false
        retriedValidationRegion = nil
        retriedFitPoint = nil
        rows = []
        pairedCalibration = PairedTrackerCalibration()
        pairedCollected.removeAll(keepingCapacity: true)
        rowWeights = []
        rowSpreads = []
        rowPoseMeasured = []
        collectionPoseMode = nil
        residualSelectionComplete = false
        trainingRMSE = nil
        validationFixations = []
        validationFeatures = []
        index = 0
        stageStart = nil
        collected = []
        gaze = nil
        dwell.reset()
        isDwellLocked = dwell.locked
        filter.reset()
        recent = []
        isPaused = false
        targets = CalibrationQuality.calibrationGrid
        target = targets[0]
        _ = enterCalibrationStage(.grid(point: 0, total: targets.count))
        if let notice = pendingLoadNotice {
            status = notice
            pendingLoadNotice = nil
        }
        let seconds = Int((Double(targets.count) * (CalibrationQuality.settleSeconds
            + Double(CalibrationQuality.samplesPerPoint) / 30.0)).rounded())
        calibrationMessage = "Calibrazione 1/\(targets.count) • circa \(seconds) secondi in tutto. Esc per annullare."
    }

    /// Pauses or resumes a calibration in progress, keeping the current point.
    ///
    /// Why this exists: calibration asks the eyes to hold a fixation about fifty times in a row,
    /// and it is the most eye-tiring minute in the app. The only escape was `Esc`, which throws
    /// the whole thing away. Space now stops the clock instead.
    ///
    /// It is a *real* pause, not a frozen screen. The samples already collected for the current
    /// point are discarded and the settle restarts on resume, because the two halves of a point
    /// recorded either side of a one-minute break describe two different bodies: the head moved,
    /// the eyes relaxed, the blink rate changed. Averaging them would give a point with a mean
    /// that belongs to neither posture and a spread that overstates the noise — and the spread is
    /// exactly what feeds the collection weight and the drift gate.
    func toggleCalibrationPause() {
        guard calibrating, !demo else { return }
        if machine.isPaused {
            // Resume: the machine returns the stage that was interrupted, so the user goes back
            // to the point they stopped on instead of restarting the whole grid.
            let stage = resumeCalibrationActivity()
            if stage != nil { restartCurrentPoint() }
            refreshCalibrationMessage()
            status = "Ripreso."
            if driftAnchor != nil { armDriftTimeout() }
            DiagnosticLog.shared.info(.calibration, "resume", [
                "phase": machine.activity.label,
                "point": index, "drift_anchor": driftAnchor ?? -1
            ])
        } else {
            guard pauseCalibrationActivity() else { return }
            // Nothing may complete while the user is not looking: the drift watchdog is the one
            // timer that could still fire and end a verification mid-break.
            driftTimeout?.cancel()
            driftTimeout = nil
            calibrationProgress = 0
            elapsed = 0
            status = "Calibrazione in pausa. Premi Spazio per riprendere, Esc per annullare."
            calibrationMessage = calibrationPausedMessage
            DiagnosticLog.shared.info(.calibration, "pause", [
                "phase": machine.activity.label,
                "point": index, "total": targets.count, "drift_anchor": driftAnchor ?? -1,
                "discarded_samples": collected.count + driftSamples.count
            ])
        }
    }

    /// Which stage the pause interrupted, from the machine rather than inferred from flags.
    var calibrationPhaseName: String { machine.activity.label }

    private var calibrationPausedMessage: String {
        switch calibrationStage {
        case .moving?:
            return "In pausa · Spazio per riprendere il movimento · Esc per annullare"
        case .drift?:
            return "In pausa · Spazio per riprendere la verifica · Esc per annullare"
        case .verifying?:
            return "In pausa · Spazio per riprendere la verifica · Esc per annullare"
        default:
            return "In pausa · Spazio per riprendere · Esc per annullare"
        }
    }

    /// Retain the failure for inspection. Only an explicit user action can start another
    /// full calibration; failed verification must never unlock the keyboard.
    private func presentCalibrationFailure(reason: String) {
        calibrationRetry?.cancel()
        calibrationRetry = nil
        compactVerificationDeadline = nil
        calibrationFailure = reason
        layout = .unavailable
        page = "calibration"
        status = "Calibrazione non superata. Riprova quando vuoi."
        DiagnosticLog.shared.info(.calibration, "calibration_failure_presented", ["reason": reason])
    }

    /// Index of the largest residual; separated so the condition above reads as prose.
    private func worstIndex(in residuals: [Double]) -> Int {
        residuals.indices.max(by: { residuals[$0] < residuals[$1] }) ?? 0
    }

    /// Drops whatever was collected for the stage in progress and restarts it.
    private func restartCurrentPoint() {
        stageStart = nil
        collected.removeAll(keepingCapacity: true)
        pairedCollected.removeAll(keepingCapacity: true)
        driftSamples.removeAll(keepingCapacity: true)
        calibrationProgress = 0
        elapsed = 0
        if pursuitActive {
            // The pass restarts from the beginning: resuming mid-way would ask the eye to find a
            // dot that has moved on, and the samples either side of the break would describe two
            // different phases of one motion.
            pursuitSamples.removeAll(keepingCapacity: true)
            pursuitMotionSamples.removeAll(keepingCapacity: true)
            pursuitFramesSeen = 0
            pursuitStart = nil
            pursuitFilter.reset()
            pursuitStartedAt = ProcessInfo.processInfo.systemUptime
            target = MotionCheck.saccadePoints[0]
        }
    }

    /// The mapping state a drift check starts from: the saved profile is under verification.
    private func savedMappingStateForDrift() -> MappingState {
        .unverified
    }

    /// Rebuilds the prompt for the point currently shown, after a pause replaced it.
    private func refreshCalibrationMessage() {
        if let anchor = driftAnchor {
            calibrationMessage = "Controllo deriva \(anchor + 1)/\(DriftCheck.targets.count) • guarda il punto"
        } else if index < targets.count {
            calibrationMessage = "\(validation ? (residualSelectionComplete ? "Verifica indipendente" : "Selezione mappa") : "Calibrazione") \(index + 1)/\(targets.count) • guarda il punto"
        }
    }

    func beginDriftCheck(checkingSavedCalibration: Bool = false) {
        guard !demo else {
            page = "root"
            status = "La verifica rapida richiede la webcam."
            return
        }
        guard !calibrating, mapping != .unavailable, layout != .unavailable else {
            status = "Prima serve una calibrazione completa utilizzabile."
            return
        }
        // Ask the machine *first*, and only then write any state.
        //
        // The order was the bug: `driftAnchor = 0` and `recheckingSavedCalibration` were set
        // before the machine could refuse, so a refusal (a guided test running, the settings
        // window) left `driftAnchor` at 0 for ever. The scheduled check then could never offer
        // itself again — `driftAnchor == nil` was permanently false — and every frame was routed
        // to `collectDrift` against a stage that did not exist. Silent, and permanent.
        if !calibrating {
            guard beginActivityCalibration() else {
                DiagnosticLog.shared.info(.calibration, "drift_refused", [
                    "current": machine.activity.label
                ])
                return
            }
            setMappingState(savedMappingStateForDrift())
        }
        guard enterCalibrationStage(.drift(anchor: 0, total: DriftCheck.targets.count)) else {
            DiagnosticLog.shared.info(.calibration, "drift_stage_refused", [
                "current": machine.activity.label
            ])
            if !checkingSavedCalibration { endCalibrationActivity(savedMappingAvailable: true) }
            return
        }
        resetTracking()
        recheckingSavedCalibration = checkingSavedCalibration
        driftAttempts = 0
        driftAnchor = 0
        firstAnchorSamples.removeAll()
        driftAnchors.removeAll()
        driftAttempts += 1
        driftFramesSeen = 0
        driftRejections.removeAll()
        driftFilter.reset()
        driftSamples.removeAll(keepingCapacity: true)
        showDriftTarget(0)
        armDriftTimeout()
    }

    /// Restarts the watchdog for the *current* anchor.
    ///
    /// It used to be a single 15-second deadline for all three fixations. Each one needs 0.6 s
    /// settle plus 30 samples at 30 fps = 1.6 s, so three is under 6 s — but any dropped frame,
    /// any blink, and the deadline expired while the user was still on the first point. Then a
    /// *failed* drift check threw away a working calibration and started the full eighty
    /// seconds. A per-anchor watchdog measures the thing that can actually stall.
    private func armDriftTimeout() {
        driftTimeout?.cancel()
        driftTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.finishDriftCheck(nil)
        }
    }

    private func showDriftTarget(_ index: Int) {
        target = DriftCheck.targets[index]
        _ = enterCalibrationStage(.drift(anchor: index, total: DriftCheck.targets.count))
        calibrationMessage = "Controllo deriva \(index + 1)/\(DriftCheck.targets.count) • guarda il punto"
    }

    func collectDrift(_ point: Point, time: Double, anchor: Int) {
        if stageStart == nil { stageStart = time }
        let duration = time - (stageStart ?? time)
        elapsed = duration
        if duration > CalibrationQuality.settleSeconds { driftSamples.append(point) }
        let window = Double(CalibrationQuality.samplesPerPoint) / 30.0
        calibrationProgress = min(1, max(0, (duration - CalibrationQuality.settleSeconds) / window))
        guard duration >= CalibrationQuality.settleSeconds + Double(CalibrationQuality.samplesPerPoint) / 30.0 * 0.85,
              driftSamples.count >= CalibrationQuality.samplesPerPoint else { return }
        calibrationProgress = 0
        // Three points: the third witnesses the first two, so a single bad fixation is
        // detected instead of being averaged into the correction.
        driftAnchors.append(driftSamples)
        driftSamples.removeAll(keepingCapacity: true)
        stageStart = nil
        if driftAnchor! + 1 < DriftCheck.targets.count {
            driftAnchor! += 1
            showDriftTarget(driftAnchor!)
            armDriftTimeout()
        } else {
            finishDriftCheck(DriftCheck.transform(first: driftAnchors[0],
                                                  second: driftAnchors[1],
                                                  witness: driftAnchors[2],
                                                  maximumSpread: driftSpreadLimit)?.transform)
        }
    }

    private func finishDriftCheck(_ correction: DriftTransform?) {
        guard driftAnchor != nil else { return }
        driftTimeout?.cancel()
        driftTimeout = nil
        driftAnchor = nil
        let checkingSavedCalibration = recheckingSavedCalibration
        recheckingSavedCalibration = false
        firstAnchorSamples.removeAll()
        // Say *why* a verification failed. The app used to spend eighty seconds on a full
        // calibration after a silent failure, with no record of what the three fixations
        // actually measured: not enough samples, too much spread, or a transform that did not
        // agree. Without this line none of those can be told apart after the fact.
        let collected = driftAnchors.map(\.count)
        let partial = driftSamples.count
        let framesSeen = driftFramesSeen
        let rejections = driftRejections
        // Per-anchor spread is the number that says whether the user was holding still. It is
        // logged for *every* anchor, accepted or not: without it a failed verification is a
        // boolean, and a boolean cannot be acted on.
        let limit = driftSpreadLimit
        let spreads: [Double] = driftAnchors.map { samples in
            DriftCheck.centre(samples, maximumSpread: limit)?.spread ?? -1
        }
        let perAnchorResidual: [Double] = driftAnchors.compactMap { samples in
            guard let centre = DriftCheck.robustCentre(samples, maximumSpread: limit) else { return nil }
            return centre.distance(Point(0.5, 0.5))
        }
        DiagnosticLog.shared.info(.calibration, "drift_check_finished", [
            "ok": correction != nil,
            "attempt": driftAttempts,
            "samples_per_anchor": collected,
            "partial_anchor_samples": partial,
            "frames_seen": framesSeen,
            "rejections": rejections,
            "spread_per_anchor": spreads.map { ($0 * 10000).rounded() / 10000 },
            "spread_limit": (limit * 10000).rounded() / 10000,
            "offsets_from_centre": perAnchorResidual,
            "transform": correction?.summary ?? "nessuna",
            "checking_saved": checkingSavedCalibration
        ])
        resetTracking()
        // Leave the drift stage through the machine, which states what the mapping is worth.
        if correction != nil {
            finishDriftActivity(success: true)
        } else if checkingSavedCalibration, driftAttempts < 2 {
            // A single failed check is a blink or a posture shift, not a broken mapping. Stay
            // inside the calibration and retry, rather than exiting and re-entering: exiting
            // would make the machine declare the mapping unavailable, which is the "app forgot
            // my calibration for no reason" failure.
            status = "Verifica non riuscita. Riprovo una volta: guarda ogni punto e tieni la testa ferma."
            recheckingSavedCalibration = true
            driftAttempts += 1
            resetDriftStage()
            return
        } else {
            // A failed check invalidates current use, not the already fitted profile.
            endCalibrationActivity(savedMappingAvailable: true)
        }
        driftAttempts = 0
        if let correction {
            // A similarity transform, applied whole: scale, rotation, translation. Replacing
            // rather than blending is measured — blending leaves half the drift in place and
            // waits for the next anchor to halve it again, which never converges (0.2038 with
            // half against 0.0467 with full). The parameters are bounded inside
            // `DriftTransform.fit`, so a bad measurement cannot do damage.
            driftTransform = DriftSchedule.correctedTransform(current: driftTransform, measured: correction)
            driftSchedule.markAnchored(at: ProcessInfo.processInfo.systemUptime)
            personal.recordDrift(Point(correction.tx, correction.ty))
            // Through the machine: a direct write to `readiness` here could disagree with
            // `machine.mapping`, and selection reads both.
            setMappingState(.ready)
            status = "Deriva verificata su tre punti. \(correction.summary)"
            DiagnosticLog.shared.info(.calibration, "drift_transform", [
                "scale": correction.scale, "rotation_deg": correction.rotation * 180 / .pi,
                "tx": correction.tx, "ty": correction.ty
            ])
            page = "root"
        } else if checkingSavedCalibration {
            presentCalibrationFailure(reason: "La calibrazione salvata non ha superato la verifica rapida")
        } else {
            status = "Verifica deriva non riuscita. Profilo conservato: ripeti Verifica rapida."
            page = "calibration"
        }
    }

    /// Ends a drift verification and states the mapping's worth.
    ///
    /// The drift check is a whole flow, not a stage that hands over: when it succeeds the app
    /// returns to the keyboard with a verified mapping; when it fails, the saved profile stays
    /// available for a retry. Leaving the calibration open on success kept the keyboard disabled
    /// — caught by the composition check, which expects selection to return.
    private func finishDriftActivity(success: Bool) {
        // End the flow first: the machine refuses a mapping change while a calibration is
        // running in some paths, and "verified" must mean "usable now".
        endCalibrationActivity(savedMappingAvailable: success)
        if success { setMappingState(.ready) }
    }

    /// Restarts the drift stage in place, without leaving the calibration.
    private func resetDriftStage() {
        driftAnchor = 0
        driftSamples.removeAll(keepingCapacity: true)
        driftAnchors.removeAll()
        firstAnchorSamples.removeAll()
        driftFramesSeen = 0
        driftRejections.removeAll()
        driftFilter.reset()
        stageStart = nil
        showDriftTarget(0)
        armDriftTimeout()
    }

    func collect(_ o: Observation, alternate: Observation? = nil) {
        guard o.features.count == FeatureLayout.count, o.features.allSatisfy(\.isFinite) else { return }
        let measured = FeatureLayout.poseIsMeasured(in: o.features, poseAvailable: o.poseAvailable)
        if collectionPoseMode == nil { collectionPoseMode = measured }
        guard measured == collectionPoseMode else {
            poseRefusedFrames += 1
            return
        }
        if stageStart == nil { stageStart = o.time }
        elapsed = o.time - stageStart!
        // Sampling now starts after the shorter settle and needs more samples: 30 instead of
        // 12. The duration is derived, not fixed, so changing either number stays consistent.
        if elapsed > CalibrationQuality.settleSeconds {
            collected.append(o)
            if camera.dualTrackerRequested, let alternate, alternate.time == o.time, pairedCollected.count < 120 {
                pairedCollected.append(alternate)
            }
        }
        let samplingWindow = Double(CalibrationQuality.samplesPerPoint) / 30.0
        calibrationProgress = min(1, max(0, (elapsed - CalibrationQuality.settleSeconds) / samplingWindow))
        guard elapsed >= CalibrationQuality.settleSeconds + samplingWindow * 0.85,
              collected.count >= CalibrationQuality.samplesPerPoint else { return }
        calibrationProgress = 0
        let mean = Self.trimmedMean(collected.map(\.features))
        // Spread of this point's own samples: the basis for how much to trust it.
        let spread = Self.sampleSpread(collected)
        let weight = CalibrationQuality.collectionWeight(sampleSpread: spread)
        // A row's pose counts as measured only if every sample behind it measured one.
        let poseMeasured = collected.allSatisfy { FeatureLayout.poseIsMeasured(in: $0.features, poseAvailable: $0.poseAvailable) }
        let retryingValidation = validation && index == targets.count
        let retryingFit = !validation && index == targets.count
        let retryingRegion = retryingValidation ? retriedValidationRegion : nil
        if validation {
            var valFilter = AdaptiveFilter(cutoff: filterCutoff)
            let smoothed = collected.compactMap { observation -> Point? in
                guard let rawPt = calibration.predict(observation.features) else { return nil }
                let mapped = CalibrationMapping.correct(rawPt, gain: pursuitGainFactor, field: residualField)
                return valFilter.update(mapped, time: observation.time)
            }
            if let retryingRegion {
                validationFixations[retryingRegion] = smoothed
                validationFeatures[retryingRegion] = (mean, target)
            } else {
                validationFixations.append(smoothed)
                validationFeatures.append((mean, target))
            }
        } else if retryingFit, let outlier = retriedFitPoint, rows.indices.contains(outlier) {
            rows[outlier] = (mean, target)
            rowWeights[outlier] = weight
            rowSpreads[outlier] = spread
            rowPoseMeasured[outlier] = poseMeasured
            stats.log("calibration_outlier_replaced", ["index": outlier])
        } else {
            rows.append((mean, target))
            rowWeights.append(weight)
            rowSpreads.append(spread)
            rowPoseMeasured.append(poseMeasured)
        }
        if camera.dualTrackerRequested, !validation || residualSelectionComplete {
            pairedCalibration.record(target: target, observations: pairedCollected, validation: validation,
                                     expectedFrames: collected.count)
        }
        pairedCollected.removeAll(keepingCapacity: true)
        collected = []
        stageStart = nil
        if retryingValidation || retryingFit {
            // The repetition replaced a point in place; the sequence is complete again.
            //
            // `retriedFitPoint` is cleared *after* the refit, not before. Clearing it first made
            // the guard `retriedFitPoint == nil` true again inside `refitCalibration`, so a new
            // "worst point" was chosen and the whole retry started over — the log shows four to
            // five refits with `retry=nil` in a row, which the user experiences as a calibration
            // that never ends.
            if !validation {
                let movedOn = refitCalibration(runPursuitAfterFit: true)
                retriedFitPoint = nil
                if movedOn { return }
            } else {
                retriedFitPoint = nil
                if proceedToValidationEnd(mean.count, lastTime: o.time) { return }
            }
        }
        if index < targets.count {
            index += 1
            if index < targets.count {
                target = targets[index]
                _ = enterCalibrationStage(validation
                    ? .verifying(point: index, total: targets.count)
                    : .grid(point: index, total: targets.count))
                calibrationMessage = "\(validation ? (residualSelectionComplete ? "Verifica indipendente" : "Selezione mappa") : "Calibrazione") \(index + 1)/\(targets.count) • guarda il punto"
                return
            }
        }
        if !validation {
            // Fit *first*, then measure the movement.
            //
            // The other order cost the user a calibration: the moving phase asked for
            // `calibration.predict` on every frame, and before the fit there is no calibration,
            // so every frame returned nil and the phase timed out with `frames_seen: 0` — the
            // dot moved (it is on a clock) and nothing was measured. The fit does not depend on
            // the movement measurement; the movement measurement depends on the fit.
            guard refitCalibration(runPursuitAfterFit: true) else { return }
            return
        }
        _ = proceedToValidationEnd(mean.count, lastTime: o.time)
    }

    /// Fits the calibration, retrying a single grossly inconsistent fixation once.
    /// Returns true when the flow moved on (to validation, or to a single point retry).
    @discardableResult
    func refitCalibration(runPursuitAfterFit: Bool) -> Bool {
        // A hard ceiling on fits per calibration.
        //
        // The log showed five `unstable_points_dropped` lines in twenty seconds: `refitCalibration`
        // was running over and over, each time dropping a point, dropping another, and never
        // reaching the verification. Whatever produced that loop (the outlier retry, a re-entrant
        // call, a duplicated path), a calibration that needs more than three fits is not
        // converging — and the honest response is to say so and start over, not to keep fitting.
        // Five, not three: a normal calibration fits twice (once when the grid completes, once
        // after the moving phase), and one outlier retry makes three. The bug being guarded
        // against ran *five* fits in twenty seconds and would have kept going.
        fitAttempts += 1
        if fitAttempts > 5 {
            DiagnosticLog.shared.error(.calibration, "fit_attempts_exceeded", [
                "attempts": fitAttempts, "rows": rows.count
            ])
            status = "La calibrazione non converge: la rifaccio da capo."
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "fit non convergente")
            return true
        }
        guard rows.count == rowWeights.count, rows.count == rowPoseMeasured.count,
              rows.count == rowSpreads.count, let firstPose = rowPoseMeasured.first,
              rowPoseMeasured.allSatisfy({ $0 == firstPose }) else {
            status = "Campioni incompatibili: ricalibrazione necessaria."
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "fit metadata mismatch")
            return true
        }
        let penalties = FeatureLayout.penalties()
        // Points collected while the user was moving are not fixations, and letting the fit see
        // them is what produced an 8x mapping. Measured: with a third of the points contaminated,
        // no ridge strength brings the amplification under 4x, because the model spends its
        // freedom explaining them. So they are removed before the fit, and the count is reported
        // so the user knows the calibration is being built on fewer points — and why.
        let stable = rows.indices.filter { rowWeights[$0] >= 0.45 }
        let dropped = rows.count - stable.count
        // Which rows the fit below actually sees: the pose-availability flag is derived from
        // exactly these, not from the points that were collected and then dropped.
        var fittedRows = Array(rows.indices)
        if dropped > 0, stable.count >= 25 {
            let keptRows = stable.map { rows[$0] }
            let keptWeights = stable.map { rowWeights[$0] }
            DiagnosticLog.shared.warning(.calibration, "unstable_points_dropped", [
                "dropped": dropped, "kept": keptRows.count,
                "threshold_weight": 0.45
            ])
            fittedRows = stable
            guard calibration.fitRobust(keptRows, penaltyShape: penalties,
                                        collectionWeights: keptWeights) else {
                status = "Calibrazione fallita"
                endCalibrationActivity(savedMappingAvailable: false)
                presentCalibrationFailure(reason: "fit fallito")
                return true
            }
        } else if dropped > 0 {
            // Too few good points to drop the bad ones: say so rather than fit a mapping that
            // will amplify noise.
            status = "Troppi punti raccolti in movimento (\(dropped) su \(rows.count)): la calibrazione non è affidabile."
            calibrationMessage = "Restiamo fermi mentre il punto è fermo. Riprovo tra poco."
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "punti instabili, troppi da scartare")
            return true
        } else {
            guard calibration.fitRobust(rows, penaltyShape: penalties,
                                        collectionWeights: rowWeights) else {
                status = "Calibrazione fallita"
                endCalibrationActivity(savedMappingAvailable: false)
                presentCalibrationFailure(reason: "fit fallito")
                return true
            }
        }
        // A fit can reproduce its own points and still be unusable: if the mapping turns a 1%
        // landmark change into a screen-wide jump, the pointer will be chaos and the reported
        // error will not say so. Measured on this user: 8.1x in the log, 15.5x in an earlier
        // saved profile, against 2-3x for a healthy fit.
        //
        // When that happens the response is *not* more ridge. Measured on a bench that
        // reproduces the failure: no lambda in the grid brings 8.7x under 4x, and a stronger
        // eye penalty made it worse (6.1x at 0.2 against 3.3x at 0.01). The fit is not
        // over-regularised or under-regularised — it is being asked to explain points that were
        // not fixations. The honest response is to drop them and calibrate again.
        trainingRMSE = calibration.error
        let amplification = CalibrationStability.sigmaAmplification(of: calibration, over: rows)
        DiagnosticLog.shared.info(.calibration, "fit_conditioning", [
            "sigma_amplification": (amplification * 1000).rounded() / 1000,
            "limit": CalibrationStability.maximumSigmaAmplification,
            "lambda": calibration.diagnostics?.lambda ?? -1,
            "dof": (calibration.diagnostics?.effectiveDegreesOfFreedom ?? -1),
            "inlier_fraction": calibration.diagnostics?.inlierFraction ?? -1
        ])
        if amplification > CalibrationStability.maximumSigmaAmplification {
            // Say what is wrong, what it means, and what fixes it — and name the points that
            // caused it, because "keep still" is advice you cannot act on without knowing which
            // moments went wrong.
            let spreads = (0..<rows.count).map { calibrationPredictSpread(index: $0) }
            let unstable = spreads.enumerated().filter { $0.element > 0.030 }.count
            status = String(
                format: "Calibrazione instabile (%.2f, limite %.2f): %d punti su %d raccolti mentre ti muovevi.",
                amplification, CalibrationStability.maximumSigmaAmplification, unstable, rows.count)
            calibrationMessage = unstable > 0
                ? "Non muoverti mentre il punto è fermo: è quello il problema, non la precisione."
                : "Riprova: tieni la testa ferma e guarda il centro di ogni punto."
            DiagnosticLog.shared.warning(.calibration, "fit_degenerate", [
                "sigma_amplification": (amplification * 1000).rounded() / 1000,
                "unstable_points": unstable,
                "points": rows.count,
                "lambda": calibration.diagnostics?.lambda ?? -1,
                "inlier_fraction": calibration.diagnostics?.inlierFraction ?? -1
            ])
            retriedFitPoint = nil
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "mappa degenere")

            return true
        }
        // Collection quality, point by point. This is the number that was missing when the fit
        // came out degenerate: `inlier_fraction 0.70` says a third of the fixations were
        // rejected as outliers, and nothing recorded *which* or *why*. A user who moves during
        // calibration produces points with a wide spread; the fit then spends its freedom
        // explaining them and the mapping comes out amplifying noise 8x.
        let spreads = rows.enumerated().map { index, row -> Double in
            calibrationPredictSpread(index: index)
        }
        let worstPoints = spreads.enumerated()
            .sorted { $0.element > $1.element }
            .prefix(6)
            .map { ["index": $0.offset, "spread": ($0.element * 10000).rounded() / 10000] }
        let wideCount = spreads.filter { $0 > 0.030 }.count
        DiagnosticLog.shared.info(.calibration, "collection_quality", [
            "points": rows.count,
            "median_spread": ((spreads.sorted()[max(0, spreads.count / 2)]) * 10000).rounded() / 10000,
            "widest": worstPoints,
            "points_above_3pct": wideCount,
            "weights_below_half": rowWeights.filter { $0 < 0.5 }.count
        ])
        stats.log("calibration_fit", [
            "lambda": calibration.diagnostics?.lambda ?? 0,
            "dof": round((calibration.diagnostics?.effectiveDegreesOfFreedom ?? 0) * 100) / 100,
            "gcv": round((calibration.diagnostics?.gcv ?? 0) * 1_000_000) / 1_000_000,
            "inlier_fraction": calibration.diagnostics?.inlierFraction ?? 1,
            "fit_error": round(calibration.error * 10000) / 10000
        ])
        let residuals: [Double] = rows.enumerated().compactMap { index, row in
            calibration.predict(row.0).map { $0.distance(row.1) }
        }
        guard residuals.count == rows.count else {
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "residui non calcolabili")
            return true
        }
        let sortedResiduals = residuals.sorted()
        let median = sortedResiduals[sortedResiduals.count / 2]
        // Ask for a repeated point only when one is *exceptional among the others*, and only
        // while the session has not already tried.
        //
        // The old test was `residual > max(0.08, median * 3.5)`. With a model whose honest error
        // is 14% (this session's log: rmse 0.1395), 0.08 is below every residual, so "the worst
        // point" always exists and the retry fired on every refit — five times in a row in the
        // log, each time naming a different point, which the user experiences as the calibration
        // never ending. A constant threshold cannot work when the model's own accuracy varies by
        // an order of magnitude between users.
        //
        // So: relative to the median, and bounded below by a floor only when the model is already
        // accurate. A point must be several times worse than the typical point to be worth
        // repeating, whatever the absolute scale.
        let isExceptional = residuals[worstIndex(in: residuals)] > median * 3.5
            && median < 0.08
        if retriedFitPoint == nil,
           let worst = residuals.indices.max(by: { residuals[$0] < residuals[$1] }),
           isExceptional,
           residuals[worst] > median * 3.0 {
            retriedFitPoint = worst
            stats.log("calibration_outlier_retry", [
                "index": worst,
                "residual": round(residuals[worst] * 10000) / 10000,
                "median_residual": round(median * 10000) / 10000
            ])
            index = targets.count                 // sentinel: waiting for the repeated point
            target = targets[worst]
            calibrationMessage = "Punto poco affidabile • ripetilo guardando il centro"
            return true
        }
        // Derive the length from the data, never from a literal: a hard-coded 11 produced an
        // 11-column baseline for a 12-column feature vector, so the pose guard indexed past the
        // end and every frame was rejected as "head moved" — a silent, total tracking failure.
        let featureCount = rows.first?.0.count ?? FeatureLayout.count
        baseline = (0..<featureCount).map { i in fittedRows.map { rows[$0].0[i] }.reduce(0, +) / Double(fittedRows.count) }
        // The pose columns count as measured only if every row the fit saw carried a
        // measurement; one placeholder among them makes the column a mixture, and the model is
        // then fitted on neither. Recorded with the model so the frame guard compares like with
        // like — and over the kept rows, so an unstable placeholder point that was dropped does
        // not mislabel a fit that never saw it.
        calibration.poseMeasured = fittedRows.allSatisfy { rowPoseMeasured[$0] }
        // Keep the fitted points: an online update is only accepted if it does not worsen the
        // mapping on them. Stored after the fit so they are the points that produced it.
        anchorPoints = fittedRows.map { (features: rows[$0].0, target: rows[$0].1) }
        online.reset()
        guard baseline.count == FeatureLayout.count else {
            DiagnosticLog.shared.error(.calibration, "baseline_shape",
                                       ["got": baseline.count, "expected": FeatureLayout.count])
            status = "Calibrazione incompatibile con questa versione: ricalibra."
            endCalibrationActivity(savedMappingAvailable: false)
            presentCalibrationFailure(reason: "baseline incompatibile")
            return true
        }
        // The calibration exists now. Measure the movement against it, then verify.
        // The fit succeeded, so a mapping now exists. Say so before anything measures it: the
        // moving phase is only legal with a mapping, and the machine enforces that. Declaring it
        // *unverified* rather than *ready* is the honest state — it has not been checked against
        // the verification targets yet.
        setMappingState(.unverified)
        if runPursuitAfterFit, preferences.pursuitPhaseEnabled, beginPursuitPhase() { return true }
        beginVerificationStage()
        return true
    }

    /// Model selection first, then independent final verification on a different target set.
    func beginVerificationStage() {
        validation = true
        index = 0
        validationFixations = []
        validationFeatures = []
        targets = residualSelectionComplete ? CalibrationQuality.targets : CalibrationQuality.residualSelectionTargets
        target = targets[0]
        _ = enterCalibrationStage(.verifying(point: 0, total: targets.count))
        calibrationMessage = "\(residualSelectionComplete ? "Verifica indipendente" : "Selezione mappa") 1/\(targets.count) • guarda il punto"
    }

    /// Completes the validation stage once every verification point has been seen.
    /// Returns true when the flow moved on (retry, compact verification or finish).
    @discardableResult
    private func proceedToValidationEnd(_ featureCount: Int, lastTime: Double) -> Bool {
        if !residualSelectionComplete {
            buildResidualField(validationFeatures: validationFeatures)
            residualSelectionComplete = true
            beginVerificationStage()
            return true
        }
        let required = CalibrationQuality.targets.count
        let corners = Array(validationFixations.prefix(required))
        let quality = CalibrationQuality(fixations: corners)
        if let quality, retriedValidationRegion == nil, targets.count == required,
           quality.regionHitRates.filter({ $0 < 0.60 }).count == 1 {
            let weakRegion = quality.weakestRegionIndex
            retriedValidationRegion = weakRegion
            index = targets.count
            target = targets[weakRegion]
            calibrationMessage = "Ripeti solo questo punto • guarda il centro"
            stats.log("calibration_region_retry", ["region": weakRegion, "hit_rate": quality.worstRegionHitRate])
            return true
        }
        if let quality, quality.canVerifyCompact, targets.count == required,
           !preferences.preferLargeTargets {
            targets += CalibrationQuality.compactExtraTargets
            index = required
            target = targets[index]
            compactVerificationDeadline = lastTime + 25
            calibrationMessage = "Verifica tasti piccoli • guarda il punto"
            return true
        }
        finishCalibration(quality, corners: corners)
        return true
    }

    func checkCompactVerificationDeadline(now: Double) {
        guard let deadline = compactVerificationDeadline, now >= deadline else { return }
        let corners = Array(validationFixations.prefix(CalibrationQuality.targets.count))
        finishCalibration(CalibrationQuality(fixations: corners), corners: corners)
    }

    private func finishCalibration(_ quality: CalibrationQuality?, corners: [[Point]]) {
        compactVerificationDeadline = nil
        let required = CalibrationQuality.targets.count
        if let quality {
            calibration.error = quality.rmse
            layout = quality.layout
            if layout == .compact && !quality.confirmsCompact(corners: corners, extra: Array(validationFixations.dropFirst(required))) {
                layout = .spacious
            }
            precision = String(format: "RMSE %.1f%% · punto peggiore %.1f%% · oscillazione max %.1f%% · zona peggiore %.0f%%",
                               quality.rmse * 100, quality.worstError * 100, quality.worstJitter * 100, quality.worstRegionHitRate * 100)
        } else {
            layout = .unavailable
            precision = "Punti di verifica insufficienti"
        }
        if !pursuitNote.isEmpty { precision += " · " + pursuitNote }
        let comparison = CalibrationComparison(fit: anchorPoints.map { ($0.features, $0.target) }, validation: validationFeatures)
        let supportsEyes = comparison?.supportsEyeControl == true
        // The field was selected before this independent verification. Never tune it here.
        stats.log("calibration_validation", [
            "fit_error": trainingRMSE ?? -1,
            "val_rmse": round((quality?.rmse ?? 1) * 10000) / 10000,
            "worst_error": round((quality?.worstError ?? 1) * 10000) / 10000,
            "worst_region_hit_rate": quality?.worstRegionHitRate ?? 0,
            "weakest_region_index": quality?.weakestRegionIndex ?? -1,
            "worst_jitter": round((quality?.worstJitter ?? 1) * 10000) / 10000,
            "layout": String(describing: layout),
            "eyes_rmse": round((comparison?.errors[.eyes]?.rmse ?? 1) * 10000) / 10000,
            "eyes_eyelid_rmse": round((comparison?.errors[.eyesAndEyelid]?.rmse ?? 1) * 10000) / 10000,
            "pose_rmse": round((comparison?.errors[.pose]?.rmse ?? 1) * 10000) / 10000,
            "combined_rmse": round((comparison?.errors[.combined]?.rmse ?? 1) * 10000) / 10000,
            "supports_eyes": supportsEyes
        ])
        DiagnosticLog.shared.info(.calibration, "validation_result", [
            "layout": String(describing: layout),
            "supports_eyes": supportsEyes,
            "rmse": (quality?.rmse ?? 1),
            "worst_error": (quality?.worstError ?? 1),
            "worst_jitter": (quality?.worstJitter ?? 1),
            "worst_hit_rate": (quality?.worstRegionHitRate ?? 0),
            "region_hit_rates": quality?.regionHitRates ?? [],
            "fit_error": trainingRMSE ?? -1,
            "rows": rows.count
        ])
        guard layout != .unavailable && supportsEyes else {
            if layout == .unavailable {
                status = "Calibrazione non superata."
                if let quality, quality.worstRegionHitRate < 0.60 {
                    let names = ["Alto a sinistra", "Alto a destra", "Basso a sinistra", "Basso a destra", "Zona neutra"]
                    let weakest = quality.weakestRegionIndex
                    target = CalibrationQuality.targets[weakest]
                    calibrationMessage = String(format: "%@ · %.0f%% di campioni riconosciuti",
                                                names[weakest], quality.worstRegionHitRate * 100)
                } else {
                    calibrationMessage = precision + " • tieni lo sguardo fermo sul punto"
                }
            } else {
                status = "Segnale degli occhi insufficiente."
                calibrationMessage = "Guarda i punti muovendo solo gli occhi. Tieni la testa ferma, se puoi."
            }
            // The retry must close the failed flow *before* starting the new one. The first
            // version called `beginCalibration` while the calibration was still open, and
            // `beginCalibration` refuses in that case — so the retry was silently dropped and
            // the app sat on "nuova calibrazione tra 4 secondi" for ever. That is the exact
            // failure the user reported as "I cannot get past the calibration".
            endCalibrationActivity(savedMappingAvailable: false)
            calibrationFailureRates = quality?.regionHitRates ?? []
            presentCalibrationFailure(reason: supportsEyes ? "Verifica delle zone non superata" : "Segnale oculare insufficiente")
            return
        }
        // The one place a calibration becomes usable. The machine states it, so no other path
        // can declare a mapping ready by accident.
        finishCalibrationActivity()
        launchPairedFit(primaryReliability: quality?.worstRegionHitRate ?? 0)
        page = "root"
        dwell.reset()
        isDwellLocked = dwell.locked
        filter.reset()
        recent = []
        var persistenceFailed = false
        if let profile = activeCalibrationProfile {
            let saved = CalibrationStore.save(SavedCalibration(calibration: calibration, baseline: baseline,
                                                   layout: layout, precision: precision,
                                                   residualField: residualField, pursuitGainFactor: pursuitGainFactor, trainingRMSE: trainingRMSE,
                                                   extractorFingerprint: camera.profileFingerprint), for: profile)
            persistenceFailed = !saved
            if saved {
                stats.log("calibration_saved", ["layout": String(describing: layout), "val_rmse": round(calibration.error * 10000) / 10000])
            }
        }
        let layoutName = preferences.permitsCompactLayout(quality: layout) ? "Layout compatto" : "Quattro regioni"
        status = "\(layoutName) · \(precision)" + (persistenceFailed ? " · Profilo non salvato; valido solo per questa sessione." : "")
    }

    /// Builds the second mapping stage and decides whether it survives.
    ///
    /// Input: the fifty lattice fixations already collected (each saved as its measured feature
    /// mean and its target), and the five verification fixations, which were taken on different
    /// targets. Output: `residualField`, or nil with an explanation.
    ///
    /// The lattice order is the order `CalibrationQuality.calibrationGrid` produced, which the
    /// collection loop preserves: `rows` are appended in target order, and the grid is the first
    /// `side*side` targets of the session.
    private func buildResidualField(validationFeatures: [([Double], Point)]) {
        let side = 7
        let nodes = side * side
        guard rows.count >= nodes, rowWeights.count == rows.count,
              rowWeights.prefix(nodes).allSatisfy({ $0 >= 0.45 }) else {
            residualField = nil
            residualFieldNote = "griglia incompleta o con punti instabili (\(rows.count)/\(nodes))"
            return
        }
        // Predicted and target for the first `nodes` rows: the lattice, in its own order.
        var pairs: [(predicted: Point, target: Point)] = []
        pairs.reserveCapacity(nodes)
        for index in 0..<nodes {
            guard let predicted = calibration.predict(rows[index].0) else {
                residualField = nil
                residualFieldNote = "predizione non calcolabile"
                return
            }
            pairs.append((CalibrationMapping.correct(predicted, gain: pursuitGainFactor, field: nil), rows[index].1))
        }
        let xs = pairs.map(\.target.x), ys = pairs.map(\.target.y)
        guard let x0 = xs.min(), let x1 = xs.max(),
              let y0 = ys.min(), let y1 = ys.max() else {
            residualField = nil
            residualFieldNote = "estremi della griglia non calcolabili"
            return
        }
        guard var field = ResidualSurface.fit(nodes: pairs, side: side, x0: x0, x1: x1, y0: y0, y1: y1) else {
            residualField = nil
            residualFieldNote = "campo non costruibile"
            return
        }

        // Held-out evaluation. A verification fixation gives a feature mean and a target; the
        // base prediction for it is what the linear mapping says, before the field.
        var base: [Point] = [], targets: [Point] = []
        for (features, target) in validationFeatures {
            guard let predicted = calibration.predict(features) else { continue }
            base.append(CalibrationMapping.correct(predicted, gain: pursuitGainFactor, field: nil)); targets.append(target)
        }
        let verdict = ResidualFieldDecision.evaluate(base: base, target: targets, field: field)
        field.holdoutBefore = verdict.before
        field.holdoutAfter = verdict.after
        field.accepted = verdict.accepted
        if verdict.accepted {
            residualField = field
            residualFieldNote = String(format: "campo attivo · restano %.1f%% (era %.1f%%) · %@",
                                       verdict.after * 100, verdict.before * 100, verdict.reason)
        } else {
            residualField = nil
            residualFieldNote = "campo rifiutato · " + verdict.reason
        }
        DiagnosticLog.shared.info(.calibration, "residual_field", [
            "accepted": verdict.accepted,
            "before": verdict.before,
            "after": verdict.after,
            "worst_delta": verdict.worstDelta,
            "magnitude": field.magnitude,
            "reason": verdict.reason,
            "points": base.count
        ])
        stats.log("residual_field", [
            "accepted": verdict.accepted,
            "before": round(verdict.before * 10000) / 10000,
            "after": round(verdict.after * 10000) / 10000,
            "magnitude": round(field.magnitude * 10000) / 10000
        ])
    }

    /// Notes the reason a point was refused, so the retry can say what to do.
    private func calibrationPredictSpread(index: Int) -> Double {
        guard rowSpreads.indices.contains(index) else { return 0 }
        return rowSpreads[index]
    }

    /// Mean distance of each sample from the point's own mean: how settled the eye was.
    static func sampleSpread(_ observations: [Observation]) -> Double {
        guard let dims = observations.first?.features.count, observations.count > 2 else { return 0 }
        let count = Double(observations.count)
        let centre = (0..<dims).map { d in observations.map { $0.features[d] }.reduce(0, +) / count }
        let squared = observations.reduce(0.0) { total, o in
            total + (0..<dimSafely(dims)).reduce(0.0) { $0 + pow(o.features[$1] - centre[$1], 2) }
        }
        return sqrt(squared / count)
    }

    private static func dimSafely(_ n: Int) -> Int { n }

    private static func trimmedMean(_ samples: [[Double]]) -> [Double] {
        guard let dims = samples.first?.count, !samples.isEmpty else { return [] }
        let trim = samples.count >= 5 ? samples.count / 5 : 0
        return (0..<dims).map { d in
            let sorted = samples.map { $0[d] }.sorted()
            let slice = sorted.dropFirst(trim).dropLast(trim)
            return slice.reduce(0, +) / Double(slice.count)
        }
    }
}

extension Model {
    /// Offers the two-point drift check when the schedule says it is due.
    ///
    /// Measured: anchoring every five seconds cuts the bias error by more than half at moderate
    /// drift (0.0139 to 0.0088 on a random walk). The offer is never forced — it is a tile the
    /// user can ignore — and never appears mid-word, when taking the eyes off the text costs
    /// more than the drift does.
    func offerDriftAnchorIfDue(now: Double) {
        guard isReady, !calibrating, !motionActive, !guidedActive, !isPaused, !calibrationPaused,
              readiness == .ready, driftAnchor == nil, !demo else { return }
        let writing = !pending.isEmpty || page == "confirm" || page == "reply"
        guard driftSchedule.shouldAnchor(now: now, userIsWriting: writing) else { return }
        driftAnchorDue = true
    }

    func beginScheduledDriftCheck() {
        driftAnchorDue = false
        beginDriftCheck()
    }

    func postponeDriftCheck() {
        driftAnchorDue = false
        driftSchedule.markAnchored(at: ProcessInfo.processInfo.systemUptime)
        status = "Verifica rimandata."
    }
}
