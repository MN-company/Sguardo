import XCTest
@testable import GazeCore
final class CoreTests: XCTestCase {
    func testCalibrationHeldOut() {
        var c=Calibration()
        let rows=(0..<25).map{ i -> ([Double],Point) in let x=Double(i%5)/4, y=Double(i/5)/4; return ([1,x,y],Point(0.1+0.8*x,0.05+0.9*y)) }
        XCTAssertTrue(c.fit(rows,ridge:0.00001))
        XCTAssertLessThan(c.predict([1,0.37,0.61])!.distance(Point(0.396,0.599)),0.001)
        XCTAssertNil(c.predict([1,.nan,0]))
    }
    func testDwellNoRepeatAndRelease() {
        var d=Dwell(); var hits=0
        for i in -15..<0 { _=d.update(nil,time:Double(i)/30) }
        for i in 0..<100 { if d.update("a",time:Double(i)/30) != nil { hits+=1 } }
        XCTAssertEqual(hits,1)
        for i in 100..<115 { _=d.update(nil,time:Double(i)/30) }
        for i in 115..<160 { if d.update("a",time:Double(i)/30) != nil { hits+=1 } }
        XCTAssertEqual(hits,2)
    }
    func testExplicitGeometryMustReleaseBlockedKey() {
        var dwell = Dwell()
        var hits = 0
        for i in 0..<15 {
            _ = dwell.update(nil, time: Double(i)/30, released: true, neutral: true)
        }
        for i in 15..<60 {
            if dwell.update("a", time: Double(i)/30, released: false, neutral: false) != nil { hits += 1 }
        }
        XCTAssertEqual(hits, 1)
        for i in 60..<75 {
            _ = dwell.update(nil, time: Double(i)/30, released: false, neutral: false)
        }
        for i in 75..<120 {
            if dwell.update("a", time: Double(i)/30, released: false, neutral: false) != nil { hits += 1 }
        }
        XCTAssertEqual(hits, 1, "Missing evidence must not release a blocked key")
        _ = dwell.update(nil, time: 120.0/30, released: true, neutral: true)
        for i in 121..<166 {
            if dwell.update("a", time: Double(i)/30, released: false, neutral: false) != nil { hits += 1 }
        }
        XCTAssertEqual(hits, 2, "Verified geometry release permits deliberate repeat")
    }

    func testDwellInterrupted() {
        var d=Dwell()
        _=d.update("a",time:0); _=d.update("a",time:0.1)
        XCTAssertNil(d.update("a",time:2)); XCTAssertEqual(d.progress,0)
    }
    func testProbabilityRejectsBoundary() {
        let left=Region("a",0,0,0.45,1), right=Region("b",0.55,0,0.45,1)
        XCTAssertEqual(left.mass(Point(0.5,0.5),sigma:0.1),right.mass(Point(0.5,0.5),sigma:0.1),accuracy:1e-8)
        XCTAssertGreaterThan(left.mass(Point(0.2,0.5),sigma:0.03),0.99)
    }
    func testLocalDecoder() {
        let e=Lexicon.code("ciao").map{ group -> [Double] in var p=Array(repeating:0.001,count:8); p[group]=0.99; return p }
        XCTAssertEqual(Lexicon.suggestions(e,context:"").first,"ciao")
    }
    func testFilterCannotRemoveBias() {
        var f=AdaptiveFilter(); var p=Point(0,0)
        for i in 0..<100 { p=f.update(Point(0.62,0.5),time:Double(i)/30) }
        XCTAssertEqual(p.x,0.62,accuracy:1e-8)
    }
    func testDifferentialRidgeAndLexicon() {
        let fitTargets = [0.2, 0.5, 0.8].flatMap { y in [0.15, 0.5, 0.85].map { Point($0, y) } }
        let rows = fitTargets.map { p in
            ([1.0, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12, (p.x - 0.5) * 0.16, (p.y - 0.5) * 0.12, 0, 0, 0, 0, 0, 0], p)
        }
        var c = Calibration()
        XCTAssertTrue(c.fit(rows, featurePenalties: Calibration.defaultPenalties(featureCount: 11)))
        XCTAssertLessThan(c.predict([1.0, -0.04, 0.02, -0.04, 0.02, 0.03, -0.02, 0, 0, 0, 0])!.distance(Point(0.25, 0.6667)), 0.06)
        XCTAssertEqual(Set(Lexicon.words).count, Lexicon.words.count)
    }
    func testSystemOneDecisionModel() {
        let sys1 = SystemOneDecisionModel()
        let prefs = InteractionPreferences()
        let fast = sys1.decide(.init(bestMass: 0.92, margin: 0.85, sigma: 0.04, speed: 0.04), preferences: prefs)
        let slow = sys1.decide(.init(bestMass: 0.45, margin: 0.22, sigma: 0.12, speed: 1.40), preferences: prefs)
        XCTAssertTrue(fast.isFastPath)
        XCTAssertFalse(slow.isFastPath)
        XCTAssertLessThan(fast.dwellDuration, slow.dwellDuration)
    }
}
