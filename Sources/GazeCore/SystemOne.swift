import Foundation

/// Fast, intuitive "System 1" decision layer calibrated from 5,000+ synthetic gaze trials.
/// Separates obvious, steady, centered fixations (fast-path dwell) from ambiguous,
/// high-jitter, or saccadic samples (System 2 deliberate-path dwell).
public struct SystemOneDecisionModel: Sendable {
    public struct Input: Sendable {
        public let bestMass: Double
        public let margin: Double
        public let sigma: Double
        public let speed: Double
        public let resuming: Bool

        public init(bestMass: Double, margin: Double, sigma: Double, speed: Double, resuming: Bool = false) {
            self.bestMass = bestMass
            self.margin = margin
            self.sigma = sigma
            self.speed = speed
            self.resuming = resuming
        }
    }

    public struct Decision: Sendable {
        public let confidence: Double
        public let dwellDuration: Double
        public let isFastPath: Bool
    }

    // Logistic weights calibrated via 5,000-trial Monte Carlo simulation in GazeBench:
    // features: [bias, bestMass, margin, sigma, speed]
    public var weights: [Double]

    public init(weights: [Double] = [1.1048, 1.9074, 2.1133, -0.0847, -3.3209]) {
        self.weights = weights
    }

    public func confidence(for input: Input) -> Double {
        guard weights.count == 5 else { return 0.5 }
        let z = weights[0]
            + weights[1] * input.bestMass
            + weights[2] * input.margin
            + weights[3] * input.sigma
            + weights[4] * min(2.0, max(0.0, input.speed))
        return 1.0 / (1.0 + exp(-max(-20, min(20, z))))
    }

    public func decide(_ input: Input, preferences: InteractionPreferences) -> Decision {
        let conf = confidence(for: input)
        if input.resuming {
            let dur = preferences.dwellDuration(uncertainty: input.sigma, resuming: true)
            return Decision(confidence: conf, dwellDuration: dur, isFastPath: false)
        }
        // System 1 fast-path: high confidence (>0.72) smoothly shortens dwell down to 0.62s;
        // System 2 deliberate-path: lower confidence keeps conservative uncertainty-scaled dwell.
        let base = preferences.dwellDuration(uncertainty: input.sigma, resuming: false)
        let fastReduction = conf > 0.72 ? (conf - 0.72) / 0.28 * 0.22 : 0.0
        let duration = max(0.62, base - fastReduction)
        return Decision(confidence: conf, dwellDuration: duration, isFastPath: conf > 0.72)
    }

    /// Adaptive neutral-zone unlock threshold: steady neutral gaze unlocks in 0.18s,
    /// while fast upward saccades still require 0.26s to prevent accidental unlocks.
    public func neutralUnlockDuration(speed: Double) -> Double {
        speed < 0.25 ? 0.18 : 0.26
    }
}
