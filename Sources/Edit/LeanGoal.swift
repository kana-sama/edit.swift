import Foundation

/// Lean's tagged code carries subexpression references alongside the displayed text.
private struct LeanGoalCode: Decodable {
    let text: String
    private enum Key: String, CodingKey { case text, append, tag }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        if let literal = try values.decodeIfPresent(String.self, forKey: .text) {
            text = literal
        } else if let children = try values.decodeIfPresent([Self].self, forKey: .append) {
            text = children.map(\.text).joined()
        } else {
            var pair = try values.nestedUnkeyedContainer(forKey: .tag)
            _ = try pair.superDecoder()
            text = try pair.decode(Self.self).text
        }
    }
}

struct LeanHypothesis: Decodable, Equatable, Sendable {
    let names: [String]
    let type: String
    let value: String?
    let isType: Bool
    let isInstance: Bool

    private enum Key: String, CodingKey { case names, type, val, isType, isInstance }

    init(names: [String], type: String, value: String? = nil, isType: Bool = false, isInstance: Bool = false) {
        self.names = names
        self.type = type
        self.value = value
        self.isType = isType
        self.isInstance = isInstance
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        try self.init(names: values.decode([String].self, forKey: .names),
                      type: values.decode(LeanGoalCode.self, forKey: .type).text,
                      value: values.decodeIfPresent(LeanGoalCode.self, forKey: .val)?.text,
                      isType: values.decodeIfPresent(Bool.self, forKey: .isType) ?? false,
                      isInstance: values.decodeIfPresent(Bool.self, forKey: .isInstance) ?? false)
    }
}

struct LeanGoal: Decodable, Equatable, Sendable {
    let name: String?
    let hypotheses: [LeanHypothesis]
    let target: String
    let prefix: String

    private enum Key: String, CodingKey { case userName, hyps, type, goalPrefix }

    init(name: String? = nil, hypotheses: [LeanHypothesis] = [], target: String, prefix: String = "⊢ ") {
        self.name = name
        self.hypotheses = hypotheses
        self.target = target
        self.prefix = prefix
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        try self.init(name: values.decodeIfPresent(String.self, forKey: .userName),
                      hypotheses: values.decode([LeanHypothesis].self, forKey: .hyps),
                      target: values.decode(LeanGoalCode.self, forKey: .type).text,
                      prefix: values.decodeIfPresent(String.self, forKey: .goalPrefix) ?? "⊢ ")
    }
}

struct LeanGoalDisplaySettings: Codable, Equatable {
    var targetFirst = false
    var hideTypes = false
    var hideInstances = false
    var hideInaccessible = false
    var hideLetValues = false
    var hideGoalNames = false
    var emphasizeFirstGoal = false

    func hypotheses(of goal: LeanGoal) -> [String] {
        var lines = goal.hypotheses.compactMap { hypothesis -> String? in
            if (hideTypes && hypothesis.isType) || (hideInstances && hypothesis.isInstance) { return nil }
            let visible = hypothesis.names.filter { !hideInaccessible || !$0.contains("✝") }
            guard !visible.isEmpty else { return nil }
            let names = visible.filter { !$0.contains("[anonymous]") }.joined(separator: " ")
            var line = (names.isEmpty ? "" : names + " ") + ": " + hypothesis.type
            if !hideLetValues, let value = hypothesis.value { line += " := " + value }
            return line
        }
        if targetFirst { lines.reverse() }
        return lines
    }
}

@MainActor
final class LeanGoalPreferences {
    private static let key = "LeanInfoviewGoalDisplay"
    private let defaults: UserDefaults?
    var saved: LeanGoalDisplaySettings {
        didSet {
            if let data = try? JSONEncoder().encode(saved) { defaults?.set(data, forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        saved = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(LeanGoalDisplaySettings.self, from: $0) }
            ?? LeanGoalDisplaySettings()
    }
}
