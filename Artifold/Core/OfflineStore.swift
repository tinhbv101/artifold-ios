import CryptoKit
import Foundation

struct OfflineEntry: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let at: Date
    var kind: String? = nil
}

final class OfflineStore: @unchecked Sendable {
    static let shared = OfflineStore(dir: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("offline"))

    private let dir: URL
    private let max: Int
    private let now: () -> Date
    private let lock = NSLock()
    private var index: URL { dir.appendingPathComponent("index.json") }

    init(dir: URL, max: Int = 20, now: @escaping () -> Date = Date.init) {
        self.dir = dir
        self.max = max
        self.now = now
    }

    func archive(_ id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name + ".webarchive")
    }

    func entries() -> [OfflineEntry] {
        lock.lock()
        defer { lock.unlock() }
        return read()
    }

    func find(_ id: String) -> URL? {
        entries().contains { $0.id == id } ? archive(id) : nil
    }

    func store(_ data: Data, id: String, title: String, kind: String? = nil) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard (try? data.write(to: archive(id), options: .atomic)) != nil else { return }
        saved(id, title: title, kind: kind)
    }

    func saved(_ id: String, title: String, kind: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: archive(id).path) else { return }
        let all = [OfflineEntry(id: id, title: title, at: now(), kind: kind)] + read().filter { $0.id != id }
        all.dropFirst(max).forEach { try? FileManager.default.removeItem(at: archive($0.id)) }
        write(Array(all.prefix(max)))
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: archive(id))
        write(read().filter { $0.id != id })
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: dir)
    }

    private func read() -> [OfflineEntry] {
        guard let data = try? Data(contentsOf: index), let list = try? JSONDecoder().decode([OfflineEntry].self, from: data) else { return [] }
        return list.filter { FileManager.default.fileExists(atPath: archive($0.id).path) }.sorted { $0.at > $1.at }
    }

    private func write(_ list: [OfflineEntry]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: index, options: .atomic)
    }
}

func isNetworkFailure(_ error: Error) -> Bool {
    guard let e = error as? URLError else { return false }
    return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(e.code)
}

let offlineEditKinds: Set<String> = ["doc", "sheet"]
let maxPendingChars = 4 * 1024 * 1024

struct PendingOps: Equatable {
    let json: Data
    let count: Int

    static let empty = PendingOps(canonical: Data("[]".utf8), count: 0)

    private init(canonical: Data, count: Int) {
        json = canonical
        self.count = count
    }

    init?(array: Any) {
        guard let list = array as? [[String: Any]],
              let data = try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]) else { return nil }
        self.init(canonical: data, count: list.count)
    }

    init?(json: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: json) else { return nil }
        self.init(array: value)
    }

    var isEmpty: Bool { count == 0 }

    var withoutIfSeq: PendingOps {
        guard let list = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return self }
        return PendingOps(array: list.map { $0.filter { $0.key != "if_seq" } }) ?? self
    }
}

struct SyncStatus {
    let known: Bool
    let live: Bool
    let edit: Bool
    let ops: PendingOps
}

let syncProbe = "(() => { const c = window.Live && window.Live.connections && window.Live.connections[0]; "
    + "if (!c) return null; return JSON.stringify({ known: Boolean(c.me), live: Boolean(c.live), "
    + "edit: Boolean(c.me && c.me.canEdit), ops: c.outbox.unsentOps() }); })()"

func boundedJs(_ expr: String, max: Int) -> String {
    "(() => { try { const c = (\(expr)); "
        + "return c === null ? null : typeof c === 'string' && c.length <= \(max) ? c : false; } catch (e) { return false; } })()"
}

func parseSyncStatus(_ raw: String?) -> SyncStatus? {
    guard let raw, let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
          let list = o["ops"], let ops = PendingOps(array: list) else { return nil }
    return SyncStatus(known: o["known"] as? Bool ?? false, live: o["live"] as? Bool ?? false,
                      edit: o["edit"] as? Bool ?? false, ops: ops)
}

enum SyncAction: Equatable {
    case none, discard
    case replay(PendingOps)
    case save(PendingOps)
}

final class OfflineEdits {
    private var stored: PendingOps
    private var replayed = false

    init(stored: PendingOps) { self.stored = stored }

    var pending: Int { stored.count }

    func step(_ s: SyncStatus?) -> SyncAction {
        guard let s, s.known else { return .none }
        if !replayed {
            guard s.live else { return .none }
            replayed = true
            if stored.isEmpty { return .none }
            if !s.edit {
                stored = .empty
                return .discard
            }
            return .replay(stored)
        }
        guard s.edit, s.ops != stored else { return .none }
        stored = s.ops
        return .save(s.ops)
    }

    func replayFailed() { replayed = false }
}

func replayScript(_ ops: PendingOps) -> String {
    "(() => { const c = window.Live && window.Live.connections && window.Live.connections[0]; "
        + "if (!c || !c.live || !c.me || !c.me.canEdit) return false; c.send(\(String(decoding: ops.withoutIfSeq.json, as: UTF8.self))); return true; })()"
}

func sameDocument(_ current: URL?, _ loaded: URL) -> Bool {
    guard let current else { return false }
    return current.scheme == loaded.scheme && current.host == loaded.host && current.port == loaded.port && current.path == loaded.path
}

final class PendingOpsStore: @unchecked Sendable {
    static let shared = PendingOpsStore(dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("pending-ops"))

    private let dir: URL
    private let maxChars: Int
    private let lock = NSLock()

    init(dir: URL, maxChars: Int = maxPendingChars) {
        self.dir = dir
        self.maxChars = maxChars
    }

    private func file(_ id: String) -> URL {
        dir.appendingPathComponent(SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    func load(_ id: String) -> PendingOps {
        lock.lock()
        defer { lock.unlock() }
        return (try? Data(contentsOf: file(id))).flatMap { PendingOps(json: $0) } ?? .empty
    }

    func save(_ id: String, _ ops: PendingOps) {
        lock.lock()
        defer { lock.unlock() }
        if ops.isEmpty {
            try? FileManager.default.removeItem(at: file(id))
            return
        }
        guard ops.json.count <= maxChars else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? ops.json.write(to: file(id), options: .atomic)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: dir)
    }
}

func waitingLabel(_ n: Int) -> String { "Waiting to sync (\(n))" }

func showWaiting(live: Bool, waiting: Int) -> Bool { waiting > 0 && !live }

func offlineLabel(kind: String?, waiting: Int) -> String {
    guard let kind, offlineEditKinds.contains(kind) else { return "Offline copy" }
    return waiting > 0 ? "Offline \u{2014} editing paused \u{00b7} \(waitingLabel(waiting))" : "Offline \u{2014} editing paused"
}
