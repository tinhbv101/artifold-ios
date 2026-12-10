import XCTest
@testable import Artifold

@MainActor
final class DownloadTests: XCTestCase {
    private func dest(_ name: String) throws -> URL {
        let url = try FileSharing.destination(for: name)
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // Always a direct child of a fresh folder in tmp/Shared.
        XCTAssertEqual(url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL,
                       FileManager.default.temporaryDirectory.appendingPathComponent("Shared").standardizedFileURL)
        return url
    }

    func testDestinationStripsPathParts() throws {
        XCTAssertEqual(try dest("../x").lastPathComponent, "x")
        XCTAssertEqual(try dest("/etc/passwd").lastPathComponent, "passwd")
        XCTAssertEqual(try dest("Trang chủ.html").lastPathComponent, "Trang chủ.html")
    }

    func testDestinationFallsBackForEmptyNames() throws {
        for name in ["/", ".", "..", ""] {
            XCTAssertEqual(try dest(name).lastPathComponent, "download", name)
        }
    }

    func testDestinationTruncatesLongNamesKeepingExtension() throws {
        let url = try dest(String(repeating: "ủ", count: 300) + ".html")
        let name = url.lastPathComponent
        XCTAssertTrue(name.hasSuffix(".html"))
        XCTAssertLessThanOrEqual(name.utf8.count, 120)
        XCTAssertNoThrow(try Data("x".utf8).write(to: url))
    }

    func testNewDestinationRemovesEarlierFiles() throws {
        let first = try dest("a.html")
        try Data("x".utf8).write(to: first)
        let second = try dest("a.html")
        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
    }

    func testMayDownloadOnlyBlobDataOrContentOrigin() {
        let origin = URL(string: "https://content.test/t/abc/index.html")!
        XCTAssertTrue(WebConfig.mayDownload(URL(string: "blob:null/1b2c")!, origin: origin))
        XCTAssertTrue(WebConfig.mayDownload(URL(string: "blob:https://content.test/1b2c")!, origin: origin))
        XCTAssertTrue(WebConfig.mayDownload(URL(string: "data:text/html,hi")!, origin: origin))
        XCTAssertTrue(WebConfig.mayDownload(URL(string: "https://content.test/t/abc/file.zip")!, origin: origin))
        XCTAssertFalse(WebConfig.mayDownload(URL(string: "https://evil.test/a.zip")!, origin: origin))
        XCTAssertFalse(WebConfig.mayDownload(URL(string: "https://evil.test/a.zip")!, origin: nil))
        XCTAssertFalse(WebConfig.mayDownload(nil, origin: origin))
    }

    func testSizeLimit() {
        XCTAssertFalse(WebConfig.tooLarge(-1), "unknown length is checked while downloading")
        XCTAssertFalse(WebConfig.tooLarge(50 * 1024 * 1024))
        XCTAssertTrue(WebConfig.tooLarge(50 * 1024 * 1024 + 1))
    }

    func testDownloadGateHasCooldownAfterSheetCloses() {
        let now = Date()
        XCTAssertTrue(WebConfig.downloadAllowed(busy: false, lastDone: nil, now: now))
        XCTAssertFalse(WebConfig.downloadAllowed(busy: true, lastDone: nil, now: now))
        XCTAssertFalse(WebConfig.downloadAllowed(busy: false, lastDone: now.addingTimeInterval(-2.9), now: now))
        XCTAssertTrue(WebConfig.downloadAllowed(busy: false, lastDone: now.addingTimeInterval(-3), now: now))
    }
}
