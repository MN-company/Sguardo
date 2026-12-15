import Foundation
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message); checks += 1
}
typealias Decoder = ExperimentalKeyDecoder
func p(_ r: Decoder.Region) -> [Double] {
    var result = Array(repeating: 0.002, count: 6); result[r.rawValue] = 0.99; return result
}
check(Decoder.choice(p(.topLeft)) == .topLeft, "clear target")
check(Decoder.choice([1,1,1,1,1,1]) == nil, "ambiguous")
check(Decoder.choice([.nan,1,0,0,0,0]) == nil, "nonfinite")
check(Decoder.choice([Double.greatestFiniteMagnitude,0,0,0,0,0]) == .topLeft, "stable normalization")
check(Decoder.agreement([(p(.topLeft),1),(p(.topRight),1)]) == nil, "disagreement")
check(Decoder.agreement([(p(.topLeft),1)]) == nil, "one expert")
check(Decoder.agreement([(p(.topLeft),1),(p(.topLeft),0.5)]).flatMap(Decoder.choice) == .topLeft, "agreement")
var d = Decoder(), events: [Decoder.Region] = []
for i in 0..<60 { if let e = d.update(time: Double(i)/30, scores: p(.topLeft)) { events.append(e) } }
check(events.isEmpty, "initial release required")
for i in 60..<75 { _ = d.update(time: Double(i)/30, scores: p(.neutral)) }
for i in 75..<135 { if let e = d.update(time: Double(i)/30, scores: p(.topLeft)) { events.append(e) } }
check(events == [.topLeft], "one activation, no repeated dwell")
for i in 135..<195 { _ = d.update(time: Double(i)/30, scores: p(.topRight)) }
check(d.update(time: 195.0/30, scores: p(.topRight)) == nil, "no rearm without neutral")
for i in 196..<211 { _ = d.update(time: Double(i)/30, scores: p(.neutral)) }
for i in 211..<241 { if let e = d.update(time: Double(i)/30, scores: p(.topRight)) { events.append(e) } }
check(events == [.topLeft,.topRight], "release then next key")
d.reset(requireRelease: false)
var interrupted: [Decoder.Region] = []
for i in 0..<60 { if let e = d.update(time: Double(i)/30, scores: i % 10 == 0 ? nil : p(.topLeft)) { interrupted.append(e) } }
check(interrupted.isEmpty, "dropouts never count toward dwell")
for i in 60..<120 { if let e = d.update(time: Double(i)/30, scores: p(i % 2 == 0 ? .topLeft : .topRight)) { interrupted.append(e) } }
check(interrupted.isEmpty, "alternating target never activates")
check(d.update(time: 1, scores: p(.topLeft)) == nil, "out of order ignored")
check(d.update(time: 10, scores: p(.topLeft)) == nil, "gap does not earn time")
let diagnostic = Data("""
{"event":"validation_result","rmse":0.12,"layout":"spacious","region_hit_rates":[0.8,0.9],"text":"PRIVATE","path":"/Users/PRIVATE","ts":"PRIVATE"}
{"event":"unexpected","rmse":0.1,"text":"PRIVATE"}
{"event":"saccade_result","samples":"PRIVATE","frames_seen":42}
malformed
""".utf8)
let exported = try DiagnosticSummary.encode(logs: [diagnostic])
let decoded = try JSONSerialization.jsonObject(with: exported) as! [String: Any]
let exportedRows = decoded["events"] as! [[String: Any]]
check(exportedRows.count == 2, "only allowlisted events")
check(exportedRows[0]["rmse"] as? Double == 0.12 && exportedRows[0]["layout"] as? String == "spacious", "numeric metrics kept")
check(exportedRows[1]["frames_seen"] as? Int == 42 && exportedRows[1]["samples"] == nil, "arbitrary strings refused")
check(!String(decoding: exported, as: UTF8.self).contains("PRIVATE"), "no personal fields leak")
var bounded = BoundedBayesianKeyDecoder(requireRelease: false)
var boundedEvents: [Decoder.Region] = []
for i in 0..<60 {
    if let event = bounded.update(time: Double(i)/30, scores: i % 4 == 0 ? nil : p(.topLeft)) {
        boundedEvents.append(event)
    }
    if i == 29 { check(boundedEvents.isEmpty, "missing frames cannot earn dwell credit") }
}
check(boundedEvents == [.topLeft], "short missing frames pause, not erase, dwell")
bounded.reset(requireRelease: false)
boundedEvents = []
for i in 0..<15 { _ = bounded.update(time: Double(i)/30, scores: p(.topLeft)) }
for i in 15..<24 { _ = bounded.update(time: Double(i)/30, scores: nil) }
for i in 24..<38 {
    if let event = bounded.update(time: Double(i)/30, scores: p(.topLeft)) { boundedEvents.append(event) }
}
check(boundedEvents.isEmpty, "long dropout clears accumulated evidence")
_ = bounded.update(time: 38.0/30, scores: p(.topLeft), anchorValid: false)
for i in 39..<100 {
    if let event = bounded.update(time: Double(i)/30, scores: p(.topLeft)) { boundedEvents.append(event) }
}
check(boundedEvents.isEmpty, "invalid anchor locks decoder")
for i in 100..<115 { _ = bounded.update(time: Double(i)/30, scores: p(.neutral)) }
for i in 115..<150 {
    if let event = bounded.update(time: Double(i)/30, scores: p(.topRight)) { boundedEvents.append(event) }
}
check(boundedEvents == [.topRight], "explicit release restores bounded decoder")
check(BoundedBayesianKeyDecoder.adaptiveMixture([(p(.topLeft),0.8),(p(.topLeft),0.6),([1,1,1,1,1,1],0.9)]).flatMap(Decoder.choice) == .topLeft, "two reliable experts with weak third")
check(BoundedBayesianKeyDecoder.adaptiveMixture([(p(.topLeft),0.8),(p(.topLeft),0.6),(p(.topRight),0.1)]) == nil, "confident dissent veto")
check(BoundedBayesianKeyDecoder.adaptiveMixture([(p(.topLeft),0.8),([1,1,1,1,1,1],0.9)]) == nil, "one expert cannot activate mixture")
func streamScores(_ key: Int, count: Int) -> [Double] {
    var p = Array(repeating: 0.001, count: count + 2); p[key] = 0.99; return p
}
var stream = StreamingKeyDecoder(), streamHits: [Int] = [], clock = 0.0
func drive(_ key: Int, count: Int = 9, generation: UInt64 = 1, frames: Int = 35,
           released: Bool = false, anchor: Bool = true, dropout: Bool = false) {
    for frame in 0..<frames {
        clock += 1.0/30
        if let hit = stream.update(time: clock, layout: generation, keyCount: count,
                                   scores: dropout && frame % 4 == 0 ? nil : streamScores(key, count: count),
                                   anchorValid: anchor, released: released && frame == 0,
                                   neutral: key == count) { streamHits.append(hit) }
    }
}
drive(8)
check(streamHits.isEmpty, "nine-key decoder starts locked")
drive(9, frames: 15); drive(8, frames: 60)
check(streamHits == [8], "compact board selection and no repeat")
drive(4, released: true)
check(streamHits == [8,4], "geometric move releases the latch")
drive(1, count: 4, generation: 2)
check(streamHits == [8,4], "layout change never activates parked gaze")
drive(4, count: 4, generation: 2, frames: 15)
drive(1, count: 4, generation: 2, frames: 60, dropout: true)
check(streamHits == [8,4,1], "short missing frames pause dwell in continuous stream")
drive(0, count: 4, generation: 2, anchor: false)
drive(0, count: 4, generation: 2)
check(streamHits == [8,4,1], "invalid anchor requires a new release")
func expert(_ family: String, _ key: Int, reliability: Double = 0.9, quality: Double = 1) -> StreamingKeyDecoder.Expert {
    .init(family: family, scores: streamScores(key, count: 9), reliability: reliability, quality: quality)
}
check(StreamingKeyDecoder.fuse([expert("Vision", 8), expert("Vision", 8, reliability: 0.8)], keyCount: 9) == nil,
      "siblings never form a majority")
check(StreamingKeyDecoder.fuse([expert("Vision", 8), expert("BlazeGaze", 8)], keyCount: 9).flatMap(StreamingKeyDecoder.choice) == 8,
      "independent family agreement works on compact board")
check(StreamingKeyDecoder.fuse([expert("Vision", 8), expert("BlazeGaze", 3)], keyCount: 9) == nil,
      "confident cross-family dissent vetoes")

do {
    // At exactly one second of identical constant input, the temporal integration
    // must be independent of sampling frequency. This is not a human accuracy test.
    let scores = [0.62] + Array(repeating: 0.038, count: 10)
    func accumulated(_ mode: StreamingKeyDecoder.EvidenceMode, fps: Int) -> Double {
        var decoder = StreamingKeyDecoder(mode: mode)
        for i in 0...fps {
            _ = decoder.update(time: Double(i)/Double(fps), layout: 1, keyCount: 9,
                               scores: scores, anchorValid: true, released: false, neutral: false)
        }
        return decoder.accumulatedScores[0]
    }
    let old = [15,30,60].map { accumulated(.legacy,fps:$0) }
    let science = [15,30,60].map { accumulated(.timeWeighted,fps:$0) }
    check(old[2]-old[0] > 0.03, "legacy frame product amplifies identical evidence with FPS")
    check(science.max()! - science.min()! < 1e-10, "time-weighted evidence is FPS invariant on constant input")
    check(science.allSatisfy { $0 <= 0.62 && $0 >= 0.61 }, "temporal averaging does not manufacture confidence")
    print("science constant-evidence benchmark: legacy=\(old); timeWeighted=\(science)")
    var decoder = StreamingKeyDecoder(mode:.timeWeighted)
    var events:[Int] = []
    var t = 0.0
    func feed(_ key: Int, frames: Int, released: Bool = false, missing: Bool = false) {
        for _ in 0..<frames {
            t += 1.0/30
            if let event = decoder.update(time:t,layout:1,keyCount:4,
                    scores: missing ? nil : streamScores(key,count:4),
                    anchorValid:true,released:released,neutral:key==4) { events.append(event) }
        }
    }
    feed(0,frames:40,released:true)
    check(events.isEmpty, "stale release at startup cannot unlock science decoder")
    feed(4,frames:30); feed(0,frames:45)
    check(events == [0], "science decoder selects once after neutral")
    t += 1
    feed(1,frames:60,released:true)
    check(events == [0], "long gap requires fresh neutral even with stale release")
    feed(4,frames:30); feed(1,frames:45)
    check(events == [0,1], "recovery requires and accepts a fresh neutral witness")
    feed(4,frames:30)
    for _ in 0..<18 {
        t += 1.0/30
        decoder.noteMovement(time:t)
    }
    check(!decoder.latched && decoder.progress == 0, "observed movement preserves release but never earns dwell")
    feed(2,frames:45)
    check(events == [0,1,2], "normal saccade after neutral can select the next key")
    feed(4,frames:30)
    t += 1
    decoder.noteMovement(time:t)
    feed(3,frames:60,released:true)
    check(events == [0,1,2], "first moving frame after a real gap cannot bypass the lock")
}
print("\(checks) experimental native decoder checks passed")
