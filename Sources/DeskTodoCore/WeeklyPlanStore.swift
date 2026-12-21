import Foundation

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

        var description: String {
            switch self {
            case .unsupportedVersion(let version):
                return "版本不受支持（v\(version)）"
            case .malformed(let reason):
                return reason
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

    /// Called after every successful mutation (and after a failed save, so the
    /// UI can reflect the in-memory state and show an error).
    public var onChange: (() -> Void)?
    public var onError: ((String) -> Void)?

    private let fileManager: FileManager
    private let now: () -> Date
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        fileURL: URL,
        calendar: Calendar = .weeklyPlan(),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.calendar = calendar
        self.fileManager = fileManager
        self.now = now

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
    public func load() {
        lastLoadIssue = nil
        lastSaveError = nil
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
                if !WeeklyPlanValidation.validActualMinutes(occurrence.actualMinutes) {
                    occurrence.actualMinutes = nil
                }
                if occurrence.isDone {
                    occurrence.completedAt = occurrence.completedAt ?? occurrence.createdAt
                } else {
                    occurrence.completedAt = nil
                }
                cleanedOccurrences.append(occurrence)
            }
            // A week that is actually listed in the file counts as generated,
            // even if the user deleted every task in it.
            byStart[start] = WeeklyPlanWeek(
                weekStart: start,
                generatedAt: stored.generatedAt,
                occurrences: sortedOccurrences(cleanedOccurrences),
                review: stored.review
            )
            order.append(start)
        }
        weeks = order.sorted().compactMap { byStart[$0] }
    }

    private func recoverFromCorruptFile(reason: String) {
        let backupURL = makeBackupURL()
        do {
            if let backupURL {
                try fileManager.moveItem(at: fileURL, to: backupURL)
                lastLoadIssue = "周计划文件无法读取（\(reason)），已备份为 \(backupURL.lastPathComponent)"
            } else {
                lastLoadIssue = "周计划文件无法读取（\(reason)），已从空计划开始"
            }
        } catch {
            lastLoadIssue = "周计划文件无法读取（\(reason)），且备份失败：\(error.localizedDescription)"
        }
        categories = TaskCategory.defaultCategories
        templates = []
        weeks = []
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

    // MARK: - Week generation

    /// Returns the week record, generating it from current templates the first
    /// time it is requested. Never regenerates an existing week, so completion
    /// records and one-off edits are never duplicated or lost.
    @discardableResult
    public func ensureWeek(startingAt rawStart: LocalDate) -> WeeklyPlanWeek {
        let (index, created) = ensureWeekRecord(rawStart)
        if created { commit() }
        return weeks[index]
    }

    @discardableResult
    public func ensureCurrentWeek() -> WeeklyPlanWeek {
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
        commit()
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
        commit()
        return true
    }

    /// Deletes a template. Archived and current weeks keep their snapshots;
    /// future weeks drop linked uncompleted occurrences, while completed ones
    /// are preserved as detached records.
    @discardableResult
    public func deleteTemplate(id: UUID) -> Bool {
        guard let templateIndex = templates.firstIndex(where: { $0.id == id }) else {
            return false
        }
        templates.remove(at: templateIndex)
        let currentStart = currentWeekStart
        for index in weeks.indices where weeks[index].weekStart > currentStart {
            weeks[index].occurrences = sortedOccurrences(
                weeks[index].occurrences.compactMap { occurrence in
                    guard occurrence.templateId == id else { return occurrence }
                    if occurrence.isDone {
                        var copy = occurrence
                        copy.templateId = nil
                        return copy
                    }
                    return nil
                }
            )
        }
        commit()
        return true
    }

    /// Rebuilds a future week's linked, not-yet-completed occurrences from the
    /// template while preserving completed ones and detached/one-off ones.
    private func reconcile(weekIndex: Int, template: WeeklyTaskTemplate, timestamp: Date) {
        let weekStart = weeks[weekIndex].weekStart
        let desired = matchingDates(for: template, weekStart: weekStart)
        let desiredSet = Set(desired)
        var kept: [WeeklyTaskOccurrence] = []
        var covered = Set<LocalDate>()

        for var occurrence in weeks[weekIndex].occurrences {
            guard occurrence.templateId == template.id else {
                kept.append(occurrence)
                continue
            }
            if occurrence.isDone {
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
            createdAt: now()
        )
        weeks[weekIndex].occurrences.append(occurrence)
        weeks[weekIndex].occurrences = sortedOccurrences(weeks[weekIndex].occurrences)
        commit()
        return occurrence
    }

    // MARK: - Occurrence mutations

    @discardableResult
    public func toggleOccurrence(id: UUID) -> Bool {
        guard let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        weeks[weekIndex].occurrences[occurrenceIndex].isDone.toggle()
        weeks[weekIndex].occurrences[occurrenceIndex].completedAt =
            weeks[weekIndex].occurrences[occurrenceIndex].isDone ? now() : nil
        commit()
        return true
    }

    /// Records or clears actual time spent. This never happens automatically:
    /// checking a task off leaves `actualMinutes` untouched.
    @discardableResult
    public func setActualMinutes(id: UUID, minutes: Int?) -> Bool {
        guard WeeklyPlanValidation.validActualMinutes(minutes),
              let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard weeks[weekIndex].occurrences[occurrenceIndex].actualMinutes != minutes else {
            return false
        }
        weeks[weekIndex].occurrences[occurrenceIndex].actualMinutes = minutes
        commit()
        return true
    }

    /// Edits an occurrence. With `.occurrenceOnly` the occurrence is detached
    /// from its template (which stays unchanged). With `.template` the
    /// template is updated too: this occurrence changes, and linked,
    /// not-yet-completed occurrences after it in the current and future weeks
    /// follow; archived weeks and completed records are untouched.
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
        updated.actualMinutes = actualMinutes
        if effectiveScope == .occurrenceOnly {
            updated.templateId = nil
        }
        weeks[weekIndex].occurrences[occurrenceIndex] = updated

        if effectiveScope == .template, let templateId,
           let templateIndex = templates.firstIndex(where: { $0.id == templateId }) {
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
                          other.date > originalDate else {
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
        commit()
        return true
    }

    @discardableResult
    public func deleteOccurrence(id: UUID) -> Bool {
        guard let weekIndex = weeks.firstIndex(where: { $0.occurrences.contains(where: { $0.id == id }) }),
              let occurrenceIndex = weeks[weekIndex].occurrences.firstIndex(where: { $0.id == id }) else {
            return false
        }
        weeks[weekIndex].occurrences.remove(at: occurrenceIndex)
        commit()
        return true
    }

    // MARK: - Weekly review

    @discardableResult
    public func setReview(weekStarting rawStart: LocalDate, review: String, nextWeekGoals: String) -> Bool {
        let start = normalizedWeekStart(rawStart)
        let trimmedReview = review.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGoals = nextWeekGoals.trimmingCharacters(in: .whitespacesAndNewlines)
        let newReview: WeeklyReview? = (trimmedReview.isEmpty && trimmedGoals.isEmpty)
            ? nil
            : WeeklyReview(review: trimmedReview, nextWeekGoals: trimmedGoals, updatedAt: now())

        let (weekIndex, _) = ensureWeekRecord(start)
        let existing = weeks[weekIndex].review
        if existing == nil && newReview == nil { return false }
        if let existing, let newReview,
           existing.review == newReview.review,
           existing.nextWeekGoals == newReview.nextWeekGoals {
            return false
        }
        weeks[weekIndex].review = newReview
        commit()
        return true
    }

    // MARK: - Statistics

    public func dayStats(on date: LocalDate) -> DayStats {
        Self.stats(for: date, occurrences: occurrences(on: date))
    }

    public func weekStats(weekStarting rawStart: LocalDate) -> WeekStats {
        let start = normalizedWeekStart(rawStart)
        let all = occurrences(inWeekStarting: start)
        let days: [DayStats] = (0..<7).map { offset in
            let date = start.adding(days: offset, calendar: calendar)
            return Self.stats(for: date, occurrences: all.filter { $0.date == date })
        }
        let completed = all.filter(\.isDone)
        let actualValues = all.compactMap(\.actualMinutes)

        var totals: [UUID: (planned: Int, completed: Int, actual: Int, actualCount: Int)] = [:]
        for category in categories {
            totals[category.id] = (0, 0, 0, 0)
        }
        for occurrence in all {
            let key = totals[occurrence.categoryId] != nil
                ? occurrence.categoryId
                : fallbackCategoryId()
            var entry = totals[key] ?? (0, 0, 0, 0)
            entry.planned += occurrence.durationMinutes
            if occurrence.isDone {
                entry.completed += occurrence.durationMinutes
            }
            if let actual = occurrence.actualMinutes {
                entry.actual += actual
                entry.actualCount += 1
            }
            totals[key] = entry
        }
        let categoryDurations: [CategoryDuration] = categories.map { category in
            let entry = totals[category.id] ?? (0, 0, 0, 0)
            return CategoryDuration(
                categoryId: category.id,
                plannedMinutes: entry.planned,
                completedPlannedMinutes: entry.completed,
                actualMinutes: entry.actual,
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
            actualMinutes: actualValues.reduce(0, +),
            actualRecordedCount: actualValues.count,
            categoryDurations: categoryDurations
        )
    }

    private static func stats(
        for date: LocalDate,
        occurrences: [WeeklyTaskOccurrence]
    ) -> DayStats {
        let completed = occurrences.filter(\.isDone)
        let actualValues = occurrences.compactMap(\.actualMinutes)
        return DayStats(
            date: date,
            totalCount: occurrences.count,
            completedCount: completed.count,
            plannedMinutes: occurrences.reduce(0) { $0 + $1.durationMinutes },
            completedPlannedMinutes: completed.reduce(0) { $0 + $1.durationMinutes },
            actualMinutes: actualValues.reduce(0, +),
            actualRecordedCount: actualValues.count
        )
    }

    // MARK: - Categories

    @discardableResult
    public func addCategory(name: String, colorHex: String) -> TaskCategory? {
        let normalized = WeeklyPlanValidation.categoryName(name)
        guard !normalized.isEmpty, let hex = ColorHex.normalize(colorHex) else { return nil }
        guard !categories.contains(where: { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return nil
        }
        let category = TaskCategory(name: normalized, colorHex: hex)
        categories.append(category)
        commit()
        return category
    }

    @discardableResult
    public func updateCategory(id: UUID, name: String, colorHex: String) -> Bool {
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
        categories[index].name = normalized
        categories[index].colorHex = hex
        commit()
        return true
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
        guard categories.count > 1,
              let index = categories.firstIndex(where: { $0.id == id }),
              !isCategoryInUse(id: id) else {
            return false
        }
        categories.remove(at: index)
        commit()
        return true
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
    /// reconciled idempotently (no duplicates, completed occurrences kept),
    /// while archived weeks stay untouched.
    @discardableResult
    public func importPlan(_ plan: WeeklyPlanImport) throws -> ImportResult {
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

        let currentStart = currentWeekStart
        let importAnchor = currentStart.date(in: calendar)
        var importedTemplateIds: [UUID] = []

        for entry in plan.templates {
            let title = WeeklyPlanValidation.title(entry.title)
            guard !title.isEmpty else {
                throw WeeklyPlanImportError.invalidTemplate("title 为空")
            }
            let categoryName = WeeklyPlanValidation.categoryName(entry.categoryName)
            guard !categoryName.isEmpty else {
                throw WeeklyPlanImportError.invalidTemplate("「\(title)」缺少 category")
            }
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
            let timestamp = now()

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
                // Anchor imported templates at Monday so the current week is
                // complete, while earlier weeks still never get generated.
                let template = WeeklyTaskTemplate(
                    title: title,
                    categoryId: categoryId,
                    weekdays: days,
                    startMinute: resolved.startMinute,
                    timeLabel: resolved.timeLabel,
                    durationMinutes: entry.durationMinutes,
                    createdAt: importAnchor,
                    updatedAt: timestamp
                )
                templates.append(template)
                templatesAdded += 1
                importedTemplateIds.append(template.id)
            }
        }

        let (currentIndex, _) = ensureWeekRecord(currentStart)
        let timestamp = now()
        for index in weeks.indices where weeks[index].weekStart >= currentStart {
            for templateId in importedTemplateIds {
                guard let template = templates.first(where: { $0.id == templateId }) else { continue }
                reconcile(weekIndex: index, template: template, timestamp: timestamp)
            }
        }
        commit()
        return ImportResult(
            categoriesAdded: categoriesAdded,
            categoriesUpdated: categoriesUpdated,
            templatesAdded: templatesAdded,
            templatesUpdated: templatesUpdated,
            currentWeekOccurrences: weeks[currentIndex].occurrences.count,
            weekStart: currentStart
        )
    }

    // MARK: - Persistence

    private func commit() {
        do {
            try persist()
            lastSaveError = nil
        } catch {
            let message = "保存周计划失败：\(error.localizedDescription)"
            lastSaveError = message
            onError?(message)
        }
        onChange?()
    }

    private func persist() throws {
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
