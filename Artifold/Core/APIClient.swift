import Foundation

enum APIError: Error, Equatable, LocalizedError {
    case unauthorized
    case server(status: Int, message: String)
    case tooLarge
    case accessGrows(users: Int, pages: Int, confirm: String)
    case needsConfirm(message: String, confirm: String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "Your session has ended. Please sign in again."
        case .tooLarge: "The file is larger than 50 MB."
        case let .server(_, message), let .needsConfirm(message, _): message
        case let .accessGrows(users, pages, _):
            "Restoring gives \(users) \(users == 1 ? "person" : "people") new or higher access, on \(pages) \(pages == 1 ? "page" : "pages")."
        }
    }
}

/// Follows only same-origin redirects: URLSession would otherwise carry the bearer token to another host.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let base: URL
    init(base: URL) { self.base = base }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, url.scheme == base.scheme, url.host == base.host, url.port == base.port else { return nil }
        return request
    }
}

let maxDownloadBytes: Int64 = 50 * 1024 * 1024

private struct AccessGrowth: Decodable {
    let addedUsers: Int
    let addedPages: Int
    let confirm: String
}

private struct Unconfirmed: Decodable {
    let error: String
    let confirm: String
}

/// Client for `/api/v1`. Auth is the bearer token only; cookies are never sent.
@MainActor
final class APIClient {
    let baseURL: URL
    let tokens: TokenStore
    private let session: URLSession
    private let redirects: RedirectGuard
    /// Called after any 401 has cleared the stored token.
    var onUnauthorized: () -> Void = {}
    var securityURL: URL { baseURL.appendingPathComponent("settings/passkeys") }

    init(baseURL: URL, tokens: TokenStore, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.tokens = tokens
        self.redirects = RedirectGuard(base: baseURL)
        self.session = session ?? Self.makeSession()
    }

    /// A render can take 30 s before the first byte.
    static let exportTimeout: TimeInterval = 90

    nonisolated static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        // Requests set their own timeout; this only keeps the session from capping exports below it.
        config.timeoutIntervalForRequest = exportTimeout
        return URLSession(configuration: config)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        // Go emits RFC 3339 with or without fractional seconds.
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = frac.date(from: s) ?? plain.date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(s)"))
        }
        return d
    }()

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    // MARK: transport

    func send(_ method: String, _ path: String, query: [URLQueryItem] = [],
              json: Encodable? = nil, multipart: Multipart? = nil) async throws -> Data {
        try await fetch(method, path, query: query, json: json, multipart: multipart).0
    }

    func fetch(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Encodable? = nil,
               multipart: Multipart? = nil, timeout: TimeInterval = 60,
               maxBytes: Int64? = nil) async throws -> (Data, HTTPURLResponse?) {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        // `path` is already percent-encoded: user values go through `seg`.
        comps.percentEncodedPath = comps.percentEncodedPath.trimmingSuffix("/") + "/api/v1" + path
        if !query.isEmpty { comps.percentEncodedQuery = encodeQuery(query) }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let used = tokens.token
        if let token = used { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            req.httpBody = try Self.encoder.encode(json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let multipart {
            req.httpBody = multipart.body
            req.setValue(multipart.contentType, forHTTPHeaderField: "Content-Type")
        }

        let (data, resp) = if let maxBytes { try await read(req, max: maxBytes) } else { try await session.data(for: req, delegate: redirects) }
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 401 {
            // A late 401 for an old token must not end a session started since.
            guard tokens.token == used else { throw APIError.unauthorized }
            tokens.token = nil
            onUnauthorized()
            throw APIError.unauthorized
        }
        guard (200..<300).contains(status) else {
            if status == 409, let grows = try? Self.decoder.decode(AccessGrowth.self, from: data) {
                throw APIError.accessGrows(users: grows.addedUsers, pages: grows.addedPages, confirm: grows.confirm)
            }
            if status == 409, let asked = try? Self.decoder.decode(Unconfirmed.self, from: data) {
                throw APIError.needsConfirm(message: asked.error, confirm: asked.confirm)
            }
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw APIError.server(status: status, message: msg ?? HTTPURLResponse.localizedString(forStatusCode: status))
        }
        return (data, http)
    }

    /// Streams the body and stops once it passes `max`, so an oversized file is never held in memory.
    private func read(_ req: URLRequest, max: Int64) async throws -> (Data, URLResponse) {
        let (bytes, resp) = try await session.bytes(for: req, delegate: redirects)
        guard resp.expectedContentLength <= max else { bytes.task.cancel(); throw APIError.tooLarge }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > max { bytes.task.cancel(); throw APIError.tooLarge }
        }
        return (data, resp)
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await get(type, "GET", path, query: query)
    }

    func get<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, query: [URLQueryItem] = [],
                           json: Encodable? = nil, multipart: Multipart? = nil) async throws -> T {
        try Self.decoder.decode(T.self, from: await send(method, path, query: query, json: json, multipart: multipart))
    }
}

/// One URL path segment, with "/", "?" and "#" encoded.
func seg(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? s
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

// MARK: endpoints

extension APIClient {
    func exchange(code: String, verifier: String) async throws -> TokenResponse {
        try await get(TokenResponse.self, "POST", "/auth/token", json: ["code": code, "code_verifier": verifier])
    }

    func logout() async throws { _ = try await send("DELETE", "/auth/session") }
    func me() async throws -> User { try await get(User.self, "/me") }

    func pages(tab: PageTab, query: String = "") async throws -> [Page] { try await pageList(tab: tab, query: query).pages }

    func pageList(tab: PageTab, query: String = "") async throws -> PageList {
        try await pageList(filter: PageFilter(tab: tab, q: query))
    }

    func pageList(filter: PageFilter) async throws -> PageList {
        try await get(PageList.self, "/pages", query: filter.queryItems)
    }

    func tags() async throws -> [Tag] {
        struct R: Decodable { let tags: [Tag] }
        return try await get(R.self, "/tags").tags
    }

    func folders() async throws -> [Folder] {
        struct R: Decodable { let folders: [Folder] }
        return try await get(R.self, "/folders").folders
    }

    func views() async throws -> [SavedView] {
        struct R: Decodable { let views: [SavedView] }
        return try await get(R.self, "/views").views
    }

    func addToBoard(pageId: String, element: (Double, Double) -> [String: Any]) async throws {
        let frame = try await frameURL(id: pageId).url
        let guardRedirects = RedirectGuard(base: frame)
        var streamReq = URLRequest(url: LiveBoard.streamURL(frame))
        streamReq.httpShouldHandleCookies = false
        streamReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, resp) = try await session.bytes(for: streamReq, delegate: guardRedirects)
        defer { bytes.task.cancel() }
        try Self.checkLive(resp, body: nil)
        let hello = try await LiveBoard.readHello(bytes)
        guard let token = hello.liveToken else { throw APIError.server(status: 403, message: "You can't edit this board.") }
        let at = LiveBoard.placement(hello.snapshot ?? [])
        var ops = URLRequest(url: LiveBoard.opsURL(frame, liveToken: token))
        ops.httpMethod = "POST"
        ops.httpShouldHandleCookies = false
        ops.httpBody = try LiveBoard.opsBody(id: LiveBoard.newId(), data: element(at.x, at.y))
        let (data, opsResp) = try await session.data(for: ops, delegate: guardRedirects)
        try Self.checkLive(opsResp, body: data)
    }

    private static func checkLive(_ resp: URLResponse, body: Data?) throws {
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return }
        let msg = body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }?["error"]
        throw APIError.server(status: status, message: msg ?? HTTPURLResponse.localizedString(forStatusCode: status))
    }

    func page(id: String) async throws -> PageDetail { try await get(PageDetail.self, "/pages/\(seg(id))") }
    func frameURL(id: String) async throws -> FrameURL { try await get(FrameURL.self, "/pages/\(seg(id))/frame-url") }

    func createPage(title: String, files: [UploadFile]) async throws -> Page {
        try await get(Page.self, "POST", "/pages", multipart: Multipart(fields: ["title": title], files: files))
    }

    func newVersion(id: String, baseVersion: Int, title: String?, files: [UploadFile]) async throws -> Page {
        var fields = ["base_version": String(baseVersion)]
        if let title, !title.isEmpty { fields["title"] = title }
        return try await get(Page.self, "POST", "/pages/\(seg(id))/versions", multipart: Multipart(fields: fields, files: files))
    }

    func versions(id: String) async throws -> [Version] {
        struct R: Decodable { let versions: [Version] }
        return try await get(R.self, "/pages/\(seg(id))/versions").versions
    }

    func restoreVersion(id: String, _ v: Int) async throws -> Page {
        try await get(Page.self, "POST", "/pages/\(seg(id))/versions/\(v)/restore")
    }

    func rename(id: String, title: String) async throws -> Page {
        try await get(Page.self, "PATCH", "/pages/\(seg(id))", json: ["title": title])
    }

    /// Built from the id, not `export_url`, so the bearer token only ever goes to `baseURL`.
    func export(id: String, format: String, maxBytes: Int64 = maxDownloadBytes) async throws -> ExportFile {
        guard ["xlsx", "pdf", "png"].contains(format) else { throw APIError.server(status: 0, message: "Unsupported export format.") }
        let (data, resp) = try await fetch("GET", "/pages/\(seg(id))/export.\(format)", timeout: Self.exportTimeout, maxBytes: maxBytes)
        let name = dispositionFilename(resp?.value(forHTTPHeaderField: "Content-Disposition"))
        // Files and Mail type a file by its extension.
        return ExportFile(name: name.map { ($0 as NSString).pathExtension.lowercased() == format ? $0 : $0 + "." + format }, data: data)
    }

    func trash(id: String) async throws { _ = try await send("DELETE", "/pages/\(seg(id))") }
    func restore(id: String, confirm: String? = nil) async throws -> Page {
        try await get(Page.self, "POST", "/pages/\(seg(id))/restore", json: confirm.map { ["confirm": $0] })
    }
    func setPinned(id: String, _ on: Bool) async throws { _ = try await send(on ? "PUT" : "DELETE", "/pages/\(seg(id))/pin") }

    func comments(id: String) async throws -> [Comment] {
        struct R: Decodable { let comments: [Comment] }
        return try await get(R.self, "/pages/\(seg(id))/comments").comments
    }

    func addComment(id: String, body: String) async throws -> Comment {
        try await get(Comment.self, "POST", "/pages/\(seg(id))/comments", json: ["body": body])
    }

    func deleteComment(id: String, _ cid: Int64) async throws { _ = try await send("DELETE", "/pages/\(seg(id))/comments/\(cid)") }

    func sharing(id: String) async throws -> Sharing { try await get(Sharing.self, "/pages/\(seg(id))/sharing") }
    func share(id: String, email: String, role: String) async throws {
        _ = try await send("PUT", "/pages/\(seg(id))/shares", json: ["email": email, "role": role])
    }
    func unshare(id: String, email: String) async throws { _ = try await send("DELETE", "/pages/\(seg(id))/shares/\(seg(email))") }
    func setTeamAccess(id: String, role: String) async throws {
        _ = try await send("PUT", "/pages/\(seg(id))/team-access", json: ["role": role])
    }

    func setPublicLink(id: String, _ on: Bool, confirm: String? = nil) async throws -> URL? {
        struct R: Decodable { let publicUrl: URL }
        guard on else { _ = try await send("DELETE", "/pages/\(seg(id))/public-link"); return nil }
        return try await get(R.self, "PUT", "/pages/\(seg(id))/public-link", json: confirm.map { ["confirm": $0] }).publicUrl
    }

    func emails(query: String) async throws -> [String] {
        struct R: Decodable { let emails: [String] }
        return try await get(R.self, "/emails", query: [URLQueryItem(name: "q", value: query)]).emails
    }

    func notifications(before: Int64? = nil, limit: Int = 50) async throws -> ActivityFeed {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { q.append(URLQueryItem(name: "before", value: String(before))) }
        return try await get(ActivityFeed.self, "/notifications", query: q)
    }

    /// Both return the unread count left.
    func markRead(ids: [Int64]) async throws -> Int { try await readNotes(json: ["ids": ids]) }
    func markAllRead() async throws -> Int { try await readNotes(json: ["all": true]) }
    func markPageRead(_ pageId: String) async throws -> Int { try await readNotes(json: ["page_id": pageId]) }
    private func readNotes(json: Encodable) async throws -> Int {
        struct R: Decodable { let unread: Int }
        return try await get(R.self, "POST", "/notifications/read", json: json).unread
    }

    func snooze(_ id: Int64, _ preset: Snooze) async throws {
        struct Body: Encodable { let id: Int64; let preset: String }
        _ = try await send("POST", "/notifications/snooze", json: Body(id: id, preset: preset.rawValue))
    }

    func setWatch(pageId: String, _ mode: Watch) async throws {
        _ = try await send("PUT", "/pages/\(seg(pageId))/watch", json: ["mode": mode.rawValue])
    }

    func registerPush(platform: String, token: String) async throws {
        _ = try await send("POST", "/push/devices", json: ["platform": platform, "token": token])
    }

    func unregisterPush(platform: String, token: String, timeout: TimeInterval = 5) async throws {
        _ = try await fetch("DELETE", "/push/devices", json: ["platform": platform, "token": token], timeout: timeout)
    }

    func keys() async throws -> [APIKey] {
        struct R: Decodable { let keys: [APIKey] }
        return try await get(R.self, "/keys").keys
    }
    func createKey(name: String) async throws -> NewKey { try await get(NewKey.self, "POST", "/keys", json: ["name": name]) }
    func deleteKey(_ id: Int64) async throws { _ = try await send("DELETE", "/keys/\(id)") }

    func members() async throws -> Members { try await get(Members.self, "/admin/whitelist") }
    func addMember(email: String) async throws { _ = try await send("POST", "/admin/whitelist", json: ["email": email]) }
    func removeMember(email: String) async throws { _ = try await send("DELETE", "/admin/whitelist/\(seg(email))") }
}
