import Foundation

var seed: UInt64 = 12345
func noise() -> Double {
    seed = seed &* 6364136223846793005 &+ 1
    return Double(seed >> 11) / 4503599627370496 - 1
}
for mode in ["clean","drift","noise","tone","idle","gap","head mimic"] {
    var single = 0, paired = 0, wrong = 0
    for trial in 0..<200 {
        let row = trial%4
        var samples = [PursuitCode.Sample]()
        let lag = 0.21+0.12*noise()
        var e = 0.0
        for frame in 0..<177 {
            let t = Double(frame)/30
            if mode == "gap" && (1...1.4).contains(t) { continue }
            e = 0.65*e + noise()*(mode == "noise" ? 1.2 : 0.35)
            var x = PursuitCode.offset(row: row,time: t-lag)
            if mode == "tone" { x = sin(2 * .pi * Double(row+1) * t/2.5) }
            if mode == "idle" { x = 0 }
            if mode == "drift" { x += 2*t }
            samples.append((t,0.07+0.01*(x+e)))
        }
        if PursuitCode.decode(samples,single:true) != nil { single += 1 }
        let face = samples.map { (t: $0.t, x: mode == "head mimic" ? $0.x : 0.0) }
        if let prediction = PursuitCode.proposal(eyes: samples, face: face) {
            paired += 1
            if prediction != row { wrong += 1 }
        }
    }
    print(mode,"single accepted",single,"paired",paired,"off-row",wrong)
    if ["clean","drift"].contains(mode) { precondition(paired == 200 && wrong == 0) }
    if ["gap","idle","tone","head mimic"].contains(mode) { precondition(paired == 0) }
}
precondition(PursuitCode.decode([(0,.nan)]) == nil)
precondition(PursuitCode.decode([(0,1),(0,2)]) == nil)
