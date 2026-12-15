//
//  DateOfBirthEditView.swift
//  RedCalendar-Female
//

import SwiftUI

/// Value-based push target for `DateOfBirthEditView` inside a `NavigationStack` (Tips age deep link).
enum DateOfBirthEditorRoute: Hashable {
    case editor
}

private enum DateOfBirthStackRoutingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// When true, the profile DOB row uses `NavigationLink(value:)` so it shares the stack path
    /// with the Tips age deep link instead of a destination-based `NavigationLink`.
    var dateOfBirthStackRouting: Bool {
        get { self[DateOfBirthStackRoutingKey.self] }
        set { self[DateOfBirthStackRoutingKey.self] = newValue }
    }
}

/// Pushed from the profile date-of-birth row. A wheel spin is not itself a commit — Done writes,
/// the system back button / swipe discards. Clear is immediate when a value was already stored.
struct DateOfBirthEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: Date
    /// Set only when the ISO day leaves the opening value. Distinguishes a real drum move from
    /// the resting −25 position on a first save (where `selectedDate != nil` alone would enable Done).
    @State private var hasMovedFromOpening = false

    private let hadStoredValueOnOpen: Bool

    init(storedDateOfBirth: String?) {
        let initial = Self.initialDate(from: storedDateOfBirth)
        _selectedDate = State(initialValue: initial)
        hadStoredValueOnOpen = storedDateOfBirth != nil
    }

    var body: some View {
        Form {
            Section {
                // Trailing-label form — not `DatePicker("", …)`. The title overload takes
                // LocalizedStringKey, so Xcode extracts `""` into the catalog on every build.
                DatePicker(
                    selection: dateBinding,
                    in: DateOfBirth.selectableRange(),
                    displayedComponents: .date
                ) {
                    EmptyView()
                }
                .datePickerStyle(.wheel)
                .labelsHidden()
                .environment(\.calendar, DateOfBirth.utcCalendar)
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            }

            if hadStoredValueOnOpen {
                Section {
                    Button("Profile.DateOfBirth.Delete", role: .destructive, action: clear)
                }
            }
        }
        .navigationTitle("Profile.DateOfBirth.Title")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                ConfirmButton("Common.Done", isEnabled: canSave, action: save)
            }
        }
    }

    // MARK: - Private

    /// Writes through a binding so only an ISO-day change counts as a move — a same-value
    /// re-publish from the picker must not unlock Done on a first-open −25 resting day.
    private var dateBinding: Binding<Date> {
        Binding(
            get: { selectedDate },
            set: { newValue in
                let newISO = DateOfBirth.string(from: newValue)
                if newISO != DateOfBirth.string(from: selectedDate) {
                    hasMovedFromOpening = true
                }
                selectedDate = newValue
            }
        )
    }

    /// Done stays off while the drums still show the already-stored day. From unset, Done also
    /// stays off until the drums leave the opening day (and stays on if they return to it after
    /// a move — so a birthday that equals the −25 resting day can still be confirmed).
    private var canSave: Bool {
        let current = DateOfBirth.string(from: selectedDate)
        guard current != store.state.userProfile?.dateOfBirth else { return false }
        if hadStoredValueOnOpen { return true }
        return hasMovedFromOpening
    }

    private func save() {
        store.send(.data(.setDateOfBirth(DateOfBirth.string(from: selectedDate))))
        dismiss()
    }

    private func clear() {
        store.send(.data(.setDateOfBirth(nil)))
        dismiss()
    }

    private static func initialDate(from stored: String?) -> Date {
        if let stored, let date = DateOfBirth.date(from: stored) {
            return date
        }
        let range = DateOfBirth.selectableRange()
        let proposed = DateOfBirth.utcCalendar.date(byAdding: .year, value: -25, to: Date()) ?? Date()
        return min(max(proposed, range.lowerBound), range.upperBound)
    }
}

#Preview {
    NavigationView {
        DateOfBirthEditView(storedDateOfBirth: "1990-06-28")
            .environmentObject(
                AppStore(
                    initialState: AppState(
                        authState: .authenticated(deviceId: "test-device-id"),
                        userProfile: UserDetails(
                            userId: "test-user-id",
                            name: "Анна",
                            email: "anna@example.com",
                            phoneNumber: nil,
                            dateOfBirth: "1990-06-28",
                            settings: nil
                        )
                    ),
                    reducer: appReducer,
                    middlewares: []
                )
            )
    }
}
