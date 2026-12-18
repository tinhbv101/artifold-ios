import SwiftUI
import WebKit

enum WebConfig {
    /// No script message handlers: pages get no bridge into the app.
    @MainActor static func make() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        // Lets pages (Design's present and prototype) use element.requestFullscreen().
        c.preferences.isElementFullscreenEnabled = true
        #if DEBUG
        if MockServer.enabled { c.setURLSchemeHandler(MockContentHandler(), forURLScheme: MockServer.contentScheme) }
        #endif
        return c
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme == b.scheme && a.host == b.host && a.port == b.port
    }

    /// Page-made files (blob:, data:) or files on the content origin; never a download pushed from elsewhere.
    static func mayDownload(_ target: URL?, origin: URL?) -> Bool {
        guard let target else { return false }
        if ["blob", "data"].contains(target.scheme?.lowercased() ?? "") { return true }
        return origin.map { sameOrigin($0, target) } ?? false
    }

    static let maxDownloadBytes = Artifold.maxDownloadBytes
    static func tooLarge(_ bytes: Int64) -> Bool { bytes > maxDownloadBytes }

    /// A pause after each sheet closes, so a page clicking downloads in a loop can't reopen it at once.
    static let downloadCooldown: TimeInterval = 3
    static func downloadAllowed(busy: Bool, lastDone: Date?, now: Date = Date()) -> Bool {
        !busy && (lastDone.map { now.timeIntervalSince($0) >= downloadCooldown } ?? true)
    }
}

/// Full-screen page content. Main-frame navigation stays on the content origin; other links go to the system browser.
struct ContentWebView: UIViewRepresentable {
    let url: URL
    var onLoaded: ((WKWebView) -> Void)? = nil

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
        context.coordinator.onLoaded = onLoaded
        guard context.coordinator.origin != url else { return }
        context.coordinator.origin = url
        wv.load(URLRequest(url: url))
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        var origin: URL?
        var onLoaded: ((WKWebView) -> Void)?
        /// One download at a time, and none while its share sheet or alert is up, so a page can't stack modals.
        private var busy = false
        private var current: (download: WKDownload, file: URL, progress: NSKeyValueObservation)?
        private var lastDone: Date?
        private static let tooLargeMessage = "The file is larger than 50 MB."

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Page-made downloads (`<a download>`, often blob: URLs) save to a file instead of navigating.
            guard let target = action.request.url else { return decisionHandler(.cancel) }
            if action.shouldPerformDownload, WebConfig.mayDownload(target, origin: origin) { return decisionHandler(.download) }
            // Embedded iframes keep working; only the top-level page is pinned to the content origin.
            if action.targetFrame?.isMainFrame == false || target.absoluteString == "about:blank" {
                return decisionHandler(.allow)
            }
            if let origin, WebConfig.sameOrigin(origin, target) { return decisionHandler(.allow) }
            // Only a tap leaves the app; script redirects off the content origin are dropped.
            if action.navigationType == .linkActivated { openExternally(target) }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoaded?(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            // Subframes may come from anywhere: they must not start downloads.
            if response.canShowMIMEType { return decisionHandler(.allow) }
            decisionHandler(response.isForMainFrame ? .download : .cancel)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
            // nil cancels the download.
            // Refused silently while busy or cooling down: that is the flood case.
            guard WebConfig.downloadAllowed(busy: busy, lastDone: lastDone) else { return completionHandler(nil) }
            if WebConfig.tooLarge(response.expectedContentLength) {
                busy = true
                completionHandler(nil)
                return FileSharing.showError(Self.tooLargeMessage) { [weak self] in self?.finish() }
            }
            do {
                let url = try FileSharing.destination(for: suggestedFilename)
                busy = true
                // Servers can omit or understate the length, so watch the bytes as they arrive.
                let progress = download.progress.observe(\.completedUnitCount) { [weak self] p, _ in
                    let done = p.completedUnitCount
                    Task { @MainActor in self?.checkSize(done, of: download) }
                }
                current = (download, url, progress)
                completionHandler(url)
            } catch {
                completionHandler(nil)
            }
        }

        private func checkSize(_ bytes: Int64, of download: WKDownload) {
            guard WebConfig.tooLarge(bytes), let c = current, c.download === download else { return }
            // Clean up here; didFailWithError then finds no `current` and does nothing.
            current = nil
            c.progress.invalidate()
            download.cancel { [weak self] _ in
                FileSharing.discard(c.file)
                FileSharing.showError(Self.tooLargeMessage) { self?.finish() }
            }
        }

        private func finish() {
            busy = false
            lastDone = Date()
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let c = current, c.download === download else { return }
            current = nil
            c.progress.invalidate()
            FileSharing.share(c.file) { [weak self] in self?.finish() }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            guard let c = current, c.download === download else { return }
            current = nil
            c.progress.invalidate()
            FileSharing.discard(c.file)
            FileSharing.showError(error.localizedDescription) { [weak self] in self?.finish() }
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

struct OfflineWebView: UIViewRepresentable {
    let file: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: c)
        wv.navigationDelegate = context.coordinator
        wv.allowsLinkPreview = false
        if let data = try? Data(contentsOf: file) {
            wv.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: URL(string: "about:blank")!)
        }
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        private var loaded = false

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") {
                UIApplication.shared.open(url)
                return decisionHandler(.cancel)
            }
            let first = !loaded && action.targetFrame?.isMainFrame == true
            if first { loaded = true }
            decisionHandler(first || action.targetFrame?.isMainFrame == false ? .allow : .cancel)
        }
    }
}
