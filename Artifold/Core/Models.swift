import Foundation

struct User: Codable, Hashable {
    let id: Int64
    let email: String
    let name: String
    let avatarUrl: String?
    let isAdmin: Bool
    /// Only `GET /me` carries these; push lists the providers the server has on ("fcm", "apns").
    var unread: Int?
    var push: [String]?
}

struct Person: Codable, Hashable {
    let email: String
    let name: String
    var display: String { name.isEmpty ? email : name }
}

enum Role: String, Codable { case owner, editor, viewer }
enum Visibility: String, Codable { case `private`, shared, team }

enum PageTab: String, CaseIterable, Identifiable {
    case mine, shared, team, all, trash
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mine: "Mine"
        case .shared: "Shared"
        case .team: "Team"
        case .all: "All"
        case .trash: "Trash"
        }
    }
}

struct Page: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let version: Int
    let owner: Person
    let role: Role
    let visibility: Visibility
    let pinned: Bool
    let deletedAt: Date?
    let updatedAt: Date
    let thumbUrl: URL?
    /// .xlsx download, sheets only.
    let exportUrl: URL?
    /// Live kind: "board", "sheet" or "design"; absent for a plain page.
    let kind: String?
    /// Unix seconds of the thumbnail file; changes on every re-render, absent from older servers.
    let thumbRev: Int64?
    /// Formats `export.{pdf|png}` serves; absent from older servers, empty when exports are off.
    let exports: [String]?
    let tags: [String]?
    let folderId: Int64?

    /// Known formats only, so an unknown one never gets a menu item.
    var exportFormats: [String] { (exports ?? []).filter { ["pdf", "png"].contains($0) } }

    var thumbKey: String { "\(id)@\(version)@\(thumbRev ?? 0)" }

    var canEdit: Bool { role != .viewer && deletedAt == nil }

    var kindLabel: String? {
        switch kind {
        case "board": "Whiteboard"
        case "sheet": "Sheet"
        case "design": "Design"
        case "doc": "Doc"
        case "tasks": "Tasks"
        case "form": "Form"
        case "dashboard": "Dashboard"
        case "db": "Database"
        default: nil
        }
    }
}

struct Tag: Decodable, Hashable {
    let name: String
    let count: Int
}

struct Folder: Decodable, Hashable, Identifiable {
    let id: Int64
    let name: String
    let parentId: Int64?
    let canManage: Bool
}

func childFolders(_ folders: [Folder], of parent: Int64?) -> [Folder] { folders.filter { $0.parentId == parent } }

struct SavedView: Decodable, Hashable, Identifiable {
    let id: Int64
    let name: String
    let query: String
}

let pageKinds: [(wire: String, label: String)] = [
    ("board", "Whiteboard"), ("sheet", "Sheet"), ("design", "Design"), ("doc", "Doc"), ("tasks", "Tasks"), ("form", "Form"),
    ("dashboard", "Dashboard"), ("db", "Database"),
    ("plain", "Plain page"),
]

private let queryValueAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

func encodeQuery(_ items: [URLQueryItem]) -> String {
    func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? "" }
    return items.map { enc($0.name) + "=" + enc($0.value ?? "") }.joined(separator: "&")
}

struct PageFilter: Hashable {
    var tab: PageTab = .mine
    var q = ""
    var kind: String?
    var tag: String?
    var folder: Int64?
    var extra: [String: String] = [:]

    var narrowed: Bool { kind != nil || tag != nil || folder != nil || !extra.isEmpty }

    var queryItems: [URLQueryItem] {
        var out = [URLQueryItem(name: "tab", value: tab.rawValue)]
        let text = q.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { out.append(URLQueryItem(name: "q", value: text)) }
        if let kind { out.append(URLQueryItem(name: "kind", value: kind)) }
        if let tag { out.append(URLQueryItem(name: "tag", value: tag)) }
        if let folder { out.append(URLQueryItem(name: "folder", value: String(folder))) }
        out += extra.keys.sorted().map { URLQueryItem(name: $0, value: extra[$0]) }
        return out
    }

    var encoded: String { encodeQuery(queryItems) }

    static func parse(_ query: String) -> PageFilter {
        let c = URLComponents(string: "?" + query.replacingOccurrences(of: "+", with: "%20"))
        var values: [String: String] = [:]
        for item in c?.queryItems ?? [] {
            if let v = item.value, !v.trimmingCharacters(in: .whitespaces).isEmpty, values[item.name] == nil { values[item.name] = v }
        }
        let own: Set = ["tab", "q", "kind", "tag", "folder"]
        return PageFilter(tab: values["tab"].flatMap(PageTab.init(rawValue:)) ?? .mine, q: values["q"] ?? "",
                          kind: values["kind"], tag: values["tag"], folder: values["folder"].flatMap { Int64($0) },
                          extra: values.filter { !own.contains($0.key) })
    }
}

/// Title-based file name for an export; the title may hold path characters.
func exportFilename(title: String, ext: String = "xlsx") -> String {
    let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return (name.isEmpty ? (ext == "xlsx" ? "Sheet" : "Page") : name) + "." + ext
}

/// File name from Content-Disposition: RFC 5987 `filename*` first, then the ASCII `filename`.
func dispositionFilename(_ header: String?) -> String? {
    var plain: String?
    for part in (header ?? "").split(separator: ";") {
        let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard kv.count == 2 else { continue }
        let value = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        switch kv[0].lowercased() {
        case "filename*":
            if let r = value.range(of: "''"), let name = value[r.upperBound...].removingPercentEncoding, !name.isEmpty { return name }
        case "filename" where !value.isEmpty: plain = value
        default: break
        }
    }
    return plain
}

/// A downloaded export; `name` is the server's, when it sent one.
struct ExportFile {
    let name: String?
    let data: Data
}

struct PageFrame: Equatable {
    let url: URL
    let version: Int
    let kind: String?
    let shell: Bool
}

/// `GET /pages/{id}`: the page fields plus the signed frame URL at the top level.
struct PageDetail: Decodable {
    let page: Page
    let frameUrl: URL
    let refreshAfterMs: Int
    let shell: Bool

    var frame: PageFrame { PageFrame(url: frameUrl, version: page.version, kind: page.kind, shell: shell) }

    private enum CodingKeys: String, CodingKey { case frameUrl, refreshAfterMs, shell }

    init(from decoder: Decoder) throws {
        page = try Page(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frameUrl = try c.decode(URL.self, forKey: .frameUrl)
        refreshAfterMs = try c.decode(Int.self, forKey: .refreshAfterMs)
        shell = try c.decodeIfPresent(Bool.self, forKey: .shell) ?? false
    }
}

struct FrameURL: Decodable {
    let url: URL
    let refreshAfterMs: Int
}

struct Version: Decodable, Hashable, Identifiable {
    let version: Int
    let createdAt: Date
    let createdBy: String
    let frameUrl: URL
    var id: Int { version }
}

struct Comment: Decodable, Hashable, Identifiable {
    let id: Int64
    let body: String
    let createdAt: Date
    let author: Person
    let canDelete: Bool
}

struct Share: Codable, Hashable {
    let email: String
    let role: String
}

struct Sharing: Decodable {
    let shares: [Share]
    let teamRole: String
    let publicUrl: URL?
}

struct APIKey: Decodable, Hashable, Identifiable {
    let id: Int64
    let name: String
    let prefix: String
    let createdAt: Date
    let lastUsedAt: Date?
    let revokedAt: Date?
}

struct NewKey: Decodable {
    let key: String
    let item: APIKey
}

struct Member: Decodable, Hashable, Identifiable {
    let email: String
    let addedAt: Date?
    var id: String { email }
}

struct Members: Decodable {
    let allowed: [Member]
    let adminEmail: String
}

struct TokenResponse: Decodable {
    let token: String
    let user: User
}

struct UploadFile {
    let path: String
    let data: Data
}

/// Like the web: only plain pages swap in a fresh signed URL; live pages keep their stream on a live token.
func needsFreshFrame(kind: String?, elapsed: TimeInterval, refreshAfter: TimeInterval) -> Bool {
    kind == nil && elapsed > refreshAfter
}

/// `GET /pages` also returns the unread notification count.
struct PageList: Decodable {
    let pages: [Page]
    let unread: Int?
}

/// One row of `GET /notifications`; not named Notification so Foundation's type stays visible.
struct ActivityItem: Decodable, Hashable, Identifiable {
    let id: Int64
    let kind: String
    let pageId: String
    let pageTitle: String
    let actorName: String
    let ref: String
    let createdAt: Date
    let read: Bool

    var line: String {
        let actor = actorName.trimmingCharacters(in: .whitespaces)
        let someone = actor.isEmpty ? "Someone" : actorName
        switch kind {
        case "assign": return "\(someone) assigned you a task in \(pageTitle)"
        case "due": return "A task of yours is due soon in \(pageTitle)"
        case "review_request": return "\(someone) asked you to review \(pageTitle)"
        case "review_decision": return "\(someone) answered your review request on \(pageTitle)"
        case "suggest": return "\(someone) suggested an edit in \(pageTitle)"
        case "version": return "\(someone) published a new version of \(pageTitle)"
        case "audience": return "\(someone) widened access on the parent page, so more people can open \(pageTitle)"
        case "retention": return "\(pageTitle) moves to the trash on \(ref) because it has not been edited for a long time"
        case "automation": return "Automation: \(ref.dropFirst())" + (pageTitle.isEmpty ? "" : " \u{2014} \(pageTitle)")
        case "mention": return "\(someone) mentioned you in \(pageTitle)"
        case "reply": return "\(someone) replied to a comment in \(pageTitle)"
        case "share": return "\(someone) shared \(pageTitle) with you"
        default: return "\(someone) commented in \(pageTitle)"
        }
    }

    var symbol: String? {
        switch kind {
        case "assign": "person.badge.clock"
        case "due": "calendar.badge.clock"
        case "review_request": "checkmark.bubble"
        case "review_decision": "checkmark.seal"
        case "suggest": "square.and.pencil"
        case "version": "square.and.arrow.up"
        case "audience": "person.badge.plus"
        case "retention": "trash"
        case "automation": "bolt"
        default: nil
        }
    }
}

enum Snooze: String, CaseIterable {
    case hour = "1h", tomorrow, nextWeek = "next_week"

    var label: String {
        switch self {
        case .hour: "Snooze for 1 hour"
        case .tomorrow: "Snooze until tomorrow morning"
        case .nextWeek: "Snooze until Monday morning"
        }
    }
}

enum Watch: String, CaseIterable {
    case follow = "watch", mute, normal = "default"

    var label: String {
        switch self {
        case .follow: "Follow this page"
        case .mute: "Mute this page"
        case .normal: "Default notifications"
        }
    }

    var symbol: String {
        switch self {
        case .follow: "bell.badge"
        case .mute: "bell.slash"
        case .normal: "bell"
        }
    }

    var done: String {
        switch self {
        case .follow: "You now follow this page."
        case .mute: "This page is muted."
        case .normal: "This page is back to default notifications."
        }
    }
}

struct ActivityFeed: Decodable {
    let items: [ActivityItem]
    let unread: Int
}

struct ActivityPage {
    var items: [ActivityItem] = []
    var hasMore = true
    var before: Int64? { items.last?.id }

    func plus(_ page: [ActivityItem], limit: Int) -> ActivityPage {
        var seen = Set(items.map(\.id))
        return ActivityPage(items: items + page.filter { seen.insert($0.id).inserted }, hasMore: page.count >= limit)
    }
}

func reloadFeed(want: Int, limit: Int, fetch: (Int64?) async throws -> ActivityFeed) async throws -> (ActivityPage, Int) {
    var feed = ActivityPage()
    var unread = 0
    repeat {
        let next = try await fetch(feed.before)
        feed = feed.plus(next.items, limit: limit)
        unread = next.unread
    } while feed.hasMore && feed.items.count < want
    return (feed, unread)
}

/// `t<thread>` opens that design thread, `c<id>` the page comments, `k<card>` a task card, `r<round>` the review;
/// anything else opens the page.
func refFragment(_ ref: String?) -> String? {
    guard let ref else { return nil }
    let id = ref.dropFirst()
    // Same id rule as the live runtimes, so nothing else can ride into the fragment.
    let validID = (1...40).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.~:@+-".contains($0)) }
    if ref.hasPrefix("t"), validID { return "thread=" + id }
    if ref.hasPrefix("k"), validID { return "card=" + id }
    if ref.hasPrefix("r"), !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) { return "review" }
    return ref.hasPrefix("c") ? "comments" : nil
}

/// The frame URL with the deep-link fragment; `comments` opens the sheet instead.
func withFragment(_ url: URL, _ fragment: String?) -> URL {
    guard let fragment, fragment != "comments", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    c.fragment = fragment
    return c.url ?? url
}

/// The page a tapped APNs payload points at; `page_id` and `ref` sit at the top level.
func pushRoute(_ info: [AnyHashable: Any]) -> PageRoute? {
    guard let id = info["page_id"] as? String else { return nil }
    return PageRoute(id: id, fragment: refFragment(info["ref"] as? String))
}

/// A page to open, with the fragment a notification asked for. An empty id is a note about the account.
struct PageRoute: Hashable {
    let id: String
    var fragment: String? = nil
}
