import Foundation

/// Feature layout shared with Vision: constant, four ocular values, then six pose values.
public struct CalibrationComparison {
    public enum Signal: String, CaseIterable {
        case combined, eyes, eyesAndEyelid, pose

        fileprivate func features(_ full: [Double]) -> [Double] {
            switch self {
            case .combined: return full
            case .eyes: return Array(FeatureLayout.orthogonalised(full).prefix(5))
            case .eyesAndEyelid: return Array(FeatureLayout.orthogonalised(full).prefix(5)) + [full[FeatureLayout.eyelidIndex]]
            case .pose: return [full[0]] + FeatureLayout.poseIndices.map { full[$0] }
            }
        }
    }

    public struct ErrorSummary {
        public let rmse: Double
        public let worst: Double
    }

    public let errors: [Signal: ErrorSummary]

    public init?(fit: [([Double], Point)], validation: [([Double], Point)],
                 ridge: Double? = nil, eyeRidge: Double = 0.0005, poseRidge: Double = 0.05) {
        guard !validation.isEmpty,
              (fit + validation).allSatisfy({ row in
                  row.0.count == FeatureLayout.count && row.0.allSatisfy(\.isFinite) &&
                  row.1.x.isFinite && row.1.y.isFinite
              }) else { return nil }

        var results: [Signal: ErrorSummary] = [:]
        for signal in Signal.allCases {
            var model = Calibration()
            let mapped = fit.map { (signal.features($0.0), $0.1) }
            let penalties: [Double]?
            if ridge != nil {
                penalties = nil
            } else {
                switch signal {
                case .combined:
                    penalties = FeatureLayout.penalties()
                case .eyes:
                    penalties = Calibration.defaultPenalties(featureCount: 5, eyeRidge: eyeRidge, poseRidge: poseRidge)
                case .eyesAndEyelid:
                    penalties = Calibration.defaultPenalties(featureCount: 5, eyeRidge: eyeRidge, poseRidge: poseRidge) + [eyeRidge]
                case .pose:
                    penalties = [1e-8] + Array(repeating: poseRidge, count: FeatureLayout.poseIndices.count)
                }
            }
            guard model.fit(mapped, ridge: ridge ?? 0.02, featurePenalties: penalties) else { return nil }

            let distances = validation.compactMap { features, target in
                model.predict(signal.features(features))?.distance(target)
            }
            guard distances.count == validation.count,
                  distances.allSatisfy(\.isFinite),
                  let worst = distances.max() else { return nil }
            let rmse = sqrt(distances.reduce(0) { $0 + $1 * $1 } / Double(distances.count))
            results[signal] = ErrorSummary(rmse: rmse, worst: worst)
        }
        errors = results
    }

    /// Require useful ocular evidence and a measurable improvement over head pose alone.
    public var supportsEyeControl: Bool {
        guard let eyes = errors[.eyes], let pose = errors[.pose], let combined = errors[.combined] else {
            return false
        }
        return eyes.rmse < 0.22 && pose.rmse - combined.rmse >= 0.025
    }
}
