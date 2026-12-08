import Foundation

/// A second tracker must earn its own mapping on the same labeled fixations.
/// Only session-local numeric features; no images, no text and no saved profile.
public struct PairedTrackerCalibration: Sendable {
    private struct Fixation: Sendable {
        let target: Point
        let observations: [Observation]
    }
    private var training: [Fixation] = []
    private var heldOut: [Fixation] = []
    public init() {}

    public mutating func record(target: Point, observations: [Observation], validation: Bool, expectedFrames: Int? = nil) {
        guard target.x.isFinite, target.y.isFinite else { return }
        // A failed repeat must not retain an earlier valid-looking sample set.
        if validation { heldOut.removeAll { $0.target == target } }
        else { training.removeAll { $0.target == target } }
        let expected = expectedFrames ?? observations.count
        guard expected >= 12, observations.count <= expected else { return }
        let usable = Array(observations.prefix(120)).filter {
            $0.quality >= 0.55 && $0.time.isFinite &&
            $0.features.count == FeatureLayout.count && $0.features.allSatisfy(\.isFinite)
        }
        let poseModes = Set(usable.map { FeatureLayout.poseIsMeasured(in: $0.features, poseAvailable: $0.poseAvailable) })
        guard usable.count >= 12, Double(usable.count)/Double(expected) >= 0.75,
              Set(usable.map(\.time)).count == usable.count, poseModes.count == 1 else { return }
        let fixation = Fixation(target: target, observations: usable)
        if validation {
            heldOut.removeAll { $0.target == target }
            if heldOut.count < 20 { heldOut.append(fixation) }
        } else {
            training.removeAll { $0.target == target }
            if training.count < 60 { training.append(fixation) }
        }
    }

    public struct Profile: Sendable {
        public let mapping: ExperimentalCalibration.Model
        public let baseline: [Double]
        public let poseMeasured: Bool
        public let rmse: Double
        public let reliability: Double
        public let compact: Bool
        public func predict(_ observation: Observation) -> Point? {
            guard observation.quality >= 0.55,
                  observation.features.count == FeatureLayout.count,
                  observation.features.allSatisfy(\.isFinite),
                  FeatureLayout.poseIsMeasured(in: observation.features, poseAvailable: observation.poseAvailable) == poseMeasured,
                  FeatureLayout.poseIndices.allSatisfy({ abs(observation.features[$0] - baseline[$0]) < 0.14 })
            else { return nil }
            return mapping.predict(observation.features)
        }
    }

    public func fit() -> Profile? {
        guard training.count >= 25,
              let first = training.first?.observations.first else { return nil }
        let poseMeasured = FeatureLayout.poseIsMeasured(in: first.features, poseAvailable: first.poseAvailable)
        let all = training + heldOut
        guard all.allSatisfy({ f in f.observations.allSatisfy {
            FeatureLayout.poseIsMeasured(in: $0.features, poseAvailable: $0.poseAvailable) == poseMeasured
        }}),
        (training.map(\.target.x).max() ?? 0) - (training.map(\.target.x).min() ?? 0) > 0.5,
        (training.map(\.target.y).max() ?? 0) - (training.map(\.target.y).min() ?? 0) > 0.5
        else { return nil }
        let rows = training.map { fixation -> ExperimentalCalibration.Row in
            let median = (0..<FeatureLayout.count).map { column -> Double in
                let values = fixation.observations.map { $0.features[column] }.sorted()
                return values[values.count / 2]
            }
            return ExperimentalCalibration.Row(median, fixation.target)
        }
        // Deliberately eye-only, with an explicit pose envelope. Never learn a second
        // mapping from the primary tracker predictions or from the validation labels.
        guard let mapping = ExperimentalCalibration.select(rows, grid: [0.01, 0.1, 1],
                                                             columns: [1,2,3,4,11]) else { return nil }
        let baseline = (0..<FeatureLayout.count).map { c in
            rows.map { $0.features[c] }.reduce(0, +) / Double(rows.count)
        }
        func predictions(_ target: Point) -> [Point]? {
            guard let f = heldOut.first(where: { $0.target == target }) else { return nil }
            let valid = f.observations.filter { sample in
                FeatureLayout.poseIndices.allSatisfy { abs(sample.features[$0] - baseline[$0]) < 0.14 }
            }.compactMap { mapping.predict($0.features) }
            return valid.count >= 12 ? valid : nil
        }
        let corners = CalibrationQuality.targets.compactMap(predictions)
        guard corners.count == CalibrationQuality.targets.count,
              let quality = CalibrationQuality(fixations: corners),
              quality.layout != .unavailable else { return nil }
        let extra = CalibrationQuality.compactExtraTargets.compactMap(predictions)
        return Profile(mapping: mapping, baseline: baseline, poseMeasured: poseMeasured,
                       rmse: quality.rmse, reliability: quality.worstRegionHitRate,
                       compact: quality.confirmsCompact(corners: corners, extra: extra))
    }
}

