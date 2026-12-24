import XCTest
@testable import DeskTodoCore

final class CrossLanguageCompatibilityTests: XCTestCase {
    private struct Manifest: Decodable {
        let manifestVersion: Int
        let fullJournal: FullJournal
        let legacyMigration: LegacyMigration
        let failureCases: [FailureCase]
    }

    private struct FullJournal: Decodable {
        let file: String
        let loadState: String
        let entryCount: Int
        let collectionCount: Int
        let dailyReflectionCount: Int
        let monthlyReflectionCount: Int
        let eventId: String
        let eventCreatedAt: String
        let eventUpdatedAt: String
        let taskEventAssignment: TaskEventAssignment
        let migratedPair: MigratedPair
        let legacyEntry: LegacyEntry
        let collectionIds: [String]
        let dailyReflection: DailyReflection
        let monthlyReflection: MonthlyReflection
    }

    private struct TaskEventAssignment: Decodable {
        let entryId: String
        let eventId: String
    }

    private struct MigratedPair: Decodable {
        let sourceId: String
        let targetId: String
    }

    private struct LegacyEntry: Decodable {
        let id: String
        let state: String
        let collectionId: String
        let rawContains: [String]
    }

    private struct DailyReflection: Decodable {
        let date: String
        let text: String
    }

    private struct MonthlyReflection: Decodable {
        let year: Int
        let month: Int
        let review: String
        let nextFocus: String
        let legacySource: String
        let rawContains: [String]
    }

    private struct LegacyMigration: Decodable {
        let todosFile: String
        let weeklyFile: String
        let importedTodos: Int
        let importedOccurrences: Int
        let importedTemplates: Int
        let importedReviews: Int
        let entryCount: Int
        let collectionNamesContain: [String]
        let todoTexts: [String]
        let todoRawContains: [String]
        let occurrence: Occurrence
        let monthlyReflection: LegacyMonthlyReflection
    }

    private struct Occurrence: Decodable {
        let id: String
        let text: String
        let state: String
        let date: String
        let collectionId: String
        let summaryContains: [String]
        let rawContains: [String]
    }

    private struct LegacyMonthlyReflection: Decodable {
        let year: Int
        let month: Int
        let reviewContains: [String]
        let nextFocusContains: [String]
        let legacySource: String
        let rawContains: [String]
    }

    private struct FailureCase: Decodable {
        let file: String
        let state: String
        let protection: String?
        let issueContains: [String]
        let bytesUnchanged: Bool
        let backupCreated: Bool
    }

    private var calendar: Calendar!
    private var clock: Date!

    override func setUp() {
        super.setUp()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        cal.minimumDaysInFirstWeek = 4
        calendar = cal
        clock = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("fixtures", isDirectory: true)
    }

    private func fixtureData(_ relativePath: String) throws -> Data {
        try Data(contentsOf: fixturesDirectory.appendingPathComponent(relativePath))
    }

    private func loadManifest() throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: fixtureData("compat/cross-language-v1.json"))
    }

    private func makeStore(fileURL: URL) -> BulletJournalStore {
        BulletJournalStore(fileURL: fileURL, calendar: calendar) { [unowned self] in self.clock }
    }

    private func timestamp(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: raw), "invalid timestamp \(raw)")
    }

    private func localDate(_ raw: String) throws -> LocalDate {
        try XCTUnwrap(LocalDate(isoString: raw), "invalid date \(raw)")
    }

    private func stateName(_ state: JournalEntryState) -> String {
        switch state {
        case .open: return "open"
        case .completed: return "completed"
        case .cancelled: return "cancelled"
        case .migrated: return "migrated"
        case .scheduled: return "scheduled"
        }
    }

    private func loadStateName(_ state: JournalLoadState) -> String {
        switch state {
        case .notLoaded: return "notLoaded"
        case .missing: return "missing"
        case .loaded: return "loaded"
        case .recoveredFromCorruption: return "recoveredFromCorruption"
        case .unsupportedVersion: return "unsupportedVersion"
        case .unknownField: return "unknownField"
        case .unknownEnumValue: return "unknownEnumValue"
        case .incompatibleStructure: return "incompatibleStructure"
        }
    }

    private func protectionName(_ kind: JournalWriteProtection.Kind) -> String {
        switch kind {
        case .legacyMigrationFailed: return "legacyMigrationFailed"
        case .unsupportedVersion: return "unsupportedVersion"
        case .unknownField: return "unknownField"
        case .unknownEnumValue: return "unknownEnumValue"
        case .incompatibleStructure: return "incompatibleStructure"
        case .corruptBackupFailed: return "corruptBackupFailed"
        }
    }

    private func assertContains(
        _ haystack: String,
        _ fragments: [String],
        _ context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for fragment in fragments {
            XCTAssertTrue(
                haystack.contains(fragment),
                "\(context): \(haystack) does not contain \(fragment)",
                file: file,
                line: line
            )
        }
    }

    func testSharedManifestFullJournalSummaryMatchesSwiftSemantics() throws {
        let manifest = try loadManifest()
        XCTAssertEqual(manifest.manifestVersion, 1)
        let expected = manifest.fullJournal
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrossLanguageFull-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("journal.json")
        try fixtureData(expected.file).write(to: fileURL)

        let store = makeStore(fileURL: fileURL)
        store.load()
        XCTAssertEqual(loadStateName(store.loadState), expected.loadState)
        XCTAssertNil(store.writeProtection)
        XCTAssertEqual(store.entries.count, expected.entryCount)
        XCTAssertEqual(store.collections.count, expected.collectionCount)
        XCTAssertEqual(store.dailyReflections.count, expected.dailyReflectionCount)
        XCTAssertEqual(store.monthlyReflections.count, expected.monthlyReflectionCount)
        XCTAssertEqual(
            store.collections.map(\.id),
            try expected.collectionIds.map { try XCTUnwrap(UUID(uuidString: $0)) }
        )

        let eventID = try XCTUnwrap(UUID(uuidString: expected.eventId))
        let event = try XCTUnwrap(store.entry(id: eventID))
        XCTAssertEqual(event.createdAt, try timestamp(expected.eventCreatedAt))
        XCTAssertEqual(event.updatedAt, try timestamp(expected.eventUpdatedAt))
        let assignment = expected.taskEventAssignment
        XCTAssertEqual(assignment.eventId, expected.eventId)
        XCTAssertEqual(
            store.entry(id: try XCTUnwrap(UUID(uuidString: assignment.entryId)))?.eventId,
            eventID
        )

        let migrated = expected.migratedPair
        let source = try XCTUnwrap(store.entry(id: try XCTUnwrap(UUID(uuidString: migrated.sourceId))))
        let target = try XCTUnwrap(store.entry(id: try XCTUnwrap(UUID(uuidString: migrated.targetId))))
        XCTAssertEqual(source.state, .migrated)
        XCTAssertEqual(source.migratedToId, target.id)
        XCTAssertEqual(target.migratedFromId, source.id)

        let legacyExpected = expected.legacyEntry
        let legacy = try XCTUnwrap(store.entry(id: try XCTUnwrap(UUID(uuidString: legacyExpected.id))))
        XCTAssertEqual(stateName(legacy.state), legacyExpected.state)
        XCTAssertEqual(legacy.location, .collection(try XCTUnwrap(UUID(uuidString: legacyExpected.collectionId))))
        assertContains(
            try XCTUnwrap(legacy.legacyDetail?.rawJSON),
            legacyExpected.rawContains,
            "legacy entry raw JSON"
        )

        let dailyExpected = expected.dailyReflection
        let daily = try XCTUnwrap(store.dailyReflection(on: try localDate(dailyExpected.date)))
        XCTAssertEqual(daily.text, dailyExpected.text)
        let monthlyExpected = expected.monthlyReflection
        let monthly = try XCTUnwrap(store.monthlyReflection(for: JournalMonth(
            year: monthlyExpected.year,
            month: monthlyExpected.month
        )))
        XCTAssertEqual(monthly.review, monthlyExpected.review)
        XCTAssertEqual(monthly.nextFocus, monthlyExpected.nextFocus)
        XCTAssertEqual(monthly.legacyDetail?.source, monthlyExpected.legacySource)
        assertContains(
            try XCTUnwrap(monthly.legacyDetail?.rawJSON),
            monthlyExpected.rawContains,
            "monthly raw JSON"
        )
    }

    func testSharedManifestLegacyMigrationSummaryMatchesSwiftSemantics() throws {
        let manifest = try loadManifest()
        let expected = manifest.legacyMigration
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrossLanguageLegacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try fixtureData(expected.todosFile).write(to: directory.appendingPathComponent("todos.json"))
        try fixtureData(expected.weeklyFile).write(to: directory.appendingPathComponent("weekly-plans.json"))
        let fileURL = directory.appendingPathComponent("journal.json")
        let store = makeStore(fileURL: fileURL)
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertEqual(report.importedTodos, expected.importedTodos)
        XCTAssertEqual(report.importedOccurrences, expected.importedOccurrences)
        XCTAssertEqual(report.importedTemplates, expected.importedTemplates)
        XCTAssertEqual(report.importedReviews, expected.importedReviews)
        XCTAssertTrue(report.pendingSources.isEmpty)

        store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.entries.count, expected.entryCount)
        let collectionNames = Set(store.collections.map(\.name))
        for name in expected.collectionNamesContain {
            XCTAssertTrue(collectionNames.contains(name), "missing collection \(name)")
        }

        let todoEntries = store.entries.filter { $0.text.hasPrefix("旧版待办") }
        XCTAssertEqual(todoEntries.map(\.text), expected.todoTexts)
        let firstTodo = try XCTUnwrap(todoEntries.first)
        assertContains(
            try XCTUnwrap(firstTodo.legacyDetail?.rawJSON),
            expected.todoRawContains,
            "todo raw JSON"
        )

        let occurrenceExpected = expected.occurrence
        let occurrence = try XCTUnwrap(store.entry(id: try XCTUnwrap(UUID(uuidString: occurrenceExpected.id))))
        XCTAssertEqual(occurrence.text, occurrenceExpected.text)
        XCTAssertEqual(stateName(occurrence.state), occurrenceExpected.state)
        XCTAssertEqual(occurrence.location, .daily(try localDate(occurrenceExpected.date)))
        XCTAssertTrue(occurrence.collectionIds.contains(
            try XCTUnwrap(UUID(uuidString: occurrenceExpected.collectionId))
        ))
        let occurrenceDetail = try XCTUnwrap(occurrence.legacyDetail)
        assertContains(occurrenceDetail.summary, occurrenceExpected.summaryContains, "occurrence summary")
        assertContains(
            try XCTUnwrap(occurrenceDetail.rawJSON),
            occurrenceExpected.rawContains,
            "occurrence raw JSON"
        )

        let monthlyExpected = expected.monthlyReflection
        let monthly = try XCTUnwrap(store.monthlyReflection(for: JournalMonth(
            year: monthlyExpected.year,
            month: monthlyExpected.month
        )))
        assertContains(monthly.review, monthlyExpected.reviewContains, "monthly review")
        assertContains(monthly.nextFocus, monthlyExpected.nextFocusContains, "monthly focus")
        XCTAssertEqual(monthly.legacyDetail?.source, monthlyExpected.legacySource)
        assertContains(
            try XCTUnwrap(monthly.legacyDetail?.rawJSON),
            monthlyExpected.rawContains,
            "monthly legacy raw JSON"
        )
    }

    func testSharedManifestFailurePathsMatchSwiftClassification() throws {
        let manifest = try loadManifest()
        for testCase in manifest.failureCases {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("CrossLanguageFailure-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let fileURL = directory.appendingPathComponent("journal.json")
            let original = try fixtureData(testCase.file)
            try original.write(to: fileURL)
            let store = makeStore(fileURL: fileURL)
            store.load()

            XCTAssertEqual(
                loadStateName(store.loadState),
                testCase.state,
                testCase.file
            )
            assertContains(
                try XCTUnwrap(store.lastLoadIssue),
                testCase.issueContains,
                testCase.file
            )
            if let expectedProtection = testCase.protection {
                let protection = try XCTUnwrap(store.writeProtection, testCase.file)
                XCTAssertEqual(protectionName(protection.kind), expectedProtection, testCase.file)
                XCTAssertFalse(protection.canRetryMigration, testCase.file)
                XCTAssertFalse(store.isWritable, testCase.file)
                XCTAssertNil(
                    store.addEntry(
                        kind: .note,
                        text: "不应写入",
                        location: .daily(LocalDate(year: 2026, month: 12, day: 23))
                    ),
                    testCase.file
                )
            } else {
                XCTAssertNil(store.writeProtection, testCase.file)
            }

            if testCase.bytesUnchanged {
                XCTAssertEqual(try Data(contentsOf: fileURL), original, testCase.file)
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            let backups = files.filter { $0.contains("corrupt") || $0.contains("backup") }
            if testCase.backupCreated {
                XCTAssertEqual(backups.count, 1, testCase.file)
                XCTAssertEqual(
                    try Data(contentsOf: directory.appendingPathComponent(backups[0])),
                    original,
                    testCase.file
                )
            } else {
                XCTAssertTrue(backups.isEmpty, "\(testCase.file): \(backups)")
                XCTAssertEqual(try Data(contentsOf: fileURL), original, testCase.file)
            }
        }
    }
}
