import UIKit
import XCTest
@testable import Artifold

final class ThumbnailLoaderTests: XCTestCase {
    private let url = URL(string: "https://content.test/t/abc/_thumb.jpg?sig=1")!
    private var seen: [URLRequest] = []

    override func tearDown() { StubURLProtocol.handler = nil }

    private func stub(_ status: Int, _ data: Data) {
        StubURLProtocol.handler = { [unowned self] req in
            seen.append(req)
            return (status, data)
        }
    }

    private func jpeg(width: CGFloat, height: CGFloat) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
        }()).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testSessionIsEphemeralWithoutCredentialsOrCache() {
        let c = ThumbnailLoader.makeSession().configuration
        XCTAssertNil(c.urlCache)
        XCTAssertNil(c.urlCredentialStorage)
        XCTAssertNil(c.httpCookieStorage)
        XCTAssertFalse(c.httpShouldSetCookies)
        XCTAssertEqual(c.httpCookieAcceptPolicy, .never)
        XCTAssertNil(c.httpAdditionalHeaders?["Authorization"])
    }

    func testRequestCarriesNoAuthorization() async {
        stub(200, jpeg(width: 40, height: 30))
        _ = await ThumbnailLoader(session: StubURLProtocol.session()).image(at: url)
        XCTAssertEqual(seen.count, 1)
        XCTAssertNil(seen.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(seen.first?.value(forHTTPHeaderField: "Cookie"))
    }

    func testDecodesAndBoundsSize() async throws {
        stub(200, jpeg(width: 60, height: 6000))
        let img = await ThumbnailLoader(session: StubURLProtocol.session()).image(at: url)
        let size = try XCTUnwrap(img).size
        XCTAssertLessThanOrEqual(max(size.width, size.height) * (img?.scale ?? 1), ThumbnailLoader.maxPixel)
    }

    func testOversizeRejected() async {
        stub(200, Data(count: ThumbnailLoader.maxBytes + 1))
        let img = await ThumbnailLoader(session: StubURLProtocol.session()).image(at: url)
        XCTAssertNil(img)
    }

    func testNon200IsNil() async {
        stub(404, jpeg(width: 40, height: 30))
        let img = await ThumbnailLoader(session: StubURLProtocol.session()).image(at: url)
        XCTAssertNil(img)
    }

    func testUndecodableIsNil() async {
        stub(200, Data("<!DOCTYPE html><html></html>".utf8))
        let img = await ThumbnailLoader(session: StubURLProtocol.session()).image(at: url)
        XCTAssertNil(img)
    }
}
