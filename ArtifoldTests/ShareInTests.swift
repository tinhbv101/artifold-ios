import XCTest
@testable import Artifold

@MainActor
final class ShareInTests: XCTestCase {
    private var api: APIClient!
    private var seen: [URLRequest] = []

    override func setUp() {
        api = APIClient(baseURL: URL(string: "https://example.test")!, tokens: MemoryTokenStore(token: "tok"),
                        session: StubURLProtocol.session())
        seen = []
    }

    override func tearDown() { StubURLProtocol.handler = nil }

    func testLiveURLsFromFrameURL() {
        let frame = URL(string: "https://c.example.test/t/abc.def/index.html")!
        XCTAssertEqual(LiveBoard.streamURL(frame).absoluteString, "https://c.example.test/t/abc.def/_live/stream")
        XCTAssertEqual(LiveBoard.opsURL(frame, liveToken: "lt.1").absoluteString, "https://c.example.test/t/lt.1/_live/ops")
    }

    func testPlacementGoesRightOfContent() throws {
        let snap = try JSONDecoder().decode([LiveRecord].self, from: Data("""
        [{"coll":"elements","id":"a","data":{"type":"shape","x":10,"y":50,"w":100,"h":40}},
         {"coll":"elements","id":"b","data":{"type":"text","x":300,"y":-20}},
         {"coll":"elements","id":"c","data":{"type":"arrow","from":"a","to":"b"}},
         {"coll":"meta","id":"board","data":{"order":["a"]}},
         {"coll":"elements","id":"d","deleted":true}]
        """.utf8))
        let p = LiveBoard.placement(snap)
        XCTAssertEqual(p.x, 500)
        XCTAssertEqual(p.y, -20)
        let empty = LiveBoard.placement([])
        XCTAssertEqual(empty.x, 0)
        XCTAssertEqual(empty.y, 0)
    }

    func testStickyAndImageElements() {
        let s = LiveBoard.sticky("Xin chào", x: 1, y: 2)
        XCTAssertEqual(s["type"] as? String, "shape")
        XCTAssertEqual(s["kind"] as? String, "rounded")
        XCTAssertEqual(s["color"] as? String, "yellow")
        XCTAssertEqual(s["text"] as? String, "Xin chào")
        let i = LiveBoard.image(src: "data:image/jpeg;base64,AA", width: 960, height: 480, x: 5, y: 6)
        XCTAssertEqual(i["type"] as? String, "image")
        XCTAssertEqual(i["w"] as? Int, 480)
        XCTAssertEqual(i["h"] as? Int, 240)
        XCTAssertNotNil(LiveBoard.newId().range(of: #"^[A-Za-z0-9_.~:@+-]{1,40}$"#, options: .regularExpression))
    }

    func testAddToBoardUsesLiveTokenWithoutBearer() async throws {
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            switch req.url!.path {
            case "/api/v1/pages/b1/frame-url":
                return (200, Data(#"{"url":"https://c.example.test/t/ctok/index.html","refresh_after_ms":1000}"#.utf8))
            case "/t/ctok/_live/stream":
                return (200, Data("event: hello\ndata: {\"seq\":4,\"liveToken\":\"ltok\",\"snapshot\":[{\"coll\":\"elements\",\"id\":\"a\",\"data\":{\"x\":0,\"y\":10,\"w\":100}}]}\n\n".utf8))
            case "/t/ltok/_live/ops":
                return (200, Data(#"{"seq":5,"skipped":[]}"#.utf8))
            default:
                return (404, Data())
            }
        }
        try await api.addToBoard(pageId: "b1") { x, y in LiveBoard.sticky("hi", x: x, y: y) }
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen[0].value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertNil(seen[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(seen[2].httpMethod, "POST")
        XCTAssertNil(seen[2].value(forHTTPHeaderField: "Authorization"))
        let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: seen[2])) as! [String: Any]
        let op = (body["ops"] as! [[String: Any]])[0]
        XCTAssertEqual(op["op"] as? String, "set")
        XCTAssertEqual(op["coll"] as? String, "elements")
        let data = op["data"] as! [String: Any]
        XCTAssertEqual(data["x"] as? Double, 140)
        XCTAssertEqual(data["y"] as? Double, 10)
        XCTAssertFalse((body["client_batch_id"] as? String ?? "").isEmpty)
    }

    func testAddToBoardReportsServerRefusal() async {
        var step = 0
        StubURLProtocol.handler = { _ in
            step += 1
            switch step {
            case 1: return (200, Data(#"{"url":"https://c.example.test/t/ctok/index.html","refresh_after_ms":1000}"#.utf8))
            case 2: return (200, Data("event: hello\ndata: {\"seq\":1,\"liveToken\":\"ltok\"}\n\n".utf8))
            default: return (403, Data(#"{"error":"bạn chỉ có quyền xem"}"#.utf8))
            }
        }
        do {
            try await api.addToBoard(pageId: "b1") { x, y in LiveBoard.sticky("hi", x: x, y: y) }
            XCTFail()
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 403, message: "bạn chỉ có quyền xem"))
        }
    }

    func testHelloWithoutLiveTokenFails() async {
        var step = 0
        StubURLProtocol.handler = { _ in
            step += 1
            return step == 1
                ? (200, Data(#"{"url":"https://c.example.test/t/ctok/index.html","refresh_after_ms":1000}"#.utf8))
                : (200, Data("event: hello\ndata: {\"seq\":1}\n\n".utf8))
        }
        do {
            try await api.addToBoard(pageId: "b1") { x, y in LiveBoard.sticky("hi", x: x, y: y) }
            XCTFail()
        } catch let APIError.server(status, _) {
            XCTAssertEqual(status, 403)
        } catch {
            XCTFail("\(error)")
        }
    }

    func testFitJPEGStaysUnderDataURLLimit() throws {
        var tried: [(Int, Int, Double)] = []
        let fit = try XCTUnwrap(fitJPEG(width: 4000, height: 3000) { w, h, q in
            tried.append((w, h, q))
            return Data(count: Int(Double(w * h) * q / 4))
        })
        XCTAssertLessThanOrEqual(dataURL(jpeg: fit.data).count, maxImageDataURL)
        XCTAssertEqual(tried[0].0, 1600)
        XCTAssertEqual(tried[0].1, 1200)
        XCTAssertEqual(fit.width * 3, fit.height * 4)
        XCTAssertTrue(dataURL(jpeg: fit.data).hasPrefix("data:image/jpeg;base64,"))
    }

    func testFitJPEGGivesUpWhenNothingFits() {
        XCTAssertNil(fitJPEG(width: 100, height: 100) { _, _, _ in Data(count: maxImageDataURL) })
    }

    func testSmallImageKeepsSize() throws {
        let fit = try XCTUnwrap(fitJPEG(width: 300, height: 200) { _, _, _ in Data(count: 1000) })
        XCTAssertEqual(fit.width, 300)
        XCTAssertEqual(fit.height, 200)
    }

    func testTextPageEscapesAndTitlesFromFirstLine() {
        let (title, file) = textPage("\n  Kế hoạch <Q4> & \"mục tiêu\"\nDòng 2")
        XCTAssertEqual(title, "Kế hoạch <Q4> & \"mục tiêu\"")
        XCTAssertEqual(file.path, "index.html")
        let html = String(decoding: file.data, as: UTF8.self)
        XCTAssertTrue(html.contains("Kế hoạch &lt;Q4&gt; &amp; &quot;mục tiêu&quot;"))
        XCTAssertTrue(html.contains("Dòng 2"))
        XCTAssertFalse(html.contains("<Q4>"))
        XCTAssertEqual(textPage("   ").0, "Shared note")
        XCTAssertEqual(textPage(String(repeating: "x", count: 200)).0.count, 80)
    }
}
