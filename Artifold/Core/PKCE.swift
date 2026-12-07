import CryptoKit
import Foundation
import Security

/// RFC 7636 helpers for the mobile sign-in flow.
enum PKCE {
    static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("SecRandomCopyBytes failed")
        }
        return Data(bytes).base64URL
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    static func startURL(base: URL, challenge: String) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("auth/mobile/start"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "code_challenge", value: challenge)]
        return c.url!
    }

    /// Reads the one-time code from `artifold://auth?code=…`; anything else is rejected.
    static func code(from url: URL) -> String? {
        guard url.scheme == "artifold", url.host == "auth" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "code" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
