import XCTest
@testable import SleepScheduler

final class SchedulerPlannerTests: XCTestCase {
    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, calendar: Calendar) -> Date {
        let components = DateComponents(timeZone: calendar.timeZone, year: year, month: month, day: day, hour: hour, minute: minute)
        return calendar.date(from: components)!
    }

    private func seedDays(_ schedule: DaySchedule) -> [Weekday: DaySchedule] {
        Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, schedule) })
    }

    func testNextSleepAndWakeReturnsNilWhenAllDaysDisabled() {
        let calendar = makeCalendar()
        let now = makeDate(2026, 4, 29, 10, 0, calendar: calendar)
        let days = seedDays(DaySchedule(enabled: false, sleepMinutes: 22 * 60, wakeMinutes: 6 * 60))

        let pair = Scheduler.nextSleepAndWake(from: now, days: days, calendar: calendar)

        XCTAssertNil(pair)
    }

    func testNextSleepAndWakeFindsNextDayForOvernightSchedule() {
        let calendar = makeCalendar()
        let now = makeDate(2026, 4, 29, 23, 30, calendar: calendar) // Wed 23:30

        var days = seedDays(DaySchedule(enabled: false, sleepMinutes: 23 * 60, wakeMinutes: 5 * 60))
        days[.thu] = DaySchedule(enabled: true, sleepMinutes: 23 * 60, wakeMinutes: 5 * 60)

        let pair = Scheduler.nextSleepAndWake(from: now, days: days, calendar: calendar)

        XCTAssertNotNil(pair)
        XCTAssertEqual(pair?.0, makeDate(2026, 4, 30, 23, 0, calendar: calendar))
        XCTAssertEqual(pair?.1, makeDate(2026, 5, 1, 5, 0, calendar: calendar))
    }

    func testNextSleepAndWakeSkipsTooSoonSleepTime() {
        let calendar = makeCalendar()
        let now = makeDate(2026, 4, 29, 22, 58, calendar: calendar)

        var days = seedDays(DaySchedule(enabled: false, sleepMinutes: 0, wakeMinutes: 0))
        days[.wed] = DaySchedule(enabled: true, sleepMinutes: 23 * 60, wakeMinutes: 6 * 60)
        days[.thu] = DaySchedule(enabled: true, sleepMinutes: 23 * 60, wakeMinutes: 6 * 60)

        let pair = Scheduler.nextSleepAndWake(
            from: now,
            days: days,
            minimumLeadTimeSeconds: 180,
            calendar: calendar
        )

        XCTAssertNotNil(pair)
        XCTAssertEqual(pair?.0, makeDate(2026, 4, 30, 23, 0, calendar: calendar))
    }
}
