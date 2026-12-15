import Foundation

/// Desktop controller in logical screen points, independent of AppKit and side effects.
/// A valid continuous fixation produces at most one click; missing input never earns dwell.
public struct DesktopPointer {
    public struct Step {
        public let position: Point
        public let click: Bool
        public let progress: Double
    }
    private var lastTime: Double?
    private var smoothed: Point?
    private var previousRaw: Point?
    private var cursor: Point?
    private var anchor: Point?
    private var dwellStart: Double?
    private var blockedAt: Point?
    private var needsMove = true
    public init() {}

    /// Reacquisition never continues a pre-gap fixation. The first valid position becomes
    /// a new release anchor; the user must move away before a click can be generated.
    public mutating func missing() {
        lastTime = nil; smoothed = nil; previousRaw = nil; cursor = nil
        anchor = nil; dwellStart = nil; blockedAt = nil; needsMove = true
    }

    public mutating func update(point: Point, time: Double, dwell: Double = 0.9,
                                radius: Double = 32, clicks: Bool = true) -> Step? {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) < 100_000, abs(point.y) < 100_000,
              time.isFinite, dwell.isFinite, (0.65...3).contains(dwell),
              radius.isFinite, (12...64).contains(radius) else { missing(); return nil }
        if let lastTime, time <= lastTime { return nil }
        if let lastTime, time-lastTime > 0.20 { missing() }
        let dt = lastTime.map { time-$0 } ?? 0
        let velocity = dt > 0 ? (previousRaw?.distance(point) ?? 0)/dt : 0
        previousRaw = point; lastTime = time
        let tau = velocity > 350 ? 0.055 : 0.14
        let alpha = -expm1(-dt/tau)
        let filtered = smoothed.map { Point($0.x+alpha*(point.x-$0.x),$0.y+alpha*(point.y-$0.y)) } ?? point
        smoothed = filtered
        // A small deadband makes the system cursor legible without snapping to a UI target.
        if cursor.map({ $0.distance(filtered) > 5 }) ?? true { cursor = filtered }
        let position = cursor ?? filtered
        if needsMove {
            if blockedAt == nil { blockedAt = position }
            if let blockedAt, position.distance(blockedAt) >= radius*1.6 {
                needsMove = false; self.blockedAt = nil
            }
            anchor = nil; dwellStart = nil
            return Step(position:position,click:false,progress:0)
        }
        guard clicks else { anchor = nil; dwellStart = nil; return Step(position:position,click:false,progress:0) }
        if let blockedAt {
            if position.distance(blockedAt) < radius*1.6 {
                return Step(position:position,click:false,progress:0)
            }
            self.blockedAt = nil; anchor = nil; dwellStart = nil
        }
        // Raw displacement is an independent guard against a slowly moving filter
        // appearing stationary during a real saccade. No credit across fast movement.
        if velocity > 900 || point.distance(filtered) > radius*1.4 {
            anchor = nil; dwellStart = nil
            return Step(position:position,click:false,progress:0)
        }
        if anchor.map({ $0.distance(position) > radius }) ?? true {
            anchor = position; dwellStart = time
        }
        let progress = min(1,max(0,(time-(dwellStart ?? time))/dwell))
        guard progress >= 1 else { return Step(position:position,click:false,progress:progress) }
        blockedAt = position; anchor = nil; dwellStart = nil
        return Step(position:position,click:true,progress:0)
    }
}

/// Convert calibrated board fractions to one display's global logical coordinates.
/// The board rectangle is already expressed in Quartz top-left coordinates.
public struct DesktopGeometry: Equatable, Sendable {
    public let boardX: Double, boardY: Double, boardWidth: Double, boardHeight: Double
    public let screenX: Double, screenY: Double, screenWidth: Double, screenHeight: Double
    public init?(boardX: Double, boardY: Double, boardWidth: Double, boardHeight: Double,
                 screenX: Double, screenY: Double, screenWidth: Double, screenHeight: Double) {
        guard [boardX,boardY,boardWidth,boardHeight,screenX,screenY,screenWidth,screenHeight].allSatisfy(\.isFinite),
              screenWidth > 0, screenHeight > 0, boardWidth >= 0.85*screenWidth,
              boardHeight >= 0.80*screenHeight, boardX >= screenX-2, boardY >= screenY-2,
              boardX+boardWidth <= screenX+screenWidth+2,
              boardY+boardHeight <= screenY+screenHeight+2 else { return nil }
        self.boardX=boardX; self.boardY=boardY; self.boardWidth=boardWidth; self.boardHeight=boardHeight
        self.screenX=screenX; self.screenY=screenY; self.screenWidth=screenWidth; self.screenHeight=screenHeight
    }
    public func position(_ p: Point) -> Point? {
        guard p.x.isFinite,p.y.isFinite,(-0.08...1.08).contains(p.x),(-0.08...1.08).contains(p.y) else { return nil }
        // Extend just the extreme edge into the menu bar / Dock, not the entire
        // calibration. Keep the mapping linear across the actual calibrated board.
        let x = p.x <= 0.02 ? screenX : (p.x >= 0.98 ? screenX+screenWidth-1 : boardX+p.x*boardWidth)
        let y = p.y <= 0.02 ? screenY : (p.y >= 0.98 ? screenY+screenHeight-1 : boardY+p.y*boardHeight)
        return Point(min(screenX+screenWidth-1,max(screenX,x)),min(screenY+screenHeight-1,max(screenY,y)))
    }
}
