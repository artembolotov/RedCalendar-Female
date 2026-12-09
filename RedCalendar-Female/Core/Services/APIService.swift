//
//  APIService.swift
//  RedCalendar-Female
//
//  Created by Артём Болотов on 05.06.2025.
//

import Foundation

// MARK: - Protocol
protocol APIServiceProtocol: Sendable {
    func migrateUser(userId: String, consentVersion: Int) async throws -> MigrationResponse
    func updateAPNSToken(deviceId: String, apnsToken: String) async throws -> APNSTokenResponse
    func logout(deviceId: String) async throws -> LogoutResponse
    /// Requests account deletion (SYNC.md §17.3). Marks the account for deletion, drops every
    /// session server-side and answers with the date the mark becomes permanent — logging back in
    /// before then restores everything (§17.4).
    func deleteAccount(deviceId: String) async throws -> DeleteAccountResponse
    func checkEmail(_ email: String) async throws -> CheckEmailResponse
    func checkPhone(_ phone: String) async throws -> CheckPhoneResponse
    /// `consentVersion` on this and the two below is the one the person accepted on the consent
    /// step before signing in, as `GET /auth/consent` or a `CONSENT_OUTDATED` named it (SYNC.md
    /// §21.4). The server checks it before the code, so a refusal spends neither the code nor a
    /// Flash Call attempt.
    func verifyCode(email: String, code: String, name: String?, consentVersion: Int) async throws -> VerifyCodeResponse
    func verifyFlashCall(requestId: String, code: String, consentVersion: Int) async throws -> VerifyFlashCallResponse
    /// Asks for a confirmation code on the address being bound, or changed to (SYNC.md §18.4).
    /// One endpoint for both, because binding and changing are the same write to the same column
    /// — the answer's `isChange` is what says which of the two just happened.
    func requestEmailBinding(deviceId: String, email: String) async throws -> EmailBindingRequestResponse
    /// The code comes back and the address is written (§18.4). Carries the same address the code
    /// was sent to: the server refuses with `PENDING_ADDRESS_CHANGED` if a second device has
    /// asked for a different one since, rather than calling a right code wrong.
    func confirmEmailBinding(deviceId: String, email: String, code: String) async throws -> EmailBindingConfirmResponse
    /// The sessions on this account (SYNC.md §19). Server truth, read while the screen is open:
    /// nothing about it is stored locally.
    func listDevices(deviceId: String) async throws -> DeviceListResponse
    /// Drops one *other* session. The caller's own is refused by the server with
    /// `CANNOT_REVOKE_CURRENT_DEVICE` (§19.3) — ending this one is `logout`, which also wipes
    /// the local database (§6), and a second path into it would skip that.
    func revokeDevice(deviceId: String, targetDeviceId: String) async throws -> RevokeDeviceResponse
    func sync(deviceId: String, request: SyncRequest) async throws -> SyncResponse
    /// The consent version a sign-in has to carry (SYNC.md §21.3). No session needed: it is read
    /// before there is one. The client keeps no number of its own and compares none — it sends
    /// back exactly what this, or a sync run's `consent_required`, named.
    func fetchConsentVersion() async throws -> ConsentResponse
    /// Accepts `version` on behalf of the account this session belongs to (§21.5). Idempotent.
    func acceptConsent(deviceId: String, version: Int) async throws -> ConsentResponse
    /// Public hosting config (`GET /config`). No session. Empty `tips_url` (tips site base)
    /// means Tips stays hidden.
    func fetchAppConfig() async throws -> AppConfigResponse
}


// MARK: - Request Models
struct MigrateUserRequest: Codable {
    let userId: String
    let deviceModel: String
    let consentVersion: Int
    
    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case deviceModel = "device_model"
        case consentVersion = "consent_version"
    }
}

struct UpdateAPNSTokenRequest: Codable {
    let apnsToken: String
    let isDevelopment: Bool
    
    enum CodingKeys: String, CodingKey {
        case apnsToken = "apns_token"
        case isDevelopment = "is_development"
    }
}

struct CheckEmailRequest: Codable {
    let email: String
}

struct CheckPhoneRequest: Codable {
    let phone: String
}

struct VerifyCodeRequest: Codable {
    let email: String
    let code: String
    let deviceModel: String
    let name: String?
    let consentVersion: Int
    
    enum CodingKeys: String, CodingKey {
        case email
        case code
        case deviceModel = "device_model"
        case name
        case consentVersion = "consent_version"
    }
}

struct EmailBindingRequest: Codable {
    let email: String
}

struct EmailBindingConfirmRequest: Codable {
    let email: String
    let code: String
}

struct VerifyFlashCallRequest: Codable {
    let requestId: String
    let code: String
    let deviceModel: String
    let consentVersion: Int
    
    enum CodingKeys: String, CodingKey {
        case requestId
        case code
        case deviceModel = "device_model"
        case consentVersion = "consent_version"
    }
}

struct ConsentRequest: Codable {
    let version: Int
}

// MARK: - Response Models
struct MigrationResponse: Codable {
    let success: Bool
    let data: MigrationData?
    let message: String?
    let timestamp: String
    
    struct MigrationData: Codable {
        let deviceId: String
        let userId: String
        
        enum CodingKeys: String, CodingKey {
            case deviceId = "device_id"
            case userId = "user_id"
        }
    }
}

struct APNSTokenResponse: Codable {
    let success: Bool
    let message: String?
    let timestamp: String
}

struct LogoutResponse: Codable {
    let success: Bool
    let message: String?
    let timestamp: String
}

struct DeleteAccountResponse: Codable {
    let success: Bool
    let data: DeleteAccountData?
    let message: String?
    let timestamp: String

    struct DeleteAccountData: Codable {
        /// ISO 8601. When this passes with the mark still standing, the nightly purge is free to
        /// erase the row (SYNC.md §17.6) — logging in before it lands undoes the mark instead.
        let purgeAfter: String

        enum CodingKeys: String, CodingKey {
            case purgeAfter = "purge_after"
        }
    }
}

struct DeviceListResponse: Codable {
    let success: Bool
    let data: DeviceListData?
    let message: String?
    let timestamp: String

    struct DeviceListData: Codable {
        let devices: [DeviceEntry]
    }

    struct DeviceEntry: Codable {
        let deviceId: String
        /// Already resolved on the server (§19.1): the table that turns `iPhone17,4` into a name
        /// ages every September, and there it is fixed by a deploy for every build in the field.
        let name: String
        /// ISO 8601, like `purgeAfter` above — `nil` for a device that has never completed a
        /// sync run.
        let lastSeenAt: String?

        enum CodingKeys: String, CodingKey {
            case deviceId = "device_id"
            case name
            case lastSeenAt = "last_seen_at"
        }
    }
}

struct RevokeDeviceResponse: Codable {
    let success: Bool
    let message: String?
    let timestamp: String
}

struct CheckEmailResponse: Codable {
    let data: CheckEmailData
    let timestamp: String
    
    struct CheckEmailData: Codable {
        let exists: Bool
        let email: String
        let name: String?
    }
}

struct CheckPhoneResponse: Codable {
    let success: Bool
    let error: String?
    let message: String?
    let data: CheckPhoneData?
    let timestamp: String
    
    struct CheckPhoneData: Codable {
        let phone: String
        let exists: Bool
        let flashCall: FlashCallData?
        
        enum CodingKeys: String, CodingKey {
            case phone
            case exists
            case flashCall = "flash_call"
        }
    }
    
    struct FlashCallData: Codable {
        let requestId: String
        let from: String
        
        enum CodingKeys: String, CodingKey {
            case requestId
            case from
        }
    }
}

struct VerifyCodeResponse: Codable {
    let success: Bool
    let data: VerifyCodeData?
    let message: String?
    let timestamp: String
    
    struct VerifyCodeData: Codable {
        let deviceId: String
        let user: UserDetails  // ← Simplified - removed userId and isNewUser
        
        enum CodingKeys: String, CodingKey {
            case deviceId = "device_id"
            case user
        }
    }
}

struct VerifyFlashCallResponse: Codable {
    let success: Bool
    let error: String?
    let message: String?
    let data: VerifyFlashCallData?
    let timestamp: String
    
    struct VerifyFlashCallData: Codable {
        let deviceId: String
        let user: UserDetails  // ← Now uses shared UserDetails
        
        enum CodingKeys: String, CodingKey {
            case deviceId = "device_id"
            case user
        }
    }
}

/// The answer to `POST /auth/email` (SYNC.md §18.4). `alreadyYours` is the branch where nothing
/// was sent because nothing needs to be: the address is already on this account.
struct EmailBindingRequestResponse: Codable {
    let success: Bool
    let data: EmailBindingRequestData?
    let message: String?
    let timestamp: String

    struct EmailBindingRequestData: Codable {
        /// Normalized by the server (`lowercase` + `trim`) — the confirmation has to send back
        /// this address, not the one that was typed.
        let email: String
        /// Whether the account already had an address. Only the wording differs; the endpoint is
        /// the same write either way (§18.2).
        let isChange: Bool
        let alreadyYours: Bool
        /// False also for a resend inside the throttle window, where the code already in flight
        /// is still the valid one.
        let sent: Bool
        let expiresAt: String?
    }
}

/// The answer to `POST /auth/email/confirm` (§18.12). Two flags come back and the screen shows
/// the second: `revertWindowOpened` says whether a revert window was opened, `previousNotified`
/// whether a letter is on its way to the address the account just left. They disagree on exactly
/// one path — a change away from the anchor warns the anchor without opening a window (§18.7).
struct EmailBindingConfirmResponse: Codable {
    let success: Bool
    let data: EmailBindingConfirmData?
    let message: String?
    let timestamp: String

    struct EmailBindingConfirmData: Codable {
        let email: String
        /// False for the no-op branch: the address was already on the account when the code
        /// landed, most likely a second tap on the same button.
        let changed: Bool
        let revertWindowOpened: Bool
        let previousNotified: Bool
    }
}

/// The answer to both `GET` and `POST /auth/consent` (SYNC.md §21.3, §21.5).
struct ConsentResponse: Codable {
    let success: Bool
    let data: ConsentData?
    let message: String?
    let timestamp: String

    struct ConsentData: Codable {
        let version: Int
    }
}

/// The answer to `GET /config`. Hosting configuration, not account data: empty `tipsBaseUrl`
/// hides Tips; a non-empty value is the root for `/{locale}/{girls|adult}/`.
struct AppConfigResponse: Codable {
    let success: Bool
    let data: AppConfigData?
    let message: String?
    let timestamp: String

    struct AppConfigData: Codable {
        /// Tips site root from hosting `TIPS_URL` (not a finished section page). Wire key stays
        /// `tips_url`; the Swift name is the base the app appends locale/audience under.
        let tipsBaseUrl: String

        enum CodingKeys: String, CodingKey {
            case tipsBaseUrl = "tips_url"
        }
    }
}

struct APIError: Codable {
    let error: String        // Error code (e.g., "CODE_ALREADY_SENT")
    let message: String?     // Localized error message from server
    let timestamp: String
    /// `EMAIL_TAKEN` only, and only when the address is held by an account inside its deletion
    /// grace period: the date it comes free (SYNC.md §18.5). Absent means held by a live account.
    let availableAfter: String?
    /// `INVALID_CODE` and `TOO_MANY_ATTEMPTS` only.
    let remainingAttempts: Int?
    /// The envelope's own `data`, read only for what a refusal needs from it.
    let data: RefusalData?

    /// `CONSENT_OUTDATED` and `INVALID_CONSENT_VERSION` carry the current consent version here
    /// (SYNC.md §21.3).
    ///
    /// Decoded leniently, because other refusals put other things under `data` and this whole
    /// envelope is decoded with `try?`: a `data` of a shape this does not expect must cost only
    /// this field, never the refusal around it — losing that would turn every such answer into a
    /// bare `httpError`.
    struct RefusalData: Codable {
        let version: Int?

        private enum CodingKeys: String, CodingKey {
            case version
        }

        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            version = try? container?.decodeIfPresent(Int.self, forKey: .version)
        }
    }
}

extension APIError {
    /// What a person should read: the server's localized message when it sent one, the bare
    /// error code when it did not.
    var displayMessage: String { message ?? error }
}

// MARK: - Errors
enum APIServiceError: Error, LocalizedError {
    case invalidURL
    case noData
    case decodingError
    case httpError(Int)
    case serverError(String)
    case networkError(Error)
    case unauthorized
    case phoneNotAllowed(String) // New error type for phone authentication
    /// A 4xx the server explained, carried whole rather than flattened to its message.
    ///
    /// Every caller before email binding only ever wanted the text, and `AuthenticationError`
    /// still takes only that. The binding flow is the first that has to tell one refusal from
    /// another — an occupied address from a stale request from a wrong code (SYNC.md §18.4) —
    /// and the machine-readable `error` code is the only thing that says which.
    case refused(APIError)
    case rateLimited(retryAfter: TimeInterval?, refusal: APIError?)  // 429
    case serverUnavailable(status: Int, message: String?)           // 5xx

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .noData:
            return "No data received"
        case .decodingError:
            return "Failed to decode response"
        case .httpError(let code):
            return "HTTP Error: \(code)"
        case .serverError(let message):
            return message
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .unauthorized:
            return "User not authorized"
        case .phoneNotAllowed(let message):
            return message
        case .refused(let refusal):
            return refusal.displayMessage
        case .rateLimited(_, let refusal):
            return refusal?.displayMessage ?? "Too many requests. Please try again later."
        case .serverUnavailable(let status, let message):
            return message ?? "Server unavailable (HTTP \(status))."
        }
    }
}

// MARK: - API Service Implementation
final class APIService: APIServiceProtocol, Sendable {
    
    // MARK: - Properties
    private let baseURL = Constants.URLs.api
    private let session: URLSession
    
    // MARK: - Initialization
    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }
    
    // MARK: - Public Methods
    
    /// Migrates user to new device authentication system
    func migrateUser(userId: String, consentVersion: Int) async throws -> MigrationResponse {
        let url = URL(string: "\(baseURL)/auth/migrate")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The migration screen shows the server's message when it fails.
        addLanguageHeaders(to: &request)
        
        let requestBody = MigrateUserRequest(
            userId: userId,
            deviceModel: DeviceModel.identifier,
            consentVersion: consentVersion
        )
        
        request.httpBody = try JSONEncoder().encode(requestBody)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(MigrationResponse.self, from: data)
    }
    
    /// Updates APNS token for push notifications
    func updateAPNSToken(deviceId: String, apnsToken: String) async throws -> APNSTokenResponse {
        let url = URL(string: "\(baseURL)/auth/apns-token")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        
        // Automatic environment detection
        #if DEBUG
        let isDevelopment = true
        #else
        let isDevelopment = false
        #endif
        
        let body = UpdateAPNSTokenRequest(
            apnsToken: apnsToken,
            isDevelopment: isDevelopment
        )
        
        request.httpBody = try JSONEncoder().encode(body)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(APNSTokenResponse.self, from: data)
    }
    
    /// Logs out user from device
    func logout(deviceId: String) async throws -> LogoutResponse {
        let url = URL(string: "\(baseURL)/auth/logout")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(LogoutResponse.self, from: data)
    }

    /// Marks the account for deletion — same endpoint family as `logout`, `DELETE` and
    /// `Authorization: Bearer <device_id>`, under the same session budget (SYNC.md §17.3).
    func deleteAccount(deviceId: String) async throws -> DeleteAccountResponse {
        let url = URL(string: "\(baseURL)/auth/account")!

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(DeleteAccountResponse.self, from: data)
    }

    /// Checks if email exists and returns user info
    func checkEmail(_ email: String) async throws -> CheckEmailResponse {
        let url = URL(string: "\(baseURL)/auth/check-email")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Add language headers for localized responses
        addLanguageHeaders(to: &request)
        
        let requestBody = CheckEmailRequest(email: email)
        request.httpBody = try JSONEncoder().encode(requestBody)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(CheckEmailResponse.self, from: data)
    }
    
    /// Checks if phone exists in old database and initiates Flash Call
    func checkPhone(_ phone: String) async throws -> CheckPhoneResponse {
        let url = URL(string: "\(baseURL)/auth/check-phone")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Add language headers for localized responses
        addLanguageHeaders(to: &request)
        
        let requestBody = CheckPhoneRequest(phone: phone)
        request.httpBody = try JSONEncoder().encode(requestBody)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(CheckPhoneResponse.self, from: data)
    }
    
    /// Verifies code and registers/logs in user with device
    func verifyCode(email: String, code: String, name: String?, consentVersion: Int) async throws -> VerifyCodeResponse {
        let url = URL(string: "\(baseURL)/auth/verify-code")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Add language headers for localized responses
        addLanguageHeaders(to: &request)
        
        let requestBody = VerifyCodeRequest(
            email: email,
            code: code,
            deviceModel: DeviceModel.identifier,
            name: name,
            consentVersion: consentVersion
        )
        
        request.httpBody = try JSONEncoder().encode(requestBody)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(VerifyCodeResponse.self, from: data)
    }
    
    /// Verifies Flash Call code and authenticates user
    func verifyFlashCall(requestId: String, code: String, consentVersion: Int) async throws -> VerifyFlashCallResponse {
        let url = URL(string: "\(baseURL)/auth/verify-flash-call")!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Add language headers for localized responses
        addLanguageHeaders(to: &request)
        
        let requestBody = VerifyFlashCallRequest(
            requestId: requestId,
            code: code,
            deviceModel: DeviceModel.identifier,
            consentVersion: consentVersion
        )
        request.httpBody = try JSONEncoder().encode(requestBody)
        
        let (data, response) = try await performRequest(request)
        
        try validateHTTPResponse(response, data: data)
        
        return try JSONDecoder().decode(VerifyFlashCallResponse.self, from: data)
    }
    
    /// Asks for a confirmation code on an address being bound or changed to (SYNC.md §18.4).
    ///
    /// `X-App-Language` is not decoration on this pair. The letter carrying the code is rendered
    /// in it, and on a change the server stores it on the revert window — the revert page is
    /// server-rendered HTML reached from a mail client, so the language on that row is the only
    /// thing that keeps it from being English for a Russian-speaking reader (§18.3).
    func requestEmailBinding(deviceId: String, email: String) async throws -> EmailBindingRequestResponse {
        let url = URL(string: "\(baseURL)/auth/email")!

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        addLanguageHeaders(to: &request)

        request.httpBody = try JSONEncoder().encode(EmailBindingRequest(email: email))

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(EmailBindingRequestResponse.self, from: data)
    }

    /// Confirms the code and writes the address (§18.4). The write moves `profile_revision`, so
    /// the new address reaches this device — and every other one — by an ordinary sync pull.
    func confirmEmailBinding(deviceId: String, email: String, code: String) async throws -> EmailBindingConfirmResponse {
        let url = URL(string: "\(baseURL)/auth/email/confirm")!

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        addLanguageHeaders(to: &request)

        request.httpBody = try JSONEncoder().encode(EmailBindingConfirmRequest(email: email, code: code))

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(EmailBindingConfirmResponse.self, from: data)
    }

    /// The account's sessions (SYNC.md §19).
    ///
    /// `X-App-Language` matters here for one row in the answer: a device whose model was never
    /// recorded is named by the server, and that name is a sentence rather than an identifier.
    func listDevices(deviceId: String) async throws -> DeviceListResponse {
        let url = URL(string: "\(baseURL)/auth/devices")!

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        addLanguageHeaders(to: &request)

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(DeviceListResponse.self, from: data)
    }

    /// Revokes one other session (§19.4). Nothing tells the revoked device: its next run answers
    /// 401, and §6 keeps its local database on that answer.
    func revokeDevice(deviceId: String, targetDeviceId: String) async throws -> RevokeDeviceResponse {
        let url = URL(string: "\(baseURL)/auth/devices")!
            .appendingPathComponent(targetDeviceId)

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        addLanguageHeaders(to: &request)

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(RevokeDeviceResponse.self, from: data)
    }

    /// One round of a sync run (SYNC.md §4).
    ///
    /// The 200 body is the bare object of §4.2 — no `success`/`timestamp` envelope, because a run
    /// has no partial success and `rejected` is not an error. 4xx and 5xx *do* come wrapped, and
    /// `validateHTTPResponse` reads them exactly as it does for the auth endpoints.
    ///
    /// Its request and response models live in `SyncPayload.swift` rather than here with the
    /// others: `DatabaseServiceProtocol.applySync` takes the same rows, so they are a shape two
    /// services share.
    func sync(deviceId: String, request syncRequest: SyncRequest) async throws -> SyncResponse {
        let url = URL(string: "\(baseURL)/data/sync")!

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")

        request.httpBody = try JSONEncoder().encode(syncRequest)

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(SyncResponse.self, from: data)
    }

    /// `Cache-Control: no-store` is the server's, and it is honoured here too: a cached number is
    /// one the sign-in would be refused with.
    func fetchConsentVersion() async throws -> ConsentResponse {
        let url = URL(string: "\(baseURL)/auth/consent")!

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        addLanguageHeaders(to: &request)

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(ConsentResponse.self, from: data)
    }

    /// Same `Cache-Control: no-store` as consent: HTTP cache must not keep an empty tips base
    /// after the operator turns Tips on (or the reverse). The app's own TTL cache lives elsewhere.

    func fetchAppConfig() async throws -> AppConfigResponse {
        let url = URL(string: "\(baseURL)/config")!

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        addLanguageHeaders(to: &request)

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(AppConfigResponse.self, from: data)
    }

    func acceptConsent(deviceId: String, version: Int) async throws -> ConsentResponse {
        let url = URL(string: "\(baseURL)/auth/consent")!

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(deviceId)", forHTTPHeaderField: "Authorization")
        addLanguageHeaders(to: &request)

        request.httpBody = try JSONEncoder().encode(ConsentRequest(version: version))

        let (data, response) = try await performRequest(request)

        try validateHTTPResponse(response, data: data)

        return try JSONDecoder().decode(ConsentResponse.self, from: data)
    }

    // MARK: - Private Methods

    /// Runs the request and wraps any transport-level failure (DNS, timeout, offline, TLS…)
    /// as `APIServiceError.networkError` — the single choke point for that, same role
    /// `validateHTTPResponse` plays for HTTP status. Without it, a raw `URLError` reaches
    /// `AuthenticationError.from(_:)`, doesn't match its `APIServiceError.networkError` case,
    /// and falls through to the generic `.unknownError`.
    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as APIServiceError {
            throw error
        } catch {
            throw APIServiceError.networkError(error)
        }
    }

    
    /// Validates HTTP response and handles errors
    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            return
        }
        
        if httpResponse.statusCode == 401 {
            AppLogger.warn("API returned 401 Unauthorized - user needs re-authentication")
            throw APIServiceError.unauthorized
        }

        let errorResponse = try? JSONDecoder().decode(APIError.self, from: data)

        if httpResponse.statusCode == 429 {
            let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw APIServiceError.rateLimited(retryAfter: retryAfter, refusal: errorResponse)
        }

        if httpResponse.statusCode >= 500 {
            throw APIServiceError.serverUnavailable(status: httpResponse.statusCode, message: errorResponse?.message ?? errorResponse?.error)
        }

        if httpResponse.statusCode >= 400 {
            if let errorResponse {
                // The whole envelope, not just its message: every caller that only wants the text
                // reads `errorDescription`, which is the same string this used to throw.
                throw APIServiceError.refused(errorResponse)
            } else {
                throw APIServiceError.httpError(httpResponse.statusCode)
            }
        }
    }
    
    /// Add language-related headers to request
    private func addLanguageHeaders(to request: inout URLRequest) {
        let currentLanguage = Locale.current.languageCode ?? "en"
        // Custom headers for our API
        request.setValue(
            currentLanguage,
            forHTTPHeaderField: "X-App-Language"
        )
    }
}
