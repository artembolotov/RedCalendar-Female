//
//  WebContentSheet.swift
//  RedCalendar-Female
//

import SwiftUI
import UIKit
import WebKit

/// In-app browser sheet for Tips and legal documents (Privacy / Terms / Consent): no address
/// bar, Safari-like back / forward / reload↔stop, standard sheet swipe-to-dismiss.
struct WebContentSheet: View {
    let url: URL
    /// Localization key for the document's site `<title>` (e.g. `WebContent.Privacy.Title`).
    /// Shown until `WKWebView.title` arrives; strings match the page so the bar does not
    /// flicker on first load, then updates normally when the user follows in-page links.
    let titleKey: String

    @StateObject private var model = WebContentModel()

    var body: some View {
        NavigationView {
            // Web host is the stable root. Overlays / toolbar / title must not branch the
            // hierarchy around it — a structural swap recreates WKWebView and reloads forever
            // (title arriving, isLoading toggling).
            //
            // The bottom bar is glass only while the page is actually behind it. The reader
            // stays in the safe area and reports that inset; the host ignores the edge so it
            // can paint under the bar. The host then shrinks the layout viewport by that
            // band (Safari's obscured insets) and uses the same value as a scroll inset.
            GeometryReader { geometry in
                WebContentController(
                    url: url,
                    model: model,
                    bottomReserved: geometry.safeAreaInsets.bottom
                )
                .id(url)
                .ignoresSafeArea(edges: .bottom)
            }
            .overlay {
                    if model.didFailToLoad {
                        VStack(spacing: 12) {
                            Text("WebContent.LoadFailed")
                                .font(.body)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)

                            Button("WebContent.Reload") {
                                model.reloadOrStop()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemBackground).opacity(0.92))
                    }
                }
            .navigationTitle(model.displayTitle(fallbackKey: titleKey))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(WebContentBottomBar(model: model))
            .closeButtonToolbar()
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Bottom bar

/// System `.bottomBar` so `Button(_:systemImage:)` bridges to `UIBarButtonItem` and SF Symbol
/// optical alignment (reload especially) matches Safari. Visibility of back / forward is decided
/// **inside** one stable `.toolbar` — branching `content.toolbar` on `canGoBack` used to recreate
/// the web host. iOS 26 uses `ToolbarSpacer`. Earlier systems ignore `Spacer` inside
/// `ToolbarItemGroup`, so those versions use one item whose `HStack` can actually expand.
private struct WebContentBottomBar: ViewModifier {
    @ObservedObject var model: WebContentModel

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.toolbar {
                if model.canGoBack || model.canGoForward {
                    ToolbarItemGroup(placement: .bottomBar) {
                        if model.canGoBack {
                            backButton
                        }
                        if model.canGoForward {
                            forwardButton
                        }
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    reloadButton
                }
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        if model.canGoBack {
                            backButton
                        }
                        if model.canGoForward {
                            forwardButton
                        }
                        Spacer()
                        reloadButton
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var backButton: some View {
        Button("WebContent.Back", systemImage: "chevron.backward") {
            model.goBack()
        }
    }

    private var forwardButton: some View {
        Button("WebContent.Forward", systemImage: "chevron.forward") {
            model.goForward()
        }
    }

    @ViewBuilder
    private var reloadButton: some View {
        if model.isLoading {
            Button("WebContent.Stop", systemImage: "xmark") {
                model.reloadOrStop()
            }
        } else {
            Button("WebContent.Reload", systemImage: "arrow.clockwise") {
                model.reloadOrStop()
            }
        }
    }
}

/// `reserved` is the bottom safe area the toolbar already added, home indicator included.
/// The glass bar is drawn inside that band, so the scroll clearance is only the part above
/// the home indicator.
enum WebContentBottomInset {
    static func clearance(homeIndicator: CGFloat, reserved: CGFloat) -> CGFloat {
        let home = max(0, homeIndicator)
        let reserved = max(0, reserved)
        if reserved <= home { return home }
        return reserved - home
    }
}

/// Pure decisions for the in-app browser. Kept free of WebKit so unit tests can cover the
/// failure / reload / link policy paths without hosting a `WKWebView`.
enum WebContentNavigationLogic {
    enum FailureOutcome: Equatable {
        /// Cancellation must not show the error overlay. Clear Stop only when nothing is loading.
        case ignoreCancelled(clearLoading: Bool)
        case failed
    }

    enum LinkDisposition: Equatable {
        case allow
        case openExternally
        case cancel
    }

    static func failureOutcome(error: Error, webViewStillLoading: Bool) -> FailureOutcome {
        if isIgnorableCancellation(error) {
            return .ignoreCancelled(clearLoading: !webViewStillLoading)
        }
        return .failed
    }

    /// `stopLoading()` and a load superseded by another report `NSURLErrorCancelled`.
    /// `decisionHandler(.cancel)` reports WebKit domain code 102
    /// (`WebKitErrorFrameLoadInterruptedByPolicyChange`) instead. The page that was already
    /// showing is still there, so neither one is a failure overlay.
    private static func isIgnorableCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return true
        }
        return nsError.domain == "WebKitErrorDomain" && nsError.code == 102
    }

    /// After a failed first load `WKWebView.url` is nil and `reload()` is a no-op — load again.
    static func prefersLoadOverReload(currentURL: URL?) -> Bool {
        currentURL == nil
    }

    /// Scheme-only decision. `blob` and `data` are allowed here so subframes can still load
    /// them; `policy` narrows the main frame.
    static func disposition(for url: URL) -> LinkDisposition {
        switch url.scheme?.lowercased() {
        case "http", "https", "about", "blob", "data":
            return .allow
        case "javascript", "file":
            return .cancel
        case nil, "":
            return .allow
        default:
            // mailto:, tel:, itms-apps:, custom schemes — hand off to the system.
            return .openExternally
        }
    }

    /// Main-frame http(s) stays in this sheet only for `allowedHost` (the URL the sheet was
    /// opened with). Any other origin opens outside, where the address is visible. `data` and
    /// `blob` documents in the main frame are cancelled. Subframes keep `disposition`, so an
    /// embedded image or frame on another host still loads.
    static func policy(
        for url: URL,
        isMainFrame: Bool,
        allowedHost: String?
    ) -> LinkDisposition {
        let schemeDecision = disposition(for: url)
        guard isMainFrame else { return schemeDecision }
        switch schemeDecision {
        case .cancel, .openExternally:
            return schemeDecision
        case .allow:
            switch url.scheme?.lowercased() {
            case "data", "blob":
                return .cancel
            case "http", "https":
                return isSameHost(url, as: allowedHost) ? .allow : .openExternally
            default:
                return .allow
            }
        }
    }

    /// How to handle a navigation whose `targetFrame` is nil.
    ///
    /// A nil frame is **not** only `target="_blank"` / `window.open`: JS assignments like
    /// `window.location.href = …` (the language `<select>` on calendar.red) often report the
    /// same. Only a **link activation** with a nil frame is treated as a new window — those
    /// leave the in-app browser. Other nil-frame navigations that `policy` allows must stay
    /// in-place (`loadInPlace`), otherwise the policy cancels them and the page appears to
    /// "bounce back". A different host is not allowed, so it opens outside either way.
    enum NilTargetFrameAction: Equatable {
        case loadInPlace
        case openExternally
        case cancel
    }

    static func nilTargetFrameAction(
        for url: URL,
        isLinkActivation: Bool,
        allowedHost: String?
    ) -> NilTargetFrameAction {
        switch policy(for: url, isMainFrame: true, allowedHost: allowedHost) {
        case .allow:
            return isLinkActivation ? .openExternally : .loadInPlace
        case .openExternally:
            return .openExternally
        case .cancel:
            return .cancel
        }
    }

    private static func isSameHost(_ url: URL, as allowedHost: String?) -> Bool {
        guard let host = url.host, let allowedHost else { return false }
        return host.caseInsensitiveCompare(allowedHost) == .orderedSame
    }
}

// MARK: - Model

@MainActor
private final class WebContentModel: ObservableObject {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var pageTitle = ""
    @Published var didFailToLoad = false

    weak var host: WebContentHostController?

    func displayTitle(fallbackKey: String) -> String {
        if pageTitle.isEmpty {
            // Always `String` so `.navigationTitle` never swaps LocalizedStringKey ↔ String.
            return String(localized: String.LocalizationValue(fallbackKey))
        }
        return pageTitle
    }

    func goBack() {
        host?.goBack()
    }

    func goForward() {
        host?.goForward()
    }

    func reloadOrStop() {
        guard let host else { return }
        if isLoading {
            host.stopLoading()
            isLoading = false
        } else {
            // Eager UI update — do not wait for didStartProvisionalNavigation's async publish.
            didFailToLoad = false
            isLoading = true
            host.reload()
        }
    }

    func apply(canGoBack: Bool, canGoForward: Bool, title: String) {
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
        // Skip empty titles: provisional navigations often clear `webView.title` briefly,
        // which would flash the initial fallback instead of keeping the last real title.
        if !title.isEmpty, pageTitle != title { pageTitle = title }
    }

    func loadFailed(_ error: Error, webViewStillLoading: Bool) {
        switch WebContentNavigationLogic.failureOutcome(
            error: error,
            webViewStillLoading: webViewStillLoading
        ) {
        case .ignoreCancelled(let clearLoading):
            if clearLoading {
                isLoading = false
            }
        case .failed:
            isLoading = false
            didFailToLoad = true
        }
    }
}

// MARK: - UIKit host

private struct WebContentController: UIViewControllerRepresentable {
    let url: URL
    let model: WebContentModel
    var bottomReserved: CGFloat

    func makeUIViewController(context: Context) -> WebContentHostController {
        let host = WebContentHostController(url: url)
        host.model = model
        model.host = host
        host.setBottomReserved(bottomReserved)
        return host
    }

    func updateUIViewController(_ host: WebContentHostController, context: Context) {
        host.model = model
        model.host = host
        host.setBottomReserved(bottomReserved)
    }
}

/// `WKNavigationDelegate` / `WKUIDelegate` are `@MainActor` (WK_SWIFT_UI_ACTOR); keep the
/// host on the same actor so `decidePolicyFor` matches the protocol requirement exactly.
@MainActor
private final class WebContentHostController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let url: URL
    private let webView: WKWebView
    private var didStartInitialLoad = false

    weak var model: WebContentModel?
    private var bottomReserved: CGFloat = 0
    private var bottomConstraint: NSLayoutConstraint?
    /// Last bottom passed to `setMinimumViewportInset` (no getter on older systems).
    private var appliedViewportBottom: CGFloat = -1

    init(url: URL) {
        self.url = url
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // Full-bleed, so the system must not add the safe area again on top of the
        // viewport inset below. The scroll indicator is positioned manually for the same reason.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        let bottomConstraint = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        self.bottomConstraint = bottomConstraint
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomConstraint,
        ])

        // One load for this controller instance. Do not reload from appear/disappear —
        // SwiftUI sheet transitions can call those more than once.
        if !didStartInitialLoad {
            didStartInitialLoad = true
            webView.load(URLRequest(url: url))
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyBottomChromeInset()
    }

    func setBottomReserved(_ reserved: CGFloat) {
        bottomReserved = reserved
        applyBottomChromeInset()
    }

    /// Layout viewport shrinks by the bar, and the scroll inset grows by the same amount.
    /// On a short page those cancel, so there is no empty scroll. A long page can still
    /// clear the glass. iOS 15.4 has neither API, so the web view simply stops above the bar.
    private func applyBottomChromeInset() {
        guard view.window != nil, let bottomConstraint else { return }
        let bottom = WebContentBottomInset.clearance(
            homeIndicator: view.window?.safeAreaInsets.bottom ?? 0,
            reserved: bottomReserved
        )
        let coversBar: Bool
        if #available(iOS 15.5, *) {
            coversBar = true
        } else {
            coversBar = false
        }
        let frameGap: CGFloat = coversBar ? 0 : bottom
        if abs(bottomConstraint.constant + frameGap) > 0.5 {
            bottomConstraint.constant = -frameGap
        }
        if coversBar {
            applyViewportInset(bottom)
        }

        let scrollBottom: CGFloat = coversBar ? bottom : 0
        let scrollView = webView.scrollView
        if abs(scrollView.contentInset.bottom - scrollBottom) > 0.5 {
            scrollView.contentInset.bottom = scrollBottom
        }
        // Automatic indicator adjustment is off, so the indicator would otherwise sit under the bar.
        if abs(scrollView.verticalScrollIndicatorInsets.bottom - scrollBottom) > 0.5 {
            scrollView.verticalScrollIndicatorInsets.bottom = scrollBottom
        }
    }

    private func applyViewportInset(_ bottom: CGFloat) {
        // WebKit rejects a viewport inset larger than the view.
        guard webView.bounds.height > bottom + 1 else { return }
        let edges = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
        if #available(iOS 26.0, *) {
            if webView.obscuredContentInsets != edges {
                webView.obscuredContentInsets = edges
            }
        } else if #available(iOS 15.5, *) {
            guard abs(appliedViewportBottom - bottom) > 0.5 else { return }
            webView.setMinimumViewportInset(edges, maximumViewportInset: edges)
            appliedViewportBottom = bottom
        }
    }

    func goBack() {
        webView.goBack()
        // History flags update synchronously; sync before didStart so the toolbar is not stale.
        publishChrome(from: webView)
    }

    func goForward() {
        webView.goForward()
        publishChrome(from: webView)
    }

    func reload() {
        // Failed first provisional load leaves `url` nil; `reload()` then no-ops with no
        // callbacks — re-issue the original request instead.
        if WebContentNavigationLogic.prefersLoadOverReload(currentURL: webView.url) {
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

    func stopLoading() {
        webView.stopLoading()
    }

    private func publishChrome(from webView: WKWebView) {
        publish {
            $0.apply(
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                title: webView.title ?? ""
            )
        }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let requestURL = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let allowedHost = url.host

        // Nil target frame: see `nilTargetFrameAction` — link `_blank` vs JS `location`.
        if navigationAction.targetFrame == nil {
            let isLinkActivation = navigationAction.navigationType == .linkActivated
            switch WebContentNavigationLogic.nilTargetFrameAction(
                for: requestURL,
                isLinkActivation: isLinkActivation,
                allowedHost: allowedHost
            ) {
            case .loadInPlace:
                decisionHandler(.cancel)
                // Keep method, body, and headers. A fresh `URLRequest(url:)` would be a GET.
                webView.load(navigationAction.request)
            case .openExternally:
                decisionHandler(.cancel)
                UIApplication.shared.open(requestURL)
            case .cancel:
                decisionHandler(.cancel)
            }
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        switch WebContentNavigationLogic.policy(
            for: requestURL,
            isMainFrame: isMainFrame,
            allowedHost: allowedHost
        ) {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openExternally:
            decisionHandler(.cancel)
            UIApplication.shared.open(requestURL)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        publish {
            $0.didFailToLoad = false
            $0.isLoading = true
            $0.apply(
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                title: webView.title ?? ""
            )
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // Swipe-back / in-flight loads: history is already updated here, before didFinish.
        publishChrome(from: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        publish {
            // A failure recorded for a navigation this finish supersedes must not stay up.
            $0.didFailToLoad = false
            $0.isLoading = false
            $0.apply(
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                title: webView.title ?? ""
            )
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        publish {
            $0.apply(
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                title: webView.title ?? ""
            )
            $0.loadFailed(error, webViewStillLoading: webView.isLoading)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        publish {
            $0.apply(
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                title: webView.title ?? ""
            )
            $0.loadFailed(error, webViewStillLoading: webView.isLoading)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        publish {
            $0.isLoading = false
            $0.didFailToLoad = true
        }
    }

    // MARK: WKUIDelegate

    /// `target="_blank"` / `window.open` — hand off outside this web view; do not spawn a popup.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let requestURL = navigationAction.request.url {
            // True new-window requests: always a link-/script-opened window, not in-place JS.
            switch WebContentNavigationLogic.nilTargetFrameAction(
                for: requestURL,
                isLinkActivation: true,
                allowedHost: url.host
            ) {
            case .openExternally:
                UIApplication.shared.open(requestURL)
            case .loadInPlace, .cancel:
                break
            }
        }
        return nil
    }

    private func publish(_ update: (WebContentModel) -> Void) {
        // Synchronous on the MainActor — a `Task` hop used to let a stale didFail* land after
        // `reloadOrStop` had cleared `didFailToLoad` for a newer load.
        guard let model else { return }
        update(model)
    }
}

#Preview {
    WebContentSheet(
        url: URL(string: "https://calendar.red/en/privacy")!,
        titleKey: "WebContent.Privacy.Title"
    )
}
