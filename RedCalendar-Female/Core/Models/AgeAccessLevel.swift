import Foundation

/// What the local date of birth implies for age-gated UI.
///
/// Derived only — never stored. Without a DOB the answer is always `.unknown`, which is what
/// keeps 18+ and partner-sharing entry points closed until the person opts in.
enum AgeAccessLevel: Equatable, Sendable {
    case unknown
    case under18
    case adult18Plus

    /// `dateOfBirth` is the profile's ISO `YYYY-MM-DD`, or `nil` when unset.
    static func resolve(
        dateOfBirth: String?,
        today: Daystamp = .today(calendar: .current),
        calendar: Calendar = .current
    ) -> AgeAccessLevel {
        guard let dateOfBirth,
              let components = DateOfBirth.components(from: dateOfBirth),
              let birthDate = calendar.date(from: components) else {
            return .unknown
        }
        let todayDate = today.toDate(calendar: calendar)
        let years = calendar.dateComponents([.year], from: birthDate, to: todayDate).year ?? 0
        return years >= 18 ? .adult18Plus : .under18
    }
}

/// ISO `YYYY-MM-DD` helpers for the profile's optional date of birth.
///
/// The wire and the `user_profile` column both speak this form; age math and the DatePicker
/// convert at the edges rather than storing a `Date`.
enum DateOfBirth {
    /// Inclusive lower bound the DatePicker and a local write both refuse to go past.
    static let minimumYear = 1900

    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Calendar day, not an instant: the zone is only there so the formatter does not shift the
        // Y-M-D when the device is west of UTC. Age math re-parses via `components(from:)` in the
        // caller's calendar instead of trusting this `Date`.
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func string(from date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func components(from string: String) -> DateComponents? {
        guard let date = isoFormatter.date(from: string) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        return utc.dateComponents([.year, .month, .day], from: date)
    }

    static func date(from string: String, calendar: Calendar = .current) -> Date? {
        components(from: string).flatMap { calendar.date(from: $0) }
    }

    /// Selectable range for the profile DatePicker: `1900-01-01`…today in the given calendar.
    static func selectableRange(
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        let start = calendar.date(from: DateComponents(year: minimumYear, month: 1, day: 1))!
        let endComponents = calendar.dateComponents([.year, .month, .day], from: today)
        let end = calendar.date(from: endComponents)!
        return start...end
    }

    /// `true` when `string` is a well-formed ISO day inside `selectableRange`.
    static func isValid(_ string: String, today: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let date = date(from: string, calendar: calendar) else { return false }
        return selectableRange(today: today, calendar: calendar).contains(date)
    }
}
