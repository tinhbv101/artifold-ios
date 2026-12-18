import XCTest
@testable import Artifold

@MainActor
final class OrganizeTests: XCTestCase {
    private var api: APIClient!
    private var seen: [URLRequest] = []

    override func setUp() {
        api = APIClient(baseURL: URL(string: "https://example.test")!, tokens: MemoryTokenStore(token: "tok"),
                        session: StubURLProtocol.session())
        seen = []
    }

    override func tearDown() { StubURLProtocol.handler = nil }

    private func stub(_ bodies: [String]) {
        var left = bodies
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            return (200, Data(left.removeFirst().utf8))
        }
    }

    private let page = #"{"id":"p1","title":"T","version":1,"owner":{"email":"a@x.test","name":"An"},"role":"owner","visibility":"team","pinned":true,"deleted_at":null,"updated_at":"2026-12-07T08:30:00Z","thumb_url":null"#

    func testDecodesTagsFolderAndDocKind() async throws {
        stub([#"{"pages":[\#(page),"tags":["kế hoạch","q4"],"folder_id":7,"kind":"doc"},\#(page)}]}"#])
        let pages = try await api.pageList(filter: PageFilter()).pages
        XCTAssertEqual(pages[0].tags, ["kế hoạch", "q4"])
        XCTAssertEqual(pages[0].folderId, 7)
        XCTAssertEqual(pages[0].kindLabel, "Doc")
        XCTAssertEqual(pages[1].tags ?? [], [])
        XCTAssertNil(pages[1].folderId)
        XCTAssertEqual(kindSymbol("doc"), "doc.text")
    }

    func testFilterBuildsQuery() async throws {
        stub([#"{"pages":[]}"#])
        _ = try await api.pageList(filter: PageFilter(tab: .all, q: "ke hoach", kind: "plain", tag: "q4", folder: 3))
        XCTAssertEqual(seen[0].url!.query, "tab=all&q=ke%20hoach&kind=plain&tag=q4&folder=3")
    }

    func testReservedCharactersInQueryArePercentEncoded() async throws {
        stub([#"{"pages":[]}"#, #"{"emails":[]}"#])
        _ = try await api.pageList(filter: PageFilter(q: "c++ a&b=c/d#e?é", tag: "x+y"))
        XCTAssertEqual(seen[0].url!.query, "tab=mine&q=c%2B%2B%20a%26b%3Dc%2Fd%23e%3F%C3%A9&tag=x%2By")
        _ = try await api.emails(query: "a+b@x.test")
        XCTAssertEqual(seen[1].url!.query, "q=a%2Bb%40x.test")
        XCTAssertEqual(PageFilter.parse(PageFilter(q: "c++ a&b").encoded).q, "c++ a&b")
    }

    func testSavedViewQueryRoundTripsWithUnknownFields() async throws {
        let f = PageFilter.parse("folder=2&kind=board&owner=a%40x.test&tab=team&updated_from=2026-12-01")
        XCTAssertEqual(f.tab, .team)
        XCTAssertEqual(f.kind, "board")
        XCTAssertEqual(f.folder, 2)
        stub([#"{"pages":[]}"#])
        _ = try await api.pageList(filter: f)
        let items = URLComponents(url: seen[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.map(\.name), ["tab", "kind", "folder", "owner", "updated_from"])
        XCTAssertEqual(items.first { $0.name == "owner" }?.value, "a@x.test")
        XCTAssertEqual(PageFilter.parse(f.encoded), f)
    }

    func testFilterParseIgnoresBadValues() {
        let f = PageFilter.parse("tab=nope&folder=x&kind=")
        XCTAssertEqual(f.tab, .mine)
        XCTAssertNil(f.folder)
        XCTAssertNil(f.kind)
        XCTAssertFalse(f.narrowed)
        XCTAssertEqual(PageFilter.parse("q=ke+hoach&tag=k%E1%BA%BF").q, "ke hoach")
        XCTAssertEqual(PageFilter.parse("q=ke+hoach&tag=k%E1%BA%BF").tag, "kế")
        XCTAssertEqual(PageFilter.parse("q=%ZZ%&tab=all").tab, .all)
    }

    func testDecodesFacets() async throws {
        stub([
            #"{"tags":[{"name":"q4","count":3}]}"#,
            #"{"folders":[{"id":1,"name":"Dự án","parent_id":null,"can_manage":true},{"id":2,"name":"Con","parent_id":1,"can_manage":false}]}"#,
            #"{"views":[{"id":5,"name":"Bảng của tôi","query":"kind=board&tab=mine"}]}"#,
        ])
        let tags = try await api.tags()
        XCTAssertEqual(tags, [Tag(name: "q4", count: 3)])
        let folders = try await api.folders()
        XCTAssertEqual(folders[1].parentId, 1)
        XCTAssertNil(folders[0].parentId)
        let views = try await api.views()
        XCTAssertEqual(views[0].query, "kind=board&tab=mine")
        XCTAssertEqual(seen.map(\.url!.path), ["/api/v1/tags", "/api/v1/folders", "/api/v1/views"])
        XCTAssertEqual(childFolders(folders, of: nil).map(\.id), [1])
        XCTAssertEqual(childFolders(folders, of: 1).map(\.id), [2])
    }
}
