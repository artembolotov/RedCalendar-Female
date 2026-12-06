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

    func testISORoundTrip() {
        let original = "1990-03-01"
        let date = DateOfBirth.date(from: original, calendar: calendar)
        XCTAssertNotNil(date)
        XCTAssertEqual(date.map { DateOfBirth.string(from: $0, calendar: calendar) }, original)
    }

    func testSelectableRangeBounds() {
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6))!
        let range = DateOfBirth.selectableRange(today: today, calendar: calendar)
        XCTAssertEqual(DateOfBirth.string(from: range.lowerBound, calendar: calendar), "1900-01-01")
        XCTAssertEqual(DateOfBirth.string(from: range.upperBound, calendar: calendar), "2026-12-06")
        XCTAssertTrue(DateOfBirth.isValid("1900-01-01", today: today, calendar: calendar))
        XCTAssertTrue(DateOfBirth.isValid("2026-12-06", today: today, calendar: calendar))
        XCTAssertFalse(DateOfBirth.isValid("1899-12-31", today: today, calendar: calendar))
        XCTAssertFalse(DateOfBirth.isValid("2026-12-07", today: today, calendar: calendar))
    }
}
