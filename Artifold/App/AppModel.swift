import Foundation
import SwiftUI
import WebKit

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@Observable @MainActor
final class AppModel {
    let api: APIClient
    let isMock: Bool
    let isRunningTests = NSClassFromString("XCTestCase") != nil
    private(set) var user: User?
    private(set) var started = false
    var startError: String?
    var theme: Theme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }

    init() {
        let defaults = UserDefaults.standard
        theme = Theme(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        #if DEBUG
        // Debug-only overrides, e.g. `-ArtifoldBaseURL http://localhost:8080` or `-ArtifoldMock YES`.
        isMock = defaults.bool(forKey: "ArtifoldMock")
        let base = defaults.string(forKey: "ArtifoldBaseURL").flatMap(URL.init(string:)) ?? Self.productionURL
        if isMock {
            StubURLProtocol.handler = MockServer.respond
            api = APIClient(baseURL: MockServer.baseURL, tokens: MemoryTokenStore(), session: StubURLProtocol.session())
        } else {
            api = APIClient(baseURL: base, tokens: KeychainTokenStore())
        }
        #else
        isMock = false
        api = APIClient(baseURL: Self.productionURL, tokens: KeychainTokenStore())
        #endif
        api.onUnauthorized = { [weak self] in self?.clearLocalData() }
    }

    /// From `ARTIFOLD_BASE_URL` in Config/Local.xcconfig, via Info.plist.
    static let productionURL: URL = {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "ArtifoldBaseURL") as? String,
              let url = URL(string: s), url.host() != nil else {
            fatalError("Set ARTIFOLD_BASE_URL in mobile/ios/Config/Local.xcconfig")
        }
        return url
    }()

    func start() async {
        guard !started, !isRunningTests else { return }
        started = true
        await refreshUser()
    }

    func refreshUser() async {
        guard api.tokens.token != nil else { return }
        do {
            user = try await api.me()
            startError = nil
        } catch APIError.unauthorized {
            user = nil
        } catch {
            startError = error.localizedDescription
        }
    }

    func signIn(code: String, verifier: String) async throws {
        let out = try await api.exchange(code: code, verifier: verifier)
        api.tokens.token = out.token
        user = out.user
    }

    func signOut() async {
        try? await api.logout()
        api.tokens.token = nil
        clearLocalData()
    }

    /// Drops what pages left on the device: thumbnails and the web views' storage and cache.
    private func clearLocalData() {
        user = nil
        ThumbnailCache.shared.clear()
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) {}
    }
}
