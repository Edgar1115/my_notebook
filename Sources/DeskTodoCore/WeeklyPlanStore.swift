import Foundation

public struct TimerRecoveryNotice: Equatable {
    public let occurrenceId: UUID
    public let title: String
    public let weekStart: LocalDate
    /// Effective seconds confirmed before the unexpected stop. The offline
    /// segment is deliberately excluded until the user acknowledges recovery.
    public let confirmedSeconds: TimeInterval

    public init(
        occurrenceId: UUID,
        title: String,
        weekStart: LocalDate,
        confirmedSeconds: TimeInterval
    ) {
        self.occurrenceId = occurrenceId
        self.title = title
        self.weekStart = weekStart
        self.confirmedSeconds = max(0, confirmedSeconds)
    }
}

private enum ContinuousMonotonicClock {
    private static let clock = ContinuousClock()
    private static let reference = clock.now

    /// Monotonic seconds since process start, including time spent asleep.
    /// ContinuousClock is unaffected by wall-clock adjustments.
    static var seconds: TimeInterval {
        let duration = reference.duration(to: clock.now)
        let components = duration.components
        return TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

/// JSON-backed weekly plan storage. All access is expected on the main thread.
///
/// The file keeps three independent sections: categories, recurring templates
/// and per-week execution records. A week is generated once from the templates
/// that existed when it was first opened; after that it is a snapshot, so
/// editing or deleting a template never rewrites archived plans or completion
/// records.
public final class WeeklyPlanStore {
    private struct FileEnvelope: Codable {
        var version: Int
        var categories: [TaskCategory]
        var templates: [WeeklyTaskTemplate]
        var weeks: [WeeklyPlanWeek]
    }

    private enum StoreError: Error, CustomStringConvertible {
        case unsupportedVersion(Int)
        case malformed(String)
        case writesBlocked

        var description: String {
            switch self {
            case .unsupportedVersion(let version):
                return "版本不受支持（v\(version)）"
            case .malformed(let reason):
                return reason
            case .writesBlocked:
                return "原始数据文件损坏且备份失败，已禁止覆盖原文件"
            }
        }
    }

    public static let currentVersion = 1

    public let fileURL: URL
    public let calendar: Calendar
    public private(set) var categories: [TaskCategory] = []
    public private(set) var templates: [WeeklyTaskTemplate] = []
    public private(set) var weeks: [WeeklyPlanWeek] = []
    public private(set) var lastLoadIssue: String?
    public private(set) var lastSaveError: String?
    /// User-facing blocker for timer operations (another active timer, pending
    /// recovery confirmation, deletion while timing, …). Save failures remain
    /// in `lastSaveError`.
    public private(set) var lastTimerError: String?
    /// True when a timer mutation was kept in memory but could not be written
    /// to disk yet. `retryPendingSave()` retries without losing time.
    public private(set) var hasPendingTimerSave = false
    /// Set when loading finds a timer that was running when the app stopped
    /// unexpectedly. Unconfirmed offline time is discarded until the user
    /// acknowledges this notice.
    public private(set) var timerRecoveryNotice: TimerRecoveryNotice?

    /// Called after every successful mutation. A failed save rolls the state
    /// back and reports through `onError`/`lastSaveError` instead, so listeners
    /// do not re-enter a failing write.
    public var onChange: (() -> Void)?
    public var onError: ((String) -> Void)?

    private let fileManager: FileManager
    private let now: () -> Date
    private let monotonicNow: () -> TimeInterval
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Set when a corrupt original could not be moved aside; every later write
    /// is refused so the only copy of the original file is never overwritten.
    private var writesBlocked = false

    // Runtime-only monotonic anchors. They are never persisted because a
    // reboot resets the monotonic clock; loaded timers always start paused.
    private var activeSegmentMonotonicStart: TimeInterval?
    private var activePauseMonotonicStart: TimeInterval?
    private var lastCheckpointMonotonic: TimeInterval?

    public init(
        fileURL: URL,
        calendar: Calendar = .weeklyPlan(),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init,
        monotonicNow: (() -> TimeInterval)? = nil
    ) {
        self.fileURL = fileURL
        self.calendar = calendar
        self.fileManager = fileManager
        self.now = now
        self.monotonicNow = monotonicNow ?? { ContinuousMonotonicClock.seconds }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainFormatter = ISO8601DateFormatter()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(isoFormatter.string(from: date))
        }
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = isoFormatter.date(from: raw) ?? plainFormatter.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(raw)"
            )
        }
        self.decoder = decoder
    }

    // MARK: - Date helpers

    public var today: LocalDate {
        LocalDate(date: now(), calendar: calendar)
    }

    public var currentWeekStart: LocalDate {
        LocalDate.weekStart(for: today, calendar: calendar)
    }

    private func normalizedWeekStart(_ date: LocalDate) -> LocalDate {
        LocalDate.weekStart(for: date, calendar: calendar)
    }

    private func fallbackCategoryId() -> UUID {
        categories.first(where: { $0.id == TaskCategory.otherID })?.id
            ?? categories.first?.id
            ?? TaskCategory.otherID
    }

    /// Raw actual-learning seconds split by source. The active timer is not
    /// part of this: only manual entries and completed execution records count.
    private struct ActualTimeBreakdown {
        let manualSeconds: TimeInterval
        let timerSeconds: TimeInterval
        let legacySeconds: TimeInterval
        let executionCount: Int

        var totalSeconds: TimeInterval {
            manualSeconds + timerSeconds + legacySeconds
        }
    }

    private func actualTimeBreakdown(
        manual: Int?,
        executions: [WeeklyTaskExecution],
        migration: LegacyActualMinutesMigration?
    ) -> (breakdown: ActualTimeBreakdown, recorded: Bool)? {
        if let migration {
            let included = min(max(0, migration.includedExecutionCount), executions.count)
            let newExecutions = executions[included...]
            let legacyMinutes = migration.originalActualMinutes
            let legacySeconds = TimeInterval(max(0, legacyMinutes ?? 0) * 60)
            let manualSeconds = TimeInterval(max(0, manual ?? 0) * 60)
            let timerSeconds = newExecutions.reduce(0) {
                $0 + max(0, $1.effectiveSeconds)
            }
            let recorded = legacyMinutes != nil || manual != nil || !newExecutions.isEmpty
            guard recorded else { return nil }
            return (
                ActualTimeBreakdown(
                    manualSeconds: manualSeconds,
                    timerSeconds: timerSeconds,
                    legacySeconds: legacySeconds,
                    executionCount: newExecutions.count
                ),
                true
            )
        }
        let manualSeconds = TimeInterval(max(0, manual ?? 0) * 60)
        let timerSeconds = executions.reduce(0) { $0 + max(0, $1.effectiveSeconds) }
        guard manual != nil || !executions.isEmpty else { return nil }
        return (
            ActualTimeBreakdown(
                manualSeconds: manualSeconds,
                timerSeconds: timerSeconds,
                legacySeconds: 0,
                executionCount: executions.count
            ),
            true
        )
    }

    private func actualTimeBreakdown(for occurrence: WeeklyTaskOccurrence) -> ActualTimeBreakdown? {
        actualTimeBreakdown(
            manual: occurrence.manualActualMinutes,
            executions: occurrence.executions,
            migration: occurrence.actualMinutesMigration
        )?.breakdown
    }

    /// Returns the raw actual-learning seconds that should count toward
    /// statistics and whether anything was recorded at all. Legacy migration
    /// records preserve their original total and only count executions appended
    /// after migration.
    private func actualContribution(
        manual: Int?,
        executions: [WeeklyTaskExecution],
        migration: LegacyActualMinutesMigration?
    ) -> (seconds: TimeInterval, recorded: Bool)? {
        guard let entry = actualTimeBreakdown(
            manual: manual,
            executions: executions,
            migration: migration
        ) else { return nil }
        return (entry.breakdown.totalSeconds, entry.recorded)
    }

    private func actualContribution(
        for occurrence: WeeklyTaskOccurrence
    ) -> (seconds: TimeInterval, recorded: Bool)? {
        actualContribution(
            manual: occurrence.manualActualMinutes,
            executions: occurrence.executions,
            migration: occurrence.actualMinutesMigration
        )
    }

    /// Per-task cache used for row display. Aggregated statistics always sum
    /// raw seconds across tasks first and round once at the end.
    private func combinedActualMinutes(
        manual: Int?,
        executions: [WeeklyTaskExecution],
        migration: LegacyActualMinutesMigration? = nil
    ) -> Int? {
        guard let contribution = actualContribution(
            manual: manual,
            executions: executions,
            migration: migration
        ) else { return nil }
        return WeeklyTimerFormat.roundedMinutes(contribution.seconds)
    }

    private func recomputeActualMinutes(_ occurrence: inout WeeklyTaskOccurrence) {
        occurrence.actualMinutes = combinedActualMinutes(
            manual: occurrence.manualActualMinutes,
            executions: occurrence.executions,
            migration: occurrence.actualMinutesMigration
        )
    }

    public func category(id: UUID) -> TaskCategory? {
        categories.first(where: { $0.id == id })
    }

    public func categoryName(for id: UUID) -> String {
        category(id: id)?.name ?? "未分类"
    }

    public func colorHex(for id: UUID) -> String {
        category(id: id)?.colorHex ?? "#6B7280"
    }

    // MARK: - Loading

    /// Loads data from disk. A missing file starts with the starter categories
    /// and no templates; a corrupt (or newer-version) file is moved aside so it
    /// is never silently overwritten.
    private func resetRuntimeClocks() {
        activeSegmentMonotonicStart = nil
        activePauseMonotonicStart = nil
        lastCheckpointMonotonic = nil
    }

    public func load() {
        lastLoadIssue = nil
        lastSaveError = nil
        lastTimerError = nil
        hasPendingTimerSave = false
        timerRecoveryNotice = nil
        writesBlocked = false
        resetRuntimeClocks()
        guard fileManager.fileExists(atPath: fileURL.path) else {
            categories = TaskCategory.defaultCategories
            templates = []
            weeks = []
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let envelope = try decoder.decode(FileEnvelope.self, from: data)
            guard envelope.version == Self.currentVersion else {
                throw StoreError.unsupportedVersion(envelope.version)
            }
            applyLoaded(envelope)
        } catch {
            let reason = (error as? StoreError)?.description ?? "格式错误"
            recoverFromCorruptFile(reason: reason)
        }
    }

    private func applyLoaded(_ envelope: FileEnvelope) {
        timerRecoveryNotice = nil
        // Categories: normalize names and colors; fall back to defaults if none survive.
        var cleanedCategories: [TaskCategory] = []
        var seenNames = Set<String>()
        for stored in envelope.categories {
            let name = WeeklyPlanValidation.categoryName(stored.name)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            guard !seenNames.contains(key) else { continue }
            seenNames.insert(key)
            let hex = ColorHex.normalize(stored.colorHex)
                ?? TaskCategory.fallbackColors[cleanedCategories.count % TaskCategory.fallbackColors.count]
            cleanedCategories.append(TaskCategory(id: stored.id, name: name, colorHex: hex))
        }
        categories = cleanedCategories.isEmpty ? TaskCategory.defaultCategories : cleanedCategories

        let validCategoryIds = Set(categories.map(\.id))
        func resolvedCategory(_ id: UUID) -> UUID {
            validCategoryIds.contains(id) ? id : fallbackCategoryId()
        }

        // Templates
        var cleanedTemplates: [WeeklyTaskTemplate] = []
        for stored in envelope.templates {
            let title = WeeklyPlanValidation.title(stored.title)
            guard !title.isEmpty else { continue }
            let days = WeeklyPlanValidation.normalizedWeekdays(stored.weekdays)
            guard !days.isEmpty else { continue }
            let duration = min(1440, max(1, stored.durationMinutes))
            let start = WeeklyPlanValidation.validStartMinute(stored.startMinute) ? stored.startMinute : nil
            let label = start == nil ? WeeklyPlanValidation.normalizedTimeLabel(stored.timeLabel) : nil
            cleanedTemplates.append(
                WeeklyTaskTemplate(
                    id: stored.id,
                    title: title,
                    categoryId: resolvedCategory(stored.categoryId),
                    weekdays: days,
                    startMinute: start,
                    timeLabel: label,
                    durationMinutes: duration,
                    createdAt: stored.createdAt,
                    updatedAt: stored.updatedAt
                )
            )
        }
        templates = cleanedTemplates

        // Weeks: normalize, dedupe by week start, sanitize occurrences.
        var byStart: [LocalDate: WeeklyPlanWeek] = [:]
        var order: [LocalDate] = []
        for stored in envelope.weeks {
            let start = normalizedWeekStart(stored.weekStart)
            guard byStart[start] == nil else { continue }
            var cleanedOccurrences: [WeeklyTaskOccurrence] = []
            for var occurrence in stored.occurrences {
                let title = WeeklyPlanValidation.title(occurrence.title)
                guard !title.isEmpty else { continue }
                occurrence.title = title
                occurrence.categoryId = resolvedCategory(occurrence.categoryId)
                occurrence.durationMinutes = min(1440, max(1, occurrence.durationMinutes))
                if !WeeklyPlanValidation.validStartMinute(occurrence.startMinute) {
                    occurrence.startMinute = nil
                }
                occurrence.timeLabel = occurrence.startMinute == nil
                    ? WeeklyPlanValidation.normalizedTimeLabel(occurrence.timeLabel)
                    : nil
                if let manual = occurrence.manualActualMinutes,
                   !WeeklyPlanValidation.validActualMinutes(manual) {
                    occurrence.manualActualMinutes = nil
                }
                if occurrence.isDone {
                    occurrence.completedAt = occurrence.completedAt ?? occurrence.createdAt
                } else {
                    occurrence.completedAt = nil
                }
                if let timer = occurrence.timer {
                    var normalized = timer
                    normalized.accumulatedSeconds = normalized.accumulatedSeconds.isFinite
                        ? max(0, normalized.accumulatedSeconds)
                        : 0
                    normalized.accumulatedPausedSeconds = normalized.accumulatedPausedSeconds.isFinite
                        ? max(0, normalized.accumulatedPausedSeconds)
                        : 0
                    normalized.plannedDurationMinutes = min(
                        1440,
                        max(1, normalized.plannedDurationMinutes)
                    )
                    if normalized.plannedStartMinute == nil
                        || !WeeklyPlanValidation.validStartMinute(normalized.plannedStartMinute) {
                        normalized.plannedStartMinute = occurrence.startMinute
                    }
                    if normalized.state == .running || normalized.segmentStartedAt != nil && normalized.state == .paused {
                        // A persisted running timer means the previous process
                        // did not pause cleanly. Freeze only confirmed progress
                        // (including the last low-frequency checkpoint); the
                        // offline segment after it is unconfirmed and dropped.
                        normalized.state = .paused
                        normalized.segmentStartedAt = nil
                        normalized.pausedAt = normalized.pausedAt ?? now()
                        normalized.needsRecoveryConfirmation = true
                    } else if normalized.needsRecoveryConfirmation {
                        normalized.segmentStartedAt = nil
                        normalized.pausedAt = normalized.pausedAt ?? now()
                    }
                    occurrence.timer = normalized
                }
                var normalizedExecutions: [WeeklyTaskExecution] = []
                for var normalized in occurrence.executions {
                    normalized.plannedDurationMinutes = min(
                        1440,
                        max(1, normalized.plannedDurationMinutes)
                    )
                    normalized.pausedSeconds = normalized.pausedSeconds.isFinite
                        ? max(0, normalized.pausedSeconds)
                        : 0
                    normalized.effectiveSeconds = normalized.effectiveSeconds.isFinite
                        ? max(0, normalized.effectiveSeconds)
                        : 0
                    normalizedExecutions.append(normalized)
                }
                occurrence.executions = normalizedExecutions
                if var migration = occurrence.actualMinutesMigration {
                    migration.includedExecutionCount = min(
                        max(0, migration.includedExecutionCount),
                        normalizedExecutions.count
                    )
                    if let original = migration.originalActualMinutes, original < 0 {
                        migration.originalActualMinutes = nil
                    }
                    occurrence.actualMinutesMigration = migration
                }
                occurrence.actualMinutes = combinedActualMinutes(
                    manual: occurrence.manualActualMinutes,
                    executions: normalizedExecutions,
                    migration: occurrence.actualMinutesMigration
                )
                cleanedOccurrences.append(occurrence)
            }
            var cleanedExceptions: [WeeklyTaskException] = []
            var seenExceptions = Set<String>()
            for exception in stored.exceptions {
                let key = Self.exceptionKey(templateId: exception.templateId, date: exception.date)
                guard !seenExceptions.contains(key) else { continue }
                seenExceptions.insert(key)
                cleanedExceptions.append(exception)
            }
            // A week that is actually listed in the file counts as generated,
            // even if the user deleted every task in it.
            byStart[start] = WeeklyPlanWeek(
                weekStart: start,
                generatedAt: stored.generatedAt,
                occurrences: sortedOccurrences(cleanedOccurrences),
                review: stored.review,
                exceptions: cleanedExceptions
            )
            order.append(start)
        }
        weeks = order.sorted().compactMap { byStart[$0] }

        for week in weeks {
            if let occurrence = week.occurrences.first(where: {
                $0.timer?.needsRecoveryConfirmation == true
            }) {
                timerRecoveryNotice = TimerRecoveryNotice(
                    occurrenceId: occurrence.id,
                    title: occurrence.title,
                    weekStart: week.weekStart,
                    confirmedSeconds: occurrence.timer?.accumulatedSeconds ?? 0
                )
                break
            }
        }
    }

    private func recoverFromCorruptFile(reason: String) {
        let backupURL = makeBackupURL()
        do {
            guard let backupURL else {
                throw StoreError.malformed("无法生成备份文件名")
            }
            try fileManager.moveItem(at: fileURL, to: backupURL)
            lastLoadIssue = "周计划文件无法读取（\(reason)），已备份为 \(backupURL.lastPathComponent)"
        } catch {
            writesBlocked = true
            lastLoadIssue = "周计划文件无法读取（\(reason)），且备份失败：\(error.localizedDescription)；为避免覆盖原文件，本次不会写入周计划文件"
        }
        categories = TaskCategory.defaultCategories
        templates = []
        weeks = []
        timerRecoveryNotice = nil
        if let issue = lastLoadIssue {
            onError?(issue)
        }
    }

    // MARK: - Queries

    public func week(startingAt rawStart: LocalDate) -> WeeklyPlanWeek? {
        let start = normalizedWeekStart(rawStart)
        return weeks.first(where: { $0.weekStart == start })
    }

    public func review(weekStarting rawStart: LocalDate) -> WeeklyReview? {
        week(startingAt: rawStart)?.review
    }

    public func occurrence(id: UUID) -> WeeklyTaskOccurrence? {
        for week in weeks {
            if let match = week.occurrences.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    /// Occurrences on one day sorted by planned time (fixed times first, then
    /// tasks without a fixed start time).
    public func occurrences(on date: LocalDate) -> [WeeklyTaskOccurrence] {
        let start = normalizedWeekStart(date)
        guard let week = week(startingAt: start) else { return [] }
        return sortedOccurrences(week.occurrences.filter { $0.date == date })
    }

    public func occurrences(inWeekStarting rawStart: LocalDate) -> [WeeklyTaskOccurrence] {
        let start = normalizedWeekStart(rawStart)
        guard let week = week(startingAt: start) else { return [] }
        return sortedOccurrences(week.occurrences)
    }

    /// Weeks worth showing in history pickers: anything with tasks or a review,
    /// newest first.
    public func weeksWithContent() -> [WeeklyPlanWeek] {
        weeks
            .filter { !$0.occurrences.isEmpty || $0.review != nil }
            .sorted { $0.weekStart > $1.weekStart }
    }

    /// Planned-time order inside a day: earlier fixed times first, untimed
    /// tasks afterwards in creation order.
    public static func occurrenceComesBefore(
        _ lhs: WeeklyTaskOccurrence,
        _ rhs: WeeklyTaskOccurrence
    ) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        let leftKey = lhs.startMinute ?? Int.max
        let rightKey = rhs.startMinute ?? Int.max
        if leftKey != rightKey { return leftKey < rightKey }
        if lhs.startMinute != nil, lhs.durationMinutes != rhs.durationMinutes {
            return lhs.durationMinutes > rhs.durationMinutes
        }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private func sortedOccurrences(_ list: [WeeklyTaskOccurrence]) -> [WeeklyTaskOccurrence] {
        list.sorted(by: Self.occurrenceComesBefore)
    }

    // MARK: - Exceptions and transactions

    private static func exceptionKey(templateId: UUID, date: LocalDate) -> String {
        "\(templateId.uuidString)|\(date.iso)"
    }

    private func exception(
        templateId: UUID,
        date: LocalDate,
        inWeek index: Int
    ) -> WeeklyTaskException? {
        weeks[index].exceptions.first {
            $0.templateId == templateId && $0.date == date
        }
    }

    private func hasException(
        templateId: UUID,
        date: LocalDate,
        inWeek index: Int
    ) -> Bool {
        exception(templateId: templateId, date: date, inWeek: index) != nil
    }

    private func setException(_ exception: WeeklyTaskException, weekIndex: Int) {
        weeks[weekIndex].exceptions.removeAll {
            $0.templateId == exception.templateId && $0.date == exception.date
        }
        weeks[weekIndex].exceptions.append(exception)
        weeks[weekIndex].exceptions.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.templateId.uuidString < $1.templateId.uuidString
        }
    }

    private func removeException(templateId: UUID, date: LocalDate, weekIndex: Int) {
        weeks[weekIndex].exceptions.removeAll {
            $0.templateId == templateId && $0.date == date
        }
    }

    private struct StateSnapshot {
        let categories: [TaskCategory]
        let templates: [WeeklyTaskTemplate]
        let weeks: [WeeklyPlanWeek]
    }

    private func takeSnapshot() -> StateSnapshot {
        StateSnapshot(categories: categories, templates: templates, weeks: weeks)
    }

    private func restore(_ snapshot: StateSnapshot) {
        categories = snapshot.categories
        templates = snapshot.templates
        weeks = snapshot.weeks
    }

    private func failureMessage(for error: Error) -> String {
        let reason = (error as? StoreError)?.description ?? error.localizedDescription
        return "保存周计划失败：\(reason)"
    }

    /// Persists the current in-memory state. On failure the snapshot is
    /// restored so a failed save never looks like a successful mutation.
    @discardableResult
    private func commitOrRollback(_ snapshot: StateSnapshot) -> Bool {
        do {
            try persist()
            lastSaveError = nil
            hasPendingTimerSave = false
            onChange?()
            return true
        } catch {
            restore(snapshot)
            let message = failureMessage(for: error)
            lastSaveError = message
            onError?(message)
            return false
        }
    }

    private func commitOrThrow(_ snapshot: StateSnapshot) throws {
        do {
            try persist()
            lastSaveError = nil
            hasPendingTimerSave = false
            onChange?()
        } catch {
            restore(snapshot)
            let reason = (error as? StoreError)?.description ?? error.localizedDescription
            lastSaveError = "保存周计划失败：\(reason)"
            onError?(lastSaveError ?? "保存周计划失败")
            throw WeeklyPlanImportError.saveFailed(reason)
        }
    }

    // MARK: - Week generation

    /// Returns the week record, generating it from current templates the first
    /// time it is requested. Never regenerates an existing week, so completion
    /// records and one-off edits are never duplicated or lost. Returns nil when
    /// a newly generated week could not be saved.
    @discardableResult
    public func ensureWeek(startingAt rawStart: LocalDate) -> WeeklyPlanWeek? {
        let start = normalizedWeekStart(rawStart)
        // Existing weeks are read-only here; do not clear an unrelated pending
        // timer save error just because the UI reloaded.
        if let existing = weeks.first(where: { $0.weekStart == start }) {
            return existing
        }
        lastSaveError = nil
        let snapshot = takeSnapshot()
        let (index, created) = ensureWeekRecord(rawStart)
        if created {
            guard commitOrRollback(snapshot) else { return nil }
            return weeks.first(where: { $0.weekStart == start })
        }
        return weeks[index]
    }

    @discardableResult
    public func ensureCurrentWeek() -> WeeklyPlanWeek? {
        ensureWeek(startingAt: currentWeekStart)
    }

    /// Inserts a freshly generated week record into memory without committing.
    @discardableResult
    private func ensureWeekRecord(_ rawStart: LocalDate) -> (index: Int, created: Bool) {
        let start = normalizedWeekStart(rawStart)
        if let index = weeks.firstIndex(where: { $0.weekStart == start }) {
            return (index, false)
        }
        let record = WeeklyPlanWeek(
            weekStart: start,
            generatedAt: now(),
            occurrences: generateOccurrences(weekStart: start)
        )
        weeks.append(record)
        weeks.sort { $0.weekStart < $1.weekStart }
        let index = weeks.firstIndex(where: { $0.weekStart == start }) ?? (weeks.count - 1)
        return (index, true)
    }

    private func generateOccurrences(weekStart: LocalDate) -> [WeeklyTaskOccurrence] {
        let timestamp = now()
        var result: [WeeklyTaskOccurrence] = []
        for template in templates {
            for date in matchingDates(for: template, weekStart: weekStart) {
                result.append(makeOccurrence(template: template, on: date, createdAt: timestamp))
            }
        }
        return sortedOccurrences(result)
    }

    /// Dates in the week that match the template's weekdays and fall on or
    /// after both its creation day and an optional lower bound.
    private func matchingDates(
        for template: WeeklyTaskTemplate,
        weekStart: LocalDate,
        notBefore: LocalDate? = nil
    ) -> [LocalDate] {
        let creationDay = LocalDate(date: template.createdAt, calendar: calendar)
        let lowerBound = max(creationDay, notBefore ?? creationDay)
        var result: [LocalDate] = []
        for offset in 0..<7 {
            let date = weekStart.adding(days: offset, calendar: calendar)
            guard date >= lowerBound else { continue }
            guard template.weekdays.contains(date.weekday(calendar: calendar)) else { continue }
            result.append(date)
        }
        return result
    }

    private func makeOccurrence(
        template: WeeklyTaskTemplate,
        on date: LocalDate,
        createdAt: Date
    ) -> WeeklyTaskOccurrence {
        WeeklyTaskOccurrence(
            date: date,
            title: template.title,
            categoryId: template.categoryId,
            startMinute: template.startMinute,
            timeLabel: template.timeLabel,
            durationMinutes: template.durationMinutes,
            templateId: template.id,
            createdAt: createdAt
        )
    }

    // MARK: - Input validation

    private struct TaskFields {
        var title: String
        var categoryId: UUID
        var startMinute: Int?
        var timeLabel: String?
        var durationMinutes: Int
    }

    private func normalizeTaskFields(
        title: String,
        categoryId: UUID,
        startMinute: Int?,
        timeLabel: String?,
        durationMinutes: Int
    ) -> TaskFields? {
        let normalizedTitle = WeeklyPlanValidation.title(title)
        guard !normalizedTitle.isEmpty else { return nil }
        guard categories.contains(where: { $0.id == categoryId }) else { return nil }
        guard WeeklyPlanValidation.validDuration(durationMinutes) else { return nil }
        guard let resolved = WeeklyPlanValidation.resolvedTime(
            startMinute: startMinute,
            timeLabel: timeLabel
        ) else {
            return nil
        }
        return TaskFields(
            title: normalizedTitle,
            categoryId: categoryId,
            startMinute: resolved.startMinute,
            timeLabel: resolved.timeLabel,
            durationMinutes: durationMinutes
        )
    }

    // MARK: - Templates

    /// Creates a recurring template. If `appliedInWeekStarting` is provided,
    /// matching occurrences are also inserted into that week from
    /// `selectedDate` (or the creation day, whichever is later) onward.
    /// Already-materialized future weeks also receive the new template.
    @discardableResult
    public func addTemplate(
        title: String,
        categoryId: UUID,
        weekdays: [Weekday],
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int,
        appliedInWeekStarting rawDisplayedWeek: LocalDate? = nil,
        from selectedDate: LocalDate? = nil
    ) -> WeeklyTaskTemplate? {
        lastSaveError = nil
        let days = WeeklyPlanValidation.normalizedWeekdays(weekdays)
        guard !days.isEmpty,
              let fields = normalizeTaskFields(
                title: title,
                categoryId: categoryId,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: durationMinutes
              ) else {
            return nil
        }
        let snapshot = takeSnapshot()
        let timestamp = now()
        let creationDay = LocalDate(date: timestamp, calendar: calendar)
        let currentStart = currentWeekStart
        let displayedStart = rawDisplayedWeek.map { normalizedWeekStart($0) }

        // Generate the displayed week before the new template exists so it only
        // receives the intentionally chosen occurrences below.
        if let displayedStart {
            ensureWeekRecord(displayedStart)
        }

        let template = WeeklyTaskTemplate(
            title: fields.title,
            categoryId: fields.categoryId,
            weekdays: days,
            startMinute: fields.startMinute,
            timeLabel: fields.timeLabel,
            durationMinutes: fields.durationMinutes,
            createdAt: timestamp,
            updatedAt: timestamp
        )
        templates.append(template)

        for index in weeks.indices {
            let weekStart = weeks[index].weekStart
            if let displayedStart, weekStart == displayedStart {
                let lowerBound = max(selectedDate ?? creationDay, creationDay)
                for date in matchingDates(for: template, weekStart: weekStart, notBefore: lowerBound) {
                    insertOccurrenceIfMissing(template: template, date: date, weekIndex: index, timestamp: timestamp)
                }
                weeks[index].occurrences = sortedOccurrences(weeks[index].occurrences)
            } else if weekStart > currentStart {
                for date in matchingDates(for: template, weekStart: weekStart) {
                    insertOccurrenceIfMissing(template: template, date: date, weekIndex: index, timestamp: timestamp)
                }
                weeks[index].occurrences = sortedOccurrences(weeks[index].occurrences)
            }
        }
        guard commitOrRollback(snapshot) else { return nil }
        return template
    }

    private func insertOccurrenceIfMissing(
        template: WeeklyTaskTemplate,
        date: LocalDate,
        weekIndex: Int,
        timestamp: Date
    ) {
        let exists = weeks[weekIndex].occurrences.contains {
            $0.templateId == template.id && $0.date == date
        }
        guard !exists else { return }
        weeks[weekIndex].occurrences.append(
            makeOccurrence(template: template, on: date, createdAt: timestamp)
        )
    }

    /// Updates a recurring template. Current and archived weeks are left as
    /// they are; already-materialized future weeks are reconciled so linked,
    /// not-yet-completed occurrences follow the new definition while completed
    /// records stay intact.
    @discardableResult
    public func updateTemplate(
        id: UUID,
        title: String,
        categoryId: UUID,
        weekdays: [Weekday],
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int
    ) -> Bool {
        lastSaveError = nil
        let days = WeeklyPlanValidation.normalizedWeekdays(weekdays)
        guard !days.isEmpty,
              let fields = normalizeTaskFields(
                title: title,
                categoryId: categoryId,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: durationMinutes
              ) else {
            return false
        }
        guard let templateIndex = templates.firstIndex(where: { $0.id == id }) else { return false }
        let existing = templates[templateIndex]
        let unchanged = existing.title == fields.title
            && existing.categoryId == fields.categoryId
            && existing.weekdays == days
            && existing.startMinute == fields.startMinute
            && existing.timeLabel == fields.timeLabel
            && existing.durationMinutes == fields.durationMinutes
        guard !unchanged else { return false }

        let snapshot = takeSnapshot()
        let timestamp = now()
        let updated = WeeklyTaskTemplate(
            id: existing.id,
            title: fields.title,
            categoryId: fields.categoryId,
            weekdays: days,
            startMinute: fields.startMinute,
            timeLabel: fields.timeLabel,
            durationMinutes: fields.durationMinutes,
            createdAt: existing.createdAt,
            updatedAt: timestamp
        )
        templates[templateIndex] = updated

        let currentStart = currentWeekStart
        for index in weeks.indices where weeks[index].weekStart > currentStart {
            reconcile(weekIndex: index, template: updated, timestamp: timestamp)
        }
        return commitOrRollback(snapshot)
    }

    /// Deletes a template. Archived and current weeks keep their snapshots;
    /// future weeks drop ordinary linked uncompleted occurrences, while
    /// completed ones, single-edited exceptions and occurrences with recorded
    /// actual time are preserved as detached records.
    @discardableResult
    public func deleteTemplate(id: UUID) -> Bool {
        lastSaveError = nil
        guard let templateIndex = templates.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let snapshot = takeSnapshot()
        templates.remove(at: templateIndex)
        let currentStart = currentWeekStart
        for index in weeks.indices where weeks[index].weekStart > currentStart {
            let modifiedDates = Set(
                weeks[index].exceptions
                    .filter { $0.templateId == id && $0.kind == .modified }
                    .map(\.date)
            )
            weeks[index].occurrences = sortedOccurrences(
                weeks[index].occurrences.compactMap { occurrence in
                    guard occurrence.templateId == id else { return occurrence }
                    let keep = occurrence.isDone
                        || occurrence.actualMinutes != nil
                        || occurrence.timer != nil
                        || !occurrence.executions.isEmpty
                        || modifiedDates.contains(occurrence.date)
                    guard keep else { return nil }
                    var copy = occurrence
                    copy.templateId = nil
                    return copy
                }
            )
            weeks[index].exceptions.removeAll { $0.templateId == id }
        }
        return commitOrRollback(snapshot)
    }

    /// Rebuilds a future week's linked, not-yet-completed occurrences from the
    /// template while preserving completed ones, single-edited/deleted
    /// exceptions, occurrences with recorded actual time and detached/one-off
    /// ones.
    private func reconcile(
        weekIndex: Int,
        template: WeeklyTaskTemplate,
        timestamp: Date,
        notBefore: LocalDate? = nil,
        preservingBefore: LocalDate? = nil
    ) {
        let weekStart = weeks[weekIndex].weekStart
        let exceptionDates = Set(
            weeks[weekIndex].exceptions
                .filter { $0.templateId == template.id }
                .map(\.date)
        )
        let desired = matchingDates(for: template, weekStart: weekStart, notBefore: notBefore)
            .filter { !exceptionDates.contains($0) }
        let desiredSet = Set(desired)
        var kept: [WeeklyTaskOccurrence] = []
        var covered = Set<LocalDate>()

        for var occurrence in weeks[weekIndex].occurrences {
            guard occurrence.templateId == template.id else {
                kept.append(occurrence)
                continue
            }
            if occurrence.timer != nil || !occurrence.executions.isEmpty {
                // Timing data is bound to the occurrence; template changes
                // never alter or remove an active or recorded execution.
                kept.append(occurrence)
                covered.insert(occurrence.date)
                continue
            }
            if let preservingBefore, occurrence.date < preservingBefore {
                kept.append(occurrence)
                continue
            }
            if let exception = exception(
                templateId: template.id,
                date: occurrence.date,
                inWeek: weekIndex
            ) {
                if exception.kind == .modified {
                    kept.append(occurrence)
                    covered.insert(occurrence.date)
                } else if occurrence.isDone || occurrence.actualMinutes != nil {
                    var preserved = occurrence
                    preserved.templateId = nil
                    kept.append(preserved)
                }
                continue
            }
            if occurrence.isDone {
                kept.append(occurrence)
                covered.insert(occurrence.date)
                continue
            }
            if occurrence.actualMinutes != nil {
                // Recorded actual time belongs to the user, not the template.
                // Keep the occurrence (and association) even when its date was
                // removed from the template, updating it only when still planned.
                if desiredSet.contains(occurrence.date), !covered.contains(occurrence.date) {
                    occurrence.title = template.title
                    occurrence.categoryId = template.categoryId
                    occurrence.startMinute = template.startMinute
                    occurrence.timeLabel = template.timeLabel
                    occurrence.durationMinutes = template.durationMinutes
                }
                kept.append(occurrence)
                covered.insert(occurrence.date)
                continue
            }
            guard desiredSet.contains(occurrence.date), !covered.contains(occurrence.date) else {
                continue
            }
            occurrence.title = template.title
            occurrence.categoryId = template.categoryId
            occurrence.startMinute = template.startMinute
            occurrence.timeLabel = template.timeLabel
            occurrence.durationMinutes = template.durationMinutes
            kept.append(occurrence)
            covered.insert(occurrence.date)
        }

        for date in desired where !covered.contains(date) {
            kept.append(makeOccurrence(template: template, on: date, createdAt: timestamp))
        }
        weeks[weekIndex].occurrences = sortedOccurrences(kept)
    }

    // MARK: - One-off tasks

    @discardableResult
    public func addOneOff(
        date: LocalDate,
        title: String,
        categoryId: UUID,
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int,
        actualMinutes: Int? = nil
    ) -> WeeklyTaskOccurrence? {
        lastSaveError = nil
        guard let fields = normalizeTaskFields(
                title: title,
                categoryId: categoryId,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: durationMinutes
              ),
              WeeklyPlanValidation.validActualMinutes(actualMinutes) else {
            return nil
        }
        let snapshot = takeSnapshot()
        let (weekIndex, _) = ensureWeekRecord(date)
        let occurrence = WeeklyTaskOccurrence(
            date: date,
            title: fields.title,
            categoryId: fields.categoryId,
            startMinute: fields.startMinute,
            timeLabel: fields.timeLabel,
            durationMinutes: fields.durationMinutes,
            templateId: nil,
            actualMinutes: actualMinutes,
            manualActualMinutes: actualMinutes,
            createdAt: now()
        )
        weeks[weekIndex].occurrences.append(occurrence)
        weeks[weekIndex].occurrences = sortedOccurrences(weeks[weekIndex].occurrences)
        guard commitOrRollback(snapshot) else { return nil }
        return occurrence
    }

    // MARK: - Occurrence mutations

    @discardableResult
    public func toggleOccurrence(id: UUID) -> Bool {
        lastSaveError = nil
        guard let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard weeks[weekIndex].occurrences[occurrenceIndex].timer == nil else {
            lastTimerError = "任务正在计时，请使用「完成」或先取消计时"
            return false
        }
        lastTimerError = nil
        let snapshot = takeSnapshot()
        weeks[weekIndex].occurrences[occurrenceIndex].isDone.toggle()
        weeks[weekIndex].occurrences[occurrenceIndex].completedAt =
            weeks[weekIndex].occurrences[occurrenceIndex].isDone ? now() : nil
        return commitOrRollback(snapshot)
    }

    /// Records or clears actual time spent. This never happens automatically:
    /// checking a task off leaves `actualMinutes` untouched, and recording
    /// actual time never detaches a recurring occurrence from its template.
    @discardableResult
    public func setActualMinutes(id: UUID, minutes: Int?) -> Bool {
        lastSaveError = nil
        guard WeeklyPlanValidation.validActualMinutes(minutes),
              let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard weeks[weekIndex].occurrences[occurrenceIndex].manualActualMinutes != minutes else {
            return false
        }
        let snapshot = takeSnapshot()
        weeks[weekIndex].occurrences[occurrenceIndex].manualActualMinutes = minutes
        recomputeActualMinutes(&weeks[weekIndex].occurrences[occurrenceIndex])
        return commitOrRollback(snapshot)
    }

    /// Edits an occurrence. With `.occurrenceOnly` the occurrence keeps its
    /// template id/date association and is recorded as a modified exception,
    /// so template updates, re-imports and future syncs never overwrite it or
    /// generate a duplicate for that date. With `.template` the template is
    /// updated too: this occurrence changes, and linked, not-yet-completed
    /// occurrences after it in the current and future weeks follow; archived
    /// weeks, completed records and modified exceptions are untouched.
    @discardableResult
    public func updateOccurrence(
        id: UUID,
        title: String,
        categoryId: UUID,
        startMinute: Int?,
        timeLabel: String? = nil,
        durationMinutes: Int,
        actualMinutes: Int? = nil,
        scope: RecurringEditScope = .occurrenceOnly
    ) -> Bool {
        lastSaveError = nil
        guard let fields = normalizeTaskFields(
                title: title,
                categoryId: categoryId,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: durationMinutes
              ),
              WeeklyPlanValidation.validActualMinutes(actualMinutes),
              let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let snapshot = takeSnapshot()
        let timestamp = now()
        let original = weeks[weekIndex].occurrences[occurrenceIndex]
        let templateId: UUID? = original.templateId.flatMap { candidate in
            templates.contains(where: { $0.id == candidate }) ? candidate : nil
        }
        let effectiveScope: RecurringEditScope = templateId == nil ? .occurrenceOnly : scope

        var updated = original
        updated.title = fields.title
        updated.categoryId = fields.categoryId
        updated.startMinute = fields.startMinute
        updated.timeLabel = fields.timeLabel
        updated.durationMinutes = fields.durationMinutes
        updated.manualActualMinutes = actualMinutes
        recomputeActualMinutes(&updated)
        if effectiveScope == .occurrenceOnly {
            // Keep the original template id and date association; the
            // exception record tells template reconciliation to leave it alone.
            if let originalTemplateId = original.templateId {
                setException(
                    WeeklyTaskException(
                        templateId: originalTemplateId,
                        date: original.date,
                        kind: .modified
                    ),
                    weekIndex: weekIndex
                )
            }
        }
        weeks[weekIndex].occurrences[occurrenceIndex] = updated

        if effectiveScope == .template, let templateId,
           let templateIndex = templates.firstIndex(where: { $0.id == templateId }) {
            removeException(templateId: templateId, date: original.date, weekIndex: weekIndex)
            let existingTemplate = templates[templateIndex]
            let updatedTemplate = WeeklyTaskTemplate(
                id: existingTemplate.id,
                title: fields.title,
                categoryId: fields.categoryId,
                weekdays: existingTemplate.weekdays,
                startMinute: fields.startMinute,
                timeLabel: fields.timeLabel,
                durationMinutes: fields.durationMinutes,
                createdAt: existingTemplate.createdAt,
                updatedAt: timestamp
            )
            templates[templateIndex] = updatedTemplate

            let currentStart = currentWeekStart
            let originalDate = original.date
            for index in weeks.indices where weeks[index].weekStart >= currentStart {
                for otherIndex in weeks[index].occurrences.indices {
                    if index == weekIndex && otherIndex == occurrenceIndex { continue }
                    let other = weeks[index].occurrences[otherIndex]
                    guard other.templateId == templateId,
                          !other.isDone,
                          other.timer == nil,
                          other.executions.isEmpty,
                          other.date > originalDate,
                          !hasException(templateId: templateId, date: other.date, inWeek: index) else {
                        continue
                    }
                    weeks[index].occurrences[otherIndex].title = updatedTemplate.title
                    weeks[index].occurrences[otherIndex].categoryId = updatedTemplate.categoryId
                    weeks[index].occurrences[otherIndex].startMinute = updatedTemplate.startMinute
                    weeks[index].occurrences[otherIndex].timeLabel = updatedTemplate.timeLabel
                    weeks[index].occurrences[otherIndex].durationMinutes = updatedTemplate.durationMinutes
                }
            }
        }

        weeks[weekIndex].occurrences = sortedOccurrences(weeks[weekIndex].occurrences)
        return commitOrRollback(snapshot)
    }

    @discardableResult
    public func deleteOccurrence(id: UUID) -> Bool {
        lastSaveError = nil
        guard let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard weeks[weekIndex].occurrences[occurrenceIndex].timer == nil else {
            lastTimerError = "任务正在计时，请先完成或取消计时后再删除"
            return false
        }
        lastTimerError = nil
        let snapshot = takeSnapshot()
        let original = weeks[weekIndex].occurrences[occurrenceIndex]
        if let templateId = original.templateId {
            setException(
                WeeklyTaskException(templateId: templateId, date: original.date, kind: .deleted),
                weekIndex: weekIndex
            )
        }
        weeks[weekIndex].occurrences.remove(at: occurrenceIndex)
        return commitOrRollback(snapshot)
    }

    // MARK: - Task timing

    private func occurrenceLocation(id: UUID) -> (weekIndex: Int, occurrenceIndex: Int)? {
        for weekIndex in weeks.indices {
            if let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) {
                return (weekIndex, occurrenceIndex)
            }
        }
        return nil
    }

    private func activeTimerLocation() -> (weekIndex: Int, occurrenceIndex: Int)? {
        for weekIndex in weeks.indices {
            for occurrenceIndex in weeks[weekIndex].occurrences.indices
            where weeks[weekIndex].occurrences[occurrenceIndex].timer != nil {
                return (weekIndex, occurrenceIndex)
            }
        }
        return nil
    }

    public func activeTimerOccurrence() -> WeeklyTaskOccurrence? {
        guard let location = activeTimerLocation() else { return nil }
        return weeks[location.weekIndex].occurrences[location.occurrenceIndex]
    }

    /// Resolves wall-clock and monotonic timestamps for a timer operation.
    ///
    /// Production callers omit both values so wall timestamps come from `now`
    /// and elapsed time comes from the monotonic clock. Deterministic callers
    /// (tests and legacy debug paths) may pass an explicit wall `date`; unless
    /// they also pass `monotonicNow`, the wall date itself is used as the
    /// monotonic coordinate so existing explicit-timestamp tests stay stable.
    private func resolveTiming(
        at date: Date?,
        monotonicNow explicitMonotonic: TimeInterval?
    ) -> (wall: Date, monotonic: TimeInterval) {
        let wall = date ?? now()
        let monotonic: TimeInterval
        if let explicitMonotonic {
            monotonic = explicitMonotonic
        } else if date != nil {
            monotonic = wall.timeIntervalSinceReferenceDate
        } else {
            monotonic = monotonicNow()
        }
        return (wall, monotonic)
    }

    private func runningSegmentSeconds(until monotonic: TimeInterval) -> TimeInterval {
        guard let start = activeSegmentMonotonicStart else { return 0 }
        return max(0, monotonic - start)
    }

    private func effectiveSeconds(
        for timer: WeeklyTaskTimer,
        at monotonic: TimeInterval
    ) -> TimeInterval {
        let base = max(0, timer.accumulatedSeconds)
        guard timer.state == .running else { return base }
        return base + runningSegmentSeconds(until: monotonic)
    }

    /// Unified paused-duration calculation shared by live status and final
    /// execution records. In-process pauses use the monotonic clock (including
    /// time asleep); only pauses restored from disk without a runtime anchor
    /// fall back to persisted wall timestamps.
    private func pausedSeconds(
        for timer: WeeklyTaskTimer,
        at wall: Date,
        monotonic: TimeInterval
    ) -> TimeInterval {
        let base = max(0, timer.accumulatedPausedSeconds)
        guard timer.state == .paused else { return base }
        if let pauseStart = activePauseMonotonicStart {
            return base + max(0, monotonic - pauseStart)
        }
        if let pausedAt = timer.pausedAt {
            return base + max(0, wall.timeIntervalSince(pausedAt))
        }
        return base
    }

    public func activeTimerStatus(
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> (occurrence: WeeklyTaskOccurrence, status: WeeklyTaskTimerStatus)? {
        guard let occurrence = activeTimerOccurrence(), let timer = occurrence.timer else { return nil }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        let active = effectiveSeconds(for: timer, at: timing.monotonic)
        let paused = pausedSeconds(for: timer, at: timing.wall, monotonic: timing.monotonic)
        return (
            occurrence,
            timer.status(activeSeconds: active, pausedSeconds: paused, at: timing.wall)
        )
    }

    public func timerStatus(
        for occurrence: WeeklyTaskOccurrence,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> WeeklyTaskTimerStatus? {
        let current = self.occurrence(id: occurrence.id) ?? occurrence
        guard let timer = current.timer else { return nil }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        let active = effectiveSeconds(for: timer, at: timing.monotonic)
        let paused = pausedSeconds(for: timer, at: timing.wall, monotonic: timing.monotonic)
        return timer.status(activeSeconds: active, pausedSeconds: paused, at: timing.wall)
    }

    public func timerStatus(
        forOccurrenceId id: UUID,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> WeeklyTaskTimerStatus? {
        guard let occurrence = occurrence(id: id) else { return nil }
        return timerStatus(for: occurrence, at: date, monotonicNow: monotonicNow)
    }

    /// Keeps the in-memory timer mutation alive even when the disk write fails
    /// and marks `hasPendingTimerSave` so the UI can expose a retry action.
    /// The return value means "mutation applied in memory", not "saved";
    /// callers that need disk confirmation must check `hasPendingTimerSave`.
    @discardableResult
    private func persistTimerMutation() -> Bool {
        do {
            try persist()
            lastSaveError = nil
            hasPendingTimerSave = false
            onChange?()
            return true
        } catch {
            let message = failureMessage(for: error)
            lastSaveError = message
            hasPendingTimerSave = true
            onError?(message)
            // The UI still needs to show the new in-memory timer state and the
            // unsaved indicator; `ensureWeek` no longer clears this error on
            // ordinary reloads.
            onChange?()
            return true
        }
    }

    @discardableResult
    public func retryPendingSave(
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        guard hasPendingTimerSave else {
            lastSaveError = nil
            return true
        }
        if let location = activeTimerLocation(),
           let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer,
           timer.state == .running,
           !timer.needsRecoveryConfirmation {
            // Absorb elapsed monotonic time before writing so a successful
            // retry also acts as a confirmed checkpoint.
            let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
            var updated = timer
            updated.accumulatedSeconds = max(0, timer.accumulatedSeconds)
                + runningSegmentSeconds(until: timing.monotonic)
            updated.checkpointedAt = timing.wall
            weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = updated
            activeSegmentMonotonicStart = timing.monotonic
            lastCheckpointMonotonic = timing.monotonic
        }
        do {
            try persist()
            lastSaveError = nil
            hasPendingTimerSave = false
            onChange?()
            return true
        } catch {
            let message = failureMessage(for: error)
            lastSaveError = message
            onError?(message)
            return false
        }
    }

    /// Persists confirmed effective seconds while the timer keeps running.
    /// Called at low frequency (every 30–60 seconds), never on ticker frames.
    @discardableResult
    public func checkpointActiveTimer(
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        guard let location = activeTimerLocation(),
              let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer,
              timer.state == .running,
              !timer.needsRecoveryConfirmation,
              timerRecoveryNotice == nil else {
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        var updated = timer
        updated.accumulatedSeconds = max(0, timer.accumulatedSeconds)
            + runningSegmentSeconds(until: timing.monotonic)
        updated.checkpointedAt = timing.wall
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = updated
        activeSegmentMonotonicStart = timing.monotonic
        lastCheckpointMonotonic = timing.monotonic
        return persistTimerMutation()
    }

    /// Checkpoints only once `interval` monotonic seconds have elapsed since
    /// the last confirmed checkpoint. Repeated ticker calls therefore do no
    /// disk I/O until a checkpoint is actually due.
    @discardableResult
    public func checkpointActiveTimerIfNeeded(
        interval: TimeInterval = 30,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        guard let location = activeTimerLocation(),
              let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer,
              timer.state == .running,
              !timer.needsRecoveryConfirmation,
              timerRecoveryNotice == nil else {
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        let reference = lastCheckpointMonotonic ?? activeSegmentMonotonicStart ?? timing.monotonic
        guard timing.monotonic - reference >= max(1, interval) else { return false }
        return checkpointActiveTimer(at: timing.wall, monotonicNow: timing.monotonic)
    }

    @discardableResult
    public func startTimer(
        id: UUID,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let location = occurrenceLocation(id: id) else {
            lastTimerError = "找不到要开始计时的任务"
            return false
        }
        let occurrence = weeks[location.weekIndex].occurrences[location.occurrenceIndex]
        if occurrence.timer != nil {
            if occurrence.timer?.state == .paused {
                lastTimerError = "该任务已有暂停中的计时，请继续、完成或取消"
            }
            // A repeated click while already running is a harmless no-op.
            return false
        }
        guard !occurrence.isDone else {
            lastTimerError = "已完成的任务不能重新开始计时"
            return false
        }
        if let notice = timerRecoveryNotice {
            lastTimerError = "请先确认「\(notice.title)」的异常退出恢复提示"
            return false
        }
        if let active = activeTimerOccurrence() {
            lastTimerError = "已有任务「\(active.title)」正在计时，请先完成或取消当前计时"
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        let timer = WeeklyTaskTimer(
            state: .running,
            startedAt: timing.wall,
            segmentStartedAt: timing.wall,
            accumulatedSeconds: 0,
            accumulatedPausedSeconds: 0,
            checkpointedAt: nil,
            pausedAt: nil,
            plannedStartMinute: occurrence.startMinute,
            plannedDurationMinutes: occurrence.durationMinutes
        )
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = timer
        activeSegmentMonotonicStart = timing.monotonic
        activePauseMonotonicStart = nil
        lastCheckpointMonotonic = timing.monotonic
        return persistTimerMutation()
    }

    @discardableResult
    public func pauseTimer(
        id: UUID,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let location = occurrenceLocation(id: id) else {
            lastTimerError = "找不到要暂停的计时任务"
            return false
        }
        guard let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer else {
            if let active = activeTimerOccurrence(), active.id != id {
                lastTimerError = "当前计时任务是「\(active.title)」"
            }
            return false
        }
        guard timer.state == .running else {
            // Duplicate pause click: already paused, no extra save.
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        var updated = timer
        updated.accumulatedSeconds = max(0, timer.accumulatedSeconds)
            + runningSegmentSeconds(until: timing.monotonic)
        updated.state = .paused
        updated.segmentStartedAt = nil
        updated.pausedAt = timing.wall
        updated.checkpointedAt = timing.wall
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = updated
        activeSegmentMonotonicStart = nil
        activePauseMonotonicStart = timing.monotonic
        lastCheckpointMonotonic = nil
        return persistTimerMutation()
    }

    @discardableResult
    public func resumeTimer(
        id: UUID,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let location = occurrenceLocation(id: id) else {
            lastTimerError = "找不到要继续的计时任务"
            return false
        }
        guard let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer else {
            if let active = activeTimerOccurrence(), active.id != id {
                lastTimerError = "当前计时任务是「\(active.title)」"
            }
            return false
        }
        guard timer.state == .paused else {
            // Duplicate resume click: already running.
            return false
        }
        if timer.needsRecoveryConfirmation || timerRecoveryNotice != nil {
            lastTimerError = "请先确认异常退出恢复提示，再手动继续计时"
            return false
        }
        if let active = activeTimerOccurrence(), active.id != id {
            lastTimerError = "已有任务「\(active.title)」正在计时，请先完成或取消"
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        var updated = timer
        updated.accumulatedPausedSeconds = pausedSeconds(
            for: timer,
            at: timing.wall,
            monotonic: timing.monotonic
        )
        updated.state = .running
        updated.segmentStartedAt = timing.wall
        updated.pausedAt = nil
        updated.checkpointedAt = nil
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = updated
        activeSegmentMonotonicStart = timing.monotonic
        activePauseMonotonicStart = nil
        lastCheckpointMonotonic = timing.monotonic
        return persistTimerMutation()
    }

    @discardableResult
    public func completeTimedTask(
        id: UUID,
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let location = occurrenceLocation(id: id) else {
            lastTimerError = "找不到要完成的计时任务"
            return false
        }
        guard let timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer else {
            // Duplicate complete click after the record was saved is a no-op;
            // it must never add the same effective time twice.
            return false
        }
        if timer.needsRecoveryConfirmation || timerRecoveryNotice != nil {
            lastTimerError = "请先确认异常退出恢复提示，再完成或继续计时"
            return false
        }
        let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
        var effective = max(0, timer.accumulatedSeconds)
        if timer.state == .running {
            effective += runningSegmentSeconds(until: timing.monotonic)
        }
        effective = max(0, effective)
        let paused = pausedSeconds(
            for: timer,
            at: timing.wall,
            monotonic: timing.monotonic
        )
        let execution = WeeklyTaskExecution(
            plannedStartMinute: timer.plannedStartMinute,
            plannedDurationMinutes: timer.plannedDurationMinutes,
            actualStartedAt: timer.startedAt,
            actualCompletedAt: timing.wall,
            pausedSeconds: paused,
            effectiveSeconds: effective
        )
        var occurrence = weeks[location.weekIndex].occurrences[location.occurrenceIndex]
        occurrence.executions.append(execution)
        recomputeActualMinutes(&occurrence)
        occurrence.timer = nil
        occurrence.isDone = true
        occurrence.completedAt = timing.wall
        weeks[location.weekIndex].occurrences[location.occurrenceIndex] = occurrence
        resetRuntimeClocks()
        return persistTimerMutation()
    }

    /// Cancels the active timer session only. Existing manual actual minutes
    /// and previously completed execution records are left untouched.
    @discardableResult
    public func cancelTimer(id: UUID) -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let location = occurrenceLocation(id: id),
              weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer != nil else {
            return false
        }
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = nil
        resetRuntimeClocks()
        if timerRecoveryNotice?.occurrenceId == id {
            timerRecoveryNotice = nil
        }
        return persistTimerMutation()
    }

    @discardableResult
    public func confirmTimerRecovery() -> Bool {
        lastSaveError = nil
        lastTimerError = nil
        guard let notice = timerRecoveryNotice else { return true }
        timerRecoveryNotice = nil
        guard let location = occurrenceLocation(id: notice.occurrenceId),
              var timer = weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer else {
            return true
        }
        timer.needsRecoveryConfirmation = false
        weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = timer
        return persistTimerMutation()
    }

    /// Called on normal termination and system sleep: pauses a running timer
    /// and persists all confirmed progress. After wake the user must
    /// explicitly press 「继续」; no automatic resume happens.
    @discardableResult
    public func pauseActiveTimerForLifecycle(
        at date: Date? = nil,
        monotonicNow: TimeInterval? = nil
    ) -> Bool {
        lastSaveError = nil
        if let location = activeTimerLocation() {
            let occurrence = weeks[location.weekIndex].occurrences[location.occurrenceIndex]
            if var timer = occurrence.timer, timer.state == .running, !timer.needsRecoveryConfirmation {
                lastTimerError = nil
                let timing = resolveTiming(at: date, monotonicNow: monotonicNow)
                timer.accumulatedSeconds = max(0, timer.accumulatedSeconds)
                    + runningSegmentSeconds(until: timing.monotonic)
                timer.state = .paused
                timer.segmentStartedAt = nil
                timer.pausedAt = timing.wall
                timer.checkpointedAt = timing.wall
                weeks[location.weekIndex].occurrences[location.occurrenceIndex].timer = timer
                activeSegmentMonotonicStart = nil
                activePauseMonotonicStart = timing.monotonic
                lastCheckpointMonotonic = nil
                return persistTimerMutation()
            }
        }
        if hasPendingTimerSave {
            return retryPendingSave(at: date, monotonicNow: monotonicNow)
        }
        return true
    }

    // MARK: - Weekly review

    @discardableResult
    public func setReview(weekStarting rawStart: LocalDate, review: String, nextWeekGoals: String) -> Bool {
        lastSaveError = nil
        let start = normalizedWeekStart(rawStart)
        let trimmedReview = review.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGoals = nextWeekGoals.trimmingCharacters(in: .whitespacesAndNewlines)
        let newReview: WeeklyReview? = (trimmedReview.isEmpty && trimmedGoals.isEmpty)
            ? nil
            : WeeklyReview(review: trimmedReview, nextWeekGoals: trimmedGoals, updatedAt: now())

        let snapshot = takeSnapshot()
        let (weekIndex, _) = ensureWeekRecord(start)
        let existing = weeks[weekIndex].review
        if existing == nil && newReview == nil {
            restore(snapshot)
            return false
        }
        if let existing, let newReview,
           existing.review == newReview.review,
           existing.nextWeekGoals == newReview.nextWeekGoals {
            restore(snapshot)
            return false
        }
        weeks[weekIndex].review = newReview
        return commitOrRollback(snapshot)
    }

    // MARK: - Statistics

    public func dayStats(on date: LocalDate) -> DayStats {
        stats(for: date, occurrences: occurrences(on: date))
    }

    public func weekStats(weekStarting rawStart: LocalDate) -> WeekStats {
        let start = normalizedWeekStart(rawStart)
        let all = occurrences(inWeekStarting: start)
        let days: [DayStats] = (0..<7).map { offset in
            let date = start.adding(days: offset, calendar: calendar)
            return stats(for: date, occurrences: all.filter { $0.date == date })
        }
        let completed = all.filter(\.isDone)

        var totals: [UUID: (planned: Int, completed: Int, actualSeconds: TimeInterval, actualCount: Int)] = [:]
        for category in categories {
            totals[category.id] = (0, 0, 0, 0)
        }
        var weekSeconds: TimeInterval = 0
        var weekRecordedCount = 0
        for occurrence in all {
            let key = totals[occurrence.categoryId] != nil
                ? occurrence.categoryId
                : fallbackCategoryId()
            var entry = totals[key] ?? (0, 0, 0, 0)
            entry.planned += occurrence.durationMinutes
            if occurrence.isDone {
                entry.completed += occurrence.durationMinutes
            }
            if let contribution = actualContribution(for: occurrence) {
                entry.actualSeconds += contribution.seconds
                entry.actualCount += 1
                weekSeconds += contribution.seconds
                weekRecordedCount += 1
            }
            totals[key] = entry
        }
        let categoryDurations: [CategoryDuration] = categories.map { category in
            let entry = totals[category.id] ?? (0, 0, 0, 0)
            return CategoryDuration(
                categoryId: category.id,
                plannedMinutes: entry.planned,
                completedPlannedMinutes: entry.completed,
                actualMinutes: WeeklyTimerFormat.roundedMinutes(entry.actualSeconds),
                actualRecordedCount: entry.actualCount
            )
        }

        return WeekStats(
            weekStart: start,
            days: days,
            totalCount: all.count,
            completedCount: completed.count,
            plannedMinutes: all.reduce(0) { $0 + $1.durationMinutes },
            completedPlannedMinutes: completed.reduce(0) { $0 + $1.durationMinutes },
            actualMinutes: WeeklyTimerFormat.roundedMinutes(weekSeconds),
            actualRecordedCount: weekRecordedCount,
            categoryDurations: categoryDurations
        )
    }

    /// Day / week / month actual execution time grouped by task category.
    /// Aggregation uses raw effective seconds from completed executions and
    /// manual actual entries (or migrated legacy totals) before any rounding;
    /// occurrences without positive actual time are omitted. Reading is pure:
    /// no week is generated and no timer is touched.
    public func timeStats(
        for rawDate: LocalDate,
        granularity: TimeStatsGranularity
    ) -> TimeStats {
        let range = granularity.range(containing: rawDate, calendar: calendar)
        let validCategoryIds = Set(categories.map(\.id))
        let fallback = fallbackCategoryId()
        var categoryOrder: [UUID: Int] = [:]
        for (index, category) in categories.enumerated() {
            categoryOrder[category.id] = index
        }
        var tasksByCategory: [UUID: [TaskTimeStat]] = [:]
        var secondsByCategory: [UUID: TimeInterval] = [:]
        var totalSeconds: TimeInterval = 0
        var recordedTaskCount = 0
        var seenOccurrenceIds = Set<UUID>()

        for week in weeks {
            for occurrence in week.occurrences where range.contains(occurrence.date) {
                guard seenOccurrenceIds.insert(occurrence.id).inserted else { continue }
                guard let breakdown = actualTimeBreakdown(for: occurrence) else { continue }
                let seconds = breakdown.totalSeconds
                guard seconds > 0 else { continue }
                let categoryId = validCategoryIds.contains(occurrence.categoryId)
                    ? occurrence.categoryId
                    : fallback
                let task = TaskTimeStat(
                    id: occurrence.id,
                    title: occurrence.title,
                    date: occurrence.date,
                    categoryId: categoryId,
                    manualSeconds: breakdown.manualSeconds,
                    timerSeconds: breakdown.timerSeconds,
                    legacySeconds: breakdown.legacySeconds,
                    executionCount: breakdown.executionCount
                )
                tasksByCategory[categoryId, default: []].append(task)
                secondsByCategory[categoryId, default: 0] += seconds
                totalSeconds += seconds
                recordedTaskCount += 1
            }
        }

        let categoryStats: [CategoryTimeStat] = categories.compactMap { category in
            guard let seconds = secondsByCategory[category.id], seconds > 0 else { return nil }
            let tasks = tasksByCategory[category.id] ?? []
            return CategoryTimeStat(
                categoryId: category.id,
                name: category.name,
                colorHex: category.colorHex,
                totalSeconds: seconds,
                tasks: tasks,
                fraction: totalSeconds > 0 ? seconds / totalSeconds : 0
            )
        }.sorted { lhs, rhs in
            if abs(lhs.totalSeconds - rhs.totalSeconds) > 1e-9 {
                return lhs.totalSeconds > rhs.totalSeconds
            }
            let left = categoryOrder[lhs.categoryId] ?? Int.max
            let right = categoryOrder[rhs.categoryId] ?? Int.max
            return left < right
        }

        return TimeStats(
            granularity: granularity,
            anchorDate: rawDate,
            range: range,
            totalSeconds: totalSeconds,
            recordedTaskCount: recordedTaskCount,
            categories: categoryStats
        )
    }

    /// Aggregates raw seconds across all tasks first, then rounds once so
    /// multiple short tasks do not accumulate per-task rounding drift.
    private func stats(
        for date: LocalDate,
        occurrences: [WeeklyTaskOccurrence]
    ) -> DayStats {
        let completed = occurrences.filter(\.isDone)
        var actualSeconds: TimeInterval = 0
        var actualRecordedCount = 0
        for occurrence in occurrences {
            if let contribution = actualContribution(for: occurrence) {
                actualSeconds += contribution.seconds
                actualRecordedCount += 1
            }
        }
        return DayStats(
            date: date,
            totalCount: occurrences.count,
            completedCount: completed.count,
            plannedMinutes: occurrences.reduce(0) { $0 + $1.durationMinutes },
            completedPlannedMinutes: completed.reduce(0) { $0 + $1.durationMinutes },
            actualMinutes: WeeklyTimerFormat.roundedMinutes(actualSeconds),
            actualRecordedCount: actualRecordedCount
        )
    }

    // MARK: - Categories

    @discardableResult
    public func addCategory(name: String, colorHex: String) -> TaskCategory? {
        lastSaveError = nil
        let normalized = WeeklyPlanValidation.categoryName(name)
        guard !normalized.isEmpty, let hex = ColorHex.normalize(colorHex) else { return nil }
        guard !categories.contains(where: { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return nil
        }
        let snapshot = takeSnapshot()
        let category = TaskCategory(name: normalized, colorHex: hex)
        categories.append(category)
        guard commitOrRollback(snapshot) else { return nil }
        return category
    }

    @discardableResult
    public func updateCategory(id: UUID, name: String, colorHex: String) -> Bool {
        lastSaveError = nil
        let normalized = WeeklyPlanValidation.categoryName(name)
        guard !normalized.isEmpty, let hex = ColorHex.normalize(colorHex) else { return false }
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return false }
        guard !categories.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            return false
        }
        guard categories[index].name != normalized || categories[index].colorHex != hex else {
            return false
        }
        let snapshot = takeSnapshot()
        categories[index].name = normalized
        categories[index].colorHex = hex
        return commitOrRollback(snapshot)
    }

    public func isCategoryInUse(id: UUID) -> Bool {
        if templates.contains(where: { $0.categoryId == id }) { return true }
        return weeks.contains { week in
            week.occurrences.contains(where: { $0.categoryId == id })
        }
    }

    /// Only unused categories can be removed, so historical records never lose
    /// their category by accident.
    @discardableResult
    public func deleteCategory(id: UUID) -> Bool {
        lastSaveError = nil
        guard categories.count > 1,
              let index = categories.firstIndex(where: { $0.id == id }),
              !isCategoryInUse(id: id) else {
            return false
        }
        let snapshot = takeSnapshot()
        categories.remove(at: index)
        return commitOrRollback(snapshot)
    }

    // MARK: - Import

    public struct ImportResult: Equatable {
        public var categoriesAdded: Int
        public var categoriesUpdated: Int
        public var templatesAdded: Int
        public var templatesUpdated: Int
        public var currentWeekOccurrences: Int
        public var weekStart: LocalDate
    }

    /// Applies a locally supplied plan template. Categories are matched by
    /// name; templates are upserted by title. The current and future weeks are
    /// reconciled idempotently (no duplicates, completed occurrences and
    /// single-edit/delete exceptions kept), archived weeks stay untouched, and
    /// the current week only starts generating/updating from the import day.
    /// A failed save rolls back all changes and throws `.saveFailed`.
    @discardableResult
    public func importPlan(_ plan: WeeklyPlanImport) throws -> ImportResult {
        lastSaveError = nil
        let snapshot = takeSnapshot()
        do {
            var categoriesAdded = 0
            var categoriesUpdated = 0
            var templatesAdded = 0
            var templatesUpdated = 0

            for entry in plan.categories {
                let name = WeeklyPlanValidation.categoryName(entry.name)
                guard !name.isEmpty else {
                    throw WeeklyPlanImportError.invalidCategory("分类名称为空")
                }
                var hex: String?
                if let raw = entry.colorHex {
                    guard let normalized = ColorHex.normalize(raw) else {
                        throw WeeklyPlanImportError.invalidCategory("分类「\(name)」的颜色格式应为 #RRGGBB")
                    }
                    hex = normalized
                }
                if let index = categories.firstIndex(where: {
                    $0.name.caseInsensitiveCompare(name) == .orderedSame
                }) {
                    if let hex, categories[index].colorHex != hex {
                        categories[index].colorHex = hex
                        categoriesUpdated += 1
                    }
                } else {
                    let fallback = hex
                        ?? TaskCategory.fallbackColors[categories.count % TaskCategory.fallbackColors.count]
                    categories.append(TaskCategory(name: name, colorHex: fallback))
                    categoriesAdded += 1
                }
            }

            let timestamp = now()
            let importDay = LocalDate(date: timestamp, calendar: calendar)
            let currentStart = LocalDate.weekStart(for: importDay, calendar: calendar)
            var importedTemplateIds: [UUID] = []

            for entry in plan.templates {
                let title = WeeklyPlanValidation.title(entry.title)
                guard !title.isEmpty else {
                    throw WeeklyPlanImportError.invalidTemplate("title 为空")
                }
                let normalizedCategory = WeeklyPlanValidation.categoryName(entry.categoryName)
                let categoryName = normalizedCategory.isEmpty ? "其他" : normalizedCategory
                let categoryId: UUID
                if let existingCategory = categories.first(where: {
                    $0.name.caseInsensitiveCompare(categoryName) == .orderedSame
                }) {
                    categoryId = existingCategory.id
                } else {
                    var hex: String?
                    if let raw = entry.colorHex {
                        guard let normalized = ColorHex.normalize(raw) else {
                            throw WeeklyPlanImportError.invalidTemplate("「\(title)」的颜色格式应为 #RRGGBB")
                        }
                        hex = normalized
                    }
                    let fallback = hex
                        ?? TaskCategory.fallbackColors[categories.count % TaskCategory.fallbackColors.count]
                    let newCategory = TaskCategory(name: categoryName, colorHex: fallback)
                    categories.append(newCategory)
                    categoryId = newCategory.id
                    categoriesAdded += 1
                }

                let days = WeeklyPlanValidation.normalizedWeekdays(entry.weekdays)
                guard !days.isEmpty else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」至少要选择一天")
                }
                guard WeeklyPlanValidation.validDuration(entry.durationMinutes) else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」的 durationMinutes 应为 1–1440")
                }
                guard let resolved = WeeklyPlanValidation.resolvedTime(
                    startMinute: entry.startMinute,
                    timeLabel: entry.timeLabel
                ) else {
                    throw WeeklyPlanImportError.invalidTemplate("「\(title)」的开始时间无效")
                }

                if let index = templates.firstIndex(where: {
                    $0.title.caseInsensitiveCompare(title) == .orderedSame
                }) {
                    let existing = templates[index]
                    let updated = WeeklyTaskTemplate(
                        id: existing.id,
                        title: title,
                        categoryId: categoryId,
                        weekdays: days,
                        startMinute: resolved.startMinute,
                        timeLabel: resolved.timeLabel,
                        durationMinutes: entry.durationMinutes,
                        createdAt: existing.createdAt,
                        updatedAt: timestamp
                    )
                    let changed = existing.title != updated.title
                        || existing.categoryId != updated.categoryId
                        || existing.weekdays != updated.weekdays
                        || existing.startMinute != updated.startMinute
                        || existing.timeLabel != updated.timeLabel
                        || existing.durationMinutes != updated.durationMinutes
                    templates[index] = updated
                    if changed { templatesUpdated += 1 }
                    importedTemplateIds.append(updated.id)
                } else {
                    // New templates start on the import day: the current week
                    // gets records from today onward, not for earlier days.
                    let template = WeeklyTaskTemplate(
                        title: title,
                        categoryId: categoryId,
                        weekdays: days,
                        startMinute: resolved.startMinute,
                        timeLabel: resolved.timeLabel,
                        durationMinutes: entry.durationMinutes,
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                    templates.append(template)
                    templatesAdded += 1
                    importedTemplateIds.append(template.id)
                }
            }

            let (currentIndex, _) = ensureWeekRecord(currentStart)
            let reconcileTimestamp = now()
            for index in weeks.indices where weeks[index].weekStart >= currentStart {
                let isCurrentWeek = weeks[index].weekStart == currentStart
                for templateId in importedTemplateIds {
                    guard let template = templates.first(where: { $0.id == templateId }) else { continue }
                    reconcile(
                        weekIndex: index,
                        template: template,
                        timestamp: reconcileTimestamp,
                        notBefore: isCurrentWeek ? importDay : nil,
                        preservingBefore: isCurrentWeek ? importDay : nil
                    )
                }
            }
            let result = ImportResult(
                categoriesAdded: categoriesAdded,
                categoriesUpdated: categoriesUpdated,
                templatesAdded: templatesAdded,
                templatesUpdated: templatesUpdated,
                currentWeekOccurrences: weeks[currentIndex].occurrences.count,
                weekStart: currentStart
            )
            try commitOrThrow(snapshot)
            return result
        } catch {
            restore(snapshot)
            throw error
        }
    }

    // MARK: - Persistence

    private func persist() throws {
        guard !writesBlocked else { throw StoreError.writesBlocked }
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let envelope = FileEnvelope(
            version: Self.currentVersion,
            categories: categories,
            templates: templates,
            weeks: weeks
        )
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: [.atomic])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func makeBackupURL() -> URL? {
        let directory = fileURL.deletingLastPathComponent()
        let stamp = Int(now().timeIntervalSince1970)
        let base = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "json" : fileURL.pathExtension
        let candidate = directory.appendingPathComponent("\(base).corrupt-\(stamp).\(ext)")
        return fileManager.fileExists(atPath: candidate.path)
            ? directory.appendingPathComponent(
                "\(base).corrupt-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)"
            )
            : candidate
    }
}
