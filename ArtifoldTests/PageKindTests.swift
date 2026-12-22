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

    func testExportsDecodeOrDefaultToEmpty() throws {
        XCTAssertEqual(try page().exportFormats, [], "absent on older servers")
        XCTAssertEqual(try page(#","exports":null"#).exportFormats, [])
        XCTAssertEqual(try page(#","exports":["pdf","png","docx"]"#).exportFormats, ["pdf", "png"])
    }

    func testNullExportURLDecodes() throws {
        XCTAssertNil(try page(#","kind":"design","export_url":null"#).exportUrl)
    }

    func testKindLabels() throws {
        XCTAssertEqual(try page(#","kind":"board""#).kindLabel, "Whiteboard")
        XCTAssertEqual(try page(#","kind":"design""#).kindLabel, "Design")
        XCTAssertNil(try page(#","kind":"something-new""#).kindLabel)
    }

    func testTasksAndFormKinds() throws {
        XCTAssertEqual(try page(#","kind":"tasks""#).kindLabel, "Tasks")
        XCTAssertEqual(try page(#","kind":"form""#).kindLabel, "Form")
        XCTAssertTrue(pageKinds.contains { $0 == ("tasks", "Tasks") })
        XCTAssertTrue(pageKinds.contains { $0 == ("form", "Form") })
        XCTAssertEqual(kindSymbol("tasks"), "rectangle.split.3x1")
        XCTAssertEqual(kindSymbol("form"), "list.bullet.rectangle")
    }

    func testDatabaseKind() throws {
        XCTAssertEqual(try page(#","kind":"db""#).kindLabel, "Database")
        XCTAssertTrue(pageKinds.contains { $0 == ("db", "Database") })
        XCTAssertEqual(kindSymbol("db"), "cylinder.split.1x2")
        XCTAssertNotNil(UIImage(systemName: kindSymbol("db")))
    }

    func testDashboardKind() throws {
        XCTAssertEqual(try page(#","kind":"dashboard""#).kindLabel, "Dashboard")
        XCTAssertTrue(pageKinds.contains { $0 == ("dashboard", "Dashboard") })
        XCTAssertEqual(kindSymbol("dashboard"), "chart.bar")
        XCTAssertNotNil(UIImage(systemName: kindSymbol("dashboard")))
    }

    func testThumbRevKeysTheCache() throws {
        let p = try page(#","kind":"board","thumb_rev":1765360000"#)
        XCTAssertEqual(p.thumbRev, 1765360000)
        XCTAssertEqual(p.thumbKey, "p1@1@1765360000")
    }

    func testMissingThumbRevIsZero() throws {
        let p = try page()
        XCTAssertNil(p.thumbRev)
        XCTAssertEqual(p.thumbKey, "p1@1@0")
    }

    func testLivePageWithThumbWaitsForImage() throws {
        let json = base.replacingOccurrences(of: #""thumb_url":null"#, with: #""thumb_url":"https://content.test/t/p1/_thumb.jpg""#)
        let p = try APIClient.decoder.decode(Page.self, from: Data((json + #","kind":"board"}"#).utf8))
        XCTAssertNotNil(p.thumbUrl)
        XCTAssertNil(p.thumbIcon(loaded: false))
        XCTAssertEqual(p.thumbIcon(loaded: true), "scribble.variable")
    }

    func testLivePageWithoutThumbShowsKindIcon() throws {
        XCTAssertEqual(try page(#","kind":"sheet""#).thumbIcon(loaded: false), "tablecells")
        XCTAssertEqual(try page().thumbIcon(loaded: false), "doc.richtext")
    }

    func testExportFilename() {
        XCTAssertEqual(exportFilename(title: "Q4 plan"), "Q4 plan.xlsx")
        XCTAssertEqual(exportFilename(title: "a/b:c"), "a-b-c.xlsx")
        XCTAssertEqual(exportFilename(title: "  "), "Sheet.xlsx")
        XCTAssertEqual(exportFilename(title: "a/b", ext: "pdf"), "a-b.pdf")
        XCTAssertEqual(exportFilename(title: "  ", ext: "png"), "Page.png")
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
