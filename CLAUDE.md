# RedCalendar Female — Claude Guidelines

iOS app for menstrual cycle tracking. SwiftUI + Redux architecture. **iOS 15.4+, Xcode 26.4+, Swift 5.9+.**

## Architecture

### Redux

The app uses a hand-rolled Redux implementation.

**Core types** (`Core/Redux/AppStore.swift`):
```swift
typealias Reducer = (AppState, AppAction) -> AppState
typealias Dispatch = @MainActor @Sendable (AppAction) -> Void
typealias Middleware = @MainActor @Sendable (AppState, AppAction, @escaping Dispatch) async -> Void
```

**Rules:**
- `AppStore` is `@MainActor final class`. Never subclass or bypass `@MainActor`.
- **The store is concrete, not generic, and that is load-bearing.** `Store<State, Action>` had one
  instantiation and cost an archive: `swift-frontend` recursed without bound in `EarlyPerfInliner`
  on the generic class's implicit `deinit`, under `-O` only, so debug builds stayed green while
  every TestFlight upload failed. That is the history behind the shape; it is not a standing
  instruction to archive, only the thing to remember if anyone ever wants the generic back.
- Reducers are pure functions — no side effects, no async work inside them.
- All async work and API calls belong in middleware.
- **A dispatch is two halves: the reducer runs synchronously, the effects are queued.** `send`
  reduces on the caller's turn, so state changes in the order actions were sent and has already
  changed when `send` returns. The action is then appended to one queue that a single task drains
  in order, so one action's middleware chain finishes before the next one's begins. Middleware is
  handed the state *its own* action produced, not whatever the state has become by the time the
  queue reaches it.
- **A slow middleware is not free.** A long `await` in one delays every action behind it. That is
  affordable only because the heavy middlewares return immediately and do their work in their
  own `Task`, dispatching the result when it lands. Anything that waits on the network, on the
  user, or on a system alert belongs in a `Task` — see the permission prompt in
  `PushNotificationsMiddleware`.
  Short bounded work (`DatabaseMiddleware`'s GRDB writes) may be awaited inline.
- **Middleware is `@MainActor`.** It used to be an unisolated `async` closure, which put every
  middleware body on the cooperative pool and meant anything UIKit-shaped had to hop back by hand.
  Nothing that should leave the main actor is affected by the isolation: every such call is
  already `async` on an unisolated protocol (`APIService`, `PushPermissionService`,
  `DatabaseService`'s CRUD), and a `nonisolated async` function runs on the generic executor
  whatever actor called it. The corollary for new code is that a *synchronous* service call from
  middleware now blocks the main thread — `KeychainService` does, deliberately and rarely; make
  anything heavier `async` first.
- **A middleware that keeps state between actions must still declare where that state lives.**
  The serial queue means two actions no longer run their middleware concurrently, but that is
  scheduling, not ownership. `DatabaseMiddleware` owns GRDB observation tokens whose `deinit`
  cancels the observation, and it stays `@MainActor` for that reason; before it was isolated, a
  fast calendar scroll had two `.calendarScrolledTo` actions overwriting the same
  `AnyDatabaseCancellable` at once, which over-released it and crashed the app later, inside
  `malloc`, with nothing of ours on the stack. New stateful middleware needs the same treatment —
  isolation, not a lock.
- **A middleware emits actions one way: `dispatch`.** It returns `Void`. There used to be a second
  path — returning `[Action]` — and the two were indistinguishable in effect, since both ended in
  the same queue; what the return path bought was 15 `return []` statements in bodies that emit
  nothing. `dispatch` works the same from the body and from inside an async `Task`.
- State is always mutated by returning a modified copy from the reducer — never mutate state directly.
- All app state lives in `AppState`. Do not store state in views or view models.
- `AppState` is `Equatable, Sendable`; the store skips the `@Published` write when the reducer
  returns an identical state, so no-op actions don't invalidate views. Keep new state types
  `Equatable`. **Every error in the state tree is a concrete type** (`AuthState.migrating` carries
  `MigrationError`, `EmailAuthState.entry` carries `AuthenticationError`) — that is what the
  `Sendable` conformance enforces, and it is what lets `==` be synthesized. An `any Error` payload
  would bring back both the hand-written comparisons and the hole they papered over.

- **Actions are grouped by domain, and the grouping is what makes the compiler useful.** `AppAction`
  has one case per domain — `.auth`, `.calendar`, `.data`, `.push`, `.analytics`, `.appearance`,
  plus the cross-cutting `.retryFailedTasks` — each wrapping an enum of its own. Flat, every
  middleware ended in `default: break`, so a new case compiled everywhere and was handled nowhere:
  nothing told you that a new day-editing action had no middleware writing it to the database. A
  middleware that **owns** a domain now switches its sub-enum with no `default` (`AuthMiddleware`
  over `AuthAction`, `DatabaseMiddleware` over `DataAction`, and so on), and adding a case is a
  build error in the file that would have had to handle it. `DatabaseMiddleware` spells out the
  cases it deliberately ignores rather than sweeping them into a `default` — that list is the
  decision, not noise. The *outer* switch still takes a `default` and has to: every middleware sees
  every action, and a middleware that merely observes another domain (`FeedbackMiddleware` watching
  for almost everything, `MigrationMiddleware` watching for one auth case) matches what it wants
  and ignores the rest.

**Adding a new action:** add a case to the domain enum it belongs to in `AppAction.swift` — a new
top-level case is a claim that it belongs to no domain, which `retryFailedTasks` is currently the
only thing that can say. Then handle it in `appReducer` and in the middleware that owns the domain;
the compiler will name that middleware for you.

**A write that does not reach the disk is reported to the user, not only to the log.**
`DatabaseMiddleware.write` dispatches `.data(.writeFailed(DataWriteOperation))` on a failed
transaction, the reducer parks it in `CalendarState.writeFailure`, and `HomeView` presents it. It
holds one failure and the last one wins: these are single-row local transactions on a file the app
owns, so a failure means the store itself is in trouble and the second failure is the first one
again. The alert is presented from *state* rather than from a one-shot trigger, and from `HomeView`
rather than from the sheet that caused it — a comment is saved as its sheet dismisses, so the
failure lands while a presentation is already in flight, and a flag that stays true until answered
is the only version of this that survives that.

**Adding a new middleware:** create `*Middleware.swift` in `Core/Redux/Middleware/`, register it in `combineAppMiddlewares()` in `Core/Redux/AppMiddleware.swift`.

### Dependency Injection

- `ServiceLocator.shared` is the DI container.
- All services are registered in `Configurator.setup()` as their **protocol type**, not the concrete type:
  ```swift
  let service: MyServiceProtocol = MyService()
  ServiceLocator.shared.addService(MyServiceProtocol.self, service: service)
  ```
  The metatype argument is explicit, not inferred from `service`'s declared type — Swift's rule
  for binding a generic parameter from an existential-typed argument is not stable across language
  modes (see the Swift 6 note under Environments below), so `addService` takes the type it keys on
  as an ordinary value argument instead of leaving it to inference.
- Inject services using `@Injected` inside middleware closures or class properties:
  ```swift
  @Injected var apiService: APIServiceProtocol
  ```
- Never call `ServiceLocator.shared.getService()` directly in views. Views read from the store only.
- **Registration is launch-only and resolution is per-read.** `Configurator.setup()` is the one
  place that writes to the container; `@Injected` stores nothing and looks the service up on every
  read. Both sides take the container's lock, so resolving from any thread is safe — and the lock
  stays whatever the callers do: it makes safety a property of the type rather than of the order
  the container happens to be called in. Registering a service anywhere other than `setup()` is
  not a shortcut to avoid — it works — but it does mean thinking about what is reading the
  container at that moment.
- **Nothing may resolve a service at construction time.** The store's default value expression —
  `combineAppMiddlewares()` — runs before `RedCalendarApp.init()`'s body, which is where
  `Configurator.setup()` is called. Every service is therefore resolved lazily, on first use, long
  after registration. An eagerly-injected stored property anywhere in that chain is a `fatalError`
  on launch.
- The container keys on the type passed as `addService`'s first argument, which is what the
  protocol-type rule above is really enforcing: pass `MyService.self` and every
  `@Injected var x: MyServiceProtocol` misses.

**Adding a new service:** create the protocol + implementation, register in `Configurator`, inject with `@Injected`.

### Project Structure

```
App/          — entry point, AppDelegate, Configurator
Core/
  Constants.swift
  DI/         — ServiceLocator, @Injected
  Models/     — Daystamp, Daystamp+GRDB, AuthenticationMethod, AuthenticationError,
                 APNSToken, UserDetails, ResolvedCycleSettings, CycleForecast,
                 DayDisplayState, AccentTheme, DataWriteOperation, UserProfileRecord,
                 NotificationPreference,
                 SyncPayload, SyncStorage, JSONValue, DirtyStamped, FlowLevelRecord,
                 CycleRecord, CycleRecord+Queries,
                 CommentRecord, UserTagRecord, DayTagsRecord, UserDevice,
                 ConsentRefusal, AccountDeletedRefusal
  Redux/
    Actions/  — AppAction, plus the per-domain AuthAction/CalendarAction/DataAction/
                 SyncAction/PushAction/AnalyticsAction/AppearanceAction/DevicesAction/
                 ConsentAction
                 it wraps
    Middleware/
      AuthMiddleware.swift
      DevicesMiddleware.swift
      ConsentMiddleware.swift
      MigrationMiddleware.swift
      DatabaseMiddleware.swift
      SyncMiddleware.swift
      PushNotificationsMiddleware.swift
      AnalyticsMiddleware.swift
      AppearanceMiddleware.swift
      FeedbackMiddleware.swift
      LoggerMiddleware.swift
    Reducers/ — AppReducer, DayDisplayStateComputer
    States/   — AppState, AuthState, CalendarState, SyncState,
                 EmailAuthState, PhoneAuthState, NotificationState, DevicesState,
                 ConsentState
    AppMiddleware.swift  — combineAppMiddlewares()
    AppStore.swift       — AppStore, plus the Reducer/Dispatch/Middleware typealiases
  Services/   — APIService, KeychainService, AnalyticsService,
                 PushPermissionService, TapticFeedbackService,
                 AppearanceService, DatabaseService (GRDB)
  Utils/      — Logger (AppLogger), DeviceModel
Common/
  Components/ — PrimaryButton, CloseButton, PhoneNumberKitField, FlowLayout, SupportEmailText,
                 DelayedProgressView
  Extensions/ — Bundle+AppInfo, String+Validation, View+AdaptiveShadow,
                 Color+AccentTheme, …
  Modifiers/  — FormFieldStyle
  Views/      — RootView, WaitingView, DeleteAccountSheet
Features/
  Auth/
    Views/
      WelcomeView, LoginView, SignInConsentView
      EmailAuth/ — EmailEntryView, CodeEntryView
      PhoneAuth/ — PhoneEntryView, FlashCallCodeEntryView
  Consent/    — ConsentFormView (shared by both consent screens), ConsentPromptView
  Home/
    Calendar/
      CalendarView
      Components/ — CalendarGridView, CalendarSelectionLayer, CalendarPalette,
                     CalendarHeaderView, CalendarTopChrome, InfiniteScrollContainer
      Models/     — CalendarModels, CalendarConstants, CalendarBandGeometry,
                     CalendarLayout, MonthCalculator, ScrollCommand, ViewportCalculator
    Components/   — FloatingAddButton, HomeMenuView, DayCardNavigationComponents
    HomeView, DayDetailsView, DayDetailsPagerView, FloatingButtonState,
    CommentSheetView, TagsSheetView, FlowLevelEditorView, OvulationEditorView
  Settings/   — SettingsView, DevicesView
  Statistics/ — StatisticsView
```

Feature folders own their own views and feature-specific models. Shared types go in `Core/Models/`.

## Key Patterns

### AppState

`AppState` has twelve top-level fields:

```swift
struct AppState {
    var authState: AuthState?          // nil until first auth check completes
    var calendarState: CalendarState   // always present, reset on logout
    var notifications: NotificationState
    var analyticsActivated: Bool
    var accentTheme: AccentTheme       // fallback until .checkAccentTheme lands
    var userProfile: UserDetails?      // the user_profile row's identity half
    var cycleSettings: ResolvedCycleSettings  // the same row's cycle half, resolved
    var syncState: SyncState           // what the sync indicator draws
    var emailBinding: EmailBindingState?      // the email binding/change screen, nil when closed
    var devices: DevicesState?                // the device list screen, nil when closed
    var consent: ConsentState                 // consent_required from the last sync, consent requests
    var sessionEnding: SessionEnding?         // a sign-out or deletion asked for and not yet over
}
```

Convenience computed properties (`isAuthenticated`, `deviceId`, `currentUser`) are defined in an extension. Use them when reading a single value:

```swift
if let deviceId = store.state.deviceId { … }
```

Use direct pattern-matching only when you need multiple associated values at once:

```swift
if case .authenticated(let deviceId, let userDetails) = state.authState { … }
```

### AuthState

`AuthState` is an enum stored in `AppState.authState` (optional — `nil` means the initial check hasn't run yet). Cases:

```swift
enum AuthState {
    case notAuthenticated
    case authenticated(deviceId: String, userDetails: UserDetails?)
    case migrating(userId: String, error: MigrationError? = nil)
    case authenticating(AuthenticationMethod)
}
```

`CalendarState` is a **top-level** field on `AppState` — not inside `AuthState`. Mutate it directly in the reducer:

```swift
case .setSelectedDayStamp(let dayStamp):
    state.calendarState.selectedDayStamp = dayStamp
```

### Daystamp

`Daystamp` is the canonical type for calendar dates — use it instead of `Date` or `Int` wherever a "day" is the concept. Reference date is **January 1, 2001** (same as `TimeIntervalSinceReferenceDate` epoch for days).

```swift
let today = Daystamp.today(calendar: .current)
let tomorrow = today + 1
let range = today...(today + 30)
let daysApart = tomorrow - today        // Int, not Daystamp
for day in range { … }                  // ranges are iterable
let date = today.toDate(calendar: .current)
```

Never compare calendar dates using `Date` directly — convert to `Daystamp` first.

`Daystamp` is `Strideable` (stride `Int`), **not** `AdditiveArithmetic`: `day + Int` and
`day - Int` give a `Daystamp`, `day - day` gives a day count, and adding two daystamps is
deliberately not expressible. It is also `DatabaseValueConvertible`
(`Core/Models/Daystamp+GRDB.swift`), so day columns stay INTEGER and GRDB range filters
(`range.contains(Columns.dayNumber)`) work directly on `ClosedRange<Daystamp>`. Every day-typed
field — `CycleRecord.startDay`, `OvulationData.day`, `CommentRecord.dayNumber`,
`DayTagsRecord.dayNumber` — and every `DatabaseServiceProtocol` day range is a `Daystamp`.
Reach for `.rawValue` only for display or dictionary keys, never to do day arithmetic.

### Cycle Domain Logic

All cycle queries live in `Core/Models/CycleRecord+Queries.swift` as an extension on `[CycleRecord]`:
`owningCycle(for:)`, `ongoingCycle(covering:)`, `completedCycle(covering:)`,
`recordedPeriodCycle(covering:)`, `canStartPeriod(at:today:)`, `canEndPeriod(at:today:)`,
`canSetFlowLevel(at:today:)`, `predictedCycleStart(for:cycleLength:)`, plus `periodCoverage(of:)`,
`flowLevel(on:)` / `setFlowLevel(_:on:)`, `lastFlowDay(notAfter:)` and
`predictedCycleStart(for:cycleLength:)` on `CycleRecord`.
**Never re-implement these searches inline** (in views, middleware, or reducers) — validation and
display must always agree.

**One scan per day:** a day's period data always lives on the cycle that owns the day — no earlier
cycle can reach past a later cycle's start — so `owningCycle(for:)` plus
`CycleRecord.periodCoverage(of:)` answers every coverage question. Build new coverage queries on
those two; do not add another full-array scan.

**No editing the future:** a period can be started, ended, or given a flow level only on a day that
has already come — `canStartPeriod`, `canEndPeriod` and `canSetFlowLevel` all reject `day > today`.
Actions that *clear* data (toggling a start off, `unmarkPeriodEnd`) stay allowed for future days so
records synced from another device can be undone.

**Period data belongs to the recorded cycle:** write a day's end day or flow level against
`recordedPeriodCycle(covering:)` (`CycleDayContext.recorded`), never `owningCycle(for:)` — the
owning cycle also matches days long after its period ended and days inside a merely predicted
cycle, so the write would land on whichever real cycle came last.

**An open period is never confirmed:** for a cycle with `periodLength == 0` only the start day
renders confirmed — every later day stays predicted, because nothing except `markPeriodEnd` ends a
period. Logged flow only *lengthens* the forecast: the drawn length is
`max(periodLength, lastFlowDay(notAfter:) - startDay + 1)`, so flow on day 6 stretches the
bar to six days while flow on day 3 leaves the five-day forecast alone. Never shorten an open
period to its flow data or mark those days confirmed — that reads as a period the user finished.

A **completed** period is the opposite: every one of its days up to and including today renders
confirmed. Only days genuinely in the future stay faded.

**Sorted invariant:** `CalendarState.cycles` is sorted by `startDay` ascending — the reducer sorts
once in `.setCycles`, and the queries are early-exiting backward scans that rely on that order.
Never store an unsorted cycle array in state.

When a view needs several lookups for one day, resolve them once per render with
`cycles.dayContext(for:)` (`CycleDayContext`) instead of calling the individual queries from
multiple computed properties.

**A recorded cycle is never predicted over.** Extrapolation from the default cycle length only
applies past the *last* recorded start: once the next cycle is marked, that cycle's real length is
the distance between the two starts, so `CycleDayContext.predictedCycleStart(cycleLength:)` returns
nil for its days and the day-details subtitle shows the plain actual day ("30 день цикла", never
"30 (2)"). `computeDayDisplayStates` follows the same rule by construction — it synthesizes
predicted cycles only after `lastStartDay` and clips every cycle's segment at the next start.

**Cycle settings are never read raw.** `UserSettings.CycleSettings` carries unvalidated optional
integers straight from the API — a zero cycle length there divides by zero in `predictedCycleStart`
and never terminates the prediction loop in `computeDayDisplayStates`. Every reader takes
`AppState.cycleSettings`, which is `ResolvedCycleSettings`
(`Core/Models/ResolvedCycleSettings.swift`): clamped into the `Constants.Cycle` bounds, with the
fallbacks filled (cycle length 28, period 5, luteal phase 14). Fertile-window width also lives in
`Constants.Cycle` — do not hardcode any of these numbers.

**The two numbers are measured back off the recorded cycles.** `CycleForecast`
(`Core/Models/CycleForecast.swift`) reads the sorted cycles and answers with the median of the last
`Constants.Cycle.forecastWindow` intervals between neighbouring starts, and the median of the last
`forecastWindow` *closed* periods — `nil` from either while there are fewer than
`forecastMinObservations` of them. `DatabaseMiddleware.refreshForecast` runs it on `.setCycles` and
stores the result through the same `updateCycleSettings` the settings screen writes with, so there
is still exactly one number per question: the calendar, `ProfileView` and the server's scheduler all
read the stored setting, and only that one line decides what it is. Nothing new is stored beside it,
and the server's contract does not change.

Five things hold it up:

- **A median, not an average, and that is the whole of the outlier handling.** The error this data
  actually contains is a month nobody recorded, which arrives as a single interval of roughly twice
  the length; an average of six would carry it for half a year and a median of six does not notice
  it. The plausibility range (`minCycleLength...maxCycleLength`, `minPeriodLength...maxPeriodLength`)
  is applied *before* the window, so an implausible interval — only reachable from a RedCalendar 2.0
  import, since `canStartPeriod` refuses one — does not consume one of the six slots. An open period
  (`periodLength == 0`) falls outside its range and is therefore never measured, which is the same
  rule as everywhere else: nothing but `markPeriodEnd` ends a period.
- **The forecast is derived on demand and stored nowhere of its own.** Two devices holding the same
  cycles compute the same answer, and a start deleted by mistake takes its effect on the forecast
  with it — neither is true of a value accumulated into the previous answer, which would also drift
  every time an observation re-fired.
- **It is recomputed on a change of cycles and on nothing else.** Recomputing on
  `.setCycleSettings` too would overwrite a number the user has just typed within milliseconds of
  their typing it. A delivery that is not a change is not evidence either: a `ValueObservation`
  hands over the whole table when it starts, so `DatabaseMiddleware` holds the cycles it last
  measured (`measuredCycles`) and the first delivery of a launch — or of a restart after a full
  resync — only sets it. Without that the forecast would replace a typed value at the next app
  launch rather than at the next recorded cycle, and would overwrite the setting a returning
  RedCalendar 2.0 account brought with it the moment its history finished importing.
- **`forecastMinObservations` is what protects a typed number.** Below it the forecast declines to
  answer and the stored value stands, so the answer given on `CycleOnboardingView` governs the first
  three recorded cycles. A user who already has a history sees a value they type replaced at their
  next recorded start; that is the accepted trade, and the footnote under both steppers in
  `ProfileView` is what keeps it from reading as an edit that failed to save.
- **A failed forecast write is logged, not shown.** It is the one exception to "a write that does not
  reach the disk is reported to the user" (below), because nobody asked for this write: the alert
  would tell someone who was marking a period that their cycle settings did not save, with nothing
  for them to retry. `updateCycleSettings` answers whether it changed anything so that a run that
  wrote nothing does not ask for a sync either.

**The profile row reaches the store as two actions, not one.** `.setUserProfile` carries the
identity half, `.setCycleSettings` the half the calendar draws with, and `DatabaseMiddleware`
dispatches both from the one observation. They are split because their owners are (§4.4) and
because their lifetimes are: `UserDetails` requires a `user_id`, which only the server writes, and
a settings edit made before the first successful sync run creates a row that has none. Folded
together, that edit would come straight back as `nil` and the number the user just chose would snap
to the fallback on screen. The settings are therefore read off `UserProfileRecord.settings`, never
off `UserDetails`.

**The settings screen is the first thing in this app that pushes a profile.** `SettingsView` edits
the cycle length and the period length, and the path it feeds — `.data(.setCycleLength/.setPeriodLength)`
→ `DatabaseMiddleware` → `DatabaseService.updateCycleSettings` → `user_profile.dirty_seq` →
`changes.profile` — was described and unused before it existed (SYNC.md §4.4, §15).

**The screen is a debounced editor, like the comment and tag sheets.** It holds its own draft
while the steppers are being tapped and dispatches once, after
`Constants.Sheets.autosaveDebounceNanoseconds` of quiet — plus on the close button (before the
dismissal, so the calendar underneath does not redraw a beat after the screen has gone) and on
`onDisappear`, for the swipe that never reaches the button. The intermediate values of a held
stepper are worth exactly what the intermediate values of a half-typed comment are worth, and
holding one from 28 to 90 is sixty-two taps — sixty-two GRDB writes, sixty-two stamped rows and
sixty-two sync triggers, for one intent. Because the draft lives in the view, nothing is reduced
ahead of the disk: `ResolvedCycleSettings` stays immutable, the reducer does not handle the two
edit actions at all, and a failed write has nothing to roll back.

Four rules hold the write path up, and each of them is a way to lose someone's data quietly:

- **The settings JSON is merged, never rebuilt.** `user_profile.settings_json` holds what the
  server sent, and the server replaces the column wholesale (`writeProfile` does
  `settings = $n::jsonb`). A local edit that re-encoded `UserSettings` would drop every key this
  build does not model — `predictions`, `notifications`, whatever comes next — and the first push
  would erase them on the server for every device. `JSONValue.setting(_:to:)` writes one path and
  leaves the rest alone.
- **An edit writes the key it changed and no other.** The screen shows a fallback for a value the
  user never chose; storing that fallback states a choice they did not make. Hence
  `CycleSettingsPatch`, and two actions rather than one carrying the pair.
- **`SyncProfilePush` omits a field it is not editing.** The server reads `changes.profile` by
  `hasOwnProperty`: `name: null` means *erase the name*, an absent `name` means *leave it alone*.
  Nothing edits the name, so nothing sends it — a device whose profile has not been pulled yet has
  no name to send, and sending its `nil` would delete the name given at registration everywhere.
  The type says this with a double optional (`String??`): `nil` is "not editing", `.some(nil)` is
  "erase".
- **A dirty profile holds back only the device's half of the row.** `applyPulled` applies
  `user_id`, `email` and `phone_number` whatever the flag says, because a device never writes them
  (§4.4's identity rule). Skipping the whole row while dirty — which is what every *table* does —
  would strand a device that edited its settings before the profile had ever been pulled: the
  cursor moves past that revision and `profile_revision > since` never matches again.

`updateCycleSettings` is also the only local writer that may **create** the `user_profile` row.
Nothing but a sync run has ever written it, so a user who is authenticated but has not yet had a
successful run has no row to edit; what it creates carries `sync_state`'s owner if there is one,
and no identity at all if there is not.

Four smaller consequences worth keeping:

- The clamp is a *presentation* decision until the user touches a stepper, and nothing may be
  written on appear. `settings` is checked for shape and not for contents (§4.5), so the column
  can hold any number a client ever wrote there; a value this build would clamp is still the value
  that person chose, and writing our version of it back is not ours to do. (Real profiles carry
  26–29 today — inside the bounds. The 19 in §4.5's table is an observed *interval between cycle
  starts*, which is a `CycleRecord` and not this setting.)
- `ResolvedCycleSettings` is constructed in one place only — the reducer, from what the profile
  observation delivered — and that is what makes clamping on the way in safe. A second
  construction path (an optimistic edit clamping a value the initialiser would clamp differently)
  is how the luteal phase, whose upper bound is a function of the cycle length, ends up
  disagreeing with the disk one round trip later.
- An edit that lands on the value already stored writes nothing. It is not free to write it
  anyway: the row is stamped dirty, a sync run is asked for, and a server revision is spent that
  every *other* device then pulls. Tapping + and back to − is enough to cause it.
- `JSONValue.jsonString` sorts its keys. A Swift dictionary iterates in a seed-randomised order,
  and `settings_json` is compared as a string by `UserProfileRecord.==` — which is the question
  `removeDuplicates()` asks of the profile observation.

**A brand-new email account is asked for these two numbers once, and nobody else is.**
`CycleOnboardingView` sits between a fresh email registration and `HomeView` — reached through
`AuthState.authenticated`'s `isFreshRegistration` flag, set by `AuthMiddleware` only from
`EmailAuthState.registering`, never from a returning login and never from phone. It reuses the
exact write path `SettingsView` does (`.data(.setCycleLength/.setPeriodLength)`), just once, on a
single "Продолжить" tap, with no debounce — there is nothing to coalesce when the whole screen is
one commit.

Phone sign-in never reaches it, because phone sign-in has no registration to begin with:
`checkPhone` answers `.phoneNotRegistered` for a number the server has never seen, since
RedCalendar 2.0 was phone-only. Every phone login is therefore an existing 2.0 account, and its
`settings` already crossed over verbatim in the Firebase import (§10.2 — `user.settings` →
`users_female.settings`, same shape) before this device ever pulled it; asking again would ask a
returning person to re-guess what they already told the old app.

This is the one place a write happens even when the person changes nothing. `SettingsView`'s "an
edit that lands on the stored value writes nothing" rule (above) protects an *existing* row from a
wasted revision — here there is no existing row for "unchanged" to mean anything against, and
tapping through with the defaults is the answer being asked for: it is what turns the silent 28/5
fallback into a value this person actually confirmed.

The flag lives only in this run's Redux state, not in the keychain or on the server. A force-quit
before the button is tapped lands on `HomeView` on the next cold launch — `.check` never sets
`isFreshRegistration` — showing the same fallback every build before this one already showed. That
gap is accepted, not fixed.

**Clearing the flag is its own action, not another `.set(.authenticated(...))`.** That pattern is
read by three other places as "the user just signed in": `SyncMiddleware` starts an undebounced
sync run on it, `PushNotificationsMiddleware` registers for remote notifications again, and
`DatabaseMiddleware` (re)starts its observations — guarded, but by a check its own comment already
flags as accidental ("nothing does today, but nothing enforces it").
`.auth(.completedRegistrationOnboarding)` reduces the flag off and triggers none of that.

**Two clips, and only one of them caps the bar.** In `computeDayDisplayStates` a period cut short by
the next cycle's start really does end there, so `SegmentPosition` is derived from that cut and the
last day caps with `.end` (or `.single`). `loadedRange` is a viewport, not a boundary: a period
running past it is clipped for drawing but keeps `.middle` at the edge, so the square end reads as
continuing offscreen. Never derive positions from the drawn range — that rounds off bars that merely
scrolled out of the loaded window. The fertile line obeys the same rule, with the cycle's own
segment as its real boundary: a cycle paints only the days it owns, so the window caps where the
cycle does — but a window running past `loadedRange` still keeps its square edge there.

**The fertile window is a line under the day, and it has a lane of its own.** It is a 2pt lilac
rule (`FertileWindow` → `CalendarGridView`'s Layer 1), drawn per day from `SegmentPosition` like
the period bar, so caps and row wraps follow identical rules — only genuine window caps round, a
run continuing onto the next calendar row is `.middle` there and stays flush. It keeps the
`RoundedCorners` per-corner shape where the bar has moved to a clipped `RoundedRectangle`: at a
1pt radius a continuous corner and a circular one are the same pixels, so the simpler construction
wins. Its radius is half its height, so the window's ends read as a capsule. The ovulation
day is a full-strength orange — a different hue, not a denser lilac. That distinction was once
carried by alpha alone, which worked while the window was a 26pt fill and stopped working the
moment it became a 2pt line: a step in density needs area to read, and a line has none.

**A prediction differs in form, not in density.** A predicted period is a *hollow* bar — a
`predictedBarStrokeWidth` outline in the accent red and nothing behind it — where a confirmed one
is solid; a predicted ovulation day is a dashed rule where a confirmed one is solid. The outline
needs no backing fill to group a run: it is drawn unbroken along the whole series and caps only at
its real ends, so the enclosure does the grouping. Never go
back to drawing either as an alpha of the confirmed colour: alpha over a background is a step in
lightness, and on a near-black background the only red dimmer than the confirmed red is a brown.
The outline carries the same meaning against white and against black. The day number follows the
bar — `Palette.predictedText` inside a hollow bar, white only inside a solid one; white on the old
faded fill was unreadable in the light theme.

**The bar's corners are `.continuous`, and that dictates how it is built.** A circular corner at
`periodBarCornerRadius` reads as a stamped rectangle; the continuous curve is what makes the bar
look drawn rather than cut. But continuous corners exist only on `RoundedRectangle`, which rounds
all four and has no per-corner API — so the bar cannot use `RoundedCorners`. Instead **both** the
solid and the hollow bar are drawn as one whole rounded rectangle, widened by
`periodBarCornerRadius * 2` on every side where the run continues and then clipped back to the
cell. The corners that must stay square land outside the clip, neighbouring days meet flush, and a
multi-day run has no internal seams. The overhang is sized off the radius, not the stroke width:
it has to clear the corner's full reach (~1.5x the radius), which also carries the predicted bar's
vertical stroke out of the clip. `strokeBorder` rather than `stroke` keeps that outline inside
`periodBarHeight`, where a plain `stroke` would straddle the edge and lose half its weight.

Do not raise the radius to half the height. At `periodBarHeight / 2` the bar becomes a pill and
starts competing with the day indicator's ⌀28 circle, which is the one shape in the cell that is
meant to read as round.

**Two reds would be one red too many.** The period bar, the today marker, the floating button and
the app tint are all `Color.accent` (the `AccentColor` asset). The calendar used to draw with the
system `Color.red` instead, and the two were visibly different next to each other.
`PredictedDayTextColor` is part of the same decision and moves with it: it is the day number inside
a hollow bar, so a hue that drifts from the accent puts the digit out of key with the outline it
sits in.

**The accent is chosen by the user, out of three.** `AccentTheme` (`Core/Models/AccentTheme.swift`)
has cases `coral`, `rose` and `berry`; each names two assets — the accent and the day number
inside a hollow bar — and the pair always moves together, because a predicted numeral off-hue from
the outline it sits in reads as a mistake. Coral keeps the unqualified asset names (`AccentColor`,
`PredictedDayTextColor`) since `AccentColor` is also the target's global accent and has to go on
carrying a real colour; the other two are suffixed. The choice lives in `AppState.accentTheme`,
is persisted to `UserDefaults` by `AppearanceService` through `AppearanceMiddleware`, and is
restored by `.checkAccentTheme` on launch — the store is constructed before any service is
reachable, so the initial value is always the fallback until that lands.

**An accent-derived colour is passed in, never read from the asset at the point of use.** There is
exactly one `.tint` in the app, on `RootView`, and everything merely tinted inherits it. Everything
that *fills* — the period bar, the today marker, the predicted outline, the floating button — takes
the colour as a parameter instead. Two consequences that are easy to get wrong: `CalendarGridView`
resolves the pair in its `init` rather than in a computed property (a named asset is a lookup, and
the grid touches it once per bar and once per numeral), and `theme` is part of its `Equatable`
conformance — leave it out and the grid keeps drawing the old accent until some unrelated input
changes. `HomeMenuView` takes the colour for the same reason it takes nothing else from the store:
it is toolbar content, where an `@EnvironmentObject` is not reliably reachable.

**UIKit gets the accent from the middleware, because SwiftUI's `.tint` does not reach it.** The
caret and selection handles in `PhoneNumberKitField`'s `UITextField` read `UIWindow.tintColor`, and
nothing about the modifier on `RootView` propagates into a `UIViewRepresentable`. So
`AppearanceMiddleware` writes the window tint on `.setAccentTheme` — the action that carries the
stored theme on launch and the chosen one afterwards, which is exactly when the answer changes.
This used to be one line in `AppDelegate` setting `UIWindow.appearance().tintColor` to the
`AccentColor` asset at launch, and it was wrong twice: it hardcoded coral whichever theme the user
had picked, before the stored one had even been read, and an appearance proxy is consulted when a
window is *created*, so choosing a different accent in settings could never change it. Both the
proxy and the live windows are written — the proxy for a window built later, the windows for the
one already on screen.

The auth screens follow the theme too. `PrimaryButton` takes a `Color` rather than an
`AccentTheme` — it lives in `Common` and has no business knowing what the app's themes are — and
each of the five auth views passes it from the store it already holds. The theme is a device
preference in `UserDefaults`, not user data, so it survives a logout: a returning user sees the
accent they picked on the welcome screen, before they have signed back in.

**Coral is the closest thing on screen to the ovulation orange.** `#D84831` / `#E46B58` sits at
~6°, off the 0–1° of the fire-engine red it replaced, and the dark variant drops from a fully
saturated 100% to 78% — that saturation was what made the old bar burn on the near-black page. The
cost of the warmth is hue clearance: the gap to `OvulationLineColor` is 29°, down from 36°, and it
is the tightest pairing in the palette. Rose (351°) and berry (345°) open it to 45° and 52°.
Anything new that wants a warm hue has to fit outside that pair, and moving either one toward the
other needs a check that the bar and the ovulation rule still read as different colours side by
side.

**White numerals on the bar are the ceiling on how bright any accent may go.** A day inside a solid
period renders `.white` in every theme, so an accent's luminance is squeezed from two sides:
contrast with that white text pulls it darker, separation from the near-black page pulls it
lighter. The trade is strict and hue-independent — at 5.0 against the dark page, 3.74 against white
is the most any hue can reach. Measured against white (light/dark) and against the page: coral
4.29/3.21 and 4.09/5.83, rose 4.84/3.55 and 4.61/5.27, berry 5.18/3.61 and 4.94/5.19. None of the
three clears the 4.5:1 that 16pt text formally wants on the dark side, and nothing vivid enough to
read as a period bar would. A fourth theme has to be placed on this same scale; do not brighten one
to make the bar pop without checking what it costs the numerals, and note that the honest fix for
the dark end is the numeral, not the red.

**The page background falls, and the indicator ring cannot follow it.** `LinearGradient.appBackground`
is a `AppBackgroundColor` → `AppBackgroundEdgeColor` vertical gradient that `HomeView` fills the
screen with, so the page does not read as a flat sheet. The ring around the today/selected circle is
what punches those circles out of a solid period bar, and it is drawn in the flat
`AppBackgroundColor` — it cannot sample the gradient under it. That only works because the two stops
are about four 8-bit levels apart: gradual across a whole screen, invisible across a 2pt ring.
Widening that gap puts a halo around every marked day at the bottom of the calendar; if the gradient
ever needs real range, the ring has to become a mask rather than a colour. The band's scrim makes
the same bet and would have to move with it.

It is a shared value because the calendar's top band draws it a second time. The band is opaque —
the page's own gradient at the page's own height, cropped to the band, with the blurred grid on top
— and that is what lets the sharp grid be drawn whole. It used to wear a gradient mask that was the
exact complement of the band's, so the two alphas summed to one; compositing an opaque band at alpha
`a` is the same crossfade (`a·blurred + (1-a)·sharp`) without a screen-sized offscreen pass on every
frame of a scroll. The band drawing the *actual* gradient rather than a flat stand-in is what keeps
it invisible over empty page, which is the whole reason it is not a `Material`. See
`CalendarView.blurredBandLayer`.

Three things are stacked below a cell's centre, in this order and no other: the day indicator
(⌀28, and ⌀28 + a 2pt outward ring when selected, so −15…+15), the fertile line (+18…+20) and the
dot row (+23…+29). The next week's own indicator starts at +39. The line sits *below* where the
period bar ends (±11) and *above* the dots on purpose — that is what keeps it clear of the period
bar entirely, so an overlapping cycle shows both, and what keeps a comment dot from crowding it.
The three gaps are 3pt each and there is nothing spare: move any one of the four constants in
`CalendarConstants` and the line lands under the selected day's circle or against the dots.

**The selection disc belongs to no day, which is what lets it move.** It is its own view
(`CalendarSelectionLayer`), stacked above the grid rather than drawn inside it, and a
numeral it covers is inverted *by the disc* — the row's numerals are drawn again in
`AppBackgroundColor` and revealed only through it — rather than by the cell's own state. That is
what makes a disc halfway between two days correct: cross-fading two cells' numerals instead would
wash both of them out at the midpoint, when the disc is over neither.

**Being a separate view is a performance decision as much as a visual one.** The disc lived inside
`CalendarGridView` first, which made `selectedDayStamp` one of the grid's inputs — so every day
tapped and every card swiped rebuilt several hundred day cells, in both copies of the grid, to move
one circle by a column. Split out, the grid does not know a selection exists and the two redraw on
entirely separate occasions. `CalendarView.gridLayer` stacks them so the pair still goes into both
copies with identical inputs. Never put `selectedDayStamp` back into the grid's inputs.

**The numerals do not travel; the hole does.** They are positioned in grid coordinates, in a strip
one disc tall, and the disc is the mask over it. Laying them out relative to the disc is smaller
code and was the first version of this, and it is wrong in motion: a view's content is built once
per body pass while only `.position` interpolates, so the disc carries the *destination's* digit for
the whole flight and leaves day 5 already showing a 6 — the number changing before the motion rather
than because of it. The strip's height is not incidental either. A mask is an offscreen pass over
the bounds it is given, and this one runs every frame of a flight; over the whole grid that is a
screen-sized buffer per frame to show a ⌀28 hole.

**It animates on one condition: that it can stay where it is on screen.** Within a row it can — the
calendar centres on the row, and the row has not changed — so the disc travels. A change of row is
the opposite case: the calendar flies to the new row, and whatever the disc does during that flight
is carried by a moving grid on top of its own motion. It reads as the disc falling into place rather
than being placed, in whichever direction the flight goes; a fade on the outgoing disc is worse
still, because the ghost rides the scroll. So a cross-row change is **instant** — no transition, and
no animated transaction for SwiftUI's default `.opacity` one to attach itself to.

That rule is carried by two pieces in `CalendarSelectionLayer`, and neither is optional. The animation
watches `marker.centerX` alone, so a move that changes the row cannot animate even when it changes
the column too; and the view's identity is the row, so such a move replaces it rather than reusing
it. Without the identity the disc flies the diagonal, without the narrow value it flies the
vertical. Do not widen the value to `selectedDayStamp` and do not wrap the disc in a container
`.animation` — either one hands the cross-row case an animated transaction again.

**Its short curve is tied to the day card's settle, by measurement.** A swipe across the card moves
both, so they have to land together: `SpringInterpolation` is normalized, so the card's
`settleDuration` of 0.55 at ζ=0.85 is a real decay of ~15.5 s⁻¹ and it arrives at ~0.25s (the rest
is the tail `CardPagingAnimator.onArrival` exists to ignore), against the disc's ~16.9 s⁻¹ and
~0.23s. Move one and check the other. What cannot be matched is the start — the card takes the
flick's velocity, the disc always leaves from rest. That is now a choice rather than a constraint:
the store reduces synchronously, so a `withAnimation` around a dispatch does reach the view, where
it used to be discarded with the deferred state change. Handing the gesture's velocity over would
mean choosing the animation at each call site, which is a change to how the disc moves and not a
number to tune here. Nothing in the app does it yet.

**Only a swipe slides the disc. A tap always places it, at any distance.**
`Animation.daySelection(travelDays:)` returns a curve for `travelDays == 1` and `nil` for
everything else — a jump across the week, and a first selection, which has nowhere to have come
from. ±1 is the only move a gesture makes, since the day card pages by exactly one day
(`DayDetailsPagerView.commit(shift:)`), so it is the only move where the disc follows something
the hand is already doing.

That leaves a tap on a *neighbouring* day, which is also one day and must not look like the swipe:
a disc sliding to a day the user already pointed at illustrates a journey nobody took. It is
suppressed by `CalendarView.selectionWasTapped`, set by `onDayTapped` and cleared by the
`onChange` that the selection triggers, so it describes exactly one change — the same one-pass
lifetime `previousSelection` has. It is folded into `selectionTravel`, which reports the distance
the disc *should* cover rather than the one it did: that keeps it out of `CalendarSelectionLayer`,
which already takes that single value and already exempts it from `==`. A separate input would
need the same exemption for the same reason, and is one more thing to get wrong.

Only the tap can be recognised, because only the tap happens in `CalendarView` — the card's paging
lives in `DayDetailsPagerView`, and `HomeView.setTodaySelected()` in a third place. Distinguishing
them at the action would mean giving `.setSelectedDayStamp` a provenance the reducer has no use
for. The consequence to know: the floating today button, pressed while the selection sits on
yesterday or tomorrow, still slides. It is a choice rather than a gesture and by this rule should
place, but it cannot say so from where it lives.

What the flight actually cost was the strobe. The disc is a mask, so every numeral it crosses
inverts to the page colour and back on the way past — a jump across the week flickered five digits
in sequence, and that, not the disc, was what was tiring. Speeding the sweep up only shortens each
flash; not crossing the intervening days removes them. A single step passes over nothing, which is
why it is the case that survives. The long throw once had a second, calmer curve of its own; it is
gone with the throws, having been tuned against a wobble a 50pt slide cannot produce. This is the
judgement `flightCapScreens` already makes about the calendar's own flight, and the one the row
identity already made about a change of row: motion that cannot be followed is not motion.

**A midnight rollover does not move the disc**, though it reads like a one-day step that should
slide. `.updateTodayDayStamp` writes `todayDayStamp` alone and never touches `selectedDayStamp`;
what moves is the today marker inside the grid, which is drawn per-cell and has no animation.

**The blurred copy draws the disc but does not animate it** (`animatesSelection`). A blur is
recomputed whenever what it covers changes, so a disc travelling inside `blurredBandLayer` costs a
gaussian per frame — the single cost the whole band is budgeted against — for a disc that is almost
never under the band and unreadable through it when it is. It is also the one input the two copies
are *meant* to disagree on, and that is safe only because it is constant per copy: each still
compares equal to its own previous self, which is all the identical-inputs rule protects.

`selectionTravel` is the one input deliberately **outside** the layer's `==`: it decides how a
change animates, never what is drawn, so the update that arrives once a selection has settled —
carrying nothing but the travel falling back to zero — must compare equal and skip the body. Include
it and every day chosen costs two rebuilds instead of one. `reduceMotion` is the opposite case and is
in the comparison; like the accent theme it is read in `CalendarView` and handed down, because a
body the layer decides to skip would never see an environment change of its own. Whether a day is
today needs no input of its own: it rides along inside `viewport`.

The disc is a ⌀28 view with `.position` applied from outside it, rather than a grid-sized layer
drawing a circle somewhere inside itself. That is what lets the inverted numerals be masked by the
disc itself, and it is why they are laid out relative to the disc's own centre rather than in grid
coordinates.

Nothing here reads the scroll. Every position in the grid and in the disc's layer is in content
space — the anchor moves the cull, not the coordinates — so a viewport re-anchor mid-glide cannot
break the interpolation, and a rebuild that simply dropped the disc's month removes it without a
transition rather than animating it away.

`CalendarState.dayDisplayStates` is **sparse**: it is recomputed by `computeDayDisplayStates`
(`Core/Redux/Reducers/DayDisplayStateComputer.swift`) in the reducer whenever cycle/tag/comment/range
state changes, and only days with content get an entry. A missing key means `DayDisplayState.empty` —
readers must treat absence as "nothing to show", never assume every day in `loadedRange` has an entry.

**The map is compared by its version, not by its contents.** `dayDisplayStatesVersion` is bumped by
the reducer, in the one place that writes the map and only when the recomputed map differs — so equal
versions mean an identical map, and `CalendarGridView.==` asks the integer instead of walking several
hundred keys twice on every frame of a scroll. Both are written together and nowhere else; write the
dictionary from anywhere else and the grid will keep drawing the old one. Most recomputes change
nothing drawable (a comment saved outside the loaded range, a tag renamed), which is why the compare
happens once in the reducer rather than in every reader.

`CalendarState.loadedRange` is centered on the viewport: `CalendarView` dispatches
`.calendarScrolledTo(center:)` as the user scrolls, and `DatabaseMiddleware` re-centers the range
(and its comment/tag observations) when the center gets close to an edge. Buffer and threshold live
in `Constants.Calendar` — do not hardcode them.

**The middleware decides against its own `observedRange`, not against the state it was handed.**
The state's `loadedRange` lags, and the serial effect queue did not fix that: `.setLoadedRange` is
a value `handle` *returns*, so it cannot reach the reducer while the burst of `.calendarScrolledTo`
that produced it is still queued ahead of it — and the calendar reports a new centre every
`centerReportStep` days, so a fling produces several. All of them carry the old range, and reading
the range from state made every one of them restart both observations — a burst
of GRDB starts per fling, which is what turned a latent data race into a reproducible crash.
`DatabaseMiddleware.observedRange` is written the moment the observations start, so the burst
collapses to one restart. It duplicates state deliberately; keep the two writes together. **The loaded range must stay wider than what the
calendar draws around the center** (a rendered viewport reaches about two months either way, per
`viewportBufferRatio`): a day scrolled into view before its range is loaded has no `DayDisplayState`,
so its bars, dots and comments visibly draw themselves in a moment later.

**Where the calendar sits is arithmetic, and it lives outside the view.** `CalendarLayout` takes the
screen height, the band's height and a week's height, and answers the six questions that used to be
computed properties scattered down `CalendarView`: what a week is sized against, where today rests,
how tall the day card may grow, how far the selected week shifts for an open card, what the scroll
offset should be, and which way the floating button points. The two positions that genuinely cost
something — `todayWeekCenterY` and `selectionOffset`, each a walk through the calculator's months —
stay as `@State`; everything derived from them is recomputed, because it is subtraction.

The day↔position conversions moved the other way, onto `MonthCalculator` itself (`weekCenterY(for:)`,
`originShift(from:)`, `monthCenterDaystamp(atContentY:)`), since every Y in this app is measured from
the top of the month holding *that calculator's* `currentDate`. Asking the calculator removes a
disagreement the old signatures allowed: `weekCenterY` took a calculator as an argument and read the
reference date off the view, and the two differ for exactly one pass — the midnight rollover that
replaces the calculator.

Neither type is a refactor for tidiness. These are the numbers that go subtly wrong (which height a
week is measured against, whether the band counts, what "today is off screen" means), and eight
lines of arithmetic in a row can be checked against the rules above in a way that the same eight
lines spread over eight hundred cannot.

**Scrolling must not rebuild day cells.** The grid (`CalendarGridView`) is `Equatable` and is drawn
for a fixed *anchor* offset; a scroll frame only slides that layer with `.offset`, and
`CalendarView.rebuildViewport` re-anchors it once the scroll has travelled
`CalendarConstants.viewportUpdateThreshold`. Everything the grid needs must therefore be a plain
value input — no store reads inside it — and the off-screen cull uses `anchorOffset`, never the live
scroll offset. The cull's buffer (`dayVisibilityBufferRatio`) is what covers the drift between two
anchors, so the two constants move together: it has to clear `viewportUpdateThreshold` plus one frame
of a fast fling, and it is a share of every cell drawn in both copies of the grid, so it is sized off
that arithmetic and not raised for comfort. `viewportBufferRatio` — the month walk that feeds the
cull — only has to stay wider than it. Month titles are culled on the same terms the days are. Per-day
calendar work (daystamp, day number) belongs in `MonthCalculator.getMonthCells(for:)`, which caches it
per month; never recompute it per frame.

**The scroll rail is measured once per calculator.** `getScrollLimits()` is the content-space position
of `minMonthOffset` and `maxMonthOffset`, so reaching it measures every month in between — two
`Calendar` calls each — and `scrollViewDidScroll` asks for it on every frame. It is cached on the
calculator and never dropped, because a calculator never outlives the answer: `MonthCalculator` is
immutable with respect to the locale and the first weekday, and `CalendarView.updateCalculatorIfNeeded()`
replaces the whole object — caches and all — when either moves. Nothing in the class invalidates in
place, and nothing should; that was tried and the mechanism was unreachable. The month range is what
keeps that one walk affordable: at the ±200 years it once was, the first frame of the first drag paid for
~9600 `Calendar` calls. Do not widen it without measuring, and do not reach past the cache.

**A flight is capped, because a flight is only a flight while someone can follow it.**
`spring(forDistance:)` gives every distance the same fixed duration, which is right for a screen or
two and absurd from the rail: sixty years in 0.75s is thirteen screens per frame — a strobe, and
also the whole of the stutter, since every reported frame re-anchors the viewport, rebuilds the grid
and pushes a scroll centre that re-centres the loaded range and restarts the database observations
with it. `InfiniteScrollContainer.launchOffset` closes everything past
`CalendarConstants.flightCapScreens` instantly first, on the side the calendar is coming from, and
animates only the rest. Two screens is chosen against the 1400pt threshold in `spring(forDistance:)`
— it is the first cap that lands on the harder-damped curve — so changing it silently changes how
the calendar settles. A day selection re-centring never reaches the cap, because only a day already
on screen can be tapped.

The cap only shrinks a second problem it does not fix on its own: the raw analytic solution is not
1 at `t = 1` for most `damping`/`initialVelocity` pairs — at ζ=0.95 it crosses its target at
`t = 0.904` and is still mid-overshoot when the window ends, off by 0.00705% of the distance. Before
the fix, `progress` snapped that residual to 1 instead of arriving there, so the cap could only
shrink the visible jump (19pt down to a tenth of a point on the rail), not remove it.
`SpringInterpolation.progress` now divides the raw solution by that same raw solution evaluated at
`t = 1` (`rawValue`), so the curve is rescaled to actually land on 1 at the boundary instead of
being cut off near it — the jump this section used to describe is gone by construction, not by
truncation.

**A flight is stopped in `dismantleUIView`, and it cannot be stopped in `deinit`.** A
`CADisplayLink` retains its target and the main run loop retains the link until `invalidate()`, so
an animating `Coordinator` is held by an object that outlives the app — its `deinit` is only ever
entered once the link is already gone, which makes stopping there a no-op in exactly the state it
was written for. That was never a crash, because `animatingScrollView` is weak and the tick after
SwiftUI drops the scroll view ends the animation itself; what it cost was up to 0.75s of frames
writing `contentOffset` on a detached scroll view, each reporting a scroll centre that reaches
`DatabaseMiddleware` and re-centres the loaded range for a calendar that no longer exists.
`Coordinator.cleanUp()` also clears `pendingReport`, which is the same effect one run loop turn
wide: the report is delivered whatever happens to the view in between, and the queued block reads
the value back so clearing it is enough. New teardown work belongs in `cleanUp()` for both reasons —
`deinit` cannot be relied on to run at teardown, and it may not run on the main thread, where an
`invalidate()` on a link added to `.main` wants to be.

### Ovulation Editing

RedCalendar 2.0 had the same screen (`OvulationEditorView`, pushed inside the day card — see
"Screens inside the day card" below), reached from the "Овуляция" row of `DayDetailsView`: **Автоматически** (clear an explicit answer), **Подтверждена** (the day the editor
opened on), **Указать день вручную** (a different day, from a bounded grid), **Нет**
(anovulatory — no ovulation this cycle at all). `CycleRecord.ovulation` is `OvulationData?`: `nil`
is unset and stays automatic; the type itself has two cases, `.confirmed(day:)` and `.anovulatory`
— there is no third, unconfirmed-day case, because nothing before this feature ever wrote one
(SYNC.md §10.3: an imported `ovulation` without `confirmed: true` was thrown away, not kept as a
frozen guess). "Подтверждена" and "Указать день вручную" write the identical shape,
`.confirmed(day:)` — the wire carries no memory of which button was tapped, only which day was
named.

**The row lives on one day, and that day is a fact about the cycle, not about the screen.**
`CycleRecord.effectiveOvulationDay(nextRealStart:cycleSettings:)` answers it: a confirmed day
always wins, and everything else — unset, or anovulatory — falls back to the exact prediction
`DayDisplayStateComputer` draws when it has nothing explicit to draw instead, so the row and the
calendar never point at different days before there is a real answer to point at.

**An anovulatory cycle loses the window, not the day.** There is no fertile window to draw around
an ovulation that did not happen, so `DayDisplayStateComputer` draws none of the surrounding
band — but the effective day itself still gets a single-day marker, as a predicted (never
confirmed) ovulation, the same dashed mark an unconfirmed automatic guess draws elsewhere. Erasing
it too would make "Нет" indistinguishable from a day with nothing said about it at all, and would
delete the one day that can still reopen the editor and undo "Нет" — `CycleDayContext.isOvulationDay`
and the row in `DayDetailsView` both key off `effectiveOvulationDay`, whatever `ovulation` says.
`canEditOvulation(today:cycleSettings:)` adds the one rule every other day-edit follows — no editing
the future.

**The manual pick offers a short list of days, not a date.** A `DatePicker` would let a
`Constants.Cycle.ovulationManualPickerRangeDays` bound exist only as an invisible wall somewhere
mid-scroll. `OvulationManualDayView` draws the explicit, already-bounded `[Daystamp]` as the weeks
they fall in instead, with the days around them that cannot be chosen dimmed, so it reads at a
glance as the handful of nearby days it actually is. It is not a wheel: a `UIPickerView` inside the
card scrolls on the same axis the window's dismiss pan answers. The list is bounded three ways at once: the range either side of the day the editor opened
on; not past `today`; and not past the *next* cycle's start, when one is recorded — without that
third clamp a manual pick near a cycle boundary could resolve, days later, to a day
`owningCycle(for:)` attributes to a different cycle than the one the editor was actually for.

**The luteal phase is measured, not typed, and measured differently from the other two.**
`CycleForecast.lutealPhaseLength` joins `cycleLength` and `periodLength` as a third number
`DatabaseMiddleware.refreshForecast` writes (see below for its own writer), from the same
`measuredCycles`-guarded call and the same `luteal_phase_length` JSON key `ResolvedCycleSettings`
already read. But it is not a median over `forecastWindow` observations: the luteal phase is close
to constant for a given woman, so one confirmed, *completed* cycle (a real next start on record,
so the distance is a fact) is already the answer, and averaging it against older, less certain
cycles would only dilute the most reliable measurement this app ever gets. `.anovulatory` and an
unconfirmed automatic guess are silent, the same way an open period is silent for `periodLength` —
and there is no screen where a person types this number directly, the way `ProfileView`'s steppers
let them type the other two.

**A single confirmation is still filtered for plausibility, the same way a window of them is.**
`median(of:within:)` drops an interval outside `minCycleLength...maxCycleLength` before it ever
reaches the window; `lastConfirmedLutealPhase` does the equivalent for its one distance, against
`Constants.Cycle.minLutealPhaseLength...maxLutealPhaseLength` (8–20 days) — without it, the wrong
day confirmed once, or a next start recorded weeks late, would become a "constant" every future
prediction leans on, with no window to average it back down. Dropping it does not forfeit the
observation the way a filtered-out median candidate does, though: the scan keeps walking backward
for an older, plausible confirmation instead of giving up and answering `nil`.

The same bound is enforced again on the way out, in `ResolvedCycleSettings.init`, intersected with
the existing `cycleLength - 1` ceiling ("leaves at least one day of follicular phase") rather than
replacing it — `min(cycleLength - 1, maxLutealPhaseLength)` for the upper bound,
`min(minLutealPhaseLength, that)` for the lower, so the range is never invalid however small
`cycleLength` gets. This is what `lastConfirmedLutealPhase` cannot be, by itself: a measurement
written by *this* build's own writer, but the column is checked for shape and not for contents
(§4.5), so a number from the server, or from an old RedCalendar 2.0 import whose `settings` never
passed through this filter, is drawn from exactly as any other out-of-range `cycleLength` or
`periodLength` already is — clamped for the calendar's own math, never rewritten back to the row.

**Un-confirming is not silent — it clears, not just stops updating.** `cycleLength` and
`periodLength` are handed to `CycleSettingsPatch` as plain `Int?`: `nil` means "not enough cycles
*this run* to say anything", and the stored value — someone's own typed number included — is left
exactly as it was. `lutealPhaseLength` cannot mean that, because nothing ever types it: if the scan
across the whole history finds no confirmed, completed cycle any more — the one that measured it
was just reverted to "Автоматически", say — a stale number pretending to still be a measurement is
strictly worse than no number at all, since every future automatic prediction would keep leaning on
someone's retracted answer.

So it is not a fourth field on `CycleSettingsPatch` at all — folding it in would force that type's
`nil` to mean two different things depending on which field it was attached to. But it is also not
a second writer, called separately from `updateCycleSettings`: that was tried and reverted. Two
calls are two chances to fail independently — a database error on the `cycleLength`/`periodLength`
half left the `lutealPhaseLength` half, unconditional since a fresh whole-history `nil` still has
to clear a stale measurement, running anyway against a row that first call would have created. On
an account with nothing stored yet, that stray second call still created an empty `user_profile`
row and asked for a sync, for a failure that had nothing to do with luteal phase — exactly the
thing the combined guard below exists to prevent, reopened by having two writers instead of one.

`DatabaseServiceProtocol.updateForecast(cycleLength:periodLength:lutealPhaseLength:)` is the one
call `refreshForecast` actually makes, with the forecast's fresh, whole-history answer for all
three: it either writes everything this run has evidence for, in one transaction, or — on failure —
writes nothing at all, the same guarantee a single `updateCycleSettings` call always had.
`cycleLength`/`periodLength` merge exactly as `updateCycleSettings` merges them, `nil` left
untouched; `lutealPhaseLength` has no "don't touch" side at all, since nothing else ever writes it
— a value sets `cycle.luteal_phase_length` as usual, `nil` calls `JSONValue.removingSetting(_:)`
and deletes the key outright. Deletes, not overwrites-with-`null` — the row ends up in exactly the
shape it would be in if ovulation had never been confirmed at all, rather than carrying an explicit
"measured: nothing" forever. `ResolvedCycleSettings` cannot tell an absent key from a `null` one
anyway (both decode to `nil`), so the two would have behaved identically on read — the deletion is
for the person who goes looking at the stored data, not for the calendar's own math. The
duplication of `cycleLength`/`periodLength`'s merge logic against `updateCycleSettings` is the
price of the three ever being one write; it is worth paying exactly once, here, since nothing else
needs that combination.

The combined `cycleLength != nil || periodLength != nil || lutealPhaseLength != nil` guard is what
stops a fresh account from getting a `user_profile` row created for genuinely nothing (see
`updateCycleSettings`'s own doc comment on why that matters) — unchanged by any of this, since it
was never about how many calls followed it, only about whether there was anything to say at all.

**Three of the four options commit on the tap that chose them.** There is nothing to confirm about
"automatically", "this day", or "no ovulation this cycle" — the same reasoning that makes the
period buttons and the flow levels commit immediately rather than wait for a "Готово". Only
"Указать день вручную" needs a second action, because a day has to be chosen first; it pushes the
grid, where the tap on a day is that action, and going back from the grid writes nothing.

### Screens inside the day card

The flow level (`FlowLevelEditorView`) and the ovulation status (`OvulationEditorView`, with
`OvulationManualDayView` one level further) are pushed inside the card rather than presented as
sheets or menus. It is a navigation stack of our own, not `NavigationView`: on iOS 15.4 a
`UINavigationController` in the card takes every point of height it is offered, its content's
preferences do not reach the pager, and its edge swipe fights the window pan. The route stack
(`DayCardRoute`) lives in `DayDetailsPagerView`, because the pager holds the pan that drives the
swipe back; the card only writes `path` and draws `pushedPath`.

- **A pushed screen grows the card, never shrinks it.** Every pushed screen is drawn in the root's
  own box; one that fits leaves the height alone, so the calendar underneath has nothing to
  re-centre on. One taller than the root (the manual-day grid) reports its own height through
  `DayCardPushedNaturalHeightKey`, padded by the home indicator's inset, and the pager records it
  in `pushedLevels`, one entry per pushed depth, up to `maxHeight`. `levelHeight` is left untouched
  for the whole of a navigation, so the root's own level is still there to come back to and nothing
  has to be saved before a push.

  **The growth is interpolated, not animated.** `drawnLevelHeight` is the level under the running
  transition and the level above it mixed by `navigationProgress` — the same number the slide
  itself is drawn from — so the box grows with the screen coming in and shrinks under the finger on
  a swipe back, including one turned round halfway. A spring of its own can only start when the
  transition starts and land when its own curve says; it cannot be reversed mid-way by a drag that
  changed its mind. The calendar cannot follow frame by frame — each height it is handed is one
  re-centring flight there — so `publishDestinationLevel` gives it the height the transition is
  *heading* for the moment that is decided (the push, the commit of a pop, the spring back from a
  cancelled one), and a held drag publishes nothing. Landing back on the root is the one case with
  anything left to apply: the root kept measuring itself while it was covered, and that measurement
  is applied once the pop has landed.
- **A horizontal drag over a pushed screen goes back, anywhere on the card**, as the content swipe
  back does since iOS 26; paging between days is off until the stack is empty. Going back from two
  levels deep (a day picked on the grid) slides only the top screen out, as
  `popToRootViewController` does.
- **The close button is one overlay above every layer**, so a transition never carries it. Content
  sliding under it dissolves into a feathered disc of the card's colour; at rest nothing is under it.
- **A pushed screen reads its state from the store, not from `onAppear`.** A layer entering from past
  the card's edge only gets `onAppear` well into the slide, and a checkmark seeded there arrives late.
- **`WindowGestureHandler` cancels touches once the pan is recognized.** A row that moves with the
  finger lifts the touch inside the button it began on; with `cancelsTouchesInView = false` a swipe
  back that started on "Подтверждена" wrote that answer.
- **A single-line value row has one padding everywhere**, `DayDetailsMetrics.valueRowVerticalPadding`:
  the card's "Обильность" and "Овуляция" and the options they push, so opening a row does not change how
  dense a row is. The value beside a disclosure chevron is `.secondary`, and the chevron
  (`DisclosureIndicator`) matches the system's pixel for pixel — `.body`, semibold, `.imageScale(.small)`;
  `.footnote` was a stroke thinner. It marks rows that push, never rows that present a sheet.

### Notifications

**Two independent answers, and neither may be written from the other.** Whether a notification
arrives depends on what the *account* asked for — `settings.notifications.muted` on the profile
row, which reaches every device through the sync pull — and on what *this phone's* iOS says, which
is `UNUserNotificationCenter`'s to change and never ours. `NotificationState` holds both
(`preference`, `pushPermissionState`) and the derived readings every screen uses
(`isEnabledOnThisDevice`, `isBlockedBySystem`, `shouldRequestSystemPermission`). A device that has
been denied at the system level therefore leaves the account's own preference exactly as it is:
the person's other phone is still entitled to the notifications they asked for. The switch on such
a device draws off and disabled — off is what this phone will actually do — with the explanation
and the way out to the Settings app under it.

**The key on the wire is `muted`, not "enabled".** That is what RedCalendar 2.0 wrote and what the
Firebase import carried over verbatim (SYNC.md §10.2), so a second key for the same question would
leave two answers on one account with nothing to say which is current. The inversion happens at
exactly one boundary — `DatabaseMiddleware`'s `.setNotificationsEnabled` calling
`updateNotificationsMuted(!enabled)` — so that everything above it speaks in the direction the
switch does. The write itself is `updateCycleSettings`'s path with a different leaf: the same
merge into `settings_json`, the same `dirty_seq`, the same `changes.profile`, and the same
`mergeIntoSettings` transaction (never rebuilt from `UserSettings` — §15's rule about keys this
build does not model applies here too).

**"Not read yet" and "says nothing" are different answers, and that is why `NotificationPreference`
has three cases rather than being a `Bool?`.** Both look like an absent `muted`. A profile that
has not been pulled belongs to a returning user who may have muted notifications on another
device; a profile with no `notifications` key is every account imported from 2.0, where silence
has always meant on. Only `DatabaseMiddleware`'s profile observation can still tell them apart —
it has the record, and the absence of one — so it resolves the preference there rather than
passing an optional down.

**The system permission is asked for by state, not at sign-in.** The condition is
`preference == .enabled && pushPermissionState == .notAsked`, and
`PushNotificationsMiddleware.requestSystemPermissionIfNeeded` re-checks it whenever either half
changes — that is, on `.data(.setNotificationPreference)` and on `.push(.setPermissionState)`.
Every flow falls out of that one rule and no screen calls the permission service itself: the
switch in Settings, the switch on `CycleOnboardingView`, a preference enabled on another phone
(the pull satisfies it), and a build that has simply never asked (the first profile read satisfies
it). It used to live in `AuthMiddleware` on `.authenticated`, which asked everybody at the one
moment the app knows least — before the returning user's profile has been pulled — and never
asked again, so a switch flicked a week later could not reach iOS at all.

Three things hold that rule up:

- **Nothing is asked while the app is in the background.** A silent push can wake it, and a sync
  run in that wake pulls the very profile that satisfies the condition — spending an alert that
  iOS only allows once per install on nobody. `RedCalendarApp` dispatches `.checkPermissionState`
  on every `.active`, and that is what brings the request back when there is someone to answer.
- **Nothing is asked while `CycleOnboardingView` is up.** Signing in starts an undebounced sync
  run, that run pulls the profile the server wrote at registration, and the pull satisfies the
  condition — on top of the very screen asking this person about notifications, before they have
  touched the switch. `isFreshRegistration` is the third thing the guard waits for. Nothing
  re-checks on `.completedRegistrationOnboarding` either: that action is sent immediately after
  onboarding's own write, which has not come back through the observation yet, so the preference
  in state at that instant is the *pulled* one and someone who had just switched notifications off
  would be asked anyway. The write's own observation is the only signal carrying their answer —
  which is why the switch is written **before** the two cycle numbers. All three writes come back
  as separate profile observations, the flag is already off when the first one lands, and a
  delivery carrying the cycle numbers and no `notifications` key resolves to `.enabled` by the
  silence-means-on rule. Verified on device 2026-09-02: in the old order the request fired off the
  cycle-length delivery, two deliveries before the switch's own.
- **A request is made at most once per process** (`hasRequestedPermissionThisSession`). The
  request ends by dispatching `.checkPermissionState`, which comes back as the trigger that asks
  again; a `requestAuthorization` that failed without the user answering anything leaves the state
  at `.notAsked`, and the two would otherwise chase each other for as long as the app is open.
- **Registering for remote notifications is not conditional on any of it.** The APNs token carries
  the silent sync push (SYNC.md §7, §8), which a muted account still wants, so
  `registerForRemoteNotifications` happens on every sign-in whatever the switch says.

**The switch holds its own position while the write goes round**, like every other editor in
Settings (see the debounce note above) — a `Toggle` bound straight to store state springs back
under the finger and lands again a GRDB round trip later. It is undebounced, though: one flick is
the whole intent and there are no intermediate values to coalesce. The onboarding screen shows and
writes its switch whatever iOS has already been told on this phone: the answer belongs to the
account, and only Settings — where somebody wondering why nothing arrives will actually go — needs
to explain a device-level refusal.

### Localization

Every user-facing string lives in `RedCalendar-Female/Localizable.xcstrings`, keyed by a name
rather than by its own text, with `en` and `ru` both complete. The source language is `en`.

**`Scope.Path.Role`, PascalCase in every segment, two to four of them.** The scope names the
screen or the feature — not the view file, so renaming a view does not invalidate its keys
(`NewTagSheetView` is `TagEditor`, `TagsSheetView` is `TagPicker`). The last segment says what the
string is, from a closed list: `Title`, `Heading`, `Subtitle`, `Header`, `Footer`, `Placeholder`,
`Button`, `Message`, `Hint`, `Empty`, `A11y`. `Title` is the screen's own name — what the
navigation bar shows — and `Heading` the headline inside the content; `EmailEntry` has both, and
without the distinction one of them is misnamed. Wanting a fifth segment means wanting a new scope.

Two places the role suffix is not there, and both are the rule rather than an escape from it.
`Common.*` is depth 2 and roleless — the whole scope is one role. And where a scope enumerates
variants (`Welcome.Slide.*`, `SignIn.Waiting.*`, `AuthError.*`, `WriteError.*`) the leaf names the
variant and the segment before it carries the role, rather than every key growing a fourth segment
that says the same word four times.

**`Common` is the only shared scope, and it holds words whose translation does not depend on the
screen they are on** — `Cancel`, `Close`, `Confirm`, `Delete`, `Done`, `GotIt`, `Retry`, `Search`.
Everything else keeps its own key even when the Russian is identical today: two screens showing
the same word is usually a coincidence, and a shared key is what stops them from ever diverging.
The exception is one feature spread over two screens — `TagEditor.Delete.*` is used by both the
editor sheet and the swipe in the settings list, because it is the same dialog and two keys would
let it drift into two wordings.

**An error type's keys are its name and its cases'**: `AuthenticationError.phoneNotRegistered` is
`AuthError.PhoneNotRegistered`. Nothing to invent, and a case added without a string is visible in
the same glance as the switch. `WriteError` is the one scope named after what the strings are
rather than after the type they hang off — `DataWriteOperation` names an operation, its
`failureMessage` names a failure, and `logLabel` beside it keeps the operation's own name for the
log.

**A text-shaped parameter is `LocalizedStringKey`, never `String`.** A literal that never reaches
a `LocalizedStringKey` is the one shape Xcode cannot see at all: it is not extracted, never reaches
the catalog, and nothing marks it as untranslated. Roughly a hundred strings were invisible that
way — through `String` parameters (`PrimaryButton`, `WaitingView`, `ConfirmButton`,
`sectionHeader(_:)`, `onboardingRow(title:)`) and through `String`-returning properties (the
onboarding slides, `DayDetailsView`'s relative day names and flow levels, every
`errorDescription`). Where a `String` genuinely is the answer — a `UITextField.placeholder`, a
`LocalizedError` — it is `String(localized:)`, not a literal.

**A parameterised string is looked up bare and formatted after**, through
`String.localized(_:_:)` (`Common/Extensions/String+Localized.swift`). `Text("Some.Key \(value)")`
does not do this: SwiftUI folds the interpolation into the key, so the catalog is asked for
`Some.Key %@`. That works, but it is not a name — it changes shape when the sentence does, and the
same string used with and without an argument becomes two entries. Formatting after also puts the
specifier inside the translation, where it can be moved: use positional specifiers
(`%1$lld (%2$lld)`, as `DayDetails.CycleDay.Predicted.Subtitle` does) whenever two arguments could
sensibly swap order.

**Plural rules belong to the catalog's variations, never to Swift.** `Int.localizedDays` reads
`Common.Days` through `localizedStringWithFormat`, so the count reaches the lookup and picks the
variant. It replaced an `Int.russianDays` that spelled out Russia's one/few/many in a `switch` —
which can only ever be right about one language, and «5 days» would have been its first casualty.

**A `Text` that is formatting rather than text takes `Text(verbatim:)`.** `Text("\(number)")` and
`Text("  ")` are extracted like anything else and land in the catalog as `%lld` and two spaces.

**Two things are deliberately not localized here.** Server-sent messages arrive already localized
via `X-App-Language` (see API Service below) — pass them through, do not re-key them. And preview
fixtures stay Russian: sample names, tag names, `#Preview` display titles. None of it ships.

**The 34 push keys are frozen.** `PeriodStart.*`, `PeriodEnd.*` and `Ovulation.*` are named by the
server in the payload's `loc-key`, resolved by iOS against the bundle, and every build already in
the wild expects them. They predate the scheme and cannot be renamed from here.

**An abstract key has no fallback.** `Text("Settings.Title")` with nothing behind it draws
`Settings.Title` on the screen — no crash, no warning, and none of the readable degradation
Russian-text-as-key gave for free. `StringCatalogTests` is what replaces that: it reads the catalog
out of the source tree and asserts every key follows the scheme, carries a string in both
languages, and is not Russian text again.

**Write the catalog back in Xcode's own format** if a script ever touches it: keys ordered by an
`en`-locale `compare(options: [.caseInsensitive, .numeric, .diacriticInsensitive,
.widthInsensitive])`, `"key" : value` with spaces around the colon, empty objects spelled over
three lines. A plain JSON round-trip is reformatted wholesale by Xcode's next save, and every real
change after that arrives buried in it.

**`WebContent.*.Title` keys mirror a page's exact `<title>`, not a button label.** Privacy,
Terms, Consent, and Tips open in `WebContentSheet`. The nav bar shows the catalog string until
`WKWebView.title` arrives; the strings are copied from the site (legal pages keep the NBSP around
`|`) so first paint matches the load and does not flicker, then follow `webView.title` for
in-page navigations. Do not reuse `Settings.*.Button` / `Consent.Document.Button` /
`HomeMenu.Tips.Button` as the sheet title, and do not clear `pageTitle` when WebKit briefly
reports an empty title during a provisional load. Tips picks `WebContent.Tips.Girls.Title` or
`WebContent.Tips.Adult.Title` via `AgeAccessLevel.tipsWebTitleKey` / `tipsLaunch`. When a site
`<title>` changes, update the matching catalog string.

### API Service

- Base URL comes from `Info.plist` key `API_BASE_URL`, set per build configuration. Read it via `Constants.URLs.api`.
- All API methods are on `APIServiceProtocol`. Add new endpoints to the protocol first, then implement in `APIService`.
- Request/response models are `Codable` structs defined in `APIService.swift`. Use `snake_case` CodingKeys where the API differs from Swift conventions.
- Auth header: `"Bearer \(deviceId)"`.
- Language header (`X-App-Language`) is added to endpoints that return localised messages.
- `validateHTTPResponse(_:data:)` is the single error-handling choke point — do not duplicate HTTP status checking.

### Database (GRDB)

Local storage uses GRDB with `DatabaseQueue` (file in Application Support). All database access goes through `DatabaseServiceProtocol`.

**Record types** (`Core/Models/`):
- `CycleRecord` — cycle start days, period length, ovulation, flow levels
- `CommentRecord` — per-day text comments
- `UserTagRecord` — user-defined tags (symptoms, moods, etc.)
- `DayTagsRecord` — which tags are assigned to which days

All records conform to `Codable, FetchableRecord, PersistableRecord`. Column mapping uses `enum Columns: String, CodingKey, ColumnExpression` with `typealias CodingKeys = Columns` for snake_case column names.

**Soft deletes:** records are not physically deleted. Instead, the main payload field is set to `nil` (`periodLength`, `comment`, `name`). Fetch methods filter out soft-deleted records (`WHERE field IS NOT NULL`).

**Equatable** is implemented without `updatedAt` — used by `ValueObservation.removeDuplicates()` to avoid spurious UI updates. `DayTagsRecord` compares `tagIds` as `Set`.

**All access is `async`.** `DatabaseServiceProtocol` is `async throws` throughout, backed by GRDB's
async `read`/`write`, so a caller on the main actor waits for a transaction without blocking a
thread on it. Ordering survives the change: requests reach the GRDB queue in the order callers
reached their `await`, and each write is still one transaction.

**Observations** return `AnyDatabaseCancellable` — the caller must retain the token to keep the
observation alive. They are main-actor-bound at both ends: started from the main actor and
delivering there, via `ValueObservation.start`'s `@MainActor` overload (default `.mainActor`
scheduler — the same `DispatchQueue.main` delivery as before, but now checked by the compiler
rather than assumed). That is not a convenience for the UI. The token is shared mutable state whose
`deinit` cancels the observation, so whoever holds it has to be isolated somewhere, and the main
actor is where the values were always going.

**Migrations** are in `DatabaseService.runMigrations(_:)`. Always append new migrations — never modify existing ones.

### Environments

**Concurrency checking:** `SWIFT_STRICT_CONCURRENCY = complete` and `SWIFT_VERSION = 6.0` on all
four configurations. The `complete` tree reached zero warnings under Swift 5 mode first, verified
by archive; `SWIFT_VERSION` moved to `6.0` on that basis, turning the same diagnostics into errors.
A new concurrency error means new code — there is no warning tier left to catch it first.

**The build gate is one ordinary build.** A simulator build compiles every file an archive does, so
archiving is for releases, not for checking a change. Running the app is worth the trouble only when
something specific needs looking at — a layout or an animation, or a change to how services are
registered, which is the one case where a green build means nothing (see the `ServiceLocator` note
below). Everything else is read from the code.

**The first attempt at `SWIFT_VERSION = 6.0` was reverted, and the reason had nothing to do with
concurrency.** Language mode changes how Swift infers a generic parameter from an existential
argument. `ServiceLocator.addService` used to be `addService<T>(service:)`, called as
`addService(service: keychain)` where `keychain` is `let keychain: KeychainServiceProtocol =
KeychainService()`. Under Swift 5, `T` bound to the annotation, `KeychainServiceProtocol` — under
Swift 6, the compiler opened the existential and bound `T` to the concrete `KeychainService`
instead. Registration and `@Injected`'s lookup keyed on different types after that, and every
resolution of that service was the `ServiceLocator.swift` fatalError, on first launch, before any
UI. `complete` under Swift 5 mode produces the same set of *diagnostics* Swift 6 mode does, which
is what made the first attempt look safe from an archive alone — archive only compiles, and this
bug didn't fail to compile, it failed to run. Confirmed by actually launching the app in the
simulator: 5.0 resolved `T=KeychainServiceProtocol` and worked, 6.0 resolved `T=KeychainService`
and crashed on `.checkAuthState`, both from an otherwise identical tree.

The fix, now in place, is that `addService` takes the type it keys on as an explicit `T.Type`
argument (`addService(KeychainServiceProtocol.self, service: keychain)`) instead of inferring `T`
from `service`'s declared type — see the Dependency Injection section above and the doc comment on
`ServiceLocator`. That removes the inference this depended on entirely, rather than relying on a
language mode not to open the existential. Re-verified the same way: launched in the simulator
under `SWIFT_VERSION = 6.0`, `checkAuthState` resolves `KeychainServiceProtocol` correctly and the
welcome screen renders. **Any future change to `ServiceLocator` or to how a service is registered
needs the same verification an archive cannot give — launch the app, don't just compile it.**

**Do not turn on `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` to make a warning go away.** That was
tried while getting here, and it is what produced 18 `nonisolated` extensions in `Core/Models/`
that got the whole migration reverted once; this app's value layer is deliberately reachable from
off-main. Every warning `complete` found had a narrower fix:

- **Service protocols are `Sendable`.** `APIServiceProtocol`, `PushPermissionServiceProtocol`,
  `KeychainServiceProtocol`, `AnalyticsServiceProtocol` and `AppearanceServiceProtocol` all refine
  `Sendable` now, and their concrete types conform alongside — each is either a `final class` with
  no mutable stored state or one guarded the ways below. `DatabaseServiceProtocol` already was.
  `TapticFeedbackServiceProtocol` doesn't need to be: it is `@MainActor` outright (see
  `TapticFeedbackService.swift`), which is a stronger guarantee for a type only ever called from
  `Middleware`. This is what let `@Injected var apiService: APIServiceProtocol` inside a `Task {
  }` in `AuthMiddleware` stop being a warning: an existential of a non-Sendable protocol can't
  cross into a `@Sendable` closure, Sendable or not the closure only ever runs where it was made.
- **A system type that isn't Sendable-audited gets `@preconcurrency import`, file-scoped.**
  `KeychainService.swift` (`Security`, for `CFString`/`CFBoolean` keychain query values) and
  `PushPermissionService.swift` (`UserNotifications`, for `UNUserNotificationCenter`) do this. It
  only silences the specific module named, in the one file that imports it that way — it is not a
  blanket escape hatch.
- **A value the compiler can't see is locked gets `nonisolated(unsafe)`, next to the lock that
  actually protects it.** `Daystamp`'s `ReferenceDate` cache and `DayDetailsView`'s
  `DayTitleFormatters` cache both already took an `NSLock` before every read and write; the
  annotation just tells the type system what was already true. `AppearanceService.defaults`
  (`UserDefaults`) is the same annotation for a different reason — no lock, because Apple's own
  documented thread-safety is the guarantee there, not ours.
- **A `PreferenceKey.defaultValue` is a computed property, never a stored one.** `static var
  defaultValue: T = x` is stored global mutable state by the same rule as any other `static var`;
  `static var defaultValue: T { x }` has no backing storage and the warning has nothing to attach
  to. `FlowLayoutHeightKey`, `FlowPickerHeightKey`, `DayCardNaturalHeightKey`, `DayCardFrameKey`
  and `TodayVisibilityPreferenceKey` are all written this way now — match it for new keys.
- **A `View`'s custom `Equatable` conformance that reads its own stored properties is isolated to
  `@MainActor` on the conformance, not the whole type.** `CalendarGridView` and
  `CalendarSelectionLayer` infer `@MainActor` on their stored properties from being a `View`
  (`body` is a `@MainActor` requirement), same as any SwiftUI view; `==` is a nonisolated
  `Equatable` requirement by default, and reading those properties from it is what crossed. Both
  now read `View, @MainActor Equatable` — SE-0470's per-conformance isolation, not a redesign.
- **A shared mutable cursor threaded through a closure-based algorithm is a `final class`, marked
  `@unchecked Sendable` with a comment saying why.** `FlowLayout`'s `alignmentGuide`-based
  wrapping needs one running offset visible across every child's guide closures — a captured `var`
  can't do that, only a reference type can — and `FlowLayoutCursor` says in comment why treating
  it as safe is correct rather than convenient: SwiftUI resolves one stack's guides serially, in
  `ForEach`'s order, which is what the offset accumulation already depended on.
- **A method only `deinit` needs to call off the main actor is `nonisolated`, deliberately,
  alongside the specific properties it touches.** `InfiniteScrollContainer.Coordinator.
  stopAnimation()` inferred `@MainActor` from conforming to `UIScrollViewDelegate`, like every
  other method there — correctly, since every *other* caller is already on the main actor. `deinit`
  is the one caller that Swift will never let be, isolated class or not (see "A flight is stopped
  in `dismantleUIView`" above), so `stopAnimation()` and the two properties it touches
  (`displayLink`, `animatingScrollView`) are `nonisolated` / `nonisolated(unsafe)` explicitly,
  rather than the whole class losing the inferred isolation everything else there correctly relies on.

There are **two** app schemes, both shared, and they select a configuration per *action* — the
scheme name alone does not tell you which API a build talks to:

| Scheme | Run / Test / Analyze | Profile | Archive |
|---|---|---|---|
| RedCalendar-Production | Debug | Release | Release |
| RedCalendar-Staging | Debug-Staging (Run) · Debug (Test, Analyze) | Release | Release-Staging |

The four configurations map to two API hosts, via `API_BASE_URL` on the **target's** build settings
(the project level also sets it, but the target's value is what reaches `Info.plist`):

| Config | API host |
|---|---|
| Debug | `https://api.calendar.red` (production) |
| Release | `https://api.calendar.red` (production) |
| Debug-Staging | `https://staging.calendar.red` |
| Release-Staging | `https://staging.calendar.red` |

**There is no dev API.** Debug and Release both point at production — a plain Run of
`RedCalendar-Production` writes to live data. Two consequences of the per-action mapping that are
easy to trip over: `RedCalendar-Staging`'s Test and Analyze actions build **Debug**, so unit tests
under the staging scheme hit production, and its Profile action builds **Release**, so an Instruments
run of the staging scheme is a production build. Only Run and Archive are actually staging there.

Every scheme other than these two (`AppMetrica-Package`, `KSCrash-Package`, `BootTimeMonitor`,
`Filters`, `Installations`, `Recording`, `Reporting`, `Sinks`) belongs to an SPM dependency — never
build the app through one.

Building from the command line means naming the configuration explicitly, since `xcodebuild`
defaults to `Release` when `-scheme` is omitted:

```
xcodebuild -project RedCalendar-Female.xcodeproj -scheme RedCalendar-Staging \
  -configuration Debug-Staging -destination 'platform=iOS Simulator,name=iPhone 16' build
```

`#if DEBUG` maps to both Debug and Debug-Staging (`SWIFT_ACTIVE_COMPILATION_CONDITIONS` at the
project level) — use it for `isDevelopment` flags (e.g., APNs sandbox). Note that it does **not**
line up with which API is in use: Debug is a production build with `DEBUG` defined.

## Swift & SwiftUI Style

- **SwiftUI only** for UI. `UIViewRepresentable` wrappers are allowed when SwiftUI has no equivalent (e.g., window-level gesture recognizers, third-party components); keep them isolated in dedicated files.
- Views read state via `@EnvironmentObject var store: AppStore` and dispatch actions via `store.send(…)`. No direct service calls in views.
- Local ephemeral UI state (`@State`) is fine for things like sheet presentation, drag offsets, animation state. Do not lift these into the Redux store.
- Use `MARK: -` sections: `// MARK: - Body`, `// MARK: - Private Methods`, etc., matching the existing files.
- Prefer `if case let` / `if case … =` pattern matching over `guard` with computed properties when destructuring enums.
- Errors conform to `LocalizedError` and implement `errorDescription`. Do not surface raw error messages to the UI — always use `AuthenticationError.from(_:)` to convert `APIServiceError` to a user-facing error.
- `AppLogger` (`Core/Utils/Logger.swift`) — use `.info`, `.warn`, `.error` instead of `print`.
- No comments explaining what the code does. Only add a comment when the **why** is non-obvious.

## External Dependencies (SPM)

- **AppMetrica** 5.11.1 — analytics & crash reporting. All analytics calls go through `AnalyticsServiceProtocol`.
- **PhoneNumberKit** 4.1.1 — phone number formatting and validation.
- **GRDB** 7.x — local SQLite database. All database calls go through `DatabaseServiceProtocol`.

Do not add new SPM packages without a clear reason.

## Git Workflow

- Always `git fetch origin` before comparing branches. Use `origin/main` (not local `main`) as the base:
  ```
  git fetch origin && git log --oneline origin/main..HEAD
  ```
  Local branch refs can be stale and produce false diffs.

## Status

Everything committed to this repository is written in English — code, identifiers, comments, log
and error strings, commit messages, branch names, PR titles and descriptions, and documentation.
User-facing text is not covered by this: it lives in `Localizable.xcstrings`, in both languages,
and preview fixtures stay Russian (see Localization). `SYNC.md` is the one exception among
documents: it is written in Russian, and additions to it stay in Russian.

`SYNC.md` §12 is the source of truth for what has shipped and what hasn't — check it there rather
than here before starting sync/storage work. As of this writing: CRUD for cycle data, the
tags/symptoms system, offline sync, the `api.calendar.red` endpoint, day tap interactions, and
account deletion (§17), email binding/change (§18) and the device list (§19) are all shipped,
server and client.

Open work is server-only, in `redcalendar-api` (SYNC.md §12, items 14–16): bulk phone→UID
migration, moving `check-phone` to a local lookup, and retiring Firebase.

Notification *scheduling* (§15) is still undesigned — no schedule, no local notifications, and no
iOS code references `TimeZone`; the DB groundwork (`user_devices.timezone`, `last_seen_at`) is all
that is in place. What has shipped on the client is the **consent** half: the account-level
switch, its sync path, and the rule that decides when iOS is asked for permission (see
"Notifications" below). The server half of that is not done — nothing there reads
`settings.notifications.muted` yet.
