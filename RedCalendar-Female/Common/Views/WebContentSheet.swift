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
    /// Localization key used while the document title is still empty (e.g. `HomeMenu.Tips.Button`).
    let titleKey: String

    @StateObject private var model = WebContentModel()

    var body: some View {
        NavigationView {
            // Web host is the stable root. Overlays / toolbar / title must not branch the
            // hierarchy around it — a structural swap recreates WKWebView and reloads forever
            // (title arriving, isLoading toggling).
            ZStack {
                WebContentController(url: url, model: model)
                    .id(url)
                    // Edge-to-edge under the floating bottom bar. This also drops the host's
                    // own bottom safe area, so a sibling probe (below) reads the system's
                    // inset and the host applies that once.
                    .ignoresSafeArea(edges: .bottom)

                BottomSafeAreaProbe { bottom in
                    model.setSystemBottomSafeArea(bottom)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
/// the web host. Branches only on `#available` for `ToolbarSpacer` on iOS 26+.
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
                ToolbarItemGroup(placement: .bottomBar) {
                    if model.canGoBack {
                        backButton
                    }
                    if model.canGoForward {
                        forwardButton
                    }
                    Spacer()
                    reloadButton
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

/// Reads the bottom safe area the system already computed for this screen (toolbar + home
/// indicator). Not used for drawing — the web view ignores that inset so the page can run
/// under the bar.
private struct BottomSafeAreaProbe: UIViewControllerRepresentable {
    var onChange: (CGFloat) -> Void

    func makeUIViewController(context: Context) -> BottomSafeAreaProbeController {
        let controller = BottomSafeAreaProbeController()
        controller.onChange = onChange
        return controller
    }

    func updateUIViewController(_ controller: BottomSafeAreaProbeController, context: Context) {
        controller.onChange = onChange
        controller.report()
    }
}

private final class BottomSafeAreaProbeController: UIViewController {
    var onChange: ((CGFloat) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        report()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        report()
    }

    func report() {
        guard let window = view.window else { return }
        let frame = view.convert(view.bounds, to: window)
        // Unlaid-out or full-window frames are not the bar.
        guard frame.height > 1, frame.maxY > window.bounds.midY else { return }
        let below = max(0, window.bounds.maxY - frame.maxY)
        onChange?(max(below, view.safeAreaInsets.bottom))
    }
}

/// The probe reports the system's bottom inset, which already includes the home indicator.
/// The floating bar sits in that band, so the scroll clearance is the part above it —
/// `reserved - home` — not the whole inset (that left a gap over the buttons).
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
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return .ignoreCancelled(clearLoading: !webViewStillLoading)
        }
        return .failed
    }

    /// After a failed first load `WKWebView.url` is nil and `reload()` is a no-op — load again.
    static func prefersLoadOverReload(currentURL: URL?) -> Bool {
        currentURL == nil
    }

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

    /// How to handle a navigation whose `targetFrame` is nil.
    ///
    /// A nil frame is **not** only `target="_blank"` / `window.open`: JS assignments like
    /// `window.location.href = …` (the language `<select>` on calendar.red) often report the
    /// same. Only a **link activation** with a nil frame is treated as a new window — those
    /// leave the in-app browser. Other nil-frame http(s) navigations must stay in-place
    /// (`loadInPlace`), otherwise the policy cancels them and the page appears to "bounce back".
    enum NilTargetFrameAction: Equatable {
        case loadInPlace
        case openExternally
        case cancel
    }

    static func nilTargetFrameAction(
        for url: URL,
        isLinkActivation: Bool
    ) -> NilTargetFrameAction {
        switch disposition(for: url) {
        case .allow:
            return isLinkActivation ? .openExternally : .loadInPlace
        case .openExternally:
            return .openExternally
        case .cancel:
            return .cancel
        }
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

    /// Bottom safe area reported by `BottomSafeAreaProbe` (system toolbar + home indicator).
    private(set) var systemBottomSafeArea: CGFloat = 0

    func setSystemBottomSafeArea(_ bottom: CGFloat) {
        guard abs(systemBottomSafeArea - bottom) > 0.5 else { return }
        systemBottomSafeArea = bottom
        host?.applySystemBottomSafeArea(bottom)
    }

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
        if pageTitle != title { pageTitle = title }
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

    func makeUIViewController(context: Context) -> WebContentHostController {
        let host = WebContentHostController(url: url)
        host.model = model
        model.host = host
        return host
    }

    func updateUIViewController(_ host: WebContentHostController, context: Context) {
        host.model = model
        model.host = host
        host.applySystemBottomSafeArea(model.systemBottomSafeArea)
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
        // Full-bleed frame. One manual content inset — not `additionalSafeAreaInsets`, which
        // automatic adjustment would add again.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // One load for this controller instance. Do not reload from appear/disappear —
        // SwiftUI sheet transitions can call those more than once.
        if !didStartInitialLoad {
            didStartInitialLoad = true
            webView.load(URLRequest(url: url))
        }
    }

    /// `reserved` is the system's bottom inset (home indicator already inside it). Apply only
    /// the part above the home indicator, once, as content inset. Leave the scroll indicator
    /// at the screen edge.
    func applySystemBottomSafeArea(_ reserved: CGFloat) {
        if additionalSafeAreaInsets.bottom != 0 {
            additionalSafeAreaInsets.bottom = 0
        }
        let bottom = WebContentBottomInset.clearance(
            homeIndicator: view.window?.safeAreaInsets.bottom ?? 0,
            reserved: reserved
        )
        let scrollView = webView.scrollView
        if scrollView.verticalScrollIndicatorInsets != .zero {
            scrollView.verticalScrollIndicatorInsets = .zero
        }
        guard abs(scrollView.contentInset.bottom - bottom) > 0.5 else { return }
        scrollView.contentInset.bottom = bottom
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

        // Nil target frame: see `nilTargetFrameAction` — link `_blank` vs JS `location`.
        if navigationAction.targetFrame == nil {
            let isLinkActivation = navigationAction.navigationType == .linkActivated
            switch WebContentNavigationLogic.nilTargetFrameAction(
                for: requestURL,
                isLinkActivation: isLinkActivation
            ) {
            case .loadInPlace:
                decisionHandler(.cancel)
                webView.load(URLRequest(url: requestURL))
            case .openExternally:
                decisionHandler(.cancel)
                UIApplication.shared.open(requestURL)
            case .cancel:
                decisionHandler(.cancel)
            }
            return
        }

        switch WebContentNavigationLogic.disposition(for: requestURL) {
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
                isLinkActivation: true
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
        titleKey: "HomeMenu.Tips.Button"
    )
}
