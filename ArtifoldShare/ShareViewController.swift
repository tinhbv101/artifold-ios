import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let host = UIHostingController(rootView: ShareView(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

enum SharedItem {
    case text(String)
    case image(CGImageSource)

    static func load(_ items: [NSExtensionItem]) async -> SharedItem? {
        let providers = items.flatMap { $0.attachments ?? [] }
        if let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }),
           let item = try? await p.loadItem(forTypeIdentifier: UTType.image.identifier) {
            let source: CGImageSource? = switch item {
            case let url as URL: CGImageSourceCreateWithURL(url as CFURL, nil)
            case let data as Data: CGImageSourceCreateWithData(data as CFData, nil)
            case let image as UIImage: image.pngData().flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            default: nil
            }
            return source.map(SharedItem.image)
        }
        if let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }),
           let text = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }
        let attributed = items.compactMap { $0.attributedContentText?.string }.first { !$0.isEmpty }
        return attributed.map(SharedItem.text)
    }
}

struct BoardImage {
    let src: String
    let width: Int
    let height: Int

    init?(_ source: CGImageSource) {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        let fit = fitJPEG(width: cg.width, height: cg.height) { w, h, q in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            return UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: q) { ctx in
                UIColor.white.setFill()
                ctx.fill(rect)
                image.draw(in: rect)
            }
        }
        guard let fit else { return nil }
        src = dataURL(jpeg: fit.data)
        width = fit.width
        height = fit.height
    }
}

struct ShareView: View {
    let items: [NSExtensionItem]
    let done: () -> Void
    @State private var item: SharedItem?
    @State private var loaded = false
    @State private var boards: [Page]?
    @State private var busy = false
    @State private var error: String?
    @State private var api: APIClient?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Send to Artifold")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) } }
        }
        .task { await start() }
    }

    @ViewBuilder private var content: some View {
        if !loaded {
            ProgressView()
        } else if api == nil {
            ContentUnavailableView("Not signed in", systemImage: "person.crop.circle.badge.exclamationmark",
                                   description: Text("Open Artifold and sign in before sharing."))
        } else if let item {
            List {
                Section {
                    switch item {
                    case let .text(text): Text(text).lineLimit(4).foregroundStyle(.secondary)
                    case .image: Label("1 image", systemImage: "photo")
                    }
                    if case let .text(text) = item {
                        Button("Create a new page", systemImage: "doc.badge.plus") {
                            send { api in
                                let (title, file) = textPage(text)
                                _ = try await api.createPage(title: title, files: [file])
                            }
                        }
                        .disabled(busy)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                Section(isText ? "Add a sticky to a whiteboard" : "Add the image to a whiteboard") {
                    if let boards {
                        if boards.isEmpty { Text("You have no whiteboards you can edit.").foregroundStyle(.secondary) }
                        ForEach(boards) { board in
                            Button { add(to: board, item) } label: {
                                Label(board.title, systemImage: kindSymbol(board.kind)).lineLimit(1)
                            }
                            .disabled(busy)
                        }
                    } else if error == nil {
                        ProgressView()
                    }
                }
            }
            .overlay { if busy { ProgressView().controlSize(.large) } }
        } else {
            ContentUnavailableView("Couldn't read what was shared", systemImage: "exclamationmark.triangle")
        }
    }

    private var isText: Bool { if case .text = item { true } else { false } }

    private func start() async {
        item = await SharedItem.load(items)
        if let base = SharedStore.shared.baseURL {
            let client = APIClient(baseURL: base, tokens: KeychainTokenStore())
            if client.tokens.token != nil { api = client }
        }
        loaded = true
        guard let api else { return }
        do {
            boards = try await api.pageList(filter: PageFilter(tab: .all, kind: "board")).pages.filter(\.canEdit)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func add(to board: Page, _ item: SharedItem) {
        send { api in
            switch item {
            case let .text(text):
                try await api.addToBoard(pageId: board.id) { x, y in
                    LiveBoard.sticky(text.trimmingCharacters(in: .whitespacesAndNewlines), x: x, y: y)
                }
            case let .image(source):
                guard let img = BoardImage(source) else {
                    throw APIError.server(status: 0, message: "The image is too large or unreadable.")
                }
                try await api.addToBoard(pageId: board.id) { x, y in
                    LiveBoard.image(src: img.src, width: img.width, height: img.height, x: x, y: y)
                }
            }
        }
    }

    private func send(_ action: @escaping (APIClient) async throws -> Void) {
        guard let api, !busy else { return }
        busy = true
        Task {
            do {
                try await action(api)
                done()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
