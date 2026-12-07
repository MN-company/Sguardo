import Foundation

/// Magnetic snap for discrete targets with per-target hysteresis.
///
/// Two independent radii per region:
/// - **capture** — the centre must come within this distance *and* stay there for
///   `confirmationFrames` consecutive samples before the magnet grabs;
/// - **release** — a held region keeps the pointer until the raw gaze leaves this larger
///   radius.
///
/// The gap between the two radii is the hysteresis. Without it, a noisy pointer sitting on
/// the border between two keys flips the highlight every frame.
///
/// The magnet remembers the *geometry* of the key it holds, not its index. That matters
/// because the keyboard changes regions between pages (four large keys on the menu, nine
/// small keys on the letter grid): holding "index 2" would teleport the pointer into a
/// different part of the screen as soon as the layout changed.
public struct MagneticSnap {
    public struct State: Equatable {
        public var point: Point
        /// Index into the regions array that currently owns the pointer.
        public var region: Int?
        public var isSnapped: Bool
    }

    /// Pull towards the centre while snapped, 0...1. 1 would be a hard pick.
    public let pull: Double
    /// Fraction of a region's extent around its centre that is ignored once snapped.
    public let deadband: Double
    /// Consecutive samples inside the capture radius before the magnet grabs.
    public let confirmationFrames: Int

    private var heldCentre: Point?
    private var pendingCenter: Point?
    private var pendingFrames = 0

    public init(pull: Double = 0.82, deadband: Double = 0.16, confirmationFrames: Int = 2) {
        self.pull = min(1, max(0, pull))
        self.deadband = min(0.4, max(0, deadband))
        self.confirmationFrames = max(1, confirmationFrames)
    }

    public mutating func reset() {
        heldCentre = nil
        pendingCenter = nil
        pendingFrames = 0
    }

    /// Drops the held key without forgetting the geometry. Called when a selection fires or
    /// a page changes: the next key must be earned again, at its own capture radius, instead
    /// of inheriting the snap from where the previous key used to be.
    public mutating func release() {
        heldCentre = nil
        pendingCenter = nil
        pendingFrames = 0
    }

    /// The key currently held, if any. Exposed so callers can tell "snapped on the key I am
    /// about to leave" from "snapped on the key I moved to".
    public var heldRegionCentre: Point? { heldCentre }

    public static func centre(of region: Region) -> Point {
        Point(region.x + region.w / 2, region.y + region.h / 2)
    }

    /// Capture radius: a region centre within this distance can grab the gaze.
    public static func captureRadius(for region: Region) -> Double {
        min(region.w, region.h) * 0.55
    }

    /// Release radius is deliberately larger than capture: that gap is the hysteresis.
    public static func releaseRadius(for region: Region) -> Double {
        min(region.w, region.h) * 1.05
    }

    public mutating func update(_ p: Point, regions: [Region]) -> State {
        // `pull == 0` means "snap off": a true pass-through. The clamping below is applied
        // regardless of pull, so skipping only the attraction would still pin the pointer
        // to the key it happens to sit in.
        guard pull > 0 else {
            heldCentre = nil
            pendingCenter = nil
            pendingFrames = 0
            return State(point: p, region: nil, isSnapped: false)
        }
        guard p.x.isFinite, p.y.isFinite, !regions.isEmpty else {
            return State(point: p, region: nil, isSnapped: false)
        }

        // 1. A held key keeps the pointer until either the raw gaze leaves its release
        //    radius, or it has clearly entered another key's capture zone. The second
        //    condition matters: with wide keys the old release radius can still contain a
        //    gaze that has already arrived somewhere else, and the pointer would stay on
        //    the key the user left.
        if let centre = heldCentre, let heldIndex = nearestRegion(to: centre, in: regions) {
            let stillHeld = p.distance(centre) <= Self.releaseRadius(for: regions[heldIndex])
            var invaded: Int?
            if let candidate = captureCandidate(p, in: regions), candidate.index != heldIndex {
                let candidateCentre = Self.centre(of: regions[candidate.index])
                if p.distance(candidateCentre) < p.distance(centre) {
                    invaded = candidate.index
                }
            }
            if let invaded, let invadedCentre = Optional(Self.centre(of: regions[invaded])) {
                heldCentre = invadedCentre
                return State(point: snap(p, to: invadedCentre, in: regions[invaded]),
                             region: invaded, isSnapped: true)
            }
            if stillHeld {
                heldCentre = centre
                return State(point: snap(p, to: centre, in: regions[heldIndex]), region: heldIndex, isSnapped: true)
            }
        }
        heldCentre = nil

        // 2. Otherwise look for the nearest key whose capture zone contains the gaze.
        guard let best = captureCandidate(p, in: regions) else {
            pendingCenter = nil
            pendingFrames = 0
            return State(point: p, region: nil, isSnapped: false)
        }

        // 3. Require the same key for a couple of frames, so a sample that merely grazes the
        //    capture boundary cannot toggle the highlight on and off.
        if let pending = pendingCenter, pending.distance(best.centre) < 1e-6 {
            pendingFrames += 1
        } else {
            pendingCenter = best.centre
            pendingFrames = 1
        }
        guard pendingFrames >= confirmationFrames else {
            return State(point: p, region: nil, isSnapped: false)
        }

        heldCentre = best.centre
        pendingCenter = nil
        pendingFrames = 0
        return State(point: snap(p, to: best.centre, in: regions[best.index]),
                     region: best.index, isSnapped: true)
    }

    /// Nearest key whose capture radius contains the point, if any.
    private func captureCandidate(_ p: Point, in regions: [Region]) -> (index: Int, centre: Point, distance: Double)? {
        var best: (index: Int, centre: Point, distance: Double)?
        for (index, region) in regions.enumerated() {
            let centre = Self.centre(of: region)
            let distance = p.distance(centre)
            guard distance <= Self.captureRadius(for: region) else { continue }
            if best == nil || distance < best!.distance { best = (index, centre, distance) }
        }
        return best
    }

    private func nearestRegion(to point: Point, in regions: [Region]) -> Int? {
        var best: (index: Int, distance: Double)?
        for (index, region) in regions.enumerated() {
            let distance = point.distance(Self.centre(of: region))
            if best == nil || distance < best!.distance { best = (index, distance) }
        }
        // Only accept a geometric match; a reordered layout with no key there releases.
        return best.map { $0.distance <= 0.02 ? $0.index : nil } ?? nil
    }

    private func snap(_ p: Point, to centre: Point, in region: Region) -> Point {
        let limitX = max(0, region.w / 2 - 0.002)
        let limitY = max(0, region.h / 2 - 0.002)
        var dx = (centre.x - p.x) * pull
        var dy = (centre.y - p.y) * pull
        let bandX = region.w * deadband / 2
        let bandY = region.h * deadband / 2
        if abs(dx) < bandX { dx = 0 }
        if abs(dy) < bandY { dy = 0 }
        let x = min(centre.x + limitX, max(centre.x - limitX, p.x + dx))
        let y = min(centre.y + limitY, max(centre.y - limitY, p.y + dy))
        return Point(x, y)
    }
}
