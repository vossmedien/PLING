import Foundation

/// Checks tool arguments against the input schemas the installed helper reports (build 1812, fixture
/// `Scripts/cockpit-lab/cockpit-tools.schema.json`). It covers exactly the keywords those schemas use:
/// type, required, additionalProperties, format uuid, minLength/maxLength, pattern, enum, const,
/// minimum/maximum, oneOf and allOf with if/then. The Python fake uses the same fixture.
enum SchemaCheck {
    static let fixture: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Scripts/cockpit-lab/cockpit-tools.schema.json")

    nonisolated(unsafe) static let schemas: [String: [String: Any]] = {
        guard let data = try? Data(contentsOf: fixture),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tools = object["tools"] as? [String: [String: Any]] else { return [:] }
        return tools
    }()

    /// Every violation, empty when the call is valid. An unknown tool is a violation too.
    static func violations(_ tool: String, _ arguments: [String: Any]) -> [String] {
        guard let schema = schemas[tool] else { return ["unbekanntes Werkzeug \(tool)"] }
        return check(schema, arguments)
    }

    private static func check(_ schema: [String: Any], _ object: [String: Any]) -> [String] {
        var out: [String] = []
        let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
        for key in schema["required"] as? [String] ?? [] where object[key] == nil { out.append("fehlt: \(key)") }
        if schema["additionalProperties"] as? Bool == false {
            for key in object.keys where properties[key] == nil { out.append("nicht erlaubt: \(key)") }
        }
        for (key, value) in object {
            guard let property = properties[key] else { continue }
            out += checkValue(property, value, key)
        }
        if let options = schema["oneOf"] as? [[String: Any]] {
            let matching = options.filter { check($0, object).isEmpty }.count
            if matching != 1 { out.append("oneOf trifft \(matching)-mal") }
        }
        for rule in schema["allOf"] as? [[String: Any]] ?? [] {
            if let condition = rule["if"] as? [String: Any], let then = rule["then"] as? [String: Any],
               matches(condition, object) {
                out += check(then, object)
            }
        }
        return out
    }

    private static func matches(_ condition: [String: Any], _ object: [String: Any]) -> Bool {
        for key in condition["required"] as? [String] ?? [] where object[key] == nil { return false }
        for (key, rule) in condition["properties"] as? [String: [String: Any]] ?? [:] {
            guard let value = object[key] else { continue }
            if !checkValue(rule, value, key).isEmpty { return false }
        }
        return true
    }

    private static func checkValue(_ rule: [String: Any], _ value: Any, _ key: String) -> [String] {
        var out: [String] = []
        switch rule["type"] as? String {
        case "string":
            guard let text = value as? String else { return ["\(key) ist kein String"] }
            if rule["format"] as? String == "uuid", UUID(uuidString: text) == nil { out.append("\(key) keine UUID") }
            if let min = rule["minLength"] as? Int, text.count < min { out.append("\(key) zu kurz") }
            if let max = rule["maxLength"] as? Int, text.count > max { out.append("\(key) zu lang") }
            if let pattern = rule["pattern"] as? String, text.range(of: pattern, options: .regularExpression) == nil {
                out.append("\(key) passt nicht zu \(pattern)")
            }
        case "integer":
            guard let number = value as? Int, !(value is Bool) else { return ["\(key) ist keine Ganzzahl"] }
            if let min = rule["minimum"] as? Int, number < min { out.append("\(key) zu klein") }
            if let max = rule["maximum"] as? Int, number > max { out.append("\(key) zu groß") }
        case "boolean":
            if !(value is Bool) { out.append("\(key) ist kein Bool") }
        case "array":
            if !(value is [Any]) { out.append("\(key) ist kein Array") }
        default:
            break
        }
        if let options = rule["enum"] as? [String], !options.contains(value as? String ?? "") {
            out.append("\(key) nicht in \(options)")
        }
        if let constant = rule["const"] as? String, value as? String != constant { out.append("\(key) ≠ \(constant)") }
        return out
    }
}
