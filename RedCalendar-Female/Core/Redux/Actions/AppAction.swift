//
//  AppAction.swift
//  RedCalendar-Female
//
//  Created by Артём Болотов on 04.06.2025.
//

/// Grouped by domain rather than flat, and the grouping buys one thing: a middleware that owns a
/// domain can switch over that domain **exhaustively**.
///
/// Flat, every middleware ended in `default: break`, so a new case compiled everywhere and was
/// handled nowhere — the compiler had nothing to say about a `.markPeriodEnd` that no middleware
/// wrote to the database. Now `DatabaseMiddleware` switches `DataAction` with no `default`,
/// `AuthMiddleware` switches `AuthAction` with no `default`, and adding a case to either is a
/// build error in the file that would have had to handle it.
///
/// The outer switch still takes a `default`, and has to: every middleware sees every action.
/// What each one *owns* is the inner switch, and that is where the exhaustiveness is worth
/// having. A middleware that merely observes another domain — `PushNotificationsMiddleware`
/// watching for authentication, `FeedbackMiddleware` watching for almost everything — matches the
/// cases it cares about and takes a `default`, because a new auth action genuinely is none of its
/// business.
enum AppAction: Sendable {
    case auth(AuthAction)
    case emailBinding(EmailBindingAction)
    case devices(DevicesAction)
    case calendar(CalendarAction)
    case data(DataAction)
    case sync(SyncAction)
    case push(PushAction)
    case analytics(AnalyticsAction)
    case appearance(AppearanceAction)
    case appConfig(AppConfigAction)
    case consent(ConsentAction)

    /// Deliberately outside every group: it is dispatched when the app becomes active and asks
    /// whoever has unfinished work to try again. Two claimants now — the APNs token and a sync
    /// run — which is exactly why it belongs to neither `push` nor `sync`.
    case retryFailedTasks
}

enum AuthAction: Sendable {
    case check
    case set(AuthState)
    case logout
    /// The destructive-sheet confirmation in Settings (SYNC.md §17.8). `AuthMiddleware` calls
    /// `DELETE /auth/account` and, whatever it answers, ends exactly where `.logout` ends —
    /// same reasoning as D4 there: the person asked to leave, and leaving must happen whether or
    /// not the server was reachable. `DatabaseMiddleware` and the reducer therefore treat this
    /// case identically to `.logout` rather than getting a branch of their own.
    case deleteAccount
    /// Clears `AuthState.authenticated`'s `isFreshRegistration` once `CycleOnboardingView` is
    /// done. Deliberately not another `.set(.authenticated(...))`: that pattern is also what
    /// `SyncMiddleware` reads as "the user just signed in" (an undebounced sync run),
    /// `PushNotificationsMiddleware` as a fresh session (registering for remote notifications
    /// again), and `DatabaseMiddleware` as a reason to (re-)start its observations.
    /// Re-dispatching it here would fire all three for an event none of them mean.
    case completedRegistrationOnboarding
}

/// Binding an address to the account, and changing the one it has (SYNC.md §18), owned by
/// `EmailBindingMiddleware`.
///
/// Its own domain rather than more cases on `AuthAction`, though it does call `/auth/email`: none
/// of it is a session transition. Nothing here signs anybody in or out, `AuthMiddleware`'s
/// `.set` is already a two-hundred-line nested switch over states that do, and the two would have
/// had to share it for no reason beyond the URL prefix they happen to share.
enum EmailBindingAction: Sendable {
    /// The whole screen, driven the way `AuthAction.set` drives sign-in — the transient states
    /// (`.requesting`, `.confirming`) are what the middleware acts on. `nil` closes the screen.
    case set(EmailBindingState?)
}

/// The account's own sessions (SYNC.md §19), owned by `devicesMiddleware`.
///
/// Its own domain rather than more cases on `AuthAction`, though it is served by `/auth/devices`:
/// nothing here is a session transition for *this* phone. Revoking another device changes what
/// some other phone may do, and this one goes on exactly as it was — which is why the caller's
/// own row cannot be revoked at all (§19.3) and why `.logout` stays the only thing that ends this
/// session.
enum DevicesAction: Sendable {
    /// The screen appeared. The list is fetched every time rather than cached: it is server
    /// truth, and the interesting case — a session that is no longer there — is exactly the one
    /// a cache would hide.
    case load
    case setDevices([UserDevice])
    case loadFailed
    /// The screen went away. Drops the list with it.
    case close

    case revoke(deviceId: String)
    /// The session is gone from the server. Also the answer to a `404`: a device that is already
    /// not on the account is the outcome the person asked for, and reporting it as a failure
    /// would leave a row on screen that no longer exists anywhere.
    case revoked(deviceId: String)
    case revokeFailed(deviceId: String)
}

enum CalendarAction: Sendable {
    case updateToday
    case selectDay(Daystamp?)
    /// The viewport's centre, reported as the user scrolls, so the loaded range can follow it.
    case scrolledTo(center: Daystamp)
}

/// The day data: what the database says, and what the user asks it to become.
///
/// Both halves are one domain because `DatabaseMiddleware` owns both of them — the reads are the
/// observations it starts, the writes are the transactions it runs. Splitting them would give it
/// two exhaustive switches over halves that only make sense together.
enum DataAction: Sendable {
    // Database → store
    case setCycles([CycleRecord])
    case setUserTags([UserTagRecord])
    case setVisibleComments([Daystamp: String])
    case setVisibleDayTags([Daystamp: [String]])
    case setFlowLevels([Daystamp: Int])
    case setLoadedRange(ClosedRange<Daystamp>)
    /// The `user_profile` row, or `nil` while the table has none — and also while the row it has
    /// carries no `user_id`, which `UserDetails` requires (§5.1 step 7 is what fills it).
    case setUserProfile(UserDetails?)
    /// The cycle half of the same row, dispatched beside it and read from the record directly.
    ///
    /// Separate because identity and settings have separate owners (§4.4) and separate lifetimes:
    /// the row can carry a cycle length the user just chose while the server has not yet named an
    /// owner for it — a settings edit made before the first successful run creates exactly that
    /// row. Folded into `.setUserProfile`, that edit would come back as `nil` and the number would
    /// visibly snap back to the fallback on screen.
    case setCycleSettings(UserSettings.CycleSettings?)
    /// The notifications half of the same row, dispatched from the same observation and for the
    /// same reason the settings are: it is read off `UserProfileRecord`, which exists before the
    /// `user_id` that `UserDetails` requires does.
    ///
    /// It carries `NotificationPreference` rather than `UserSettings.NotificationSettings?`
    /// because the middleware is the only place that can tell "the table has no row" from "the
    /// row has no `notifications` key", and only the first of those may hold back the system
    /// permission alert. Flattened to an optional here, that distinction would be gone.
    case setNotificationPreference(NotificationPreference)

    // Day editing
    case markPeriodStart(Daystamp)
    case markPeriodEnd(Daystamp)
    case unmarkPeriodEnd(Daystamp)
    case setFlowLevel(Daystamp, Int?)
    case saveComment(Daystamp, String)
    case setDayTags(Daystamp, [String])
    /// `OvulationEditorView`'s write path: what the user says about the cycle owning `dayStamp` —
    /// not necessarily its actual ovulation day, see `CycleRecord.effectiveOvulationDay`. `nil`
    /// clears an explicit answer back to automatic prediction.
    case setOvulation(Daystamp, OvulationData?)

    // The cycle settings — the device's half of the profile (SYNC.md §4.4), and the first thing
    // in this app that produces a `changes.profile` at all.
    //
    // Two cases rather than one carrying the pair, because an edit writes the key it changed and
    // no other: the screen shows a fallback for a value the user has never chosen, and storing
    // that fallback would state a choice they did not make. Both carry a value already inside
    // `Constants.Cycle`'s bounds — the steppers cannot leave them — and the reducer clamps again
    // anyway, since the bound protects the prediction loop rather than the control.
    case setCycleLength(Int)
    case setPeriodLength(Int)

    /// The "auto-confirm previous cycle" switch in `ProfileView` (RedCalendar 2.0 had the same
    /// option): whether marking a new period start also confirms a previous one left open, using
    /// the forecasted period length. Same write path as the two above, one key of its own.
    case setAutoConfirmPreviousCycle(Bool)

    /// The notifications switch, in `SettingsView` and on the onboarding screen. Written as
    /// `settings.notifications.muted` — inverted, because that is the key RedCalendar 2.0 wrote
    /// and every imported profile already carries (SYNC.md §10.2) — and the inversion happens at
    /// the one boundary that touches the disk, `DatabaseMiddleware`, so that everything above it
    /// speaks in the direction the switch does.
    ///
    /// It writes the account's answer and nothing about this phone: a device whose system
    /// permission is denied does not mute the account on the other devices. Asking iOS is a
    /// consequence of this landing, not part of it — see `PushNotificationsMiddleware`.
    case setNotificationsEnabled(Bool)

    /// The other half of the device's write to the profile — `ProfileView`'s name field, applied
    /// with the same debounce as the two above (`Constants.Sheets.autosaveDebounceNanoseconds`).
    /// `nil` clears the name; the view sends it whenever the trimmed field comes back empty rather
    /// than treating an empty string as a value.
    case setName(String?)

    /// Optional date of birth (ISO `YYYY-MM-DD`). Same debounce as `setName`; `nil` clears it.
    /// The calendar never requires this — it only feeds `AgeAccessLevel` for future age-gated UI.
    case setDateOfBirth(String?)

    // The catalogue the day's tags are chosen from
    /// Carried whole rather than as a name and a category: the reducer puts this exact record
    /// into `userTags` on the way past and the middleware writes this exact record to the disk,
    /// so there is one of it. It also keeps the reducer a pure function of its inputs — a
    /// reducer that minted the tag's id itself would not be.
    case createUserTag(UserTagRecord)
    /// Same shape as `createUserTag`, for the same reason: the edit form already holds the
    /// record it is changing, so it hands over the whole updated one rather than an id plus the
    /// fields that moved.
    case updateUserTag(UserTagRecord)
    /// The record with `name` already `nil` — this table's soft delete (see `UserTagRecord`) —
    /// built by the caller exactly as `updateUserTag`'s is, so the reducer and the middleware
    /// both just write what they are handed.
    case deleteUserTag(UserTagRecord)
    /// Dispatched by `TagsSheetView` the moment a long press opens a tag into its edit form.
    /// Nothing about the tag changes — this exists only so `FeedbackMiddleware` has something to
    /// react to. A `.contextMenu` gives its own activation haptic for free; the direct transition
    /// that replaced it does not, and this is what puts an equivalent one back on the gesture.
    case beganEditingUserTag

    // Write outcome
    case writeFailed(DataWriteOperation)
    case dismissWriteFailure
}

/// The sync run (SYNC.md §5), owned by `SyncMiddleware`.
///
/// Four cases and not one more, because most of a run is not expressible as an action: the
/// pushing, the pulling and the applying all happen inside one method that has to be callable
/// from outside the store too (§8 — the background push handler needs a return value, and `send`
/// has none). What is here is the run's edges — asking for one, saying what it is doing, and the
/// two brackets `DatabaseMiddleware` needs.
enum SyncAction: Sendable {
    /// Ask for a run. Every trigger in §5.6 lands here; the reason decides only whether it is
    /// debounced, and shows up in the log.
    case requested(SyncReason)
    case setState(SyncState)
    /// A run starting from cursor 0 — first install, post-wipe, a grown `known_tables`, or
    /// `full_resync_required` (§5.5). `DatabaseMiddleware` pauses its observations between these
    /// two, because applying a whole history row by row otherwise redraws the calendar once per
    /// transaction.
    ///
    /// The pause holds across every `has_more` page of the run, and the closing bracket is sent
    /// on **every** exit including failure and cancellation. Observations that never came back up
    /// are a calendar that stops updating until the app is restarted.
    case beganFullResync
    case finishedFullResync
}

/// Why a run was asked for (§5.6). `.localEdit` is the only one that waits — every other trigger
/// is already a moment the user stopped, or an event that will not repeat.
enum SyncReason: String, Sendable {
    case authenticated
    case localEdit
    case appActive
    case appBackground
    case remoteNotification
    case retry
    /// A run asking again because the last one ended with the import still running (§10.4).
    case importPoll
    /// The address was just bound or changed on the server (§18). Not debounced: the person is
    /// looking at the screen that has to show the new address, and the only place it can come
    /// from is a pull — `writeProfile` moved `profile_revision`, and a device may never write
    /// the identity half of the profile itself (§4.4).
    case emailChanged
    /// Consent was just accepted (SYNC.md §21.5). Not debounced: `consent_required` only comes
    /// back down with a run, and until it does the request for consent is still on screen.
    case consentAccepted

    var isDebounced: Bool { self == .localEdit }
}

enum PushAction: Sendable {
    case setAPNSToken(APNSToken)
    /// Asks the middleware to go and read the real state from the system, like
    /// `AnalyticsAction.checkStatus` and `AppearanceAction.checkAccentTheme` — a pure trigger,
    /// carrying no value and reducing to nothing, so asking for a refresh never itself counts as
    /// a state change. `.setPermissionState` used to double as this trigger by taking `nil`, but
    /// writing `nil` into `AppState` overwrites a perfectly good known value with "unknown" for
    /// the moment between the request and the answer — two real, `@Published`-published state
    /// changes (known → nil → known) on every single return from the background, whether or not
    /// the answer actually changed. `SettingsView`'s `Form` has no `Equatable` firewall like the
    /// calendar's grid does, so both re-renders reached it and the table visibly jittered.
    case checkPermissionState
    case setPermissionState(PushPermissionState)
}

enum AnalyticsAction: Sendable {
    case checkStatus
    case setActivated(Bool)
}

enum AppearanceAction: Sendable {
    case checkAccentTheme
    case setAccentTheme(AccentTheme)
}

/// Public hosting config from `GET /config` (`tips_url` = tips site base), owned by
/// `appConfigMiddleware`.
///
/// Its own domain rather than a case on sync or auth: the endpoint needs no session, must not
/// wait on a sync run, and logout must not clear the last known Tips base.
enum AppConfigAction: Sendable {
    /// Copy the last stored tips base into `AppState` — disk only, no network.
    case loadCached
    /// Ask the network when the TTL has expired (or never succeeded). Fire-and-forget.
    case refreshIfNeeded
    /// A successful answer, already normalised and persisted.
    case updated(tipsBaseUrl: String)
}

/// Consent to the processing of personal data (SYNC.md §21), owned by `consentMiddleware`.
///
/// Its own domain rather than more cases on `AuthAction`: accepting a newer version is not a
/// session transition, and the version read before sign-in is read the same way whichever of the
/// three sign-ins it goes into.
enum ConsentAction: Sendable {
    /// `consent_required` from a sync response.
    case setRequired(Int?)

    case fetchCurrent
    case currentFetched(version: Int)
    case currentFetchFailed

    case accept(version: Int)
    /// The acceptance is on record. Also takes down the prompt for that version, without waiting
    /// for the run that will say the same.
    case accepted(version: Int, attempt: ConsentAttempt)
    case acceptRefused(ConsentRefusal, attempt: ConsentAttempt)
    case acceptFailed(attempt: ConsentAttempt)

    // The consent step before sign-in. Nothing is sent from here: the version travels in the
    // sign-in request itself (§21.4).
    /// The person agreed to `version` on the consent step.
    case agreeForSignIn(version: Int)
    /// A sign-in came back `CONSENT_OUTDATED`: show the step again with `version`, and send
    /// `retry` once it is agreed to.
    case signInConsentOutdated(version: Int, retry: AuthState)
    /// The version the step agreed to was refused as invalid. Dropped, so the step asks again and
    /// reads the current version afresh.
    case discardSignInConsent
}
