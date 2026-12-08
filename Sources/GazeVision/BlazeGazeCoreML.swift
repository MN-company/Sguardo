import Foundation
import CoreML

/// EXP-005: inference on upstream-normalized tensors only. Not a complete webcam tracker.
/// The caller must implement and validate the identical eye homography and pose reconstruction.
/// Use one instance on a dedicated serial worker; never call inference on the UI thread.
@available(macOS 15.0, *)
public final class BlazeGazeCoreML {
    public enum Failure: Error { case inputContract, outputContract, nonFinite }
    private let model: MLModel
    private let outputName: String
    private static let shapes = ["image": [1,128,512,3], "head_vector": [1,3], "face_origin_3d": [1,3]]
    public init(compiledModel: URL, computeUnits: MLComputeUnits = .all) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(contentsOf: compiledModel, configuration: configuration)
        let description = model.modelDescription
        guard Set(description.inputDescriptionsByName.keys) == Set(Self.shapes.keys) else { throw Failure.inputContract }
        for (name, shape) in Self.shapes {
            guard let c = description.inputDescriptionsByName[name]?.multiArrayConstraint,
                  c.shape.map({ $0.intValue }) == shape, c.dataType == .float32 else { throw Failure.inputContract }
        }
        guard description.outputDescriptionsByName.count == 1,
              let output = description.outputDescriptionsByName.first,
              let shape = output.value.multiArrayConstraint?.shape.map({ $0.intValue }),
              shape == [1,2] || shape == [2] else { throw Failure.outputContract }
        outputName = output.key
    }
    private func tensor(_ values: [Float], shape: [Int]) throws -> MLMultiArray {
        guard values.count == shape.reduce(1, *), values.allSatisfy(\.isFinite) else { throw Failure.inputContract }
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        // A newly allocated dense array must be row-major before direct copy.
        var expected = Array(repeating: 1, count: shape.count)
        for i in (0..<(shape.count-1)).reversed() { expected[i] = expected[i+1] * shape[i+1] }
        guard array.strides.map({ $0.intValue }) == expected else { throw Failure.inputContract }
        let destination = array.dataPointer.assumingMemoryBound(to: Float.self)
        values.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { destination.update(from: base, count: source.count) }
        }
        return array
    }
    public func predict(rgbEyePatch: [Float], headVector: [Float], faceOrigin3D: [Float]) throws -> (x: Double, y: Double) {
        guard rgbEyePatch.allSatisfy({ (0...1).contains($0) }) else { throw Failure.inputContract }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: tensor(rgbEyePatch, shape: [1,128,512,3])),
            "head_vector": MLFeatureValue(multiArray: tensor(headVector, shape: [1,3])),
            "face_origin_3d": MLFeatureValue(multiArray: tensor(faceOrigin3D, shape: [1,3]))
        ])
        let prediction = try model.prediction(from: input)
        guard let output = prediction.featureValue(for: outputName)?.multiArrayValue, output.count == 2 else { throw Failure.outputContract }
        let x = output[0].doubleValue, y = output[1].doubleValue
        guard x.isFinite, y.isFinite else { throw Failure.nonFinite }
        return (x + 0.5, y + 0.5)
    }
}
