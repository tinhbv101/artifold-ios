#if DEBUG
import Foundation
import UIKit
import WebKit

/// In-memory `/api/v1` for running the app without a backend (`-ArtifoldMock YES`).
enum MockServer {
    static let baseURL = URL(string: "https://mock.artifold.test")!
    static let contentScheme = "artifold-mock"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "ArtifoldMock") }

    private static let me = #"{"id":1,"email":"linh@example.com","name":"Linh Tran","avatar_url":"","is_admin":true}"#

    private struct Note { let id: Int; let kind, page, actor, ref, at: String }
    private static let notes: [Note] = [
        .init(id: 4, kind: "mention", page: "p-mockups", actor: "Minh Pham", ref: "tth1", at: "2026-12-11T01:40:00Z"),
        .init(id: 3, kind: "comment", page: "p-roadmap", actor: "Minh Pham", ref: "c1", at: "2026-12-11T00:10:00Z"),
        .init(id: 2, kind: "share", page: "p-retro", actor: "", ref: "", at: "2026-12-10T16:00:00Z"),
        .init(id: 1, kind: "reply", page: "p-roadmap", actor: "An Vo", ref: "c2", at: "2026-12-09T10:00:00Z"),
    ]
    nonisolated(unsafe) private static var readNotes: Set<Int> = [1]
    private static var unread: Int { notes.filter { !readNotes.contains($0.id) }.count }

    private static func notesJSON() -> String {
        notes.map { n in
            let title = pages.first { $0.id == n.page }?.title ?? ""
            return #"{"id":\#(n.id),"kind":"\#(n.kind)","page_id":"\#(n.page)","page_title":"\#(title)","actor_name":"\#(n.actor)","ref":"\#(n.ref)","created_at":"\#(n.at)","read":\#(readNotes.contains(n.id))}"#
        }.joined(separator: ",")
    }

    private struct Fixture { let id, title, owner, ownerName, role, visibility, updated: String; let version: Int; let pinned: Bool; let tab: String; var kind: String? = nil }
    nonisolated(unsafe) private static var pages: [Fixture] = [
        .init(id: "p-roadmap", title: "Q1 roadmap", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "team", updated: "2026-12-07T08:30:00Z", version: 4, pinned: true, tab: "mine"),
        .init(id: "p-metrics", title: "Weekly metrics", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "shared", updated: "2026-12-06T16:05:12.5Z", version: 7, pinned: false, tab: "mine"),
        .init(id: "p-onboard", title: "Onboarding guide", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "private", updated: "2026-12-04T10:00:00Z", version: 2, pinned: false, tab: "mine"),
        .init(id: "p-retro", title: "Sprint 48 retro", owner: "minh@example.com", ownerName: "Minh Pham", role: "editor", visibility: "shared", updated: "2026-12-05T09:12:00Z", version: 3, pinned: false, tab: "shared"),
        .init(id: "p-design", title: "Paper design tokens", owner: "an@example.com", ownerName: "An Vo", role: "viewer", visibility: "team", updated: "2026-12-03T14:40:00Z", version: 5, pinned: false, tab: "team"),
        .init(id: "p-board", title: "Launch brainstorm", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "team", updated: "2026-12-07T07:00:00Z", version: 1, pinned: false, tab: "mine", kind: "board"),
        .init(id: "p-sheet", title: "Budget 2027", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "shared", updated: "2026-12-06T11:00:00Z", version: 1, pinned: false, tab: "mine", kind: "sheet"),
        .init(id: "p-mockups", title: "App mockups", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "private", updated: "2026-12-05T15:00:00Z", version: 1, pinned: false, tab: "mine", kind: "design"),
        .init(id: "p-old", title: "Old launch checklist", owner: "linh@example.com", ownerName: "Linh Tran", role: "owner", visibility: "private", updated: "2026-11-20T08:00:00Z", version: 1, pinned: false, tab: "trash"),
    ]

    private static func pageJSON(_ p: Fixture) -> String {
        let trashed = p.tab == "trash"
        // Like the server: live pages have no thumbnail, and only sheets export.
        let thumb = trashed || p.kind != nil ? "null" : "\"\(baseURL)/thumbs/\(p.id).jpg?sig=mock\""
        let export = p.kind == "sheet" && !trashed ? "\"\(baseURL)/api/v1/pages/\(p.id)/export.xlsx\"" : "null"
        let kind = p.kind.map { #","kind":"\#($0)""# } ?? ""
        // Like the server: plain pages export PDF and PNG, boards and sheets PNG, designs PDF.
        let exports = trashed ? "" : p.kind == nil ? #""pdf","png""# : p.kind == "design" ? #""pdf""# : #""png""#
        return """
        {"id":"\(p.id)","title":"\(p.title)","version":\(p.version),"owner":{"email":"\(p.owner)","name":"\(p.ownerName)"},\
        "role":"\(p.role)","visibility":"\(p.visibility)","pinned":\(p.pinned),\
        "deleted_at":\(trashed ? "\"2026-12-01T00:00:00Z\"" : "null"),"updated_at":"\(p.updated)","thumb_url":\(thumb),"export_url":\(export),"exports":[\(exports)]\(kind)}
        """
    }

    private static func detailJSON(_ p: Fixture) -> String {
        String(pageJSON(p).dropLast()) + #","frame_url":"\#(contentScheme)://content/\#(p.id)/index.html","refresh_after_ms":600000}"#
    }

    static func respond(_ req: URLRequest) -> (Int, Data) {
        let path = req.url!.path.replacingOccurrences(of: "/api/v1", with: "")
        let method = req.httpMethod ?? "GET"
        let parts = path.split(separator: "/").map(String.init)
        let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func ok(_ s: String) -> (Int, Data) { (200, Data(s.utf8)) }
        let none: (Int, Data) = (204, Data())

        switch (method, parts.first ?? "") {
        case ("POST", "auth"): return ok(#"{"token":"mock-token","user":\#(me)}"#)
        case ("DELETE", "auth"): return none
        case ("GET", "me"): return ok(String(me.dropLast()) + #","unread":\#(unread),"push":[]}"#)
        case ("GET", "notifications"): return ok(#"{"items":[\#(notesJSON())],"unread":\#(unread)}"#)
        case ("POST", "notifications"):
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as? [String: Any]) ?? [:]
            if body["all"] as? Bool == true { readNotes.formUnion(notes.map(\.id)) }
            readNotes.formUnion(body["ids"] as? [Int] ?? [])
            if let page = body["page_id"] as? String { readNotes.formUnion(notes.filter { $0.page == page }.map(\.id)) }
            return ok(#"{"unread":\#(unread)}"#)
        case (_, "push"): return none
        case ("GET", "tags"): return ok(#"{"tags":[{"name":"q1","count":2},{"name":"design","count":1}]}"#)
        case ("GET", "folders"): return ok(#"{"folders":[{"id":1,"name":"Planning","parent_id":null,"can_manage":true},{"id":2,"name":"2027","parent_id":1,"can_manage":true}]}"#)
        case ("GET", "views"): return ok(#"{"views":[{"id":1,"name":"Boards","query":"kind=board&tab=all"}]}"#)
        case ("GET", "emails"): return ok(#"{"emails":["minh@example.com","an@example.com","quynh@example.com"]}"#)
        case ("GET", "keys"): return ok(#"{"keys":[{"id":3,"name":"Work laptop","prefix":"ak_7f3a","created_at":"2026-11-02T08:00:00Z","last_used_at":"2026-12-07T07:55:00Z"}]}"#)
        case ("POST", "keys"): return ok(#"{"key":"ak_mock_shown_once_9c1e","item":{"id":4,"name":"Phone","prefix":"ak_9c1e","created_at":"2026-12-07T09:00:00Z","last_used_at":null}}"#)
        case ("GET", "admin"): return ok(#"{"admin_email":"linh@example.com","allowed":[{"email":"linh@example.com","added_at":"2026-10-01T00:00:00Z"},{"email":"minh@example.com","added_at":"2026-10-02T00:00:00Z"},{"email":"an@example.com","added_at":"2026-10-03T00:00:00Z"}]}"#)
        case (_, "keys"), (_, "admin"): return none
        case ("GET", "thumbs"): return (200, thumbnail(for: parts.dropFirst().first.map { String($0.dropLast(4)) } ?? ""))
        case (_, "pages"): break
        default: return (404, Data(#"{"error":"not found"}"#.utf8))
        }

        if parts.count == 1 {
            if method == "POST" { return ok(pageJSON(pages[2])) }
            let tab = query.first { $0.name == "tab" }?.value ?? "mine"
            let q = (query.first { $0.name == "q" }?.value ?? "").lowercased()
            let kind = query.first { $0.name == "kind" }?.value
            let list = pages.filter { (tab == "all" ? $0.tab != "trash" : $0.tab == tab) && (q.isEmpty || $0.title.lowercased().contains(q))
                && (kind == nil || $0.kind == kind || (kind == "plain" && $0.kind == nil)) }
                .sorted { $0.pinned && !$1.pinned }
            return ok(#"{"pages":[\#(list.map(pageJSON).joined(separator: ","))],"unread":\#(unread)}"#)
        }
        guard let i = pages.firstIndex(where: { $0.id == parts[1] }) else { return (404, Data(#"{"error":"page not found"}"#.utf8)) }
        let p = pages[i]
        switch (method, parts.count > 2 ? parts[2] : "") {
        case ("GET", ""): return ok(detailJSON(p))
        case ("GET", "frame-url"): return ok(#"{"url":"\#(contentScheme)://content/\#(p.id)/index.html","refresh_after_ms":600000}"#)
        case (_, "pin"):
            pages[i] = Fixture(id: p.id, title: p.title, owner: p.owner, ownerName: p.ownerName, role: p.role, visibility: p.visibility, updated: p.updated, version: p.version, pinned: method == "PUT", tab: p.tab, kind: p.kind)
            return none
        case ("GET", "versions"):
            let vs = (1...p.version).reversed().map { v in
                #"{"version":\#(v),"created_at":"2026-12-0\#(min(v, 7))T08:00:00Z","created_by":"\#(p.owner)","frame_url":"\#(contentScheme)://content/\#(p.id)/index.html?v=\#(v)"}"#
            }
            return ok(#"{"versions":[\#(vs.joined(separator: ","))]}"#)
        case ("GET", "export.xlsx"), ("GET", "export.pdf"), ("GET", "export.png"): return ok("mock export bytes")
        case ("GET", "comments"):
            return ok(#"""
            {"comments":[{"id":1,"body":"Can we move the API work to week 2?","created_at":"2026-12-06T09:00:00Z","author":{"email":"minh@example.com","name":"Minh Pham"},"can_delete":true},
            {"id":2,"body":"Done, updated in v4.","created_at":"2026-12-07T08:31:00Z","author":{"email":"linh@example.com","name":"Linh Tran"},"can_delete":true}]}
            """#)
        case ("POST", "comments"):
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as? [String: String])?["body"] ?? ""
            let escaped = String(data: try! JSONEncoder().encode(body), encoding: .utf8)!
            return ok(#"{"id":\#(Int.random(in: 10...9999)),"body":\#(escaped),"created_at":"2026-12-07T09:10:00Z","author":{"email":"linh@example.com","name":"Linh Tran"},"can_delete":true}"#)
        case ("GET", "sharing"):
            return ok(#"{"shares":[{"email":"minh@example.com","role":"editor"},{"email":"an@example.com","role":"viewer"}],"team_role":"viewer","public_url":"https://app.example.com/p/Xk29fQ"}"#)
        case ("PUT", "public-link"): return ok(#"{"public_url":"https://app.example.com/p/Xk29fQ"}"#)
        case ("POST", _), ("PATCH", _): return ok(pageJSON(p))
        default: return none
        }
    }

    /// Server-style 480x360 JPEG in the page's hue.
    static func thumbnail(for id: String) -> Data {
        let hue = CGFloat(id.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) & 0xffff } % 360) / 360
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 480, height: 360), format: format).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor(red: 1, green: 0.99, blue: 0.976, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 360))
            UIColor(hue: hue, saturation: 0.3, brightness: 0.93, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 110))
            UIColor(red: 0.725, green: 0.306, blue: 0.157, alpha: 1).setFill()
            for i in 0..<5 { ctx.fill(CGRect(x: 30, y: 150 + i * 40, width: 120 + (i * 37 + Int(hue * 360)) % 280, height: 10)) }
        }
    }

    /// Sample page content for the mock frame URLs.
    static func html(for id: String) -> String {
        let title = pages.first { $0.id == id }?.title ?? "Page"
        let hue = id.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) & 0xffff } % 360
        let rows = ["Content API", "iOS app", "Android app", "Public links", "Search"].enumerated().map { i, name in
            "<tr><td>\(name)</td><td><div class=bar style='width:\(30 + (i * 37 + hue) % 65)%'></div></td><td>\(["Done", "In progress", "Next", "Done", "Later"][i])</td></tr>"
        }.joined()
        return """
        <!DOCTYPE html><html><head><meta name=viewport content="width=device-width,initial-scale=1">
        <style>body{margin:0;font:16px -apple-system,sans-serif;background:#fffdf9;color:#2b2622}
        header{padding:28px 22px;background:hsl(\(hue),45%,88%)}h1{font-family:'New York',Georgia,serif;margin:0 0 6px;font-size:30px}
        main{padding:20px 22px}.cards{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-bottom:20px}
        .card{border:1px solid #e6dccd;border-radius:12px;padding:14px;background:#f7f3ec}.n{font-size:26px;font-weight:700;color:#b94e28}
        table{width:100%;border-collapse:collapse}td{padding:10px 4px;border-bottom:1px solid #e6dccd;font-size:14px}
        .bar{height:8px;border-radius:4px;background:#b94e28}a{color:#b94e28}</style></head><body>
        <header><h1>\(title)</h1><div>Published from Claude Code · December 2026</div></header>
        <main><div class=cards><div class=card><div class=n>\(12 + hue % 30)</div>open items</div><div class=card><div class=n>\(60 + hue % 35)%</div>complete</div></div>
        <table>\(rows)</table><p>See the <a href="https://example.com/spec">full spec</a> for details.</p>
        <p id=hash style="font:13px monospace"></p></main>
        <script>const show = () => hash.textContent = location.hash ? 'Opened at ' + location.hash : ''; show(); addEventListener('hashchange', show)</script></body></html>
        """
    }
}

/// Serves `artifold-mock://content/<id>/…` to the web views in mock mode.
final class MockContentHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let id = url.pathComponents.dropFirst().first ?? ""
        let data = Data(MockServer.html(for: id).utf8)
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
#endif
