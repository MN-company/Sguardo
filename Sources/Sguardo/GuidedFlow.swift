import Foundation
import GazeCore

/// Runs the guided test through the real pipeline. The timed phases sum to about 43 s
/// before the writing stage; the feature was named "90 seconds" and the number was wrong.
///
/// The orchestration lives here, not in the engine, because the phases need the live model:
/// static targets need the calibrated gaze, pursuit needs raw predictions with timestamps,
/// reading needs the real dwell, and writing needs the real keyboard. `GuidedTest` computes the
/// numbers; this file decides what the user sees and when a phase ends.
extension Model {

    func beginGuidedTest() {
        guard !demo else {
            status = "La prova guidata richiede la webcam."
            return
        }
        // Without a verified calibration `calibration.predict` returns nil, no sample reaches
        // the test, and it would conclude "segnale instabile" — blaming the signal for a
        // missing mapping. Say what is actually missing.
        guard isReady else {
            status = "Serve prima una calibrazione verificata. La prova misura il tracking, non lo sostituisce."
            DiagnosticLog.shared.warning(.session, "guided_test_needs_calibration",
                                         ["readiness": String(describing: readiness)])
            return
        }
        guidedReport = nil
        guidedStaticSamples = []
        guidedPursuitSamples = []
        guidedFalseActivations = 0
        guidedPhaseIndex = 0
        guidedPhaseStart = nil
        guidedTarget = GuidedTest.staticTargets[0]
        guard beginGuidedActivity() else { return }
        page = "guided"
        calibrationMessage = GuidedTest.Phase.staticAccuracy.instruction
        DiagnosticLog.shared.info(.session, "guided_test_started",
                                  ["layout": String(describing: layout),
                                   "tracker": camera.usesExperimentalIris ? "mediapipe" : "vision"])
    }

    /// Called for every accepted observation while the guided test runs.
    ///
    /// One destination per frame, and the phase decides which collector receives it. The dwell
    /// is *not* reset between phases: the reading phase depends on its real behaviour.
    func collectGuided(_ raw: Point, time: Double) {
        guard guidedActive, GuidedTest.Phase.allCases.indices.contains(guidedPhaseIndex) else { return }
        let phase = GuidedTest.Phase.allCases[guidedPhaseIndex]
        switch phase {
        case .staticAccuracy:
            collectGuidedStatic(raw, time: time)
        case .pursuit:
            collectGuidedPursuit(raw, time: time)
        case .reading:
            // Reading is measured by the dwell itself: any activation is a false touch.
            // `lastActivated` is set by `Dwell` when a fixation completes and cleared when the
            // gaze leaves the key. During reading, the first sight of it is a false positive.
            if let fired = dwell.lastActivated, fired != guidedLastCountedActivation {
                guidedLastCountedActivation = fired
                guidedFalseActivations += 1
                DiagnosticLog.shared.warning(.decision, "guided_false_activation",
                                             ["count": guidedFalseActivations])
            }
            // The phase must END. It had no completion path at all: it counted false touches
            // and returned, so the guided test never reached writing, `report` was never built,
            // and the only exit was a tile that this flow does not draw. A duration is what
            // finishing means for a phase that measures a rate rather than a target.
            if let start = guidedReadingStart {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let total = GuidedTest.Phase.reading.nominalDuration
                calibrationProgress = min(1, elapsed / total)
                if elapsed >= total {
                    calibrationProgress = 0
                    advanceGuidedPhase()
                }
            }
        case .writing:
            // Writing is measured by the composition, not here.
            break
        }
    }

    private func collectGuidedStatic(_ raw: Point, time: Double) {
        if guidedPhaseStart == nil { guidedPhaseStart = time }
        let elapsed = time - (guidedPhaseStart ?? time)
        let perTarget = GuidedTest.staticSettle + GuidedTest.staticHold
        let index = min(GuidedTest.staticTargets.count - 1, Int(elapsed / perTarget))
        guidedTarget = GuidedTest.staticTargets[index]

        // Skip the settling frames: the eye is still arriving, and including them would
        // measure the saccade instead of the fixation.
        let withinTarget = elapsed - Double(index) * perTarget
        if withinTarget > GuidedTest.staticSettle,
           guidedStaticSamples.indices.contains(index) == false {
            guidedStaticSamples.append(.init(target: guidedTarget, reported: []))
        } else if guidedStaticSamples.isEmpty {
            guidedStaticSamples.append(.init(target: guidedTarget, reported: []))
        }
        if withinTarget > GuidedTest.staticSettle,
           guidedStaticSamples.indices.contains(index) {
            guidedStaticSamples[index].reported.append(raw)
        }
        calibrationProgress = min(1, elapsed / Double(GuidedTest.staticTargets.count) / perTarget)

        if index >= GuidedTest.staticTargets.count - 1, withinTarget >= perTarget {
            advanceGuidedPhase()
        }
    }

    private func collectGuidedPursuit(_ raw: Point, time: Double) {
        if guidedPhaseStart == nil { guidedPhaseStart = time }
        let elapsed = time - (guidedPhaseStart ?? time)
        // Sweeps run back to back, separated by a short pause. The sweep's own clock starts at
        // its first frame, which is what the estimator needs.
        var cursor = elapsed
        for (index, sweep) in GuidedTest.pursuitSweeps.enumerated() {
            if cursor <= sweep.duration {
                let progress = cursor / sweep.duration
                guidedTarget = Point(sweep.from.x + (sweep.to.x - sweep.from.x) * progress,
                                     sweep.from.y + (sweep.to.y - sweep.from.y) * progress)
                guidedPursuitSamples.append(.init(phase: index, target: guidedTarget,
                                                  reported: raw, time: cursor))
                calibrationProgress = min(1, elapsed / totalPursuitDuration)
                return
            }
            cursor -= sweep.duration + GuidedTest.pursuitPause
        }
        advanceGuidedPhase()
    }

    private var totalPursuitDuration: Double {
        GuidedTest.pursuitSweeps.reduce(0) { $0 + $1.duration + GuidedTest.pursuitPause }
    }

    private func advanceGuidedPhase() {
        guidedPhaseIndex += 1
        guidedPhaseStart = nil
        calibrationProgress = 0
        guard guidedPhaseIndex < GuidedTest.Phase.allCases.count else {
            finishGuidedTest()
            return
        }
        let phase = GuidedTest.Phase.allCases[guidedPhaseIndex]
        calibrationMessage = phase.instruction
        DiagnosticLog.shared.info(.session, "guided_phase", ["phase": phase.rawValue])
        if phase == .reading { guidedReadingStart = ProcessInfo.processInfo.systemUptime }
        if phase == .writing {
            guidedWritingStart = ProcessInfo.processInfo.systemUptime
            guidedWritingCharsAtStart = text.count
            // The real keyboard, with a phrase the user can actually compose.
            page = "root"
        }
    }

    /// Ends the test and produces the numeric report.
    func finishGuidedTest() {
        guard guidedActive else { return }
        endActivity()
        page = "guided"
        let readingSeconds = guidedReadingStart.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        let writingSeconds = guidedWritingStart.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        let report = GuidedTest.evaluate(
            staticSamples: guidedStaticSamples,
            pursuitSamples: guidedPursuitSamples,
            falseActivations: guidedFalseActivations,
            readingSeconds: readingSeconds,
            charactersWritten: text.count,
            actions: guidedActions,
            writingSeconds: writingSeconds,
            buildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
            tracker: camera.usesExperimentalIris ? "mediapipe" : "vision",
            layout: String(describing: layout))
        guidedReport = report
        status = report.verdict
        DiagnosticLog.shared.info(.session, "guided_test_finished", [
            "mean_error": report.staticResult.meanError,
            "worst_error": report.staticResult.worstError,
            "jitter": report.staticResult.jitter,
            "lag_ms": report.pursuitResult.lagMilliseconds,
            "followed": report.pursuitResult.followed,
            "false_activations": report.falseActivations,
            "actions_per_char": report.actionsPerCharacter
        ])
    }

    func cancelGuidedTest() {
        endActivity()
        page = "root"
        status = "Prova guidata annullata."
    }

    /// Writes the numeric report next to the logs, on request only.
    func exportGuidedReport() {
        guard let report = guidedReport else { return }
        let folder = DiagnosticLog.shared.directory
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Sguardo")
        let url = folder.appendingPathComponent("guided-test.csv")
        do {
            try Data(report.csv.utf8).write(to: url, options: .atomic)
            status = "Riepilogo salvato in \(url.path)"
            DiagnosticLog.shared.info(.session, "guided_report_exported", ["path": url.path])
        } catch {
            DiagnosticLog.shared.failure(.session, "guided_export_failed", error)
            status = "Non riesco a salvare il riepilogo."
        }
    }
}