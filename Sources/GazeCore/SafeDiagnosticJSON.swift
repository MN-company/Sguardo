import Foundation

/// JSONSerialization can raise an Objective-C exception for invalid numbers or objects on
/// Darwin. Swift try? cannot catch that exception. Build a JSON-only value tree first.
public enum SafeDiagnosticJSON {
    public static func encode(_ payload: [String: Any]) -> Data? {
        var invalid = 0
        var clean = payload.mapValues { sanitize($0, depth: 0, invalid: &invalid) }
        if invalid > 0 { clean["invalid_json_values"] = invalid }
        guard JSONSerialization.isValidJSONObject(clean) else { return nil }
        return try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys])
    }

    private static func sanitize(_ value: Any, depth: Int, invalid: inout Int) -> Any {
        guard depth < 32 else { invalid += 1; return NSNull() }
        if value is NSNull { return NSNull() }
        if let n = value as? NSNumber {
            guard n.doubleValue.isFinite else { invalid += 1; return NSNull() }
            return n
        }
        if let s = value as? String { return s }
        if let array = value as? [Any] {
            return array.map { sanitize($0, depth: depth + 1, invalid: &invalid) }
        }
        if let dict = value as? [String: Any] {
            return dict.mapValues { sanitize($0, depth: depth + 1, invalid: &invalid) }
        }
        invalid += 1
        return NSNull()
    }
}
