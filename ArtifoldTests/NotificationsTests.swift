import XCTest
@testable import Artifold

@MainActor
final class NotificationsTests: XCTestCase {
    private var api: APIClient!
    private var seen: [URLRequest] = []
    private var bodies: [String] = []

    override func setUp() {
        api = APIClient(baseURL: URL(string: "https://example.test")!, tokens: MemoryTokenStore(token: "tok"),
                        session: StubURLProtocol.session())
        seen = []
        bodies = []
    }

    override func tearDown() { StubURLProtocol.handler = nil }

    private func stub(_ responses: [(Int, String)]) {
        var queue = responses
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            bodies.append(String(decoding: StubURLProtocol.body(of: req), as: UTF8.self))
            let (status, json) = queue.isEmpty ? (204, "") : queue.removeFirst()
            return (status, Data(json.utf8))
        }
    }

    private func item(_ kind: String, actor: String = "Ann", ref: String = "") -> ActivityItem {
        ActivityItem(id: 1, kind: kind, pageId: "p1", pageTitle: "Plan", actorName: actor, ref: ref,
                     createdAt: Date(timeIntervalSince1970: 0), read: false)
    }

    func testDecodesFeedAndSendsPaging() async throws {
        stub([(200, """
        {"items":[{"id":7,"kind":"mention","page_id":"p1","page_title":"Plan","actor_name":"Ann",
         "ref":"tabc","created_at":"2026-12-11T08:00:00Z","read":false},
         {"id":6,"kind":"share","page_id":"p2","page_title":"Deck","actor_name":"","ref":"",
         "created_at":"2026-12-10T08:00:00.5Z","read":true}],"unread":3}
        """)])
        let feed = try await api.notifications(before: 9)
        let q = URLComponents(url: seen[0].url!, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(q.path, "/api/v1/notifications")
        XCTAssertEqual(q.queryItems, [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "before", value: "9")])
        XCTAssertEqual(feed.unread, 3)
        XCTAssertEqual(feed.items.count, 2)
        let a = feed.items[0]
        XCTAssertEqual(a.id, 7)
        XCTAssertEqual(a.kind, "mention")
        XCTAssertEqual(a.pageId, "p1")
        XCTAssertEqual(a.pageTitle, "Plan")
        XCTAssertEqual(a.ref, "tabc")
        XCTAssertEqual(a.createdAt, ISO8601DateFormatter().date(from: "2026-12-11T08:00:00Z"))
        XCTAssertFalse(a.read)
        XCTAssertTrue(feed.items[1].read)
    }

    func testFirstPageHasNoBefore() async throws {
        stub([(200, #"{"items":[],"unread":0}"#)])
        let feed = try await api.notifications()
        XCTAssertTrue(feed.items.isEmpty)
        XCTAssertEqual(seen[0].url?.query, "limit=50")
    }

    func testMarksReadByIdsOrAll() async throws {
        stub([(200, #"{"unread":2}"#), (200, #"{"unread":0}"#)])
        let left = try await api.markRead(ids: [4, 5])
        XCTAssertEqual(left, 2)
        XCTAssertEqual(seen[0].httpMethod, "POST")
        XCTAssertEqual(seen[0].url?.path, "/api/v1/notifications/read")
        XCTAssertEqual(bodies[0], #"{"ids":[4,5]}"#)
        let none = try await api.markAllRead()
        XCTAssertEqual(none, 0)
        XCTAssertEqual(bodies[1], #"{"all":true}"#)
    }

    func testMarksOnePageRead() async throws {
        stub([(200, #"{"unread":1}"#)])
        let left = try await api.markPageRead("p 1")
        XCTAssertEqual(left, 1)
        XCTAssertEqual(seen[0].httpMethod, "POST")
        XCTAssertEqual(seen[0].url?.path, "/api/v1/notifications/read")
        XCTAssertEqual(bodies[0], #"{"page_id":"p 1"}"#)
    }

    private func note(_ id: Int64) -> ActivityItem {
        ActivityItem(id: id, kind: "comment", pageId: "p1", pageTitle: "Plan", actorName: "Ann", ref: "",
                     createdAt: Date(timeIntervalSince1970: 0), read: false)
    }

    func testFeedPagesUntilShortPage() {
        let first = ActivityPage().plus((1...50).reversed().map { note(Int64($0)) }, limit: 50)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.before, 1)
        let second = first.plus([note(1), note(0)], limit: 50)
        XCTAssertEqual(second.items.count, 51)
        XCTAssertFalse(second.hasMore)
        XCTAssertNil(ActivityPage().before)
        XCTAssertFalse(ActivityPage().plus([], limit: 50).hasMore)
    }

    func testReloadFetchesAsManyPagesAsWereShown() async throws {
        let all = (1...120).reversed().map { note(Int64($0)) }
        var asked: [Int64?] = []
        let fetch: (Int64?) async throws -> ActivityFeed = { before in
            asked.append(before)
            return ActivityFeed(items: Array(all.filter { before == nil || $0.id < before! }.prefix(50)), unread: 7)
        }
        let (two, unread) = try await reloadFeed(want: 100, limit: 50, fetch: fetch)
        XCTAssertEqual(two.items.count, 100)
        XCTAssertEqual(unread, 7)
        XCTAssertEqual(asked, [nil, 71])
        asked = []
        let (one, _) = try await reloadFeed(want: 10, limit: 50, fetch: fetch)
        XCTAssertEqual(one.items.count, 50)
        XCTAssertEqual(asked, [nil])
        let (every, _) = try await reloadFeed(want: 500, limit: 50, fetch: fetch)
        XCTAssertEqual(every.items.count, 120)
        XCTAssertFalse(every.hasMore)
    }

    func testMockMarksPageRead() throws {
        var req = URLRequest(url: MockServer.baseURL.appending(path: "api/v1/notifications/read"))
        req.httpMethod = "POST"
        req.httpBody = Data(#"{"page_id":"p-mockups"}"#.utf8)
        let (status, data) = MockServer.respond(req)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"unread":2}"#)
    }

    func testPageListAndMeCarryUnreadAndPush() async throws {
        stub([(200, #"{"pages":[],"unread":4}"#),
              (200, #"{"id":1,"email":"ann@example.com","name":"Ann","avatar_url":"","is_admin":false,"unread":1,"push":["apns"]}"#),
              (200, #"{"id":1,"email":"ann@example.com","name":"Ann","avatar_url":"","is_admin":false}"#)])
        let list = try await api.pageList(tab: .mine)
        XCTAssertEqual(list.unread, 4)
        let on = try await api.me()
        XCTAssertEqual(on.push, ["apns"])
        let older = try await api.me()
        XCTAssertNil(older.push)
    }

    func testPushDeviceRequests() async throws {
        stub([])
        try await api.registerPush(platform: "apns_sandbox", token: "ab01")
        XCTAssertEqual(seen[0].httpMethod, "POST")
        XCTAssertEqual(seen[0].url?.path, "/api/v1/push/devices")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(bodies[0].utf8)) as? [String: String],
                       ["platform": "apns_sandbox", "token": "ab01"])
        try await api.unregisterPush(platform: "apns_sandbox", token: "ab01")
        XCTAssertEqual(seen[1].httpMethod, "DELETE")
        XCTAssertEqual(seen[1].url?.path, "/api/v1/push/devices")
        XCTAssertEqual(seen[1].timeoutInterval, 5)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(bodies[1].utf8)) as? [String: String],
                       ["platform": "apns_sandbox", "token": "ab01"])
    }

    func testCommentAndShareLines() {
        XCTAssertEqual(item("mention").line, "Ann mentioned you in Plan")
        XCTAssertEqual(item("reply").line, "Ann replied to a comment in Plan")
        XCTAssertEqual(item("comment").line, "Ann commented in Plan")
        XCTAssertEqual(item("share").line, "Ann shared Plan with you")
        XCTAssertEqual(item("mention", actor: "").line, "Someone mentioned you in Plan")
        XCTAssertEqual(item("comment", actor: "  ").line, "Someone commented in Plan")
    }

    func testTaskAndReviewLinesAndIcons() {
        XCTAssertEqual(item("assign").line, "Ann assigned you a task in Plan")
        XCTAssertEqual(item("due", actor: "").line, "A task of yours is due soon in Plan")
        XCTAssertEqual(item("review_request").line, "Ann asked you to review Plan")
        XCTAssertEqual(item("review_decision").line, "Ann answered your review request on Plan")
        XCTAssertEqual(item("assign", actor: " ").line, "Someone assigned you a task in Plan")
        XCTAssertEqual(item("assign").symbol, "person.badge.clock")
        XCTAssertEqual(item("due").symbol, "calendar.badge.clock")
        XCTAssertEqual(item("review_request").symbol, "checkmark.bubble")
        XCTAssertEqual(item("review_decision").symbol, "checkmark.seal")
        XCTAssertNil(item("mention").symbol)
    }

    func testNewerKindsHaveEnglishLinesAndIcons() {
        XCTAssertEqual(item("suggest").line, "Ann suggested an edit in Plan")
        XCTAssertEqual(item("version", ref: "v3").line, "Ann published a new version of Plan")
        XCTAssertEqual(item("audience").line, "Ann widened access on the parent page, so more people can open Plan")
        XCTAssertEqual(item("retention", ref: "2027-01-05").line,
                       "Plan moves to the trash on 2027-01-05 because it has not been edited for a long time")
        XCTAssertEqual(item("automation", ref: "aCard is late").line, "Automation: Card is late \u{2014} Plan")
        let paused = ActivityItem(id: 1, kind: "automation", pageId: "p1", pageTitle: "", actorName: "Ann", ref: "pRule paused",
                                  createdAt: Date(timeIntervalSince1970: 0), read: false)
        XCTAssertEqual(paused.line, "Automation: Rule paused")
        for kind in ["suggest", "version", "audience", "retention", "automation"] {
            XCTAssertNotNil(item(kind).symbol.flatMap { UIImage(systemName: $0) }, kind)
        }
    }

    func testSnoozeAndWatchRequests() async throws {
        stub([(200, #"{"unread":2,"snoozed_until":"2026-12-23T08:00:00Z"}"#), (200, #"{"mode":"mute"}"#)])
        try await api.snooze(7, .tomorrow)
        XCTAssertEqual(seen[0].httpMethod, "POST")
        XCTAssertEqual(seen[0].url?.path, "/api/v1/notifications/snooze")
        let sent = try JSONSerialization.jsonObject(with: Data(bodies[0].utf8)) as? NSDictionary
        XCTAssertEqual(sent, ["id": 7, "preset": "tomorrow"])
        try await api.setWatch(pageId: "p1", .mute)
        XCTAssertEqual(seen[1].httpMethod, "PUT")
        XCTAssertEqual(seen[1].url?.path, "/api/v1/pages/p1/watch")
        XCTAssertEqual(bodies[1], #"{"mode":"mute"}"#)
        XCTAssertEqual(Snooze.allCases.map(\.rawValue), ["1h", "tomorrow", "next_week"])
        XCTAssertEqual(Watch.allCases.map(\.rawValue), ["watch", "mute", "default"])
    }

    func testTaskAndReviewRefs() {
        XCTAssertEqual(refFragment("kcard:1"), "card=card:1")
        XCTAssertEqual(refFragment("r3"), "review")
        XCTAssertNil(refFragment("k"))
        XCTAssertNil(refFragment("ka#b"))
        XCTAssertNil(refFragment("rx"))
    }

    func testRefFragments() {
        XCTAssertEqual(refFragment("tabc"), "thread=abc")
        XCTAssertEqual(refFragment("ts2:x_y.z~@+-"), "thread=s2:x_y.z~@+-")
        XCTAssertEqual(refFragment("c12"), "comments")
        XCTAssertNil(refFragment(nil))
        XCTAssertNil(refFragment(""))
        XCTAssertNil(refFragment("t"))
        XCTAssertNil(refFragment("ta#b"))
        XCTAssertNil(refFragment("t" + String(repeating: "a", count: 41)))
        XCTAssertNil(refFragment("x1"))
    }

    func testAppliesFragmentToFrameURL() {
        let url = URL(string: "https://c.example.com/f/x/index.html")!
        XCTAssertEqual(withFragment(url, "thread=abc").absoluteString, "https://c.example.com/f/x/index.html#thread=abc")
        XCTAssertEqual(withFragment(URL(string: "https://c.example.com/f/x/index.html?s=1#old")!, "thread=abc").absoluteString,
                       "https://c.example.com/f/x/index.html?s=1#thread=abc")
        XCTAssertEqual(withFragment(url, nil), url)
        XCTAssertEqual(withFragment(url, "comments"), url, "comments opens the sheet, not the frame")
    }

    func testPushTapPayloadOpensPage() {
        XCTAssertEqual(pushRoute(["aps": [:], "page_id": "p1", "ref": "tabc"]), PageRoute(id: "p1", fragment: "thread=abc"))
        XCTAssertEqual(pushRoute(["page_id": "p1", "ref": "c9"]), PageRoute(id: "p1", fragment: "comments"))
        XCTAssertEqual(pushRoute(["page_id": "p1", "ref": ""]), PageRoute(id: "p1"))
        XCTAssertEqual(pushRoute(["page_id": "p1"]), PageRoute(id: "p1"))
        XCTAssertEqual(pushRoute(["page_id": "", "kind": "passkey", "ref": "Laptop"]), PageRoute(id: ""))
        XCTAssertNil(pushRoute(["ref": "c9"]))
        XCTAssertNil(pushRoute(["aps": [:]]))
    }

    // MARK: registrar

    func testPlatformFollowsBuildConfiguration() {
        XCTAssertEqual(PushRegistrar.platform(debug: true), "apns_sandbox")
        XCTAssertEqual(PushRegistrar.platform(debug: false), "apns")
        #if DEBUG
        XCTAssertEqual(PushRegistrar.current, "apns_sandbox")
        #else
        XCTAssertEqual(PushRegistrar.current, "apns")
        #endif
    }

    func testHexToken() {
        XCTAssertEqual(PushRegistrar.hex(Data([0x00, 0xab, 0x0f, 0xff])), "00ab0fff")
    }

    func testSkipsWhenServerHasNoAPNs() async {
        stub([])
        let r = PushRegistrar(platform: "apns")
        XCTAssertFalse(r.wanted(push: ["fcm"]))
        XCTAssertFalse(r.wanted(push: nil))
        XCTAssertTrue(r.wanted(push: ["fcm", "apns"]))
        await r.register(api: api, push: ["fcm"], token: "ab")
        await r.register(api: api, push: nil, token: "ab")
        XCTAssertTrue(seen.isEmpty)
    }

    func testRegistersOncePerToken() async {
        stub([])
        let r = PushRegistrar(platform: "apns")
        await r.register(api: api, push: ["apns"], token: "ab")
        await r.register(api: api, push: ["apns"], token: "ab")
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(bodies[0].utf8)) as? [String: String],
                       ["platform": "apns", "token": "ab"])
        await r.register(api: api, push: ["apns"], token: "cd")
        XCTAssertEqual(seen.count, 2)
    }

    func testFailedRegisterIsRetriedNextTime() async {
        stub([(400, #"{"error":"push via apns is not enabled on this server"}"#)])
        let r = PushRegistrar(platform: "apns")
        await r.register(api: api, push: ["apns"], token: "ab")
        await r.register(api: api, push: ["apns"], token: "ab")
        XCTAssertEqual(seen.count, 2)
    }

    func testUnregisterDeletesThenRegistersAgain() async {
        stub([(204, ""), (500, ""), (204, "")])
        let r = PushRegistrar(platform: "apns_sandbox")
        await r.unregister(api: api)
        XCTAssertTrue(seen.isEmpty, "nothing registered, nothing to delete")
        await r.register(api: api, push: ["apns"], token: "ab")
        await r.unregister(api: api) // a 500 must not throw
        XCTAssertEqual(seen[1].httpMethod, "DELETE")
        XCTAssertEqual(seen[1].timeoutInterval, 5)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(bodies[1].utf8)) as? [String: String],
                       ["platform": "apns_sandbox", "token": "ab"])
        await r.register(api: api, push: ["apns"], token: "ab")
        XCTAssertEqual(seen[2].httpMethod, "POST", "a later sign-in registers the same token again")
    }

    func testUnregisterGivesUpAfterTimeout() async {
        stub([])
        // The request itself may wait 10 s, so only the 0.3 s race timer can end this early.
        let r = PushRegistrar(platform: "apns", timeout: 0.3, requestTimeout: 10)
        await r.register(api: api, push: ["apns"], token: "ab")
        StubURLProtocol.handler = { _ in Thread.sleep(forTimeInterval: 3); return (204, Data()) }
        let started = Date()
        await r.unregister(api: api)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "sign-out must not wait on a slow server")
    }

    func testMeCarriesUnread() async throws {
        stub([(200, #"{"id":1,"email":"ann@example.com","name":"Ann","avatar_url":"","is_admin":false,"unread":6,"push":[]}"#)])
        let me = try await api.me()
        XCTAssertEqual(me.unread, 6)
    }

    func testForgetDropsRegistrationWithoutRequest() async {
        stub([])
        let system = FakeSystem()
        let r = PushRegistrar(platform: "apns", system: system)
        await r.register(api: api, push: ["apns"], token: "ab")
        r.forget()
        XCTAssertEqual(system.unregisters, 1, "APNs then answers 410 and the server prunes the row")
        await r.unregister(api: api)
        XCTAssertEqual(seen.count, 1, "no DELETE: the bearer is dead")
        await r.register(api: api, push: ["apns"], token: "ab")
        XCTAssertEqual(seen.count, 2)
    }

    func testSignOutDuringInFlightRegisterDeletesAndForgets() async throws {
        let system = FakeSystem()
        let r = PushRegistrar(platform: "apns", system: system)
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            if req.httpMethod == "POST" && seen.count == 1 { Thread.sleep(forTimeInterval: 0.5) }
            return (204, Data())
        }
        let launch = Task { await r.register(api: api, push: ["apns"], token: "ab") }
        while seen.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await r.unregister(api: api)
        XCTAssertEqual(seen.map(\.httpMethod), ["POST", "DELETE"], "the in-flight row is deleted after its POST lands")
        XCTAssertEqual(system.unregisters, 1)
        await launch.value
        await r.register(api: api, push: ["apns"], token: "ab")
        XCTAssertEqual(seen.map(\.httpMethod), ["POST", "DELETE", "POST"], "the next sign-in registers the same token again")
    }
}

private final class FakeSystem: PushSystem {
    var unregisters = 0
    func unregisterForRemoteNotifications() { unregisters += 1 }
}
