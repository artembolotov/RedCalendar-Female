//
//  AgeAccessLevelTests.swift
//  RedCalendar-FemaleTests
//

import XCTest
@testable import RedCalendar_Female

final class AgeAccessLevelTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)

    private func daystamp(year: Int, month: Int, day: Int) -> Daystamp {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day))!
        return Daystamp(from: date, calendar: calendar)
    }

    func testMissingDateOfBirthIsUnknown() {
        XCTAssertEqual(AgeAccessLevel.resolve(dateOfBirth: nil), .unknown)
    }

    func testUnreadableDateOfBirthIsUnknown() {
        XCTAssertEqual(AgeAccessLevel.resolve(dateOfBirth: "not-a-date"), .unknown)
    }

    func testUnder18BeforeBirthday() {
        // Born 2010-06-15; on 2028-06-14 they are still 17.
        let level = AgeAccessLevel.resolve(
            dateOfBirth: "2010-06-15",
            today: daystamp(year: 2028, month: 6, day: 14),
            calendar: calendar
        )
        XCTAssertEqual(level, .under18)
    }

    func testAdultOnEighteenthBirthday() {
        let level = AgeAccessLevel.resolve(
            dateOfBirth: "2010-06-15",
            today: daystamp(year: 2028, month: 6, day: 15),
            calendar: calendar
        )
        XCTAssertEqual(level, .adult18Plus)
    }

    /// Leap-day DOB goes through the same year-component path; the non-leap anniversary day
    /// (Feb 28 vs Mar 1) is Foundation's call — we only assert `resolve` matches it.
    func testLeapDayBirthdayAgeMatchesYearComponents() {
        let birth = "2008-02-29"
        let birthDate = calendar.date(from: DateOfBirth.components(from: birth)!)!

        for (month, day) in [(2, 28), (3, 1)] {
            let today = daystamp(year: 2026, month: month, day: day)
            let years = calendar.dateComponents(
                [.year],
                from: birthDate,
                to: today.toDate(calendar: calendar)
            ).year!
            let expected: AgeAccessLevel = years >= 18 ? .adult18Plus : .under18
            XCTAssertEqual(
                AgeAccessLevel.resolve(dateOfBirth: birth, today: today, calendar: calendar),
                expected,
                "\(month)/\(day): Foundation years=\(years)"
            )
        }
    }

    func testISORoundTrip() {
        let original = "1990-03-01"
        let date = DateOfBirth.date(from: original)
        XCTAssertNotNil(date)
        XCTAssertEqual(date.map { DateOfBirth.string(from: $0) }, original)
    }

    func testSelectableRangeBoundsUseUTCToday() {
        let today = DateOfBirth.utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6))!
        let range = DateOfBirth.selectableRange(today: today)
        XCTAssertEqual(DateOfBirth.string(from: range.lowerBound), "1900-01-01")
        XCTAssertEqual(DateOfBirth.string(from: range.upperBound), "2026-12-06")
        XCTAssertTrue(DateOfBirth.isValid("1900-01-01", today: today))
        XCTAssertTrue(DateOfBirth.isValid("2026-12-06", today: today))
        XCTAssertFalse(DateOfBirth.isValid("1899-12-31", today: today))
        XCTAssertFalse(DateOfBirth.isValid("2026-12-07", today: today))
    }
}
