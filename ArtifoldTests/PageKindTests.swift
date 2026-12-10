import XCTest
@testable import Artifold

@MainActor
final class PageKindTests: XCTestCase {
    private let base = """
    {"id":"p1","title":"T","version":1,"owner":{"email":"a@x.io","name":"An"},"role":"owner",
     "visibility":"private","pinned":false,"deleted_at":null,"updated_at":"2026-12-07T08:30:00Z","thumb_url":null
    """

    private func page(_ extra: String = "") throws -> Page {
        try APIClient.decoder.decode(Page.self, from: Data((base + extra + "}").utf8))
    }

    func testDecodesWithoutKindOrExportURL() throws {
        let p = try page()
        XCTAssertNil(p.kind)
        XCTAssertNil(p.exportUrl)
        XCTAssertNil(p.kindLabel)
    }

    func testDecodesKindAndExportURL() throws {
        let p = try page(#","kind":"sheet","export_url":"https://app.test/api/v1/pages/p1/export.xlsx""#)
        XCTAssertEqual(p.kind, "sheet")
        XCTAssertEqual(p.exportUrl?.path, "/api/v1/pages/p1/export.xlsx")
        XCTAssertEqual(p.kindLabel, "Sheet")
    }

    func testNullExportURLDecodes() throws {
        XCTAssertNil(try page(#","kind":"design","export_url":null"#).exportUrl)
    }

    func testKindLabels() throws {
        XCTAssertEqual(try page(#","kind":"board""#).kindLabel, "Whiteboard")
        XCTAssertEqual(try page(#","kind":"design""#).kindLabel, "Design")
        XCTAssertNil(try page(#","kind":"something-new""#).kindLabel)
    }

    func testExportFilename() {
        XCTAssertEqual(exportFilename(title: "Q4 plan"), "Q4 plan.xlsx")
        XCTAssertEqual(exportFilename(title: "a/b:c"), "a-b-c.xlsx")
        XCTAssertEqual(exportFilename(title: "  "), "Sheet.xlsx")
    }

    // A live page keeps its stream on a live token; reloading would drop unsaved input.
    func testLivePagesKeepTheirFrameOnResume() {
        XCTAssertTrue(needsFreshFrame(kind: nil, elapsed: 601, refreshAfter: 600))
        XCTAssertFalse(needsFreshFrame(kind: nil, elapsed: 599, refreshAfter: 600))
        for k in ["board", "sheet", "design"] {
            XCTAssertFalse(needsFreshFrame(kind: k, elapsed: 3600, refreshAfter: 600), k)
        }
    }
}
