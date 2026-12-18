import Foundation

struct LiveRecord: Decodable {
    let coll: String
    let id: String
    let data: [String: JSONNumberish]?
    let deleted: Bool?
}

enum JSONNumberish: Decodable {
    case number(Double)
    case other

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = (try? c.decode(Double.self)).map(JSONNumberish.number) ?? .other
    }

    var number: Double? { if case let .number(n) = self { n } else { nil } }
}

struct LiveHello: Decodable {
    let liveToken: String?
    let snapshot: [LiveRecord]?
}

enum LiveBoard {
    static let maxHelloBytes = 8 * 1024 * 1024
    private static let gap = 40.0
    private static let defaultWidth = 160.0
    private static let stickySize = 160
    private static let maxImageWidth = 480

    static func streamURL(_ frame: URL) -> URL {
        frame.deletingLastPathComponent().appendingPathComponent("_live").appendingPathComponent("stream")
    }

    static func opsURL(_ frame: URL, liveToken: String) -> URL {
        frame.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(liveToken).appendingPathComponent("_live").appendingPathComponent("ops")
    }

    static func readHello<S: AsyncSequence>(_ bytes: S) async throws -> LiveHello where S.Element == UInt8 {
        var line = Data()
        var event = ""
        for try await b in bytes {
            guard b == UInt8(ascii: "\n") else {
                line.append(b)
                if line.count > maxHelloBytes { break }
                continue
            }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            if text.hasPrefix("event:") {
                event = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("data:"), event == "hello" {
                return try JSONDecoder().decode(LiveHello.self, from: Data(text.dropFirst(5).utf8))
            }
        }
        throw APIError.server(status: 0, message: "The board did not respond.")
    }

    static func placement(_ snapshot: [LiveRecord]) -> (x: Double, y: Double) {
        let boxes: [(y: Double, right: Double)] = snapshot.compactMap { r in
            guard r.coll == "elements", r.deleted != true, let d = r.data,
                  let x = d["x"]?.number, let y = d["y"]?.number else { return nil }
            return (y, x + (d["w"]?.number ?? defaultWidth))
        }
        guard let right = boxes.map(\.right).max(), let top = boxes.map(\.y).min() else { return (0, 0) }
        return (right + gap, top)
    }

    static func newId() -> String {
        "share:" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16)
    }

    static func sticky(_ text: String, x: Double, y: Double) -> [String: Any] {
        ["type": "shape", "kind": "rounded", "color": "yellow", "x": x, "y": y, "w": stickySize, "h": stickySize, "text": text]
    }

    static func image(src: String, width: Int, height: Int, x: Double, y: Double) -> [String: Any] {
        let w = min(width, maxImageWidth)
        let h = Int((Double(height) * Double(w) / Double(width)).rounded())
        return ["type": "image", "x": x, "y": y, "w": w, "h": h, "src": src]
    }

    static func opsBody(id: String, data: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "ops": [["op": "set", "coll": "elements", "id": id, "data": data]],
            "client_batch_id": UUID().uuidString,
        ])
    }
}

let maxImageDataURL = 200 * 1024 - 1024
private let jpegPrefix = "data:image/jpeg;base64,"
private let maxSide = 1600.0
private let minSide = 64.0
private let qualities = [0.85, 0.7, 0.55, 0.4]

struct FittedImage {
    let data: Data
    let width: Int
    let height: Int
}

func dataURL(jpeg: Data) -> String { jpegPrefix + jpeg.base64EncodedString() }

func fitJPEG(width: Int, height: Int, encode: (Int, Int, Double) -> Data?) -> FittedImage? {
    let longest = Double(max(width, height))
    var scale = min(1, maxSide / longest)
    while longest * scale >= minSide {
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        for q in qualities {
            guard let data = encode(w, h, q) else { continue }
            if jpegPrefix.count + (data.count + 2) / 3 * 4 <= maxImageDataURL { return FittedImage(data: data, width: w, height: h) }
        }
        scale /= 2
    }
    return nil
}

private let maxTitle = 80

func textPage(_ text: String) -> (String, UploadFile) {
    let first = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    let title = first.map { String($0.prefix(maxTitle)) } ?? "Shared note"
    let html = "<!doctype html><html lang=\"vi\"><meta charset=\"utf-8\">"
        + "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>\(escapeHTML(title))</title>"
        + "<body style=\"margin:24px;font:16px/1.6 system-ui,sans-serif;white-space:pre-wrap;overflow-wrap:anywhere\">"
        + escapeHTML(text.trimmingCharacters(in: .whitespacesAndNewlines)) + "</body></html>"
    return (title, UploadFile(path: "index.html", data: Data(html.utf8)))
}

private func escapeHTML(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}
