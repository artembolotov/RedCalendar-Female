//
//  WebContentSheet.swift
//  RedCalendar-Female
//

import SwiftUI
import UIKit
import WebKit

/// In-app browser sheet for Tips (and later Privacy / Terms / Consent): no address bar,
/// Safari-like back / forward / reload↔stop, standard sheet swipe-to-dismiss.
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
            WebContentController(url: url, model: model)
                .id(url)
                .ignoresSafeArea(edges: .bottom)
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

/// Branches the `.toolbar` call itself (not the web host) so `#available` can use
/// `ToolbarSpacer` on iOS 26+ without `ToolbarContentBuilder.buildEither` at the 15.4 floor.
/// On iOS 26 the system bottom bar floats as Liquid Glass; below that it is the classic bar.
private struct WebContentBottomBar: ViewModifier {
    @ObservedObject var model: WebContentModel

    func body(content: Content) -> some View {
        // Branch the `.toolbar` call on ViewBuilder (not ToolbarContentBuilder) so an empty
        // back/forward group is never emitted — on iOS 26 that would leave a vacant glass pill.
        if #available(iOS 26.0, *) {
            if model.canGoBack || model.canGoForward {
                content.toolbar {
                    ToolbarItemGroup(placement: .bottomBar) {
                        if model.canGoBack {
                            backButton
                        }
                        if model.canGoForward {
                            forwardButton
                        }
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        reloadButton
                    }
                }
            } else {
                // Spacer keeps reload trailing — a lone bottomBar item sits in the center.
                content.toolbar {
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        reloadButton
                    }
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
        Button {
            model.goBack()
        } label: {
            Image(systemName: "chevron.backward")
        }
        .accessibilityLabel(String(localized: "WebContent.Back"))
    }

    private var forwardButton: some View {
        Button {
            model.goForward()
        } label: {
            Image(systemName: "chevron.forward")
        }
        .accessibilityLabel(String(localized: "WebContent.Forward"))
    }

    private var reloadButton: some View {
        Button {
            model.reloadOrStop()
        } label: {
            Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
        }
        // Ternary of string literals is `String`, so the LocalizedStringKey overload
        // never runs — resolve the catalog key explicitly.
        .accessibilityLabel(
            String(
                localized: String.LocalizationValue(
                    model.isLoading ? "WebContent.Stop" : "WebContent.Reload"
                )
            )
        )
    }
}

// MARK: - Navigation logic (testable)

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
    }
}

private final class WebContentHostController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let url: URL
    private let webView: WKWebView
    private var didStartInitialLoad = false
    private var observations: [NSKeyValueObservation] = []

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

    deinit {
        observations.forEach { $0.invalidate() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // Keep toolbar back/forward/title in sync with swipe gestures and in-flight loads —
        // delegate finish/fail alone leaves them stale until the document commits.
        observeChrome()

        // One load for this controller instance. Do not reload from appear/disappear —
        // SwiftUI sheet transitions can call those more than once.
        if !didStartInitialLoad {
            didStartInitialLoad = true
            webView.load(URLRequest(url: url))
        }
    }

    func goBack() {
        webView.goBack()
    }

    func goForward() {
        webView.goForward()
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

    private func observeChrome() {
        let sync: (WKWebView) -> Void = { [weak self] webView in
            self?.publishChrome(from: webView)
        }
        observations = [
            webView.observe(\.canGoBack, options: [.new]) { webView, _ in sync(webView) },
            webView.observe(\.canGoForward, options: [.new]) { webView, _ in sync(webView) },
            webView.observe(\.title, options: [.new]) { webView, _ in sync(webView) },
        ]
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
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let requestURL = navigationAction.request.url else {
            decisionHandler(.allow)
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

    /// `target="_blank"` (and similar) creates a nil-frame action — load it in this web view
    /// instead of dropping the navigation.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let requestURL = navigationAction.request.url {
            switch WebContentNavigationLogic.disposition(for: requestURL) {
            case .allow:
                webView.load(URLRequest(url: requestURL))
            case .openExternally:
                UIApplication.shared.open(requestURL)
            case .cancel:
                break
            }
        }
        return nil
    }

    private func publish(_ update: @escaping @MainActor (WebContentModel) -> Void) {
        // WKNavigationDelegate is already on the main thread. A `Task` hop here used to
        // let a stale didFail* land after `reloadOrStop` had cleared `didFailToLoad` for
        // a newer load and flash the error overlay over an in-flight reload.
        let apply: () -> Void = { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard let model = self.model else { return }
                update(model)
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            // KVO for canGoBack / title can arrive off the main thread on some OS versions.
            DispatchQueue.main.async(execute: apply)
        }
    }
}

#Preview {
    WebContentSheet(
        url: URL(string: "https://calendar.red/en/privacy")!,
        titleKey: "HomeMenu.Tips.Button"
    )
}
