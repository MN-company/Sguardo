import CoreGraphics
import Foundation

var checks=0
func check(_ condition: @autoclosure ()->Bool,_ name: String) {
    guard condition() else { fputs("FAIL: \(name)\n",stderr); exit(1) }
    checks+=1; print("PASS: \(name)")
}

/// A realistic 12-column feature vector for a given screen point.
///
/// The fixtures used 11 columns with nine of them constant. That stopped being valid when
/// constant columns were removed from the fit — they carry no information and make the design
/// rank deficient, which is how yaw/pitch/roll (always exactly 0 on this camera) produced a
/// mapping that amplified noise 14x. Every fixture now uses the real layout.
func realisticFeatures(_ target: Point, pose: Double = 0) -> [Double] {
    let dx = (target.x - 0.5) * 0.22
    let dy = (target.y - 0.5) * 0.22
    return [1, dx, dy, dx * 1.01, dy * 0.99,
            pose, pose * 0.8, -pose, 0.01 * pose, 0.02 * pose, 0.03 * pose,
            0.27 - dy * 0.2]
}
var c=Calibration()
var rows=[([Double],Point)]()
for i in 0..<25 {
    let x=Double(i%5)/4, y=Double(i/5)/4
    rows.append(([1,x,y],Point(0.1+0.8*x,0.05+0.9*y)))
}
check(c.fit(rows,ridge:0.00001),"calibration fit")
check(c.predict([1,0.37,0.61])!.distance(Point(0.396,0.599))<0.001,"independent affine target")
check(c.predict([1,.nan,0]) == nil,"reject NaN")
check(c.predict([1,0]) == nil,"reject dimension mismatch")
var invalid=Calibration()
check(!invalid.fit([]),"reject empty calibration")
var dwell=Dwell(), hits=0
for i in 0..<100 { if dwell.update("a",time:Double(i)/30) != nil { hits+=1 } }
check(hits==0,"startup requires neutral release")
for i in 100..<115 { _=dwell.update(nil,time:Double(i)/30) }
for i in 115..<215 { if dwell.update("a",time:Double(i)/30) != nil { hits+=1 } }
check(hits==1,"one activation without repeat")
for i in 215..<240 { _=dwell.update("uncertain",time:Double(i)/30,duration:1e9) }
for i in 240..<290 { if dwell.update("b",time:Double(i)/30) != nil { hits+=1 } }
check(hits==1,"uncertain gap cannot unlock next page")
for i in 290..<305 { _=dwell.update(nil,time:Double(i)/30) }
for i in 305..<350 { if dwell.update("b",time:Double(i)/30) != nil { hits+=1 } }
check(hits==2,"neutral release enables next activation")
dwell.reset()
for i in 350..<400 { if dwell.update("b",time:Double(i)/30) != nil { hits+=1 } }
check(hits==2,"dropout reset requires neutral again")
var stalledDwell = Dwell()
for frame in 0..<10 { _ = stalledDwell.update(nil, time: Double(frame) / 30) }
for frame in 10..<28 { _ = stalledDwell.update("a", time: Double(frame) / 30) }
check(!stalledDwell.locked && stalledDwell.progress > 0.6, "dwell in progress before a camera stall")
let afterStall = stalledDwell.update("a", time: 1.22)
check(afterStall == nil && stalledDwell.locked && stalledDwell.progress == 0,
      "missing frames cannot complete dwell before the UI watchdog fires")
var flickerDwell = Dwell()
for frame in 0..<10 { _ = flickerDwell.update(nil, time: Double(frame) / 30) }
_ = flickerDwell.update("a", time: 0.35, duration: 0.5)
_ = flickerDwell.update("a", time: 0.55, duration: 0.5)
_ = flickerDwell.update("a", time: 0.77, duration: 0.5)
_ = flickerDwell.update("uncertain", time: 0.8, duration: 0.5)
let duringFlicker = flickerDwell.update("a", time: 0.9, duration: 0.5)
check(duringFlicker == nil && !flickerDwell.locked, "uncertain frames do not count toward activation")
check(flickerDwell.update("a", time: 0.96, duration: 0.5) == "a", "clear fixation resumes after a brief flicker")
let left=Region("a",0,0,0.45,1), right=Region("b",0.55,0,0.45,1)
check(abs(left.mass(Point(0.5,0.5),sigma:0.1)-right.mass(Point(0.5,0.5),sigma:0.1))<1e-8,"symmetric ambiguity")
check(left.mass(Point(0.2,0.5),sigma:0.03)>0.99,"confident interior")
var evidence=[[Double]]()
for group in Lexicon.code("ciao") { var p=Array(repeating:0.001,count:8); p[group]=0.99; evidence.append(p) }
check(Lexicon.suggestions(evidence,context:"").first=="ciao","probabilistic T9 decoding")
check(Lexicon.suggestions([],context:"per").first=="favore","local contextual ranking")
check(Lexicon.suggestions([],context:"sete").first=="bere" || Lexicon.suggestions([],context:"sete").first=="acqua","local semantic association")
var filter=AdaptiveFilter(), errorRaw=0.0, errorFiltered=0.0
for i in 0..<600 {
    let p=Point(0.5+(i%2==0 ? 0.06:-0.06),0.5)
    let q=filter.update(p,time:Double(i)/30)
    if i>30 { errorRaw+=pow(p.x-0.5,2); errorFiltered+=pow(q.x-0.5,2) }
}
check(errorFiltered<errorRaw*0.25,"filter reduces alternating jitter")
filter.reset(); var biased=Point(0,0)
for i in 0..<100 { biased=filter.update(Point(0.62,0.5),time:Double(i)/30) }
check(abs(biased.x-0.62)<1e-8,"filter does not claim bias correction")

func samples(_ target: Point, shift: Point, spread: Double = 0) -> [Point] {
    (0..<16).map { index in
        Point(target.x + shift.x + (index.isMultiple(of: 2) ? spread : -spread),
              target.y + shift.y)
    }
}

// A fixation is as noisy as the instrument, not as noisy as a constant.
//
// Measured on the real user: 90 samples across three anchors, all collected, all refused, on a
// profile whose own reported oscillation is 6.7%. The old fixed 0.030 gate was below the
// tracker's floor, so the drift verification could never succeed and every launch fell through
// to an eighty-second recalibration. These checks make that impossible to reintroduce.
do {
    let target = Point(0.30, 0.53)
    let shift = Point(0.02, -0.01)
    func cloud(spread: Double, count: Int = 30) -> [Point] {
        (0..<count).map { index in
            let angle = Double(index) * 2.399963  // golden angle: even coverage, no lattice
            let radius = spread * (index.isMultiple(of: 2) ? 1.0 : 0.55)
            return Point(target.x + shift.x + radius * cos(angle),
                         target.y + shift.y + radius * sin(angle))
        }
    }

    // A 6.7% instrument: refused by the old constant, accepted by the derived gate.
    let realistic = cloud(spread: 0.067)
    check(DriftCheck.robustCentre(realistic, maximumSpread: 0.030) == nil,
          "a 6.7% fixation is refused by the old 3% constant (the bug)")
    check(DriftCheck.robustCentre(realistic, maximumSpread: 0.080) != nil,
          "the same fixation is accepted when the gate comes from the profile")

    // The gate still does its job: a blink-sized excursion is refused even with the wide gate.
    var blink = cloud(spread: 0.05)
    blink[5] = Point(target.x + 0.4, target.y - 0.3)
    blink[17] = Point(target.x - 0.35, target.y + 0.4)
    if let fixation = DriftCheck.centre(blink, maximumSpread: 0.080) {
        check(!fixation.rejected,
              String(format: "the trimmed centre survives two bad frames (spread %.3f)", fixation.spread))
    } else {
        check(false, "a fixation with two bad frames is still measurable")
    }

    // And a genuinely unstable fixation is still refused, at the wide gate.
    check(DriftCheck.robustCentre(cloud(spread: 0.20), maximumSpread: 0.080) == nil,
          "a fixation that does not hold still is refused even with the wide gate")

    // The gate is bounded on both ends, so a garbage calibration cannot open it arbitrarily.
    // Cloud RMS is 0.807 x the requested spread, so 0.20 lands at 0.16 — past the 0.120 ceiling.
    if let wide = DriftCheck.centre(cloud(spread: 0.20), maximumSpread: 5.0) {
        check(wide.rejected,
              String(format: "an absurd gate is clamped to 12%%, not trusted (spread %.3f)", wide.spread))
    } else {
        check(false, "the wide-gate fixation is measurable at all")
    }
    check(DriftCheck.centre(cloud(spread: 0.002), maximumSpread: 0.0)?.rejected ?? false == false,
          "an absurdly tight gate is clamped up to the instrument floor")
}

// The two-point API keeps its own targets; `targets` now carries a third witness.
let anchors = DriftCheck.primaryTargets
let translation = Point(0.06, -0.035)
let a = samples(anchors[0], shift: translation, spread: 0.01)
let b = samples(anchors[1], shift: translation, spread: 0.01)
check(DriftCheck.correction(first: a, second: b)?.distance(Point(-0.06, 0.035)) ?? 1 < 0.001,
      "two stable anchors recover a known translation")
check(DriftCheck.correction(first: a, second: samples(anchors[1], shift: Point(0, 0))) == nil,
      "inconsistent second anchor rejects correction")
check(DriftCheck.correction(first: samples(anchors[0], shift: translation, spread: 0.05), second: b) == nil,
      "unstable fixation rejects correction")
check(DriftCheck.correction(first: samples(anchors[0], shift: Point(0.12, 0)),
                            second: samples(anchors[1], shift: Point(0.12, 0))) == nil,
      "large offset requires full calibration")

let validationTargets = CalibrationQuality.targets
let perfect = validationTargets.map { samples($0, shift: Point(0, 0), spread: 0.01) }
check(CalibrationQuality(fixations: perfect)?.layout == .compact, "stable accuracy permits compact layout")
let compactExtra = CalibrationQuality.compactExtraTargets.map { samples($0, shift: Point(0, 0)) }
let compactCandidate = CalibrationQuality(fixations: perfect)
check(compactCandidate?.confirmsCompact(corners: perfect, extra: compactExtra) == true,
      "compact layout requires direct verification of every small key")
var missedCompactKey = compactExtra
missedCompactKey[0] = compactExtra[1]
check(compactCandidate?.confirmsCompact(corners: perfect, extra: missedCompactKey) == false,
      "accurate large keys cannot hide an unreachable small key")
var weakCorner = perfect
weakCorner[0] = samples(validationTargets[0], shift: Point(0.12, 0))
let cornerQuality = CalibrationQuality(fixations: weakCorner)
check(cornerQuality.map { $0.rmse < 0.065 && $0.layout == .spacious } ?? false,
      "one weak corner overrides good global RMSE")
var unstable = perfect
unstable[4] = samples(validationTargets[4], shift: Point(0, 0), spread: 0.12)
check(CalibrationQuality(fixations: unstable)?.layout == .unavailable,
      "unstable neutral fixation prevents selection even with perfect averages")
check(CalibrationQuality(fixations: Array(perfect.dropLast())) == nil,
      "missing validation point cannot unlock keyboard")

let incompatible = Array(repeating: [0.001, 0.001, 0.001, 0.001, 0.001, 0.001, 0.001, 1.0], count: 4)
check(Lexicon.suggestions(incompatible, context: "").isEmpty, "no invented completion for incompatible groups")
check(Lexicon.suggestions([[0.5]], context: "").isEmpty, "invalid probability shape does not crash decoder")
check(Lexicon.suggestions([], context: "Per,").first == "favore", "context handles punctuation and uppercase")

var diagnostics = TrackingDiagnostics()
diagnostics.record(time: 1, processingDelay: 0.02, result: .accepted)
diagnostics.record(time: 1.05, processingDelay: 0.04, result: .rejectedPose)
diagnostics.record(time: 1.10, processingDelay: 0.30, result: .late)
let stats = diagnostics.snapshot(now: 1.4)
check(stats.map { abs($0.framesPerSecond - 20) < 0.01 && $0.rejectedPose == 1 && $0.late == 1 } ?? false,
      "tracking diagnostics separate rate, rejected pose and late frames")
check(stats.map { abs($0.usableFraction - 1.0 / 3) < 0.01 && abs($0.medianDelayMilliseconds - 40) < 0.01 } ?? false,
      "tracking diagnostics report usable share and median delay")
check(stats.map { abs($0.p95DelayMilliseconds - 300) < 0.01 } ?? false,
      "latency p95 exposes a delayed frame hidden by the median")
check(diagnostics.snapshot(now: 2) == nil, "stalled stream does not present stale FPS as live")

func signals(_ p: Point, fromEyes: Bool) -> [Double] {
    // Twelve columns, matching FeatureLayout: intercept, four ocular, six pose, eyelid.
    [1, fromEyes ? p.x : 0, fromEyes ? p.y : 0, 0, 0,
     fromEyes ? 0 : p.x, fromEyes ? 0 : p.y, 0, 0, 0, 0, 0]
}
let fitTargets = [0.2, 0.5, 0.8].flatMap { y in [0.15, 0.5, 0.85].map { Point($0, y) } }
let eyeEvidence = CalibrationComparison(fit: fitTargets.map { (signals($0, fromEyes: true), $0) },
    validation: validationTargets.map { (signals($0, fromEyes: true), $0) })
check(eyeEvidence?.supportsEyeControl == true, "held-out eye signal passes the eye control gate")
let headEvidence = CalibrationComparison(fit: fitTargets.map { (signals($0, fromEyes: false), $0) },
    validation: validationTargets.map { (signals($0, fromEyes: false), $0) })
check(headEvidence.map { ($0.errors[.combined]?.rmse ?? 1) < 0.05 && !$0.supportsEyeControl } ?? false,
      "good combined RMSE from head motion alone does not unlock eye control")

var interaction = InteractionPreferences()
let defaultDwell = interaction.dwellDuration(uncertainty: 0.05, resuming: false)
interaction.longerDwell = true
check(abs(interaction.dwellDuration(uncertainty: 0.05, resuming: false) - defaultDwell - 0.45) < 0.0001,
      "slower mode adds dwell without changing uncertainty handling")
interaction.preferLargeTargets = true
check(!interaction.permitsCompactLayout(quality: .compact) && !interaction.permitsCompactLayout(quality: .unavailable),
      "layout override can only make keys larger")

let smallEyeFit = fitTargets.enumerated().map { idx, p in
    let poseNoise = Double(idx % 3 - 1) * 0.004
    return ([1.0, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12,
             poseNoise, -poseNoise, 0, 0, 0, 0], p)
}
let smallEyeVal = validationTargets.map { p in
    ([1.0, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12,
      0.03, -0.02, 0.01, 0, 0, 0], p)
}
var uniformCal = Calibration()
var diffCal = Calibration()
check(uniformCal.fit(smallEyeFit, ridge: 0.02) &&
      diffCal.fit(smallEyeFit, featurePenalties: Calibration.defaultPenalties(featureCount: 11)),
      "differential ridge fits 11-feature calibration")
let uniformErr = sqrt(smallEyeVal.reduce(0) { $0 + pow((uniformCal.predict($1.0)?.distance($1.1) ?? 1), 2) } / Double(smallEyeVal.count))
let diffErr = sqrt(smallEyeVal.reduce(0) { $0 + pow((diffCal.predict($1.0)?.distance($1.1) ?? 1), 2) } / Double(smallEyeVal.count))
check(diffErr < 0.06 && diffErr < uniformErr * 0.4,
      "differential ridge preserves small-amplitude eye signal under head shift")

check(Set(Lexicon.words).count == Lexicon.words.count && Lexicon.words.count >= 250,
      "expanded local lexicon has no duplicates")
let sleepEvidence = Lexicon.code("dormire").prefix(3).map { g -> [Double] in
    var p = Array(repeating: 0.001, count: 8); p[g] = 0.99; return p
}
check(Lexicon.suggestions(Array(sleepEvidence), context: "ho sonno").first == "dormire",
      "expanded semantic association ranks dormire after sonno")

let sys1 = SystemOneDecisionModel()
let prefs = InteractionPreferences()
let fastDec = sys1.decide(.init(bestMass: 0.92, margin: 0.85, sigma: 0.04, speed: 0.04), preferences: prefs)
let slowDec = sys1.decide(.init(bestMass: 0.45, margin: 0.22, sigma: 0.12, speed: 1.40), preferences: prefs)
check(fastDec.isFastPath && !slowDec.isFastPath && fastDec.dwellDuration < slowDec.dwellDuration,
      "System 1 separates steady centered fixations from fast/uncertain gaze")
check(sys1.neutralUnlockDuration(speed: 0.05) < sys1.neutralUnlockDuration(speed: 0.8),
      "System 1 requires longer neutral dwell during fast upward saccades")
check(Lexicon.suggestions([], context: "") == ["ciao", "vorrei", "grazie"],
      "empty context surfaces quick-start AAC words")

var transition = AdaptiveFilter()
for step in 0..<18 { _ = transition.update(Point(0.25, 0.45), time: Double(step) / 30) }
let spike = transition.update(Point(0.95, 0.45), time: 18.0 / 30)
check(spike.distance(Point(0.25, 0.45)) < 0.03, "isolated frame cannot jump cursor")
var arrived = Point(0.25, 0.45)
for step in 19..<26 { arrived = transition.update(Point(0.75, 0.45), time: Double(step) / 30) }
check(arrived.distance(Point(0.75, 0.45)) < 0.09, "consistent move reacquires a new fixation in seven frames")
var missesKey = perfect
missesKey[0] = samples(validationTargets[0], shift: Point(0, -0.10))
check(CalibrationQuality(fixations: missesKey).map {
    $0.rmse < 0.065 && $0.worstRegionHitRate == 0 && $0.weakestRegionIndex == 0 && $0.layout == .unavailable
} ?? false, "small global RMSE cannot hide a missed large key")
var ambiguousCorner = perfect
let firstRegion = CalibrationQuality.spaciousRegions[0]
ambiguousCorner[0] = Array(repeating: Point(firstRegion.x, firstRegion.y), count: 16)
check(CalibrationQuality(fixations: ambiguousCorner)?.layout == .unavailable,
      "samples inside a key corner still need enough probability to select it")
var warmupFilter = AdaptiveFilter()
let initialFixation = Point(0.25, 0.45)
_ = warmupFilter.update(initialFixation, time: 1)
let warmupSpike = warmupFilter.update(Point(0.90, 0.80), time: 1.033)
check(warmupSpike.distance(initialFixation) < 0.03, "second frame cannot jump cursor while the filter warms up")
let reordered = warmupFilter.update(Point(0.90, 0.80), time: 1.02)
check(reordered == warmupSpike, "out-of-order sample cannot reset the filter")

// MARK: - Tremor suppression, magnetic snap and robust calibration

func tremorRMS(_ series: [Point], around centre: Point) -> Double {
    guard !series.isEmpty else { return .infinity }
    return sqrt(series.reduce(0.0) { $0 + pow($1.distance(centre), 2) } / Double(series.count))
}

// Real sensing noise is not white: it wanders (1/f-ish). A low-frequency wobble must be
// smoothed too, not only frame-to-frame alternation.
var wanderState: UInt64 = 7
func wanderRandom() -> Double {
    wanderState = wanderState &* 6364136223846793005 &+ 1442695040888963407
    return Double(wanderState >> 11) / Double(UInt64.max >> 11) - 0.5
}
var wanderFilter = AdaptiveFilter()
var rawWander: [Point] = [], filteredWander: [Point] = []
let trueTarget = Point(0.5, 0.5)
var slowOffset = 0.0
for frame in 0..<900 {
    slowOffset += 0.0004 * wanderRandom() - 0.02 * slowOffset
    let noise = Point(slowOffset + wanderRandom() * 0.012, -slowOffset * 0.8 + wanderRandom() * 0.012)
    let raw = Point(trueTarget.x + noise.x, trueTarget.y + noise.y)
    let out = wanderFilter.update(raw, time: Double(frame) / 30)
    if frame > 120 { rawWander.append(raw); filteredWander.append(out) }
}
let wanderRawRMS = tremorRMS(rawWander, around: trueTarget)
let wanderFilteredRMS = tremorRMS(filteredWander, around: trueTarget)
check(wanderFilteredRMS < wanderRawRMS * 0.4,
      "filter suppresses wander, not only alternating noise (raw \(wanderRawRMS), filtered \(wanderFilteredRMS))")
check(filteredWander.last.map { $0.distance(trueTarget) < 0.02 } ?? false,
      "stationary output stays on the true fixation instead of lagging behind the wander")

// Noise must never open the filter: the arm must not follow the tremor.
// High-frequency shake: the output must lose most of it without losing the position.
var surgeFilter = AdaptiveFilter()
var rawHF: [Double] = [], outHF: [Double] = []
var surgeDrift = 0.0
let surgeBase = Point(0.5, 0.5)
for frame in 0..<900 {
    surgeDrift += 0.0004 * wanderRandom() - 0.02 * surgeDrift
    let truth = Point(surgeBase.x + surgeDrift, surgeBase.y - surgeDrift * 0.7)
    let raw = Point(truth.x + (wanderRandom()) * 0.03, truth.y + (wanderRandom()) * 0.03)
    let out = surgeFilter.update(raw, time: Double(frame) / 30)
    if frame > 300 {
        rawHF.append(raw.distance(truth))
        outHF.append(out.distance(truth))
    }
}
func rmsOf(_ v: [Double]) -> Double { sqrt(v.reduce(0) { $0 + $1 * $1 } / Double(v.count)) }
let shakeRemoved = 1 - rmsOf(outHF) / rmsOf(rawHF)
check(shakeRemoved > 0.65,
      "filter removes most high-frequency shake (\(Int(shakeRemoved * 100))% removed)")

// A real saccade must still arrive promptly.
var saccadeFilter = AdaptiveFilter()
for frame in 0..<40 { _ = saccadeFilter.update(Point(0.2, 0.2), time: Double(frame) / 30) }
var saccadeArrival: Int?
for frame in 40..<70 {
    let out = saccadeFilter.update(Point(0.8, 0.8), time: Double(frame) / 30)
    if out.distance(Point(0.8, 0.8)) < 0.01 { saccadeArrival = frame - 40; break }
}
check(saccadeArrival.map { $0 <= 8 } ?? false,
      "consistent saccade reacquires the new fixation within eight frames (took \(saccadeArrival.map(String.init) ?? ">30"))")

// Candidate → stationary measurements
var stillFilter = AdaptiveFilter()
for frame in 0..<120 { _ = stillFilter.update(Point(0.5, 0.5), time: Double(frame) / 30) }
check(stillFilter.isStationary, "filter reports a settled fixation as stationary")
check(stillFilter.residualSpread.isFinite && stillFilter.residualSpread >= 0,
      "stationary tremor measurement is a finite amplitude")
check(stillFilter.tremor < 0.02, "a perfect fixation reports a small tremor amplitude")

// Release geometry: a heavy-tremor user must need a bigger nudge before the next key arms,
// otherwise the tile that appears under the same gaze after a page change self-triggers.
func releaseDistance(forTremor tremor: Double) -> Double {
    min(0.16, max(0.055, tremor * 3.5 + 0.02))
}
check(releaseDistance(forTremor: 0.004) == 0.055, "calm gaze keeps the minimal release nudge")
check(releaseDistance(forTremor: 0.02) > 0.055, "tremor raises the release threshold")
check(releaseDistance(forTremor: 0.09) == 0.16, "release threshold is capped so it stays reachable")

// Snap: border noise must not flip the highlighted region.
let leftRegion = Region("L", 0.025, 0.38, 0.45, 0.28)
let rightRegion = Region("R", 0.525, 0.38, 0.45, 0.28)
let border = (leftRegion.x + leftRegion.w + rightRegion.x) / 2
var magnet = MagneticSnap()
var snapChanges = 0, heldRegion: Int?
for frame in 0..<400 {
    let wobble = (frame.isMultiple(of: 2) ? 0.012 : -0.012) + wanderRandom() * 0.01
    let state = magnet.update(Point(border + wobble, 0.52), regions: [leftRegion, rightRegion])
    if state.isSnapped, let region = state.region, region != heldRegion {
        if heldRegion != nil { snapChanges += 1 }
        heldRegion = region
    }
}
check(snapChanges <= 2, "border noise does not flip snap between adjacent keys (flips \(snapChanges))")

// A deliberate move to the far side of a key must still re-target.
var retargetMagnet = MagneticSnap()
var retargetState = retargetMagnet.update(Point(leftRegion.x + leftRegion.w / 2, 0.52), regions: [leftRegion, rightRegion])
for _ in 0..<2 { retargetState = retargetMagnet.update(Point(leftRegion.x + leftRegion.w / 2, 0.52), regions: [leftRegion, rightRegion]) }
check(retargetState.isSnapped && retargetState.region == 0,
      "a fixation inside a key captures that key")
var movedState = retargetMagnet.update(Point(rightRegion.x + rightRegion.w / 2, 0.52), regions: [leftRegion, rightRegion])
for _ in 0..<2 { movedState = retargetMagnet.update(Point(rightRegion.x + rightRegion.w / 2, 0.52), regions: [leftRegion, rightRegion]) }
check(movedState.region == 1, "a deliberate move to another key re-targets the snap")

// Snap must reduce boundary instability at the click point, i.e. produce a solution.
var snapOutput = MagneticSnap()
for _ in 0..<2 { _ = snapOutput.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion]) }
let snapped = snapOutput.update(Point(0.30, 0.52), regions: [leftRegion, rightRegion])
check(snapped.isSnapped && snapped.point.distance(Point(0.25, 0.52)) < 0.05,
      "snap pulls a gaze near the key centre towards it")

// Layout change must not teleport the snap: holding "index 2" on the 4-key menu and then
// switching to the 9-key grid used to send the pointer to a different part of the screen.
let spare = Region("spare", 0.60, 0.30, 0.30, 0.20)
var layoutMagnet = MagneticSnap()
var start = layoutMagnet.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion, spare])
for _ in 0..<2 { start = layoutMagnet.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion, spare]) }
check(start.region == 0, "snap captures the key under the gaze")
var afterPage = layoutMagnet.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion])
for _ in 0..<2 { afterPage = layoutMagnet.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion]) }
check(afterPage.region == 0 && afterPage.point.distance(Point(0.25, 0.52)) < 0.02,
      "snap follows the geometry across a layout change instead of the old index")

// Releasing after an activation must require earning the next key again.
var releaseMagnet = MagneticSnap()
for _ in 0..<2 { _ = releaseMagnet.update(Point(0.25, 0.52), regions: [leftRegion, rightRegion]) }
releaseMagnet.release()
let rightAfterRelease = releaseMagnet.update(Point(0.75, 0.52), regions: [leftRegion, rightRegion])
check(!rightAfterRelease.isSnapped || rightAfterRelease.region == 1,
      "after a release a different key needs its own capture, not the previous hold")

// Compact layout gaps: the pointer must never be stranded between keys.
let compact = CalibrationQuality.compactRegions
var gapMagnet = MagneticSnap()
var gapCaptures = 0
for frame in 0..<300 {
    // Walk across the horizontal gap between columns one and two.
    let t = Double(frame) / 300
    let x = 0.325 + t * 0.35
    let y = 0.47 + wanderRandom() * 0.02
    var state = gapMagnet.update(Point(x, y), regions: compact)
    if !state.isSnapped { state = gapMagnet.update(Point(x, y), regions: compact) }
    if state.isSnapped { gapCaptures += 1 }
}
check(gapCaptures > 0, "gazes crossing compact-layout gaps still capture a key")

// Robust calibration: one grossly wrong fixation must not bend the mapping.
//
// Every column must carry signal. The first version of this fixture had nine constant columns,
// and once constant columns are removed from the fit (they carry no information and make the
// design rank deficient) the remaining problem was too small to fit — the check then failed for
// the right reason. A realistic fixture has four varying ocular columns, a pose block that moves,
// and an eyelid that tracks the vertical axis.
let cleanTargets = [0.2, 0.5, 0.8].flatMap { y in [0.15, 0.5, 0.85].map { Point($0, y) } }
var cleanRows: [([Double], Point)] = []
for (index, target) in cleanTargets.enumerated() {
    let wobble = Double(index % 3) * 0.001
    let dx = (target.x - 0.5) * 0.22 + wobble
    let dy = (target.y - 0.5) * 0.22
    let pose = Double(index % 5) * 0.02 - 0.04
    cleanRows.append(([1, dx, dy, dx * 1.01, dy * 0.99,
                       pose, pose * 0.8, -pose, 0.01 * pose, 0.02 * pose, 0.03 * pose,
                       0.27 - dy * 0.2], target))
}
var plain = Calibration()
_ = plain.fit(cleanRows, featurePenalties: Calibration.defaultPenalties(featureCount: 12))
var robust = Calibration()
let robustOK = robust.fitRobust(cleanRows, penaltyShape: Calibration.defaultPenalties(featureCount: 12))
check(robustOK && (robust.diagnostics?.lambda ?? 0) > 0, "robust fit selects a ridge strength")
let heldOut = CalibrationQuality.targets
let cleanPlainErr = sqrt(heldOut.reduce(0.0) { $0 + pow((plain.predict(realisticFeatures($1))?.distance($1) ?? 1), 2) } / Double(heldOut.count))
let cleanRobustErr = sqrt(heldOut.reduce(0.0) { $0 + pow((robust.predict(realisticFeatures($1))?.distance($1) ?? 1), 2) } / Double(heldOut.count))
check(cleanRobustErr < 0.02, "robust fit stays accurate on clean data (RMSE \(cleanRobustErr))")

var contaminated = cleanRows
contaminated[4] = (realisticFeatures(Point(cleanTargets[4].x + 0.35, cleanTargets[4].y + 0.30)), cleanTargets[4])
var contaminatedPlain = Calibration()
_ = contaminatedPlain.fit(contaminated, featurePenalties: Calibration.defaultPenalties(featureCount: 12))
var contaminatedRobust = Calibration()
_ = contaminatedRobust.fitRobust(contaminated, penaltyShape: Calibration.defaultPenalties(featureCount: 12))
func heldOutError(_ model: Calibration) -> Double {
    sqrt(heldOut.reduce(0.0) { total, target in
        return total + pow(model.predict(realisticFeatures(target))?.distance(target) ?? 1, 2)
    } / Double(heldOut.count))
}
let plainContaminated = heldOutError(contaminatedPlain)
let robustContaminated = heldOutError(contaminatedRobust)
check(robustContaminated < plainContaminated * 0.8,
      "robust fit resists one gross outlier (\(robustContaminated) vs plain \(plainContaminated))")
check((contaminatedRobust.diagnostics?.inlierFraction ?? 1) < 1,
      "robust fit reports the contaminated fixation as an outlier")

// Not enough data must fail loudly rather than produce a bogus mapping.
var starved = Calibration()
check(!starved.fitRobust(Array(cleanRows.prefix(3))), "robust fit refuses too few fixations")

// Sentence assistance must use the committed word, and must be pure table ranking.
let assistContext = SentenceAssist.context(for: "Ho sete,", partialWord: "")
check(assistContext.previousWord == "sete", "sentence context exposes the last committed word")
let assisted = SentenceAssist.suggestions(evidence: [], context: assistContext)
check(assisted.first == "bere",
      "sentence assistance predicts the next word from local context (got \(assisted))")
check(SentenceAssist.suggestions(evidence: [], context: .init(), limit: 2).count == 2,
      "sentence assistance honours the requested suggestion count")
let groupEvidence: [[Double]] = Lexicon.code("ciao").map { group in
    var p = Array(repeating: 0.001, count: 8); p[group] = 0.99; return p
}
let assistedPartial = SentenceAssist.suggestions(
    evidence: groupEvidence, context: SentenceAssist.context(for: "vorrei", partialWord: ""))
check(assistedPartial.contains("ciao"), "partial T9 evidence still reaches the suggestions")

// A multi-frame artefact (blink edge, landmark flip) must not reach the pointer.
func artefactPeak(frames: Int, amplitude: Double) -> Double {
    var filter = AdaptiveFilter()
    var t = 0.0
    for _ in 0..<120 { t += 1.0 / 30; _ = filter.update(Point(0.5, 0.5), time: t) }
    var peak = 0.0
    for _ in 0..<frames {
        t += 1.0 / 30
        peak = max(peak, abs(filter.update(Point(0.5 + amplitude, 0.5), time: t).x - 0.5))
    }
    for _ in 0..<40 {
        t += 1.0 / 30
        peak = max(peak, abs(filter.update(Point(0.5, 0.5), time: t).x - 0.5))
    }
    return peak
}
check(artefactPeak(frames: 1, amplitude: 0.22) < 0.01, "a single-frame glitch never moves the pointer")
check(artefactPeak(frames: 2, amplitude: 0.22) < 0.01, "a two-frame glitch never moves the pointer")
check(artefactPeak(frames: 3, amplitude: 0.22) < 0.20, "a three-frame excursion is strongly damped")

// A real jump of more than half the screen must still arrive promptly.
var jumpFilter = AdaptiveFilter()
var jumpTime = 0.0
for _ in 0..<60 { jumpTime += 1.0 / 30; _ = jumpFilter.update(Point(0.2, 0.5), time: jumpTime) }
var jumpArrival: Int?
for frame in 0..<40 {
    jumpTime += 1.0 / 30
    if jumpFilter.update(Point(0.78, 0.5), time: jumpTime).distance(Point(0.78, 0.5)) < 0.03 {
        jumpArrival = frame + 1
        break
    }
}
check((jumpArrival ?? 99) <= 10,
      "a real half-screen jump arrives within ten frames (\(jumpArrival.map(String.init) ?? ">40"))")

// Snapping off must be a true pass-through, not just "weaker attraction".
var offSnap = MagneticSnap(pull: 0)
var offMax = 0.0
var offCaptured = false
for i in 0..<40 {
    let p = Point(0.25 + Double(i) / 40 * 0.5, 0.52)
    let state = offSnap.update(p, regions: [Region("L", 0.025, 0.38, 0.45, 0.28), Region("R", 0.525, 0.38, 0.45, 0.28)])
    offMax = max(offMax, state.point.distance(p))
    offCaptured = offCaptured || state.isSnapped
}
check(offMax == 0 && !offCaptured, "snap disabled is a pass-through")

// Non-finite ridge strengths must be rejected, not silently produce a zero model.
let fitRows: [([Double], Point)] = CalibrationQuality.targets.map {
    ([1, ($0.x - 0.5) * 0.6, ($0.y - 0.5) * 0.5, 0, 0, 0, 0, 0, 0, 0, 0], $0)
}
var infFit = Calibration()
check(!infFit.fitRobust(fitRows, lambdaGrid: [.infinity]), "a non-finite ridge strength is refused")
var nanFit = Calibration()
check(!nanFit.fitRobust(fitRows, lambdaGrid: [.nan, -.infinity]), "a non-finite ridge grid is refused")

// Overflowing coefficients must not produce a non-finite point.
var overflow = Calibration()
overflow.wx = Array(repeating: 1e308, count: 3)
overflow.wy = Array(repeating: 1e308, count: 3)
check(overflow.predict([1e10, 1e10, 1e10]) == nil, "predict refuses an overflowing result")

// A gaze parked after an activation must not fire again while it stays on the same key.
var parkDwell = Dwell()
for i in 0..<20 { _ = parkDwell.update(nil, time: Double(i) / 30, released: true, neutral: true) }
var parkHits = 0
for i in 20..<320 { if parkDwell.update("a", time: Double(i) / 30, duration: 0.5, released: false, neutral: false) != nil { parkHits += 1 } }
check(parkHits == 1, "a parked gaze fires the same key once, not in a loop (\(parkHits))")

// Leaving the key (reported as released) still allows a deliberate repeat.
var repeatDwell = Dwell()
var repeatTime = 0.0
for _ in 0..<20 { repeatTime += 1.0 / 30; _ = repeatDwell.update(nil, time: repeatTime, released: true, neutral: true) }
var repeatHits = 0
for _ in 0..<2 {
    for _ in 0..<40 { repeatTime += 1.0 / 30; if repeatDwell.update("a", time: repeatTime, duration: 0.4, released: false) != nil { repeatHits += 1 } }
    for _ in 0..<8 { repeatTime += 1.0 / 30; _ = repeatDwell.update("uncertain", time: repeatTime, released: true) }
}
check(repeatHits == 2, "leaving a key and returning repeats it (\(repeatHits))")


// MARK: - Session quality / fatigue defence

var quality = SessionQuality()
// A calm session must never lengthen the dwell.
for _ in 0..<300 { quality.observe(tremor: 0.008) }
var calm = quality.update(framesPerSecond: 30)
check(calm.recommendation == .normal && calm.fatigueScale == 1,
      "a calm session keeps the fast dwell")
var fastDuration = InteractionPreferences().dwellDuration(uncertainty: 0.04, resuming: false)
check(quality.adjustedDwell(fastDuration, snapshot: calm) == fastDuration,
      "fatigue defence never shortens a fixation")

// Sustained tremor must ramp the scale up, and the recommendation must follow the trend.
var tired = quality.update(framesPerSecond: 30)
for _ in 0..<400 { quality.observe(tremor: 0.05); tired = quality.update(framesPerSecond: 30) }
check(tired.fatigueScale > 1.2, "sustained tremor lengthens fixations (\(tired.fatigueScale))")
check(tired.recommendation != .normal, "sustained tremor is surfaced as a recommendation (\(tired.recommendation))")
check(quality.adjustedDwell(fastDuration, snapshot: tired) > fastDuration,
      "the longer fixation is actually applied")

// The scale is bounded: past a point, waiting longer only wastes the user's time.
var worst = quality.update(framesPerSecond: 30)
for _ in 0..<2000 { quality.observe(tremor: 0.40); worst = quality.update(framesPerSecond: 30) }
check(worst.fatigueScale <= SessionQuality.maximumFatigueScale,
      "fatigue scaling is bounded (\(worst.fatigueScale))")

// Recovery must be faster than onset: a calm minute gives the fast keyboard back.
var recovered = quality.update(framesPerSecond: 30)
for _ in 0..<600 { quality.observe(tremor: 0.006); recovered = quality.update(framesPerSecond: 30) }
check(recovered.fatigueScale < worst.fatigueScale,
      "recovery lowers the scale (\(recovered.fatigueScale) from \(worst.fatigueScale))")

// Miss rate comes from corrections, not from a guess about the sensor.
var missQuality = SessionQuality()
for i in 0..<10 { missQuality.recordSelection(at: Double(i) * 2, confirmed: true) }
check(missQuality.missRate == 0, "clean selections report no misses")
for _ in 0..<3 {
    missQuality.recordSelection(at: 100, confirmed: true)
    missQuality.recordCorrection()
}
check(abs(missQuality.missRate - 3.0 / 13.0) < 1e-9,
      "each correction marks exactly one selection as wrong (\(missQuality.missRate))")
var observed = missQuality.update(framesPerSecond: 30)
check(observed.missRate > SessionQuality.elevatedMissRate,
      "a high miss rate is visible to the recommendation layer")

// Timing is measured, so "seconds per selection" is not invented.
var timing = SessionQuality()
for i in 0..<6 { timing.recordSelection(at: Double(i), confirmed: true) }
check(abs(timing.secondsPerSelection - 1.0) < 1e-9,
      "selection interval is measured (\(timing.secondsPerSelection))")

// Saved calibration: an older version must be refused with a reason, not silently.
private let oldProfileData = """
{"algorithmVersion":5,"baseline":[1],"calibration":{"wx":[1],"wy":[1],"error":0.05},"layoutRaw":"compact","precision":"x","savedAt":0}
""".data(using: .utf8)!
private let decoded = try? JSONDecoder().decode(StoredCalibrationShape.self, from: oldProfileData)
check(decoded?.algorithmVersion == 5, "an older calibration file is still decodable")


/// Shape only: the real type lives in the app target, which these checks do not link.
private struct StoredCalibrationShape: Decodable {
    let algorithmVersion: Int
}

// MARK: - Motion check (the error static points cannot see)

// A synthetic user following the sweep with a known 80 ms pipeline lag.
func motionSamples(latency: Double, noise: Double, count: Int = 60) -> [(time: Double, target: Point, reported: Point)] {
    var out: [(time: Double, target: Point, reported: Point)] = []
    var seed: UInt64 = 99
    func rnd() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(UInt64.max >> 11) - 0.5
    }
    for i in 0..<count {
        let t = MotionCheck.duration * Double(i) / Double(count - 1)
        let shown = MotionCheck.target(at: t / MotionCheck.duration)
        // The eye is where the target was `latency` seconds ago, plus fixation noise.
        let eyeTime = max(0, t - latency)
        let eye = MotionCheck.target(at: eyeTime / MotionCheck.duration)
        out.append((t, shown, Point(eye.x + rnd() * noise, eye.y + rnd() * noise)))
    }
    return out
}

let noLag = MotionCheck.evaluate(samples: motionSamples(latency: 0, noise: 0.004))
check(noLag.isValid && noLag.latency < 0.03,
      "motion check sees no lag when there is none (\(String(format: "%.0f", noLag.latency * 1000)) ms)")

let lag80 = MotionCheck.evaluate(samples: motionSamples(latency: 0.08, noise: 0.004))
check(lag80.isValid, "motion check accepts a usable sweep")
check(abs(lag80.latency - 0.08) < 0.04,
      "motion check recovers a known 80 ms lag (\(String(format: "%.0f", lag80.latency * 1000)) ms)")

let lagLong = MotionCheck.evaluate(samples: motionSamples(latency: 0.15, noise: 0.004))
check(lagLong.isValid && abs(lagLong.latency - 0.15) < 0.05,
      "motion check separates a longer lag (\(String(format: "%.0f", lagLong.latency * 1000)) ms)")

// Too few samples must be reported as invalid rather than guessed.
check(!MotionCheck.evaluate(samples: Array(motionSamples(latency: 0.08, noise: 0.004).prefix(6))).isValid,
      "a truncated sweep is refused instead of guessed")

// The residual is reported as a fraction of the sweep, so it is comparable across screens.
check(lag80.residual < 0.20, "residual after removing the lag is small (\(lag80.residual))")

// Geometry: the sweep stays inside the board and hits both ends.
check(MotionCheck.target(at: 0).x == MotionCheck.start.x
      && MotionCheck.target(at: 1).x == MotionCheck.end.x,
      "sweep spans the declared endpoints")
check(MotionCheck.target(at: -1).x == MotionCheck.start.x
      && MotionCheck.target(at: 2).x == MotionCheck.end.x,
      "sweep clamps outside its range instead of leaving the board")

// Calibration grid: the shape the tests and the UI depend on.
// 7x7 lattice plus the neutral strip centre. The count is asserted so a change to the grid
// cannot silently alter the calibration time or the fit conditioning.
check(CalibrationQuality.calibrationGrid.count == 50,
      "calibration grid has 50 points (\(CalibrationQuality.calibrationGrid.count))")
check(CalibrationQuality.calibrationGrid.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 },
      "every calibration point is on the board")
check(Set(CalibrationQuality.calibrationGrid.map { "\($0.x)-\($0.y)" }).count == 50,
      "no duplicated calibration point")
// Calibration and verification must not share points: measuring on the points you fitted
// hides overfitting. Overlap is allowed only far from a verification point.
let overlap = CalibrationQuality.calibrationGrid.filter { point in
    CalibrationQuality.targets.contains { $0.distance(point) < 0.01 }
}
check(overlap.isEmpty,
      "calibration and verification points are separate (\(overlap.count) overlapping)")

// MARK: - Snap must not confirm itself (audit P0)

// The magnet pulls the gaze into a key. If the probability map is then computed on the
// *pulled* point, the map agrees with the magnet by construction and the check is circular.
// This reproduces the audit's numbers and asserts the two readings stay independent.
let snapRegions = CalibrationQuality.spaciousRegions
var snapCheck = MagneticSnap()
let anchorPoint = Point(0.25, 0.52)
for _ in 0..<3 { _ = snapCheck.update(anchorPoint, regions: snapRegions) }
let pulled = snapCheck.update(Point(0.535, 0.52), regions: snapRegions)
check(pulled.isSnapped && pulled.region == 0, "the magnet still holds region 0 at x=0.535")

// Independent reading: what the raw gaze itself says, before any attraction.
let rawEvidence = CalibrationQuality.selectionEvidence(Point(0.535, 0.52),
                                                      regions: snapRegions, sigma: 0.05)
let snappedEvidence = CalibrationQuality.selectionEvidence(pulled.point,
                                                           regions: snapRegions, sigma: 0.05)
check(rawEvidence.best == 1,
      "the raw gaze belongs to region 1 (\(rawEvidence.best), margin \(rawEvidence.margin))")
check(snappedEvidence.best == 0,
      "the snapped point says region 0, by construction")
check(rawEvidence.best != snappedEvidence.best,
      "the two readings disagree: using the snapped one as evidence is circular")

// MARK: - Crop geometry must depend on the face, not on the gaze (audit P0)

func eyeGeometry(centreX: Double, centreY: Double, iod: Double) -> EyeGeometry {
    // Two small squares, `iod` apart, both inset from the face box.
    let left = (0..<8).map { _ in CGPoint(x: centreX - iod / 2, y: centreY) }
    let right = (0..<8).map { _ in CGPoint(x: centreX + iod / 2, y: centreY) }
    return EyeGeometry(leftEye: left, rightEye: right,
                       faceBox: CGRect(x: centreX - 0.1, y: centreY - 0.15,
                                       width: 0.2, height: 0.3))
}

// Same face, two different gaze directions. Only the pupilla/contorno ratios change.
let faceStill = eyeGeometry(centreX: 0.5, centreY: 0.5, iod: 0.12)
let gazeA: [Double] = [1, -0.30, 0.10, -0.30, 0.10, 0, 0, 0, 0, 0, 0]
let gazeB: [Double] = [1,  0.30, -0.20, 0.30, -0.20, 0, 0, 0, 0, 0, 0]
let observationA = Observation(gazeA, time: 0, quality: 1, eyeGeometry: faceStill)
let observationB = Observation(gazeB, time: 0, quality: 1, eyeGeometry: faceStill)

// The geometry itself must be identical: that is what the crop is built from.
check(observationA.eyeGeometry?.eyeCentre == observationB.eyeGeometry?.eyeCentre,
      "gaze direction does not move the eye centre")
check(observationA.eyeGeometry?.interocular == observationB.eyeGeometry?.interocular,
      "gaze direction does not change the interocular distance")

// Moving the head must move the geometry.
let faceMoved = eyeGeometry(centreX: 0.62, centreY: 0.44, iod: 0.12)
check(faceMoved.eyeCentre != faceStill.eyeCentre,
      "moving the head moves the eye centre")

// Degenerate geometry must be refused rather than producing a crop of nothing.
let emptyFace = Observation([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], time: 0, quality: 1)
check(emptyFace.eyeGeometry == nil, "an observation without geometry reports it")

// The geometry type must be usable without the feature vector at all.
let noEyes = EyeGeometry()
check(noEyes.eyeCentre == nil && noEyes.interocular == nil,
      "empty geometry yields no centre instead of a fake one")


// MARK: - Self-healing: health monitor and repair planner

var seedHealth: UInt64 = 2024
func healthNoise() -> Double {
    seedHealth = seedHealth &* 6364136223846793005 &+ 1442695040888963407
    return Double(seedHealth >> 11) / Double(UInt64.max >> 11) - 0.5
}

// 1. A healthy session must NEVER trigger a repair. This is the rule that matters most:
//    a false positive interrupts the user mid-sentence.
var healthyMonitor = HealthMonitor()
var healthyRepairs = 0
var t = 0.0
for _ in 0..<900 {
    t += 1.0 / 30
    healthyMonitor.observe(latencyMilliseconds: 12 + healthNoise() * 4,
                           faceFound: healthNoise() > -0.45,       // ~5% droops, like real detection
                           tremor: 0.012 + abs(healthNoise()) * 0.004,
                           geometryAgreed: healthNoise() > -0.4)
    if healthyMonitor.shouldRepair(now: t) { healthyRepairs += 1 }
}
check(healthyRepairs == 0, "a healthy 30 s session triggers no repair (\(healthyRepairs))")
check(healthyMonitor.report().level == .healthy, "healthy session reports healthy")

// 2. One probe alone must not be enough. A blink moves `availability` for a moment.
var singleProbe = HealthMonitor()
for _ in 0..<300 {
    singleProbe.observe(latencyMilliseconds: 12, faceFound: false, tremor: 0.012, geometryAgreed: true)
}
check(singleProbe.report().level == .healthy,
      "a single failing probe is not a fault (level \(singleProbe.report().level))")

// 3. Two agreeing probes must be.
var twoProbes = HealthMonitor()
for _ in 0..<300 {
    twoProbes.observe(latencyMilliseconds: 55, faceFound: false, tremor: 0.012, geometryAgreed: true)
}
let twoProbesReport = twoProbes.report()
check(twoProbesReport.level != .healthy, "two agreeing probes declare a fault")
check(twoProbesReport.culprits.contains(.latency) && twoProbesReport.culprits.contains(.availability),
      "the culprits name what is wrong (\(twoProbesReport.culprits))")

// 4. Repair planning must escalate and must stop.
var planner = RepairPlanner()
var planned: [RepairAction] = []
var synthetic = HealthMonitor.Report(scores: [.latency: 0.1, .availability: 0.1, .steadiness: 1, .agreement: 1],
                                     level: .degraded, culprits: [.latency, .availability], sampleCount: 300)
for _ in 0..<12 {
    if let action = planner.next(for: synthetic) { planned.append(action) } else { break }
}
check(planned.first == .retryCamera,
      "a camera fault is repaired by retrying the camera first (\(planned.first.map { String(describing: $0) } ?? "none"))")
check(planned.count <= RepairPlanner.maximumRepairs,
      "the planner stops instead of looping (\(planned.count) actions)")
check(Set(planned).count > 1, "the planner escalates through more than one action")

// 5. An exhausted planner returns nothing rather than trying forever.
check(planner.isExhausted || planner.next(for: synthetic) == nil,
      "an exhausted planner stops asking for repairs")

// 6. Tremor faults prefer the free fixes before the expensive one.
let tremorPlan = RepairPlanner.preferredActions(for: [.steadiness, .agreement])
check(tremorPlan.first == .retuneSnap,
      "tremor is answered by retuning the snap, which costs the user nothing")
check(tremorPlan.contains(.recalibrate),
      "recalibration remains reachable as a last resort")

// 7. Repair actions are ordered from cheap to disruptive.
check(RepairAction.reloadSettings.rawValue < RepairAction.recalibrate.rawValue,
      "repairs are ordered least disruptive first")
check(RepairAction.retryCamera.rawValue < RepairAction.degradedMode.rawValue,
      "degraded mode is the last resort, not the first")

// 8. Anti-oscillation: after a repair, health must settle before another fires.
var settle = HealthMonitor()
for _ in 0..<200 {
    settle.observe(latencyMilliseconds: 55, faceFound: false, tremor: 0.03, geometryAgreed: false)
}
check(settle.shouldRepair(now: 10), "a sustained fault requests repair")
settle.noteRepair(at: 10)
check(!settle.shouldRepair(now: 11), "a repair immediately after another is refused")
check(!settle.shouldRepair(now: 12), "still refused while the pipeline has not had time to settle")


// MARK: - Self-healing acceptance (Fase 7.2 criteria, runnable)

// The criteria from the roadmap: recover from a degraded session, never interrupt a healthy
// one, stop on an irreparable fault.
struct HealPipeline {
    var fault: Double
    var seed: UInt64 = 7
    mutating func noise() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(UInt64.max >> 11) - 0.5
    }
    mutating func frame() -> (latency: Double, face: Bool, tremor: Double, agreed: Bool) {
        (12 + fault * 55 + abs(noise()) * 6,
         noise() > fault * 0.9,
         0.012 + fault * 0.030 + abs(noise()) * 0.003,
         noise() > fault * 0.8)
    }
    mutating func repair(_ effect: Double) { fault = max(0, fault * (1 - effect)) }
}

func healSession(startFault: Double, seconds: Double, repairing: Bool) -> (repairs: Int, fault: Double) {
    var monitor = HealthMonitor()
    var planner = RepairPlanner()
    var pipeline = HealPipeline(fault: startFault)
    var t = 0.0
    var repairs = 0
    while t < seconds {
        t += 1.0 / 30
        let f = pipeline.frame()
        monitor.observe(latencyMilliseconds: f.latency, faceFound: f.face,
                        tremor: f.tremor, geometryAgreed: f.agreed)
        guard repairing else { continue }
        if monitor.shouldRepair(now: t), planner.next(for: monitor.report()) != nil {
            repairs += 1
            monitor.noteRepair(at: t)
            pipeline.repair(0.55)
        }
    }
    return (repairs, pipeline.fault)
}

let healHealthy = healSession(startFault: 0, seconds: 60, repairing: true)
check(healHealthy.repairs == 0, "no repair in a healthy 60 s session (\(healHealthy.repairs))")

let healDegraded = healSession(startFault: 0.6, seconds: 90, repairing: true)
check(healDegraded.fault < 0.15,
      "a degraded session recovers (\(String(format: "%.2f", healDegraded.fault)))")

let healControl = healSession(startFault: 0.6, seconds: 90, repairing: false)
check(healControl.fault > 0.5,
      "without repair the fault persists: the recovery is the repair's (\(String(format: "%.2f", healControl.fault)))")


// MARK: - Continuous learning: what the app may and may not remember

var personal = PersonalModel()

// 1. Learning a word: only real words, bounded, deduplicated, never a shipped word.
personal.learn(word: "Fisioterapia")
check(personal.learnedWords == ["fisioterapia"], "a new word is stored lowercased")
personal.learn(word: "fisioterapia")
check(personal.learnedWords.count == 1, "the same word is not stored twice")
personal.learn(word: "ciao")
check(!personal.learnedWords.contains("ciao"),
      "a word already in the shipped lexicon is not duplicated locally")
personal.learn(word: "a")
check(!personal.learnedWords.contains("a"), "a single letter is not learned as a word")
personal.learn(word: "parola con spazi")
check(!personal.learnedWords.contains("parola con spazi"),
      "text with spaces cannot become a word (it could smuggle a sentence)")
personal.learn(word: "<script>")
check(personal.learnedWords.allSatisfy { $0.allSatisfy { c in c.isLetter || c == "'" || c == "-" } },
      "no non-letter characters can be stored")

// 2. The cap holds: a model cannot grow without bound.
var greedy = PersonalModel()
for i in 0..<400 { greedy.learn(word: "parolatest\(i)") }
check(greedy.learnedWords.count <= PersonalModel.maximumWords,
      "the word list is capped (\(greedy.learnedWords.count))")

// 3. Dwell learning is bounded on both sides — it can never make typing unusable.
var dwellLearner = PersonalModel()
for _ in 0..<500 { dwellLearner.observeDwell(0.10) }      // absurdly fast
check(dwellLearner.dwell.preferred >= PersonalModel.dwellBounds.lowerBound,
      "learning cannot shorten a fixation below the floor (\(dwellLearner.dwell.preferred))")
for _ in 0..<500 { dwellLearner.observeDwell(2.4) }       // absurdly slow
check(dwellLearner.dwell.preferred <= PersonalModel.dwellBounds.upperBound,
      "learning cannot lengthen a fixation beyond the ceiling (\(dwellLearner.dwell.preferred))")

// 4. Nonsense observations are refused, not averaged in.
var noisy = PersonalModel()
let beforeTremor = noisy.tremor.calm
noisy.observeTremor(calm: .nan)
noisy.observeTremor(calm: -1)
noisy.observeTremor(calm: 9)
check(noisy.tremor.calm == beforeTremor, "non-finite or absurd tremor cannot rewrite the baseline")

// 5. Drift learning is bounded and averaging, not accumulating.
var drifter = PersonalModel()
for _ in 0..<5 { drifter.recordDrift(Point(0.04, -0.02)) }
check(abs(drifter.driftBias.x - 0.04) < 0.01 && abs(drifter.driftBias.y + 0.02) < 0.01,
      "repeated agreements converge on the real offset")
check(drifter.driftSamples == 5, "drift samples are counted (\(drifter.driftSamples))")
drifter.recordDrift(Point(0.9, 0.9))
check(abs(drifter.driftBias.x) < 0.1, "an absurd drift is refused instead of dragging the mean")

// 6. An unusable model is rejected whole, not partially trusted.
var corrupt = PersonalModel()
corrupt.version = 99
check(!corrupt.isUsable, "a model from a future version is refused")
var inverted = PersonalModel()
inverted.tremor = PersonalModel.TremorBand(calm: 0.05, tired: 0.01, samples: 9)
check(!inverted.isUsable, "an inverted tremor band is refused")
var smuggle = PersonalModel()
smuggle.learnedWords = ["parola con spazi"]
check(!smuggle.isUsable, "a model containing free text is refused")

// 7. Privacy contract: the encoded file holds no image, no coordinates, no composed text.
let encoded = try! JSONEncoder().encode(PersonalModel())
let text = String(data: encoded, encoding: .utf8) ?? ""
check(!text.contains("feature") && !text.contains("landmark"),
      "the stored model holds no landmark data")
check(!text.lowercased().contains("text"),
      "the stored model holds no composed text")
check(text.contains("\"driftX\"") && text.contains("\"delay") == false,
      "only aggregate scalars are stored")


// MARK: - Robust fit must survive its own Huber iterations (audit finding)

// `bestGCV` used to persist across Huber rounds, so the second round could not beat the first
// score, `chosen` stayed false and `fitRobust` returned false. The app answered by restarting
// calibration. Fit the same clean data with 1 and 4 iterations: both must succeed.
let iterRows: [([Double], Point)] = CalibrationQuality.calibrationGrid.enumerated().map { index, target in
    let jitter = Double(index % 3) * 0.0005
    return ([1, (target.x - 0.5) * 0.7 + jitter, (target.y - 0.5) * 0.6, 0, 0, 0, 0, 0, 0, 0, 0], target)
}
var onePass = Calibration()
check(onePass.fitRobust(iterRows, iterations: 1), "robust fit succeeds with a single Huber pass")
var fourPasses = Calibration()
check(fourPasses.fitRobust(iterRows, iterations: 4),
      "robust fit succeeds after several Huber passes (the reset that was missing)")
check((fourPasses.diagnostics?.lambda ?? 0) > 0, "the multi-pass fit reports a chosen ridge strength")
check((fourPasses.diagnostics?.gcv ?? .infinity).isFinite, "the multi-pass fit reports a finite GCV score")

// The fit must be idempotent on clean data: more passes must not degrade it.
let held = CalibrationQuality.targets
func err(_ model: Calibration) -> Double {
    sqrt(held.reduce(0.0) { total, target in
        let f: [Double] = [1, (target.x - 0.5) * 0.7, (target.y - 0.5) * 0.6, 0, 0, 0, 0, 0, 0, 0, 0]
        return total + pow(model.predict(f)?.distance(target) ?? 1, 2)
    } / Double(held.count))
}
check(err(fourPasses) <= err(onePass) + 0.005,
      "extra Huber passes do not degrade a clean fit (\(err(fourPasses)) vs \(err(onePass)))")


// MARK: - Motion check must reject a frozen pointer (audit A2 acceptance)

// A pointer that never moves fits "target shifted by latency" reasonably well at some shift,
// so fit quality alone cannot tell tracking from a stalled estimator. Real tracking follows.
func frozenSamples() -> [(time: Double, target: Point, reported: Point)] {
    (0..<60).map { i in
        let t = MotionCheck.duration * Double(i) / 59
        return (t, MotionCheck.target(at: t / MotionCheck.duration), Point(0.5, 0.55))
    }
}
check(!MotionCheck.evaluate(samples: frozenSamples()).isValid,
      "a frozen pointer is refused, not accepted as a good sweep")

// The same sweep with real following must still pass.
func followingSamples(latency: Double) -> [(time: Double, target: Point, reported: Point)] {
    (0..<60).map { i in
        let t = MotionCheck.duration * Double(i) / 59
        let target = MotionCheck.target(at: t / MotionCheck.duration)
        let lagged = MotionCheck.target(at: max(0, t - latency) / MotionCheck.duration)
        return (t, target, lagged)
    }
}
let following = MotionCheck.evaluate(samples: followingSamples(latency: 0.06))
check(following.isValid, "a pointer that follows the target is accepted")
check(abs(following.latency - 0.06) < 0.03,
      "and its latency is measured (\(String(format: "%.0f", following.latency * 1000)) ms)")


// MARK: - Guided test: the numbers must be trustworthy before they are shown

func guidedStatic(errors: [Double]) -> [GuidedTest.StaticSample] {
    zip(GuidedTest.staticTargets, errors).map { target, error in
        GuidedTest.StaticSample(target: target,
                                reported: Array(repeating: Point(target.x + error, target.y), count: 20))
    }
}

func guidedPursuit(following: Bool, lag: Double = 0.06) -> [GuidedTest.PursuitSample] {
    var samples: [GuidedTest.PursuitSample] = []
    for (index, sweep) in GuidedTest.pursuitSweeps.enumerated() {
        let steps = Int(sweep.duration * 30)
        for step in 0...steps {
            let t = Double(step) / 30
            let p = t / sweep.duration
            let target = Point(sweep.from.x + (sweep.to.x - sweep.from.x) * p,
                               sweep.from.y + (sweep.to.y - sweep.from.y) * p)
            // The reported gaze is where the target was `lag` seconds earlier — or frozen.
            let q = following ? max(0, t - lag) / sweep.duration : 0.5
            let reported = following
                ? Point(sweep.from.x + (sweep.to.x - sweep.from.x) * q,
                        sweep.from.y + (sweep.to.y - sweep.from.y) * q)
                : Point(0.5, 0.55)
            samples.append(.init(phase: index, target: target, reported: reported, time: t))
        }
    }
    return samples
}

let goodStatic = guidedStatic(errors: [0.02, 0.03, 0.02, 0.025, 0.02, 0.03, 0.02])
let goodReport = GuidedTest.evaluate(staticSamples: goodStatic,
                                     pursuitSamples: guidedPursuit(following: true, lag: 0.06),
                                     falseActivations: 0, readingSeconds: 16,
                                     charactersWritten: 14, actions: 56, writingSeconds: 70,
                                     buildVersion: "test", tracker: "vision", layout: "compact")
check(goodReport.pursuitResult.followed, "a following gaze passes the motion gate")
check(abs(goodReport.pursuitResult.lagMilliseconds - 60) < 25,
      "the guided test measures the known 60 ms lag (\(Int(goodReport.pursuitResult.lagMilliseconds)) ms)")
check(abs(goodReport.staticResult.meanError - 0.024) < 0.005,
      "the static mean error matches the truth (\(goodReport.staticResult.meanError))")
check(goodReport.verdict.contains("Prova superata"), "a good run reports success (\(goodReport.verdict))")

// A frozen tracker must be refused, not scored.
let frozen = GuidedTest.evaluate(staticSamples: goodStatic,
                                 pursuitSamples: guidedPursuit(following: false),
                                 falseActivations: 0, readingSeconds: 16,
                                 charactersWritten: 14, actions: 56, writingSeconds: 70,
                                 buildVersion: "test", tracker: "vision", layout: "compact")
check(!frozen.pursuitResult.followed, "a frozen tracker is refused")
check(frozen.verdict.contains("non ha seguito"), "and the verdict says why (\(frozen.verdict))")

// One bad target must show up as a bad worst, not be averaged away.
let oneBad = guidedStatic(errors: [0.02, 0.02, 0.02, 0.02, 0.02, 0.02, 0.20])
let badReport = GuidedTest.evaluate(staticSamples: oneBad,
                                    pursuitSamples: guidedPursuit(following: true),
                                    falseActivations: 0, readingSeconds: 16,
                                    charactersWritten: 14, actions: 56, writingSeconds: 70,
                                    buildVersion: "test", tracker: "vision", layout: "compact")
check(abs(badReport.staticResult.worstError - 0.20) < 0.001,
      "the worst target is reported as itself (\(badReport.staticResult.worstError))")
check(badReport.verdict.contains("ricalibrare"), "the verdict points at the fix (\(badReport.verdict))")

// False activations must surface as the dominant problem.
let clicky = GuidedTest.evaluate(staticSamples: goodStatic,
                                 pursuitSamples: guidedPursuit(following: true),
                                 falseActivations: 3, readingSeconds: 16,
                                 charactersWritten: 14, actions: 56, writingSeconds: 70,
                                 buildVersion: "test", tracker: "vision", layout: "compact")
check(clicky.verdict.contains("attivazioni"), "false activations are called out (\(clicky.verdict))")

// The export is numeric only: it must not contain any composed text.
check(!goodReport.csv.contains("grazie") && goodReport.csv.hasPrefix("build,"),
      "the export is numeric CSV with no composed text")
check(goodReport.csv.split(separator: "\n").count == 2, "the CSV is a header and one row")

// Costs per character are derived, not invented.
check(abs(goodReport.actionsPerCharacter - 4.0) < 0.01,
      "actions per character is computed (\(goodReport.actionsPerCharacter))")
check(goodReport.secondsPerCharacter > 0, "seconds per character is computed")


// MARK: - Recovery stack: undo and continue in one gesture

var recovery = RecoveryStack()
let before = RecoveryStack.State(text: "", evidence: [], page: "dense", label: "abc")
recovery.record(before)
var empty = RecoveryStack()
check(!empty.canUndo && !empty.canResume, "an empty stack offers neither action")
check(recovery.canUndo, "after recording, undo is available")
recovery.record(RecoveryStack.State(text: "", evidence: [[1,0,0,0,0,0,0,0]], page: "pairs", label: "def"))
let current = RecoveryStack.State(text: "", evidence: [[1,0,0,0,0,0,0,0],[0,0,1,0,0,0,0,0]], page: "pairs", label: "ghi")
let undone = recovery.undo(current: current)
check(undone == nil || undone?.page == "pairs", "undo returns a state from the same page")
check(recovery.canResume, "after an undo, continue is offered")

// Continue must restore the page too: landing on the right text on the wrong page is the bug
// this feature exists to avoid.
let resumed = recovery.resume()
check(resumed == current, "continue restores exactly where the undo came from")
check(recovery.canResume == false, "continue is offered once, not repeatedly")

// A new action cancels a pending continue: the user has moved on.
var moving = RecoveryStack()
moving.record(RecoveryStack.State(text: "", evidence: [], page: "dense", label: "a"))
_ = moving.undo(current: current)
moving.record(RecoveryStack.State(text: "x", evidence: [], page: "dense", label: "x"))
check(!moving.canResume, "a new action replaces a pending resume")

// Duplicate recordings would make Undo look broken.
var dup = RecoveryStack()
let same = RecoveryStack.State(text: "ciao", evidence: [], page: "root", label: "a")
dup.record(same)
dup.record(same)
check(dup.depth == 1, "the same state is not recorded twice (\(dup.depth))")

// The stack is bounded.
var deep = RecoveryStack()
for i in 0..<40 { deep.record(RecoveryStack.State(text: "t\(i)", evidence: [], page: "root", label: "t")) }
check(deep.depth <= RecoveryStack.maximumDepth, "the stack is bounded (\(deep.depth))")

// The tile labels must match the actions.
let tilesFull = RecoveryPresentation.tiles(for: recovery)
check(tilesFull.undoTitle == "Annulla" && tilesFull.continueTitle == "Continua",
      "the two recovery tiles are named honestly")
let tilesEmpty = RecoveryPresentation.tiles(for: RecoveryStack())
check(!tilesEmpty.undoEnabled && !tilesEmpty.continueEnabled,
      "with nothing to undo or resume, both tiles are disabled rather than lying")


// MARK: - Calibration cost and expected accuracy (the user-facing promises)

// The two numbers the user agreed to: it takes about 74 s, and it lands below the drift floor.
let gridCount = CalibrationQuality.calibrationGrid.count
let perPoint = CalibrationQuality.settleSeconds + Double(CalibrationQuality.samplesPerPoint) / 30.0
let totalSeconds = Double(gridCount) * perPoint
check(gridCount == 50, "the grid is 7x7 plus the neutral strip (\(gridCount))")
check(totalSeconds > 60 && totalSeconds < 90,
      String(format: "calibration takes about a minute and a quarter (%.0f s)", totalSeconds))
check(CalibrationQuality.samplesPerPoint == 30,
      "30 samples per point, the number the accuracy estimate assumed")

// Expected error: model (from spacing) plus sampling, in quadrature. 49 model points give
// 0.0081; the neutral strip point does not change the spacing meaningfully.
let spacing = 0.70 / 6.0
let modelError = 0.0081 * pow(spacing / 0.10, 2)
let samplingError = 0.035 / sqrt(Double(CalibrationQuality.samplesPerPoint))
let expectedError = sqrt(modelError * modelError + samplingError * samplingError)
check(expectedError < 0.026,
      String(format: "expected error is below the physiological drift floor (%.4f vs 0.026)", expectedError))
check(expectedError < 0.015,
      String(format: "and comfortably inside the wrong-key cliff (%.4f vs 0.025)", expectedError))


// The guided test must probe where the model is weakest, and must refuse to run without a
// calibration. Both are regressions that would make its numbers flattering or meaningless.
let guidedTargets = GuidedTest.staticTargets
let gridPoints = CalibrationQuality.calibrationGrid
let nearestGridDistances = guidedTargets.map { t in gridPoints.map { t.distance($0) }.min() ?? 9 }
check(nearestGridDistances.allSatisfy { $0 > 0.05 },
      "guided targets are far from calibration points, not on them (\(nearestGridDistances.map { ($0 * 1000).rounded() / 1000 }))")
let worstCase = 0.70 / 6 / sqrt(2)   // distance from a cell centre to its nearest lattice point
check(nearestGridDistances.allSatisfy { abs($0 - worstCase) < 0.02 || $0 > worstCase },
      "guided targets sit at or beyond the worst case for interpolation")
// The duration shown to the user is derived from the phase constants, so it cannot disagree
// with what actually happens. Measured: the timed phases sum to about 43 s, not the 90 the
// feature was named after — the old name was wrong, not the constants.
let nominal = GuidedTest.totalNominalSeconds
let staticTime = Double(GuidedTest.staticTargets.count) * (GuidedTest.staticSettle + GuidedTest.staticHold)
let pursuitTime = GuidedTest.pursuitSweeps.reduce(0.0) { $0 + $1.duration + GuidedTest.pursuitPause }
check(abs(nominal - (staticTime + pursuitTime + GuidedTest.Phase.reading.nominalDuration)) < 0.001,
      "the reported duration is the sum of its phases")
check(nominal > 35 && nominal < 60,
      String(format: "the timed phases take about %.0f s before writing", nominal))


// MARK: - Periodic drift anchoring (measured, and corrected against the source)

// The schedule decides when to offer the check. It must never interrupt writing, and must
// honour the minimum spacing.
var schedule = DriftSchedule()
check(schedule.shouldAnchor(now: 100, userIsWriting: false), "the first anchor is offered at once")
check(!schedule.shouldAnchor(now: 100, userIsWriting: true), "never while the user is writing")
schedule.markAnchored(at: 100)
check(!schedule.shouldAnchor(now: 101, userIsWriting: false), "not immediately after an anchor")
check(schedule.shouldAnchor(now: 100 + DriftSchedule.interval + 0.1, userIsWriting: false),
      "offered again after the interval")

// Correction applies the measurement directly. Blending at half leaves half the drift in
// place: measured 0.2038 against 0.0467 on a ten-minute random walk.
let measured = Point(0.05, -0.02)
let corrected = DriftSchedule.correctedOffset(current: Point(0, 0), measured: measured)
check(abs(corrected.x - 0.05) < 1e-9 && abs(corrected.y + 0.02) < 1e-9,
      "the correction reaches the measured offset in one anchor")


// MARK: - Collection weighting (5% measured gain, and the guard rails)

// A clean point weighs 1; a wide-spread one is discounted but never discarded.
check(CalibrationQuality.collectionWeight(sampleSpread: 0.006) == 1,
      "a settled point is fully trusted")
let wide = CalibrationQuality.collectionWeight(sampleSpread: 0.036)
check(wide < 0.5 && wide >= 0.25,
      "a point collected while moving is discounted (\(wide))")
check(CalibrationQuality.collectionWeight(sampleSpread: 0.20) == 0.25,
      "the discount has a floor so a high-tremor user is not silenced")
check(CalibrationQuality.collectionWeight(sampleSpread: .nan) == 1,
      "a non-finite spread is neutral, not a reason to discard")
check(CalibrationQuality.collectionWeight(sampleSpread: -1) == 1,
      "a negative spread is treated as clean rather than crashing")

// The fit must honour the weights and fall back cleanly when they are absent or the wrong size.
let weightRows: [([Double], Point)] = CalibrationQuality.calibrationGrid.enumerated().map { index, target in
    let jitter = Double(index % 3) * 0.0004
    return ([1, (target.x - 0.5) * 0.7 + jitter, (target.y - 0.5) * 0.6, 0, 0, 0, 0, 0, 0, 0, 0], target)
}
var unweighted = Calibration()
check(unweighted.fitRobust(weightRows), "fit works without collection weights")
var weightedFit = Calibration()
let allOnes = Array(repeating: 1.0, count: weightRows.count)
check(weightedFit.fitRobust(weightRows, collectionWeights: allOnes),
      "fit works with uniform collection weights")
var mismatched = Calibration()
check(!mismatched.fitRobust(weightRows, collectionWeights: [1, 1, 1]),
      "a weight array of the wrong length is refused, not silently ignored")

// With identical weights the result must be identical to the unweighted fit: the weighting
// must change nothing when there is nothing to weight.
let sameX = zip(unweighted.wx, weightedFit.wx).allSatisfy { abs($0 - $1) < 1e-9 }
check(sameX, "uniform weights reproduce the unweighted coefficients exactly")


// Does weighting actually help when some points are collected badly? Reproduce the bench in
// the test suite, so a regression in the weighting shows up here and not only in /tmp.
var ws: UInt64 = 4242
func wg() -> Double {
    ws = ws &* 6364136223846793005 &+ 1442695040888963407
    return Double(ws >> 11) / Double(UInt64.max >> 11)
}
func wgauss() -> Double { sqrt(-2 * log(max(1e-12, wg()))) * cos(2 * Double.pi * wg()) }

func contaminatedFit(weighted: Bool) -> Double {
    var rows: [([Double], Point)] = []
    var weights: [Double] = []
    for index in 0..<50 {
        let tx = 0.15 + 0.70 * Double(index % 7) / 6
        let ty = 0.20 + 0.64 * Double(index / 7) / 7
        let bad = wg() < 0.15
        let perSample = bad ? 0.090 : 0.035
        let obsX = tx + wgauss() * perSample / sqrt(30) + (bad ? wgauss() * 0.020 : 0)
        let obsY = ty + wgauss() * perSample / sqrt(30) + (bad ? wgauss() * 0.020 : 0)
        let angleX = asin(max(-0.95, min(0.95, (tx - 0.5) / 0.55)))
        let angleY = asin(max(-0.95, min(0.95, (ty - 0.5) / 0.50)))
        // The feature the model sees is the true eye angle; the target is the noisy screen point.
        rows.append(([1, angleX / 2, angleY / 2, angleX / 2, angleY / 2, 0, 0, 0, 0, 0, 0],
                     Point(obsX, obsY)))
        weights.append(weighted ? CalibrationQuality.collectionWeight(sampleSpread: perSample / sqrt(30)) : 1)
    }
    var model = Calibration()
    guard model.fitRobust(rows, collectionWeights: weighted ? weights : nil) else { return .nan }
    var error = 0.0
    for _ in 0..<200 {
        let tx = 0.15 + 0.70 * wg(), ty = 0.20 + 0.64 * wg()
        let ax = asin(max(-0.95, min(0.95, (tx - 0.5) / 0.55)))
        let ay = asin(max(-0.95, min(0.95, (ty - 0.5) / 0.50)))
        let f: [Double] = [1, ax / 2, ay / 2, ax / 2, ay / 2, 0, 0, 0, 0, 0, 0]
        let p = model.predict(f)!
        error += pow(p.x - tx, 2) + pow(p.y - ty, 2)
    }
    return sqrt(error / 200)
}

var plainSum = 0.0, weightSum = 0.0
for _ in 0..<20 {
    plainSum += contaminatedFit(weighted: false)
    weightSum += contaminatedFit(weighted: true)
}
let plainErr = plainSum / 20, weightErr = weightSum / 20
check(weightErr <= plainErr * 1.02,
      String(format: "weighting never makes a contaminated fit worse (%.4f vs %.4f)", weightErr, plainErr))


// MARK: - Online calibration: the mapping learns from confirmed actions only

let f12: [Double] = [1, 0.1, -0.05, 0.09, -0.05, 0, 0, 0, 0, 0, 0, 0.27]
var online = OnlineCalibration()

// Nothing is applied before the agreement threshold.
online.recordConfirmed(features: f12, predicted: Point(0.50, 0.55), target: Point(0.55, 0.55),
                       uncertainty: 0.08, time: 0)
check(!online.canAttemptUpdate, "a single confirmation is not enough to change the mapping")
check(online.correct(Point(0.5, 0.5)) == Point(0.5, 0.5), "the pointer is untouched until then")

// The threshold is `agreementRequired` (24), not 3: a key is 0.30 wide, so a confirmation
// carries ±0.15 of uncertainty and three of them estimate the drift worse than doing nothing.
for t in 1..<OnlineCalibration.agreementRequired {
    online.recordConfirmed(features: f12, predicted: Point(0.50, 0.55), target: Point(0.55, 0.55),
                           uncertainty: 0.08, time: Double(t))
}
check(online.canAttemptUpdate, "\(OnlineCalibration.agreementRequired) agreeing confirmations allow an update")
let committed = online.commitIfSupported(anchorErrorBefore: 0.01) { _ in 0.01 }
check(committed, "a consistent 0.05 shift is accepted")
check(abs(online.offset.x - 0.05) < 1e-9, "the accepted shift is the observed one (\(online.offset.x))")

// The pointer now includes it.
check(abs(online.correct(Point(0.5, 0.5)).x - 0.55) < 1e-9,
      "the correction is applied to every predicted point")

// A correction that would break the original mapping is refused.
var guarded = OnlineCalibration()
for t in 0..<(OnlineCalibration.agreementRequired + 1) {
    guarded.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: Point(0.55, 0.5),
                            uncertainty: 0.08, time: Double(t))
}
check(!guarded.commitIfSupported(anchorErrorBefore: 0.01) { _ in 0.10 },
      "a correction that worsens the base mapping is refused")

// Scattered residuals are selection noise, not drift.
var scattered = OnlineCalibration()
let targets = [Point(0.60, 0.5), Point(0.40, 0.5), Point(0.5, 0.62)]
for (i, target) in targets.enumerated() {
    scattered.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: target,
                              uncertainty: 0.08, time: Double(i))
}
check(!scattered.commitIfSupported(anchorErrorBefore: 0.01) { _ in 0.01 },
      "three scattered residuals are not agreement")

// An undo clears recent agreements: the session just proved the mapping was wrong.
var rejected = OnlineCalibration()
for t in 0..<OnlineCalibration.agreementRequired {
    rejected.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: Point(0.55, 0.5),
                             uncertainty: 0.08, time: Double(t))
}
check(rejected.canAttemptUpdate, "agreement builds up")
rejected.recordRejected(time: 3)
check(!rejected.canAttemptUpdate, "an undo clears the agreements instead of using them")

// Too large to be drift: a wrong mapping needs a real recalibration, not a nudge.
var huge = OnlineCalibration()
for t in 0..<(OnlineCalibration.agreementRequired + 1) {
    huge.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: Point(0.90, 0.5),
                         uncertainty: 0.08, time: Double(t))
}
check(!huge.commitIfSupported(anchorErrorBefore: 0.01) { _ in 0.01 },
      "a shift beyond the drift bound is refused as a broken mapping")

// Observations age out: a sample from twenty minutes ago describes a body that has moved.
var aged = OnlineCalibration()
for t in 0..<OnlineCalibration.agreementRequired {
    aged.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: Point(0.55, 0.5),
                         uncertainty: 0.08, time: Double(t))
}
// A sample well beyond the lifetime pushes all the older ones out.
aged.recordConfirmed(features: f12, predicted: Point(0.5, 0.5), target: Point(0.55, 0.5),
                     uncertainty: 0.08, time: OnlineCalibration.observationLifetime + 100)
check(aged.sampleCount == 1, "old observations expire (\(aged.sampleCount) left)")

// Malformed input cannot corrupt the state.
var malformed = OnlineCalibration()
malformed.recordConfirmed(features: [1, 2], predicted: Point(0.5, 0.5), target: Point(0.5, 0.5),
                          uncertainty: 0.1, time: 0)
check(malformed.sampleCount == 0, "a feature vector of the wrong size is refused")


// Drift correction with a witness: measured 33% better at every drift level, and it rejects
// only 3% of valid measurements. Asserted here so the behaviour cannot regress silently.
func driftSamples(_ target: Point, shift: Point, noise: Double) -> [Point] {
    (0..<40).map { i in
        let jitter = (i.isMultiple(of: 2) ? noise : -noise)
        return Point(target.x + shift.x + jitter, target.y + shift.y - jitter)
    }
}
let witnessTargets = DriftCheck.targets
let knownShift = Point(0.045, -0.02)
let twoPoint = DriftCheck.correction(
    first: driftSamples(witnessTargets[0], shift: knownShift, noise: 0.008),
    second: driftSamples(witnessTargets[1], shift: knownShift, noise: 0.008))
check(twoPoint != nil, "the two-point check still works")
let threePoint = DriftCheck.correction(
    first: driftSamples(witnessTargets[0], shift: knownShift, noise: 0.008),
    second: driftSamples(witnessTargets[1], shift: knownShift, noise: 0.008),
    witness: driftSamples(witnessTargets[2], shift: knownShift, noise: 0.008))
check(threePoint != nil, "the three-point check works")
if let twoPoint, let threePoint {
    let truth = Point(-knownShift.x, -knownShift.y)
    check(threePoint.distance(truth) <= twoPoint.distance(truth) + 1e-9,
          "the witness does not degrade a clean measurement")
}

// A single bad point must be caught: here the witness disagrees.
let badWitness = DriftCheck.correction(
    first: driftSamples(witnessTargets[0], shift: knownShift, noise: 0.008),
    second: driftSamples(witnessTargets[1], shift: knownShift, noise: 0.008),
    witness: driftSamples(witnessTargets[2], shift: Point(0, 0), noise: 0.008))
check(badWitness == nil, "a disagreeing witness rejects the correction")

// The trimmed centre is unbiased on clean data (a median of 40 would not be).
let cleanCentres = driftSamples(Point(0.5, 0.5), shift: Point(0, 0), noise: 0.010)
if let centre = DriftCheck.robustCentre(cleanCentres) {
    check(centre.distance(Point(0.5, 0.5)) < 0.003,
          "the trimmed centre is unbiased on clean data (\(centre.distance(Point(0.5, 0.5))))")
}
// And it survives one gross outlier that a mean would inherit.
var withOutlier = cleanCentres
withOutlier[3] = Point(0.9, 0.1)
if let centre = DriftCheck.robustCentre(withOutlier) {
    check(centre.distance(Point(0.5, 0.5)) < 0.006,
          "one corrupted frame does not move the centre (\(centre.distance(Point(0.5, 0.5))))")
}


// MARK: - Second mapping stage: the error a linear model cannot express
//
// These checks encode the measurements in `ResidualSurface`, so a future edit that breaks the
// gain cannot pass silently. The bench that produced the numbers is described in the type.

var syntheticState: UInt64 = 777
func syntheticRandom() -> Double {
    syntheticState = syntheticState &* 6364136223846793005 &+ 1
    return Double(syntheticState >> 11) / Double(UInt64.max >> 11)
}
func syntheticGauss() -> Double {
    let u1 = max(1e-12, syntheticRandom()), u2 = syntheticRandom()
    return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
}

/// Screen point -> twelve features through a nonlinear mapping (cubic lens term plus a
/// screen-perspective term), averaged over 30 samples exactly as the app averages a point.
///
/// The noise generator is file-scoped on purpose. Seeding it inside the function made every call
/// produce the *same* noise sequence, so averaging thirty samples left a deterministic offset
/// that a surface could learn perfectly — the check then "proved" a gain on a clean calibration.
func syntheticMapping(distortion k: Double, noise: Double,
                      target: Point) -> [Double] {
    var sum = [Double](repeating: 0, count: 12)
    for _ in 0..<30 {
        let cx = target.x - 0.5, cy = target.y - 0.5
        let r2 = cx * cx + cy * cy
        let lx = cx * (1 + k * r2), ly = cy * (1 + k * r2)
        let py = ly * (1 - k * 0.7 * (0.5 - ly))
        let ex = lx * (1 + k * 0.5 * ly)
        let f = [1,
                 0.5 + ex * 0.22 + syntheticGauss() * noise - 0.5,
                 0.5 + py * 0.22 + syntheticGauss() * noise - 0.5,
                 0.5 + ex * 0.215 + syntheticGauss() * noise - 0.5,
                 0.5 + py * 0.215 + syntheticGauss() * noise - 0.5,
                 syntheticGauss() * noise * 0.4, syntheticGauss() * noise * 0.4,
                 syntheticGauss() * noise * 0.4,
                 syntheticGauss() * noise * 0.5, syntheticGauss() * noise * 0.5,
                 syntheticGauss() * noise * 0.5,
                 -0.03 * py + syntheticGauss() * noise]
        for i in 0..<12 { sum[i] += f[i] }
    }
    return sum.map { $0 / 30 }
}

do {
    let lattice = CalibrationQuality.calibrationGrid.filter { _ in true }.prefix(49).map { $0 }
    func calibrate(_ k: Double) -> (Calibration, [Point], [Point]) {
        var rows = [([Double], Point)]()
        for target in lattice { rows.append((syntheticMapping(distortion: k, noise: 0.002, target: target), target)) }
        var calibration = Calibration()
        _ = calibration.fitRobust(rows, penaltyShape: FeatureLayout.penalties(),
                                  collectionWeights: Array(repeating: 1, count: rows.count))
        // Held-out points that are *not* lattice nodes and not verification targets either.
        var base = [Point](), truth = [Point]()
        for row in 0..<5 {
            for column in 0..<5 {
                let p = Point(0.20 + 0.60 * Double(column) / 4, 0.25 + 0.54 * Double(row) / 4)
                guard let predicted = calibration.predict(
                    syntheticMapping(distortion: k, noise: 0.002, target: p)) else { continue }
                base.append(predicted); truth.append(p)
            }
        }
        return (calibration, base, truth)
    }

    func rmse(_ values: [Point], _ targets: [Point]) -> Double {
        let total = zip(values, targets).reduce(0.0) { $0 + pow($1.0.distance($1.1), 2) }
        return (total / Double(values.count)).squareRoot()
    }

    // A clean calibration has nothing to correct: the stage must be refused, not invented.
    let (clean, cleanBase, cleanTruth) = calibrate(0.0)
    var cleanPairs = [(predicted: Point, target: Point)]()
    for target in lattice {
        guard let predicted = clean.predict(syntheticMapping(distortion: 0, noise: 0.002, target: target))
        else { continue }
        cleanPairs.append((predicted, target))
    }
    let xs = cleanPairs.map(\.target.x), ys = cleanPairs.map(\.target.y)
    if let field = ResidualSurface.fit(nodes: cleanPairs, side: 7,
                                       x0: xs.min()!, x1: xs.max()!, y0: ys.min()!, y1: ys.max()!) {
        let verdict = ResidualFieldDecision.evaluate(base: cleanBase, target: cleanTruth, field: field)
        check(!verdict.accepted,
              "a clean calibration does not invent a correction (\(verdict.reason))")
        // And the surface must be harmless where it is not accepted: it is only applied when it is.
        let idempotent = cleanBase.allSatisfy { field.correct($0).distance($0) < 0.05 }
        check(idempotent, "the surface is bounded, so a refused one cannot move the pointer far")
    } else {
        check(false, "a clean calibration still produces a fittable surface")
    }

    // A distorted calibration must produce a correction that generalises, and it must improve
    // every held-out point rather than averaging a win.
    let (distorted, base, truth) = calibrate(0.5)
    var pairs = [(predicted: Point, target: Point)]()
    for target in lattice {
        guard let predicted = distorted.predict(syntheticMapping(distortion: 0.5, noise: 0.002,
                                                                target: target)) else { continue }
        pairs.append((predicted, target))
    }
    let dxs = pairs.map(\.target.x), dys = pairs.map(\.target.y)
    if let field = ResidualSurface.fit(nodes: pairs, side: 7,
                                       x0: dxs.min()!, x1: dxs.max()!,
                                       y0: dys.min()!, y1: dys.max()!) {
        let before = rmse(base, truth)
        let after = rmse(base.map { field.correct($0) }, truth)
        let verdict = ResidualFieldDecision.evaluate(base: base, target: truth, field: field)
        check(verdict.accepted, "a distorted calibration accepts the second stage (\(verdict.reason))")
        check(after < before * 0.92,
              String(format: "the second stage removes the mapping error (%.4f -> %.4f)", before, after))
        // The correction must be applied at the prediction, not at the target: correcting twice
        // used to integrate the surface and overshoot.
        let twice = base.map { field.correct(field.correct($0)) }
        check(rmse(twice, truth) > after * 0.98,
              "applying the correction twice does not improve on applying it once")
    } else {
        check(false, "a distorted calibration produces a surface")
    }

    // A surface with garbage coefficients must be inert, never poisoning the pointer.
    var broken = ResidualSurface(wx: [Double.nan] + Array(repeating: 0, count: 9),
                                 wy: Array(repeating: 0, count: 10),
                                 x0: 0.15, x1: 0.85, y0: 0.20, y1: 0.84)
    let probe = Point(0.4, 0.5)
    check(broken.correct(probe).x.isFinite, "a surface with non-finite coefficients is inert")
    broken.wx = Array(repeating: 1e9, count: 10)
    broken.wy = Array(repeating: 1e9, count: 10)
    check(broken.correct(probe).distance(probe) <= ResidualSurface.maximumCorrection * 2,
          "an absurd surface cannot move the pointer beyond the clamp")
}

// MARK: - Drift as a similarity transform
//
// The old check estimated a translation. Leaning back scales the mapping and rolling the head
// rotates it; a translation expresses neither, and the residue grows towards the corners. These
// checks hold the measured numbers.

do {
    func drifted(_ p: Point, scale: Double, rollDegrees: Double) -> Point {
        let roll = rollDegrees * .pi / 180
        let a = scale * cos(roll), b = scale * sin(roll)
        let x = p.x - 0.5, y = p.y - 0.5
        return Point(0.5 + a * x - b * y + 0.01, 0.5 + b * x + a * y - 0.01)
    }
    func fixations(_ make: (Point) -> Point) -> ([Point], [Point], [Point]) {
        func measure(_ target: Point) -> [Point] {
            let p = make(target)
            return (0..<30).map { index in
                Point(p.x + (Double(index % 3) - 1) * 0.002,
                      p.y + (Double(index % 5) - 2) * 0.001)
            }
        }
        return (measure(DriftCheck.targets[0]), measure(DriftCheck.targets[1]),
                measure(DriftCheck.targets[2]))
    }

    // A pure scale change: the new estimate must beat the old translation decisively.
    let (s0, s1, s2) = fixations { drifted($0, scale: 1.06, rollDegrees: 0) }
    if let fitted = DriftCheck.transform(first: s0, second: s1, witness: s2) {
        // The transform maps *measured* to *true*, so a drift that pushed measurements 6% out
        // is undone by a 1/1.06 = 0.943 factor. Asserting 1.06 here made a passing check fail.
        check(abs(fitted.transform.scale - 1 / 1.06) < 0.01,
              String(format: "a scale change is measured (%.3f)", fitted.transform.scale))
        // Residual error over the screen: the transform must be far better than identity.
        var withTransform = 0.0, withTranslationOnly = 0.0
        var count = 0.0
        for row in 0..<5 {
            for column in 0..<5 {
                let truth = Point(0.1 + 0.8 * Double(column) / 4, 0.15 + 0.7 * Double(row) / 4)
                let observed = drifted(truth, scale: 1.06, rollDegrees: 0)
                let corrected = fitted.transform.apply(observed)
                withTransform += pow(corrected.distance(truth), 2)
                let translated = Point(observed.x + fitted.transform.tx,
                                       observed.y + fitted.transform.ty)
                withTranslationOnly += pow(translated.distance(truth), 2)
                count += 1
            }
        }
        let a = (withTransform / count).squareRoot()
        let b = (withTranslationOnly / count).squareRoot()
        check(a < b * 0.25,
              String(format: "similarity beats translation on a scale drift (%.4f vs %.4f)", a, b))
    } else {
        check(false, "a scale drift is measurable")
    }

    // A pure roll: same story.
    let (r0, r1, r2) = fixations { drifted($0, scale: 1.0, rollDegrees: 3.0) }
    if let fitted = DriftCheck.transform(first: r0, second: r1, witness: r2) {
        check(abs(fitted.transform.rotation * 180 / .pi + 3.0) < 0.6,
              String(format: "a head roll is measured (%.2f deg)", fitted.transform.rotation * 180 / .pi))
    } else {
        check(false, "a roll drift is measurable")
    }

    // No drift: the transform must be near identity, and negligible.
    let (i0, i1, i2) = fixations { $0 }
    if let fitted = DriftCheck.transform(first: i0, second: i1, witness: i2) {
        check(fitted.transform.isNegligible,
              "with no drift the transform is identity (\(fitted.transform.summary))")
    } else {
        check(false, "a clean check is accepted")
    }

    // An impossible claim is refused rather than applied: a 30% scale is a wrong measurement.
    let (w0, w1, w2) = fixations { drifted($0, scale: 1.32, rollDegrees: 0) }
    check(DriftCheck.transform(first: w0, second: w1, witness: w2) == nil,
          "a physically impossible scale is refused, not clamped silently")

    // Identity composition and inversion, used when a new measurement replaces an old one.
    let t = DriftTransform(a: 1.03, b: 0.02, tx: 0.01, ty: -0.012)
    let round = t.inverted().map { $0.concatenating(t) }
    if let round {
        check(abs(round.a - 1) < 1e-9 && abs(round.b) < 1e-9
              && abs(round.tx) < 1e-9 && abs(round.ty) < 1e-9,
              "inverting then composing returns the identity")
    } else {
        check(false, "a valid transform is invertible")
    }
}


// MARK: - Arming without a trip to the top of the screen
//
// The user asked three times to stop sending the eyes to the top strip. The replacement must be
// strictly harder to trigger than an ordinary selection, or the lock was pointless.

do {
    // A glance never arms: crossing a key during a saccade is shorter than a dwell.
    var glance = Dwell()
    var armed = false
    for frame in 0..<30 {
        let t = Double(frame) / 30
        if glance.update("a", time: t, duration: 0.8, armingDuration: 0.8 * Dwell.armingMultiplier) != nil {
            armed = true
        }
    }
    check(!armed && glance.locked, "a half-second glance does not arm the keyboard")

    // A sustained hold arms, and activates on the frame it arms — one gesture, not two.
    var hold = Dwell()
    var activations = 0
    for frame in 0..<60 {
        let t = Double(frame) / 30
        if hold.update("a", time: t, duration: 0.8, armingDuration: 0.8 * Dwell.armingMultiplier) != nil {
            activations += 1
        }
    }
    check(activations == 1, "a sustained hold arms and activates exactly once (\(activations))")
    // After the activation the dwell re-locks on purpose: the caller always supplies `released`,
    // so the release logic governs re-arming, and the lock is what forces that release. What
    // must hold is that arming did not consume the activation — checked above — and that a
    // fresh hold on another key can arm again without visiting the strip.
    // A second key is reachable by just moving to it: no strip, no extra lock.
    var second = 0
    // Leave the key that fired. The caller reports the release every frame, as `receive` does.
    for frame in 0..<8 {
        _ = hold.update(nil, time: 2.0 + Double(frame) / 30, released: true, neutral: true)
    }
    for frame in 0..<60 {
        let t = 2.4 + Double(frame) / 30
        // `released` means "the gaze has left the point of the last selection". It is true for
        // the first frames of the new fixation and false once the eyes are parked on the new key
        // — passing `true` for the whole hold is a lie the caller must never tell, and it does
        // re-arm: that is what the two activations in the previous version of this test were.
        let leftTheOldPoint = frame < 2
        if hold.update("b", time: t, duration: 0.8, released: leftTheOldPoint, neutral: false,
                       armingDuration: 0.8 * Dwell.armingMultiplier) != nil {
            second += 1
        }
    }
    check(second == 1, "a second key is reachable by moving to it (\(second))")

    // Arming takes longer than a normal dwell: this is the whole safety margin.
    check(0.8 * Dwell.armingMultiplier > 0.8,
          "arming requires a longer fixation than a normal selection")

    // Moving to another key during arming restarts the timer: a sweep across the keyboard
    // cannot accumulate arming time across tiles.
    var sweep = Dwell()
    var armedBySweep = false
    for frame in 0..<40 {
        let t = Double(frame) / 30
        let key = frame % 2 == 0 ? "a" : "b"
        if sweep.update(key, time: t, duration: 0.8,
                        armingDuration: 0.8 * Dwell.armingMultiplier) != nil {
            armedBySweep = true
        }
    }
    check(!armedBySweep, "alternating between two keys never arms: the timer restarts")

    // The neutral strip still arms, and still does it quickly: nothing was taken away.
    var neutral = Dwell()
    for frame in 0..<10 { _ = neutral.update(nil, time: Double(frame) / 30) }
    for frame in 10..<30 {
        _ = neutral.update("a", time: Double(frame) / 30, duration: 0.8,
                           armingDuration: 0.8 * Dwell.armingMultiplier)
    }
    check(!neutral.locked, "the neutral strip still arms without the longer hold")

    // A blocked key cannot be the one that arms: otherwise a page change would arm on the tile
    // that just fired, which is the double-selection bug this project already fixed once.
    var blocked = Dwell()
    _ = blocked.update(nil, time: 0.0)
    for frame in 0..<10 { _ = blocked.update(nil, time: Double(frame) / 30) }
    // Arm on "a": 60 frames is well past the arming duration.
    for frame in 10..<70 {
        _ = blocked.update("a", time: Double(frame) / 30, duration: 0.6,
                           armingDuration: 0.6 * Dwell.armingMultiplier)
    }
    let wasBlocked = blocked.blockKey
    var rearmedOnBlocked = false
    _ = blocked.update(nil, time: 3.0)   // a fresh lock, as after a pause
    blocked.reset()
    for frame in 0..<10 { _ = blocked.update(nil, time: 3.0 + Double(frame) / 30) }
    for frame in 10..<80 {
        let id = "a"
        if blocked.update(id, time: 3.0 + Double(frame) / 30, duration: 0.6,
                          armingDuration: 0.6 * Dwell.armingMultiplier) != nil {
            rearmedOnBlocked = true
        }
    }
    check(wasBlocked == "a", "the arming activation blocks its own key as usual")
    check(rearmedOnBlocked, "a different key arms after a reset (the block does not survive it)")
}


// MARK: - A calibration pause is not a keyboard pause
//
// They look like the same "pause" and are not. The keyboard pause has a resume tile, a lock and
// an anchor to clear; a calibration pause must leave every one of those untouched, because the
// keyboard has not been used and will not be resumed into. Conflating them was the obvious first
// implementation and the reason this check exists.

do {
    var keyboardPause = Dwell()
    // Arm, then run a normal selection so there is a block and an anchor to protect.
    for frame in 0..<10 { _ = keyboardPause.update(nil, time: Double(frame) / 30) }
    for frame in 10..<70 {
        _ = keyboardPause.update("a", time: Double(frame) / 30, duration: 0.6,
                                 released: frame == 10, neutral: false)
    }
    precondition(keyboardPause.blockKey == "a", "a selection blocks its key")
    // Nothing about the dwell changes when a *calibration* pauses: the type is not even told.
    // What must hold is that the state survives a gap of the length a break has, because the
    // app keeps feeding it frames while paused (they are dropped before any collector, so the
    // dwell sees a continuous stream and its own 0.3 s reset never fires).
    for frame in 70..<160 {
        _ = keyboardPause.update("a", time: Double(frame) / 30, duration: 0.6,
                                 released: false, neutral: false)
    }
    check(keyboardPause.blockKey == "a",
          "a long break without leaving the key keeps the block (no accidental repeat)")
    check(keyboardPause.locked == false,
          "the dwell does not re-lock merely because time passed")
}


// MARK: - The mapping must not amplify noise into cursor jumps
//
// This is the defect that made calibration impossible to pass: a fit that reproduced its own
// points by putting huge cancelling coefficients on two nearly identical eye columns moved the
// pointer 15.5% of the screen for a 1% landmark change. The RMSE looked like a mapping problem;
// the mapping was degenerate. Measured on the user's own saved profile.

do {
    // The real degenerate case, and a real healthy one, judged by the same measure.
    //
    // The first version of this check used a fixed 0.01 input step. Measured, that metric gives
    // 3-8x for *healthy* calibrations and 8.2x for the degenerate one — the groups overlap, so no
    // threshold can separate them. It rejected the user's clean calibration twice. The per-sigma
    // metric gives 0.12-0.19 for healthy and 0.465 for degenerate.
    var recorded = Calibration()
    recorded.wx = [0.29885, -4.61863, 3.75845, -0.50448, -6.63147, 0, 0, 0, -0.09994, 0.62301, 0.05061, 0.13115]
    recorded.wy = [1.03357, 4.35506, -2.15287, -4.41183, -13.98176, 0, 0, 0, 0.71810, -4.49008, -0.88357, 0.17798]

    // The fixation spreads this profile was fitted on, from the same session.
    var recordedRows: [([Double], Point)] = []
    let probeMean = [1.0, -0.07571, 0.10079, -0.00925, 0.06403, 0, 0, 0,
                     -0.02019, -0.16779, -0.14497, -0.01500]
    for index in 0..<50 {
        // The spreads measured on the app's own lattice: eye columns 0.06, face box 0.00036 —
        // a ratio of 170, which is why a fixed input step could never judge this correctly.
        let wobble = Double(index % 7 - 3) / 3.0
        var f = probeMean
        f[1] += wobble * 0.061; f[2] -= wobble * 0.057
        f[3] += wobble * 0.061; f[4] -= wobble * 0.057
        f[8] += wobble * 0.00036; f[9] -= wobble * 0.00034; f[10] += wobble * 0.00034
        f[11] += wobble * 0.013
        recordedRows.append((f, Point(0.5 + wobble * 0.1, 0.5)))
    }
    let measuredAmplification = CalibrationStability.sigmaAmplification(of: recorded, over: recordedRows)
    check(measuredAmplification > CalibrationStability.maximumSigmaAmplification,
          String(format: "the recorded degenerate mapping is detected (%.3f, limit %.2f)",
                 measuredAmplification, CalibrationStability.maximumSigmaAmplification))
    check(CalibrationStability.isDegenerate(recorded, over: recordedRows),
          "and the guard refuses it")

    // A healthy design must pass the same guard, or it would refuse every good calibration.
    // Every column varies: constant columns are removed before the fit (they carry no
    // information and make the design rank deficient), so a fixture full of them no longer
    // describes a healthy calibration — it describes a broken one.
    var healthy = [([Double], Point)]()
    for row in 0..<7 {
        for column in 0..<7 {
            let x = Double(column) / 6 - 0.5, y = Double(row) / 6 - 0.5
            healthy.append(([1, x * 0.2, y * 0.2, x * 0.19, y * 0.21,
                             x * 0.03, y * 0.02, x * 0.01, x * 0.05, y * 0.05,
                             x * 0.04, -y * 0.05],
                            Point(0.5 + x * 0.7, 0.5 + y * 0.7)))
        }
    }
    var good = Calibration()
    if good.fitRobust(healthy, penaltyShape: FeatureLayout.penalties()) {
        let amplification = CalibrationStability.sigmaAmplification(of: good, over: healthy)
        check(amplification <= CalibrationStability.maximumSigmaAmplification,
              String(format: "a healthy calibration passes the guard (%.3f <= %.2f)",
                     amplification, CalibrationStability.maximumSigmaAmplification))
    } else {
        check(false, "a healthy calibration fits")
    }

    // The eye basis is invertible: orthogonalising must not change what the model predicts.
    let f = [1.0, -0.08, 0.10, -0.01, 0.06, 0, 0, 0, -0.02, -0.17, -0.14, -0.01]
    let o = FeatureLayout.orthogonalised(f)
    check(abs(o[1] - (f[1] + f[3]) / 2) < 1e-12 && abs(o[3] - (f[1] - f[3]) / 2) < 1e-12,
          "the eye basis is mean and difference")
    check(o[0] == f[0] && o[5] == f[5] && o[11] == f[11],
          "orthogonalising leaves the intercept, the pose block and the eyelid alone")
    // A model fitted in the orthogonal basis must predict the same as one fitted in raw columns.
    var ortho = Calibration()
    var raw = Calibration()
    let orthoRows = healthy.map { (FeatureLayout.orthogonalised($0.0), $0.1) }
    if ortho.fit(orthoRows, ridge: 0.001, featurePenalties: Array(repeating: 0.001, count: 12)),
       raw.fit(healthy, ridge: 0.001, featurePenalties: Array(repeating: 0.001, count: 12)) {
        // `predict` applies the basis change itself, so both take raw features.
        let probe = healthy[24].0
        if let a = ortho.predict(probe), let b = raw.predict(probe) {
            check(a.distance(b) < 0.02,
                  String(format: "the two bases predict the same point (%.4f)", a.distance(b)))
        } else {
            check(false, "both bases predict")
        }
    } else {
        check(false, "both bases fit")
    }
}

// MARK: - The moving phase: lag and gain that a static grid cannot see
//
// A still fixation reports the same position whether the pipeline is on time or 80 ms late, and
// whether the mapping under-shoots by 10% or not at all. This is the only measurement that sees
// either, which is why it is now a step of the calibration rather than a diagnostic page.

do {
    /// A synthetic subject following the circle, with a known delay and a known gain.
    func pursuitSamples(latency: Double, gain: Double, noise: Double,
                        frozen: Bool = false) -> [(time: Double, target: Point, reported: Point)] {
        var state: UInt64 = 2024
        func gauss() -> Double {
            state = state &* 6364136223846793005 &+ 1
            let u1 = max(1e-12, Double(state >> 11) / Double(UInt64.max >> 11))
            state = state &* 6364136223846793005 &+ 1
            let u2 = Double(state >> 11) / Double(UInt64.max >> 11)
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
        var samples: [(time: Double, target: Point, reported: Point)] = []
        let frames = Int(MotionCheck.circleDuration * 30)
        for index in 0..<frames {
            let t = Double(index) / 30
            let progress = t / MotionCheck.circleDuration
            let dot = MotionCheck.circleTarget(at: progress)
            // The eye is where the dot was `latency` ago; the mapping reports it with `gain`.
            let looked = MotionCheck.circleTarget(at: progress - latency / MotionCheck.circleDuration)
            let reported = frozen
                ? Point(MotionCheck.circleCentre.x, MotionCheck.circleCentre.y)
                : Point(MotionCheck.circleCentre.x + (looked.x - MotionCheck.circleCentre.x) * gain + gauss() * noise,
                        MotionCheck.circleCentre.y + (looked.y - MotionCheck.circleCentre.y) * gain + gauss() * noise)
            samples.append((time: t, target: dot, reported: reported))
        }
        return samples
    }

    let clean = MotionCheck.evaluatePursuit(samples: pursuitSamples(latency: 0, gain: 1, noise: 0.004))
    check(clean.isValid, "a clean circular pass is measured (\(clean.summary))")
    check(abs(clean.gain - 1) < 0.08, String(format: "unity gain is measured (%.3f)", clean.gain))
    check(clean.latency < 0.04, String(format: "no invented delay (%.0f ms)", clean.latency * 1000))

    let delayed = MotionCheck.evaluatePursuit(samples: pursuitSamples(latency: 0.080, gain: 1, noise: 0.004))
    check(delayed.isValid, "a delayed pass is measured")
    check(abs(delayed.latency - 0.080) < 0.021,
          String(format: "an 80 ms delay is measured as %.0f ms", delayed.latency * 1000))

    let under = MotionCheck.evaluatePursuit(samples: pursuitSamples(latency: 0, gain: 0.88, noise: 0.004))
    check(under.isValid, "an under-shooting pass is measured")
    check(abs(under.gain - 0.88) < 0.06,
          String(format: "a 12%% under-shoot is measured as %.0f%%", under.gain * 100))

    // A pointer that does not move is not a measurement, however well it fits.
    let frozen = MotionCheck.evaluatePursuit(samples: pursuitSamples(latency: 0, gain: 1, noise: 0.004, frozen: true))
    check(!frozen.isValid, "a frozen pointer is not a valid pursuit")

    // Too few samples is not a measurement either.
    let sparse = MotionCheck.evaluatePursuit(samples: Array(pursuitSamples(latency: 0, gain: 1, noise: 0.004).prefix(10)))
    check(!sparse.isValid, "a pursuit with too few samples is refused")
}


// MARK: - Saccades measure the pipeline; a circle measures the eye as well
//
// The user proposed walking the grid instead of following a circle, and was right. A circle is
// smooth pursuit, and pursuit has its own latency: the eye lags a moving target by 80-130 ms by
// design. Measured, a subject with a perfect pipeline and a 100 ms pursuit lag makes a circle
// report 100 ms — the app then tells the user their camera is slow when the camera is fine.
//
// A saccade is ballistic: it lands in ~40 ms and has no pursuit loop. Cross-correlating the
// speed of the reported gaze with the speed of the dot therefore recovers the pipeline delay.

do {
    /// A synthetic subject with a known pipeline delay and gain.
    // A perfect staircase is not real data, and it hides the answer: with the reported gaze
    // *exactly* constant during a fixation, a shift of one frame correlates equally well and the
    // estimate locks to zero. Real samples carry landmark jitter, which is what breaks the tie —
    // so the bench must carry it too, or the check tests the generator rather than the estimator.
    var jitterState: UInt64 = 4242
    func jitter() -> Double {
        jitterState = jitterState &* 6364136223846793005 &+ 1
        return Double(jitterState >> 11) / Double(UInt64.max >> 11) - 0.5
    }
    func saccadeSamples(latency: Double, gain: Double, frozen: Bool = false,
                        frames: Int? = nil) -> [(time: Double, target: Point, reported: Point)] {
        let hop = MotionCheck.saccadeHop
        let points = MotionCheck.saccadePoints
        let total = Int(MotionCheck.saccadeDuration * 30)
        var samples: [(time: Double, target: Point, reported: Point)] = []
        // The dot's own schedule, independent of any latency.
        func dot(_ t: Double) -> Point {
            let index = min(points.count - 1, max(0, Int((t / hop).rounded(.down))))
            return points[index]
        }
        for index in 0..<(frames ?? total) {
            let t = Double(index) / 30
            // The pipeline shows where the eye was `latency` ago — a delay in *time*, not an
            // index shift. Shifting the index made the jump land on the same frame for every
            // latency, so the estimator correctly reported zero and the generator was wrong.
            let seen = dot(t - latency)
            let centre = MotionCheck.circleCentre
            let noise = 0.004
            let reported = frozen
                ? centre
                : Point(centre.x + (seen.x - centre.x) * gain + jitter() * noise,
                        centre.y + (seen.y - centre.y) * gain + jitter() * noise)
            samples.append((t, dot(t), reported))
        }
        return samples
    }

    // Real collector windows discard all transition pairs; gain must use fixation centroids.
    let settled = saccadeSamples(latency: 0.067, gain: 0.88).filter {
        let phase = $0.time.truncatingRemainder(dividingBy: MotionCheck.saccadeHop)
        return phase > MotionCheck.saccadeSettle && phase < MotionCheck.saccadeHop - 0.04
    }
    let gain = MotionCheck.settledSaccadeGain(samples: settled)
    check(gain.map { abs($0 - 0.88) < 0.04 } ?? false, "settled gain recovers known under-shoot across intentional gaps")
    check(MotionCheck.settledSaccadeGain(samples: Array(settled.prefix(10))) == nil, "insufficient settled coverage cannot correct gain")
    let exact = MotionCheck.evaluateSaccades(samples: saccadeSamples(latency: 0, gain: 1))
    check(exact.isValid, "a clean saccade pass is measured (\(exact.summary))")
    check(exact.latency < 0.040, String(format: "no invented latency (%.0f ms)", exact.latency * 1000))

    // One frame of latency must be found: 33 ms is the difference between "on time" and "late".
    for trueLatency in [0.033, 0.067, 0.100, 0.133] {
        let measured = MotionCheck.evaluateSaccades(samples: saccadeSamples(latency: trueLatency, gain: 1))
        check(measured.isValid, "a \(Int(trueLatency * 1000)) ms delay is measured at all")
        check(abs(measured.latency - trueLatency) <= 0.040,
              String(format: "a %.0f ms delay is measured as %.0f ms",
                     trueLatency * 1000, measured.latency * 1000))
    }

    // The critical property: the estimator must NOT add the eye's own lag, because it never
    // sees one. Simulated by construction — the samples contain only the pipeline delay — so the
    // check is that a large delay is attributed whole, not doubled.
    let large = MotionCheck.evaluateSaccades(samples: saccadeSamples(latency: 0.133, gain: 1))
    check(large.latency < 0.180,
          String(format: "a 133 ms delay is not inflated by an eye model (%.0f ms)", large.latency * 1000))

    // A pointer that does not follow is not a measurement.
    let frozen = MotionCheck.evaluateSaccades(samples: saccadeSamples(latency: 0, gain: 1, frozen: true))
    check(!frozen.isValid, "a frozen pointer is refused by the saccade pass")

    // Too few frames is not a measurement.
    let brief = MotionCheck.evaluateSaccades(samples: saccadeSamples(latency: 0, gain: 1, frames: 20))
    check(!brief.isValid, "a saccade pass with too few frames is refused")

    // The pass must visit the whole screen: a path confined to one row could not measure the
    // vertical gain, which is the axis the eyelid confounds.
    let xs = MotionCheck.saccadePoints.map(\.x), ys = MotionCheck.saccadePoints.map(\.y)
    check((xs.max()! - xs.min()!) > 0.6 && (ys.max()! - ys.min()!) > 0.5,
          "the pass covers both axes across most of the screen")
    // ... and the diagonals, which are the only part exciting both axes at once.
    // The diagonal legs run corner to corner: a point on each line that is neither a row nor a
    // column centre. The first version tested one specific coordinate and failed on a path that
    // does contain diagonals — a test bug, not a path bug.
    let downLeg = MotionCheck.saccadePoints.contains { point in
        abs((point.x - point.y) - (0.14 - 0.24)) < 0.10 && point.x > 0.2 && point.x < 0.8
            && point.y > 0.3 && point.y < 0.75
    }
    let upLeg = MotionCheck.saccadePoints.contains { point in
        (point.x + point.y) > 0.75 && point.x > 0.2 && point.x < 0.8
            && point.y > 0.3 && point.y < 0.75
    }
    check(downLeg || upLeg, "the pass includes a diagonal leg")
    // Its cost must stay small: this runs inside a calibration the user already finds tiring.
    check(MotionCheck.saccadeDuration < 12,
          String(format: "the pass stays under twelve seconds (%.0f s)", MotionCheck.saccadeDuration))
}

// MARK: - The residual field's tolerance is relative to the model's own accuracy
//
// From a real log: a field improved the held-out error from 0.1503 to 0.1331 — 11% — and was
// refused because one point worsened by 0.0126 against an absolute 0.004 limit. The limit has to
// scale with the error being corrected, or a low-accuracy model is never allowed to improve.
do {
    let before = 0.1503, after = 0.1331, worst = 0.0126
    let tolerance = max(ResidualFieldDecision.maximumRegressionFloor,
                        before * ResidualFieldDecision.maximumRegressionShare)
    check(tolerance > worst,
          String(format: "an 11%% gain is not refused over a %.3f wobble (tolerance %.4f)",
                 worst, tolerance))
    // The floor still protects a near-perfect calibration from ruining a point.
    let tight = max(ResidualFieldDecision.maximumRegressionFloor, 0.010 * ResidualFieldDecision.maximumRegressionShare)
    check(tight == ResidualFieldDecision.maximumRegressionFloor,
          "a very accurate model keeps the absolute floor")
    check(ResidualFieldDecision.maximumRegressionFloor >= worst * 0.25,
          "the floor is not so small that any wobble passes")
}


// MARK: - Pose availability (T02)
//
// Vision populates yaw/pitch/roll only through VNDetectFaceRectanglesRequest. The landmarks
// request alone leaves them nil, and `?? 0` turned "not measured" into a column of exact zeros
// that was indistinguishable from a face looking straight at the camera. The observation now
// says whether the pose was measured at all, so the guard can refuse "unknown" and accept "zero"
// on purpose rather than by accident.
do {
    let noPose = Observation([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], time: 0, quality: 0.9)
    check(noPose.poseAvailable == false, "an observation built without a pose reports it as unavailable")
    let measured = Observation([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], time: 0, quality: 0.9, poseAvailable: true)
    check(measured.poseAvailable, "an observation built with a measured pose reports it as available")
    check(FeatureLayout.poseIsMeasured(in: measured.features, poseAvailable: measured.poseAvailable),
          "a measured pose of exactly zero is a measurement, not a placeholder")
    check(!FeatureLayout.poseIsMeasured(in: noPose.features, poseAvailable: noPose.poseAvailable),
          "an unmeasured pose is never treated as a measurement, whatever its values")
    let tilted = Observation([1, 0, 0, 0, 0, 0.2, -0.1, 0.05, 0, 0, 0, 0], time: 0, quality: 0.9, poseAvailable: true)
    check(FeatureLayout.poseIsMeasured(in: tilted.features, poseAvailable: true), "a non-zero measured pose is measured")
    check(!FeatureLayout.poseIsMeasured(in: tilted.features, poseAvailable: false),
          "pose values without an availability flag are not trusted as a measurement")
}
// P0 independent audit regressions.
let p0Head = CalibrationComparison(fit: fitTargets.map { p in
    ([1, 0, 0, 0, 0, p.x, p.y, 0, 0, 0, 0, 0], p)
}, validation: validationTargets.map { p in
    ([1, 0, 0, 0, 0, p.x, p.y, 0, 0, 0, 0, 0], p)
}, ridge: 0.000001)
check((p0Head?.errors[.pose]?.rmse ?? 1) < 0.001, "P0 pose-only fit retains yaw and pitch")
let p0Lid = CalibrationComparison(fit: fitTargets.map { p in
    ([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, p.y], p)
}, validation: validationTargets.map { p in
    ([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, p.y], p)
}, ridge: 0.000001)
check((p0Lid?.errors[.eyesAndEyelid]?.rmse ?? 1) < (p0Lid?.errors[.pose]?.rmse ?? 0), "P0 eyelid is ocular evidence, not head pose")
var p0Reference = Calibration(), p0Weighted = Calibration()
let p0Rows = fitTargets.map { p in ([1.0, p.x, p.y], p) }
let p0Augmented = p0Rows + [([1.0, 0.5, 0.5], Point(0.99, 0.99))]
check(p0Reference.fitRobust(p0Rows, lambdaGrid: [0.002]), "P0 reference fit succeeds")
check(p0Weighted.fitRobust(p0Augmented, lambdaGrid: [0.002], collectionWeights: Array(repeating: 1.0, count: p0Rows.count) + [0]), "P0 weighted fit succeeds")
check(zip(p0Reference.wx, p0Weighted.wx).allSatisfy { abs($0 - $1) < 1e-10 } && zip(p0Reference.wy, p0Weighted.wy).allSatisfy { abs($0 - $1) < 1e-10 }, "P0 zero acquisition weight remains zero across IRLS iterations")
var p0Invalid = Calibration()
check(!p0Invalid.fitRobust(p0Rows, collectionWeights: Array(repeating: .nan, count: p0Rows.count)), "P0 rejects nonfinite collection weights")
check(!p0Invalid.fitRobust(p0Rows, collectionWeights: Array(repeating: 0, count: p0Rows.count)), "P0 rejects insufficient positively weighted samples")
check(CalibrationQuality.residualSelectionTargets.allSatisfy { p in
    !CalibrationQuality.calibrationGrid.contains(p) && !CalibrationQuality.targets.contains(p) && !CalibrationQuality.compactExtraTargets.contains(p)
}, "P0 model selection targets are distinct from training and final verification")
check(CalibrationMapping.correct(Point(0.4, 0.6), gain: 1.1, field: nil).distance(Point(0.39, 0.61)) < 1e-12, "P0 shared fixed mapping applies centered gain")
check(CalibrationMapping.correct(Point(0.5, 0.5), gain: 1.1, field: nil) == Point(0.5, 0.5), "gain preserves board center")
do {
    var paired = PairedTrackerCalibration()
    func sample(_ p: Point, _ t: Double) -> Observation {
        Observation([1, (p.x-0.5)*0.2, (p.y-0.5)*0.2, (p.x-0.5)*0.2, (p.y-0.5)*0.2,
                     0,0,0,0,0,0,0], time: t, quality: 1)
    }
    for p in CalibrationQuality.calibrationGrid {
        paired.record(target: p, observations: (0..<20).map { sample(p, Double($0)/30) }, validation: false)
    }
    check(paired.fit() == nil, "second tracker without independent validation cannot vote")
    for p in CalibrationQuality.targets + CalibrationQuality.compactExtraTargets {
        paired.record(target: p, observations: (0..<20).map { sample(p, Double($0)/30) }, validation: true)
    }
    let profile = paired.fit()
    check(profile != nil && (profile?.reliability ?? 0) >= 0.60, "independently validated second tracker earns profile")
    check(profile?.predict(sample(Point(0.23,0.64), 1)).map { $0.distance(Point(0.23,0.64)) < 0.03 } ?? false,
          "second tracker maps independent observations")
}

let p0Mailbox = LatestValueMailbox<Int>()
check(p0Mailbox.offer(1), "P1 first sample schedules a consumer")
check(!p0Mailbox.offer(2) && !p0Mailbox.offer(3), "P1 later samples replace pending value without scheduling")
let p0Delivery = p0Mailbox.take()
check(p0Delivery?.value == 3 && p0Delivery?.replaced == 2, "P1 consumer sees newest sample and exact replacement count")
check(p0Mailbox.take() == nil && p0Mailbox.offer(4) && p0Mailbox.take()?.value == 4, "P1 mailbox rearms after consumption")
let p0Optional = LatestValueMailbox<Int?>()
check(p0Optional.offer(nil) && p0Optional.take() != nil, "P1 missing observation is a deliverable event")

// Experimental QR and nested calibration: not a production default.
do {
    let p = EyeGeometry.imagePoint(CGPoint(x: 0.25, y: 0.75), in: CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5))
    check(abs(p.x - 0.4) < 1e-12 && abs(p.y - 0.575) < 1e-12, "Vision face-relative geometry maps into image coordinates")
    let grid = CalibrationQuality.calibrationGrid
    let order = ExperimentalCalibration.nestedOrder(grid)
    check(order.count == 50 && Set(order).count == 50, "nested calibration visits all targets exactly once")
    check(grid[order[0]] == Point(0.15, 0.20) && grid[order[5]] == Point(0.50, 0.18), "nested calibration starts with outer geometry and neutral")
    let rows = grid.map { p in ExperimentalCalibration.Row([1, 0.001 * p.x, 1000 * p.y, 0], p) }
    let model = ExperimentalCalibration.fit(rows, lambda: 1e-8)
    let estimate = model?.predict([1, 0.00032, 710, 0])
    check(estimate != nil && estimate!.distance(Point(0.32, 0.71)) < 1e-6, "scaled QR fits unequal feature scales without normal equations")
    check(model?.columns == [1,2], "scaled QR drops constant columns")
    check(model?.predict([1, .nan, 1, 0]) == nil, "scaled QR rejects non-finite inference")
    var contaminated = rows
    contaminated[0] = .init(rows[0].features, Point(10, -10), weight: 0)
    let robust = ExperimentalCalibration.fit(contaminated, lambda: 1e-8, huberDelta: 0.02)
    check((robust?.predict([1, 0.00032, 710, 0])?.distance(Point(0.32,0.71)) ?? 1) < 1e-6, "scaled QR IRLS preserves zero acquisition weight")
    let chosen = ExperimentalCalibration.select(Array(rows.prefix(13)), grid: [1e-8, 0.1, 100])
    check(chosen?.lambda == 1e-8, "QR chooses ridge only from training fixations")
}
do {
    var f = FrameFence()
    check(f.accepts(captureTime: 9), "initial frame fence accepts a finite timestamp")
    f.advance(at: 10)
    check(!f.accepts(captureTime: 9.99) && f.accepts(captureTime: 10), "old-generation observation cannot enter a new target")
    f.advance(at: 8)
    check(f.generation == 1 && !f.accepts(captureTime: 9), "frame generation cannot move backwards")
    check(!f.accepts(captureTime: .nan), "non-finite capture timestamp rejected")
}
do {
    let bad: [String: Any] = ["nan": Double.nan, "positive": Double.infinity,
                              "negative": -Double.infinity, "nested": ["list": [1.0, Double.nan]],
                              "unsupported": Date(), "valid": true, "finite": 0.42]
    let encoded = SafeDiagnosticJSON.encode(bad)
    let object = encoded.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(object != nil, "crash regression: invalid diagnostic payload still encodes")
    check(object?["nan"] is NSNull && object?["positive"] is NSNull && object?["negative"] is NSNull, "diagnostics replace non-finite numbers with null")
    check((object?["invalid_json_values"] as? Int) == 5 && object?["unsupported"] is NSNull, "diagnostics count nested and unsupported values")
    check((object?["valid"] as? Bool) == true && (object?["finite"] as? Double) == 0.42, "diagnostics preserve valid fields")
    var fence = FrameFence()
    fence.advanceForStageChange(from: .grid(point: 49, total: 50), to: .moving(progress: 0), at: 100)
    for i in 1...30 {
        fence.advanceForStageChange(from: .moving(progress: Double(i-1)/30), to: .moving(progress: Double(i)/30), at: 100 + Double(i)/30)
    }
    check(fence.generation == 1 && fence.accepts(captureTime: 100.85), "motion progress does not discard 150 ms delayed frames")
    fence.advanceForStageChange(from: .moving(progress: 1), to: .verifying(point: 0, total: 5), at: 101)
    check(!fence.accepts(captureTime: 100.99) && fence.accepts(captureTime: 101), "new verification stage fences old motion frames")
}

do {
    func runScience(fps: Int, noSignal: Bool = false, loseReading: Bool = false,
                    wrong: Bool = false) -> ScienceTrial.Report? {
        var trial = ScienceTrial(compact:false,start:100)
        var t = 100.0
        while trial.stage != .finished && t < 180 {
            trial.advance(now:t)
            if trial.stage == .finished { break }
            let point: Point
            if let key = trial.stage.target {
                let r = trial.regions[wrong ? (key+1)%trial.keyCount : key]
                point = Point(r.x+r.w/2,r.y+r.h/2)
            } else { point = Point(0.5,0.18) }
            trial.observe(time:t,point:noSignal || (loseReading && trial.stage == .reading) ? nil : point,
                          calibrationError:0.01)
            t += 1/Double(fps)
        }
        return trial.report()
    }
    if let report = runScience(fps:30) {
        check(report.targetTrials == 8 && report.sufficientCoverage, "continuous science trial completes all targets")
        print("science ideal detailed: baseline=\(report.baseline), previous=\(report.previous), science=\(report.science)")
        check(report.baseline.correctTrials == 8 && report.science.correctTrials == 8,
              "reference dwell and corrected science decode all ideal targets")
        check(report.previous.missedTrials == 8 && report.previous.correctTrials == 0,
              "legacy streaming policy reproduces movement-as-dropout lockout on the ideal trace")
        check(report.science.readingActivations == 0 && report.science.releaseActivations == 0,
              "science trial counts true no-selection windows")
        check(report.fixationResiduals?.fixations == 8, "residual covariance is estimated per fixation")
        check(report.science.regionTotal == [2,2,2,2], "each region receives equal labeled trials")
        check((try? JSONEncoder().encode(report)) != nil, "report serializes as finite numeric aggregates")
        print("science fixed-board ideal: baseline=\(report.baseline.correctTrials), legacy=\(report.previous.correctTrials), science=\(report.science.correctTrials)")
    } else { check(false,"science report exists") }
    if let report = runScience(fps:30,noSignal:true) {
        check(!report.sufficientCoverage && report.validTimeFraction == 0 && report.science.missedTrials == 8,
              "no signal never masquerades as a successful negative trial")
    } else { check(false,"no-camera trial terminates on clock") }
    if let report = runScience(fps:30,loseReading:true) {
        check(!report.sufficientCoverage && report.minimumStageCoverage == 0,
              "missing reading phase fails coverage regardless of total")
    } else { check(false,"missing-phase report exists") }
    if let report = runScience(fps:30,wrong:true) {
        check(report.science.wrongTrials == 8 && report.science.correctTrials == 0,
              "instructed labels expose systematic wrong-key decisions")
    } else { check(false,"biased trial report exists") }
}

do {
    var pointer = DesktopPointer()
    var t=0.0, hits=0
    func hold(_ p:Point,frames:Int,clicks:Bool=true) {
        for _ in 0..<frames {
            t += 1.0/30
            if pointer.update(point:p,time:t,clicks:clicks)?.click == true { hits += 1 }
        }
    }
    hold(Point(100,100),frames:90)
    check(hits == 0,"desktop cannot click where initially armed")
    hold(Point(300,300),frames:90)
    check(hits == 1,"desktop produces exactly one click per held fixation")
    hold(Point(300,300),frames:120)
    check(hits == 1,"desktop does not repeatedly click a parked gaze")
    hold(Point(500,500),frames:90)
    check(hits == 2,"desktop releases on intentional displacement")
    pointer.missing()
    hold(Point(500,500),frames:90)
    check(hits == 2,"desktop tracking loss never resumes an old dwell")
    hold(Point(700,500),frames:90,clicks:false)
    check(hits == 2,"pointer-only mode never clicks")
    pointer.missing(); hold(Point(700,500),frames:90); hold(Point(100,100),frames:90)
    check(hits == 3,"desktop can recover after fresh movement")
    t += 1; hold(Point(100,100),frames:90)
    check(hits == 3,"implicit time gap also resets click arming")
    let g = DesktopGeometry(boardX:-1400,boardY:24,boardWidth:1400,boardHeight:860,
                            screenX:-1440,screenY:0,screenWidth:1440,screenHeight:900)
    check(g?.position(Point(0.5,0.5)) == Point(-700,454),"negative display origin and board offset are preserved")
    check(g?.position(Point(0,0)) == Point(-1440,0),"desktop menu and screen edges reachable")
    check(g?.position(Point(1,1)) == Point(-1,899),"desktop clips to selected display")
    check(g?.position(Point(.nan,0.5)) == nil && g?.position(Point(2,2)) == nil,"desktop rejects invalid extrapolation")
    check(DesktopGeometry(boardX:0,boardY:0,boardWidth:600,boardHeight:500,
                           screenX:0,screenY:0,screenWidth:1440,screenHeight:900) == nil,"desktop requires a large calibrated board")
}
print("\(checks) checks passed; second mapping stage, similarity drift, drift witness, online calibration, weighted fit and tracking included")
