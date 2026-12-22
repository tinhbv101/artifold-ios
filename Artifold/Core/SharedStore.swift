import Foundation

let appGroup = "group.app.artifold"
let widgetPinCount = 4

struct WidgetPin: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let kind: String?
}

struct WidgetState: Codable, Hashable {
    var signedIn = false
    var pins: [WidgetPin] = []
}

func widgetPins(_ pages: [Page]) -> [WidgetPin] {
    pages.filter { $0.pinned && $0.deletedAt == nil }.prefix(widgetPinCount).map { WidgetPin(id: $0.id, title: $0.title, kind: $0.kind) }
}

func kindSymbol(_ kind: String?) -> String {
    switch kind {
    case "board": "scribble.variable"
    case "sheet": "tablecells"
    case "design": "paintbrush.pointed"
    case "doc": "doc.text"
    case "tasks": "rectangle.split.3x1"
    case "form": "list.bullet.rectangle"
    case "dashboard": "chart.bar"
    case "db": "cylinder.split.1x2"
    default: "doc.richtext"
    }
}

func pageLink(_ id: String) -> URL {
    var c = URLComponents()
    c.scheme = "artifold"
    c.host = "page"
    c.percentEncodedPath = "/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    return c.url!
}

func pageID(from url: URL) -> String? {
    guard url.scheme == "artifold", url.host() == "page" else { return nil }
    let id = String(url.path(percentEncoded: false).dropFirst())
    return (1...64).contains(id.count) ? id : nil
}

struct SharedStore {
    static let shared = SharedStore(defaults: UserDefaults(suiteName: appGroup) ?? .standard)

    let defaults: UserDefaults

    var widget: WidgetState {
        get { defaults.data(forKey: "widget").flatMap { try? JSONDecoder().decode(WidgetState.self, from: $0) } ?? WidgetState() }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "widget") }
    }

    var baseURL: URL? {
        get { defaults.string(forKey: "baseURL").flatMap(URL.init(string:)) }
        nonmutating set { defaults.set(newValue?.absoluteString, forKey: "baseURL") }
    }
}
