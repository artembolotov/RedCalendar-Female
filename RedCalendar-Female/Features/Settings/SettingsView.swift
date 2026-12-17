//
//  SettingsView.swift
//  RedCalendar-Female
//
//  Created by Артём Болотов on 08.07.2025.
//

import QuartzCore
import SwiftUI
import UIKit

/// Legal document from Settings. Presented as a nested sheet over Settings — same pattern
/// as `emailBindingSheet()`, which already works on iOS 15.
private enum SettingsDocument: String, Identifiable {
    case privacy
    case consent
    case terms

    var id: String { rawValue }

    var url: URL {
        switch self {
        case .privacy: return Constants.URLs.privacyPolicy
        case .consent: return Constants.URLs.consent
        case .terms: return Constants.URLs.terms
        }
    }

    /// Site `<title>` strings mirrored in Localizable — see `WebContent.*.Title`.
    var titleKey: String {
        switch self {
        case .privacy: return "WebContent.Privacy.Title"
        case .consent: return "WebContent.Consent.Title"
        case .terms: return "WebContent.Terms.Title"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

    @State private var versionTapCount = 0
    @State private var lastVersionTapTime: CFTimeInterval?

    /// The switch's own position while the write goes round, exactly as `ProfileView` holds its
    /// three: `nil` until it is touched, the store's answer until then. A `Toggle` bound straight
    /// to state would spring back under the finger and land again a GRDB round trip later.
    ///
    /// It masks a change made on another device for as long as this screen is open, which is the
    /// same trade the three editors on `ProfileView` make and the same reason: a value being
    /// edited here is the one the person is looking at.
    @State private var draftNotificationsEnabled: Bool?

    /// In-app legal document sheet (Privacy / Consent / Terms). Nested so Settings stays
    /// underneath when the document closes.
    @State private var presentedDocument: SettingsDocument?

    /// TwinKey-style support sheet: write mail or copy `support@calendar.red`.
    @State private var isReportProblemPresented = false

    private let devModeTapThreshold: CFTimeInterval = 0.5
    private let swatchSize: CGFloat = 22

    var body: some View {
        NavigationView {
            if let deviceId = store.state.deviceId {
                Form {
                    profileSection

                    notificationsSection

                    accentThemeSection

                    Section {
                        NavigationLink("Settings.Tags.Button") {
                            TagsListView()
                        }
                    }

                    Section {
                        NavigationLink("Settings.Devices.Button") {
                            DevicesView()
                        }
                    }

                    Section {
                        documentButton("Settings.Privacy.Button", document: .privacy)
                        documentButton("Settings.Consent.Button", document: .consent)
                        documentButton("Settings.Terms.Button", document: .terms)
                    } header: {
                        Text("Settings.Documents.Header")
                    }

                    Section {
                        versionRow

                        reportProblemButton

                        Link(destination: Constants.URLs.appStoreReview) {
                            HStack {
                                Text("Settings.RateApp.Button")
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.footnote.weight(.semibold))
                            }
                        }
                        .foregroundColor(store.state.accentTheme.accent)

                        Link(destination: Constants.URLs.website) {
                            HStack {
                                Text("Settings.Website.Button")
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.footnote.weight(.semibold))
                            }
                        }
                    } header: {
                        Text("Settings.App.Header")
                    }

                    if versionTapCount >= 8 {
                        DeveloperSectionView(
                            deviceId: deviceId,
                            userId: store.state.userProfile?.userId,
                            todayDayStamp: store.state.calendarState.todayDayStamp,
                            analyticsActivated: store.state.analyticsActivated,
                            pushRegistered: store.state.notifications.pushPermissionState == .authorized
                                && store.state.notifications.apnsToken != nil,
                            userName: store.state.userProfile?.name,
                            userEmail: store.state.userProfile?.email,
                            userPhoneNumber: store.state.userProfile?.phoneNumber
                        )
                    }

                    Section {
                        // The accent from the tint, not the system red a destructive button
                        // would take. Logout drops the session, not the local database, so the
                        // warning colour a truly destructive action gets — "Удалить аккаунт", one
                        // screen away on the profile row above — is not owed here.
                        // Sheet teardown on sign-out is `RootView`'s: `sessionEnding` →
                        // `dismissPresentedScreens` (iOS 15 keeps the presentation after
                        // `HomeView` is replaced).
                        Button("Settings.SignOut.Button") {
                            store.send(.auth(.logout))
                        }
                        .disabled(store.state.sessionEnding != nil)
                    }
                }
                .navigationTitle("Settings.Title")
                .navigationBarTitleDisplayMode(.inline)
                .closeButtonToolbar()
            }
        }
        .sheet(item: $presentedDocument) { document in
            WebContentSheet(url: document.url, titleKey: document.titleKey)
                .tint(store.state.accentTheme.accent)
        }
        .emailBindingSheet()
    }

    // MARK: - Private Views

    // One navigable row into everything that identifies the account or shapes what the calendar
    // predicts with — name, email, cycle length, period length, and the account's own destructive
    // action — first on the screen because it identifies whose settings these are before getting
    // to what they are. A static title-and-caption row, not the Apple-ID-style name-over-email
    // preview this used to be: once the destination held more than identity, a row that could
    // only preview two of its five fields stopped telling the truth about what tapping it opens.
    // `ProfileView` is where each of those fields actually lives; this row only names the
    // destination.
    private var profileSection: some View {
        Section {
            NavigationLink {
                ProfileView()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Settings.Profile.Title")
                        Text("Settings.Profile.Subtitle")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                    .padding(.vertical, 2)

                    // A missing email is not just an unfilled field today — phone sign-in is on
                    // its way out (see `ProfileView`'s footer) — so the row surfaces it before the
                    // person ever opens the screen, the same way `HomeView` surfaces a write
                    // failure rather than leaving it for the settings screen to explain quietly.
                    if store.state.userProfile?.email == nil {
                        Spacer()
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.red)
                            .accessibilityLabel("Settings.Profile.NoEmail.A11y")
                    }
                }
            }
        }
    }

    // Above the theme picker and below the profile row, because it is the other row on this
    // screen that changes what the *account* does rather than what this phone looks like.
    //
    // The switch is disabled — not hidden — when iOS has been told no. Hiding it would leave a
    // person who denied the alert once with no explanation at all for why nothing ever arrives,
    // and the answer is not in this app. It draws off in that state whatever the account's own
    // preference is, because off is what this phone will actually do.
    private var notificationsSection: some View {
        let isBlocked = store.state.notifications.isBlockedBySystem

        return Section {
            Toggle("Settings.Notifications.Title", isOn: notificationsBinding)
                .disabled(isBlocked)

            // There is nothing this app can do about a system-level refusal —
            // `requestAuthorization` on a denied app returns without showing anything — so the
            // only honest affordance is the way out to the Settings app. It says nothing about
            // the account's own preference, which this device has not touched.
            if isBlocked {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Settings.Notifications.Blocked.Footer")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Settings.Notifications.OpenSettings.Button") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                    .font(.footnote)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // Rows rather than a `Picker`: the thing being chosen is a colour, so each option has to
    // show its own colour at a size worth judging. A picker would collapse the three down to
    // their names.
    private var accentThemeSection: some View {
        Section("Settings.Appearance.Header") {
            ForEach(AccentTheme.allCases) { theme in
                let isSelected = store.state.accentTheme == theme

                Button {
                    store.send(.appearance(.setAccentTheme(theme)))
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: swatchSize, height: swatchSize)

                        Text(theme.title)
                            .foregroundColor(.primary)

                        Spacer()

                        // Always laid out, only faded: inserting and removing the glyph made the
                        // row taller the moment a theme was picked. Boxed to the swatch's size so
                        // it never drives the row height either — a checkmark's ascender is
                        // taller than the text line it sits next to.
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(theme.accent)
                            .frame(width: swatchSize, height: swatchSize)
                            .opacity(isSelected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var versionRow: some View {
        HStack {
            Text("Settings.Version.Title")
            Spacer()
            Text(Bundle.main.versionString)
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard versionTapCount < 8 else { return }
            let now = CACurrentMediaTime()
            if let last = lastVersionTapTime, now - last > devModeTapThreshold {
                versionTapCount = 1
            } else {
                versionTapCount += 1
            }
            lastVersionTapTime = now
        }
    }

    /// Document row. Opens `WebContentSheet` over Settings. Plain style keeps the accent
    /// title; Form would otherwise paint it as a primary/black control.
    private func documentButton(_ title: LocalizedStringKey, document: SettingsDocument) -> some View {
        Button {
            presentedDocument = document
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(store.state.accentTheme.accent)
    }

    /// Opens the TwinKey-style write-or-copy sheet for `support@calendar.red`.
    ///
    /// Intrinsic-sized `Button` (no full-width frame): VoiceOver gets a real control, and on
    /// iPad the dialog popover arrow points at the title — not at the empty half of a Form row.
    private var reportProblemButton: some View {
        Button {
            isReportProblemPresented = true
        } label: {
            Text("Settings.ReportProblem.Button")
        }
        .buttonStyle(.plain)
        .foregroundColor(store.state.accentTheme.accent)
        .confirmationDialog(
            String.localized(
                "Settings.ReportProblem.Dialog.Title",
                Constants.URLs.supportEmail
            ),
            isPresented: $isReportProblemPresented,
            titleVisibility: .visible
        ) {
            Button("Settings.ReportProblem.WriteEmail.Button") {
                UIApplication.shared.open(Constants.URLs.supportMail)
            }
            Button("Settings.ReportProblem.CopyAddress.Button") {
                UIPasteboard.general.string = Constants.URLs.supportEmail
            }
            Button("Common.Cancel", role: .cancel) {}
        }
    }

    // MARK: - Private Methods

    // The draft is ignored the moment the system says no: a switch left showing the position the
    // user chose a second ago — while the permission alert they were just shown was denied — would
    // be the one thing on screen still claiming notifications are coming.
    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: {
                guard !store.state.notifications.isBlockedBySystem else { return false }
                return draftNotificationsEnabled ?? store.state.notifications.isAllowedByPreference
            },
            set: { enabled in
                draftNotificationsEnabled = enabled
                // Undebounced, unlike the steppers: one flick is the whole intent, and there are
                // no intermediate values to coalesce. Asking iOS for permission is not done here
                // — the write comes back through the profile observation and
                // `PushNotificationsMiddleware` decides from it, which is what makes this screen
                // and the onboarding screen and another device all behave identically.
                store.send(.data(.setNotificationsEnabled(enabled)))
            }
        )
    }
}

private struct DeveloperSectionView: View {
    let deviceId: String
    let userId: String?
    let todayDayStamp: Daystamp
    let analyticsActivated: Bool
    let pushRegistered: Bool
    let userName: String?
    let userEmail: String?
    let userPhoneNumber: String?

    // The placeholder for a field the profile row simply has nothing in — a device never writes
    // `name`/`email`/`phone_number` itself (§4.4), so an unset one here means the server has
    // never sent a value, not that this screen failed to read it.
    //
    // `fileprivate`, not `private`: `Optional.orPlaceholder` below reads it from an extension on
    // a different type, and same-file `private` access only reaches extensions of the *same*
    // type, not another type's extension living in the same file.
    // `nonisolated`: a `View`'s stored statics infer `@MainActor` from the conformance, and
    // `Optional.orPlaceholder` is a nonisolated extension member.
    nonisolated fileprivate static let unsetPlaceholder = "—"

    // This whole section is developer-only diagnostics, never shown to a real user, and is
    // deliberately excluded from Localizable.xcstrings — `Text(verbatim:)` throughout, so it
    // stays English regardless of the device's language and StringCatalogTests never expects
    // an entry for it.
    var body: some View {
        Section {
            HStack {
                Text(verbatim: "Device ID")
                Spacer()
                Text(deviceId)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                copyButton(value: deviceId)
            }

            HStack {
                Text(verbatim: "User ID")
                Spacer()
                Text(userId.orPlaceholder)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                copyButton(value: userId)
            }

            HStack {
                Text(verbatim: "Today Daystamp")
                Spacer()
                Text(verbatim: "\(todayDayStamp.rawValue)")
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            HStack {
                Text(verbatim: "Name")
                Spacer()
                Text(userName.orPlaceholder)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            HStack {
                Text(verbatim: "Email")
                Spacer()
                Text(userEmail.orPlaceholder)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            HStack {
                Text(verbatim: "Phone")
                Spacer()
                Text(userPhoneNumber.orPlaceholder)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            HStack {
                Text(verbatim: "AppMetrica")
                Spacer()
                statusCircle(active: analyticsActivated)
            }

            HStack {
                Text(verbatim: "Push notifications")
                Spacer()
                statusCircle(active: pushRegistered)
            }
        } header: {
            Text(verbatim: "Developer")
        }
    }

    private func statusCircle(active: Bool) -> some View {
        Circle()
            .fill(active ? Color.green : Color.red)
            .frame(width: 10, height: 10)
    }

    private func copyButton(value: String?) -> some View {
        Button {
            guard let value else { return }
            UIPasteboard.general.string = value
        } label: {
            Image(systemName: "doc.on.doc")
                .foregroundColor(.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(value == nil)
    }
}

private extension Optional where Wrapped == String {
    // A field can also come back empty rather than absent — an empty string is not a value
    // either, so it gets the same dash a `nil` does.
    var orPlaceholder: String {
        guard let self, !self.isEmpty else { return DeveloperSectionView.unsetPlaceholder }
        return self
    }
}

#Preview {
    SettingsView()
        .environmentObject(
            AppStore(
                initialState: AppState(
                    authState: .authenticated(deviceId: "test-device-id"),
                    notifications: NotificationState(
                        apnsToken: APNSToken(value: "test-token", isSynced: true),
                        pushPermissionState: .authorized
                    ),
                    analyticsActivated: true,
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

#Preview("Уведомления запрещены в iOS") {
    SettingsView()
        .environmentObject(
            AppStore(
                initialState: AppState(
                    authState: .authenticated(deviceId: "test-device-id"),
                    notifications: NotificationState(
                        apnsToken: nil,
                        pushPermissionState: .denied,
                        preference: .enabled
                    ),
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

#Preview("Без имени и email (RedCalendar 2.0)") {
    SettingsView()
        .environmentObject(
            AppStore(
                initialState: AppState(
                    authState: .authenticated(deviceId: "test-device-id"),
                    notifications: NotificationState(
                        apnsToken: APNSToken(value: "test-token", isSynced: true),
                        pushPermissionState: .authorized
                    ),
                    analyticsActivated: true,
                    userProfile: UserDetails(
                        userId: "test-user-id",
                        name: nil,
                        email: nil,
                        phoneNumber: "+70000000000",
                        settings: nil
                    )
                ),
                reducer: appReducer,
                middlewares: []
            )
        )
}
