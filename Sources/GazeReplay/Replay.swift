import AVFoundation
import Foundation
import GazeCore
import GazeVision
import ImageIO

@main
struct Replay {
    private struct Manifest: Decodable {
        let orientation: UInt32?
        let fixations: [Fixation]
    }
    private struct Fixation: Decodable {
        enum Phase: String, Decodable { case calibration, validation }
        let start: Double
        let end: Double
        let x: Double
        let y: Double
        let phase: Phase
        var target: Point { Point(x, y) }
    }
    private struct Measurements {
        var frames = 0
        var samples: [Observation] = []

        var mean: [Double]? {
            guard samples.count >= 12, let dimensions = samples.first?.features.count else { return nil }
            return (0..<dimensions).map { index in
                samples.reduce(0.0) { $0 + $1.features[index] } / Double(samples.count)
            }
        }
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("gaze-replay: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "gaze-replay", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func fixationSpread(_ points: [Point]) -> Double {
        guard !points.isEmpty else { return 0 }
        let count = Double(points.count)
        let mean = Point(points.reduce(0) { $0 + $1.x } / count,
                         points.reduce(0) { $0 + $1.y } / count)
        return sqrt(points.reduce(0.0) { $0 + pow($1.distance(mean), 2) } / count)
    }

    private static func syntheticTransition(cutoff: Double) -> Double? {
        var filter = AdaptiveFilter(cutoff: cutoff)
        let next = Point(0.75, 0.52)
        for frame in 0..<30 {
            _ = filter.update(Point(0.25, 0.52), time: Double(frame) / 30)
        }
        for frame in 0..<90 {
            let offset = frame.isMultiple(of: 2) ? 0.02 : -0.02
            let estimate = filter.update(Point(next.x + offset, next.y), time: Double(30 + frame) / 30)
            if estimate.distance(next) < 0.04 { return Double(frame) / 30 * 1_000 }
        }
        return nil
    }

    private static func summarizeExperiment(size: Int, name: String, lambda: Double,
        validation: [(Fixation, Measurements)], predict: ([Double]) -> Point?) {
        var errors: [Double] = [], jitters: [Double] = [], valid = 0, total = 0
        for (f, m) in validation {
            total += m.frames
            let points = m.samples.compactMap { predict($0.features) }
            valid += points.count
            guard points.count >= 12 else { return }
            let mean = Point(points.map(\.x).reduce(0,+) / Double(points.count),
                             points.map(\.y).reduce(0,+) / Double(points.count))
            errors.append(mean.distance(f.target)); jitters.append(fixationSpread(points))
        }
        guard !errors.isEmpty else { return }
        let rmse = sqrt(errors.reduce(0.0) { $0 + $1*$1 } / Double(errors.count))
        print(String(format: "%d,%@,%.6g,%.6f,%.6f,%.6f,%d,%d", size, name, lambda,
                     rmse, errors.max()!, jitters.max()!, valid, total))
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        let usage = "Usage: gaze-replay VIDEO.mov FIXATIONS.json [--compare-ridge] [--compare-pose-ridge] [--compare-filter] [--iris-runtime DIRECTORY] [--vision-pose] [--vision-refined] [--experiment] [--frames-jsonl PATH]"
        if args.dropFirst().first == "--help" { print(usage); return }
        try require(args.count >= 3, usage)
        var compareRidge = false
        var comparePoseRidge = false
        var compareFilter = false
        var runtime: URL?
        var pose = false, refined = false, experiment = false
        var framesFile: URL?
        var argument = 3
        while argument < args.count {
            switch args[argument] {
            case "--compare-ridge":
                compareRidge = true
            case "--compare-pose-ridge":
                comparePoseRidge = true
            case "--compare-filter":
                compareFilter = true
            case "--vision-pose": pose = true
            case "--vision-refined": refined = true
            case "--experiment": experiment = true
            case "--frames-jsonl":
                try require(argument + 1 < args.count, usage)
                argument += 1
                framesFile = URL(fileURLWithPath: args[argument])
            case "--iris-runtime":
                try require(argument + 1 < args.count, usage)
                argument += 1
                runtime = URL(fileURLWithPath: args[argument], isDirectory: true)
            default:
                try require(false, usage)
            }
            argument += 1
        }
        let movie = URL(fileURLWithPath: args[1])
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let intervals = manifest.fixations.sorted { $0.start < $1.start }
        try require(intervals.filter { $0.phase == .calibration }.count >= 9 &&
                    intervals.filter { $0.phase == .validation }.count >= 5,
                    "Provide at least nine calibration and five independent validation intervals.")
        try require(intervals.allSatisfy {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end - $0.start >= 0.5 &&
            (0...1).contains($0.x) && (0...1).contains($0.y)
        }, "Intervals need finite timestamps, duration of at least 0.5 s, and normalized points.")
        try require(zip(intervals, intervals.dropFirst()).allSatisfy { $0.end <= $1.start },
                    "Calibration and validation intervals may not overlap.")
        try require(intervals.last?.phase == .validation &&
                    (intervals.lastIndex { $0.phase == .calibration } ?? 0) <
                    (intervals.firstIndex { $0.phase == .validation } ?? 0),
                    "Record all calibration intervals before validation.")
        for phase in [Fixation.Phase.calibration, .validation] {
            let targets = Set(intervals.filter { $0.phase == phase }.map { "\($0.x),\($0.y)" })
            try require(targets.count >= (phase == .calibration ? 9 : 5),
                        "Each phase needs distinct target positions.")
        }
        guard let orientation = CGImagePropertyOrientation(rawValue: manifest.orientation ?? 1) else {
            try require(false, "orientation must be an EXIF orientation from 1 to 8.")
            return
        }

        try require(runtime == nil || orientation == .up, "The iris runtime requires upright video.")
        try require(!refined || orientation == .up, "Refinement requires upright video.")
        try require(runtime == nil || (!pose && !refined), "Vision flags cannot be combined with MediaPipe.")
        let frameWriter = try framesFile.map { try ReplayFrameWriter(url: $0) }
        defer { try? frameWriter?.close() }
        let iris = try runtime.map { try IrisLandmarks(runtimeDirectory: $0) }
        print("Tracker: \(iris == nil ? "Apple Vision pose=\(pose) refined=\(refined)" : "native MediaPipe iris")")

        let asset = AVURLAsset(url: movie)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            try require(false, "No video track found.")
            return
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        try require(reader.canAdd(output), "Unable to decode video.")
        reader.add(output)
        try require(reader.startReading(), reader.error?.localizedDescription ?? "Unable to start reading.")

        var measurements = Array(repeating: Measurements(), count: intervals.count)
        var index = 0
        var origin: Double?
        var durations: [Double] = []
        var frameID = 0
        while let sample = output.copyNextSampleBuffer() {
            defer { frameID += 1 }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard pts.isFinite else { continue }
            if origin == nil { origin = pts }
            let time = pts - (origin ?? pts)
            while index < intervals.count, time >= intervals[index].end { index += 1 }
            if index >= intervals.count { reader.cancelReading(); break }
            let annotated = time >= intervals[index].start
            if !annotated && iris == nil { continue }
            if annotated { measurements[index].frames += 1 }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let started = ProcessInfo.processInfo.systemUptime
            let observation: Observation?
            if let iris { observation = try iris.observation(in: buffer, time: time) }
            else if let coarse = VisionLandmarks.observation(in: buffer, orientation: orientation, time: time,
                                                              poseFromRectangles: pose) {
                observation = refined ? RefinedLandmarks.refine(face: coarse, in: buffer, time: time).observation : coarse
            } else { observation = nil }
            if annotated {
                let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
                durations.append(ms / 1000)
                if let observation { measurements[index].samples.append(observation) }
                try frameWriter?.append(.init(frame: frameID, time: time, fixation: index,
                    phase: intervals[index].phase.rawValue, x: intervals[index].x, y: intervals[index].y,
                    processingMS: ms, features: observation?.features, quality: observation?.quality,
                    poseMeasured: observation?.poseAvailable))
            }
        }
        if reader.status == .failed {
            try require(false, reader.error?.localizedDescription ?? "Video decoding stopped.")
        }

        print("phase,start_s,end_s,target_x,target_y,frames,valid")
        for (fixation, measured) in zip(intervals, measurements) {
            print("\(fixation.phase.rawValue),\(fixation.start),\(fixation.end),\(fixation.x),\(fixation.y),\(measured.frames),\(measured.samples.count)")
        }
        let sorted = durations.sorted()
        if !sorted.isEmpty {
            let median = sorted[sorted.count / 2] * 1_000
            let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)] * 1_000
            print(String(format: "Tracker processing median %.1f ms; p95 %.1f ms", median, p95))
        }

        let fit = zip(intervals, measurements).filter { $0.0.phase == .calibration }
        let validation = zip(intervals, measurements).filter { $0.0.phase == .validation }
        try require(fit.allSatisfy { $0.1.mean != nil } && validation.allSatisfy { $0.1.mean != nil },
                    "At least 12 valid frames per annotated interval are required. No accuracy result.")
        let fitRows = fit.compactMap { row in row.1.mean.map { ($0, row.0.target) } }
        let validationRows = validation.compactMap { row in row.1.mean.map { ($0, row.0.target) } }
        guard let comparison = CalibrationComparison(fit: fitRows, validation: validationRows) else {
            try require(false, "Calibration comparison failed.")
            return
        }
        print("Independent validation (\(validation.count) points, normalized coordinates)")
        print("signal,rmse,max_error")
        for signal in CalibrationComparison.Signal.allCases {
            if let error = comparison.errors[signal] {
                print(String(format: "%@,%.4f,%.4f", signal.rawValue, error.rmse, error.worst))
            }
        }
        print("Eye evidence gate: \(comparison.supportsEyeControl ? "passed" : "insufficient")")
        var model = Calibration()
        // The penalty shape must match the feature vector the replay actually produced.
        // A hard-coded 11 against a 12-column extractor made the fit fail, and the caller then
        // printed no table at all while still exiting successfully — a silent false negative.
        let featureCount = fitRows.first?.0.count ?? FeatureLayout.count
        if featureCount != FeatureLayout.count {
            fputs("replay: feature count \(featureCount) does not match the contract \(FeatureLayout.count)\n", stderr)
            exit(2)
        }
        if model.fit(fitRows, featurePenalties: FeatureLayout.penalties()) {
            let cutoffs = compareFilter ? [0.35, 0.45, AdaptiveFilter.defaultCutoff, 0.75] : [AdaptiveFilter.defaultCutoff]
            if compareFilter { print("base_cutoff_hz,worst_raw_rms,worst_filtered_rms,synthetic_transition_ms") }
            for cutoff in cutoffs {
                var worstRaw = 0.0
                var worstFiltered = 0.0
                for (_, measurement) in validation {
                    var filter = AdaptiveFilter(cutoff: cutoff)
                    var raw: [Point] = []
                    var filtered: [Point] = []
                    for sample in measurement.samples {
                        guard let point = model.predict(sample.features) else { continue }
                        raw.append(point)
                        filtered.append(filter.update(point, time: sample.time))
                    }
                    worstRaw = max(worstRaw, fixationSpread(raw))
                    worstFiltered = max(worstFiltered, fixationSpread(filtered))
                }
                if compareFilter {
                    let delay = syntheticTransition(cutoff: cutoff)
                    print(String(format: "%.2f,%.4f,%.4f,%@", cutoff, worstRaw, worstFiltered,
                                 delay.map { String(format: "%.0f", $0) } ?? "timeout"))
                } else {
                    print(String(format: "Worst fixation RMS spread: %.4f raw, %.4f filtered", worstRaw, worstFiltered))
                }
            }
        }
        if experiment {
            // Fixed independent validation set; the sweep is descriptive, not a way to tune on it.
            let source = fit.map { row in ExperimentalCalibration.Row(row.1.mean!, row.0.target) }
            let order = ExperimentalCalibration.nestedOrder(source.map(\.target))
            let sizes = [9, 13, 25, 50].filter { $0 <= source.count }
            print("experimental_n,model,lambda,rmse,worst,jitter,valid_frames,all_frames")
            for size in sizes {
                let selected = order.prefix(size).map { source[$0] }
                let train = selected.map { ($0.features, $0.target) }
                var baseline = Calibration()
                if baseline.fitRobust(train, penaltyShape: FeatureLayout.penalties()) {
                    summarizeExperiment(size: size, name: "legacy_huber", lambda: baseline.diagnostics?.lambda ?? 0,
                        validation: validation, predict: baseline.predict)
                }
                for (name, columns, huber) in [("qr_eyes", [1,2,3,4,11], nil as Double?),
                                               ("qr_full", Array(1..<FeatureLayout.count), nil),
                                               ("qr_huber", Array(1..<FeatureLayout.count), 0.02)] {
                    if let m = ExperimentalCalibration.select(selected, grid: [0.001, 0.01, 0.1, 1, 10, 100],
                                                              huberDelta: huber, columns: columns) {
                        summarizeExperiment(size: size, name: name, lambda: m.lambda,
                            validation: validation, predict: m.predict)
                    }
                }
            }
        }
        if comparePoseRidge {
            print("Exploratory pose penalty sweep; confirm on a separate recording")
            print("pose_penalty,combined_rmse,combined_max_error,eye_evidence")
            for penalty in [0.025, 0.05, 0.075, 0.10] {
                guard let result = CalibrationComparison(fit: fitRows, validation: validationRows, poseRidge: penalty),
                      let error = result.errors[.combined] else { continue }
                print(String(format: "%.3f,%.4f,%.4f,%@", penalty, error.rmse, error.worst,
                             result.supportsEyeControl ? "passed" : "insufficient"))
            }
        }
        if compareRidge {
            print("Exploratory ridge sweep on the same validation split (not a selection or an app setting)")
            print("ridge,combined_rmse,eyes_rmse,pose_rmse")
            for ridge in [0.02, 0.002, 0.0005, 0.0002, 0.00002] {
                guard let result = CalibrationComparison(fit: fitRows, validation: validationRows, ridge: ridge),
                      let combined = result.errors[.combined], let eyes = result.errors[.eyes],
                      let pose = result.errors[.pose] else { continue }
                print(String(format: "%.5f,%.4f,%.4f,%.4f", ridge, combined.rmse, eyes.rmse, pose.rmse))
            }
        }
    }
}
