//
//  AppConfigService.swift
//  RedCalendar-Female
//

import Foundation

protocol AppConfigServiceProtocol: Sendable {
    /// Tips site **base** from `GET /config` (`tips_url`), or `""` before the first fetch / when
    /// Tips is off. The app appends `/{locale}/{girls|adult}/` — hosting should set the site root.
    var tipsBaseUrl: String { get }
    /// When the last successful answer was stored, or `nil` if none has landed yet.
    var fetchedAt: Date? { get }
    /// Whether a network refresh is due: never fetched, or older than `interval`.
    func needsRefresh(interval: TimeInterval, now: Date) -> Bool
    /// Persists a successful answer. `tipsBaseUrl` must already be normalised (HTTPS or empty).
    func setTipsBaseUrl(_ tipsBaseUrl: String, fetchedAt: Date)
}

final class AppConfigService: AppConfigServiceProtocol, Sendable {
    // UserDefaults isn't Sendable-audited, but every access it documents is thread-safe by
    // design — the property itself just needs to say so.
    nonisolated(unsafe) private let defaults: UserDefaults
    // Keep the historical defaults key: renaming it would hide Tips until TTL while
    // `fetchedAt` still says the cache is fresh.
    private let tipsBaseUrlKey = "appConfig.tipsUrl"
    private let fetchedAtKey = "appConfig.fetchedAt"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var tipsBaseUrl: String {
        // Re-normalise on read so a stale or hand-edited defaults value cannot surface a
        // non-HTTPS scheme into AppState / the Tips row.
        Self.normalizeTipsBaseUrl(defaults.string(forKey: tipsBaseUrlKey) ?? "")
    }

    var fetchedAt: Date? {
        defaults.object(forKey: fetchedAtKey) as? Date
    }

    func needsRefresh(interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= interval
    }

    func setTipsBaseUrl(_ tipsBaseUrl: String, fetchedAt: Date) {
        defaults.set(tipsBaseUrl, forKey: tipsBaseUrlKey)
        defaults.set(fetchedAt, forKey: fetchedAtKey)
    }

    /// Keeps only https URLs; anything else becomes empty so Tips stays hidden rather than
    /// opening a scheme the in-app surface should not load (matches server URL normalisation).
    static func normalizeTipsBaseUrl(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https" else {
            return ""
        }
        return trimmed
    }
}
