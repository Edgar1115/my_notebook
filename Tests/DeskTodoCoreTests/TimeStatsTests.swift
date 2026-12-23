import XCTest
@testable import DeskTodoCore

final class TimeStatsTests: XCTestCase {
    private var tempDirectory: URL!
    private var storeURL: URL!
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TimeStatsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        storeURL = tempDirectory.appendingPathComponent("weekly-plans.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    // MARK: - Helpers

    private func day(_ year: Int, _ month: Int, _ day: Int) -> LocalDate {
        LocalDate(year: year, month: month, day: day)
    }

    private func timestamp(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        utc.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: 0
        ))!
    }

    private func makeStore(now: @escaping () -> Date) -> WeeklyPlanStore {
        let store = WeeklyPlanStore(fileURL: storeURL, calendar: utc, now: now)
        store.load()
        return store
    }

    @discardableResult
    private func addTask(
        _ store: WeeklyPlanStore,
        date: LocalDate,
        title: String,
        category: UUID,
        manualMinutes: Int? = nil
    ) throws -> WeeklyTaskOccurrence {
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: date,
            title: title,
            categoryId: category,
            startMinute: 9 * 60,
            durationMinutes: 15
        ))
        if let manualMinutes {
            XCTAssertTrue(store.setActualMinutes(id: occurrence.id, minutes: manualMinutes))
        }
        return occurrence
    }

    /// Starts and completes a timing session with explicit monotonic anchors.
    private func completeTimer(
        _ store: WeeklyPlanStore,
        id: UUID,
        start: Date,
        seconds: TimeInterval,
        monotonic: TimeInterval
    ) {
        if store.occurrence(id: id)?.isDone == true {
            XCTAssertTrue(store.toggleOccurrence(id: id))
        }
        XCTAssertTrue(store.startTimer(id: id, at: start, monotonicNow: monotonic))
        XCTAssertTrue(store.completeTimedTask(
            id: id,
            at: start.addingTimeInterval(seconds),
            monotonicNow: monotonic + seconds
        ))
    }

    // MARK: - Day / week / month aggregation

    func testDayStatsCountManualAndMultipleTimerRecordsOnce() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }
        let today = day(2026, 1, 15)

        let mixed = try addTask(store, date: today, title: "手动加多次计时", category: TaskCategory.readingID)
        completeTimer(store, id: mixed.id, start: timestamp(2026, 1, 15, 9, 0), seconds: 30, monotonic: 100)
        completeTimer(store, id: mixed.id, start: timestamp(2026, 1, 15, 9, 1), seconds: 30, monotonic: 200)
        XCTAssertTrue(store.setActualMinutes(id: mixed.id, minutes: 10))

        // Planned and checked-off tasks without actual records never count.
        let plannedOnly = try addTask(store, date: today, title: "只有计划", category: TaskCategory.jobSearchID)
        XCTAssertTrue(store.toggleOccurrence(id: plannedOnly.id))
        let zeroActual = try addTask(store, date: today, title: "零分钟记录", category: TaskCategory.fitnessID)
        XCTAssertTrue(store.setActualMinutes(id: zeroActual.id, minutes: 0))

        // An active timer is excluded until completion creates a record.
        let active = try addTask(store, date: today, title: "进行中", category: TaskCategory.readingID)
        XCTAssertTrue(store.startTimer(
            id: active.id,
            at: timestamp(2026, 1, 15, 11, 0),
            monotonicNow: 1_000
        ))

        let before = store.timeStats(for: today, granularity: .day)
        XCTAssertEqual(before.totalSeconds, 660, accuracy: 0.001)
        XCTAssertEqual(before.totalMinutes, 11)
        XCTAssertEqual(before.recordedTaskCount, 1)
        XCTAssertEqual(before.categories.count, 1)
        let readingBefore = try XCTUnwrap(before.categories.first)
        XCTAssertEqual(readingBefore.categoryId, TaskCategory.readingID)
        XCTAssertEqual(readingBefore.totalSeconds, 660, accuracy: 0.001)
        XCTAssertEqual(readingBefore.tasks.count, 1)
        XCTAssertEqual(readingBefore.fraction, 1, accuracy: 0.000_001)
        let mixedTask = try XCTUnwrap(readingBefore.tasks.first)
        XCTAssertEqual(mixedTask.id, mixed.id)
        XCTAssertEqual(mixedTask.manualSeconds, 600, accuracy: 0.001)
        XCTAssertEqual(mixedTask.timerSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(mixedTask.executionCount, 2)
        XCTAssertEqual(mixedTask.totalSeconds, 660, accuracy: 0.001)

        // Completing adds raw seconds once; a duplicate completion is a no-op.
        XCTAssertTrue(store.completeTimedTask(
            id: active.id,
            at: timestamp(2026, 1, 15, 11, 0).addingTimeInterval(45),
            monotonicNow: 1_045
        ))
        XCTAssertFalse(store.completeTimedTask(id: active.id))
        let after = store.timeStats(for: today, granularity: .day)
        XCTAssertEqual(after.totalSeconds, 705, accuracy: 0.001)
        XCTAssertEqual(after.recordedTaskCount, 2)
        let afterReading = try XCTUnwrap(after.categories.first)
        XCTAssertEqual(afterReading.tasks.count, 2)
        XCTAssertEqual(afterReading.totalSeconds, 705, accuracy: 0.001)
        let activeStat = try XCTUnwrap(afterReading.tasks.first(where: { $0.id == active.id }))
        XCTAssertEqual(activeStat.timerSeconds, 45, accuracy: 0.001)
        XCTAssertEqual(activeStat.executionCount, 1)
    }

    func testWeekAndMonthStatsAggregateAcrossDaysAndCategories() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }

        try addTask(store, date: day(2026, 1, 5), title: "上月周阅读", category: TaskCategory.readingID, manualMinutes: 30)
        try addTask(store, date: day(2026, 1, 13), title: "本周阅读一", category: TaskCategory.readingID, manualMinutes: 10)
        try addTask(store, date: day(2026, 1, 15), title: "今日阅读", category: TaskCategory.readingID, manualMinutes: 5)
        try addTask(store, date: day(2026, 1, 20), title: "下周求职", category: TaskCategory.jobSearchID, manualMinutes: 20)
        try addTask(store, date: day(2026, 2, 1), title: "二月求职", category: TaskCategory.jobSearchID, manualMinutes: 7)

        let todayStats = store.timeStats(for: day(2026, 1, 15), granularity: .day)
        XCTAssertEqual(todayStats.totalSeconds, 300, accuracy: 0.001)
        XCTAssertEqual(todayStats.categories.map(\.categoryId), [TaskCategory.readingID])
        XCTAssertEqual(todayStats.range.startDate, day(2026, 1, 15))
        XCTAssertEqual(todayStats.range.endDate, day(2026, 1, 16))

        // Week containing 2026-01-15 is Monday 01-12 … Sunday 01-18.
        let weekStats = store.timeStats(for: day(2026, 1, 15), granularity: .week)
        XCTAssertEqual(weekStats.range.startDate, day(2026, 1, 12))
        XCTAssertEqual(weekStats.range.endDate, day(2026, 1, 19))
        XCTAssertEqual(weekStats.totalSeconds, 900, accuracy: 0.001)
        XCTAssertEqual(weekStats.recordedTaskCount, 2)
        XCTAssertEqual(weekStats.categories.map(\.categoryId), [TaskCategory.readingID])
        XCTAssertEqual(weekStats.categories.first?.totalSeconds ?? 0, 900, accuracy: 0.001)

        // January aggregates the previous week and next week, excludes February.
        let monthStats = store.timeStats(for: day(2026, 1, 15), granularity: .month)
        XCTAssertEqual(monthStats.range.startDate, day(2026, 1, 1))
        XCTAssertEqual(monthStats.range.endDate, day(2026, 2, 1))
        XCTAssertEqual(monthStats.totalSeconds, 3_900, accuracy: 0.001)
        XCTAssertEqual(monthStats.recordedTaskCount, 4)
        XCTAssertEqual(monthStats.categories.map(\.categoryId), [TaskCategory.readingID, TaskCategory.jobSearchID])
        XCTAssertEqual(monthStats.categories[0].totalSeconds, 2_700, accuracy: 0.001)
        XCTAssertEqual(monthStats.categories[1].totalSeconds, 1_200, accuracy: 0.001)
        XCTAssertEqual(monthStats.categories[0].tasks.map(\.title), ["上月周阅读", "本周阅读一", "今日阅读"])
        XCTAssertEqual(monthStats.categories[1].tasks.map(\.title), ["下周求职"])
        XCTAssertEqual(monthStats.categories[0].fraction + monthStats.categories[1].fraction, 1, accuracy: 0.000_001)

        // Historical date queries: another day, another week and another month.
        XCTAssertEqual(
            store.timeStats(for: day(2026, 1, 5), granularity: .day).totalSeconds,
            1_800,
            accuracy: 0.001
        )
        XCTAssertEqual(
            store.timeStats(for: day(2026, 1, 20), granularity: .week).categories.map(\.categoryId),
            [TaskCategory.jobSearchID]
        )
        XCTAssertEqual(
            store.timeStats(for: day(2026, 2, 1), granularity: .month).totalSeconds,
            420,
            accuracy: 0.001
        )
        XCTAssertTrue(store.timeStats(for: day(2025, 1, 15), granularity: .month).isEmpty)
    }

    func testPercentagesAndOrderingUseRawSecondsBeforeRounding() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }
        let today = day(2026, 1, 15)

        let readingOne = try addTask(store, date: today, title: "阅读一", category: TaskCategory.readingID)
        let readingTwo = try addTask(store, date: today, title: "阅读二", category: TaskCategory.readingID)
        let job = try addTask(store, date: today, title: "求职", category: TaskCategory.jobSearchID)
        let fitness = try addTask(store, date: today, title: "健身", category: TaskCategory.fitnessID)

        completeTimer(store, id: readingOne.id, start: timestamp(2026, 1, 15, 9, 0), seconds: 50, monotonic: 100)
        completeTimer(store, id: readingTwo.id, start: timestamp(2026, 1, 15, 9, 2), seconds: 50, monotonic: 300)
        completeTimer(store, id: job.id, start: timestamp(2026, 1, 15, 9, 4), seconds: 90, monotonic: 500)
        completeTimer(store, id: fitness.id, start: timestamp(2026, 1, 15, 9, 6), seconds: 30, monotonic: 700)

        // Each short record would round individually, but raw seconds sum to
        // 220s -> 4 minutes total; categories are sorted by 100 / 90 / 30s.
        let stats = store.timeStats(for: today, granularity: .day)
        XCTAssertEqual(stats.totalSeconds, 220, accuracy: 0.001)
        XCTAssertEqual(stats.totalMinutes, 4)
        XCTAssertEqual(stats.categories.map(\.categoryId), [
            TaskCategory.readingID,
            TaskCategory.jobSearchID,
            TaskCategory.fitnessID
        ])
        let expectedFractions = [100.0 / 220.0, 90.0 / 220.0, 30.0 / 220.0]
        for (category, expected) in zip(stats.categories, expectedFractions) {
            XCTAssertEqual(category.fraction, expected, accuracy: 0.000_001)
            XCTAssertEqual(category.percentage, expected * 100, accuracy: 0.000_001)
        }
        XCTAssertEqual(stats.categories.reduce(0) { $0 + $1.fraction }, 1, accuracy: 0.000_001)
        XCTAssertEqual(stats.percentage(forCategory: TaskCategory.readingID) ?? 0, 45.4545, accuracy: 0.001)
        XCTAssertEqual(TaskCategory.readingID, stats.categories.first?.categoryId)
        XCTAssertEqual(stats.categories.first?.recordedTaskCount, 2)

        // Display rounding is applied only after raw aggregation.
        XCTAssertEqual(TimeStatsFormat.percentText(fraction: expectedFractions[0]), "45.5%")
        XCTAssertEqual(TimeStatsFormat.percentText(fraction: expectedFractions[1]), "40.9%")
        XCTAssertEqual(TimeStatsFormat.percentText(fraction: expectedFractions[2]), "13.6%")
        XCTAssertEqual(TimeStatsFormat.percentText(fraction: 0.5), "50%")
        XCTAssertEqual(TimeStatsFormat.percentText(fraction: 1), "100%")
        XCTAssertEqual(TimeStatsFormat.durationText(seconds: 220), "4 分钟")
        XCTAssertEqual(TimeStatsFormat.durationText(seconds: 3_660), "1 小时 1 分钟")
        XCTAssertEqual(TimeStatsFormat.durationText(seconds: 3_600), "1 小时")
        XCTAssertEqual(TimeStatsFormat.durationText(seconds: 20), "不足 1 分钟")
        XCTAssertEqual(TimeStatsFormat.durationText(seconds: 0), "0 分钟")
    }

    func testZeroDataStatsAreEmptyAndIgnorePlannedTime() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }
        let today = day(2026, 1, 15)

        // Reading statistics never generates weeks or fake data.
        let empty = store.timeStats(for: today, granularity: .day)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.totalSeconds, 0)
        XCTAssertEqual(empty.totalMinutes, 0)
        XCTAssertEqual(empty.recordedTaskCount, 0)
        XCTAssertTrue(empty.categories.isEmpty)
        XCTAssertTrue(store.weeks.isEmpty)

        let planned = try addTask(store, date: today, title: "只有计划时长", category: TaskCategory.readingID)
        XCTAssertTrue(store.toggleOccurrence(id: planned.id))
        let stillEmpty = store.timeStats(for: today, granularity: .day)
        XCTAssertTrue(stillEmpty.isEmpty)
        XCTAssertEqual(stillEmpty.categories.count, 0)
        XCTAssertEqual(stillEmpty.totalSeconds, 0)
    }

    func testActiveTimersAndPausesAreExcludedUntilCompletion() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }
        let today = day(2026, 1, 15)
        let task = try addTask(store, date: today, title: "暂停不计入", category: TaskCategory.languageID)

        // Running timer is not counted yet.
        XCTAssertTrue(store.startTimer(
            id: task.id,
            at: timestamp(2026, 1, 15, 9, 0),
            monotonicNow: 0
        ))
        XCTAssertTrue(store.timeStats(for: today, granularity: .day).isEmpty)

        // Pause for 30s between two 40s/70s effective segments.
        XCTAssertTrue(store.pauseTimer(
            id: task.id,
            at: timestamp(2026, 1, 15, 9, 0).addingTimeInterval(40),
            monotonicNow: 40
        ))
        XCTAssertTrue(store.timeStats(for: today, granularity: .day).isEmpty)
        XCTAssertTrue(store.resumeTimer(
            id: task.id,
            at: timestamp(2026, 1, 15, 9, 0).addingTimeInterval(70),
            monotonicNow: 70
        ))
        XCTAssertTrue(store.timeStats(for: today, granularity: .day).isEmpty)
        XCTAssertTrue(store.completeTimedTask(
            id: task.id,
            at: timestamp(2026, 1, 15, 9, 0).addingTimeInterval(140),
            monotonicNow: 140
        ))

        let stats = store.timeStats(for: today, granularity: .day)
        XCTAssertEqual(stats.totalSeconds, 110, accuracy: 0.001)
        let category = try XCTUnwrap(stats.categories.first)
        XCTAssertEqual(category.categoryId, TaskCategory.languageID)
        let item = try XCTUnwrap(category.tasks.first)
        XCTAssertEqual(item.timerSeconds, 110, accuracy: 0.001)
        XCTAssertEqual(item.manualSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(item.executionCount, 1)
    }

    // MARK: - Legacy migration

    private func rewriteToLegacySingleExecution(occurrenceIDs: [UUID: Int?]) throws {
        let original = try Data(contentsOf: storeURL)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var weeks = try XCTUnwrap(root["weeks"] as? [[String: Any]])
        for weekIndex in weeks.indices {
            var occurrences = try XCTUnwrap(weeks[weekIndex]["occurrences"] as? [[String: Any]])
            for index in occurrences.indices {
                var occurrence = occurrences[index]
                occurrence.removeValue(forKey: "executions")
                occurrence.removeValue(forKey: "manualActualMinutes")
                occurrence.removeValue(forKey: "actualMinutesMigration")
                if let idString = occurrence["id"] as? String,
                   let id = UUID(uuidString: idString),
                   let actual = occurrenceIDs[id] {
                    if let minutes = actual {
                        occurrence["actualMinutes"] = minutes
                    } else {
                        occurrence.removeValue(forKey: "actualMinutes")
                    }
                }
                occurrences[index] = occurrence
            }
            weeks[weekIndex]["occurrences"] = occurrences
        }
        root["weeks"] = weeks
        try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: storeURL)
    }

    func testLegacyMigrationIsCountedOnceInTimeStats() throws {
        let now = timestamp(2026, 1, 7, 12, 0)
        let writer = makeStore { now }
        let today = day(2026, 1, 7)

        let normal = try addTask(writer, date: today, title: "旧版正常迁移", category: TaskCategory.readingID)
        completeTimer(
            writer,
            id: normal.id,
            start: timestamp(2026, 1, 7, 9, 0),
            seconds: 1_800,
            monotonic: 100
        )
        XCTAssertTrue(writer.setActualMinutes(id: normal.id, minutes: 20))

        let mismatched = try addTask(writer, date: today, title: "旧版低于计时", category: TaskCategory.jobSearchID)
        completeTimer(
            writer,
            id: mismatched.id,
            start: timestamp(2026, 1, 7, 10, 0),
            seconds: 1_800,
            monotonic: 2_000
        )

        // Normal legacy total (manual 20 + timer 30) keeps its exact time;
        // mismatched legacy total (10 < timer 30) preserves 10 minutes and
        // marks the existing execution as already accounted for.
        try rewriteToLegacySingleExecution(occurrenceIDs: [
            normal.id: 50,
            mismatched.id: 10
        ])

        let migrated = makeStore { now }
        let stats = migrated.timeStats(for: today, granularity: .day)
        // 50 min + 10 min = 60 min; historical timer records are not added twice.
        XCTAssertEqual(stats.totalSeconds, 3_600, accuracy: 0.001)
        XCTAssertEqual(stats.recordedTaskCount, 2)

        let reading = try XCTUnwrap(stats.category(TaskCategory.readingID))
        XCTAssertEqual(reading.totalSeconds, 3_000, accuracy: 0.001)
        let readingTask = try XCTUnwrap(reading.tasks.first)
        XCTAssertEqual(readingTask.manualSeconds, 1_200, accuracy: 0.001)
        XCTAssertEqual(readingTask.legacySeconds, 0, accuracy: 0.001)
        XCTAssertEqual(readingTask.timerSeconds, 1_800, accuracy: 0.001)
        XCTAssertEqual(readingTask.executionCount, 1)

        let job = try XCTUnwrap(stats.category(TaskCategory.jobSearchID))
        XCTAssertEqual(job.totalSeconds, 600, accuracy: 0.001)
        let migratedTask = try XCTUnwrap(job.tasks.first)
        XCTAssertEqual(migratedTask.legacySeconds, 600, accuracy: 0.001)
        XCTAssertEqual(migratedTask.timerSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(migratedTask.executionCount, 0)

        // New executions after migration add only their own raw seconds.
        XCTAssertTrue(migrated.toggleOccurrence(id: mismatched.id))
        completeTimer(
            migrated,
            id: mismatched.id,
            start: timestamp(2026, 1, 7, 11, 0),
            seconds: 300,
            monotonic: 5_000
        )
        let after = migrated.timeStats(for: today, granularity: .day)
        XCTAssertEqual(after.totalSeconds, 3_900, accuracy: 0.001)
        let afterJob = try XCTUnwrap(after.category(TaskCategory.jobSearchID))
        XCTAssertEqual(afterJob.totalSeconds, 900, accuracy: 0.001)
        let afterTask = try XCTUnwrap(afterJob.tasks.first)
        XCTAssertEqual(afterTask.legacySeconds, 600, accuracy: 0.001)
        XCTAssertEqual(afterTask.timerSeconds, 300, accuracy: 0.001)
        XCTAssertEqual(afterTask.executionCount, 1)
    }

    // MARK: - Ranges and navigation

    func testGranularityRangesAndAnchorShiftsAcrossBoundaries() {
        let anchor = day(2026, 12, 31)
        let dayRange = TimeStatsGranularity.day.range(containing: anchor, calendar: utc)
        XCTAssertEqual(dayRange.startDate, day(2026, 12, 31))
        XCTAssertEqual(dayRange.endDate, day(2027, 1, 1))
        XCTAssertTrue(dayRange.contains(day(2026, 12, 31)))
        XCTAssertFalse(dayRange.contains(day(2027, 1, 1)))

        let weekRange = TimeStatsGranularity.week.range(containing: anchor, calendar: utc)
        XCTAssertEqual(weekRange.startDate, day(2026, 12, 28))
        XCTAssertEqual(weekRange.endDate, day(2027, 1, 4))

        let monthRange = TimeStatsGranularity.month.range(containing: anchor, calendar: utc)
        XCTAssertEqual(monthRange.startDate, day(2026, 12, 1))
        XCTAssertEqual(monthRange.endDate, day(2027, 1, 1))
        XCTAssertTrue(monthRange.contains(day(2026, 12, 31)))
        XCTAssertFalse(monthRange.contains(day(2027, 1, 1)))

        XCTAssertEqual(
            TimeStatsGranularity.day.shiftedAnchor(anchor, by: 1, calendar: utc),
            day(2027, 1, 1)
        )
        XCTAssertEqual(
            TimeStatsGranularity.week.shiftedAnchor(anchor, by: 1, calendar: utc),
            day(2027, 1, 7)
        )
        XCTAssertEqual(
            TimeStatsGranularity.month.shiftedAnchor(day(2026, 12, 15), by: 1, calendar: utc),
            day(2027, 1, 15)
        )
        XCTAssertEqual(
            TimeStatsGranularity.month.shiftedAnchor(day(2026, 1, 31), by: 1, calendar: utc),
            day(2026, 2, 28)
        )
        XCTAssertEqual(
            TimeStatsGranularity.month.shiftedAnchor(day(2026, 3, 31), by: -1, calendar: utc),
            day(2026, 2, 28)
        )
        XCTAssertEqual(
            TimeStatsGranularity.month.shiftedAnchor(day(2026, 1, 15), by: -1, calendar: utc),
            day(2025, 12, 15)
        )
    }

    func testStatsTieSortingKeepsCategoryOrderAndUnknownCategoryFallsBack() throws {
        let now = timestamp(2026, 1, 15, 12, 0)
        let store = makeStore { now }
        let today = day(2026, 1, 15)
        try addTask(store, date: today, title: "分类一", category: TaskCategory.jobSearchID, manualMinutes: 10)
        try addTask(store, date: today, title: "分类二", category: TaskCategory.readingID, manualMinutes: 10)

        let stats = store.timeStats(for: today, granularity: .day)
        XCTAssertEqual(stats.categories.map(\.totalSeconds), [600, 600])
        XCTAssertEqual(stats.categories.map(\.fraction), [0.5, 0.5])
        // Default category order: jobSearch precedes reading.
        XCTAssertEqual(stats.categories.map(\.categoryId), [TaskCategory.jobSearchID, TaskCategory.readingID])
    }
}
