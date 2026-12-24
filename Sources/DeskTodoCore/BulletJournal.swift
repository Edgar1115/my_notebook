import Foundation

// MARK: - Month

/// A calendar month (`yyyy-MM`) used by monthly logs and the Future Log.
public struct JournalMonth: Codable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    public init(date: LocalDate) {
        self.year = date.year
        self.month = date.month
    }

    public init(date: Date, calendar: Calendar = .weeklyPlan()) {
        let components = calendar.dateComponents([.year, .month], from: date)
        self.year = components.year ?? 1970
        self.month = components.month ?? 1
    }

    public init?(isoString: String) {
        let parts = isoString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]),
              (1...12).contains(month) else {
            return nil
        }
        self.year = year
        self.month = month
    }

    public var iso: String {
        String(format: "%04d-%02d", year, month)
    }

    public var title: String {
        "\(year)年\(month)月"
    }

    public var description: String { iso }

    public var isValid: Bool {
        year >= 1 && year <= 9999 && (1...12).contains(month)
    }

    public var firstDay: LocalDate {
        LocalDate(year: year, month: month, day: 1)
    }

    public func isValidDay(_ day: Int, calendar: Calendar = .weeklyPlan()) -> Bool {
        (1...dayCount(calendar: calendar)).contains(day)
    }

    public func dayCount(calendar: Calendar = .weeklyPlan()) -> Int {
        guard let range = calendar.range(of: .day, in: .month, for: firstDay.date(in: calendar)) else {
            return 30
        }
        return range.count
    }

    public func days(calendar: Calendar = .weeklyPlan()) -> [LocalDate] {
        (1...dayCount(calendar: calendar)).map {
            LocalDate(year: year, month: month, day: $0)
        }
    }

    public func adding(months: Int, calendar: Calendar = .weeklyPlan()) -> JournalMonth {
        guard let shifted = calendar.date(
            byAdding: .month,
            value: months,
            to: firstDay.date(in: calendar)
        ) else {
            return self
        }
        return JournalMonth(date: shifted, calendar: calendar)
    }

    public static func < (lhs: JournalMonth, rhs: JournalMonth) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}

// MARK: - Entry model

public enum JournalEntryKind: String, Codable, CaseIterable, Hashable {
    case task
    case event
    case note

    public var symbol: String {
        switch self {
        case .task: return "•"
        case .event: return "○"
        case .note: return "–"
        }
    }

    public var title: String {
        switch self {
        case .task: return "任务"
        case .event: return "事件"
        case .note: return "笔记"
        }
    }
}

public enum JournalEntryState: String, Codable, Hashable {
    case open
    case completed
    case cancelled
    case migrated
    case scheduled

    public var title: String {
        switch self {
        case .open: return "未完成"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .migrated: return "已迁移"
        case .scheduled: return "已计划"
        }
    }

    /// BuJo rapid-logging signifier shown after the entry symbol.
    public var signifier: String {
        switch self {
        case .open: return ""
        case .completed: return "×"
        case .cancelled: return "~"
        case .migrated: return ">"
        case .scheduled: return "<"
        }
    }
}

public enum JournalEntryLocation: Equatable, Hashable {
    case daily(LocalDate)
    case monthly(JournalMonth)
    case future(JournalMonth)
    case collection(UUID)

    public var day: LocalDate? {
        if case .daily(let date) = self { return date }
        return nil
    }

    public var month: JournalMonth? {
        switch self {
        case .daily(let date): return JournalMonth(date: date)
        case .monthly(let month), .future(let month): return month
        case .collection: return nil
        }
    }

    public var collectionId: UUID? {
        if case .collection(let id) = self { return id }
        return nil
    }

    public var isFuture: Bool {
        if case .future = self { return true }
        return false
    }
}

extension JournalEntryLocation: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, date, month, collectionId
    }

    private enum Kind: String, Codable {
        case daily, monthly, future, collection
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .daily:
            self = .daily(try container.decode(LocalDate.self, forKey: .date))
        case .monthly:
            self = .monthly(try container.decode(JournalMonth.self, forKey: .month))
        case .future:
            self = .future(try container.decode(JournalMonth.self, forKey: .month))
        case .collection:
            self = .collection(try container.decode(UUID.self, forKey: .collectionId))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .daily(let date):
            try container.encode(Kind.daily, forKey: .kind)
            try container.encode(date, forKey: .date)
        case .monthly(let month):
            try container.encode(Kind.monthly, forKey: .kind)
            try container.encode(month, forKey: .month)
        case .future(let month):
            try container.encode(Kind.future, forKey: .kind)
            try container.encode(month, forKey: .month)
        case .collection(let id):
            try container.encode(Kind.collection, forKey: .kind)
            try container.encode(id, forKey: .collectionId)
        }
    }
}

/// Read-only provenance carried by entries imported from the old todo and
/// weekly-plan data. The original record is kept verbatim as JSON so older
/// timer execution history, manual minutes, migration flags and exceptions
/// remain inspectable even though those old modules are no longer active.
public struct JournalLegacyDetail: Codable, Equatable {
    public var source: String
    public var summary: String
    public var rawJSON: String?

    public init(source: String, summary: String, rawJSON: String? = nil) {
        self.source = source
        self.summary = summary
        self.rawJSON = rawJSON
    }
}

public struct JournalEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public var kind: JournalEntryKind
    public var state: JournalEntryState
    public var text: String
    public var location: JournalEntryLocation
    /// Additional collections that reference this same entry. When
    /// `location` is `.collection(id)`, that owning collection is included in
    /// queries without storing it twice here.
    public var collectionIds: [UUID]
    /// Optional parent event for tasks. Events and notes never carry this.
    public var eventId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var migratedFromId: UUID?
    public var migratedToId: UUID?
    public var legacyDetail: JournalLegacyDetail?

    public init(
        id: UUID = UUID(),
        kind: JournalEntryKind,
        state: JournalEntryState = .open,
        text: String,
        location: JournalEntryLocation,
        collectionIds: [UUID] = [],
        eventId: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        migratedFromId: UUID? = nil,
        migratedToId: UUID? = nil,
        legacyDetail: JournalLegacyDetail? = nil
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.text = text
        self.location = location
        self.collectionIds = collectionIds
        self.eventId = kind == .task ? eventId : nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.migratedFromId = migratedFromId
        self.migratedToId = migratedToId
        self.legacyDetail = legacyDetail
    }

    public var isTask: Bool { kind == .task }
    public var isOpenTask: Bool { kind == .task && state == .open }
    public var isArchivedTaskState: Bool {
        kind == .task && (state == .migrated || state == .scheduled)
    }
}

// MARK: - Collections & reflections

public struct JournalCollection: Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var colorHex: String?
    public var isArchived: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String? = nil,
        isArchived: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

public struct JournalDailyReflection: Codable, Equatable {
    public var date: LocalDate
    public var text: String
    public var updatedAt: Date

    public init(date: LocalDate, text: String, updatedAt: Date = Date()) {
        self.date = date
        self.text = text
        self.updatedAt = updatedAt
    }
}

public struct JournalMonthlyReflection: Codable, Equatable {
    public var month: JournalMonth
    public var review: String
    public var nextFocus: String
    public var updatedAt: Date
    /// Set when weekly reviews from the old weekly-plan data were combined
    /// into this month's reflection. Editing keeps this provenance.
    public var legacyDetail: JournalLegacyDetail?

    public init(
        month: JournalMonth,
        review: String,
        nextFocus: String,
        updatedAt: Date = Date(),
        legacyDetail: JournalLegacyDetail? = nil
    ) {
        self.month = month
        self.review = review
        self.nextFocus = nextFocus
        self.updatedAt = updatedAt
        self.legacyDetail = legacyDetail
    }
}

public enum JournalSaveOutcome: Equatable {
    case saved
    case unchanged
    case failed(String)
}

// MARK: - Derived index

public enum JournalIndexTarget: Equatable, Hashable {
    case daily(LocalDate)
    case monthly(JournalMonth)
    case future(JournalMonth)
    case collection(UUID)

    public init(location: JournalEntryLocation) {
        switch location {
        case .daily(let date): self = .daily(date)
        case .monthly(let month): self = .monthly(month)
        case .future(let month): self = .future(month)
        case .collection(let id): self = .collection(id)
        }
    }
}

public struct JournalIndexItem: Equatable, Identifiable {
    public let id: String
    public let entryId: UUID?
    public let title: String
    public let detail: String
    public let month: JournalMonth
    public let timestamp: Date
    public let target: JournalIndexTarget
    public let isReflection: Bool
    public let searchText: String
}

// MARK: - Validation & normalization

public enum JournalValidation {
    /// Rapid-log entries and collection names are single-line text.
    public static func normalizeLine(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Reflections keep intentional line breaks while trimming outer space.
    public static func normalizeMultiline(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns nil when the collection name is valid.
    public static func collectionNameIssue(
        _ raw: String,
        excluding excludedID: UUID? = nil,
        in collections: [JournalCollection]
    ) -> String? {
        let name = normalizeLine(raw)
        if name.isEmpty { return "合集名称不能为空" }
        let key = name.lowercased()
        if collections.contains(where: {
            $0.id != excludedID && normalizeLine($0.name).lowercased() == key
        }) {
            return "合集名称重复"
        }
        return nil
    }

    /// Colors accept `#RRGGBB`; anything else is rejected as nil.
    public static func normalizedColorHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let value = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard value.count == 6, value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "#" + value
    }
}
