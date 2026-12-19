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

final class OfflineEditsTests: XCTestCase {
    private let op1 = #"{"op":"patch","coll":"blocks","id":"b1","fields":{"text":"hi"},"if_seq":4}"#
    private let op2 = #"{"op":"set","coll":"cells","id":"c1","data":{"v":"2"}}"#
    private func ops(_ o: String...) -> PendingOps { PendingOps(json: Data("[\(o.joined(separator: ","))]".utf8))! }
    private func status(live: Bool, edit: Bool, _ o: String...) -> SyncStatus? {
        parseSyncStatus(#"{"known":true,"live":\#(live),"edit":\#(edit),"ops":[\#(o.joined(separator: ","))]}"#)
    }

    func testParsesStatusAndRejectsJunk() {
        let s = status(live: true, edit: true, op2)
        XCTAssertEqual(s?.live, true)
        XCTAssertEqual(s?.edit, true)
        XCTAssertEqual(s?.ops.count, 1)
        XCTAssertNil(parseSyncStatus(nil))
        XCTAssertNil(parseSyncStatus("not json"))
        XCTAssertNil(parseSyncStatus(#"{"known":true,"live":true,"edit":true,"ops":[1]}"#))
        XCTAssertNil(parseSyncStatus(#"{"known":true,"live":true,"edit":true,"ops":{}}"#))
    }

    func testWaitsForHelloThenReplaysStoredOpsOnce() {
        let e = OfflineEdits(stored: ops(op1, op2))
        XCTAssertEqual(e.step(nil), .none)
        XCTAssertEqual(e.step(status(live: false, edit: false)), .none)
        XCTAssertEqual(e.pending, 2)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op1, op2)))
        XCTAssertEqual(e.step(status(live: true, edit: true, op1, op2)), .none)
        XCTAssertEqual(e.step(status(live: false, edit: true, op2)), .save(ops(op2)))
        XCTAssertEqual(e.step(status(live: true, edit: true)), .save(.empty))
        XCTAssertEqual(e.pending, 0)
    }

    func testFailedReplayIsRetried() {
        let e = OfflineEdits(stored: ops(op2))
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op2)))
        e.replayFailed()
        XCTAssertEqual(e.pending, 1)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op2)))
    }

    func testOfflineEditsAreMirroredAndKeptWhenRightsVanish() {
        let e = OfflineEdits(stored: .empty)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .none)
        XCTAssertEqual(e.step(status(live: false, edit: true, op2)), .save(ops(op2)))
        XCTAssertEqual(e.step(status(live: false, edit: false)), .none)
        XCTAssertEqual(e.pending, 1)
    }

    func testViewOnlyHelloDiscardsStoredOps() {
        XCTAssertEqual(OfflineEdits(stored: ops(op2)).step(status(live: true, edit: false)), .discard)
        XCTAssertEqual(OfflineEdits(stored: .empty).step(status(live: true, edit: false)), .none)
    }

    func testReplayScriptDropsIfSeq() {
        let js = replayScript(ops(op1))
        XCTAssertTrue(js.contains(#""text":"hi""#))
        XCTAssertFalse(js.contains("if_seq"))
    }

    func testSameDocumentComparesOriginAndPath() {
        let f = URL(string: "https://c.example.test/t/tok1/index.html")!
        XCTAssertTrue(sameDocument(URL(string: "https://c.example.test/t/tok1/index.html#card=x"), f))
        XCTAssertFalse(sameDocument(URL(string: "https://c.example.test/t/tok2/index.html"), f))
        XCTAssertFalse(sameDocument(URL(string: "https://other.example.test/t/tok1/index.html"), f))
        XCTAssertFalse(sameDocument(nil, f))
    }

    func testChromeLabels() {
        XCTAssertEqual(waitingLabel(3), "Waiting to sync (3)")
        XCTAssertTrue(showWaiting(live: false, waiting: 1))
        XCTAssertFalse(showWaiting(live: true, waiting: 1))
        XCTAssertFalse(showWaiting(live: false, waiting: 0))
        XCTAssertEqual(offlineLabel(kind: nil, waiting: 0), "Offline copy")
        XCTAssertEqual(offlineLabel(kind: "doc", waiting: 0), "Offline \u{2014} editing paused")
        XCTAssertEqual(offlineLabel(kind: "sheet", waiting: 2), "Offline \u{2014} editing paused \u{00b7} Waiting to sync (2)")
    }

    func testStoreKeepsOpsPerPageAndCapsSize() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingOpsStore(dir: dir, maxChars: 200)
        store.save("p1", ops(op1, op2))
        XCTAssertEqual(store.load("p1"), ops(op1, op2))
        XCTAssertEqual(store.load("p2").count, 0)
        store.save("p1", PendingOps(json: Data(("[" + Array(repeating: op2, count: 10).joined(separator: ",") + "]").utf8))!)
        XCTAssertEqual(store.load("p1"), ops(op1, op2))
        store.save("p1", .empty)
        XCTAssertEqual(store.load("p1").count, 0)
        store.save("p2", ops(op2))
        store.clear()
        XCTAssertEqual(store.load("p2").count, 0)
    }

    func testOfflineEntryKeepsKindAndReadsOldIndex() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OfflineStore(dir: dir)
        store.store(Data("a".utf8), id: "p1", title: "T", kind: "doc")
        XCTAssertEqual(store.entries().first?.kind, "doc")
        let old = try JSONDecoder().decode([OfflineEntry].self, from: Data(#"[{"id":"p","title":"T","at":0}]"#.utf8))
        XCTAssertNil(old[0].kind)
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
