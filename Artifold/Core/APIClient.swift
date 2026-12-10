import Foundation

enum APIError: Error, Equatable, LocalizedError {
    case unauthorized
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "Your session has ended. Please sign in again."
        case let .server(_, message): message
        }
    }
}

/// Follows only same-origin redirects: URLSession would otherwise carry the bearer token to another host.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let base: URL
    init(base: URL) { self.base = base }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, WebConfig.sameOrigin(base, url) else { return nil }
        return request
    }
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

    init(baseURL: URL, tokens: TokenStore, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.tokens = tokens
        self.redirects = RedirectGuard(base: baseURL)
        self.session = session ?? {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            return URLSession(configuration: config)
        }()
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
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        // `path` is already percent-encoded: user values go through `seg`.
        comps.percentEncodedPath = comps.percentEncodedPath.trimmingSuffix("/") + "/api/v1" + path
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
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

        let (data, resp) = try await session.data(for: req, delegate: redirects)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            // A late 401 for an old token must not end a session started since.
            guard tokens.token == used else { throw APIError.unauthorized }
            tokens.token = nil
            onUnauthorized()
            throw APIError.unauthorized
        }
        guard (200..<300).contains(status) else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw APIError.server(status: status, message: msg ?? HTTPURLResponse.localizedString(forStatusCode: status))
        }
        return data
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

    func pages(tab: PageTab, query: String = "") async throws -> [Page] {
        var q = [URLQueryItem(name: "tab", value: tab.rawValue)]
        if !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        struct R: Decodable { let pages: [Page] }
        return try await get(R.self, "/pages", query: q).pages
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
    func exportSheet(id: String) async throws -> Data { try await send("GET", "/pages/\(seg(id))/export.xlsx") }

    func trash(id: String) async throws { _ = try await send("DELETE", "/pages/\(seg(id))") }
    func restore(id: String) async throws -> Page { try await get(Page.self, "POST", "/pages/\(seg(id))/restore") }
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

    func setPublicLink(id: String, _ on: Bool) async throws -> URL? {
        struct R: Decodable { let publicUrl: URL }
        guard on else { _ = try await send("DELETE", "/pages/\(seg(id))/public-link"); return nil }
        return try await get(R.self, "PUT", "/pages/\(seg(id))/public-link").publicUrl
    }

    func emails(query: String) async throws -> [String] {
        struct R: Decodable { let emails: [String] }
        return try await get(R.self, "/emails", query: [URLQueryItem(name: "q", value: query)]).emails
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
