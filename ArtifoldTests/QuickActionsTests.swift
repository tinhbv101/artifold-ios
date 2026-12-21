import UserNotifications
import XCTest
@testable import Artifold

@MainActor
final class QuickActionsTests: XCTestCase {
    private var tokens: MemoryTokenStore!
    private var api: APIClient!
    private var seen: [URLRequest] = []
    private var bodies: [Data] = []

    override func setUp() {
        tokens = MemoryTokenStore(token: "tok")
        api = APIClient(baseURL: URL(string: "https://example.test")!, tokens: tokens, session: StubURLProtocol.session())
        seen = []
        bodies = []
    }

    override func tearDown() { StubURLProtocol.handler = nil }

    private func stub(_ status: Int, _ json: String = "{}") {
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            bodies.append(StubURLProtocol.body(of: req))
            return (status, Data(json.utf8))
        }
    }

    private let review: [AnyHashable: Any] = ["page_id": "p 1", "kind": "review_request", "round": 2, "ref": "r2"]
    private let task: [AnyHashable: Any] = ["page_id": "p1", "kind": "assign", "card": "a1:2", "ref": "ka1:2"]

    func testParsesActionablePushes() {
        XCTAssertEqual(QuickPush(review), QuickPush(pageId: "p 1", round: 2, card: nil))
        XCTAssertEqual(QuickPush(task), QuickPush(pageId: "p1", round: nil, card: "a1:2"))
        XCTAssertEqual(QuickPush(["page_id": "p1", "kind": "due", "card": "c9"]), QuickPush(pageId: "p1", round: nil, card: "c9"))
        XCTAssertNil(QuickPush(["page_id": "p1", "kind": "mention", "ref": "c1"]))
        XCTAssertNil(QuickPush(["kind": "review_request", "round": 1]))
        XCTAssertNil(QuickPush(["page_id": "p1", "kind": "review_request", "round": 0]))
    }

    func testCategoriesMatchServerAndTakeANote() throws {
        let cats = Dictionary(uniqueKeysWithValues: quickCategories().map { ($0.identifier, $0) })
        XCTAssertEqual(Set(cats.keys), ["REVIEW_REQUEST", "TASK"])
        let review = try XCTUnwrap(cats["REVIEW_REQUEST"])
        XCTAssertEqual(review.actions.map(\.identifier), [QuickAction.approve.rawValue, QuickAction.requestChanges.rawValue])
        XCTAssertEqual(review.actions.map(\.title), ["Approve", "Request changes"])
        XCTAssertTrue(review.actions[1] is UNTextInputNotificationAction)
        XCTAssertTrue(review.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
        XCTAssertEqual(cats["TASK"]?.actions.map(\.title), ["Mark done"])
    }

    func testApproveDecidesTheRound() async throws {
        stub(200)
        let text = await quickActionResult(api: api, actionIdentifier: QuickAction.approve.rawValue, userInfo: review, note: nil)
        XCTAssertEqual(text, "Approved.")
        let req = try XCTUnwrap(seen.first)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.absoluteString, "https://example.test/api/v1/pages/p%201/review/rounds/2/decide")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(req.timeoutInterval, 20)
        let body = try JSONSerialization.jsonObject(with: bodies[0]) as? [String: String]
        XCTAssertEqual(body, ["decision": "approved", "note": ""])
    }

    func testRequestChangesSendsTrimmedNote() async throws {
        stub(200)
        let text = await quickActionResult(api: api, actionIdentifier: QuickAction.requestChanges.rawValue, userInfo: review, note: "  Fix title \n")
        XCTAssertEqual(text, "Changes requested.")
        let body = try JSONSerialization.jsonObject(with: bodies[0]) as? [String: String]
        XCTAssertEqual(body, ["decision": "changes", "note": "Fix title"])
    }

    func testMarkDoneMovesTheCard() async throws {
        stub(204, "")
        let text = await quickActionResult(api: api, actionIdentifier: QuickAction.markDone.rawValue, userInfo: task, note: nil)
        XCTAssertEqual(text, "Marked as done.")
        XCTAssertEqual(seen.first?.url?.absoluteString, "https://example.test/api/v1/pages/p1/tasks/cards/a1:2/done")
        XCTAssertEqual(seen.first?.httpMethod, "POST")
    }

    func testDefaultTapIsNotAQuickAction() async {
        let text = await quickActionResult(api: api, actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: review, note: nil)
        XCTAssertNil(text)
        let wrong = await quickActionResult(api: api, actionIdentifier: QuickAction.markDone.rawValue, userInfo: review, note: nil)
        XCTAssertNil(wrong)
        XCTAssertTrue(seen.isEmpty)
    }

    func testFailuresBecomeEnglishMessages() async {
        let cases: [(Int, QuickAction, [AnyHashable: Any], String)] = [
            (400, .requestChanges, review, "Add a note saying what needs changing."),
            (409, .approve, review, "This review request is no longer current."),
            (409, .markDone, task, "This board has no done column."),
            (403, .markDone, task, "You can't do this on this page."),
            (404, .markDone, task, "This item no longer exists."),
            (500, .approve, review, "Something went wrong (500). Try again from the app."),
            (401, .approve, review, "Your session has ended. Open Artifold to sign in again."),
        ]
        for (status, action, info, want) in cases {
            stub(status, #"{"error":"x"}"#)
            let got = await quickActionResult(api: api, actionIdentifier: action.rawValue, userInfo: info, note: nil)
            XCTAssertEqual(got, want, "\(status) \(action)")
        }
        XCTAssertEqual(quickResultText(.approve, error: URLError(.notConnectedToInternet)), "Couldn't reach the server. Try again from the app.")
    }
}
