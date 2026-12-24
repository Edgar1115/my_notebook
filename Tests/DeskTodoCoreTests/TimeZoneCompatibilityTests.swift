import XCTest
@testable import DeskTodoCore

final class TimeZoneCompatibilityTests: XCTestCase {
    private func timestamp(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: raw), "invalid timestamp \(raw)")
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> LocalDate {
        LocalDate(year: year, month: month, day: day)
    }

    private func calendar(_ identifier: String) throws -> (Calendar, TimeZone) {
        let zone = try XCTUnwrap(TimeZone(identifier: identifier), identifier)
        return (Calendar.weeklyPlan(timeZone: zone), zone)
    }

    func testLocalDateUsesDSTAwareNamedTimeZonesAcrossMidnightAndCrossDay() throws {
        let (shanghai, _) = try calendar("Asia/Shanghai")
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-12-31T15:59:59.000Z"), calendar: shanghai),
            date(2026, 12, 31)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-12-31T16:00:00.000Z"), calendar: shanghai),
            date(2027, 1, 1)
        )

        let (newYork, newYorkZone) = try calendar("America/New_York")
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-01-15T12:00:00.000Z")),
            -5 * 3600
        )
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-07-01T12:00:00.000Z")),
            -4 * 3600
        )
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-03-08T06:59:59.000Z")),
            -5 * 3600
        )
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-03-08T07:00:00.000Z")),
            -4 * 3600
        )
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-11-01T05:59:59.000Z")),
            -4 * 3600
        )
        XCTAssertEqual(
            newYorkZone.secondsFromGMT(for: try timestamp("2026-11-01T06:00:00.000Z")),
            -5 * 3600
        )

        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-01-15T04:59:59.000Z"), calendar: newYork),
            date(2026, 1, 14)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-01-15T05:00:00.000Z"), calendar: newYork),
            date(2026, 1, 15)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-07-01T04:30:00.000Z"), calendar: newYork),
            date(2026, 7, 1)
        )
        let fixedWest = Calendar.weeklyPlan(timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600)))
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-07-01T04:30:00.000Z"), calendar: fixedWest),
            date(2026, 6, 30)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-03-09T03:59:59.000Z"), calendar: newYork),
            date(2026, 3, 8)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-03-09T04:00:00.000Z"), calendar: newYork),
            date(2026, 3, 9)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-11-02T04:59:59.000Z"), calendar: newYork),
            date(2026, 11, 1)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-11-02T05:00:00.000Z"), calendar: newYork),
            date(2026, 11, 2)
        )

        let (berlin, berlinZone) = try calendar("Europe/Berlin")
        XCTAssertEqual(
            berlinZone.secondsFromGMT(for: try timestamp("2026-03-29T00:59:59.000Z")),
            3600
        )
        XCTAssertEqual(
            berlinZone.secondsFromGMT(for: try timestamp("2026-03-29T01:00:00.000Z")),
            2 * 3600
        )
        XCTAssertEqual(
            berlinZone.secondsFromGMT(for: try timestamp("2026-10-25T00:59:59.000Z")),
            2 * 3600
        )
        XCTAssertEqual(
            berlinZone.secondsFromGMT(for: try timestamp("2026-10-25T01:00:00.000Z")),
            3600
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-03-28T22:59:59.000Z"), calendar: berlin),
            date(2026, 3, 28)
        )
        XCTAssertEqual(
            LocalDate(date: try timestamp("2026-03-28T23:00:00.000Z"), calendar: berlin),
            date(2026, 3, 29)
        )

        let (_, sydneyZone) = try calendar("Australia/Sydney")
        XCTAssertEqual(
            sydneyZone.secondsFromGMT(for: try timestamp("2026-04-04T15:59:59.000Z")),
            11 * 3600
        )
        XCTAssertEqual(
            sydneyZone.secondsFromGMT(for: try timestamp("2026-04-04T16:00:00.000Z")),
            10 * 3600
        )
        XCTAssertEqual(
            sydneyZone.secondsFromGMT(for: try timestamp("2026-10-03T15:59:59.000Z")),
            10 * 3600
        )
        XCTAssertEqual(
            sydneyZone.secondsFromGMT(for: try timestamp("2026-10-03T16:00:00.000Z")),
            11 * 3600
        )
    }

    func testLegacyTodoMigrationUsesCalendarTimeZoneAcrossDST() throws {
        let payload: [String: Any] = [
            "version": 1,
            "items": [
                [
                    "id": "AAAAAAAA-0000-4000-8000-000000000001",
                    "title": "夏令时待办",
                    "isDone": false,
                    "createdAt": "2026-07-01T04:30:00.000Z",
                ],
                [
                    "id": "AAAAAAAA-0000-4000-8000-000000000002",
                    "title": "跨日完成",
                    "isDone": true,
                    "createdAt": "2026-03-08T06:30:00.000Z",
                    "completedAt": "2026-03-09T03:30:00.000Z",
                ],
            ],
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let fixedNow = try timestamp("2026-12-23T12:00:00.000Z")

        func runMigration(
            calendar: Calendar,
            expectedSummerDate: LocalDate,
            expectedCompletedDate: LocalDate
        ) throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TimeZoneMigration-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try payloadData.write(to: directory.appendingPathComponent("todos.json"))
            let fileURL = directory.appendingPathComponent("journal.json")
            let store = BulletJournalStore(fileURL: fileURL, calendar: calendar) { fixedNow }
            let report = JournalMigration.migrateIfNeeded(
                dataDirectory: directory,
                store: store,
                calendar: calendar,
                now: { fixedNow }
            )
            XCTAssertNil(report.error)
            XCTAssertTrue(report.performed)
            XCTAssertEqual(report.importedTodos, 2)

            store.load()
            let summer = try XCTUnwrap(store.entries.first(where: { $0.text == "夏令时待办" }))
            XCTAssertEqual(summer.location, .daily(expectedSummerDate))
            let summerSummary = try XCTUnwrap(summer.legacyDetail?.summary)
            XCTAssertTrue(
                summerSummary.contains("创建于 \(expectedSummerDate.iso)"),
                summerSummary
            )

            let completed = try XCTUnwrap(store.entries.first(where: { $0.text == "跨日完成" }))
            XCTAssertEqual(completed.location, .daily(expectedCompletedDate))
            let completedSummary = try XCTUnwrap(completed.legacyDetail?.summary)
            XCTAssertTrue(
                completedSummary.contains("创建于 \(expectedCompletedDate.iso)"),
                completedSummary
            )
            XCTAssertTrue(
                completedSummary.contains("完成于 \(expectedCompletedDate.iso)"),
                completedSummary
            )
        }

        let (newYork, _) = try calendar("America/New_York")
        try runMigration(
            calendar: newYork,
            expectedSummerDate: date(2026, 7, 1),
            expectedCompletedDate: date(2026, 3, 8)
        )

        let fixedWest = Calendar.weeklyPlan(timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600)))
        try runMigration(
            calendar: fixedWest,
            expectedSummerDate: date(2026, 6, 30),
            expectedCompletedDate: date(2026, 3, 8)
        )
    }

    func testCollectionIndexAndDeleteUseCalendarTimeZone() throws {
        let creator = try timestamp("2026-07-01T04:30:00.000Z")
        let (newYork, _) = try calendar("America/New_York")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TimeZoneCollection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("journal.json")
        let store = BulletJournalStore(fileURL: fileURL, calendar: newYork) { creator }
        store.load()
        let collection = try XCTUnwrap(store.addCollection(name: "合集"))
        let entry = try XCTUnwrap(
            store.addEntry(kind: .note, text: "合集笔记", location: .collection(collection.id))
        )

        let before = try XCTUnwrap(store.indexItems().first(where: { $0.entryId == entry.id }))
        XCTAssertEqual(before.month, JournalMonth(year: 2026, month: 7))
        XCTAssertTrue(store.deleteCollection(id: collection.id))
        let moved = try XCTUnwrap(store.entry(id: entry.id))
        XCTAssertEqual(moved.location, .daily(date(2026, 7, 1)))
        let after = try XCTUnwrap(store.indexItems().first(where: { $0.entryId == entry.id }))
        XCTAssertEqual(after.month, JournalMonth(year: 2026, month: 7))

        let reloaded = BulletJournalStore(fileURL: fileURL, calendar: newYork) { creator }
        reloaded.load()
        XCTAssertEqual(reloaded.entry(id: entry.id)?.location, .daily(date(2026, 7, 1)))
    }
}
