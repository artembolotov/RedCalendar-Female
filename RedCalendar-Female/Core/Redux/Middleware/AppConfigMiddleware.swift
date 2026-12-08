//
//  AppConfigMiddleware.swift
//  RedCalendar-Female
//

import Foundation

/// Gate so launch + `scenePhase.active` in the same second do not fire two `GET /config`s.
@MainActor
private enum AppConfigFetchGate {
    static var inFlight = false
}

/// Public hosting config (`GET /config`): load the cache from disk, refresh when the TTL expires.
///
/// Owns the `appConfig` domain, so the inner switch is exhaustive. The network call runs in its
/// own `Task` — the store's effect queue is serial and must not wait on TLS.
let appConfigMiddleware: Middleware = { state, action, dispatch in
    @Injected var appConfig: AppConfigServiceProtocol
    @Injected var apiService: APIServiceProtocol

    guard case .appConfig(let appConfigAction) = action else { return }

    switch appConfigAction {

    case .loadCached:
        // Normalise again here: the service getter does the same, but an alternate
        // `AppConfigServiceProtocol` must not be able to push a non-HTTPS URL into state.
        dispatch(.appConfig(.updated(tipsUrl: AppConfigService.normalizeTipsUrl(appConfig.tipsUrl))))

    case .refreshIfNeeded:
        guard appConfig.needsRefresh(interval: Constants.AppConfig.refreshInterval, now: Date()) else {
            return
        }
        guard !AppConfigFetchGate.inFlight else { return }
        AppConfigFetchGate.inFlight = true

        Task {
            defer { AppConfigFetchGate.inFlight = false }

            do {
                let response = try await apiService.fetchAppConfig()

                guard response.success, let data = response.data else {
                    throw APIServiceError.serverError(response.message ?? "App config unavailable")
                }

                let tipsUrl = AppConfigService.normalizeTipsUrl(data.tipsUrl)
                let fetchedAt = Date()
                appConfig.setTipsUrl(tipsUrl, fetchedAt: fetchedAt)
                dispatch(.appConfig(.updated(tipsUrl: tipsUrl)))

            } catch {
                // Keep the previous cache: a failed refresh must not hide Tips that was already on,
                // or show it after the operator turned it off and we simply could not hear.
                AppLogger.error("App config request failed", error: error)
            }
        }

    case .updated:
        break
    }
}
