//
//  WebContentSheet.swift
//  RedCalendar-Female
//

import SwiftUI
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
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            // Cancellation must not show the error overlay. It also must not clear
            // `isLoading` when WebKit already started a newer navigation (cancel of the
            // old one can arrive after that). Only drop the Stop state when nothing is
            // loading anymore — e.g. user tapped Stop and `reloadOrStop` raced ahead.
            if !webViewStillLoading {
                isLoading = false
            }
            return
        }
        isLoading = false
        didFailToLoad = true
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

private final class WebContentHostController: UIViewController, WKNavigationDelegate {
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
        webView.allowsBackForwardNavigationGestures = true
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

    func goBack() {
        webView.goBack()
    }

    func goForward() {
        webView.goForward()
    }

    func reload() {
        webView.reload()
    }

    func stopLoading() {
        webView.stopLoading()
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        publish {
            $0.didFailToLoad = false
            $0.isLoading = true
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

    private func publish(_ update: @MainActor (WebContentModel) -> Void) {
        // WKNavigationDelegate is already on the main thread. A `Task` hop here used to
        // let a stale didFail* land after `reloadOrStop` had cleared `didFailToLoad` for
        // a newer load and flash the error overlay over an in-flight reload.
        MainActor.assumeIsolated {
            guard let model else { return }
            update(model)
        }
    }
}

#Preview {
    WebContentSheet(
        url: URL(string: "https://calendar.red/en/privacy")!,
        titleKey: "HomeMenu.Tips.Button"
    )
}
