import Foundation

struct User: Codable, Hashable {
    let id: Int64
    let email: String
    let name: String
    let avatarUrl: String?
    let isAdmin: Bool
}

struct Person: Codable, Hashable {
    let email: String
    let name: String
    var display: String { name.isEmpty ? email : name }
}

enum Role: String, Codable { case owner, editor, viewer }
enum Visibility: String, Codable { case `private`, shared, team }

enum PageTab: String, CaseIterable, Identifiable {
    case mine, shared, team, trash
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mine: "Mine"
        case .shared: "Shared"
        case .team: "Team"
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

    /// Known formats only, so an unknown one never gets a menu item.
    var exportFormats: [String] { (exports ?? []).filter { ["pdf", "png"].contains($0) } }

    var thumbKey: String { "\(id)@\(version)@\(thumbRev ?? 0)" }

    var canEdit: Bool { role != .viewer && deletedAt == nil }

    var kindLabel: String? {
        switch kind {
        case "board": "Whiteboard"
        case "sheet": "Sheet"
        case "design": "Design"
        default: nil
        }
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

/// `GET /pages/{id}`: the page fields plus the signed frame URL at the top level.
struct PageDetail: Decodable {
    let page: Page
    let frameUrl: URL
    let refreshAfterMs: Int

    private enum CodingKeys: String, CodingKey { case frameUrl, refreshAfterMs }

    init(from decoder: Decoder) throws {
        page = try Page(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frameUrl = try c.decode(URL.self, forKey: .frameUrl)
        refreshAfterMs = try c.decode(Int.self, forKey: .refreshAfterMs)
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
