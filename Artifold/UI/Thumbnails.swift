import SwiftUI
import WebKit

/// Page snapshots keyed by `id@version`, in memory and in Caches.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let memory = NSCache<NSString, UIImage>()
    private let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs")

    init() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    private func file(_ key: String) -> URL { dir.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".jpg") }

    func get(_ key: String) -> UIImage? {
        if let img = memory.object(forKey: key as NSString) { return img }
        guard let img = UIImage(contentsOfFile: file(key).path) else { return nil }
        memory.setObject(img, forKey: key as NSString)
        return img
    }

    func set(_ img: UIImage, for key: String) {
        memory.setObject(img, forKey: key as NSString)
        try? img.jpegData(compressionQuality: 0.8)?.write(to: file(key))
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

/// Renders thumbnails one at a time in a single hidden web view, so a list never holds live web views.
@MainActor
final class ThumbnailRenderer: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = ThumbnailRenderer()
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private var last: Task<UIImage?, Never>?
    private var webView: WKWebView?
    private var origin: URL?

    func image(for page: Page) async -> UIImage? {
        let key = "\(page.id)@\(page.version)"
        if let img = ThumbnailCache.shared.get(key) { return img }
        guard let url = page.thumbUrl else { return nil }
        if let t = inflight[key] { return await t.value }
        let prev = last
        let task = Task { () -> UIImage? in
            _ = await prev?.value
            let img = await render(url)
            if let img { ThumbnailCache.shared.set(img, for: key) }
            return img
        }
        inflight[key] = task
        last = task
        defer { inflight[key] = nil }
        return await task.value
    }

    private func render(_ url: URL) async -> UIImage? {
        guard let wv = attachedWebView() else { return nil }
        origin = url
        wv.load(URLRequest(url: url))
        // Wait for load (up to 15 s), then give scripts a moment to paint.
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(100))
            if !wv.isLoading { break }
        }
        try? await Task.sleep(for: .milliseconds(700))
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = 480
        let img = try? await wv.takeSnapshot(configuration: cfg)
        wv.load(URLRequest(url: URL(string: "about:blank")!))
        return img
    }

    /// WebKit only paints views in a window, so the renderer sits off-screen in the key window.
    private func attachedWebView() -> WKWebView? {
        if let webView, webView.window != nil { return webView }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        let wv = webView ?? WKWebView(frame: CGRect(x: -2000, y: 0, width: 800, height: 600), configuration: WebConfig.make())
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isUserInteractionEnabled = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.accessibilityElementsHidden = true
        window.addSubview(wv)
        webView = wv
        return wv
    }

    /// The hidden renderer never leaves the thumbnail's origin and never opens anything.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { return decisionHandler(.cancel) }
        let ok = action.targetFrame?.isMainFrame == false || target.absoluteString == "about:blank"
            || origin.map { WebConfig.sameOrigin($0, target) } == true
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}

struct Thumbnail: View {
    let page: Page
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.sunk)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if page.thumbUrl == nil {
                    Image(systemName: page.deletedAt != nil ? "trash" : page.kindIcon)
                        .font(.title).foregroundStyle(.muted)
                }
            }
            .clipped()
            .task(id: "\(page.id)@\(page.version)") { image = await ThumbnailRenderer.shared.image(for: page) }
    }
}

extension Page {
    var kindIcon: String {
        switch kind {
        case "board": "scribble.variable"
        case "sheet": "tablecells"
        case "design": "paintbrush.pointed"
        default: "doc.richtext"
        }
    }
}
