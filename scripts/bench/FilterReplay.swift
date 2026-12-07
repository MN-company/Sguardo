import Foundation

private struct Fixation: Decodable {
    struct Sample: Decodable { let time: Double; let x: Double; let y: Double }
    let x: Double
    let y: Double
    let samples: [Sample]
}

@main
struct FilterReplay {
    private static func metrics(_ points: [Point], target: Point) -> (Double, Double) {
        let n = Double(points.count)
        let mean = Point(points.reduce(0) { $0 + $1.x } / n, points.reduce(0) { $0 + $1.y } / n)
        let jitter = sqrt(points.reduce(0) { $0 + pow($1.distance(mean), 2) } / n)
        return (mean.distance(target), jitter)
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: filter-replay NUMERIC_FIXATIONS.json")
            exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixations = try JSONDecoder().decode([Fixation].self, from: Data(contentsOf: url))
        guard !fixations.isEmpty, fixations.allSatisfy({ !$0.samples.isEmpty }) else { exit(2) }
        var filter = AdaptiveFilter()
        var rawErrors: [Double] = [], filteredErrors: [Double] = []
        var rawJitter: [Double] = [], filteredJitter: [Double] = []
        print("target_x,target_y,n,raw_error,filtered_error,raw_jitter,filtered_jitter")
        for fixation in fixations {
            let target = Point(fixation.x, fixation.y)
            let raw = fixation.samples.map { Point($0.x, $0.y) }
            let filtered = zip(raw, fixation.samples).map { point, sample in filter.update(point, time: sample.time) }
            let a = metrics(raw, target: target)
            let b = metrics(filtered, target: target)
            rawErrors.append(a.0); filteredErrors.append(b.0)
            rawJitter.append(a.1); filteredJitter.append(b.1)
            print(String(format: "%.4f,%.4f,%d,%.4f,%.4f,%.4f,%.4f",
                         fixation.x, fixation.y, raw.count, a.0, b.0, a.1, b.1))
        }
        func rmse(_ values: [Double]) -> Double {
            sqrt(values.reduce(0) { $0 + $1 * $1 } / Double(values.count))
        }
        print(String(format: "RMSE: %.4f raw, %.4f filtered", rmse(rawErrors), rmse(filteredErrors)))
        print(String(format: "Worst fixation jitter: %.4f raw, %.4f filtered", rawJitter.max()!, filteredJitter.max()!))
    }
}
