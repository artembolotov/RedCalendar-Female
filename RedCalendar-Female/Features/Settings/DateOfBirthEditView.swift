//
//  DateOfBirthEditView.swift
//  RedCalendar-Female
//

import SwiftUI

/// Pushed from the profile date-of-birth row. Explicit Cancel / Done — unlike the name field,
/// a wheel spin is not itself a commit — plus a separate Clear path when a value is already stored.
struct DateOfBirthEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: Date
    @State private var isConfirmingClear = false

    private let hadStoredValueOnOpen: Bool

    init(storedDateOfBirth: String?) {
        let initial = Self.initialDate(from: storedDateOfBirth)
        _selectedDate = State(initialValue: initial)
        hadStoredValueOnOpen = storedDateOfBirth != nil
    }

    var body: some View {
        Form {
            Section {
                DatePicker(
                    "",
                    selection: $selectedDate,
                    in: DateOfBirth.selectableRange(),
                    displayedComponents: .date
                )
                .datePickerStyle(.wheel)
                .labelsHidden()
                .environment(\.calendar, DateOfBirth.utcCalendar)
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            }

            if hadStoredValueOnOpen {
                Section {
                    Button("Profile.DateOfBirth.Clear", role: .destructive) {
                        isConfirmingClear = true
                    }
                }
            }
        }
        .navigationTitle("Profile.DateOfBirth.Title")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Common.Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                ConfirmButton("Common.Done", isEnabled: canSave, action: save)
            }
        }
        .confirmationDialog(
            "Profile.DateOfBirth.Clear.Confirm",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Profile.DateOfBirth.Clear", role: .destructive, action: clear)
            Button("Common.Cancel", role: .cancel) {}
        }
    }

    // MARK: - Private

    /// Done stays off while the drums still show the already-stored day. Opening from unset
    /// always differs from `nil`, so confirming the −25 default is an intentional first save.
    private var canSave: Bool {
        DateOfBirth.string(from: selectedDate) != store.state.userProfile?.dateOfBirth
    }

    private func save() {
        let iso = DateOfBirth.string(from: selectedDate)
        guard DateOfBirth.isValid(iso) else { return }
        store.send(.data(.setDateOfBirth(iso)))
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
