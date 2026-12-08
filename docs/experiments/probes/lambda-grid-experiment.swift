import Foundation
// SYNTHETIC (labelled as such): reproduce the real session signature — GCV choosing the grid
// maximum (lambda 0.032, four of five fits on 8 Dec) with contaminated rows — then ask whether a
// wider grid changes held-out error. Production fitRobust, one variable: lambdaGrid.
func makeRows(seed: UInt64, contaminated: Double, distortion: Double) -> [([Double], Point)] {
    var s = seed &* 6364136223846793005 &+ 1442695040888963407
    func u() -> Double { s = s &* 6364136223846793005 &+ 1; return Double(Int64(bitPattern: s >> 11)) / Double(Int64.max) }
    var rows: [([Double], Point)] = []
    let side = 7 // 49 points, like the real grid
    for i in 0..<(side*side) {
        let gx = Double(i % side) / Double(side - 1), gy = Double(i / side) / Double(side - 1)
        let tx = 0.08 + 0.84 * gx, ty = 0.06 + 0.88 * gy
        let noise = 0.006
        let ex = 0.5 + (tx - 0.5) * 0.22 + (u() - 0.5) * noise
        let ey = 0.5 + (ty - 0.5) * 0.22 + (u() - 0.5) * noise
        let diff = (u() - 0.5) * noise * 0.3
        let wx = 0.5 + (ex - 0.5) * (1 + distortion * (tx - 0.5))
        let wy = 0.5 + (ey - 0.5) * (1 + distortion * (ty - 0.5))
        // contaminated rows: the eye sampled while the gaze was elsewhere (moving point)
        var fx = wx - 0.5, fy = wy - 0.5
        if u() < contaminated { fx += (u() - 0.5) * 0.12; fy += (u() - 0.5) * 0.12 }
        rows.append(([1, fx, fy, fx + diff, fy - diff,
                      0, 0, 0, (tx - 0.5) * 0.01, (ty - 0.5) * 0.02, 0.30 + u() * 0.004,
                      0.27 - (ty - 0.5) * 0.05 + (u() - 0.5) * noise], Point(tx, ty)))
    }
    return rows
}
let penalty = FeatureLayout.penalties()
let currentGrid = [0.0002, 0.0005, 0.001, 0.002, 0.004, 0.008, 0.016, 0.032]
let extendedGrid = currentGrid + [0.064, 0.128, 0.256]
func fitHeld(_ grid: [Double], train: [([Double], Point)], test: [([Double], Point)]) -> (Double, Double) {
    var c = Calibration()
    guard c.fitRobust(train, penaltyShape: penalty, lambdaGrid: grid) else { return (Double.nan, -1) }
    var se = 0.0
    for (f, t) in test { if let p = c.predict(f) { se += p.distance(t) * p.distance(t) } }
    return (sqrt(se / Double(test.count)), c.diagnostics?.lambda ?? -1)
}
print("scenario,contamination,distortion,current_mean_rmse,extended_mean_rmse,delta,cur_edge_hits,ext_edge_hits,n")
for (label, cont, dist) in [("clean", 0.0, 0.10), ("moderate", 0.15, 0.18), ("noisy", 0.30, 0.30)] {
    var cur = 0.0, ext = 0.0, edgeC = 0, edgeE = 0, n = 0
    for seed in 1...30 {
        let all = makeRows(seed: UInt64(seed * 7919), contaminated: cont, distortion: dist)
        // train on the 49-point grid, test on unseen midpoints (different positions)
        var test: [([Double], Point)] = []
        for i in 0..<24 {
            let a = all[i * 2], b = all[i * 2 + 1]
            let mx = (a.0[1] + b.0[1]) / 2 + 0.003, my = (a.0[2] + b.0[2]) / 2
            let tx = (a.1.x + b.1.x) / 2, ty = (a.1.y + b.1.y) / 2
            test.append(([1, mx, my, mx, my, 0, 0, 0, (tx - 0.5) * 0.01, (ty - 0.5) * 0.02, 0.302, 0.27 - (ty - 0.5) * 0.05], Point(tx, ty)))
        }
        let (ra, la) = fitHeld(currentGrid, train: all, test: test)
        let (rb, lb) = fitHeld(extendedGrid, train: all, test: test)
        guard ra.isFinite, rb.isFinite else { continue }
        cur += ra; ext += rb; n += 1
        if la == currentGrid.last! { edgeC += 1 }
        if lb == extendedGrid.last! { edgeE += 1 }
    }
    print(String(format: "%@,%0.2f,%0.2f,%.4f,%.4f,%+.4f,%d/%d,%d/%d,%d",
                 label, cont, dist, cur / Double(n), ext / Double(n), (ext - cur) / Double(n), edgeC, n, edgeE, n, n))
}
