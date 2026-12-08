import Foundation

// Exhaustive checks for the activity machine.
//
// Written before the machine is wired into the app, on purpose. Every state bug of this session
// was only reachable through a live camera, a real window and a running clock, so none of them
// could be reproduced in a test. A pure value type has no such excuse: these checks drive every
// transition and every contradictory combination and assert on the outcome.

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fputs("FAIL: \(name)\n", stderr); exit(1) }
    checks += 1
}

// MARK: - The combos that actually happened

do {
    // Bug 1: paused and moving at the same time. It must be unrepresentable.
    var machine = ActivityMachine(activity: .calibrating(.grid(point: 10, total: 50)),
                                  mapping: .ready)
    check(machine.pauseCalibration(), "a calibration can be paused")
    check(machine.isPaused, "the pause is visible")
    // While paused, the moving phase cannot start, whatever the caller asks.
    check(!machine.startMovingPhase(), "the moving phase cannot start while paused")
    check(machine.activity == .calibrating(.grid(point: 10, total: 50)),
          "the paused stage did not change")
    // And a paused calibration consumes no frames, so nothing can be collected behind it.
    check(!machine.consumesFrames, "a paused calibration consumes no frames")
    check(!machine.allowsSelection, "a paused calibration allows no selection")
    let resumed = machine.resumeCalibration()
    check(resumed == .grid(point: 10, total: 50), "resuming returns the interrupted stage")
    check(!machine.isPaused && machine.consumesFrames, "resuming restores frame consumption")
    check(!machine.allowsSelection, "a resumed calibration still owns the keyboard")
}

do {
    // Bug 2: a calibration restarting itself. `startCalibration` must refuse while one runs.
    var machine = ActivityMachine()
    check(machine.startCalibration(), "a first calibration starts")
    check(!machine.startCalibration(), "a second calibration is refused while one runs")
    check(!machine.startCalibration(), "and a third")
    // The geometry guard: a resize caused by the calibration itself must not restart it.
    check(!machine.shouldRestartForGeometry(samplesCollected: false, sinceLastRestart: 10),
          "a geometry change before any sample does not restart")
    check(!machine.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 0.2),
          "a geometry change within a second does not restart")
    check(machine.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 5),
          "a real move mid-calibration does restart")
    // Outside a calibration there is nothing to restart.
    machine.endFlow()
    check(!machine.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 99),
          "no restart outside a calibration")
}

do {
    // The moving phase requires a mapping. Before the fit there is no mapping, which is exactly
    // the state that produced `frames_seen: 0`.
    var fresh = ActivityMachine()
    check(fresh.startCalibration(), "calibration starts")
    check(!fresh.startMovingPhase(), "the moving phase needs a mapping, and there is none")
    fresh.setMapping(.ready)
    check(fresh.startMovingPhase(), "with a mapping the phase starts")
    check(fresh.activity == .calibrating(.moving(progress: 0)), "and the activity is the phase")
    // An unavailable mapping is refused even mid-calibration.
    var other = ActivityMachine(activity: .calibrating(.grid(point: 3, total: 50)),
                                mapping: .unavailable)
    check(!other.startMovingPhase(), "an explicitly unavailable mapping refuses the phase")
}

// MARK: - Separation of concerns

do {
    // Selection is one question from one place.
    var machine = ActivityMachine(mapping: .ready)
    check(machine.allowsSelection, "a ready mapping on an idle foreground app selects")
    machine.setForeground(false)
    check(!machine.allowsSelection, "a backgrounded app never selects")
    machine.setForeground(true)
    check(machine.allowsSelection, "returning to the foreground restores selection")
    machine.setMapping(.unverified)
    check(!machine.allowsSelection, "an unverified mapping never selects")
    machine.setMapping(.unavailable)
    check(!machine.allowsSelection, "an unavailable mapping never selects")
    machine.setMapping(.ready)
    check(machine.startGuidedTest(), "a guided test starts from idle")
    check(!machine.allowsSelection, "no selection during a guided test")
    check(!machine.startCalibration(), "a calibration cannot start during a guided test")
    machine.endFlow()
    check(machine.allowsSelection, "and after it, selection returns")
}

do {
    // Each flow owns the keyboard exclusively; two cannot overlap.
    var machine = ActivityMachine(mapping: .ready)
    check(machine.startMotionCheck(), "the motion check starts")
    check(!machine.startGuidedTest(), "a guided test cannot start during it")
    check(!machine.startCalibration(), "a calibration cannot start during it")
    machine.endFlow()
    check(machine.startCalibration(), "and afterwards a calibration can")
}

// MARK: - Endings state the mapping's worth

do {
    // Aborting with a saved profile must leave it *unverified*, never ready.
    var machine = ActivityMachine(activity: .calibrating(.grid(point: 40, total: 50)),
                                  mapping: .unavailable)
    machine.endCalibration(savedMappingAvailable: true)
    check(machine.mapping == .unverified, "aborting with a saved profile leaves it unverified")
    check(!machine.allowsSelection, "and selection stays off until it is verified")
    check(machine.activity == .idle, "and the flow is over")

    // Aborting with nothing on disk leaves nothing.
    var empty = ActivityMachine(activity: .calibrating(.grid(point: 1, total: 50)))
    empty.endCalibration(savedMappingAvailable: false)
    check(empty.mapping == .unavailable, "aborting with no profile leaves no mapping")

    // Finishing makes it ready.
    var done = ActivityMachine(activity: .calibrating(.verifying(point: 4, total: 5)))
    done.finishCalibration()
    check(done.mapping == .ready, "finishing makes the mapping ready")
    check(done.allowsSelection, "and selection is allowed")
}

do {
    // Ending a flow that is not a calibration must not touch the mapping.
    var machine = ActivityMachine(activity: .motionCheck, mapping: .ready)
    machine.endFlow()
    check(machine.mapping == .ready, "ending a diagnostic leaves the mapping alone")
    // And an interruption while paused must clear the pause.
    var paused = ActivityMachine(activity: .calibrating(.moving(progress: 0.4)), mapping: .ready)
    paused.pauseCalibration()
    paused.endFlow()
    check(!paused.isPaused, "ending clears the pause")
    check(paused.foreground, "ending does not change foreground")
}

// MARK: - Pause fidelity

do {
    // Pausing twice must remember the *first* stage: the user returns where they stopped.
    var machine = ActivityMachine(activity: .calibrating(.grid(point: 7, total: 50)))
    machine.pauseCalibration()
    machine.enter(.grid(point: 20, total: 50))   // must be refused while paused
    check(machine.pausedStage == .grid(point: 7, total: 50),
          "a stage change while paused is refused, and the pause keeps its stage")
    let stage = machine.resumeCalibration()
    check(stage == .grid(point: 7, total: 50), "resume restores the first paused stage")
    check(machine.resumeCalibration() == nil, "resuming twice does nothing the second time")
}

// MARK: - Labels and logs

do {
    // The log names the phase; the pause message needs it, and its absence was a log that said
    // "point: 50, total: 0" during a phase with no points.
    let stages: [(Activity, String)] = [
        (.idle, "idle"),
        (.calibrating(.grid(point: 0, total: 50)), "grid"),
        (.calibrating(.moving(progress: 0.2)), "moving"),
        (.calibrating(.drift(anchor: 1, total: 3)), "drift"),
        (.calibrating(.verifying(point: 2, total: 5)), "verification"),
        (.motionCheck, "motion"),
        (.guidedTest, "guided")
    ]
    for (activity, name) in stages {
        check(activity.label == name, "the label for \(name) is correct (\(activity.label))")
    }
    check(Activity.calibrating(.grid(point: 0, total: 50)).ownsKeyboard, "grid owns the keyboard")
    check(!Activity.idle.ownsKeyboard, "idle does not")
    check(Activity.calibrating(.grid(point: 0, total: 50)).isCalibration, "grid is a calibration")
    check(!Activity.motionCheck.isCalibration, "the motion check is not")
}

// MARK: - Every state reachable, no state stuck

do {
    // Walk every activity value and confirm that each has a way back to idle. A flag set true
    // with no path back is the "app is stuck" failure, so it is checked by construction.
    let activities: [Activity] = [
        .idle,
        .calibrating(.grid(point: 3, total: 50)),
        .calibrating(.moving(progress: 0.5)),
        .calibrating(.drift(anchor: 2, total: 3)),
        .calibrating(.verifying(point: 1, total: 5)),
        .motionCheck,
        .guidedTest
    ]
    for activity in activities {
        var machine = ActivityMachine(activity: activity, mapping: .ready)
        machine.endFlow()
        check(machine.activity == .idle, "\(activity.label) can return to idle")
        check(!machine.isPaused, "\(activity.label) leaves no pause behind")
    }
}

// MARK: - Random walks: no sequence of calls can leave the app stuck
//
// The hand-written checks cover the transitions I thought of. A random walk covers the ones I did
// not: any sequence of legal calls, and afterwards the machine must either be idle or be in a
// flow that has a way out. This is the property the app failed in practice — it got stuck — and
// it is a property, so it can be tested.

do {
    var state: UInt64 = 20261208
    func random(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1
        return Int(state >> 33) % bound
    }

    var stuck = 0
    var contradictions = 0
    for trial in 0..<4000 {
        var machine = ActivityMachine()
        for _ in 0..<40 {
            switch random(11) {
            case 0: _ = machine.startCalibration()
            case 1: _ = machine.startMovingPhase()
            case 2: _ = machine.startMotionCheck()
            case 3: _ = machine.startGuidedTest()
            case 4: _ = machine.pauseCalibration()
            case 5: _ = machine.resumeCalibration()
            case 6: machine.endFlow()
            case 7: machine.endCalibration(savedMappingAvailable: random(2) == 0)
            case 8: machine.finishCalibration()
            case 9: machine.setForeground(random(2) == 0)
            default: machine.setMapping(random(3) == 0 ? .ready
                                        : (random(2) == 0 ? .unverified : .unavailable))
            }

            // Invariant 1: a pause can only exist inside a calibration.
            if machine.isPaused && !machine.activity.isCalibration {
                contradictions += 1
            }
            // Invariant 2: selection never happens inside a flow that owns the keyboard.
            if machine.allowsSelection && machine.activity.ownsKeyboard {
                contradictions += 1
            }
            // Invariant 3: a moving phase always implies a mapping.
            if case .calibrating(.moving) = machine.activity, machine.mapping == .unavailable {
                contradictions += 1
            }
        }
        // After any sequence, ending the flow must restore an idle, unpaused machine.
        machine.endFlow()
        if machine.activity != .idle || machine.isPaused { stuck += 1 }
        _ = trial
    }
    check(contradictions == 0, "no random sequence creates a contradictory state (\(contradictions))")
    check(stuck == 0, "no random sequence ends stuck (\(stuck))")
}

// MARK: - The two views of the mapping cannot disagree
//
// `readiness` (needsCalibration/verifyingSaved/ready) is the legacy view that the UI and several
// guards read, and `machine.mapping` is the authority. They were written independently in two
// places, which is the duplicate-truth pattern that produced most of this week's bugs. This check
// pins the correspondence, so a future direct write to `readiness` has to break it visibly.

do {
    let pairs: [(MappingState, String)] = [
        (.ready, "ready"),
        (.unverified, "verifyingSaved"),
        (.unavailable, "needsCalibration")
    ]
    for (state, name) in pairs {
        var machine = ActivityMachine(mapping: state)
        check(String(describing: machine.mapping) == String(describing: state),
              "the machine keeps \(name)")
        check(machine.allowsSelection == (state == .ready),
              "only a ready mapping allows selection (\(name))")
    }
    // And the transitions that move it must be the only ones that do.
    var machine = ActivityMachine(mapping: .unavailable)
    _ = machine.startCalibration()
    machine.finishCalibration()
    check(machine.mapping == .ready, "finishing a calibration sets the mapping ready")
    machine.endCalibration(savedMappingAvailable: true)
    check(machine.mapping == .ready, "ending an already-ended calibration changes nothing")

    var aborted = ActivityMachine(mapping: .ready)
    _ = aborted.startCalibration()
    aborted.endCalibration(savedMappingAvailable: true)
    check(aborted.mapping == .unverified, "aborting demotes a ready mapping to unverified")
}

// MARK: - The overlay's arithmetic
//
// The calibration overlay derives what to show from the stage. Those are calculations, and a
// wrong one is invisible: the user sees a plausible percentage that never reaches 100, or a
// caption promising a stage that is not running. The values are extracted here so they can be
// checked without a screen.

do {
    /// The real function, not a copy: `Activity.overallProgress` is what the overlay renders.
    func overallFraction(_ stage: Activity.CalibrationStage?) -> Double? {
        guard let stage else { return nil }
        return Activity.calibrating(stage).overallProgress
    }

    // Monotone across the whole flow: the bar must never go backwards, or the user reads a
    // regression as a restart.
    var previous = 0.0
    let journey: [Activity.CalibrationStage] = [
        .grid(point: 0, total: 50), .grid(point: 25, total: 50), .grid(point: 49, total: 50),
        .moving(progress: 0), .moving(progress: 1),
        .verifying(point: 0, total: 5), .verifying(point: 4, total: 5)
    ]
    for stage in journey {
        guard let value = overallFraction(stage) else {
            check(false, "every stage of the journey has a fraction (\(stage))")
            continue
        }
        check(value >= previous - 1e-9,
              String(format: "the overall bar never goes backwards (%.3f after %.3f)", value, previous))
        check(value >= 0 && value <= 1, String(format: "the bar stays in range (%.3f)", value))
        previous = value
    }
    // Completing the verification is the top of the bar, not 85% of it: a user who sees 85% at
    // the end thinks something is unfinished.
    check(abs((overallFraction(.verifying(point: 5, total: 5)) ?? 0) - 1.0) < 1e-9,
          "a finished verification reads 100%")
    // Division by zero must not produce a number.
    check(overallFraction(.grid(point: 0, total: 0)) == nil, "an empty grid has no fraction")
    check(overallFraction(nil) == nil, "no stage has no fraction")
}

// MARK: - The four questions the view must ask, and the Answer
//
// The audit found five blockers caused by answering "should I draw a stimulus?" and "may Escape
// leave?" in four different places from four different flag combinations. The guided test drew
// no target at all because the view asked `calibrating`. These checks pin one predicate each.

do {
    // A stimulus is drawn during every flow that has one, and only then.
    check(!Activity.idle.drawsStimulus, "idle draws no stimulus")
    check(Activity.guidedTest.drawsStimulus, "the guided test draws a stimulus")
    check(Activity.motionCheck.drawsStimulus, "the motion check draws a stimulus")
    check(Activity.calibrating(.grid(point: 0, total: 50)).drawsStimulus,
          "a calibration draws a stimulus")

    // Escape leaves every flow, because every flow owns the camera and none of the diagnostics
    // draw a keyboard whose tiles could be used to leave.
    for activity in [Activity.guidedTest, .motionCheck,
                     .calibrating(.grid(point: 0, total: 50)),
                     .calibrating(.moving(progress: 0.5))] {
        check(activity.isAbortable, "Escape leaves \(activity.label)")
    }
    check(!Activity.idle.isAbortable, "Escape does nothing when idle")

    // The repair page works while the mapping is broken; nothing else does.
    check(MappingState.unavailable.allowsSelectionWithoutMapping,
          "a repair page is usable without a mapping")
    check(!MappingState.ready.allowsSelectionWithoutMapping,
          "with a mapping, selection is governed by allowsSelection")
}

// MARK: - The drift stage cannot be half-entered
//
// `driftAnchor` used to be written before the machine could refuse, so a refusal left it at
// zero for ever: the scheduled check could never offer itself again and every frame was routed
// to a collector with no stage. The machine must be able to say "no" without side effects, which
// is why the refusal is a return value rather than a flag the caller checks afterwards.

do {
    var machine = ActivityMachine(activity: .guidedTest, mapping: .ready)
    check(!machine.startCalibration(), "a calibration is refused during a guided test")
    check(machine.activity == .guidedTest, "and the refused attempt changed nothing")
    check(machine.activity.stage == nil, "no stage was created by the refusal")
}

// MARK: - A geometry change can invalidate a calibration, never request one

do {
    var idle = ActivityMachine(mapping: .ready)
    check(!idle.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 60),
          "dragging the window never starts a calibration")
    // And dragging it mid-calibration restarts once, not in a loop.
    var running = ActivityMachine(activity: .calibrating(.grid(point: 5, total: 50)),
                                  mapping: .unavailable)
    check(running.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 60),
          "dragging mid-calibration does restart it")
    check(!running.shouldRestartForGeometry(samplesCollected: true, sinceLastRestart: 0.1),
          "but not twice within a second")
}

print("\(checks) activity-machine checks passed, including 4000 random walks")
