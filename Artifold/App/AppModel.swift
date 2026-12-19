import Foundation
import SwiftUI
import UserNotifications
import WebKit
import WidgetKit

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
    let offline = OfflineStore.shared
    let pending = PendingOpsStore.shared
    let isMock: Bool
    let isRunningTests = NSClassFromString("XCTestCase") != nil
    private(set) var user: User?
    private(set) var started = false
    var startError: String?
    /// Unread notifications; the app icon badge follows it.
    var unread = 0 {
        didSet { if unread != oldValue, !isRunningTests { UNUserNotificationCenter.current().setBadgeCount(unread) } }
    }
    /// A page to open once signed in, from a notification tap.
    var pendingPage: PageRoute?
    private let push = PushRegistrar(system: NSClassFromString("XCTestCase") == nil ? UIApplication.shared : nil)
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
            api = APIClient(baseURL: base, tokens: Self.sharedKeychain())
        }
        #else
        isMock = false
        api = APIClient(baseURL: Self.productionURL, tokens: Self.sharedKeychain())
        #endif
        api.onUnauthorized = { [weak self] in
            // The session is gone, so the server row cannot be deleted from here.
            self?.push.forget()
            self?.clearLocalData()
        }
    }

    private static func sharedKeychain() -> KeychainTokenStore {
        let store = KeychainTokenStore()
        store.moveToSharedGroup()
        return store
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
            let me = try await api.me()
            user = me
            unread = me.unread ?? unread
            startError = nil
            syncPins()
            await setUpPush(me)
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
        // The token response has no `push`; `me` does.
        Task { await refreshUser() }
    }

    /// Asks once for permission and fetches the APNs token on every launch; the token arrives in `pushToken`.
    private func setUpPush(_ me: User) async {
        guard push.wanted(push: me.push), !isMock else { return }
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        guard await center.notificationSettings().authorizationStatus != .denied else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func syncPins() {
        guard !isRunningTests else { return }
        SharedStore.shared.baseURL = isMock ? nil : api.baseURL
        Task {
            guard user != nil, let pages = try? await api.pageList(filter: PageFilter(tab: .all)).pages, user != nil else { return }
            SharedStore.shared.widget = WidgetState(signedIn: true, pins: widgetPins(pages))
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func togglePin(id: String, _ on: Bool) async throws {
        try await api.setPinned(id: id, on)
        syncPins()
    }

    func open(_ url: URL) {
        if let id = pageID(from: url) { pendingPage = PageRoute(id: id) }
    }

    func pushToken(_ token: Data) {
        guard let user else { return }
        Task { await push.register(api: api, push: user.push, token: PushRegistrar.hex(token)) }
    }

    /// A tapped notification; the pages screen opens it once signed in.
    func openFromPush(_ info: [AnyHashable: Any]) {
        if let route = pushRoute(info) { pendingPage = route }
    }

    func markPageRead(_ pageId: String) {
        Task { if let left = try? await api.markPageRead(pageId) { unread = left } }
    }

    /// A push arrived in the foreground: only the count changes.
    func refreshUnread() async {
        guard api.tokens.token != nil, let me = try? await api.me() else { return }
        unread = me.unread ?? unread
    }

    func signOut() async {
        await push.unregister(api: api)
        try? await api.logout()
        api.tokens.token = nil
        clearLocalData()
    }

    /// Drops what pages left on the device: thumbnails and the web views' storage and cache.
    private func clearLocalData() {
        user = nil
        unread = 0
        pendingPage = nil
        ThumbnailCache.shared.clear()
        offline.clear()
        pending.clear()
        if !isRunningTests {
            SharedStore.shared.widget = WidgetState()
            WidgetCenter.shared.reloadAllTimelines()
        }
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) {}
    }
}
