import Foundation

/// How long the gaze must rest and how the keyboard is laid out.
///
/// The dwell baseline was deliberately conservative because activation used to require a
/// trip to the neutral strip afterwards. With movement-based release, holding a key is the
/// only cost, so a shorter baseline is safe and far less tiring. `comfort` shortens it
/// further for users whose eyes fatigue quickly.
public struct InteractionPreferences {
    public var longerDwell = false
    public var preferLargeTargets = false
    /// Shorter holds and quieter feedback for long sessions.
    public var comfort = true
    /// Run the moving phase inside calibration.
    ///
    /// On by default. It costs four seconds and it is the only measurement that sees lag and
    /// gain, which the static grid cannot: a still fixation reports the same screen position
    /// whether the pipeline is on time or 80 ms late. Leaving it off means calibrating against
    /// one error and using the app with another.
    public var pursuitPhaseEnabled = true

    public init() {}

    public func dwellDuration(uncertainty: Double, resuming: Bool) -> Double {
        let baseline: Double
        if resuming {
            baseline = comfort ? 0.8 : 1.0
        } else if comfort {
            baseline = 0.58 + min(0.34, max(0, uncertainty) * 1.6)
        } else {
            baseline = 0.72 + min(0.5, max(0, uncertainty) * 2.2)
        }
        return baseline + (longerDwell ? 0.45 : 0)
    }

    public func permitsCompactLayout(quality: CalibrationQuality.Layout) -> Bool {
        quality == .compact && !preferLargeTargets
    }
}
