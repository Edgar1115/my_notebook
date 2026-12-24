import Foundation

public struct RapidLogInput: Equatable {
    public let kind: JournalEntryKind
    public let text: String

    public init(kind: JournalEntryKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Parses rapid-logging prefixes (`•` task, `○` event, `–` note) as well as
/// common keyboard-friendly forms. An explicit type chosen in the UI is used
/// when the input has no prefix.
public enum RapidLogParser {
    private struct Prefix {
        let token: String
        let kind: JournalEntryKind
        let requiresWhitespace: Bool
    }

    // Longest tokens first so "- [ ] " wins over "-".
    private static let prefixes: [Prefix] = [
        Prefix(token: "- [ ] ", kind: .task, requiresWhitespace: false),
        Prefix(token: "•", kind: .task, requiresWhitespace: false),
        Prefix(token: "·", kind: .task, requiresWhitespace: false),
        Prefix(token: "* ", kind: .task, requiresWhitespace: false),
        Prefix(token: "○", kind: .event, requiresWhitespace: false),
        Prefix(token: "◯", kind: .event, requiresWhitespace: false),
        Prefix(token: "o ", kind: .event, requiresWhitespace: false),
        Prefix(token: "O ", kind: .event, requiresWhitespace: false),
        Prefix(token: "–", kind: .note, requiresWhitespace: false),
        Prefix(token: "—", kind: .note, requiresWhitespace: false),
        Prefix(token: "- ", kind: .note, requiresWhitespace: false),
        Prefix(token: "任务：", kind: .task, requiresWhitespace: false),
        Prefix(token: "任务:", kind: .task, requiresWhitespace: false),
        Prefix(token: "事件：", kind: .event, requiresWhitespace: false),
        Prefix(token: "事件:", kind: .event, requiresWhitespace: false),
        Prefix(token: "笔记：", kind: .note, requiresWhitespace: false),
        Prefix(token: "笔记:", kind: .note, requiresWhitespace: false)
    ]

    public static func parse(
        _ raw: String,
        defaultKind: JournalEntryKind = .task
    ) -> RapidLogInput? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for prefix in prefixes where trimmed.hasPrefix(prefix.token) {
            let rest = String(trimmed.dropFirst(prefix.token.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rest.isEmpty else { return nil }
            let text = JournalValidation.normalizeLine(rest)
            guard !text.isEmpty else { return nil }
            return RapidLogInput(kind: prefix.kind, text: text)
        }
        // Support a lone leading glyph without a space ("•买牛奶").
        if let first = trimmed.first, let kind = glyphKind(first) {
            let rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rest.isEmpty else { return nil }
            let text = JournalValidation.normalizeLine(rest)
            guard !text.isEmpty else { return nil }
            return RapidLogInput(kind: kind, text: text)
        }
        let text = JournalValidation.normalizeLine(trimmed)
        guard !text.isEmpty else { return nil }
        return RapidLogInput(kind: defaultKind, text: text)
    }

    private static func glyphKind(_ character: Character) -> JournalEntryKind? {
        switch character {
        case "•", "*": return .task
        case "○", "◯": return .event
        case "–", "—": return .note
        default: return nil
        }
    }
}
