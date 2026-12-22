import Foundation

// MARK: - Calendar helpers

public extension Calendar {
    /// Gregorian calendar anchored in the given time zone (the system's local
    /// zone by default) with Monday as the first day of the week.
    static func weeklyPlan(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }
}

/// A calendar day without a time component or time zone. Stored in JSON as
/// `yyyy-MM-dd`, so weekly records never shift when the clock or zone changes.
public struct LocalDate: Codable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, calendar: Calendar = .weeklyPlan()) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = components.year ?? 1970
        self.month = components.month ?? 1
        self.day = components.day ?? 1
    }

    public init?(isoString: String) {
        let parts = isoString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        let candidate = LocalDate(year: year, month: month, day: day)
        guard candidate.isValid else { return nil }
        self = candidate
    }

    public var iso: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { iso }

    public var isValid: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        guard let date = calendar.date(from: components) else { return false }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTrip.year == year && roundTrip.month == month && roundTrip.day == day
    }

    /// Noon on this day in the given calendar; avoids midnight DST gaps.
    public func date(in calendar: Calendar = .weeklyPlan()) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    public func adding(days: Int, calendar: Calendar = .weeklyPlan()) -> LocalDate {
        let base = date(in: calendar)
        guard let shifted = calendar.date(byAdding: .day, value: days, to: base) else {
            return self
        }
        return LocalDate(date: shifted, calendar: calendar)
    }

    public func weekday(calendar: Calendar = .weeklyPlan()) -> Weekday {
        let value = calendar.component(.weekday, from: date(in: calendar))
        return Weekday(calendarWeekday: value) ?? .monday
    }

    /// Monday of the week containing this date.
    public static func weekStart(for date: LocalDate, calendar: Calendar = .weeklyPlan()) -> LocalDate {
        let offset = date.weekday(calendar: calendar).rawValue - 1
        return date.adding(days: -offset, calendar: calendar)
    }

    public static func today(now: Date = Date(), calendar: Calendar = .weeklyPlan()) -> LocalDate {
        LocalDate(date: now, calendar: calendar)
    }

    public var monthDayText: String { "\(month)月\(day)日" }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = LocalDate(isoString: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid local date: \(raw)"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }
}

// MARK: - Weekday

/// ISO weekday: Monday = 1 … Sunday = 7.
public enum Weekday: Int, Codable, CaseIterable, Hashable, Comparable, Identifiable {
    case monday = 1
    case tuesday = 2
    case wednesday = 3
    case thursday = 4
    case friday = 5
    case saturday = 6
    case sunday = 7

    public var id: Int { rawValue }

    public init?(calendarWeekday: Int) {
        guard (1...7).contains(calendarWeekday) else { return nil }
        // Foundation: Sunday = 1, Monday = 2 … Saturday = 7.
        self.init(rawValue: ((calendarWeekday + 5) % 7) + 1)
    }

    public var shortName: String {
        switch self {
        case .monday: return "一"
        case .tuesday: return "二"
        case .wednesday: return "三"
        case .thursday: return "四"
        case .friday: return "五"
        case .saturday: return "六"
        case .sunday: return "日"
        }
    }

    public var chineseName: String { "周\(shortName)" }

    public static func < (lhs: Weekday, rhs: Weekday) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// "每天", "工作日", "周一、三、五" …
    public static func summary(_ days: [Weekday]) -> String {
        let sorted = Array(Set(days)).sorted()
        guard !sorted.isEmpty else { return "未选择" }
        if sorted.count == 7 { return "每天" }
        if sorted == [.monday, .tuesday, .wednesday, .thursday, .friday] { return "工作日" }
        let rest = sorted.dropFirst().map(\.shortName).joined(separator: "、")
        return "周\(sorted[0].shortName)\(rest.isEmpty ? "" : "、\(rest)")"
    }
}

// MARK: - Formatting helpers

public enum PlanTime {
    /// "HH:mm" for a minute-of-day. 1440 renders as "24:00".
    public static func format(minute: Int) -> String {
        let clamped = max(0, minute)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    /// Accepts "9:00", "09:00" and full-width colon. Returns minutes from midnight.
    public static func parse(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute),
              parts[0].count <= 2, parts[1].count == 2 else {
            return nil
        }
        return hour * 60 + minute
    }

    /// "09:00–11:00", or "23:30–次日00:30" when the task crosses midnight.
    public static func range(startMinute: Int, durationMinutes: Int) -> String {
        let start = format(minute: startMinute)
        let endMinute = startMinute + max(0, durationMinutes)
        if endMinute > 1440 {
            return "\(start)–次日\(format(minute: endMinute - 1440))"
        }
        return "\(start)–\(format(minute: endMinute))"
    }

    /// Fixed clock time when present, otherwise the free-form label ("睡前"),
    /// falling back to "随时".
    public static func display(startMinute: Int?, timeLabel: String?) -> String {
        if let startMinute { return format(minute: startMinute) }
        let label = (timeLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "随时" : label
    }

    public static func rangeOrLabel(startMinute: Int?, timeLabel: String?, durationMinutes: Int) -> String {
        if let startMinute {
            return range(startMinute: startMinute, durationMinutes: durationMinutes)
        }
        return display(startMinute: nil, timeLabel: timeLabel)
    }
}

public enum PlanDuration {
    /// Compact Chinese duration: "25 分钟", "2 小时", "1 小时 30 分钟".
    public static func text(_ minutes: Int) -> String {
        let value = max(0, minutes)
        if value < 60 { return "\(value) 分钟" }
        let hours = value / 60
        let rest = value % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
    }
}

public enum WeekFormat {
    /// Short range for the cards: "2026.12.21 – 12.27" or
    /// "2026.12.28 – 2027.1.3" across a year boundary.
    public static func compactRange(weekStart: LocalDate) -> String {
        let end = weekStart.adding(days: 6)
        if weekStart.year == end.year {
            return "\(weekStart.year).\(weekStart.month).\(weekStart.day) – \(end.month).\(end.day)"
        }
        return "\(weekStart.year).\(weekStart.month).\(weekStart.day) – \(end.year).\(end.month).\(end.day)"
    }

    /// Full range: "2026年12月21日 – 12月27日".
    public static func longRange(weekStart: LocalDate) -> String {
        let end = weekStart.adding(days: 6)
        if weekStart.year == end.year {
            return "\(weekStart.year)年\(weekStart.month)月\(weekStart.day)日 – \(end.month)月\(end.day)日"
        }
        return "\(weekStart.year)年\(weekStart.month)月\(weekStart.day)日 – \(end.year)年\(end.month)月\(end.day)日"
    }
}

public enum ColorHex {
    /// Normalizes "abc" / "#aabbcc" to "#AABBCC"; nil for anything else.
    public static func normalize(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "#" + value
    }
}

// MARK: - Categories

public struct TaskCategory: Codable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var colorHex: String

    public init(id: UUID = UUID(), name: String, colorHex: String) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }

    private static func fixedID(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", suffix))!
    }

    public static let jobSearchID = fixedID(1)
    public static let researchID = fixedID(2)
    public static let languageID = fixedID(3)
    public static let readingID = fixedID(4)
    public static let handwritingID = fixedID(5)
    public static let fitnessID = fixedID(6)
    public static let otherID = fixedID(7)

    /// Neutral starter categories. Users can rename, recolor, or add more.
    public static let defaultCategories: [TaskCategory] = [
        TaskCategory(id: jobSearchID, name: "求职", colorHex: "#1F44E6"),
        TaskCategory(id: researchID, name: "科研", colorHex: "#6D4AE6"),
        TaskCategory(id: languageID, name: "语言学习", colorHex: "#0F8B8D"),
        TaskCategory(id: readingID, name: "阅读", colorHex: "#B4690E"),
        TaskCategory(id: handwritingID, name: "练字", colorHex: "#C2553F"),
        TaskCategory(id: fitnessID, name: "健身", colorHex: "#2F8F5B"),
        TaskCategory(id: otherID, name: "其他", colorHex: "#6B7280")
    ]

    /// Colors used when an import omits a category color.
    public static let fallbackColors: [String] = [
        "#1F44E6", "#6D4AE6", "#0F8B8D", "#B4690E", "#C2553F", "#2F8F5B",
        "#6B7280", "#B23A6B", "#3A7D44", "#8A5A2B"
    ]
}

// MARK: - Templates & occurrences

/// A recurring rule. Occurrences generated from it are snapshots, so editing
/// or deleting a template never rewrites archived weeks.
public struct WeeklyTaskTemplate: Codable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var categoryId: UUID
    public var weekdays: [Weekday]
    public var startMinute: Int?
    public var timeLabel: String?
    public var durationMinutes: Int
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        categoryId: UUID,
        weekdays: [Weekday],
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.categoryId = categoryId
        self.weekdays = weekdays
        self.startMinute = startMinute
        self.timeLabel = timeLabel
        self.durationMinutes = durationMinutes
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// One planned task on one calendar day. Recurring occurrences keep the
/// `templateId` they came from, including when only one occurrence is edited;
/// per-week exception records decide whether that date follows the template.
public struct WeeklyTaskOccurrence: Codable, Equatable, Identifiable {
    public let id: UUID
    public var date: LocalDate
    public var title: String
    public var categoryId: UUID
    public var startMinute: Int?
    public var timeLabel: String?
    public var durationMinutes: Int
    public var templateId: UUID?
    public var isDone: Bool
    public var completedAt: Date?
    /// Actual time the user spent, recorded separately from the plan. Marking
    /// a task done never fills this in automatically.
    public var actualMinutes: Int?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        date: LocalDate,
        title: String,
        categoryId: UUID,
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int,
        templateId: UUID? = nil,
        isDone: Bool = false,
        completedAt: Date? = nil,
        actualMinutes: Int? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.categoryId = categoryId
        self.startMinute = startMinute
        self.timeLabel = timeLabel
        self.durationMinutes = durationMinutes
        self.templateId = templateId
        self.isDone = isDone
        self.completedAt = completedAt
        self.actualMinutes = actualMinutes
        self.createdAt = createdAt
    }

    public var isRecurring: Bool { templateId != nil }

    /// Sort key for planned time: fixed clock times first (earliest first),
    /// then tasks without a fixed start time.
    public var timeSortKey: Int { startMinute ?? Int.max }
}

/// A per-week exception that keeps a recurring template from overwriting or
/// regenerating a date the user changed or deleted on their own.
public struct WeeklyTaskException: Codable, Equatable {
    public enum Kind: String, Codable {
        case modified
        case deleted
    }

    public var templateId: UUID
    public var date: LocalDate
    public var kind: Kind

    public init(templateId: UUID, date: LocalDate, kind: Kind) {
        self.templateId = templateId
        self.date = date
        self.kind = kind
    }
}

public struct WeeklyReview: Codable, Equatable {
    public var review: String
    public var nextWeekGoals: String
    public var updatedAt: Date

    public init(review: String, nextWeekGoals: String, updatedAt: Date = Date()) {
        self.review = review
        self.nextWeekGoals = nextWeekGoals
        self.updatedAt = updatedAt
    }
}

public struct WeeklyPlanWeek: Codable, Equatable {
    public var weekStart: LocalDate
    public var generatedAt: Date
    public var occurrences: [WeeklyTaskOccurrence]
    public var review: WeeklyReview?
    /// Dates explicitly detached from their template by a single edit or a
    /// single deletion. Older files without this key simply decode as empty.
    public var exceptions: [WeeklyTaskException]

    public init(
        weekStart: LocalDate,
        generatedAt: Date = Date(),
        occurrences: [WeeklyTaskOccurrence] = [],
        review: WeeklyReview? = nil,
        exceptions: [WeeklyTaskException] = []
    ) {
        self.weekStart = weekStart
        self.generatedAt = generatedAt
        self.occurrences = occurrences
        self.review = review
        self.exceptions = exceptions
    }

    private enum CodingKeys: String, CodingKey {
        case weekStart, generatedAt, occurrences, review, exceptions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try container.decode(LocalDate.self, forKey: .weekStart)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        occurrences = try container.decodeIfPresent([WeeklyTaskOccurrence].self, forKey: .occurrences) ?? []
        review = try container.decodeIfPresent(WeeklyReview.self, forKey: .review)
        exceptions = try container.decodeIfPresent([WeeklyTaskException].self, forKey: .exceptions) ?? []
    }
}

// MARK: - Statistics

public struct CategoryDuration: Equatable, Identifiable {
    public let categoryId: UUID
    public let plannedMinutes: Int
    public let completedPlannedMinutes: Int
    public let actualMinutes: Int
    public let actualRecordedCount: Int

    public var id: UUID { categoryId }

    public var hasAnyValue: Bool {
        plannedMinutes > 0 || actualRecordedCount > 0
    }
}

public struct DayStats: Equatable {
    public let date: LocalDate
    public let totalCount: Int
    public let completedCount: Int
    /// Sum of estimated durations of every planned task that day.
    public let plannedMinutes: Int
    /// Estimated durations of the tasks that were checked off — still planned
    /// time, not actual study time.
    public let completedPlannedMinutes: Int
    /// Sum of user-recorded actual minutes (never derived from check marks).
    public let actualMinutes: Int
    public let actualRecordedCount: Int

    public var completionRate: Double {
        totalCount == 0 ? 0 : Double(completedCount) / Double(totalCount)
    }

    public init(
        date: LocalDate,
        totalCount: Int = 0,
        completedCount: Int = 0,
        plannedMinutes: Int = 0,
        completedPlannedMinutes: Int = 0,
        actualMinutes: Int = 0,
        actualRecordedCount: Int = 0
    ) {
        self.date = date
        self.totalCount = totalCount
        self.completedCount = completedCount
        self.plannedMinutes = plannedMinutes
        self.completedPlannedMinutes = completedPlannedMinutes
        self.actualMinutes = actualMinutes
        self.actualRecordedCount = actualRecordedCount
    }
}

public struct WeekStats: Equatable {
    public let weekStart: LocalDate
    public let days: [DayStats]
    public let totalCount: Int
    public let completedCount: Int
    public let plannedMinutes: Int
    public let completedPlannedMinutes: Int
    public let actualMinutes: Int
    public let actualRecordedCount: Int
    public let categoryDurations: [CategoryDuration]

    public var completionRate: Double {
        totalCount == 0 ? 0 : Double(completedCount) / Double(totalCount)
    }

    public func dayStats(on date: LocalDate) -> DayStats {
        days.first(where: { $0.date == date })
            ?? DayStats(date: date)
    }
}

// MARK: - Normalization

public enum WeeklyPlanValidation {
    public static func title(_ raw: String) -> String {
        TodoStore.normalizeTitle(raw)
    }

    public static func categoryName(_ raw: String) -> String {
        TodoStore.normalizeTitle(raw)
    }

    public static func normalizedTimeLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = TodoStore.normalizeTitle(raw)
        return value.isEmpty ? nil : value
    }

    public static func validStartMinute(_ value: Int?) -> Bool {
        guard let value else { return true }
        return (0..<1440).contains(value)
    }

    public static func validDuration(_ value: Int) -> Bool {
        (1...1440).contains(value)
    }

    public static func validActualMinutes(_ value: Int?) -> Bool {
        guard let value else { return true }
        return (0...1440).contains(value)
    }

    public static func normalizedWeekdays(_ days: [Weekday]) -> [Weekday] {
        Array(Set(days)).sorted()
    }

    /// Fixed start times never keep a free-form label.
    public static func resolvedTime(
        startMinute: Int?,
        timeLabel: String?
    ) -> (startMinute: Int?, timeLabel: String?)? {
        if let startMinute {
            guard validStartMinute(startMinute) else { return nil }
            return (startMinute, nil)
        }
        return (nil, normalizedTimeLabel(timeLabel))
    }
}

public enum RecurringEditScope: Equatable {
    /// Change only this occurrence; it stops following the template.
    case occurrenceOnly
    /// Update the template and the not-yet-completed occurrences after this one.
    case template
}

// MARK: - Import format

public struct WeeklyPlanImport: Equatable {
    public struct Category: Equatable {
        public var name: String
        public var colorHex: String?

        public init(name: String, colorHex: String? = nil) {
            self.name = name
            self.colorHex = colorHex
        }
    }

    public struct Template: Equatable {
        public var title: String
        public var categoryName: String
        public var colorHex: String?
        public var weekdays: [Weekday]
        public var startMinute: Int?
        public var timeLabel: String?
        public var durationMinutes: Int

        public init(
            title: String,
            categoryName: String,
            colorHex: String? = nil,
            weekdays: [Weekday],
            startMinute: Int? = nil,
            timeLabel: String? = nil,
            durationMinutes: Int
        ) {
            self.title = title
            self.categoryName = categoryName
            self.colorHex = colorHex
            self.weekdays = weekdays
            self.startMinute = startMinute
            self.timeLabel = timeLabel
            self.durationMinutes = durationMinutes
        }
    }

    public var categories: [Category]
    public var templates: [Template]

    public init(categories: [Category] = [], templates: [Template] = []) {
        self.categories = categories
        self.templates = templates
    }

    public static func parse(fileURL: URL) throws -> WeeklyPlanImport {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw WeeklyPlanImportError.unreadableFile(error.localizedDescription)
        }
        return try parse(data: data)
    }

    public static func parse(data: Data) throws -> WeeklyPlanImport {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw WeeklyPlanImportError.invalidJSON(error.localizedDescription)
        }
        guard let object = raw as? [String: Any] else {
            throw WeeklyPlanImportError.invalidJSON("模板文件的顶层必须是 JSON 对象")
        }
        if let version = object["version"] {
            guard let v = version as? Int, v == 1 else {
                throw WeeklyPlanImportError.unsupportedVersion
            }
        }

        var categories: [Category] = []
        if let rawCategories = object["categories"] {
            guard let list = rawCategories as? [[String: Any]] else {
                throw WeeklyPlanImportError.invalidCategory("categories 必须是数组")
            }
            for (index, entry) in list.enumerated() {
                guard let rawName = entry["name"] as? String else {
                    throw WeeklyPlanImportError.invalidCategory("第 \(index + 1) 个分类缺少 name")
                }
                let name = WeeklyPlanValidation.categoryName(rawName)
                guard !name.isEmpty else {
                    throw WeeklyPlanImportError.invalidCategory("第 \(index + 1) 个分类名称为空")
                }
                var hex: String?
                if let rawColor = entry["color"] ?? entry["colorHex"] {
                    guard let colorString = rawColor as? String,
                          let normalized = ColorHex.normalize(colorString) else {
                        throw WeeklyPlanImportError.invalidCategory("分类「\(name)」的颜色格式应为 #RRGGBB")
                    }
                    hex = normalized
                }
                categories.append(Category(name: name, colorHex: hex))
            }
        }

        guard let rawTemplates = object["templates"] as? [[String: Any]] else {
            throw WeeklyPlanImportError.invalidTemplate("模板文件缺少 templates 数组")
        }
        var templates: [Template] = []
        for (index, entry) in rawTemplates.enumerated() {
            let label = "第 \(index + 1) 个周期任务"
            guard let rawTitle = entry["title"] as? String else {
                throw WeeklyPlanImportError.invalidTemplate("\(label) 缺少 title")
            }
            let title = WeeklyPlanValidation.title(rawTitle)
            guard !title.isEmpty else {
                throw WeeklyPlanImportError.invalidTemplate("\(label) 的 title 为空")
            }
            let rawCategory = entry["category"] ?? entry["categoryName"]
            let categoryName: String
            if rawCategory == nil || rawCategory is NSNull {
                categoryName = "其他"
            } else {
                guard let rawCategory = rawCategory as? String else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」的 category 应为字符串")
                }
                let normalized = WeeklyPlanValidation.categoryName(rawCategory)
                categoryName = normalized.isEmpty ? "其他" : normalized
            }
            var colorHex: String?
            if let rawColor = entry["color"] ?? entry["colorHex"] {
                guard let string = rawColor as? String, let normalized = ColorHex.normalize(string) else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」的颜色格式应为 #RRGGBB")
                }
                colorHex = normalized
            }
            guard let rawWeekdays = entry["weekdays"] as? [Any] else {
                throw WeeklyPlanImportError.invalidTemplate("「\(title)」缺少 weekdays 数组")
            }
            var days: [Weekday] = []
            for item in rawWeekdays {
                guard let day = parseWeekday(item) else {
                    throw WeeklyPlanImportError.invalidTemplate(
                        "「\(title)」的 weekdays 只能包含 1–7 或 mon…sun"
                    )
                }
                days.append(day)
            }
            days = WeeklyPlanValidation.normalizedWeekdays(days)
            guard !days.isEmpty else {
                throw WeeklyPlanImportError.invalidTemplate("「\(title)」至少要选择一天")
            }

            var startMinute: Int?
            if let rawStart = entry["start"] ?? entry["startTime"], !(rawStart is NSNull) {
                guard let startString = rawStart as? String, let parsed = PlanTime.parse(startString) else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」的 start 应为 HH:mm")
                }
                startMinute = parsed
            }
            var timeLabel: String?
            if let rawLabel = entry["timeLabel"] as? String {
                timeLabel = WeeklyPlanValidation.normalizedTimeLabel(rawLabel)
            }
            if startMinute != nil { timeLabel = nil }

            guard let durationRaw = entry["durationMinutes"] ?? entry["duration"],
                  let duration = intValue(durationRaw),
                  WeeklyPlanValidation.validDuration(duration) else {
                throw WeeklyPlanImportError.invalidTemplate("「\(title)」的 durationMinutes 应为 1–1440")
            }
            templates.append(
                Template(
                    title: title,
                    categoryName: categoryName,
                    colorHex: colorHex,
                    weekdays: days,
                    startMinute: startMinute,
                    timeLabel: timeLabel,
                    durationMinutes: duration
                )
            )
        }
        return WeeklyPlanImport(categories: categories, templates: templates)
    }

    private static func intValue(_ raw: Any) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? Double { return Int(exactly: value) }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    private static func parseWeekday(_ raw: Any) -> Weekday? {
        if let number = intValue(raw) {
            return Weekday(rawValue: number)
        }
        guard let text = raw as? String else { return nil }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mon", "monday", "1", "周一", "一": return .monday
        case "tue", "tues", "tuesday", "2", "周二", "二": return .tuesday
        case "wed", "wednesday", "3", "周三", "三": return .wednesday
        case "thu", "thur", "thurs", "thursday", "4", "周四", "四": return .thursday
        case "fri", "friday", "5", "周五", "五": return .friday
        case "sat", "saturday", "6", "周六", "六": return .saturday
        case "sun", "sunday", "7", "周日", "日", "周天", "天": return .sunday
        default: return nil
        }
    }
}

public enum WeeklyPlanImportError: Error, CustomStringConvertible, Equatable {
    case unreadableFile(String)
    case invalidJSON(String)
    case unsupportedVersion
    case invalidCategory(String)
    case invalidTemplate(String)
    case saveFailed(String)

    public var description: String {
        switch self {
        case .unreadableFile(let reason): return "无法读取模板文件：\(reason)"
        case .invalidJSON(let reason): return "模板不是有效的 JSON：\(reason)"
        case .unsupportedVersion: return "模板版本不受支持（仅支持 version 1）"
        case .invalidCategory(let reason): return "分类格式错误：\(reason)"
        case .invalidTemplate(let reason): return "周期任务格式错误：\(reason)"
        case .saveFailed(let reason): return "保存周计划失败：\(reason)"
        }
    }

    public var errorDescription: String? { description }
}
