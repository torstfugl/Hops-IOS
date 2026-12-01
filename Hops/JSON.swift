import Foundation

/// Forgiving access into InnerTube's deeply nested JSON: a missing step gives an empty
/// value instead of a crash, the way serde_json's `Value` does in the desktop app.
struct JSON {
    let value: Any?
    init(_ value: Any?) { self.value = value }

    init?(data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        self.value = obj
    }

    // JSONSerialization hands out NSDictionary and NSArray. They are read as they are: a cast
    // to `[String: Any]` has to check (and copy) every key of the object, at every step of
    // every path, which over a large InnerTube response adds up. NSDictionary and NSArray
    // are immutable here, so reading them from any thread is safe.

    subscript(_ key: String) -> JSON {
        guard let d = value as? NSDictionary else { return JSON(nil) }
        return JSON(d.object(forKey: key))
    }
    subscript(_ index: Int) -> JSON {
        guard let a = value as? NSArray, index >= 0, index < a.count else { return JSON(nil) }
        return JSON(a.object(at: index))
    }

    var string: String? { value as? String }
    var array: [JSON] {
        guard let a = value as? NSArray else { return [] }
        var out = [JSON]()
        out.reserveCapacity(a.count)
        for element in a { out.append(JSON(element)) }
        return out
    }
    var double: Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }
    var bool: Bool? { value as? Bool }
    var exists: Bool { value != nil && !(value is NSNull) }

    /// Whether any string anywhere inside (object values, array elements, nested at any
    /// depth) contains `needle`: the desktop's `value.to_string().contains(...)`.
    func containsString(_ needle: String) -> Bool {
        if let s = value as? String { return s.contains(needle) }
        if let d = value as? NSDictionary {
            for element in d.allValues {
                if JSON(element).containsString(needle) { return true }
            }
            return false
        }
        if let a = value as? NSArray {
            for element in a {
                if JSON(element).containsString(needle) { return true }
            }
        }
        return false
    }

    /// The joined `runs` of a text object.
    var text: String { self["runs"].array.compactMap { $0["text"].string }.joined() }
    var runs: [String] { self["runs"].array.compactMap { $0["text"].string } }
}

func parseDuration(_ s: String) -> Double? {
    let parts = s.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard !parts.isEmpty, !parts.contains(where: { $0 == nil }) else { return nil }
    return parts.reduce(0.0) { $0 * 60 + ($1 ?? 0) }
}

func looksLikeDuration(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    return t.contains(":") && parseDuration(t) != nil
}

func between(_ s: String, _ start: String, _ end: String) -> String? {
    guard let a = s.range(of: start) else { return nil }
    let rest = s[a.upperBound...]
    guard let b = rest.range(of: end) else { return nil }
    return String(rest[..<b.lowerBound])
}
