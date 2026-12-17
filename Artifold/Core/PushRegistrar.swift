import Foundation
import UIKit

/// The slice of UIApplication the registrar needs, so tests can fake it.
@MainActor protocol PushSystem: AnyObject {
    func unregisterForRemoteNotifications()
}

extension UIApplication: PushSystem {}

/// Registers this device's APNs token with the signed-in server.
@MainActor
final class PushRegistrar {
    let platform: String
    private let timeout: TimeInterval
    private let requestTimeout: TimeInterval
    private weak var system: PushSystem?
    // In memory only: every launch registers again, which heals rows the server pruned.
    private var registered: String?
    private var inFlight: (task: Task<Void, Never>, token: String)?
    // Bumped by sign-out and 401, so a POST that lands afterwards is not recorded as registered.
    private var epoch = 0

    nonisolated static func platform(debug: Bool) -> String { debug ? "apns_sandbox" : "apns" }

    /// Debug builds are signed with the development `aps-environment`, so their tokens are sandbox tokens.
    nonisolated static var current: String {
        #if DEBUG
        platform(debug: true)
        #else
        platform(debug: false)
        #endif
    }

    nonisolated static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }

    init(platform: String = PushRegistrar.current, timeout: TimeInterval = 5, requestTimeout: TimeInterval? = nil,
         system: PushSystem? = nil) {
        self.platform = platform
        self.timeout = timeout
        self.requestTimeout = requestTimeout ?? timeout
        self.system = system
    }

    /// True when this server sends APNs pushes, so asking for permission makes sense.
    func wanted(push: [String]?) -> Bool { push?.contains("apns") == true }

    /// Never throws; a failure is retried on the next launch or token callback.
    func register(api: APIClient, push: [String]?, token: String) async {
        guard wanted(push: push), token != registered, inFlight?.token != token else { return }
        let started = epoch
        let platform = platform
        let task = Task {
            guard (try? await api.registerPush(platform: platform, token: token)) != nil, self.epoch == started else { return }
            self.registered = token
        }
        inFlight = (task, token)
        await task.value
        if inFlight?.task == task { inFlight = nil }
    }

    /// Best effort before sign-out: waits for an in-flight POST, then deletes the row, all within `timeout`. Never throws.
    func unregister(api: APIClient) async {
        let pending = inFlight
        let token = registered ?? pending?.token
        reset()
        guard let token else { return }
        let platform = platform
        let requestTimeout = requestTimeout
        await bounded(timeout) {
            await pending?.task.value
            try? await api.unregisterPush(platform: platform, token: token, timeout: requestTimeout)
        }
    }

    /// The session is already gone (401): no DELETE is possible, so only the local side is dropped.
    func forget() { reset() }

    private func reset() {
        epoch += 1
        registered = nil
        inFlight = nil
        // Backstop: APNs answers 410 for the old token, so the server prunes any row this missed.
        system?.unregisterForRemoteNotifications()
    }
}

/// Runs `work` but returns after `seconds` at most, cancelling it.
@MainActor private func bounded(_ seconds: TimeInterval, _ work: @escaping @MainActor () async -> Void) async {
    let task = Task { await work() }
    let timer = Task { try await Task.sleep(for: .seconds(seconds)); task.cancel() }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        let once = Once(done)
        Task { await task.value; once.fire() }
        Task { _ = await timer.result; once.fire() }
    }
    timer.cancel()
}

/// Resumes a continuation exactly once, whichever caller comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ c: CheckedContinuation<Void, Never>) { continuation = c }
    func fire() {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }
}
