import CoreML
import Foundation

guard CommandLine.arguments.count == 3 else {
    print("Usage: swift CompareCoreML.swift PUBLISHED.mlmodelc LOCAL.mlpackage")
    exit(2)
}
let config = MLModelConfiguration()
config.computeUnits = .cpuOnly
let published = try MLModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), configuration: config)
let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: CommandLine.arguments[2]))
let local = try MLModel(contentsOf: compiled, configuration: config)
let descriptions = published.modelDescription.inputDescriptionsByName
guard Set(descriptions.keys) == Set(local.modelDescription.inputDescriptionsByName.keys),
      let output = published.modelDescription.outputDescriptionsByName.keys.first,
      local.modelDescription.outputDescriptionsByName.keys.contains(output)
else { fatalError("Different input/output signatures") }
let names = descriptions.keys.sorted()
for name in names {
    guard let a = descriptions[name]?.multiArrayConstraint, let b = local.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint,
          a.shape == b.shape, a.dataType == b.dataType else { fatalError("Different input shape or dtype: \(name)") }
    print("\(name): \(a.shape)")
}
var maxAbsolute = 0.0
for sample in 0..<32 {
    var values: [String: MLFeatureValue] = [:]
    for (number, name) in names.enumerated() {
        let c = descriptions[name]!.multiArrayConstraint!
        let array = try MLMultiArray(shape: c.shape, dataType: c.dataType)
        for i in 0..<array.count { array[i] = NSNumber(value: Float((i * 13 + sample * 17 + number * 11) % 257) / 256) }
        values[name] = MLFeatureValue(multiArray: array)
    }
    let input = try MLDictionaryFeatureProvider(dictionary: values)
    let a = try published.prediction(from: input).featureValue(for: output)!.multiArrayValue!
    let b = try local.prediction(from: input).featureValue(for: output)!.multiArrayValue!
    guard a.count == b.count else { fatalError("Different output shape") }
    for index in 0..<a.count {
        let difference = abs(a[index].doubleValue - b[index].doubleValue)
        guard difference.isFinite else { fatalError("Non-finite model output") }
        maxAbsolute = max(maxAbsolute, difference)
    }
}
print(String(format: "32 synthetic inputs; maximum output difference %.8f", maxAbsolute))
