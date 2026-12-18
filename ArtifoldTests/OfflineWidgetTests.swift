import XCTest
@testable import Artifold

final class OfflineWidgetTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func write(_ store: OfflineStore, _ id: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: store.archive(id))
    }

    func testOfflineKeepsNewest() throws {
        var clock = 0.0
        let store = OfflineStore(dir: dir, max: 3) { Date(timeIntervalSince1970: clock) }
        for i in 1...4 {
            clock = Double(i)
            try write(store, "p\(i)", "arch \(i)")
            store.saved("p\(i)", title: "Trang \(i)")
        }
        XCTAssertEqual(store.entries().map(\.id), ["p4", "p3", "p2"])
        XCTAssertNil(store.find("p1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.archive("p1").path))
        clock = 9
        store.saved("p2", title: "Trang 2 mới")
        XCTAssertEqual(store.entries().map(\.id), ["p2", "p4", "p3"])
        XCTAssertEqual(store.entries().first?.title, "Trang 2 mới")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.find("p2")), encoding: .utf8), "arch 2")
    }

    func testOfflineRemoveAndClear() throws {
        let store = OfflineStore(dir: dir)
        try write(store, "a", "x")
        store.saved("a", title: "A")
        try write(store, "b", "y")
        store.saved("b", title: "B")
        store.remove("a")
        XCTAssertNil(store.find("a"))
        XCTAssertEqual(store.entries().map(\.id), ["b"])
        store.clear()
        XCTAssertTrue(store.entries().isEmpty)
        XCTAssertNil(store.find("b"))
    }

    func testNetworkFailureDetection() {
        XCTAssertTrue(isNetworkFailure(URLError(.notConnectedToInternet)))
        XCTAssertTrue(isNetworkFailure(URLError(.timedOut)))
        XCTAssertFalse(isNetworkFailure(URLError(.cancelled)))
        XCTAssertFalse(isNetworkFailure(APIError.server(status: 404, message: "x")))
    }

    func testOfflineSavedWithoutFileIsIgnored() {
        let store = OfflineStore(dir: dir)
        store.saved("ghost", title: "G")
        XCTAssertTrue(store.entries().isEmpty)
    }

    func testOfflineArchiveNameIsSafe() {
        let store = OfflineStore(dir: dir)
        XCTAssertEqual(store.archive("../../etc/passwd").deletingLastPathComponent().standardizedFileURL.path,
                       dir.standardizedFileURL.path)
    }

    private func page(_ id: String, pinned: Bool, kind: String? = nil, trashed: Bool = false) -> Page {
        Page(id: id, title: "T \(id)", version: 1, owner: Person(email: "a@x.test", name: ""), role: .owner, visibility: .team,
             pinned: pinned, deletedAt: trashed ? Date() : nil, updatedAt: Date(), thumbUrl: nil, exportUrl: nil, kind: kind,
             thumbRev: nil, exports: nil, tags: nil, folderId: nil)
    }

    func testWidgetTakesFourPinnedLivePages() {
        let pins = widgetPins([
            page("a", pinned: true, kind: "board"), page("b", pinned: false), page("c", pinned: true, trashed: true),
            page("d", pinned: true), page("e", pinned: true, kind: "doc"), page("f", pinned: true, kind: "sheet"), page("g", pinned: true),
        ])
        XCTAssertEqual(pins.map(\.id), ["a", "d", "e", "f"])
        XCTAssertEqual(pins[0].kind, "board")
        XCTAssertNil(pins[1].kind)
        XCTAssertEqual(pins[0].title, "T a")
    }

    func testSharedStoreRoundTripsAndClears() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
        let store = SharedStore(defaults: defaults)
        XCTAssertEqual(store.widget, WidgetState())
        let s = WidgetState(signedIn: true, pins: [WidgetPin(id: "a", title: "A", kind: "board")])
        store.widget = s
        store.baseURL = URL(string: "https://app.example.test")
        XCTAssertEqual(SharedStore(defaults: defaults).widget, s)
        XCTAssertEqual(SharedStore(defaults: defaults).baseURL?.host(), "app.example.test")
        defaults.set(Data("{bad".utf8), forKey: "widget")
        XCTAssertEqual(store.widget, WidgetState())
    }

    func testPageDeepLink() {
        XCTAssertEqual(pageLink("p 1/x").absoluteString, "artifold://page/p%201%2Fx")
        XCTAssertEqual(pageID(from: pageLink("p 1/x")), "p 1/x")
        XCTAssertEqual(pageID(from: URL(string: "artifold://page/abc")!), "abc")
        XCTAssertNil(pageID(from: URL(string: "artifold://auth?code=1")!))
        XCTAssertNil(pageID(from: URL(string: "https://page/abc")!))
        XCTAssertNil(pageID(from: URL(string: "artifold://page/")!))
        XCTAssertNil(pageID(from: URL(string: "artifold://page/" + String(repeating: "a", count: 200))!))
    }
}

final class KeychainGroupTests: XCTestCase {
    func testTokenRoundTripsInSharedGroup() {
        let group = Bundle.main.object(forInfoDictionaryKey: "ArtifoldKeychainGroup") as? String
        XCTAssertNotNil(group)
        let store = KeychainTokenStore(service: "app.artifold.tests")
        store.token = "t1"
        XCTAssertEqual(store.token, "t1")
        store.moveToSharedGroup()
        XCTAssertEqual(KeychainTokenStore(service: "app.artifold.tests", group: nil).token, "t1")
        store.token = nil
        XCTAssertNil(store.token)
    }
}
