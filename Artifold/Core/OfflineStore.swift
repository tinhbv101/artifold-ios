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
let maxHeldChars = 256 * 1024
let unstoredNotice = "Some edits could not be stored on this device. Keep this page open until they are saved."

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

    init(joining parts: [PendingOps]) {
        let list = parts.flatMap(\.array)
        self = PendingOps(array: list) ?? .empty
    }

    var isEmpty: Bool { count == 0 }

    var array: [[String: Any]] { (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]] ?? [] }

    var withoutIfSeq: PendingOps {
        PendingOps(array: array.map { $0.filter { $0.key != "if_seq" } }) ?? self
    }
}

struct SyncStatus {
    let known: Bool
    let live: Bool
    let edit: Bool
    let ops: PendingOps
}

extension PageFrame {
    var syncs: Bool { kind.map(offlineEditKinds.contains) ?? false }
}

struct PendingEdits: Equatable {
    let ops: PendingOps
    var version: Int?
    var kind: String?
    var shell = false

    func replayable(in frame: PageFrame) -> Bool { shell && frame.shell && kind == frame.kind }

    fileprivate init?(stored: [String: Any]) {
        guard let list = stored["ops"], let ops = PendingOps(array: list) else { return nil }
        self.init(ops: ops, version: stored["version"] as? Int, kind: stored["kind"] as? String, shell: stored["shell"] as? Bool ?? false)
    }

    init(ops: PendingOps, version: Int? = nil, kind: String? = nil, shell: Bool = false) {
        self.ops = ops
        self.version = version
        self.kind = kind
        self.shell = shell
    }

    fileprivate var stored: [String: Any] {
        var out: [String: Any] = ["ops": ops.array, "shell": shell]
        out["version"] = version
        out["kind"] = kind
        return out
    }
}

func waitingEdits(_ stored: [PendingEdits]) -> Int { stored.filter(\.shell).reduce(0) { $0 + $1.ops.count } }

private func onlyIn(_ url: URL, otherwise: String) -> String {
    let path = (try? JSONSerialization.data(withJSONObject: url.path(percentEncoded: true), options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("null".utf8)
    return "if (location.pathname !== \(String(decoding: path, as: UTF8.self))) return \(otherwise); "
}

func syncProbe(_ url: URL) -> String {
    "(() => { \(onlyIn(url, otherwise: "null"))const c = window.Live && window.Live.connections && window.Live.connections[0]; "
        + "if (!c) return null; return JSON.stringify({ known: Boolean(c.me), live: Boolean(c.live), "
        + "edit: Boolean(c.me && c.me.canEdit), ops: c.outbox.unsentOps() }); })()"
}

struct RecordKey: Hashable {
    let coll: String
    let id: String

    init(coll: String, id: String) {
        self.coll = coll
        self.id = id
    }

    fileprivate init(op: [String: Any]) {
        self.init(coll: op["coll"] as? String ?? "", id: op["id"] as? String ?? "")
    }
}

func recordProbe(_ url: URL, _ keys: [RecordKey]) -> String {
    let wanted = (try? JSONSerialization.data(withJSONObject: keys.map { [$0.coll, $0.id] }, options: .withoutEscapingSlashes)) ?? Data("[]".utf8)
    return "(() => { \(onlyIn(url, otherwise: "null"))const c = window.Live && window.Live.connections && window.Live.connections[0]; "
        + "if (!c || !c.live || !c.me) return null; const s = c.state; "
        + "return JSON.stringify(\(String(decoding: wanted, as: UTF8.self)).map(([coll, id]) => (s[coll] && Object.hasOwn(s[coll], id) ? s[coll][id] : null))); })()"
}

private func canonical(_ record: [String: Any]?, without ignored: Set<String>) -> Data? {
    record.flatMap { try? JSONSerialization.data(withJSONObject: $0.filter { !ignored.contains($0.key) }, options: .sortedKeys) }
}

private func alreadyIn(_ record: [String: Any]?, coll: String, _ ops: [[String: Any]]) -> Bool {
    if ops.contains(where: { $0["op_id"] != nil }) { return false }
    var after = record
    for op in ops {
        switch op["op"] as? String {
        case "delete":
            after = nil
        case "set":
            guard let data = op["data"] as? [String: Any] else { return false }
            after = data
        case "patch":
            guard let fields = op["fields"] as? [String: Any], var merged = after else { return false }
            for (name, value) in fields { merged[name] = value is NSNull ? nil : value }
            after = merged
        default:
            return false
        }
    }
    let stamped: Set<String> = coll == "comments" ? ["by", "uid", "at"] : []
    return canonical(after, without: stamped) == canonical(record, without: stamped)
}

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
    private let frame: PageFrame
    private var heldEdits: [PendingEdits]
    private var current: [PendingEdits]
    private var stored: PendingOps
    private var replayed = false
    private(set) var undecided = false

    init(frame: PageFrame, all: [PendingEdits]) {
        self.frame = frame
        heldEdits = all.filter { !$0.replayable(in: frame) }
        current = all.filter { $0.replayable(in: frame) }
        stored = PendingOps(joining: current.map(\.ops))
        undecided = heldEdits.contains(where: comparable)
    }

    var pending: Int { stored.count }
    var held: Int { heldEdits.filter { !(undecided && comparable($0)) }.reduce(0) { $0 + $1.ops.count } }

    private func comparable(_ e: PendingEdits) -> Bool { frame.shell && frame.syncs && (e.kind == nil || e.kind == frame.kind) }

    private var opsToCheck: [[String: Any]] { heldEdits.filter(comparable).flatMap(\.ops.array) }

    func toCheck() -> [RecordKey] {
        var seen = Set<RecordKey>()
        return opsToCheck.map(RecordKey.init(op:)).filter { seen.insert($0).inserted }
    }

    func checked(_ raw: String?) {
        defer { undecided = false }
        let keys = toCheck()
        guard let raw, let records = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [Any], records.count == keys.count else { return }
        let ops = Dictionary(grouping: opsToCheck, by: RecordKey.init(op:))
        let saved = Set(zip(keys, records).filter { alreadyIn($1 as? [String: Any], coll: $0.coll, ops[$0] ?? []) }.map(\.0))
        heldEdits = heldEdits.compactMap { e in
            guard comparable(e) else { return e }
            guard let left = PendingOps(array: e.ops.array.filter { !saved.contains(RecordKey(op: $0)) }), !left.isEmpty else { return nil }
            return PendingEdits(ops: left, version: e.version, kind: e.kind, shell: e.shell)
        }
    }

    func toStore() -> [PendingEdits] { heldEdits + current }

    func discardHeld() {
        heldEdits = []
        undecided = false
    }

    private func replace(_ ops: PendingOps) {
        stored = ops
        current = ops.isEmpty ? [] : [PendingEdits(ops: ops, version: frame.version, kind: frame.kind, shell: frame.shell)]
    }

    func step(_ s: SyncStatus?) -> SyncAction {
        guard let s, s.known else { return .none }
        if !replayed {
            guard s.live else { return .none }
            replayed = true
            if stored.isEmpty { return .none }
            if !s.edit {
                replace(.empty)
                return .discard
            }
            return .replay(stored)
        }
        guard s.edit, s.ops != stored else { return .none }
        replace(s.ops)
        return .save(s.ops)
    }

    func replayFailed() { replayed = false }
}

func replayScript(_ ops: PendingOps, url: URL) -> String {
    "(() => { \(onlyIn(url, otherwise: "false"))const c = window.Live && window.Live.connections && window.Live.connections[0]; "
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
    private let maxHeldChars: Int
    private let lock = NSLock()

    init(dir: URL, maxChars: Int = maxPendingChars, maxHeldChars: Int = Artifold.maxHeldChars) {
        self.dir = dir
        self.maxChars = maxChars
        self.maxHeldChars = maxHeldChars
    }

    private func file(_ id: String, _ ext: String) -> URL {
        dir.appendingPathComponent(SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() + "." + ext)
    }

    private func current(_ id: String) -> URL { file(id, "v2.json") }
    private func unversioned(_ id: String) -> URL { file(id, "json") }

    func load(_ id: String) -> [PendingEdits] {
        lock.lock()
        defer { lock.unlock() }
        let old = (try? Data(contentsOf: unversioned(id))).flatMap(PendingOps.init(json:)).flatMap { $0.isEmpty ? nil : PendingEdits(ops: $0) }
        let stored = (try? Data(contentsOf: current(id))).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] ?? []
        return (old.map { [$0] } ?? []) + stored.compactMap(PendingEdits.init(stored:))
    }

    @discardableResult
    func save(_ id: String, _ edits: [PendingEdits]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var heldChars = 0
        let kept = edits.filter { e in
            if e.shell { return true }
            let size = Self.encode([e])?.count ?? .max
            guard size <= maxHeldChars - heldChars else { return false }
            heldChars += size
            return true
        }
        guard let shell = Self.encode(kept.filter(\.shell)), shell.count <= maxChars else { return false }
        return write(id, kept) && kept.count == edits.count
    }

    private static func encode(_ edits: [PendingEdits]) -> Data? {
        try? JSONSerialization.data(withJSONObject: edits.map(\.stored), options: [.sortedKeys])
    }

    private func write(_ id: String, _ edits: [PendingEdits]) -> Bool {
        if edits.isEmpty {
            try? FileManager.default.removeItem(at: current(id))
        } else {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let data = Self.encode(edits), (try? data.write(to: current(id), options: .atomic)) != nil else { return false }
        }
        try? FileManager.default.removeItem(at: unversioned(id))
        return true
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: dir)
    }
}

func waitingLabel(_ n: Int) -> String { "Waiting to sync (\(n))" }

func heldLabel(_ n: Int) -> String {
    n == 1 ? "1 edit from an earlier visit may not have been saved." : "\(n) edits from an earlier visit may not have been saved."
}

func showWaiting(live: Bool, waiting: Int) -> Bool { waiting > 0 && !live }

func offlineLabel(kind: String?, waiting: Int) -> String {
    guard let kind, offlineEditKinds.contains(kind) else { return "Offline copy" }
    return waiting > 0 ? "Offline \u{2014} editing paused \u{00b7} \(waitingLabel(waiting))" : "Offline \u{2014} editing paused"
}
