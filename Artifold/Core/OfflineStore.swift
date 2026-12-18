import CryptoKit
import Foundation

struct OfflineEntry: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let at: Date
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

    func store(_ data: Data, id: String, title: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard (try? data.write(to: archive(id), options: .atomic)) != nil else { return }
        saved(id, title: title)
    }

    func saved(_ id: String, title: String) {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: archive(id).path) else { return }
        let all = [OfflineEntry(id: id, title: title, at: now())] + read().filter { $0.id != id }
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
