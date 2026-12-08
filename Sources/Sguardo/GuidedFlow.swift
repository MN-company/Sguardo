import Foundation
import GazeCore

extension Model {
    func beginGuidedTest() {
        guard !demo, isReady, foreground, !isPaused else {
            status = "Serve una calibrazione verificata e la tastiera attiva."
            return
        }
        guard beginGuidedActivity() else { return }
        guidedReport = nil
        let trial = ScienceTrial(compact: preferences.permitsCompactLayout(quality: layout),
                                 start: ProcessInfo.processInfo.systemUptime)
        scienceTrial = trial; scienceStage = trial.stage; scienceKeyCount = trial.keyCount
        page = "guided"; calibrationProgress = 0
        scienceClock?.cancel()
        scienceClock = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self, self.guidedActive else { return }
                self.advanceScience(now: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    func collectScience(_ point: Point?, time: Double) {
        scienceTrial?.observe(time: time, point: point, calibrationError: calibration.error)
    }

    private func advanceScience(now: Double) {
        guard guidedActive, isReady, foreground else { cancelGuidedTest(); return }
        scienceTrial?.advance(now: now)
        guard let trial = scienceTrial else { cancelGuidedTest(); return }
        if scienceStage != trial.stage { scienceStage = trial.stage }
        calibrationProgress = trial.fraction(now: now)
        if trial.stage == .finished { finishGuidedTest() }
    }

    func finishGuidedTest() {
        guard guidedActive, let report = scienceTrial?.report() else { return }
        scienceClock?.cancel(); scienceClock = nil; scienceTrial = nil
        endActivity(); resetTracking()
        guidedReport = report; page = "guided"; calibrationProgress = 0
        status = report.sufficientCoverage ? "Confronto completato. Salva il report numerico." :
            "Copertura insufficiente: confronto non conclusivo. Salva comunque il report."
        DiagnosticLog.shared.info(.session,"science_trial_finished",[
            "valid": report.sufficientCoverage, "usable_fraction": report.validTimeFraction,
            "samples": report.validFrames, "frames_seen": report.deliveredFrames,
            "target_trials": report.targetTrials,
            "baseline_correct": report.baseline.correctTrials, "previous_correct": report.previous.correctTrials,
            "science_correct": report.science.correctTrials,
            "baseline_false": report.baseline.readingActivations, "previous_false": report.previous.readingActivations,
            "science_false": report.science.readingActivations
        ])
    }

    func cancelGuidedTest() {
        scienceClock?.cancel(); scienceClock = nil; scienceTrial = nil
        endActivity(); resetTracking(); page = "root"; calibrationProgress = 0
        status = "Confronto annullato."
    }

    func exportGuidedReport() {
        guard let report = guidedReport else { return }
        let folder = DiagnosticLog.shared.directory
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Sguardo")
        let name = "science-trial-" + UUID().uuidString + ".json"
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(report).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            status = "Confronto salvato in \(url.path)"
        } catch {
            DiagnosticLog.shared.failure(.session,"science_export_failed",error)
            status = "Impossibile salvare il confronto."
        }
    }
}
