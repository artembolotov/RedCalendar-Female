//
//  UserDetails.swift
//  RedCalendar-Female
//
//  Created by Артём Болотов on 09.06.2025.
//

import Foundation

// MARK: - User Details
struct UserDetails: Codable, Equatable {
    let userId: String          // Firebase UID - always present (keeping original field)
    let name: String?           // User name
    let email: String?          // User email
    let phoneNumber: String?    // User phone number
    /// ISO `YYYY-MM-DD`, or `nil` when the person has not set one. Optional — the calendar never
    /// requires it; `AgeAccessLevel` is derived from this at the point of use.
    let dateOfBirth: String? = nil
    let settings: UserSettings? // User settings (JSONB from database)

    // Convenience computed property for API compatibility
    var id: String { userId }

    enum CodingKeys: String, CodingKey {
        case userId = "id"
        case name
        case email
        case phoneNumber = "phone_number"
        case dateOfBirth = "date_of_birth"
        case settings
    }
}

// MARK: - User Settings
struct UserSettings: Codable, Equatable {
    let cycle: CycleSettings?
    let predictions: PredictionSettings?
    let notifications: NotificationSettings?

    struct CycleSettings: Codable, Equatable {
        let defaultLength: Int?
        let defaultPeriodLength: Int?
        let lutealPhaseLength: Int?
        /// Whether marking a new period start also confirms the previous one, at the length the
        /// calendar draws it, when it was left open. `nil` means "never chosen" and resolves to
        /// `Constants.Cycle.defaultAutoConfirmPreviousCycle` — see `ResolvedCycleSettings`.
        let autoConfirmPreviousCycle: Bool?

        enum CodingKeys: String, CodingKey {
            case defaultLength = "default_length"
            case defaultPeriodLength = "default_period_length"
            case lutealPhaseLength = "luteal_phase_length"
            case autoConfirmPreviousCycle = "auto_confirm_previous_cycle"
        }
    }
    
    struct PredictionSettings: Codable, Equatable {
        let enablePeriod: Bool?
        let enableFertile: Bool?
        
        enum CodingKeys: String, CodingKey {
            case enablePeriod = "enable_period"
            case enableFertile = "enable_fertile"
        }
    }
    
    struct NotificationSettings: Codable, Equatable {
        let muted: Bool?
    }
}

// MARK: - Convenience Initializers
extension UserDetails {
    
    /// Initialize from API response data
    init(from apiUser: APIUserInfo) {
        self.userId = apiUser.id
        self.name = apiUser.name
        self.email = apiUser.email
        self.phoneNumber = apiUser.phoneNumber
        self.dateOfBirth = apiUser.dateOfBirth
        self.settings = apiUser.settings
    }

    /// Initialize with minimal data (for migration/legacy)
    init(userId: String) {
        self.userId = userId
        self.name = nil
        self.email = nil
        self.phoneNumber = nil
        self.dateOfBirth = nil
        self.settings = nil
    }

    /// From the local `user_profile` row (SYNC.md §3.1, §12 item 6). `nil` until the row has a
    /// `user_id`, which a sync run writes along with the profile it pulled (§5.1 step 7) — so
    /// before the first successful run there is simply nothing in the table.
    ///
    /// Assigned field-by-field rather than through the memberwise init: `dateOfBirth` has a
    /// default (`= nil`), so it is not a memberwise parameter and cannot be passed by name.
    init?(_ record: UserProfileRecord) {
        guard let userId = record.userId else { return nil }
        self.userId = userId
        self.name = record.name
        self.email = record.email
        self.phoneNumber = record.phoneNumber
        self.dateOfBirth = record.dateOfBirth
        self.settings = record.settings
    }
}

// MARK: - API Response Helper (temporary type alias)
// This allows gradual migration from nested UserInfo structs in API responses
typealias APIUserInfo = UserDetails
