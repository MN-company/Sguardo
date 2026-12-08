import Foundation
import CoreML
import GazeVision

// Private pipe protocol: 196608 image floats, 3 head floats, 3 origin floats,
// 2 reference output floats (center-origin), all little-endian Float32.
// No frame or tensor is written to disk. Only aggregate parity/timing on stdout.
enum CheckFailure: Error { case arguments, incomplete, tooMany, parity, noSamples }
let imageCount = 128 * 512 * 3
let valueCount = imageCount + 8
let recordBytes = valueCount * 4

func readRecord() throws -> [Float]? {
    var data = Data()
    while data.count < recordBytes {
        guard let next = try FileHandle.standardInput.read(upToCount: recordBytes - data.count),
              !next.isEmpty else {
            if data.isEmpty { return nil }
            throw CheckFailure.incomplete
        }
        data.append(next)
    }
    return data.withUnsafeBytes { bytes in
        (0..<valueCount).map { index in
            Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
        }
    }
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let a = values.sorted()
    let index = min(a.count-1, max(0, Int((Double(a.count-1)*p).rounded())))
    return a[index]
}

@available(macOS 15.0, *)
func run() throws {
    guard CommandLine.arguments.count == 2 else { throw CheckFailure.arguments }
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let needsCompile = source.pathExtension != "mlmodelc"
    let compiled = needsCompile ? try MLModel.compileModel(at: source) : source
    defer { if needsCompile { try? FileManager.default.removeItem(at: compiled) } }
    let cpu = try BlazeGazeCoreML(compiledModel: compiled, computeUnits: .cpuOnly)
    let all = try BlazeGazeCoreML(compiledModel: compiled, computeUnits: .all)
    var cpuTimes: [Double] = [], allTimes: [Double] = []
    var maximumCPU = 0.0, maximumAll = 0.0
    var samples = 0
    while let values = try readRecord() {
        guard samples < 32 else { throw CheckFailure.tooMany }
        let image = Array(values[0..<imageCount])
        let head = Array(values[imageCount..<(imageCount+3)])
        let origin = Array(values[(imageCount+3)..<(imageCount+6)])
        let expected = (Double(values[imageCount+6])+0.5, Double(values[imageCount+7])+0.5)
        guard expected.0.isFinite, expected.1.isFinite else { throw CheckFailure.parity }
        var start = ProcessInfo.processInfo.systemUptime
        let a = try cpu.predict(rgbEyePatch: image, headVector: head, faceOrigin3D: origin)
        cpuTimes.append((ProcessInfo.processInfo.systemUptime-start)*1000)
        start = ProcessInfo.processInfo.systemUptime
        let b = try all.predict(rgbEyePatch: image, headVector: head, faceOrigin3D: origin)
        allTimes.append((ProcessInfo.processInfo.systemUptime-start)*1000)
        maximumCPU = max(maximumCPU, abs(a.x-expected.0), abs(a.y-expected.1))
        maximumAll = max(maximumAll, abs(b.x-expected.0), abs(b.y-expected.1))
        guard maximumCPU <= 0.001, maximumAll <= 0.001 else { throw CheckFailure.parity }
        samples += 1
    }
    guard samples >= 2 else { throw CheckFailure.noSamples }
    func timings(_ values: [Double]) -> [String: Double] {
        let warm = Array(values.dropFirst())
        return ["cold_ms": values[0], "p50_ms": percentile(warm,0.5),
                "p95_ms": percentile(warm,0.95), "p99_ms": percentile(warm,0.99)]
    }
    let result: [String: Any] = [
        "samples": samples, "max_cpu_abs_error": maximumCPU, "max_all_abs_error": maximumAll,
        "cpu": timings(cpuTimes), "all": timings(allTimes),
        "note": "Same real upstream-normalized tensors; native wrapper includes tensor allocation. Compute placement and camera preprocessing not measured."
    ]
    let output = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    print(String(decoding: output, as: UTF8.self))
}
do {
    if #available(macOS 15.0, *) { try run() }
    else { throw CheckFailure.arguments }
} catch {
    FileHandle.standardError.write(Data("Native Core ML parity failed: \(error)\n".utf8))
    exit(2)
}
