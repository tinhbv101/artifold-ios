import SwiftUI
import WebKit

enum WebConfig {
    /// No script message handlers: pages get no bridge into the app.
    @MainActor static func make() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        #if DEBUG
        if MockServer.enabled { c.setURLSchemeHandler(MockContentHandler(), forURLScheme: MockServer.contentScheme) }
        #endif
        return c
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme == b.scheme && a.host == b.host && a.port == b.port
    }
}

/// Full-screen page content. Main-frame navigation stays on the content origin; other links go to the system browser.
struct ContentWebView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: WebConfig.make())
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsLinkPreview = false
        wv.isOpaque = false
        wv.backgroundColor = .clear
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        guard context.coordinator.origin != url else { return }
        context.coordinator.origin = url
        wv.load(URLRequest(url: url))
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var origin: URL?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url else { return decisionHandler(.cancel) }
            // Embedded iframes keep working; only the top-level page is pinned to the content origin.
            if action.targetFrame?.isMainFrame == false || target.absoluteString == "about:blank" {
                return decisionHandler(.allow)
            }
            if let origin, WebConfig.sameOrigin(origin, target) { return decisionHandler(.allow) }
            // Only a tap leaves the app; script redirects off the content origin are dropped.
            if action.navigationType == .linkActivated { openExternally(target) }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated, let target = action.request.url { openExternally(target) }
            return nil
        }

        private func openExternally(_ url: URL) {
            guard ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return }
            UIApplication.shared.open(url)
        }
    }
}
