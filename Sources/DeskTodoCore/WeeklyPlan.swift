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

/// Migration metadata for legacy files whose single `actualMinutes` cannot be
/// split into a non-negative manual baseline plus raw timer seconds (for
/// example, the legacy total is smaller than the timer's effective minutes or
/// was manually cleared). The original historical value and how many existing
/// execution records were already accounted for are preserved verbatim so
/// statistics never change silently and older executions are not counted twice.
public struct LegacyActualMinutesMigration: Codable, Equatable {
    public var originalActualMinutes: Int?
    public var includedExecutionCount: Int

    public init(originalActualMinutes: Int?, includedExecutionCount: Int) {
        self.originalActualMinutes = originalActualMinutes
        self.includedExecutionCount = max(0, includedExecutionCount)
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
    /// Combined actual learning minutes: manual entry plus every saved timer
    /// execution record. Marking a task done never fills this in automatically.
    public var actualMinutes: Int?
    /// User-entered actual minutes, kept separate from timer contributions so
    /// later timers or edits never overwrite manual time (and vice versa).
    public var manualActualMinutes: Int?
    /// Present only when migrating legacy data that could not be split without
    /// changing the historical total or inventing manual minutes.
    public var actualMinutesMigration: LegacyActualMinutesMigration?
    /// Active timing session bound to this occurrence, if one exists. Exactly
    /// one occurrence may carry a timer at a time (running or paused).
    public var timer: WeeklyTaskTimer?
    /// All completed timer execution records, oldest first. Each record is an
    /// immutable snapshot so re-timing a task never replaces earlier history.
    public var executions: [WeeklyTaskExecution]
    public let createdAt: Date

    /// Most recent execution record. Kept as a compatibility accessor for
    /// callers that only need the latest result.
    public var execution: WeeklyTaskExecution? { executions.last }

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
        manualActualMinutes: Int? = nil,
        actualMinutesMigration: LegacyActualMinutesMigration? = nil,
        timer: WeeklyTaskTimer? = nil,
        executions: [WeeklyTaskExecution] = [],
        execution: WeeklyTaskExecution? = nil,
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
        var merged = executions
        if let execution, !merged.contains(execution) {
            merged.append(execution)
        }
        self.executions = merged
        self.actualMinutesMigration = actualMinutesMigration
        if let manualActualMinutes {
            self.manualActualMinutes = manualActualMinutes
        } else if actualMinutesMigration != nil {
            self.manualActualMinutes = nil
        } else if merged.isEmpty {
            self.manualActualMinutes = actualMinutes
        } else if let actualMinutes {
            let timed = WeeklyTimerFormat.roundedMinutes(
                merged.reduce(0) { $0 + max(0, $1.effectiveSeconds) }
            )
            self.manualActualMinutes = max(0, actualMinutes - timed)
        } else {
            self.manualActualMinutes = nil
        }
        self.timer = timer
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, title, categoryId, startMinute, timeLabel, durationMinutes
        case templateId, isDone, completedAt, actualMinutes, manualActualMinutes
        case actualMinutesMigration, timer, executions, execution, createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(LocalDate.self, forKey: .date)
        title = try container.decode(String.self, forKey: .title)
        categoryId = try container.decode(UUID.self, forKey: .categoryId)
        startMinute = try container.decodeIfPresent(Int.self, forKey: .startMinute)
        timeLabel = try container.decodeIfPresent(String.self, forKey: .timeLabel)
        durationMinutes = try container.decode(Int.self, forKey: .durationMinutes)
        templateId = try container.decodeIfPresent(UUID.self, forKey: .templateId)
        isDone = try container.decode(Bool.self, forKey: .isDone)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        actualMinutes = try container.decodeIfPresent(Int.self, forKey: .actualMinutes)
        timer = try container.decodeIfPresent(WeeklyTaskTimer.self, forKey: .timer)
        createdAt = try container.decode(Date.self, forKey: .createdAt)

        // New files store `executions`; older files only have a single
        // `execution`. Read both and de-duplicate an identical legacy mirror.
        var merged = try container.decodeIfPresent([WeeklyTaskExecution].self, forKey: .executions) ?? []
        if let legacy = try container.decodeIfPresent(WeeklyTaskExecution.self, forKey: .execution),
           !merged.contains(legacy) {
            merged.append(legacy)
        }
        executions = merged

        let storedMigration = try container.decodeIfPresent(
            LegacyActualMinutesMigration.self,
            forKey: .actualMinutesMigration
        )
        if container.contains(.manualActualMinutes) {
            manualActualMinutes = try container.decodeIfPresent(Int.self, forKey: .manualActualMinutes)
            actualMinutesMigration = storedMigration
        } else if let storedMigration {
            manualActualMinutes = nil
            actualMinutesMigration = storedMigration
        } else if !merged.isEmpty {
            let rawSeconds = merged.reduce(0) { $0 + max(0, $1.effectiveSeconds) }
            let roundedTimerMinutes = WeeklyTimerFormat.roundedMinutes(rawSeconds)
            if let legacyTotal = actualMinutes, legacyTotal >= roundedTimerMinutes {
                // Normal legacy migration: the old total was manual + timer.
                manualActualMinutes = legacyTotal - roundedTimerMinutes
                actualMinutesMigration = nil
            } else {
                // Legacy total was smaller than the timer contribution or was
                // manually cleared (nil). Preserve it verbatim as a legacy
                // base; existing executions remain in history but are not
                // counted a second time.
                manualActualMinutes = nil
                actualMinutesMigration = LegacyActualMinutesMigration(
                    originalActualMinutes: actualMinutes,
                    includedExecutionCount: merged.count
                )
            }
        } else {
            manualActualMinutes = actualMinutes
            actualMinutesMigration = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encode(title, forKey: .title)
        try container.encode(categoryId, forKey: .categoryId)
        try container.encodeIfPresent(startMinute, forKey: .startMinute)
        try container.encodeIfPresent(timeLabel, forKey: .timeLabel)
        try container.encode(durationMinutes, forKey: .durationMinutes)
        try container.encodeIfPresent(templateId, forKey: .templateId)
        try container.encode(isDone, forKey: .isDone)
        try container.encodeIfPresent(completedAt, forKey: .completedAt)
        try container.encodeIfPresent(actualMinutes, forKey: .actualMinutes)
        // Always write the key (even as null) so reloads know manual time is
        // explicitly separated from timer records.
        try container.encode(manualActualMinutes, forKey: .manualActualMinutes)
        try container.encodeIfPresent(actualMinutesMigration, forKey: .actualMinutesMigration)
        try container.encodeIfPresent(timer, forKey: .timer)
        if !executions.isEmpty {
            try container.encode(executions, forKey: .executions)
            try container.encode(executions.last, forKey: .execution)
        }
        try container.encode(createdAt, forKey: .createdAt)
    }

    public var isRecurring: Bool { templateId != nil }

    /// Sort key for planned time: fixed clock times first (earliest first),
    /// then tasks without a fixed start time.
    public var timeSortKey: Int { startMinute ?? Int.max }
}

// MARK: - Task timing

/// Persisted timer session for one occurrence. Elapsed effective time is
/// always computed from timestamps (`accumulatedSeconds` plus the current
/// running segment) rather than by decrementing a counter, so ticks, pauses,
/// sleep and restarts never accumulate rounding drift.
public struct WeeklyTaskTimer: Codable, Equatable {
    public enum State: String, Codable {
        case running
        case paused
    }

    public var state: State
    /// First manual start timestamp. Never reset by pause/resume.
    public var startedAt: Date
    /// Start of the currently running segment; nil while paused.
    public var segmentStartedAt: Date?
    /// Effective seconds from all completed running segments that have been
    /// confirmed to disk (or absorbed at pause/checkpoint/retry).
    public var accumulatedSeconds: TimeInterval
    /// Confirmed paused duration. The currently open pause is added when the
    /// user resumes or completes the task.
    public var accumulatedPausedSeconds: TimeInterval
    /// Wall-clock timestamp of the last successful checkpoint while running.
    public var checkpointedAt: Date?
    /// Timestamp when the timer was last paused, if paused.
    public var pausedAt: Date?
    /// Plan values captured when timing began, so template edits during the
    /// session cannot change its countdown or its eventual record.
    public var plannedStartMinute: Int?
    public var plannedDurationMinutes: Int
    /// Set when an interrupted running timer was detected on load and the user
    /// still needs to acknowledge that unconfirmed offline time is discarded.
    public var needsRecoveryConfirmation: Bool

    public init(
        state: State,
        startedAt: Date,
        segmentStartedAt: Date? = nil,
        accumulatedSeconds: TimeInterval = 0,
        accumulatedPausedSeconds: TimeInterval = 0,
        checkpointedAt: Date? = nil,
        pausedAt: Date? = nil,
        plannedStartMinute: Int? = nil,
        plannedDurationMinutes: Int,
        needsRecoveryConfirmation: Bool = false
    ) {
        self.state = state
        self.startedAt = startedAt
        self.segmentStartedAt = segmentStartedAt
        self.accumulatedSeconds = max(0, accumulatedSeconds)
        self.accumulatedPausedSeconds = max(0, accumulatedPausedSeconds)
        self.checkpointedAt = checkpointedAt
        self.pausedAt = pausedAt
        self.plannedStartMinute = plannedStartMinute
        self.plannedDurationMinutes = max(1, plannedDurationMinutes)
        self.needsRecoveryConfirmation = needsRecoveryConfirmation
    }

    private enum CodingKeys: String, CodingKey {
        case state, startedAt, segmentStartedAt, accumulatedSeconds
        case accumulatedPausedSeconds, checkpointedAt, pausedAt
        case plannedStartMinute, plannedDurationMinutes, needsRecoveryConfirmation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(State.self, forKey: .state)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        segmentStartedAt = try container.decodeIfPresent(Date.self, forKey: .segmentStartedAt)
        accumulatedSeconds = max(0, try container.decodeIfPresent(TimeInterval.self, forKey: .accumulatedSeconds) ?? 0)
        pausedAt = try container.decodeIfPresent(Date.self, forKey: .pausedAt)
        checkpointedAt = try container.decodeIfPresent(Date.self, forKey: .checkpointedAt)
        if let paused = try container.decodeIfPresent(TimeInterval.self, forKey: .accumulatedPausedSeconds) {
            accumulatedPausedSeconds = max(0, paused)
        } else if let pausedAt {
            // Legacy timers only stored wall timestamps. Preserve the pause
            // span known when the timer was persisted.
            accumulatedPausedSeconds = max(
                0,
                pausedAt.timeIntervalSince(startedAt) - accumulatedSeconds
            )
        } else {
            accumulatedPausedSeconds = 0
        }
        plannedStartMinute = try container.decodeIfPresent(Int.self, forKey: .plannedStartMinute)
        plannedDurationMinutes = max(1, try container.decodeIfPresent(Int.self, forKey: .plannedDurationMinutes) ?? 1)
        needsRecoveryConfirmation = try container.decodeIfPresent(Bool.self, forKey: .needsRecoveryConfirmation) ?? false
    }

    /// Effective active seconds using wall timestamps. Kept for legacy/debug
    /// calculations; live timing uses a monotonic clock through the store.
    public func activeSeconds(at date: Date) -> TimeInterval {
        let base = max(0, accumulatedSeconds)
        guard state == .running else { return base }
        let segmentStart = segmentStartedAt ?? startedAt
        let anchor = checkpointedAt.map { max(segmentStart, $0) } ?? segmentStart
        return base + max(0, date.timeIntervalSince(anchor))
    }

    /// Builds a display status from effective and paused durations that were
    /// computed by the store's unified monotonic logic. Live status and final
    /// execution records therefore always agree even after clock changes.
    public func status(
        activeSeconds: TimeInterval,
        pausedSeconds: TimeInterval,
        at date: Date
    ) -> WeeklyTaskTimerStatus {
        let active = max(0, activeSeconds)
        let planned = TimeInterval(max(1, plannedDurationMinutes) * 60)
        return WeeklyTaskTimerStatus(
            state: state,
            startedAt: startedAt,
            activeSeconds: active,
            plannedSeconds: planned,
            remainingSeconds: max(0, planned - active),
            overtimeSeconds: max(0, active - planned),
            pausedSeconds: max(0, pausedSeconds),
            isOvertime: active >= planned,
            needsRecoveryConfirmation: needsRecoveryConfirmation
        )
    }

    /// Legacy/debug helper that derives paused time from wall timestamps.
    public func status(activeSeconds: TimeInterval, at date: Date) -> WeeklyTaskTimerStatus {
        let active = max(0, activeSeconds)
        let wall = max(0, date.timeIntervalSince(startedAt))
        return status(
            activeSeconds: active,
            pausedSeconds: max(0, wall - active),
            at: date
        )
    }

    public func status(at date: Date) -> WeeklyTaskTimerStatus {
        status(activeSeconds: activeSeconds(at: date), at: date)
    }
}

public struct WeeklyTaskTimerStatus: Equatable {
    public let state: WeeklyTaskTimer.State
    public let startedAt: Date
    public let activeSeconds: TimeInterval
    public let plannedSeconds: TimeInterval
    public let remainingSeconds: TimeInterval
    public let overtimeSeconds: TimeInterval
    /// Wall time not counted as effective, including any current pause.
    public let pausedSeconds: TimeInterval
    public let isOvertime: Bool
    public let needsRecoveryConfirmation: Bool

    public var phase: WeeklyTimerPhase {
        if state == .paused { return .paused }
        return isOvertime ? .overtime : .running
    }

    public var effectiveSeconds: TimeInterval { activeSeconds }
}

public enum WeeklyTimerPhase: String, Equatable {
    case running
    case paused
    case overtime
}

public enum TaskCompletionTiming: String, Equatable {
    case early
    case onTime
    case overtime
}

/// Immutable completed execution record. All timestamps are full dates, so
/// sessions crossing midnight remain ordered and measurable.
public struct WeeklyTaskExecution: Codable, Equatable {
    public var plannedStartMinute: Int?
    public var plannedDurationMinutes: Int
    public var actualStartedAt: Date
    public var actualCompletedAt: Date
    public var pausedSeconds: TimeInterval
    public var effectiveSeconds: TimeInterval

    public init(
        plannedStartMinute: Int?,
        plannedDurationMinutes: Int,
        actualStartedAt: Date,
        actualCompletedAt: Date,
        pausedSeconds: TimeInterval,
        effectiveSeconds: TimeInterval
    ) {
        self.plannedStartMinute = plannedStartMinute
        self.plannedDurationMinutes = max(1, plannedDurationMinutes)
        self.actualStartedAt = actualStartedAt
        self.actualCompletedAt = actualCompletedAt
        self.pausedSeconds = max(0, pausedSeconds)
        self.effectiveSeconds = max(0, effectiveSeconds)
    }

    public var plannedSeconds: TimeInterval {
        TimeInterval(max(1, plannedDurationMinutes) * 60)
    }

    public var differenceSeconds: TimeInterval {
        effectiveSeconds - plannedSeconds
    }

    public var effectiveMinutes: Int {
        WeeklyTimerFormat.roundedMinutes(effectiveSeconds)
    }

    public var differenceMinutes: Int {
        Int((differenceSeconds / 60).rounded())
    }

    public var timing: TaskCompletionTiming {
        let delta = differenceMinutes
        if delta < 0 { return .early }
        if delta > 0 { return .overtime }
        return .onTime
    }
}

public enum WeeklyTimerFormat {
    public static func clock(seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    public static func clock(minutes: Int) -> String {
        clock(seconds: TimeInterval(max(0, minutes) * 60))
    }

    public static func roundedMinutes(_ seconds: TimeInterval) -> Int {
        max(0, Int((max(0, seconds) / 60).rounded()))
    }

    public static func durationText(seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) 小时") }
        if minutes > 0 { parts.append("\(minutes) 分钟") }
        if remainder > 0 || parts.isEmpty { parts.append("\(remainder) 秒") }
        return parts.joined(separator: " ")
    }

    public static func durationText(minutes: Int) -> String {
        durationText(seconds: TimeInterval(max(0, minutes) * 60))
    }

    public static func fullTimestamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    public static func clockTime(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    public static func actualRange(
        startedAt: Date,
        completedAt: Date,
        calendar: Calendar
    ) -> String {
        let start = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: startedAt)
        let end = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: completedAt)
        let sameDay = start.year == end.year && start.month == end.month && start.day == end.day
        if sameDay {
            return "\(clockTime(startedAt, calendar: calendar))–\(clockTime(completedAt, calendar: calendar))"
        }
        return String(
            format: "%02d/%02d %02d:%02d–%02d/%02d %02d:%02d",
            start.month ?? 0, start.day ?? 0, start.hour ?? 0, start.minute ?? 0,
            end.month ?? 0, end.day ?? 0, end.hour ?? 0, end.minute ?? 0
        )
    }

    public static func timingText(_ execution: WeeklyTaskExecution) -> String {
        let delta = execution.differenceMinutes
        switch execution.timing {
        case .early:
            return "提前 \(abs(delta)) 分钟"
        case .onTime:
            return "准时完成"
        case .overtime:
            return "超时 \(delta) 分钟"
        }
    }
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

// MARK: - Time statistics (actual execution duration)

/// Period granularity for the dedicated time statistics page. Ranges are
/// half-open local-date intervals `[startDate, endDate)` in the store's
/// calendar (weeks start on Monday).
public enum TimeStatsGranularity: String, CaseIterable, Equatable {
    case day
    case week
    case month

    public func range(
        containing rawDate: LocalDate,
        calendar: Calendar = .weeklyPlan()
    ) -> TimeStatsRange {
        switch self {
        case .day:
            return TimeStatsRange(
                granularity: .day,
                anchorDate: rawDate,
                startDate: rawDate,
                endDate: rawDate.adding(days: 1, calendar: calendar)
            )
        case .week:
            let start = LocalDate.weekStart(for: rawDate, calendar: calendar)
            return TimeStatsRange(
                granularity: .week,
                anchorDate: rawDate,
                startDate: start,
                endDate: start.adding(days: 7, calendar: calendar)
            )
        case .month:
            let start = LocalDate(year: rawDate.year, month: rawDate.month, day: 1)
            let end: LocalDate
            if rawDate.month == 12 {
                end = LocalDate(year: rawDate.year + 1, month: 1, day: 1)
            } else {
                end = LocalDate(year: rawDate.year, month: rawDate.month + 1, day: 1)
            }
            return TimeStatsRange(
                granularity: .month,
                anchorDate: rawDate,
                startDate: start,
                endDate: end
            )
        }
    }

    /// Moves the selected anchor by whole days/weeks/calendar months. Month
    /// shifts keep the day of month when possible and clamp to month end.
    public func shiftedAnchor(
        _ anchor: LocalDate,
        by steps: Int,
        calendar: Calendar = .weeklyPlan()
    ) -> LocalDate {
        guard steps != 0 else { return anchor }
        switch self {
        case .day:
            return anchor.adding(days: steps, calendar: calendar)
        case .week:
            return anchor.adding(days: steps * 7, calendar: calendar)
        case .month:
            let totalMonths = anchor.year * 12 + (anchor.month - 1) + steps
            let year = totalMonths >= 0 ? totalMonths / 12 : (totalMonths - 11) / 12
            let month = totalMonths - year * 12 + 1
            let day = min(anchor.day, Self.daysInMonth(year: year, month: month, calendar: calendar))
            return LocalDate(year: year, month: month, day: day)
        }
    }

    private static func daysInMonth(year: Int, month: Int, calendar: Calendar) -> Int {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        components.hour = 12
        guard let date = calendar.date(from: components),
              let range = calendar.range(of: .day, in: .month, for: date) else {
            return 28
        }
        return range.count
    }
}

public struct TimeStatsRange: Equatable {
    public let granularity: TimeStatsGranularity
    public let anchorDate: LocalDate
    /// Inclusive first day.
    public let startDate: LocalDate
    /// Exclusive day after the period.
    public let endDate: LocalDate

    public init(
        granularity: TimeStatsGranularity,
        anchorDate: LocalDate,
        startDate: LocalDate,
        endDate: LocalDate
    ) {
        self.granularity = granularity
        self.anchorDate = anchorDate
        self.startDate = startDate
        self.endDate = endDate
    }

    public func contains(_ date: LocalDate) -> Bool {
        date >= startDate && date < endDate
    }
}

/// Actual execution time for one task occurrence inside a statistics period.
/// Values are raw effective seconds; pauses are already excluded and the
/// active timer (if any) is never included until completion creates a record.
public struct TaskTimeStat: Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let date: LocalDate
    public let categoryId: UUID
    public let manualSeconds: TimeInterval
    public let timerSeconds: TimeInterval
    public let legacySeconds: TimeInterval
    /// Completed timer records contributing to `timerSeconds`.
    public let executionCount: Int

    public init(
        id: UUID,
        title: String,
        date: LocalDate,
        categoryId: UUID,
        manualSeconds: TimeInterval,
        timerSeconds: TimeInterval,
        legacySeconds: TimeInterval,
        executionCount: Int
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.categoryId = categoryId
        self.manualSeconds = max(0, manualSeconds)
        self.timerSeconds = max(0, timerSeconds)
        self.legacySeconds = max(0, legacySeconds)
        self.executionCount = max(0, executionCount)
    }

    public var totalSeconds: TimeInterval {
        manualSeconds + timerSeconds + legacySeconds
    }

    public var hasManualRecord: Bool { manualSeconds > 0 }
    public var hasTimerRecord: Bool { executionCount > 0 || timerSeconds > 0 }
    public var hasLegacyRecord: Bool { legacySeconds > 0 }
}

/// Aggregated actual time for one category. `fraction` is computed from raw
/// seconds before any minute/hour display conversion.
public struct CategoryTimeStat: Equatable, Identifiable {
    public let categoryId: UUID
    public let name: String
    public let colorHex: String
    public let totalSeconds: TimeInterval
    public let tasks: [TaskTimeStat]
    public let fraction: Double

    public var id: UUID { categoryId }
    public var percentage: Double { fraction * 100 }
    public var recordedTaskCount: Int { tasks.count }

    public init(
        categoryId: UUID,
        name: String,
        colorHex: String,
        totalSeconds: TimeInterval,
        tasks: [TaskTimeStat],
        fraction: Double
    ) {
        self.categoryId = categoryId
        self.name = name
        self.colorHex = colorHex
        self.totalSeconds = max(0, totalSeconds)
        self.tasks = tasks
        self.fraction = fraction
    }
}

/// Result for the time statistics page. Categories are sorted by raw actual
/// seconds descending (ties keep the category list order); categories and
/// tasks without positive actual time are omitted so no planned time is ever
/// presented as actual time.
public struct TimeStats: Equatable {
    public let granularity: TimeStatsGranularity
    public let anchorDate: LocalDate
    public let range: TimeStatsRange
    public let totalSeconds: TimeInterval
    public let recordedTaskCount: Int
    public let categories: [CategoryTimeStat]

    public init(
        granularity: TimeStatsGranularity,
        anchorDate: LocalDate,
        range: TimeStatsRange,
        totalSeconds: TimeInterval,
        recordedTaskCount: Int,
        categories: [CategoryTimeStat]
    ) {
        self.granularity = granularity
        self.anchorDate = anchorDate
        self.range = range
        self.totalSeconds = max(0, totalSeconds)
        self.recordedTaskCount = max(0, recordedTaskCount)
        self.categories = categories
    }

    public var startDate: LocalDate { range.startDate }
    public var endDate: LocalDate { range.endDate }
    public var totalMinutes: Int { WeeklyTimerFormat.roundedMinutes(totalSeconds) }
    public var isEmpty: Bool { totalSeconds <= 0 || categories.isEmpty }

    public func percentage(forCategory id: UUID) -> Double? {
        categories.first(where: { $0.categoryId == id })?.percentage
    }

    public func category(_ id: UUID) -> CategoryTimeStat? {
        categories.first(where: { $0.categoryId == id })
    }
}

/// Display conversion helpers. Calculations always use raw seconds; hours and
/// minutes are only derived here for labels.
public enum TimeStatsFormat {
    public static func durationText(seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let minutes = WeeklyTimerFormat.roundedMinutes(clamped)
        if clamped > 0 && minutes == 0 {
            return "不足 1 分钟"
        }
        let hours = minutes / 60
        let remaining = minutes % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) 小时") }
        if remaining > 0 || parts.isEmpty { parts.append("\(remaining) 分钟") }
        return parts.joined(separator: " ")
    }

    public static func percentText(fraction: Double) -> String {
        let clamped = min(1, max(0, fraction))
        let percentage = clamped * 100
        let rounded = (percentage * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.05 {
            return "\(Int(rounded.rounded()))%"
        }
        return String(format: "%.1f%%", rounded)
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
