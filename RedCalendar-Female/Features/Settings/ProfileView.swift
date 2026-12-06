//
//  ProfileView.swift
//  RedCalendar-Female
//

import SwiftUI

/// Pushed from `SettingsView`'s profile row. Everything that identifies the account or shapes
/// how the calendar predicts lives here — name, email, optional date of birth, the two cycle
/// numbers, and the account's own destructive action — rather than spread across the top-level
/// Settings list next to unrelated rows like the theme picker and the sign-out button.
///
/// The name, date of birth and the two cycle numbers are edited in place, debounced; the email
/// row opens the two-step flow of SYNC.md §18 in a sheet, because it is not an edit this device
/// may make — the address is written by the server, against a code sent to it, and only reaches
/// this screen back down the sync pull.
struct ProfileView: View {
    @EnvironmentObject var store: AppStore

    // Same shape `SettingsView`'s steppers used to hold their drafts in, and still do here: `nil`
    // until the user has touched the control, so each field shows the stored value (or nothing)
    // until then and the user's own edit from that point on. A draft equal to what is already
    // stored commits nothing — see `commitDrafts` below.
    @State private var draftName: String?
    @State private var draftCycleLength: Int?
    @State private var draftPeriodLength: Int?
    @FocusState private var isNameFieldFocused: Bool

    /// `nil` until the person actually changes the picker. Clearing goes through
    /// `clearDateOfBirth` rather than a draft, because an empty DatePicker is not a meaningful
    /// state the way an empty name field is.
    @State private var draftDateOfBirth: Date?
    @State private var isEditingDateOfBirth = false
    /// Civil day shown when the editor opened — used to ignore a DatePicker `set` that only
    /// echoes the baseline on appear (which would otherwise debounce-save a default nobody chose).
    @State private var dateOfBirthPickerBaseline: Date?

    /// The switch's own position while the write goes round, exactly as `SettingsView`'s
    /// notifications toggle holds its draft — undebounced, since one flick is the whole intent.
    @State private var draftAutoConfirmPreviousCycle: Bool?

    @State private var isPresentingDeleteAccount = false

    var body: some View {
        Form {
            Section {
                TextField("Profile.Name.Placeholder", text: nameBinding)
                    .textContentType(.name)
                    .autocapitalization(.words)
                    .disableAutocorrection(true)
                    .submitLabel(.done)
                    .focused($isNameFieldFocused)
                    .onSubmit { isNameFieldFocused = false }
            } header: {
                Text("Profile.Name.Header")
            } footer: {
                Text("Profile.Name.Footer")
            }

            // The row opens the flow of SYNC.md §18 — one sheet for both edges of it, because
            // binding an address and changing the one on the account are the same write to the
            // same column and the same endpoint answers both.
            //
            // The placeholder value is red rather than the usual `.secondary`: unlike the name
            // field, an unset email is not merely incomplete, it is a countdown, and the value
            // should look like one from the moment the screen opens rather than only once the
            // person has read as far as the footer.
            Section {
                Button {
                    store.send(.emailBinding(.set(.entry())))
                } label: {
                    HStack {
                        Text("Profile.Email.Title")
                            .foregroundColor(.primary)
                        Spacer()
                        if let email = store.state.userProfile?.email {
                            Text(email)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Profile.Email.Unset")
                                .foregroundColor(.red)
                        }
                        // The chevron a `NavigationLink` would have drawn for itself. This is a
                        // sheet rather than a push — the flow has its own two-step back — so the
                        // affordance has to be put back by hand.
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Color(.tertiaryLabel))
                    }
                }
            } footer: {
                if store.state.userProfile?.email == nil {
                    // Phone sign-in is on the way out (SYNC.md §12, items 14–16 retire Firebase
                    // and the phone lookup it backs) — an account with no email on file is an
                    // account with no way back in once that lands.
                    Text("Profile.Email.LegacyPhone.Footer")
                        .font(.footnote)
                } else {
                    Text("Profile.Email.Footer")
                        .font(.footnote)
                }
            }

            dateOfBirthSection

            cycleLengthSection
            periodLengthSection
            autoConfirmPreviousCycleSection

            // Its own section and the system red: this really does destroy the account, not just
            // the session `SettingsView`'s "Выйти" ends, and it sits at the bottom of the one
            // screen the account's own identity and cycle data live on, rather than next to
            // unrelated rows like the accent picker.
            Section {
                Button("Profile.DeleteAccount.Button", role: .destructive) {
                    isPresentingDeleteAccount = true
                }
            }
        }
        .navigationTitle("Profile.Title")
        .navigationBarTitleDisplayMode(.inline)
        // No close button to commit from — this is a push, not a sheet — so `onDisappear` (the
        // swipe-back included) is the only safety net for a tap that fell inside the debounce
        // window, for all three drafts below.
        .onDisappear(perform: handleDisappear)
        .task(id: draftName) { await commitAfterPause() }
        .task(id: draftCycleLength) { await commitAfterPause() }
        .task(id: draftPeriodLength) { await commitAfterPause() }
        .task(id: draftDateOfBirth) { await commitAfterPause() }
        // A draft outlives its own write on purpose, and is dropped here — when the write comes
        // back down the profile observation and the store agrees with it. Dropping it in
        // `commitDrafts` instead would put the stored value back on screen for the length of the
        // GRDB round trip, so a stepper would count down again under the finger.
        //
        // Held any longer than that, a draft stops describing an edit and starts overwriting one.
        // These two numbers have a writer that is not the user: the forecast measured off the
        // recorded cycles (`CycleForecast`), which a pull from another device can land at any
        // moment this screen is open. A draft equal to what is already stored would then hide the
        // new value here and `onDisappear` would commit the old one back over it.
        .onChange(of: store.state.cycleSettings, perform: clearMatchingCycleDrafts)
        // The same for the name, whose other writer is the same pull. Trimmed on both sides of
        // the comparison, and against `""` for the cleared name, so it matches what
        // `commitDrafts` actually sent.
        .onChange(of: store.state.userProfile?.name, perform: clearMatchingNameDraft)
        .onChange(of: store.state.userProfile?.dateOfBirth, perform: handleStoredDateOfBirthChange)
        .sheet(isPresented: $isPresentingDeleteAccount) {
            DeleteAccountSheet()
        }
        // The email row's sheet is not presented from here but from the settings sheet's root
        // (`emailBindingSheet()`), so a notification tap reaches it whichever screen is on top.
    }

    // MARK: - Private Views

    /// Optional. Shows «Не указана» until the person opens the picker; clearing puts that row
    /// back. Wheel style (day / month / year drums) matches the usual birthday editor pattern.
    /// The calendar does not need a DOB — the footer says so, and `AgeAccessLevel` stays
    /// `.unknown` without one.
    private var dateOfBirthSection: some View {
        Section {
            if showsDateOfBirthEditor {
                dateOfBirthWheel
                if showsDateOfBirthClear {
                    Button("Profile.DateOfBirth.Clear", role: .destructive) {
                        clearDateOfBirth()
                    }
                }
            } else {
                Button {
                    beginEditingDateOfBirth()
                } label: {
                    HStack {
                        Text("Profile.DateOfBirth.Title")
                            .foregroundColor(.primary)
                        Spacer()
                        Text("Profile.DateOfBirth.Unset")
                            .foregroundColor(.secondary)
                    }
                }
            }
        } header: {
            if showsDateOfBirthEditor {
                Text("Profile.DateOfBirth.Title")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Profile.DateOfBirth.Footer")
                Link(destination: Constants.URLs.privacyPolicy) {
                    Text("Profile.DateOfBirth.Privacy.Button")
                }
            }
            .font(.footnote)
        }
    }

    /// Day / month / year drums (Telegram-style), not the compact calendar popover.
    private var dateOfBirthWheel: some View {
        DatePicker(
            "",
            selection: dateOfBirthBinding,
            in: DateOfBirth.selectableRange(),
            displayedComponents: .date
        )
        .datePickerStyle(.wheel)
        .labelsHidden()
        // UTC so the drums' civil days match `selectableRange` / the API's today.
        .environment(\.calendar, DateOfBirth.utcCalendar)
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
    }

    // The two values the calendar predicts with. Ported from `SettingsView` verbatim — same
    // debounce, same clamped-for-display fallback, same reasoning: see `cycleLength` below.
    //
    // The forecast note is folded into this sentence rather than stacked under it: two rows in
    // the same footnote grey, with a separator between them, read as one paragraph broken in
    // half. `periodLengthSection` has no description to fold into and carries the note as its own
    // footer.
    private var cycleLengthSection: some View {
        Section {
            Stepper(
                value: cycleLengthBinding,
                in: Constants.Cycle.minCycleLength...Constants.Cycle.maxCycleLength
            ) {
                Text(cycleLength.localizedDays)
            }
            // The section header names the setting on screen but is not part of the control, so
            // VoiceOver would otherwise announce an adjustable "28 дней" belonging to nothing.
            .accessibilityLabel("Profile.CycleLength.Header")
            .accessibilityValue(cycleLength.localizedDays)
        } header: {
            Text("Profile.CycleLength.Header")
        } footer: {
            Text(String.localized("Profile.CycleLength.Footer", Self.forecastNote))
                .font(.footnote)
        }
    }

    private var periodLengthSection: some View {
        Section {
            Stepper(
                value: periodLengthBinding,
                in: Constants.Cycle.minPeriodLength...Constants.Cycle.maxPeriodLength
            ) {
                Text(periodLength.localizedDays)
            }
            .accessibilityLabel("Profile.PeriodLength.Header")
            .accessibilityValue(periodLength.localizedDays)
        } header: {
            Text("Profile.PeriodLength.Header")
        } footer: {
            Text(Self.forecastNote)
                .font(.footnote)
        }
    }

    // The option RedCalendar 2.0 had under the same name: a new period start left the previous
    // one open more often than not, since ending it was a separate tap nobody remembered to make.
    private var autoConfirmPreviousCycleSection: some View {
        Section {
            Toggle("Profile.AutoConfirm.Title", isOn: autoConfirmPreviousCycleBinding)
        } footer: {
            Text(String.localized("Profile.AutoConfirm.Footer", periodLength.localizedDays))
                .font(.footnote)
        }
    }

    /// Both numbers are measured back off the recorded cycles once there are enough of them
    /// (`CycleForecast`), so a value typed here can change by itself once a later cycle is
    /// recorded. Said in both sections, and said before it happens: a number that moves on its
    /// own reads as an edit that failed to save unless the screen has already claimed it as
    /// behaviour.
    ///
    /// Present tense and no threshold in the wording, because the sentence has to be true on both
    /// sides of one: for the person whose value is already being measured, and for the person
    /// whose first cycles are still governed by the number they typed.
    private static var forecastNote: String { String(localized: "Profile.Forecast.Note") }

    // MARK: - Private Methods

    // The stored name, or nothing, until the draft says otherwise — see `cycleLength` below for
    // the same fallback and the same reason: nothing is dispatched on appear, only on a real edit.
    private var name: String { draftName ?? (store.state.userProfile?.name ?? "") }

    // What the row shows before the user touches it is the stored value **clamped** into
    // `Constants.Cycle`. Nothing validates that column: §4.5 checks the profile for shape, not
    // contents, so the server will store and hand back any number a client ever wrote there.
    // Clamping is therefore a presentation decision — and it stays one until the user touches the
    // control. Nothing is dispatched on appear, and only a tap writes: a value this build would
    // clamp is still the value that person chose, and writing our version of it back is not ours
    // to do.
    private var cycleLength: Int { draftCycleLength ?? store.state.cycleSettings.cycleLength }
    private var periodLength: Int { draftPeriodLength ?? store.state.cycleSettings.periodLength }

    private var showsDateOfBirthEditor: Bool {
        isEditingDateOfBirth
            || draftDateOfBirth != nil
            || store.state.userProfile?.dateOfBirth != nil
    }

    /// Clear only once there is something to clear — a stored value or a real draft — not on the
    /// first open from «Не указана».
    private var showsDateOfBirthClear: Bool {
        store.state.userProfile?.dateOfBirth != nil || draftDateOfBirth != nil
    }

    private var displayedDateOfBirth: Date {
        if let draftDateOfBirth { return draftDateOfBirth }
        if let stored = store.state.userProfile?.dateOfBirth,
           let date = DateOfBirth.date(from: stored) {
            return date
        }
        return Self.defaultDateOfBirthDraft
    }

    /// Mid-twenties starting point when opening the picker from an unset DOB — inside the
    /// selectable range, and closer to a typical first choice than `1900-01-01` or today.
    private static var defaultDateOfBirthDraft: Date {
        DateOfBirth.utcCalendar.date(byAdding: .year, value: -25, to: Date()) ?? Date()
    }

    private var nameBinding: Binding<String> {
        Binding(get: { name }, set: { draftName = $0 })
    }

    private var cycleLengthBinding: Binding<Int> {
        Binding(get: { cycleLength }, set: { draftCycleLength = $0 })
    }

    private var periodLengthBinding: Binding<Int> {
        Binding(get: { periodLength }, set: { draftPeriodLength = $0 })
    }

    private var dateOfBirthBinding: Binding<Date> {
        Binding(
            get: { displayedDateOfBirth },
            set: { newValue in
                // Ignore set-on-appear echoes: same civil day as the open baseline, or the same
                // ISO as already stored, before any real draft exists. Those are not user edits.
                if draftDateOfBirth == nil {
                    if let baseline = dateOfBirthPickerBaseline,
                       DateOfBirth.utcCalendar.isDate(newValue, inSameDayAs: baseline) {
                        return
                    }
                    if DateOfBirth.string(from: newValue) == store.state.userProfile?.dateOfBirth {
                        return
                    }
                }
                isEditingDateOfBirth = true
                draftDateOfBirth = newValue
            }
        )
    }

    // Undebounced and dispatched straight from the toggle, like `SettingsView`'s notifications
    // switch: there are no intermediate values to coalesce, so `commitDrafts` never sees this one.
    private var autoConfirmPreviousCycleBinding: Binding<Bool> {
        Binding(
            get: { draftAutoConfirmPreviousCycle ?? store.state.cycleSettings.autoConfirmPreviousCycle },
            set: { enabled in
                draftAutoConfirmPreviousCycle = enabled
                store.send(.data(.setAutoConfirmPreviousCycle(enabled)))
            }
        )
    }

    private func beginEditingDateOfBirth() {
        // Do not seed `draftDateOfBirth` here: that would debounce-commit a default the person
        // never chose. Capture the displayed baseline so an appear echo of the same day is ignored.
        dateOfBirthPickerBaseline = displayedDateOfBirth
        isEditingDateOfBirth = true
    }

    private func clearDateOfBirth() {
        draftDateOfBirth = nil
        dateOfBirthPickerBaseline = nil
        isEditingDateOfBirth = false
        if store.state.userProfile?.dateOfBirth != nil {
            store.send(.data(.setDateOfBirth(nil)))
        }
    }

    private func handleDisappear() {
        commitDrafts()
        // Leaving without picking anything puts the «Не указана» row back.
        if store.state.userProfile?.dateOfBirth == nil, draftDateOfBirth == nil {
            isEditingDateOfBirth = false
            dateOfBirthPickerBaseline = nil
        }
    }

    private func clearMatchingCycleDrafts(_ settings: ResolvedCycleSettings) {
        if draftCycleLength == settings.cycleLength { draftCycleLength = nil }
        if draftPeriodLength == settings.periodLength { draftPeriodLength = nil }
        if draftAutoConfirmPreviousCycle == settings.autoConfirmPreviousCycle {
            draftAutoConfirmPreviousCycle = nil
        }
    }

    private func clearMatchingNameDraft(_ name: String?) {
        guard let draft = draftName else { return }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == (name ?? "") {
            draftName = nil
        }
    }

    private func handleStoredDateOfBirthChange(_ stored: String?) {
        guard let draft = draftDateOfBirth else {
            if stored == nil {
                isEditingDateOfBirth = false
                dateOfBirthPickerBaseline = nil
            }
            return
        }
        if DateOfBirth.string(from: draft) == stored {
            draftDateOfBirth = nil
            dateOfBirthPickerBaseline = stored.flatMap { DateOfBirth.date(from: $0) }
            isEditingDateOfBirth = stored != nil
        }
    }

    private func commitAfterPause() async {
        // The constant the comment and tag editors wait on too.
        try? await Task.sleep(nanoseconds: Constants.Sheets.autosaveDebounceNanoseconds)
        guard !Task.isCancelled else { return }
        commitDrafts()
    }

    /// Each draft guarded against what the store already holds, so this is safe to call from all
    /// four places that call it and safe to call repeatedly. A draft equal to the stored value is
    /// not an edit and dispatches nothing.
    ///
    /// Such a draft is dropped here instead, because the `onChange` above cannot reach it: with
    /// nothing dispatched there is no write, no observation and no change of store for it to
    /// watch — and tapping + and back to − is enough to produce one. Dropping it costs nothing
    /// visually, since it holds the value already on screen, and leaving it would let a stale
    /// draft outlive the edit it never was.
    private func commitDrafts() {
        if let draft = draftName {
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            // An empty field clears the name rather than storing `""` — the same tombstone shape
            // every other soft-deleted field in this app uses (see `DatabaseService.updateName`).
            if trimmed != (store.state.userProfile?.name ?? "") {
                store.send(.data(.setName(trimmed.isEmpty ? nil : trimmed)))
            } else {
                draftName = nil
            }
        }
        if let draft = draftDateOfBirth {
            let iso = DateOfBirth.string(from: draft)
            if iso != store.state.userProfile?.dateOfBirth {
                store.send(.data(.setDateOfBirth(iso)))
            } else {
                draftDateOfBirth = nil
            }
        }
        if let draft = draftCycleLength {
            if draft != store.state.cycleSettings.cycleLength {
                store.send(.data(.setCycleLength(draft)))
            } else {
                draftCycleLength = nil
            }
        }
        if let draft = draftPeriodLength {
            if draft != store.state.cycleSettings.periodLength {
                store.send(.data(.setPeriodLength(draft)))
            } else {
                draftPeriodLength = nil
            }
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationView {
        ProfileView()
            .environmentObject(
                AppStore(
                    initialState: AppState(
                        authState: .authenticated(deviceId: "test-device-id"),
                        userProfile: UserDetails(
                            userId: "test-user-id",
                            name: "Анна",
                            email: "anna@example.com",
                            phoneNumber: nil,
                            settings: nil
                        )
                    ),
                    reducer: appReducer,
                    middlewares: []
                )
            )
    }
}

#Preview("Без имени и email") {
    NavigationView {
        ProfileView()
            .environmentObject(
                AppStore(
                    initialState: AppState(authState: .authenticated(deviceId: "test-device-id")),
                    reducer: appReducer,
                    middlewares: []
                )
            )
    }
}
