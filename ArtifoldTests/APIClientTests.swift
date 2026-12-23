import XCTest
@testable import Artifold

@MainActor
final class APIClientTests: XCTestCase {
    private var tokens: MemoryTokenStore!
    private var api: APIClient!
    private var seen: [URLRequest] = []

    override func setUp() {
        tokens = MemoryTokenStore(token: "tok")
        api = APIClient(baseURL: URL(string: "https://example.test")!, tokens: tokens,
                        session: StubURLProtocol.session())
        seen = []
    }

    override func tearDown() { StubURLProtocol.handler = nil; StubURLProtocol.headers = [:] }

    private func stub(_ status: Int, _ json: String) {
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            return (status, Data(json.utf8))
        }
    }

    func testPagesDecodesFieldsAndSendsBearerAndQuery() async throws {
        stub(200, """
        {"pages":[{"id":"p1","title":"Q4 plan","version":3,"owner":{"email":"a@x.io","name":"An"},
         "role":"owner","visibility":"team","pinned":true,"deleted_at":null,
         "updated_at":"2026-12-07T08:30:00Z","thumb_url":"https://c.test/t/abc/index.html"},
         {"id":"p2","title":"Old","version":1,"owner":{"email":"b@x.io","name":""},
         "role":"viewer","visibility":"shared","pinned":false,"deleted_at":"2026-12-06T01:02:03.123456Z",
         "updated_at":"2026-12-06T01:02:03.5Z","thumb_url":null}]}
        """)
        let pages = try await api.pages(tab: .shared, query: "q 4")
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].title, "Q4 plan")
        XCTAssertEqual(pages[0].role, .owner)
        XCTAssertEqual(pages[0].visibility, .team)
        XCTAssertTrue(pages[0].pinned)
        XCTAssertEqual(pages[0].thumbUrl?.host, "c.test")
        XCTAssertEqual(pages[0].updatedAt, ISO8601DateFormatter().date(from: "2026-12-07T08:30:00Z"))
        XCTAssertNotNil(pages[1].deletedAt, "fractional seconds must decode")
        XCTAssertNil(pages[1].thumbUrl)

        let req = try XCTUnwrap(seen.first)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertNil(req.value(forHTTPHeaderField: "Cookie"))
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(req.url!.path, "/api/v1/pages")
        XCTAssertEqual(items, [URLQueryItem(name: "tab", value: "shared"), URLQueryItem(name: "q", value: "q 4")])
    }

    func testPageDetailSaysWhetherTheFrameIsAShell() async throws {
        let json = """
        {"id":"p1","title":"T","version":2,"owner":{"email":"a@x.io","name":"An"},"role":"editor","kind":"doc",
         "visibility":"private","pinned":false,"deleted_at":null,"updated_at":"2026-12-07T08:30:00Z",
         "thumb_url":null,"frame_url":"https://c.test/t/zz/index.html","refresh_after_ms":600000
        """
        let url = URL(string: "https://c.test/t/zz/index.html")!
        stub(200, json + "}")
        let older = try await api.page(id: "p1")
        XCTAssertEqual(older.frame, PageFrame(url: url, version: 2, kind: "doc", shell: false))
        stub(200, json + #","shell":true}"#)
        let newer = try await api.page(id: "p1")
        XCTAssertEqual(newer.frame, PageFrame(url: url, version: 2, kind: "doc", shell: true))
    }

    func testRestoreThatWidensAccessAsksThenConfirmsWithTheServersValue() async throws {
        stub(409, #"{"error":"x","added_users":3,"added_pages":2,"confirm":"h4sh"}"#)
        do {
            _ = try await api.restore(id: "p1")
            XCTFail("expected a question")
        } catch let e as APIError {
            XCTAssertEqual(e, .accessGrows(users: 3, pages: 2, confirm: "h4sh"))
            XCTAssertEqual(e.errorDescription, "Restoring gives 3 people new or higher access, on 2 pages.")
        }
        XCTAssertEqual(APIError.accessGrows(users: 1, pages: 1, confirm: "h").errorDescription,
                       "Restoring gives 1 person new or higher access, on 1 page.")
        XCTAssertTrue(StubURLProtocol.body(of: seen[0]).isEmpty)
        do { _ = try await api.restore(id: "p1", confirm: "h4sh") } catch {}
        XCTAssertEqual(String(decoding: StubURLProtocol.body(of: seen[1]), as: UTF8.self), #"{"confirm":"h4sh"}"#)
        stub(409, #"{"error":"page changed","current_version":4}"#)
        do {
            _ = try await api.restore(id: "p1")
            XCTFail("expected a conflict")
        } catch let e as APIError {
            guard case .server(status: 409, _) = e else { return XCTFail("\(e)") }
        }
    }

    func testPublicDataAsksWithTheServersTextThenResendsWithItsValue() async throws {
        let question = #"{"error":"Anyone would see “Budget”.","confirm":"h4sh"}"#
        let asked = APIError.needsConfirm(message: "Anyone would see “Budget”.", confirm: "h4sh")
        stub(409, question)
        do {
            _ = try await api.setPublicLink(id: "p1", true)
            XCTFail("expected a question")
        } catch let e as APIError {
            XCTAssertEqual(e, asked)
            XCTAssertEqual(ConfirmQuestion(e, pageId: "p1")?.message, "Anyone would see “Budget”.")
            XCTAssertEqual(ConfirmQuestion(e, pageId: "p1")?.confirm, "h4sh")
        }
        XCTAssertTrue(StubURLProtocol.body(of: seen[0]).isEmpty)
        do {
            _ = try await api.restore(id: "p1")
            XCTFail("expected a question")
        } catch let e as APIError {
            XCTAssertEqual(e, asked)
        }
        stub(200, #"{"public_url":"https://app.example.test/p/x"}"#)
        let url = try await api.setPublicLink(id: "p1", true, confirm: "h4sh")
        XCTAssertEqual(url?.absoluteString, "https://app.example.test/p/x")
        let again = try XCTUnwrap(seen.last)
        XCTAssertEqual(again.httpMethod, "PUT")
        XCTAssertEqual(again.url?.path, "/api/v1/pages/p1/public-link")
        XCTAssertEqual(String(decoding: StubURLProtocol.body(of: again), as: UTF8.self), #"{"confirm":"h4sh"}"#)
    }

    func testSecuritySettingsAreOnTheServer() {
        XCTAssertEqual(api.securityURL, api.baseURL.appendingPathComponent("settings/passkeys"))
    }

    func testPageDetailDecodesFlattenedFrameURL() async throws {
        stub(200, """
        {"id":"p1","title":"T","version":2,"owner":{"email":"a@x.io","name":"An"},"role":"editor",
         "visibility":"private","pinned":false,"deleted_at":null,"updated_at":"2026-12-07T08:30:00Z",
         "thumb_url":null,"frame_url":"https://c.test/t/zz/index.html","refresh_after_ms":600000}
        """)
        let d = try await api.page(id: "p1")
        XCTAssertEqual(d.page.role, .editor)
        XCTAssertEqual(d.frameUrl.absoluteString, "https://c.test/t/zz/index.html")
        XCTAssertEqual(d.refreshAfterMs, 600000)
    }

    func testTokenExchangeSendsSnakeCaseBodyAndDecodesUser() async throws {
        stub(200, #"{"token":"sess-1","user":{"id":7,"email":"a@x.io","name":"An","avatar_url":"","is_admin":true}}"#)
        let out = try await api.exchange(code: "c1", verifier: "v1")
        XCTAssertEqual(out.token, "sess-1")
        XCTAssertEqual(out.user.id, 7)
        XCTAssertTrue(out.user.isAdmin)

        let req = try XCTUnwrap(seen.first)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url!.path, "/api/v1/auth/token")
        let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as! [String: String]
        XCTAssertEqual(body, ["code": "c1", "code_verifier": "v1"])
    }

    func testErrorBodyMessageIsSurfaced() async {
        stub(403, #"{"error":"not allowed"}"#)
        do {
            _ = try await api.me()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 403, message: "not allowed"))
            XCTAssertEqual(tokens.token, "tok", "only 401 clears the token")
        }
    }

    func testUnauthorizedClearsTokenAndNotifies() async {
        stub(401, #"{"error":"unauthorized"}"#)
        var notified = false
        api.onUnauthorized = { notified = true }
        do {
            _ = try await api.me()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
        XCTAssertNil(tokens.token)
        XCTAssertTrue(notified)
    }

    func testNoContentAndCommentsDecode() async throws {
        stub(204, "")
        try await api.setPinned(id: "p1", true)
        XCTAssertEqual(seen.last?.httpMethod, "PUT")
        XCTAssertEqual(seen.last?.url?.path, "/api/v1/pages/p1/pin")

        stub(200, """
        {"comments":[{"id":5,"body":"Nice","created_at":"2026-12-07T08:30:00Z",
         "author":{"email":"a@x.io","name":"An"},"can_delete":true}]}
        """)
        let c = try await api.comments(id: "p1")
        XCTAssertEqual(c.first?.id, 5)
        XCTAssertEqual(c.first?.author.name, "An")
        XCTAssertTrue(c.first!.canDelete)
    }

    func testSharingDecodesNullPublicURL() async throws {
        stub(200, #"{"shares":[{"email":"b@x.io","role":"editor"}],"team_role":"viewer","public_url":null}"#)
        let s = try await api.sharing(id: "p1")
        XCTAssertEqual(s.shares, [Share(email: "b@x.io", role: "editor")])
        XCTAssertEqual(s.teamRole, "viewer")
        XCTAssertNil(s.publicUrl)
    }

    func testUploadKeepsRelativePathsInMultipart() async throws {
        stub(200, """
        {"id":"p9","title":"Site","version":1,"owner":{"email":"a@x.io","name":"An"},"role":"owner",
         "visibility":"private","pinned":false,"deleted_at":null,"updated_at":"2026-12-07T08:30:00Z","thumb_url":null}
        """)
        let page = try await api.createPage(title: "Site", files: [
            UploadFile(path: "index.html", data: Data("<h1>hi</h1>".utf8)),
            UploadFile(path: "css/site.css", data: Data("h1{}".utf8)),
        ])
        XCTAssertEqual(page.id, "p9")
        let req = try XCTUnwrap(seen.first)
        XCTAssertTrue(req.value(forHTTPHeaderField: "Content-Type")!.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: StubURLProtocol.body(of: req), as: UTF8.self)
        XCTAssertTrue(body.contains(#"name="title""#))
        XCTAssertTrue(body.contains(#"name="files"; filename="css/site.css""#))
        XCTAssertTrue(body.contains("h1{}"))
    }

    func testKeysAndWhitelistDecode() async throws {
        stub(200, #"{"keys":[{"id":3,"name":"Laptop","prefix":"ak_7f","created_at":"2026-11-02T08:00:00Z","last_used_at":null,"revoked_at":"2026-12-01T00:00:00Z"}]}"#)
        let keys = try await api.keys()
        XCTAssertEqual(keys.first?.id, 3)
        XCTAssertNotNil(keys.first?.revokedAt)

        stub(200, #"{"allowed":[{"email":"a@x.io","added_at":"2026-10-01T00:00:00Z"}],"admin_email":"a@x.io"}"#)
        let m = try await api.members()
        XCTAssertEqual(m.allowed.map(\.email), ["a@x.io"])
        XCTAssertEqual(m.adminEmail, "a@x.io")
    }

    func testStale401DoesNotClearANewerToken() async {
        StubURLProtocol.handler = { [unowned self] req in
            tokens.token = "new"  // user signed in again while the old request was in flight
            return (401, Data())
        }
        _ = try? await api.me()
        XCTAssertEqual(tokens.token, "new")
    }

    func testExportSheetSendsBearerAndSurfacesBusyMessage() async throws {
        stub(200, "PK-bytes")
        let file = try await api.export(id: "s1", format: "xlsx")
        XCTAssertEqual(file.data, Data("PK-bytes".utf8))
        XCTAssertNil(file.name, "no Content-Disposition")
        XCTAssertEqual(seen.last?.url?.path, "/api/v1/pages/s1/export.xlsx")
        XCTAssertEqual(seen.last?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")

        stub(503, #"{"error":"export busy, try again shortly"}"#)
        do {
            _ = try await api.export(id: "s1", format: "xlsx")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "export busy, try again shortly")
        }
    }

    func testExportPdfUsesRouteBearerLongTimeoutAndServerName() async throws {
        stub(200, "%PDF-bytes")
        StubURLProtocol.headers = ["Content-Disposition": #"attachment; filename="Ke hoach.pdf"; filename*=UTF-8''K%E1%BA%BF%20ho%E1%BA%A1ch.pdf"#]
        let file = try await api.export(id: "p1", format: "pdf")
        XCTAssertEqual(file.data, Data("%PDF-bytes".utf8))
        XCTAssertEqual(file.name, "Kế hoạch.pdf")
        let req = try XCTUnwrap(seen.last)
        XCTAssertEqual(req.url?.path, "/api/v1/pages/p1/export.pdf")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(req.timeoutInterval, APIClient.exportTimeout, "a render can take 30 s")
    }

    func testExportPngFallsBackToASCIIName() async throws {
        stub(200, "png-bytes")
        StubURLProtocol.headers = ["Content-Disposition": #"attachment; filename="plan.png""#]
        let file = try await api.export(id: "p1", format: "png")
        XCTAssertEqual(file.name, "plan.png")
        XCTAssertEqual(seen.last?.url?.path, "/api/v1/pages/p1/export.png")
    }

    func testExportShowsServerMessageAndRefusesUnknownFormat() async {
        stub(409, #"{"error":"Đang xuất một file khác"}"#)
        do {
            _ = try await api.export(id: "p1", format: "pdf")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Đang xuất một file khác")
        }
        seen = []
        do {
            _ = try await api.export(id: "p1", format: "html")
            XCTFail("expected error")
        } catch {
            XCTAssertTrue(seen.isEmpty, "no request for an unknown format")
        }
    }

    func testExportRefusesFilesOver50MBByContentLength() async {
        stub(200, "tiny")
        StubURLProtocol.headers = ["Content-Length": String(50 * 1024 * 1024 + 1)]
        do {
            _ = try await api.export(id: "p1", format: "pdf")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .tooLarge)
            XCTAssertEqual(error.localizedDescription, "The file is larger than 50 MB.")
        }
    }

    func testExportStopsReadingOnceOverTheCap() async {
        stub(200, String(repeating: "x", count: 11))
        do {
            _ = try await api.export(id: "p1", format: "png", maxBytes: 10)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .tooLarge)
        }
        stub(200, String(repeating: "x", count: 10))
        let file = try? await api.export(id: "p1", format: "png", maxBytes: 10)
        XCTAssertEqual(file?.data.count, 10)
    }

    func testExportForcesTheRequestedExtension() async throws {
        stub(200, "bytes")
        for (header, want) in [(#"attachment; filename="plan""#, "plan.pdf"), (#"attachment; filename="x.bin""#, "x.bin.pdf"),
                               (#"attachment; filename="Q4.PDF""#, "Q4.PDF")] {
            StubURLProtocol.headers = ["Content-Disposition": header]
            let file = try await api.export(id: "p1", format: "pdf")
            XCTAssertEqual(file.name, want, header)
        }
    }

    // The session limit must not cut the export's 90 s below the request's own.
    func testDefaultSessionAllowsTheExportTimeout() {
        XCTAssertGreaterThanOrEqual(APIClient.makeSession().configuration.timeoutIntervalForRequest, APIClient.exportTimeout)
        XCTAssertGreaterThanOrEqual(APIClient.exportTimeout, 45)
    }

    func testDispositionFilename() {
        XCTAssertNil(dispositionFilename(nil))
        XCTAssertNil(dispositionFilename("attachment"))
        XCTAssertEqual(dispositionFilename(#"attachment; filename=a.pdf"#), "a.pdf")
        XCTAssertEqual(dispositionFilename(#"attachment; FILENAME*=utf-8''b%20c.png; filename="x.png""#), "b c.png")
    }

    func testEmailPathSegmentIsEncoded() async throws {
        stub(204, "")
        try await api.unshare(id: "p1", email: "a/../b?c@x.io")
        let url = try XCTUnwrap(seen.first?.url)
        XCTAssertEqual(url.path(percentEncoded: true), "/api/v1/pages/p1/shares/a%2F..%2Fb%3Fc@x.io")
        XCTAssertNil(url.query)
    }

    // A redirect off the API origin must not carry the bearer token.
    func testRedirectGuardFollowsOnlySameOrigin() async {
        let guard_ = RedirectGuard(base: URL(string: "https://example.test")!)
        let task = URLSession.shared.dataTask(with: URL(string: "https://example.test/api/v1/me")!)
        let moved = HTTPURLResponse(url: URL(string: "https://example.test/api/v1/me")!, statusCode: 302,
                                    httpVersion: nil, headerFields: nil)!
        func follow(_ s: String) async -> URLRequest? {
            var r = URLRequest(url: URL(string: s)!)
            r.setValue("Bearer tok", forHTTPHeaderField: "Authorization")
            return await guard_.urlSession(.shared, task: task, willPerformHTTPRedirection: moved, newRequest: r)
        }
        let same = await follow("https://example.test/api/v1/other")
        XCTAssertEqual(same?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        for other in ["https://evil.test/x", "http://example.test/x", "https://example.test:8443/x"] {
            let got = await follow(other)
            XCTAssertNil(got, other)
        }
    }
}
