import CryptoKit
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

    private let url = URL(string: "https://c.example.test/t/tok1/index.html")!
    private var frame: PageFrame { PageFrame(url: url, version: 3, kind: "doc", shell: true) }
    private func edits(_ stored: PendingOps) -> OfflineEdits {
        OfflineEdits(frame: frame, all: [PendingEdits(ops: stored, version: 3, kind: "doc", shell: true)])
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
        let e = edits(ops(op1, op2))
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
        let e = edits(ops(op2))
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op2)))
        e.replayFailed()
        XCTAssertEqual(e.pending, 1)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op2)))
    }

    func testOfflineEditsAreMirroredAndKeptWhenRightsVanish() {
        let e = edits(.empty)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .none)
        XCTAssertEqual(e.step(status(live: false, edit: true, op2)), .save(ops(op2)))
        XCTAssertEqual(e.step(status(live: false, edit: false)), .none)
        XCTAssertEqual(e.pending, 1)
    }

    func testViewOnlyHelloDiscardsStoredOps() {
        XCTAssertEqual(edits(ops(op2)).step(status(live: true, edit: false)), .discard)
        XCTAssertEqual(edits(.empty).step(status(live: true, edit: false)), .none)
    }

    func testReplayScriptDropsIfSeq() {
        let js = replayScript(ops(op1), url: url)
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
        let store = PendingOpsStore(dir: dir, maxChars: 300)
        let doc = [PendingEdits(ops: ops(op1, op2), version: 3, kind: "doc", shell: true)]
        store.save("p1", doc)
        XCTAssertEqual(store.load("p1"), doc)
        XCTAssertEqual(store.load("p2"), [])
        let many = PendingOps(json: Data(("[" + Array(repeating: op2, count: 10).joined(separator: ",") + "]").utf8))!
        store.save("p1", [PendingEdits(ops: many, version: 3, kind: "doc", shell: true)])
        XCTAssertEqual(store.load("p1"), doc)
        store.save("p1", [])
        XCTAssertEqual(store.load("p1"), [])
        store.save("p2", doc)
        store.clear()
        XCTAssertEqual(store.load("p2"), [])
    }

    private func oldFile(_ dir: URL, _ id: String) -> URL {
        dir.appendingPathComponent(SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    func testAnOldFileShapedLikeANewOneIsNeverTrusted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let forged = #"{"ops":[\#(op2)],"version":1,"kind":"doc","shell":true}"#
        try Data("[\(forged)]".utf8).write(to: oldFile(dir, "p1"))
        let stored = PendingOpsStore(dir: dir).load("p1")
        XCTAssertEqual(stored, [PendingEdits(ops: ops(forged))])
        XCTAssertEqual(waitingEdits(stored), 0)
    }

    func testEditsStoredByOlderAppsLoadWithoutAnOrigin() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingOpsStore(dir: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("[\(op1),\(op2)]".utf8).write(to: oldFile(dir, "p1"))
        let old = PendingEdits(ops: ops(op1, op2))
        XCTAssertEqual(store.load("p1"), [old])
        XCTAssertTrue(OfflineEdits(frame: frame, all: store.load("p1")).undecided)
        let mine = PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: true)
        XCTAssertTrue(store.save("p1", [old, mine]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile(dir, "p1").path))
        XCTAssertEqual(store.load("p1"), [old, mine])
        try Data("[\(op1)]".utf8).write(to: oldFile(dir, "p1"))
        XCTAssertTrue(store.save("p1", []))
        XCTAssertEqual(store.load("p1"), [])
    }

    private func many(_ n: Int) -> PendingOps {
        PendingOps(json: Data(("[" + Array(repeating: op2, count: n).joined(separator: ",") + "]").utf8))!
    }

    func testUntrustedEditsHaveTheirOwnLimitAndNeverDisplaceShellEdits() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingOpsStore(dir: dir, maxChars: 300, maxHeldChars: 200)
        let early = PendingEdits(ops: ops(op2), version: 1, kind: "doc")
        let junk = PendingEdits(ops: many(50), version: 2, kind: "doc")
        let mine = PendingEdits(ops: ops(op1, op2), version: 3, kind: "doc", shell: true)
        XCTAssertFalse(store.save("p1", [early, junk, mine]))
        XCTAssertEqual(store.load("p1"), [early, mine])
        XCTAssertTrue(store.save("p1", [early, mine]))
        XCTAssertFalse(store.save("p1", [early, PendingEdits(ops: many(10), version: 3, kind: "doc", shell: true)]))
        XCTAssertEqual(store.load("p1"), [early, mine])
    }

    func testAFailedWriteIsReported() throws {
        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let store = PendingOpsStore(dir: blocked.appendingPathComponent("dir"))
        XCTAssertFalse(store.save("p1", [PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: true)]))
    }

    private func heldAfter(_ record: String, _ o: [String], coll: String = "blocks", line: UInt = #line) -> Int {
        let made = PendingOps(json: Data("[\(o.joined(separator: ","))]".utf8))!
        let e = OfflineEdits(frame: frame, all: [PendingEdits(ops: made)])
        XCTAssertEqual(e.toCheck(), [RecordKey(coll: coll, id: "r")], line: line)
        XCTAssertEqual(e.held, 0, line: line)
        e.checked("[\(record)]")
        XCTAssertFalse(e.undecided, line: line)
        XCTAssertEqual(e.toStore().reduce(0) { $0 + $1.ops.count }, e.held, line: line)
        return e.held
    }

    func testEditsThePageAlreadyHasAreForgottenSilently() {
        let set = #"{"op":"set","coll":"blocks","id":"r","data":{"a":1,"b":[1,{"c":"x"}]}}"#
        let patch = #"{"op":"patch","coll":"blocks","id":"r","fields":{"a":2,"z":null}}"#
        let delete = #"{"op":"delete","coll":"blocks","id":"r"}"#
        XCTAssertEqual(heldAfter(#"{"b":[1,{"c":"x"}],"a":1}"#, [set]), 0)
        XCTAssertEqual(heldAfter(#"{"a":1}"#, [set]), 1)
        XCTAssertEqual(heldAfter("null", [set]), 1)
        XCTAssertEqual(heldAfter(#"{"a":2,"other":true}"#, [patch]), 0)
        XCTAssertEqual(heldAfter(#"{"a":1}"#, [patch]), 1)
        XCTAssertEqual(heldAfter(#"{"a":2,"z":3}"#, [patch]), 1)
        XCTAssertEqual(heldAfter("null", [patch]), 1)
        XCTAssertEqual(heldAfter("null", [delete]), 0)
        XCTAssertEqual(heldAfter(#"{"a":1}"#, [delete]), 1)
        XCTAssertEqual(heldAfter(#"{"a":2,"b":[1,{"c":"x"}]}"#, [set, patch]), 0)
        XCTAssertEqual(heldAfter("null", [set, patch, delete]), 0)
        XCTAssertEqual(heldAfter(#"{"a":true}"#, [#"{"op":"set","coll":"blocks","id":"r","data":{"a":1}}"#]), 1)
    }

    func testEditsWithAnOpIdAreNeverJudgedByContent() {
        let set = #"{"op":"set","coll":"blocks","id":"r","data":{"a":1},"op_id":"t.1.x"}"#
        let patch = #"{"op":"patch","coll":"blocks","id":"r","fields":{"a":1}}"#
        XCTAssertEqual(heldAfter(#"{"a":1}"#, [set]), 1)
        XCTAssertEqual(heldAfter(#"{"a":1}"#, [set, patch]), 2)
    }

    func testSplitAndJoinAreStoredAndResentInOrderUnchanged() throws {
        let raw = [
            #"{"op":"patch","coll":"blocks","id":"a","fields":{"text":"one two"},"base":{"text":null},"op_id":"t.1.x","seen":7}"#,
            #"{"op":"split","coll":"blocks","id":"a","to":"b","offset":3,"data":{"at":1.5},"base":{"text":"one two"},"op_id":"t.2.x","seen":7}"#,
            #"{"op":"join","coll":"blocks","id":"b","to":"a","base":{"text":" two"},"op_id":"t.3.x","seen":7}"#,
        ]
        let sent = try JSONSerialization.jsonObject(with: Data("[\(raw.joined(separator: ","))]".utf8)) as? NSArray
        let made = PendingOps(json: Data("[\(raw.joined(separator: ","))]".utf8))!
        let e = edits(.empty)
        _ = e.step(status(live: true, edit: true))
        XCTAssertEqual(e.step(parseSyncStatus(#"{"known":true,"live":false,"edit":true,"ops":[\#(raw.joined(separator: ","))]}"#)), .save(made))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingOpsStore(dir: dir)
        XCTAssertTrue(store.save("p1", e.toStore()))
        guard case let .replay(again) = OfflineEdits(frame: frame, all: store.load("p1")).step(status(live: true, edit: true)) else {
            return XCTFail("expected a replay")
        }
        XCTAssertEqual(again.array as NSArray, sent)
        XCTAssertTrue(replayScript(again, url: url).contains("c.send(\(String(decoding: made.json, as: UTF8.self)))"))
    }

    func testAuthorAndTimeTheServerSetsOnCommentsDoNotCount() {
        let set = #"{"op":"set","coll":"comments","id":"r","data":{"text":"hi","by":"","uid":0,"at":5}}"#
        XCTAssertEqual(heldAfter(#"{"text":"hi","by":"Ann","uid":7,"at":9}"#, [set], coll: "comments"), 0)
        XCTAssertEqual(heldAfter(#"{"text":"no","by":"Ann","uid":7,"at":9}"#, [set], coll: "comments"), 1)
        XCTAssertEqual(heldAfter(#"{"a":1,"at":9}"#, [#"{"op":"set","coll":"blocks","id":"r","data":{"a":1}}"#]), 1)
    }

    func testLaterEditsOfARecordDecideAndOnlyMissingOnesStay() {
        let one = PendingEdits(ops: ops(#"{"op":"patch","coll":"blocks","id":"r","fields":{"a":1}}"#, op2), version: 1, kind: "doc")
        let two = PendingEdits(ops: ops(#"{"op":"patch","coll":"blocks","id":"r","fields":{"a":2}}"#), version: 2, kind: "doc")
        let e = OfflineEdits(frame: frame, all: [one, two])
        XCTAssertEqual(e.toCheck(), [RecordKey(coll: "blocks", id: "r"), RecordKey(coll: "cells", id: "c1")])
        e.checked(#"[{"a":2},null]"#)
        XCTAssertEqual(e.toStore(), [PendingEdits(ops: ops(op2), version: 1, kind: "doc")])
        XCTAssertEqual(e.held, 1)
    }

    func testEditsThatCannotBeComparedAreReportedAtOnce() {
        let other = OfflineEdits(frame: frame, all: [PendingEdits(ops: ops(op2), version: 1, kind: "sheet", shell: true)])
        XCTAssertEqual(other.held, 1)
        XCTAssertFalse(other.undecided)
        let board = OfflineEdits(frame: PageFrame(url: url, version: 4, kind: "board", shell: true), all: [PendingEdits(ops: ops(op2))])
        XCTAssertEqual(board.held, 1)
        XCTAssertFalse(board.undecided)
        let junk = OfflineEdits(frame: frame, all: [PendingEdits(ops: ops(#"{"ops":[],"shell":true}"#))])
        junk.checked("[null]")
        XCTAssertEqual(junk.held, 1)
    }

    private var honest: PendingEdits { PendingEdits(ops: ops(op1, op2), version: 3, kind: "doc", shell: true) }
    private var scriptedLater: PageFrame { PageFrame(url: url, version: 4, kind: "doc", shell: false) }

    func testAScriptedVersionCannotSwallowEditsByReportingAnEmptyOutbox() {
        let e = OfflineEdits(frame: scriptedLater, all: [honest])
        XCTAssertEqual(e.held, 2)
        XCTAssertEqual(e.pending, 0)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .none)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .none)
        XCTAssertEqual(e.step(status(live: true, edit: true, op2)), .save(ops(op2)))
        XCTAssertEqual(e.step(status(live: true, edit: true)), .save(.empty))
        XCTAssertEqual(e.toStore(), [honest])
        XCTAssertEqual(OfflineEdits(frame: scriptedLater, all: [honest]).step(status(live: true, edit: false)), .none)
        let next = OfflineEdits(frame: PageFrame(url: url, version: 5, kind: "doc", shell: true), all: e.toStore())
        XCTAssertEqual(next.step(status(live: true, edit: true)), .replay(ops(op1, op2)))
    }

    func testAScriptedVersionCannotSwallowEditsByReportingFalseRecords() {
        let old = PendingEdits(ops: ops(op2))
        let e = OfflineEdits(frame: scriptedLater, all: [old, honest])
        XCTAssertFalse(e.undecided)
        XCTAssertEqual(e.toCheck(), [])
        e.checked(#"[{"v":"2"},{"text":"hi"}]"#)
        XCTAssertEqual(e.held, 3)
        XCTAssertEqual(e.toStore(), [old, honest])
    }

    func testRecordProbeNamesOnlyTheRecords() {
        let js = recordProbe(url, [RecordKey(coll: "blocks", id: "b\"1")])
        XCTAssertTrue(js.contains(#"[["blocks","b\"1"]]"#))
        XCTAssertTrue(js.contains(#"if (location.pathname !== "/t/tok1/index.html") return null;"#))
    }

    func testEditsFromAShellVersionReplayInALaterVersionOfTheSameKind() {
        let later = PageFrame(url: url, version: 4, kind: "doc", shell: true)
        let e = OfflineEdits(frame: later, all: [PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: true)])
        XCTAssertEqual(e.held, 0)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .replay(ops(op2)))
    }

    func testOtherEditsAreHeldAndNeverReplayed() {
        let made = [
            PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: false),
            PendingEdits(ops: ops(op1, op2), version: 2, kind: "sheet", shell: true),
            PendingEdits(ops: ops(op2)),
        ]
        let e = OfflineEdits(frame: frame, all: made)
        XCTAssertEqual(e.held, 2)
        e.checked(nil)
        XCTAssertEqual(e.held, 4)
        XCTAssertEqual(e.pending, 0)
        XCTAssertEqual(e.step(status(live: true, edit: true)), .none)
        XCTAssertEqual(e.step(status(live: false, edit: true, op1)), .save(ops(op1)))
        let mine = PendingEdits(ops: ops(op1), version: 3, kind: "doc", shell: true)
        XCTAssertEqual(e.toStore(), made + [mine])
        e.discardHeld()
        XCTAssertEqual(e.held, 0)
        XCTAssertEqual(e.toStore(), [mine])
    }

    func testEditsMadeInAScriptedVersionKeepThatMark() {
        let scripted = PageFrame(url: url, version: 3, kind: "doc", shell: false)
        let e = OfflineEdits(frame: scripted, all: [])
        _ = e.step(status(live: true, edit: true))
        _ = e.step(status(live: false, edit: true, op2))
        XCTAssertEqual(e.toStore(), [PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: false)])
        XCTAssertTrue(OfflineEdits(frame: frame, all: e.toStore()).undecided)
        XCTAssertEqual(OfflineEdits(frame: scripted, all: e.toStore()).held, 1)
    }

    func testOnlyRestorableEditsCountAsWaiting() {
        XCTAssertEqual(waitingEdits([PendingEdits(ops: ops(op1, op2)), PendingEdits(ops: ops(op2), version: 3, kind: "doc", shell: true)]), 1)
        XCTAssertEqual(heldLabel(1), "1 edit from an earlier visit may not have been saved.")
        XCTAssertEqual(heldLabel(3), "3 edits from an earlier visit may not have been saved.")
    }

    func testScriptsRefuseAnyDocumentButTheLoadedOne() {
        let guardJs = #"if (location.pathname !== "/t/tok1/index.html") return "#
        let opened = URL(string: url.absoluteString + "#card=x")!
        XCTAssertTrue(syncProbe(opened).contains(guardJs + "null;"))
        XCTAssertTrue(replayScript(ops(op2), url: opened).contains(guardJs + "false;"))
    }

    func testOnlyDocsAndSheetsSync() {
        XCTAssertTrue(PageFrame(url: url, version: 1, kind: "sheet", shell: false).syncs)
        for kind in ["board", "design", "tasks", "form", "db", "dashboard", nil] {
            XCTAssertFalse(PageFrame(url: url, version: 1, kind: kind, shell: true).syncs)
        }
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
