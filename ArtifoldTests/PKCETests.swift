import XCTest
@testable import Artifold

final class PKCETests: XCTestCase {
    func testChallengeMatchesRFC7636AppendixB() {
        XCTAssertEqual(
            PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierIsRandomBase64URLWithinSpecLength() {
        let a = PKCE.makeVerifier(), b = PKCE.makeVerifier()
        XCTAssertNotEqual(a, b)
        XCTAssertTrue((43...128).contains(a.count))
        XCTAssertNil(a.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
    }

    func testCallbackCodeIsReadOnlyFromArtifoldAuthURL() {
        XCTAssertEqual(PKCE.code(from: URL(string: "artifold://auth?code=abc123")!), "abc123")
        XCTAssertNil(PKCE.code(from: URL(string: "artifold://other?code=abc")!))
        XCTAssertNil(PKCE.code(from: URL(string: "https://auth?code=abc")!))
        XCTAssertNil(PKCE.code(from: URL(string: "artifold://auth")!))
    }

    func testStartURLCarriesChallenge() {
        let url = PKCE.startURL(base: URL(string: "https://app.example.com")!, challenge: "xyz")
        XCTAssertEqual(url.absoluteString, "https://app.example.com/auth/mobile/start?code_challenge=xyz")
    }
}
