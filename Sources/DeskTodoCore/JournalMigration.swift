import Foundation

public struct JournalMigrationReport: Equatable {
    public var performed: Bool = false
    public var importedTodos: Int = 0
    public var importedOccurrences: Int = 0
    public var importedTemplates: Int = 0
    public var importedReviews: Int = 0
    public var backups: [String] = []
    public var issues: [String] = []
    public var error: String?
    public var pendingSources: [String] = []

    public init() {}
}

/// One-time, idempotent import of the old `todos.json` and
/// `weekly-plans.json` into `journal.json`. The legacy files are never
/// modified; timestamped copies are made before the new journal is written.
/// Failed sources are recorded as pending and retried independently without
/// re-importing sources that already succeeded.
public enum JournalMigration {
    private struct LegacyTodosEnvelope: Codable {
        var version: Int
        var items: [TodoItem]
    }

    private struct LegacyWeeklyEnvelope: Codable {
        var version: Int
        var categories: [TaskCategory]
        var templates: [WeeklyTaskTemplate]
        var weeks: [WeeklyPlanWeek]
    }

    private struct LegacyMonthlyBundle: Encodable {
        var month: JournalMonth
        var weeks: [WeeklyPlanWeek]
    }

    private enum MigrationError: Error, CustomStringConvertible {
        case unsupportedVersion(String, Int)
        case unreadable(String)

        var description: String {
            switch self {
            case .unsupportedVersion(let file, let version):
                return "\(file) 版本不受支持（v\(version)）"
            case .unreadable(let file):
                return "\(file) 无法读取"
            }
        }
    }

    private static let todosFileName = "todos.json"
    private static let weeklyFileName = "weekly-plans.json"
    private static let sourceFileNames = [todosFileName, weeklyFileName]
    private static let weeklyReviewMergeMarker = "【旧版周复盘·迁移合并】"
    private static let weeklyGoalMergeMarker = "【旧版周目标·迁移合并】"

    private static func makeDecoder() -> JSONDecoder {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = fractional.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(raw)"
            )
        }
        return decoder
    }

    private static func makeEncoder() -> JSONEncoder {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        return encoder
    }

    private static func rawJSON<T: Encodable>(_ value: T, encoder: JSONEncoder) -> String? {
        guard let data = try? encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Serializes an already-decoded raw JSON object/array so fields unknown
    /// to this build remain in the read-only legacy provenance instead of
    /// being silently dropped by a model round-trip.
    private static func rawJSON(any value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(
                withJSONObject: value,
                options: [.sortedKeys, .withoutEscapingSlashes]
              ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public static func hasLegacyFiles(
        in dataDirectory: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        sourceFileNames.contains {
            fileManager.fileExists(atPath: dataDirectory.appendingPathComponent($0).path)
        }
    }

    private static func backupExistingFile(
        _ url: URL,
        stamp: Int,
        fileManager: FileManager
    ) throws -> String {
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        var candidate = directory.appendingPathComponent("\(base).backup-\(stamp).\(ext)")
        if fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(
                "\(base).backup-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)"
            )
        }
        try fileManager.copyItem(at: url, to: candidate)
        return candidate.lastPathComponent
    }

    public static func migrateIfNeeded(
        dataDirectory: URL,
        store: BulletJournalStore,
        calendar: Calendar = .weeklyPlan(),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init
    ) -> JournalMigrationReport {
        var report = JournalMigrationReport()
        if store.loadState == .notLoaded {
            store.load()
        } else if store.writeProtection?.canRetryMigration == true
                    || store.loadState == .missing
                    || store.isEmptyJournal
                    || store.migrationState != nil {
            // A retry must not trust stale in-memory state: if journal.json now
            // exists (including one restored by the user), reload it first.
            _ = store.reloadJournalFromDiskIfPresent()
        }
        guard store.canRunLegacyMigration else { return report }

        let existingNames = Set(sourceFileNames.filter {
            fileManager.fileExists(atPath: dataDirectory.appendingPathComponent($0).path)
        })
        let previousState = store.migrationState
        var candidateNames: [String]

        switch store.loadState {
        case .missing:
            // No journal exists yet: import every present legacy file.
            candidateNames = sourceFileNames.filter(existingNames.contains)
        case .loaded:
            if let state = previousState {
                if let pending = state.pendingSources {
                    // Explicit retry list written by the current migration.
                    candidateNames = pending.map(\.fileName)
                } else {
                    // Older state without pending metadata: retry any legacy
                    // file that is not already listed as successfully imported.
                    let completed = Set(state.sources.map(\.fileName))
                    candidateNames = sourceFileNames.filter {
                        existingNames.contains($0) && !completed.contains($0)
                    }
                }
            } else if store.isEmptyJournal {
                // Recover the empty placeholder created by an older build after
                // a failed migration, provided the journal has no user data.
                candidateNames = sourceFileNames.filter(existingNames.contains)
            } else {
                // Current journal already has user content and no migration
                // bookkeeping; never guess or merge legacy files into it.
                return report
            }
        case .unsupportedVersion, .unknownField, .unknownEnumValue, .incompatibleStructure,
             .recoveredFromCorruption, .notLoaded:
            return report
        }

        var seenNames = Set<String>()
        candidateNames = candidateNames.filter { seenNames.insert($0).inserted }
        guard !candidateNames.isEmpty else { return report }

        let timestamp = now()
        let stamp = Int(timestamp.timeIntervalSince1970)
        let missingCandidateNames = candidateNames.filter { !existingNames.contains($0) }
        let attemptedNames = candidateNames.filter { existingNames.contains($0) }
        var issues = previousState?.issues ?? []
        var sources = previousState?.sources ?? []
        var pendingByFile: [String: JournalMigrationPendingSource] = [:]

        for missingName in missingCandidateNames {
            issues.removeAll { $0.hasPrefix("\(missingName) 迁移失败：") }
            issues.append("\(missingName) 已不存在，跳过旧版数据重试")
        }

        func orderedSources() -> [JournalMigrationSource] {
            sourceFileNames.compactMap { name in
                sources.last(where: { $0.fileName == name })
            }
        }

        // If the only pending files disappeared, persist the cleared state.
        if attemptedNames.isEmpty {
            let pending = sourceFileNames.compactMap { pendingByFile[$0] }
            let state = JournalMigrationState(
                migratedAt: previousState?.migratedAt ?? timestamp,
                sources: orderedSources(),
                issues: issues,
                pendingSources: pending.isEmpty ? nil : pending
            )
            let payload = JournalMigrationPayload(
                entries: store.entries,
                collections: store.collections,
                dailyReflections: store.dailyReflections,
                monthlyReflections: store.monthlyReflections,
                migrationState: state
            )
            guard store.installMigration(payload) else {
                report.error = "无法清除旧版迁移待重试状态：\(store.lastSaveError ?? "保存失败")"
                report.issues = issues + [report.error!]
                return report
            }
            report.performed = true
            report.issues = issues
            return report
        }

        let todosURL = dataDirectory.appendingPathComponent(todosFileName)
        let weeklyURL = dataDirectory.appendingPathComponent(weeklyFileName)
        var backups: [String] = []
        var backupByFile: [String: String] = [:]

        // Back up only the legacy files being attempted before writing
        // anything. If a backup fails, abort without touching journal.json.
        do {
            for name in attemptedNames {
                let url = name == todosFileName ? todosURL : weeklyURL
                let backup = try backupExistingFile(url, stamp: stamp, fileManager: fileManager)
                backups.append(backup)
                backupByFile[name] = backup
            }
        } catch {
            report.error = "旧版数据备份失败，已保留原文件且未开始迁移：\(error.localizedDescription)"
            report.issues = [report.error!]
            report.pendingSources = previousState?.pendingSources?.map(\.fileName) ?? attemptedNames
            if store.migrationState == nil && store.isEmptyJournal {
                store.blockWritesForMigrationFailure(report.error!)
            }
            return report
        }

        func orderedPending() -> [JournalMigrationPendingSource] {
            sourceFileNames.compactMap { pendingByFile[$0] }
        }

        let decoder = makeDecoder()
        let encoder = makeEncoder()

        // Seed working state from the existing journal so retries append only
        // the newly imported source and preserve everything already saved.
        var entries = store.entries
        var collections = store.collections
        let dailyReflections = store.dailyReflections
        var monthlyReflections = store.monthlyReflections
        var usedEntryIDs = Set(entries.map(\.id))
        var usedCollectionIDs = Set(collections.map(\.id))
        var usedCollectionNames = Set(collections.map {
            JournalValidation.normalizeLine($0.name).lowercased()
        })

        func uniqueEntryID(_ preferred: UUID) -> UUID {
            if usedEntryIDs.insert(preferred).inserted { return preferred }
            var fresh = UUID()
            while !usedEntryIDs.insert(fresh).inserted { fresh = UUID() }
            return fresh
        }

        func uniqueCollectionID(_ preferred: UUID) -> UUID {
            if usedCollectionIDs.insert(preferred).inserted { return preferred }
            var fresh = UUID()
            while !usedCollectionIDs.insert(fresh).inserted { fresh = UUID() }
            return fresh
        }

        func uniqueCollectionName(_ raw: String) -> String {
            let base = JournalValidation.normalizeLine(raw)
            let fallback = base.isEmpty ? "未命名合集" : base
            var candidate = fallback
            var suffix = 2
            while usedCollectionNames.contains(candidate.lowercased()) {
                candidate = "\(fallback) (\(suffix))"
                suffix += 1
            }
            usedCollectionNames.insert(candidate.lowercased())
            return candidate
        }

        func recordSuccess(fileName: String, importedCount: Int) {
            let source = JournalMigrationSource(
                fileName: fileName,
                backupFileName: backupByFile[fileName]
                    ?? sources.last(where: { $0.fileName == fileName })?.backupFileName
                    ?? "",
                itemCount: importedCount
            )
            sources.removeAll { $0.fileName == fileName }
            sources.append(source)
            pendingByFile[fileName] = nil
            issues.removeAll { $0.hasPrefix("\(fileName) 迁移失败：") }
        }

        func recordFailure(fileName: String, error: Error) {
            let reason = (error as? MigrationError)?.description ?? "格式错误"
            issues.removeAll { $0.hasPrefix("\(fileName) 迁移失败：") }
            issues.append("\(fileName) 迁移失败：\(reason)；原文件与备份未改动，将在下次启动重试")
            pendingByFile[fileName] = JournalMigrationPendingSource(
                fileName: fileName,
                lastError: reason,
                lastAttemptAt: timestamp
            )
        }

        // MARK: todos.json
        if attemptedNames.contains(todosFileName) {
            do {
                let data = try Data(contentsOf: todosURL)
                let envelope = try decoder.decode(LegacyTodosEnvelope.self, from: data)
                guard envelope.version == 1 else {
                    throw MigrationError.unsupportedVersion(todosFileName, envelope.version)
                }
                let rawRoot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let rawItems = rawRoot?["items"] as? [[String: Any]] ?? []
                var imported = 0
                for (itemIndex, item) in envelope.items.enumerated() {
                    let title = JournalValidation.normalizeLine(item.title)
                    guard !title.isEmpty else {
                        issues.append("待办中有空白标题记录，原文件与备份已保留")
                        continue
                    }
                    let created = LocalDate(date: item.createdAt, calendar: calendar)
                    let raw = itemIndex < rawItems.count
                        ? rawJSON(any: rawItems[itemIndex])
                        : rawJSON(item, encoder: encoder)
                    var summary = "旧版待办 · 创建于 \(created.iso)"
                    if item.isDone {
                        if let completedAt = item.completedAt {
                            summary += " · 完成于 \(LocalDate(date: completedAt, calendar: calendar).iso)"
                        } else {
                            summary += " · 已完成"
                        }
                    }
                    let entry = JournalEntry(
                        id: uniqueEntryID(item.id),
                        kind: .task,
                        state: item.isDone ? .completed : .open,
                        text: title,
                        location: .daily(created),
                        createdAt: item.createdAt,
                        updatedAt: item.completedAt ?? item.createdAt,
                        legacyDetail: JournalLegacyDetail(
                            source: "旧版待办",
                            summary: summary,
                            rawJSON: raw
                        )
                    )
                    entries.append(entry)
                    imported += 1
                }
                report.importedTodos = imported
                recordSuccess(fileName: todosFileName, importedCount: imported)
            } catch {
                recordFailure(fileName: todosFileName, error: error)
            }
        }

        // MARK: weekly-plans.json
        if attemptedNames.contains(weeklyFileName) {
            do {
                let data = try Data(contentsOf: weeklyURL)
                let envelope = try decoder.decode(LegacyWeeklyEnvelope.self, from: data)
                guard envelope.version == 1 else {
                    throw MigrationError.unsupportedVersion(weeklyFileName, envelope.version)
                }

                let rawRoot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let rawWeeks = rawRoot?["weeks"] as? [[String: Any]] ?? []
                let rawTemplates = rawRoot?["templates"] as? [[String: Any]] ?? []

                // Categories become collections (and keep their colors so
                // migrated tasks preserve category grouping).
                var categoryCollectionIDs: [UUID: UUID] = [:]
                var categoryNames: [UUID: String] = [:]
                for (index, category) in envelope.categories.enumerated() {
                    let baseName = JournalValidation.normalizeLine(category.name)
                    let name = uniqueCollectionName(baseName.isEmpty ? "未命名分类" : baseName)
                    let color = JournalValidation.normalizedColorHex(category.colorHex)
                        ?? TaskCategory.fallbackColors[index % TaskCategory.fallbackColors.count]
                    let collection = JournalCollection(
                        id: uniqueCollectionID(category.id),
                        name: name,
                        colorHex: color,
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                    collections.append(collection)
                    categoryCollectionIDs[category.id] = collection.id
                    categoryNames[category.id] = name
                }

                // Occurrences become dated tasks in their daily logs.
                var importedOccurrences = 0
                var reviewedWeeksByMonth: [JournalMonth: [WeeklyPlanWeek]] = [:]
                var rawWeekByStart: [LocalDate: Any] = [:]
                var archiveCollection: JournalCollection?
                for (weekIndex, week) in envelope.weeks.enumerated() {
                    let rawWeek = weekIndex < rawWeeks.count ? rawWeeks[weekIndex] : nil
                    let rawWeekJSON = rawWeek.flatMap { rawJSON(any: $0) }
                        ?? rawJSON(week, encoder: encoder)
                    if let rawWeek {
                        rawWeekByStart[week.weekStart] = rawWeek
                    }
                    if week.review != nil {
                        let month = JournalMonth(date: week.weekStart)
                        reviewedWeeksByMonth[month, default: []].append(week)
                    } else if !week.exceptions.isEmpty {
                        if archiveCollection == nil {
                            let collection = JournalCollection(
                                name: uniqueCollectionName("旧版周计划归档"),
                                colorHex: "#6B7280",
                                createdAt: timestamp,
                                updatedAt: timestamp
                            )
                            collections.append(collection)
                            archiveCollection = collection
                        }
                        if let collection = archiveCollection {
                            entries.append(
                                JournalEntry(
                                    id: uniqueEntryID(UUID()),
                                    kind: .note,
                                    state: .open,
                                    text: "周计划归档 · \(week.weekStart.iso) 起",
                                    location: .collection(collection.id),
                                    createdAt: week.generatedAt,
                                    updatedAt: week.generatedAt,
                                    legacyDetail: JournalLegacyDetail(
                                        source: "旧版周计划",
                                        summary: "该周含 \(week.exceptions.count) 条例外记录，原始周计划完整保留",
                                        rawJSON: rawWeekJSON
                                    )
                                )
                            )
                        }
                    }

                    let rawOccurrences = rawWeek?["occurrences"] as? [[String: Any]] ?? []
                    for (occurrenceIndex, occurrence) in week.occurrences.enumerated() {
                        let rawOccurrenceJSON = occurrenceIndex < rawOccurrences.count
                            ? rawJSON(any: rawOccurrences[occurrenceIndex])
                            : rawJSON(occurrence, encoder: encoder)
                        let title = JournalValidation.normalizeLine(occurrence.title)
                        guard !title.isEmpty else {
                            issues.append("旧版周计划中存在空白任务标题，原始记录已在备份中保留")
                            continue
                        }
                        let categoryName = categoryNames[occurrence.categoryId] ?? "其他"
                        var summaryParts: [String] = ["旧版周计划", "分类：\(categoryName)"]
                        if let start = occurrence.startMinute {
                            summaryParts.append("计划 \(PlanTime.format(minute: start)) · \(occurrence.durationMinutes) 分钟")
                        } else if let label = occurrence.timeLabel, !label.isEmpty {
                            summaryParts.append("计划 \(label) · \(occurrence.durationMinutes) 分钟")
                        } else {
                            summaryParts.append("计划随时 · \(occurrence.durationMinutes) 分钟")
                        }
                        if let manual = occurrence.manualActualMinutes {
                            summaryParts.append("手动实际 \(manual) 分钟")
                        }
                        if let actual = occurrence.actualMinutes {
                            summaryParts.append("旧版实际 \(actual) 分钟")
                        }
                        if occurrence.actualMinutesMigration != nil {
                            summaryParts.append("含旧版实际时长迁移记录")
                        }
                        if !occurrence.executions.isEmpty {
                            summaryParts.append("计时执行记录 \(occurrence.executions.count) 条")
                        }
                        if occurrence.timer != nil {
                            summaryParts.append("保留旧计时快照（不继续运行）")
                        }
                        var collectionIDs: [UUID] = []
                        if let collectionID = categoryCollectionIDs[occurrence.categoryId] {
                            collectionIDs.append(collectionID)
                        }
                        let entry = JournalEntry(
                            id: uniqueEntryID(occurrence.id),
                            kind: .task,
                            state: occurrence.isDone ? .completed : .open,
                            text: title,
                            location: .daily(occurrence.date),
                            collectionIds: collectionIDs,
                            createdAt: occurrence.createdAt,
                            updatedAt: occurrence.completedAt ?? occurrence.createdAt,
                            legacyDetail: JournalLegacyDetail(
                                source: "旧版周计划",
                                summary: summaryParts.joined(separator: " · "),
                                rawJSON: rawOccurrenceJSON
                            )
                        )
                        entries.append(entry)
                        importedOccurrences += 1
                    }
                }
                report.importedOccurrences = importedOccurrences

                // Recurring templates are archived (not resumed as a timer or
                // scheduler) in a dedicated collection.
                if !envelope.templates.isEmpty {
                    let collection = JournalCollection(
                        name: uniqueCollectionName("旧版周期模板"),
                        colorHex: "#1F44E6",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                    collections.append(collection)
                    for (templateIndex, template) in envelope.templates.enumerated() {
                        let rawTemplateJSON = templateIndex < rawTemplates.count
                            ? rawJSON(any: rawTemplates[templateIndex])
                            : rawJSON(template, encoder: encoder)
                        let title = JournalValidation.normalizeLine(template.title)
                        guard !title.isEmpty else {
                            issues.append("旧版周期模板中存在空白标题，原始记录已在备份中保留")
                            continue
                        }
                        var summaryParts: [String] = [
                            "旧版周期任务",
                            "分类：\(categoryNames[template.categoryId] ?? "其他")",
                            Weekday.summary(template.weekdays)
                        ]
                        if let start = template.startMinute {
                            summaryParts.append("开始 \(PlanTime.format(minute: start))")
                        } else if let label = template.timeLabel, !label.isEmpty {
                            summaryParts.append("时间 \(label)")
                        }
                        summaryParts.append("预计 \(template.durationMinutes) 分钟")
                        var collectionIDs: [UUID] = []
                        if let categoryID = categoryCollectionIDs[template.categoryId] {
                            collectionIDs.append(categoryID)
                        }
                        entries.append(
                            JournalEntry(
                                id: uniqueEntryID(template.id),
                                kind: .note,
                                state: .open,
                                text: title,
                                location: .collection(collection.id),
                                collectionIds: collectionIDs,
                                createdAt: template.createdAt,
                                updatedAt: template.updatedAt,
                                legacyDetail: JournalLegacyDetail(
                                    source: "旧版周期模板",
                                    summary: summaryParts.joined(separator: " · "),
                                    rawJSON: rawTemplateJSON
                                )
                            )
                        )
                        report.importedTemplates += 1
                    }
                }

                // Weekly reviews from the same month are combined into that
                // month's legacy reflection; the full original week JSON is
                // retained as read-only provenance.
                for (month, weeks) in reviewedWeeksByMonth.sorted(by: { $0.key < $1.key }) {
                    let sortedWeeks = weeks.sorted { $0.weekStart < $1.weekStart }
                    let reviews = sortedWeeks.compactMap { week -> (LocalDate, WeeklyReview)? in
                        guard let review = week.review else { return nil }
                        return (week.weekStart, review)
                    }
                    guard !reviews.isEmpty else { continue }
                    let reviewText = reviews.map { weekStart, review in
                        let text = JournalValidation.normalizeMultiline(review.review)
                        return "\(weekStart.iso) 周复盘：\n\(text.isEmpty ? "（未填写）" : text)"
                    }.joined(separator: "\n\n")
                    let goalsText = reviews.map { weekStart, review in
                        let text = JournalValidation.normalizeMultiline(review.nextWeekGoals)
                        return "\(weekStart.iso) 下周目标：\n\(text.isEmpty ? "（未填写）" : text)"
                    }.joined(separator: "\n\n")
                    let latest = reviews.map { $0.1.updatedAt }.max() ?? timestamp
                    let bundle = LegacyMonthlyBundle(month: month, weeks: sortedWeeks)
                    let rawWeeksForMonth = sortedWeeks.compactMap { rawWeekByStart[$0.weekStart] }
                    let rawBundle = rawWeeksForMonth.count == sortedWeeks.count
                        ? rawJSON(any: [
                            "month": ["year": month.year, "month": month.month],
                            "weeks": rawWeeksForMonth
                        ])
                        : nil
                    let legacyDetail = JournalLegacyDetail(
                        source: "旧版周复盘",
                        summary: "由旧版周计划中 \(reviews.count) 次周复盘合并，原始数据完整保留",
                        rawJSON: rawBundle ?? rawJSON(bundle, encoder: encoder)
                    )
                    if let existingIndex = monthlyReflections.firstIndex(where: { $0.month == month }) {
                        let existing = monthlyReflections[existingIndex]
                        let alreadyMerged = existing.legacyDetail?.source == legacyDetail.source
                            && existing.legacyDetail?.rawJSON == legacyDetail.rawJSON
                        if !alreadyMerged {
                            var merged = existing
                            if existing.review.isEmpty {
                                merged.review = reviewText
                            } else if !existing.review.contains(Self.weeklyReviewMergeMarker) {
                                merged.review = "\(existing.review)\n\n\(Self.weeklyReviewMergeMarker)\n\(reviewText)"
                            } else if !existing.review.contains(reviewText) {
                                merged.review = "\(existing.review)\n\n\(reviewText)"
                            }
                            if existing.nextFocus.isEmpty {
                                merged.nextFocus = goalsText
                            } else if !existing.nextFocus.contains(Self.weeklyGoalMergeMarker) {
                                merged.nextFocus = "\(existing.nextFocus)\n\n\(Self.weeklyGoalMergeMarker)\n\(goalsText)"
                            } else if !existing.nextFocus.contains(goalsText) {
                                merged.nextFocus = "\(existing.nextFocus)\n\n\(goalsText)"
                            }
                            let hasUserContent = !existing.review.isEmpty || !existing.nextFocus.isEmpty
                            merged.legacyDetail = JournalLegacyDetail(
                                source: legacyDetail.source,
                                summary: hasUserContent
                                    ? "已保留用户当前月度反思，与旧版周计划中 \(reviews.count) 次周复盘合并，原始数据完整保留"
                                    : legacyDetail.summary,
                                rawJSON: legacyDetail.rawJSON
                            )
                            merged.updatedAt = max(existing.updatedAt, latest)
                            monthlyReflections[existingIndex] = merged
                        }
                    } else {
                        monthlyReflections.append(
                            JournalMonthlyReflection(
                                month: month,
                                review: reviewText,
                                nextFocus: goalsText,
                                updatedAt: latest,
                                legacyDetail: legacyDetail
                            )
                        )
                    }
                    report.importedReviews += reviews.count
                }

                recordSuccess(
                    fileName: weeklyFileName,
                    importedCount: importedOccurrences + report.importedTemplates + report.importedReviews
                )
            } catch {
                recordFailure(fileName: weeklyFileName, error: error)
            }
        }

        let pending = orderedPending()
        let state = JournalMigrationState(
            migratedAt: previousState?.migratedAt ?? timestamp,
            sources: orderedSources(),
            issues: issues,
            pendingSources: pending.isEmpty ? nil : pending
        )
        let payload = JournalMigrationPayload(
            entries: entries,
            collections: collections,
            dailyReflections: dailyReflections,
            monthlyReflections: monthlyReflections,
            migrationState: state
        )
        guard store.installMigration(payload) else {
            let message = store.lastSaveError ?? "写入新日志文件失败"
            report.error = "无法写入 journal.json：\(message)；旧版文件与备份均保留"
            report.issues = issues + [report.error!]
            report.pendingSources = pending.map(\.fileName)
            if store.migrationState == nil && store.isEmptyJournal {
                store.blockWritesForMigrationFailure(report.error!)
            }
            return report
        }
        report.performed = true
        report.backups = backups
        report.issues = issues
        report.pendingSources = pending.map(\.fileName)
        return report
    }
}
