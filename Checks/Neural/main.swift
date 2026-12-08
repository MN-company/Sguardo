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
print("\(checks) experimental native decoder checks passed")
