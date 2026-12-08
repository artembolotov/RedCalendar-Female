//
//  AppConfigService.swift
//  RedCalendar-Female
//

import Foundation

protocol AppConfigServiceProtocol: Sendable {
    /// Last successful `tips_url` from `GET /config`, or `""` before the first fetch / when Tips is off.
    var tipsUrl: String { get }
    /// When the last successful answer was stored, or `nil` if none has landed yet.
    var fetchedAt: Date? { get }
    /// Whether a network refresh is due: never fetched, or older than `interval`.
    func needsRefresh(interval: TimeInterval, now: Date) -> Bool
    /// Persists a successful answer. `tipsUrl` must already be normalised (HTTPS or empty).
    func setTipsUrl(_ tipsUrl: String, fetchedAt: Date)
}

final class AppConfigService: AppConfigServiceProtocol, Sendable {
    // UserDefaults isn't Sendable-audited, but every access it documents is thread-safe by
    // design — the property itself just needs to say so.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let tipsUrlKey = "appConfig.tipsUrl"
    private let fetchedAtKey = "appConfig.fetchedAt"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var tipsUrl: String {
        // Re-normalise on read so a stale or hand-edited defaults value cannot surface a
        // non-HTTPS scheme into AppState / the Tips row.
        Self.normalizeTipsUrl(defaults.string(forKey: tipsUrlKey) ?? "")
    }

    var fetchedAt: Date? {
        defaults.object(forKey: fetchedAtKey) as? Date
    }

    func needsRefresh(interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= interval
    }

    func setTipsUrl(_ tipsUrl: String, fetchedAt: Date) {
        defaults.set(tipsUrl, forKey: tipsUrlKey)
        defaults.set(fetchedAt, forKey: fetchedAtKey)
    }

    /// Keeps only https URLs; anything else becomes empty so Tips stays hidden rather than
    /// opening a scheme the in-app surface should not load (matches server `normalizeTipsUrl`).
    static func normalizeTipsUrl(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https" else {
            return ""
        }
        return trimmed
    }
}
