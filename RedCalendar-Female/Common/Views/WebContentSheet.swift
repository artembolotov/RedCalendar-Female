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
            // (title arriving, isLoading toggling, back/forward appearing).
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
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarLeading) {
                        if model.canGoBack {
                            Button {
                                model.goBack()
                            } label: {
                                Image(systemName: "chevron.backward")
                            }
                            .accessibilityLabel("WebContent.Back")
                        }

                        if model.canGoForward {
                            Button {
                                model.goForward()
                            } label: {
                                Image(systemName: "chevron.forward")
                            }
                            .accessibilityLabel("WebContent.Forward")
                        }
                    }

                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            model.reloadOrStop()
                        } label: {
                            Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                        }
                        .accessibilityLabel(model.isLoading ? "WebContent.Stop" : "WebContent.Reload")
                    }
                }
                .closeButtonToolbar()
        }
        .navigationViewStyle(.stack)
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
            didFailToLoad = false
            host.reload()
        }
    }

    func apply(canGoBack: Bool, canGoForward: Bool, title: String) {
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
        if pageTitle != title { pageTitle = title }
    }

    func loadFailed(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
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
            $0.loadFailed(error)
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
            $0.loadFailed(error)
        }
    }

    private func publish(_ update: @escaping @MainActor (WebContentModel) -> Void) {
        Task { @MainActor in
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
