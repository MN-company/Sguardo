import Foundation
import GazeCore

/// Wires `HealthMonitor` to the running app.
///
/// The monitor can already tell a healthy session from a broken one and can name the cheapest
/// repair that addresses the fault. This file is the part that actually *does* the repair, and
/// it exists separately from `Model` so the escalation logic can be tested without a camera.
///
/// Three rules from the roadmap govern everything here:
/// 1. **Never interrupt a healthy session.** The monitor only reports a fault when two
///    independent probes agree, and the repair can only run between words.
/// 2. **Every repair is bounded and declared.** The user sees one line saying what happened.
/// 3. **A repair that does not improve the measurement is undone.** Otherwise the system
///    silently drifts away from the state that was known to work.
extension Model {

    /// Called once per frame, before any decision. Cheap: four appends and a median.
    func feedHealth(_ o: Observation?, processingDelay: Double, now: Double) {
        guard !demo, foreground else { return }
        let agreed: Bool? = snappedRegion.map { region in
            lastEvidence.indices.contains(region)
                && (lastEvidence[region] >= 0.30 || lastEvidence.reduce(0, +) < 0.42)
        }
        health.observe(latencyMilliseconds: processingDelay * 1000,
                       faceFound: o != nil,
                       tremor: o == nil ? nil : tremor,
                       geometryAgreed: o == nil ? nil : agreed)
        maybeRepair(now: now)
    }

    /// Runs the repair ladder when the monitor asks for it.
    private func maybeRepair(now: Double) {
        guard health.shouldRepair(now: now) else { return }
        // Never repair in the middle of a word: the user would lose the thread and the
        // calibration samples would be taken while they are still reacting.
        guard isReady, calibrationFailure == nil, !calibrating, !motionActive, !guidedActive, driftAnchor == nil,
              pending.isEmpty, page != "confirm" else { return }
        let report = health.report()
        guard let action = repairPlanner.next(for: report) else {
            // Nothing left to try. Say so once instead of looping.
            if !repairExhausted {
                repairExhausted = true
                status = "Segnale instabile e non riparabile: controlla luce e webcam. \(report.summary)"
                stats.log("repair_exhausted", ["culprits": report.culprits.map(\.rawValue).joined(separator: ",")])
            }
            return
        }
        apply(action, for: report, now: now)
    }

    private func apply(_ action: RepairAction, for report: HealthMonitor.Report, now: Double) {
        lastRepairReport = report
        lastRepairAction = action
        lastRepairAt = now
        // Snapshot before touching anything, so a repair that does not help can be undone
        // exactly — including on disk, which is where the previous rollback failed.
        if action == .retuneSnap || action == .degradedMode {
            repairSnapshot = takeRepairSnapshot()
        }
        health.noteRepair(at: now)
        DiagnosticLog.shared.warning(.repair, "repair_started", [
            "action": String(describing: action),
            "culprits": report.culprits.map(\.rawValue),
            "scores": report.scores.mapValues { ($0 * 100).rounded() / 100 },
            "level": report.level.rawValue
        ])
        stats.log("repair_started", [
            "action": String(describing: action),
            "culprits": report.culprits.map(\.rawValue).joined(separator: ","),
            "level": report.level.rawValue,
            "cost": action.userCost
        ])
        switch action {
        case .reloadSettings:
            refreshSettings()
            status = "Segnale disturbato: ho ricaricato le impostazioni."
        case .retuneSnap:
            // In memory only: committed if the measurement improves, dropped if it does not.
            setSnapPullInMemory(max(0.55, min(0.92, snapPull + 0.04)))
            status = "Segnale disturbato: ho reso lo snap più deciso."
        case .verifyDrift:
            beginDriftCheck()
            status = "Segnale disturbato: verifico la deriva su due punti."
        case .recalibrate:
            status = "Segnale deteriorato: consigliata una nuova calibrazione da Sistema. Non parte automaticamente."
        case .retryCamera:
            showRetryTile = true
            camera.retryManually()
            status = "Webcam lenta o assente: la sto riavviando."
        case .degradedMode:
            preferences.preferLargeTargets = true
            preferences.comfort = true
            status = "Segnale inaffidabile: uso tasti grandi e fissaggi più lunghi finché non migliora."
        }
    }

    /// Called after a repair has had time to take effect.
    ///
    /// If the measured health did not improve, the repair is undone. A "fix" that does not
    /// show up in the numbers is not a fix — it is a change the user will have to live with.
    func evaluateRepairOutcome(now: Double) {
        guard let action = lastRepairAction, let before = lastRepairReport else { return }
        guard now - lastRepairAt >= 20 else { return }
        let after = health.report()
        let improved = after.level < before.level
            || (after.level == before.level && after.culprits.count < before.culprits.count)
        DiagnosticLog.shared.info(.repair, "repair_outcome", [
            "action": String(describing: action),
            "improved": improved,
            "level_before": before.level.rawValue,
            "level_after": after.level.rawValue,
            "culprits_before": before.culprits.map(\.rawValue),
            "culprits_after": after.culprits.map(\.rawValue)
        ])
        stats.log("repair_outcome", [
            "action": String(describing: action),
            "improved": improved,
            "level_before": before.level.rawValue,
            "level_after": after.level.rawValue
        ])
        if improved {
            // The change earned its place: persist it, so it survives a relaunch.
            // A successful automatic adjustment remains session-local. Only an explicit
            // change in Settings persists.
            repairSnapshot = nil
        } else if let snapshot = repairSnapshot {
            // Restore the exact values captured before the repair, in memory and on disk.
            restore(snapshot)
            repairSnapshot = nil
            status = "La riparazione non ha aiutato: ho ripristinato le impostazioni esatte."
        }
        lastRepairAction = nil
        lastRepairReport = nil
    }
}
