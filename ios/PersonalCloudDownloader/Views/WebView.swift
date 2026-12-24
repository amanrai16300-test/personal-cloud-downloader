import SwiftUI
import WebKit

/// Reusable WKWebView wrapper.
///
/// Low-level bridge only. It loads a URL and reports loading/error state back
/// to SwiftUI via bindings. Higher-level screens (Downloader, qBittorrent,
/// Files) will wrap this in `WebScreen` and pass their own URL later.
struct WebView: UIViewRepresentable {
    let url: URL

    @Binding var isLoading: Bool
    @Binding var error: Error?
    var reloadGeneration: Int = 0
    /// Called when a page starts arriving, before it has finished loading.
    var onCommit: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.load(url, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // Compare against the app-requested URL, not qBittorrent redirects.
        let reloadRequested =
            context.coordinator.lastHandledReloadGeneration != reloadGeneration

        if context.coordinator.requestedURL != url || reloadRequested {
            context.coordinator.lastHandledReloadGeneration = reloadGeneration
            context.coordinator.load(url, in: webView)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let parent: WebView
        var requestedURL: URL?
        var lastHandledReloadGeneration: Int

        init(_ parent: WebView) {
            self.parent = parent
            lastHandledReloadGeneration = parent.reloadGeneration
        }

        func load(_ url: URL, in webView: WKWebView) {
            requestedURL = url
            webView.load(URLRequest(url: url))
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
            parent.error = nil
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            parent.onCommit()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard !isCancelledNavigation(error) else {
                parent.isLoading = false
                parent.error = nil
                return
            }

            parent.isLoading = false
            parent.error = error
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard !isCancelledNavigation(error) else {
                parent.isLoading = false
                parent.error = nil
                return
            }

            parent.isLoading = false
            parent.error = error
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }

            return nil
        }

        private func isCancelledNavigation(_ error: Error) -> Bool {
            let nsError = error as NSError
            return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        }
    }
}
