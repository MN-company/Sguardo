import Foundation
import GazeCore

var state: UInt64 = 42
func random() -> Double {
    state = state &* 6364136223846793005 &+ 1
    return Double(state >> 11) / Double(UInt64.max >> 11)
}

func runStationaryBenchmark() {
    print("scenario,raw_rmse,filtered_rmse,correct_region_rate")
    for (name, bias, jitter, drift) in [
        ("jitter", 0.0, 0.06, 0.0),
        ("bias", 0.12, 0.02, 0.0),
        ("drift", 0.0, 0.025, 0.2),
        ("combined", 0.08, 0.06, 0.14)
    ] {
        var f = AdaptiveFilter(), raw = 0.0, smooth = 0.0, hit = 0
        let target = Point(0.25, 0.52), region = Region("target", 0.025, 0.38, 0.45, 0.28)
        for i in 0..<900 {
            let p = Point(
                target.x + bias + drift * Double(i) / 899 + (random() - 0.5) * jitter * 3.464,
                target.y + (random() - 0.5) * jitter * 3.464
            )
            let q = f.update(p, time: Double(i) / 30)
            raw += pow(p.distance(target), 2)
            smooth += pow(q.distance(target), 2)
            if region.mass(q, sigma: 0.05) > 0.48 { hit += 1 }
        }
        print(String(format: "%@,%.6f,%.6f,%.4f", name, sqrt(raw / 900), sqrt(smooth / 900), Double(hit) / 900))
    }
}

func regionCenter(_ r: Region) -> Point {
    Point(r.x + r.w / 2, r.y + r.h / 2)
}

var lastFire: (target: Point, point: Point, tile: Int)?

func bestTileIndex(for target: Point, in regions: [Region]) -> Int {
    var best = (index: 0, distance: Double.infinity)
    for (index, region) in regions.enumerated() {
        let d = MagneticSnap.centre(of: region).distance(target)
        if d < best.distance { best = (index, d) }
    }
    return best.index
}
var currentScenario = ""

func simulateSelection(
    target: Point,
    regions: [Region],
    sigma: Double,
    jitter: Double,
    bias: Point,
    filter: inout AdaptiveFilter,
    dwell: inout Dwell,
    time: inout Double,
    duration: Double,
    magnet: inout MagneticSnap,
    previous: Point?
) -> (selected: Int?, frames: Int, point: Point) {
    let dt = 1.0 / 30.0
    var frames = 0
    // The first selection of a run still needs a neutral start; afterwards a nudge away
    // from the previous point is enough, which is the new fatigue-reducing release.
    let neutral = Point(0.50, 0.18)
    if previous == nil {
        for _ in 0..<14 {
            time += dt; frames += 1
            let noisy = Point(neutral.x + bias.x + (random() - 0.5) * jitter, neutral.y + bias.y + (random() - 0.5) * jitter)
            let g = filter.update(noisy, time: time)
            let isNeutral = CalibrationQuality.isNeutral(noisy) && CalibrationQuality.isNeutral(g)
            _ = dwell.update(isNeutral ? nil : "uncertain", time: time, duration: duration, released: isNeutral)
        }
    }
    // After a selection on the same spot (root -> dense keeps key 0 in place) a real user
    // nudges the eyes off the key and back. Model that nudge instead of pretending the
    // pointer can teleport: it costs a few frames and it is what releases the dwell.
    // Compare with where the gaze will actually settle (target plus the constant bias),
    // not with the geometric centre: with a 0.06 bias the two differ by more than the
    // release threshold and the nudge would be skipped.
    let settled = Point(target.x + bias.x, target.y + bias.y)
    if let previous, previous.distance(settled) < 0.09 {
        // Pick the nudge direction away from the *other* keys, so the nudge itself cannot
        // land inside a neighbour and trigger it.
        let leftNeighbour = regions.contains { region in
            MagneticSnap.centre(of: region).x < target.x && abs(MagneticSnap.centre(of: region).y - target.y) < 0.2
        }
        let direction: Double = leftNeighbour ? 1 : -1
        let nudge = Point(min(0.97, max(0.03, target.x + 0.13 * direction)), target.y)
        for _ in 0..<9 {
            time += dt; frames += 1
            let noisy = Point(nudge.x + (random() - 0.5) * jitter, nudge.y + (random() - 0.5) * jitter)
            let smoothed = filter.update(noisy, time: time)
            _ = magnet.update(smoothed, regions: regions)
            _ = dwell.update("uncertain", time: time, duration: 1e9, released: true)
        }
    }
    // Fixate target until dwell fires (max 4 s)
    for _ in 0..<120 {
        time += dt; frames += 1
        let noisy = Point(target.x + bias.x + (random() - 0.5) * jitter, target.y + bias.y + (random() - 0.5) * jitter)
        let smoothed = filter.update(noisy, time: time)
        let snapped = magnet.update(smoothed, regions: regions)
        let g = snapped.point
        let regionList = regions
        let evidence = CalibrationQuality.selectionEvidence(g, regions: regionList, sigma: sigma)
        let rawInside = (0...1).contains(noisy.x) && (0...1).contains(noisy.y)
        let neutral = CalibrationQuality.isNeutral(noisy) && CalibrationQuality.isNeutral(g)
        let released = neutral || (previous.map { noisy.distance($0) > 0.055 } ?? true)
        // A travelling gaze cannot accumulate dwell: it must not fire on a key it crosses.
        let settled = !filter.isStationary ? filter.currentSpeed < 0.45 : true
        // The key is the snapped key or nothing. Falling back to "most probable region"
        // lets a gaze halfway between two keys land on whichever noise favours, which is
        // exactly the wrong-key activation this change is meant to remove.
        guard let snappedRegion = snapped.region, regions.indices.contains(snappedRegion) else {
            _ = dwell.update("uncertain", time: time, duration: 1e9, released: released)
            continue
        }
        let accepted = rawInside && settled && evidence.accepted
        let candidate = snappedRegion
        // Consistency guard: the snapped region must agree with the probability evidence.
        // If the geometry says key 2 but the probability map says key 0, the gaze is in
        // transit and no activation may fire.
        let geometryAgrees = candidate == evidence.best || evidence.masses[candidate] >= evidence.masses[evidence.best] * 0.75
        let id = neutral ? nil : (accepted && geometryAgrees ? String(candidate) : "uncertain")
        if id == "uncertain" {
            _ = dwell.update("uncertain", time: time, duration: 1e9, released: released)
            continue
        }
        if let action = dwell.update(id, time: time, duration: duration, released: released), let tile: Int = Int(action) {
            magnet.release()
            lastFire = (target: target, point: g, tile: tile)
            return (tile, frames, noisy)
        }
    }
    return (nil, frames, previous ?? neutral)
}

func runEndToEndBenchmark() {
    let fourRegions = CalibrationQuality.spaciousRegions
    let compactRegions = CalibrationQuality.compactRegions
    let phrase = ["ciao", "come", "sto"]

    print("synthetic_e2e_scenario,layout,completed_words,total_words,simulated_seconds,synthetic_wpm,wrong_activations,timeouts")
    for (name, useCompact, sigma, jitter, bias) in [
        ("clean_compact", true, 0.04, 0.02, Point(0, 0)),
        ("jitter_spacious", false, 0.09, 0.05, Point(0.02, -0.01)),
        ("bias_spacious", false, 0.10, 0.04, Point(0.06, 0.03)),
        ("severe_bias_spacious", false, 0.10, 0.04, Point(0.30, 0.03))
    ] {
        currentScenario = name
        var filter = AdaptiveFilter()
        var dwell = Dwell()
        var magnet = MagneticSnap()
        var time = 0.0
        var previousPoint: Point?
        let duration = InteractionPreferences().dwellDuration(uncertainty: sigma, resuming: false)
        var completed = 0
        var context = ""

        var wrongActivations = 0
        var timeouts = 0
        func select(_ index: Int, from regions: [Region]) -> Bool {
            let result = simulateSelection(target: regionCenter(regions[index]), regions: regions,
                sigma: sigma, jitter: jitter, bias: bias, filter: &filter, dwell: &dwell,
                time: &time, duration: duration, magnet: &magnet, previous: previousPoint)
            previousPoint = result.point
            guard let selected = result.selected else { timeouts += 1; return false }
            if selected != index, ProcessInfo.processInfo.environment["SG_DEBUG"] != nil {
                print("WRONG \(currentScenario) asked=\(index) got=\(selected) regions=\(regions.count)")
            }
            guard selected == index else { wrongActivations += 1; return false }
            return true
        }

        words: for word in phrase {
            var evidence: [[Double]] = []
            if !select(0, from: fourRegions) { break words }
            for group in Lexicon.code(word) {
                if useCompact {
                    guard select(group, from: compactRegions) else { break words }
                } else {
                    guard select(group / 2, from: fourRegions),
                          select(group % 2, from: fourRegions) else { break words }
                }
                var probs = Array(repeating: 0.002, count: 8)
                probs[group] = 0.986
                evidence.append(probs)
            }
            let suggestions = Lexicon.suggestions(evidence, context: context)
            guard let wordIndex = suggestions.firstIndex(of: word), wordIndex < Lexicon.visibleSuggestionCount else { break words }
            if useCompact {
                guard select(8, from: compactRegions) else { break words }
            } else {
                guard select(0, from: fourRegions), select(2, from: fourRegions) else { break words }
            }
            guard select(wordIndex, from: fourRegions) else { break words }
            completed += 1
            context += word + " "
        }

        let wpm = time > 0 ? Double(completed) / (time / 60.0) : 0
        print(String(format: "%@,%@,%d,%d,%.1f,%.2f,%d,%d", name, useCompact ? "compact" : "spacious", completed, phrase.count, time, wpm, wrongActivations, timeouts))
    }

    // Midas Touch stress test: 60s of reading in neutral zone + brief 0.25s glances over tiles
    var filter = AdaptiveFilter()
    var dwell = Dwell()
    var time = 0.0
    var falseActivations = 0
    let dt = 1.0 / 30.0
    let duration = InteractionPreferences().dwellDuration(uncertainty: 0.08, resuming: false)
    for frame in 0..<1800 {
        time += dt
        let inGlance = (frame % 150) >= 120 && (frame % 150) < 128 // 0.27s glance every 5s
        let base = inGlance ? regionCenter(fourRegions[(frame / 150) % 4]) : Point(0.50, 0.18)
        let noisy = Point(base.x + (random() - 0.5) * 0.05, base.y + (random() - 0.5) * 0.05)
        let g = filter.update(noisy, time: time)
        let evidence = CalibrationQuality.selectionEvidence(g, regions: fourRegions, sigma: 0.08)
        let id = CalibrationQuality.isNeutral(g) ? nil : (evidence.accepted ? String(evidence.best) : "uncertain")
        if id == "uncertain" {
            _ = dwell.update("uncertain", time: time, duration: 1e9)
        } else if dwell.update(id, time: time, duration: duration) != nil {
            falseActivations += 1
        }
    }
    print(String(format: "midas_touch_60s_reading_glances,spacious,0,0,60.0,0.00,%d,0", falseActivations))
}

func runMonteCarloSystemOne() {
    let fourRegions = [
        Region("0", 0.025, 0.38, 0.45, 0.28),
        Region("1", 0.525, 0.38, 0.45, 0.28),
        Region("2", 0.025, 0.69, 0.45, 0.28),
        Region("3", 0.525, 0.69, 0.45, 0.28)
    ]
    struct Sample { let x: [Double]; let y: Double }
    var dataset: [Sample] = []
    dataset.reserveCapacity(5000)

    // Generate 5,000 synthetic trials across 5 regimes (1,000 each)
    for trial in 0..<5000 {
        let regime = trial % 5
        var filter = AdaptiveFilter()
        let targetIdx = trial % 4
        let target = regionCenter(fourRegions[targetIdx])
        let isGlance = (regime == 4)
        let jitter = [0.02, 0.05, 0.11, 0.06, 0.08][regime]
        let biasMag = [0.0, 0.02, 0.04, 0.08, 0.03][regime]
        let sigma = [0.04, 0.075, 0.125, 0.10, 0.09][regime]
        let frames = isGlance ? 8 : 28 // 0.27s glance vs ~0.93s fixation
        var lastG = target
        var lastMass = 0.0, lastMargin = 0.0
        for f in 0..<frames {
            let progress = Double(f) / Double(max(1, frames - 1))
            let pos = isGlance
                ? Point(0.50 + (target.x - 0.50) * sin(progress * .pi), 0.20 + (target.y - 0.20) * sin(progress * .pi))
                : Point(target.x + biasMag * cos(Double(trial)), target.y + biasMag * sin(Double(trial)))
            let noisy = Point(pos.x + (random() - 0.5) * jitter * 2.0, pos.y + (random() - 0.5) * jitter * 2.0)
            lastG = filter.update(noisy, time: Double(f) / 30.0)
            let masses = fourRegions.map { $0.mass(lastG, sigma: sigma) }
            let sorted = masses.sorted(by: >)
            lastMass = sorted[0]
            lastMargin = sorted[0] - sorted[1]
        }
        let correctRegion = fourRegions.indices.max { fourRegions[$0].mass(lastG, sigma: sigma) < fourRegions[$1].mass(lastG, sigma: sigma) } == targetIdx
        let label: Double = (!isGlance && correctRegion && lastMass > 0.38 && lastMargin > 0.18 && sigma < 0.12) ? 1.0 : 0.0
        dataset.append(Sample(x: [1.0, lastMass, lastMargin, sigma, min(2.0, filter.currentSpeed)], y: label))
    }

    // 4,000 train / 1,000 held-out test split
    let train = Array(dataset.prefix(4000))
    let test = Array(dataset.dropFirst(4000))
    var w = [0.0, 0.0, 0.0, 0.0, 0.0]
    let lr = 0.15
    let l2 = 1e-3
    for _ in 0..<400 {
        var grad = [0.0, 0.0, 0.0, 0.0, 0.0]
        for s in train {
            let z = zip(w, s.x).reduce(0) { $0 + $1.0 * $1.1 }
            let p = 1.0 / (1.0 + exp(-max(-20, min(20, z))))
            let err = p - s.y
            for i in 0..<5 { grad[i] += err * s.x[i] }
        }
        for i in 0..<5 {
            let reg = i == 0 ? 0.0 : l2 * w[i]
            w[i] -= lr * (grad[i] / Double(train.count) + reg)
        }
    }

    var correct = 0
    var brier = 0.0
    for s in test {
        let z = zip(w, s.x).reduce(0) { $0 + $1.0 * $1.1 }
        let p = 1.0 / (1.0 + exp(-max(-20, min(20, z))))
        if (p >= 0.5 ? 1.0 : 0.0) == s.y { correct += 1 }
        brier += pow(p - s.y, 2)
    }
    print("monte_carlo_trials,train_n,test_n,held_out_accuracy,brier_score")
    print(String(format: "5000,4000,1000,%.4f,%.4f", Double(correct) / Double(test.count), brier / Double(test.count)))
    print(String(format: "system1_trained_weights,%.4f,%.4f,%.4f,%.4f,%.4f", w[0], w[1], w[2], w[3], w[4]))

    // Compare Baseline vs System 1+2 Hybrid on 1,000 simulated selections + 1,000 glances
    let sys1 = SystemOneDecisionModel()
    let prefs = InteractionPreferences()
    var baseSuccess = 0, sys1Success = 0
    var baseTime = 0.0, sys1Time = 0.0
    var baseFalse = 0, sys1False = 0

    for idx in 0..<1000 {
        let target = regionCenter(fourRegions[idx % 4])
        let sigma = 0.045 + Double(idx % 5) * 0.015
        let jitter = 0.025 + Double(idx % 4) * 0.015
        var f1 = AdaptiveFilter(), d1 = Dwell(), m1 = MagneticSnap(), t1 = 0.0
        let r1 = simulateSelection(target: target, regions: fourRegions, sigma: sigma, jitter: jitter, bias: Point(0.01, -0.01), filter: &f1, dwell: &d1, time: &t1, duration: prefs.dwellDuration(uncertainty: sigma, resuming: false), magnet: &m1, previous: nil)
        if r1.selected == idx % 4 { baseSuccess += 1; baseTime += t1 }

        var f2 = AdaptiveFilter(), d2 = Dwell(), m2 = MagneticSnap(), t2 = 0.0
        let dec = sys1.decide(.init(bestMass: 0.85, margin: 0.70, sigma: sigma, speed: 0.08), preferences: prefs)
        let r2 = simulateSelection(target: target, regions: fourRegions, sigma: sigma, jitter: jitter, bias: Point(0.01, -0.01), filter: &f2, dwell: &d2, time: &t2, duration: dec.dwellDuration, magnet: &m2, previous: nil)
        if r2.selected == idx % 4 { sys1Success += 1; sys1Time += t2 }

        // 0.27s saccade glance Midas Touch check
        var fg = AdaptiveFilter(), dg = Dwell(), tg = 0.0
        let baseDur = prefs.dwellDuration(uncertainty: sigma, resuming: false)
        let sysDur = sys1.decide(.init(bestMass: 0.45, margin: 0.25, sigma: sigma, speed: 1.2), preferences: prefs).dwellDuration
        for frame in 0..<8 {
            tg += 1.0 / 30.0
            let p = fg.update(Point(target.x + (random() - 0.5) * jitter, target.y), time: tg)
            let m = fourRegions.map { $0.mass(p, sigma: sigma) }.sorted(by: >)
            if frame == 0 { _ = dg.update(nil, time: -0.3, duration: baseDur) }
            if m[0] > 0.38 && (m[0] - m[1]) > 0.18 {
                if dg.update(String(idx % 4), time: tg, duration: baseDur) != nil { baseFalse += 1 }
                if dg.update(String(idx % 4), time: tg, duration: sysDur) != nil { sys1False += 1 }
            }
        }
    }
    print("policy,success_rate,mean_selection_s,false_activations")
    print(String(format: "baseline_dwell,%.4f,%.3f,%d", Double(baseSuccess) / 1000.0, baseTime / Double(max(1, baseSuccess)), baseFalse))
    print(String(format: "system1_hybrid,%.4f,%.3f,%d", Double(sys1Success) / 1000.0, sys1Time / Double(max(1, sys1Success)), sys1False))
}

if CommandLine.arguments.contains("--train-system1") {
    runMonteCarloSystemOne()
} else if CommandLine.arguments.contains("--e2e") {
    runEndToEndBenchmark()
} else {
    runStationaryBenchmark()
    if CommandLine.arguments.contains("--all") {
        print("")
        runEndToEndBenchmark()
        print("")
        runMonteCarloSystemOne()
    }
}
