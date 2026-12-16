import Foundation

/// Laboratory only. No selection, persistence or dependency on screen calibration.
public enum PursuitCode {
    public static let period = 2.5
    public static let settle = 0.45
    public static let duration = 2 * (period + settle)
    public typealias Sample = (t: Double, x: Double)

    // Reverse frequency assignment halfway through. A stationary oscillator
    // must not identify the same row twice. Both halves start at zero.
    public static func offset(row: Int, time: Double) -> Double {
        let half = period + settle
        let frequency = time < half ? row + 1 : 4 - row
        return sin(2 * .pi * Double(frequency) * (time < half ? time : time-half) / period)
    }

    /// Reject a matching horizontal face translation. Does not detect
    /// rotations about a stationary face centre or prove voluntary intent.
    public static func proposal(eyes: [Sample], face: [Sample]) -> Int? {
        guard eyes.count == face.count,
              zip(eyes,face).allSatisfy({ $0.t == $1.t && $1.x.isFinite }),
              let row = decode(eyes), decode(face) != row else { return nil }
        return row
    }

    /// Partial R² after projecting out the intercept and linear drift.
    /// Quadrature handles unknown phase, sign and reaction delay.
    public static func decode(_ samples: [Sample], single: Bool = false) -> Int? {
        var last = -1.0
        for s in samples {
            guard s.t >= 0, s.t < duration, s.t > last, s.x.isFinite else { return nil }
            last = s.t
        }
        var result: Int?
        for h in 0..<(single ? 1 : 2) {
            let start = Double(h)*(period+settle)+settle
            let part = samples.filter { $0.t >= start && $0.t < start+period }
            guard part.count >= 30, part.first!.t-start <= 0.15,
                  start+period-part.last!.t <= 0.15,
                  zip(part,part.dropFirst()).allSatisfy({ $1.t-$0.t <= 0.15 }) else { return nil }
            let t = part.map { $0.t-start }
            func dot(_ a: [Double], _ b: [Double]) -> Double {
                zip(a,b).reduce(0) { $0 + $1.0 * $1.1 }
            }
            var basis = [[Double]]()
            func residual(_ input: [Double]) -> [Double] {
                var v = input
                for u in basis {
                    let k = dot(v,u)
                    for i in v.indices { v[i] -= k*u[i] }
                }
                return v
            }
            func append(_ input: [Double]) -> Bool {
                let v = residual(input)
                let norm = sqrt(dot(v,v))
                guard norm.isFinite, norm > 1e-9 else { return false }
                basis.append(v.map { $0/norm })
                return true
            }
            guard append(t.map { _ in 1 }), append(t) else { return nil }
            let eye = residual(part.map { $0.x })
            let energy = dot(eye,eye)
            guard energy.isFinite, energy > 1e-12 else { return nil }
            var scores = [Double]()
            for harmonic in 1...4 {
                let phase = t.map { 2 * Double.pi * Double(harmonic) * $0 / period }
                guard append(phase.map(sin)), append(phase.map(cos)) else { return nil }
                let power = basis.suffix(2).reduce(0.0) { $0 + pow(dot(eye,$1),2) }
                scores.append(power/energy)
                basis.removeLast(2)
            }
            let ranked = scores.indices.sorted { scores[$0] > scores[$1] }
            let best = ranked[0]
            guard scores[best] >= 0.55, scores[best]-scores[ranked[1]] >= 0.2 else { return nil }
            let row = h == 0 ? best : 3-best
            if let result, result != row { return nil }
            result = row
        }
        return result
    }
}
