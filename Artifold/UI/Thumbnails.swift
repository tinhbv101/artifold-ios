import ImageIO
import SwiftUI

/// Page snapshots keyed by `id@version@rev`, in memory and in Caches.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let memory = NSCache<NSString, UIImage>()
    // New folder so snapshots cached by the old WebView renderer are never shown.
    private let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("server-thumbs")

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

/// Downloads server-rendered JPEGs. The URL is already signed, so no bearer, cookie or cache is involved.
final class ThumbnailLoader: Sendable {
    static let maxBytes = 2 * 1024 * 1024
    static let maxPixel: CGFloat = 480
    #if DEBUG
    static let shared = ThumbnailLoader(session: MockServer.enabled ? StubURLProtocol.session() : makeSession())
    #else
    static let shared = ThumbnailLoader(session: makeSession())
    #endif

    private let session: URLSession
    private let gate = Gate(4)

    init(session: URLSession) { self.session = session }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }

    /// Cached image for `key`, else a download; failures return nil and are not cached.
    func image(for key: String, at url: URL?) async -> UIImage? {
        if let img = ThumbnailCache.shared.get(key) { return img }
        guard let url, let img = await image(at: url) else { return nil }
        ThumbnailCache.shared.set(img, for: key)
        return img
    }

    func image(at url: URL) async -> UIImage? {
        await gate.acquire()
        defer { Task { await gate.release() } }
        guard !Task.isCancelled, let data = try? await download(url) else { return nil }
        return Self.decode(data)
    }

    private func download(_ url: URL) async throws -> Data? {
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        let (bytes, resp) = try await session.bytes(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, resp.expectedContentLength <= Self.maxBytes else { return nil }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > Self.maxBytes { return nil }
        }
        return data
    }

    /// Downsampled decode, so a huge or very tall image can't blow up memory.
    static func decode(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Counting semaphore that caps concurrent downloads.
private actor Gate {
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { free = n }

    func acquire() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { free += 1 } else { waiters.removeFirst().resume() }
    }
}

struct Thumbnail: View {
    let page: Page
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        Rectangle()
            .fill(.sunk)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let icon = page.thumbIcon(loaded: loaded) {
                    Image(systemName: icon).font(.title).foregroundStyle(.muted)
                }
            }
            .clipped()
            .task(id: page.thumbKey) {
                image = await ThumbnailLoader.shared.image(for: page.thumbKey, at: page.thumbUrl)
                loaded = !Task.isCancelled
            }
    }
}

extension Page {
    /// Placeholder symbol once there is no image to wait for; nil while a thumbnail is still loading.
    func thumbIcon(loaded: Bool) -> String? {
        guard thumbUrl == nil || loaded else { return nil }
        return deletedAt != nil ? "trash" : kindIcon
    }

    var kindIcon: String {
        switch kind {
        case "board": "scribble.variable"
        case "sheet": "tablecells"
        case "design": "paintbrush.pointed"
        default: "doc.richtext"
        }
    }
}
