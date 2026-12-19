import SwiftUI
import WebKit

struct PageView: View {
    let id: String
    /// From a notification: `thread=…` goes to the page content, `comments` opens the comments sheet.
    var fragment: String? = nil
    var onChange: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var page: Page?
    @State private var frameURL: URL?
    @State private var loadedAt = Date()
    @State private var refreshAfter: TimeInterval = 600
    @State private var error: String?
    @State private var sheet: Sheet?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var exportTask: Task<Void, Never>?
    @State private var commentsAsked = false
    @State private var offlineCopy: OfflineEntry?
    @State private var sync: PageSync

    init(id: String, fragment: String? = nil, onChange: @escaping () -> Void = {}) {
        self.id = id
        self.fragment = fragment
        self.onChange = onChange
        _sync = State(initialValue: PageSync(id: id, store: .shared, offline: .shared))
    }
    private static let needsNetwork = "Needs a network connection"

    /// Phone landscape: the page gets the whole screen, without app bars.
    private var compact: Bool { verticalSizeClass == .compact }

    enum Sheet: String, Identifiable { case share, comments, versions, upload; var id: String { rawValue } }

    var body: some View {
        Group {
            if let frameURL {
                // In portrait the content ends above the bottom toolbar, so page-fixed bars stay visible.
                ContentWebView(url: withFragment(frameURL, fragment), onLoaded: { wv in
                    saveOffline(wv)
                    sync.loaded(wv, url: frameURL)
                }).ignoresSafeArea(edges: compact ? .all : [])
                .overlay(alignment: .bottom) {
                    if showWaiting(live: sync.live, waiting: sync.waiting) {
                        Text(waitingLabel(sync.waiting)).font(.caption).foregroundStyle(.muted).padding(8).background(.paper, in: Capsule()).padding(6)
                    }
                }
            } else if let offlineCopy, let file = model.offline.find(offlineCopy.id) {
                VStack(spacing: 0) {
                    Text(offlineLabel(kind: offlineCopy.kind, waiting: sync.waiting)).font(.caption).foregroundStyle(.muted).padding(6)
                    OfflineWebView(file: file)
                }
            } else if error == Self.needsNetwork {
                ContentUnavailableView(Self.needsNetwork, systemImage: "wifi.slash")
            } else if let error {
                ContentUnavailableView("Can't open this page", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paper)
        .overlay(alignment: .top) {
            if let notice = sync.notice {
                Text(notice).font(.caption).foregroundStyle(.ink).padding(8).background(.paper, in: Capsule()).padding(6)
            }
        }
        .navigationTitle(page?.title ?? offlineCopy?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if let page { toolbar(page) } }
        .toolbar(compact ? .hidden : .automatic, for: .navigationBar, .bottomBar)
        .statusBarHidden(compact)
        .task { await load() }
        .task(id: page?.kind) {
            guard let page, offlineEditKinds.contains(page.kind ?? "") else { return }
            let s = sync
            while !Task.isCancelled {
                await s.tick(page: page)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear {
            exportTask?.cancel()
            if let page { Task { [sync] in await sync.tick(page: page) } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, let page { Task { [sync] in await sync.tick(page: page) } }
            if phase == .active, frameURL != nil,
               needsFreshFrame(kind: page?.kind, elapsed: Date().timeIntervalSince(loadedAt), refreshAfter: refreshAfter) {
                Task { await refreshFrame() }
            }
        }
        .sheet(item: $sheet) { s in
            if let page {
                switch s {
                case .share: ShareSheet(page: page)
                case .comments: CommentsSheet(page: page)
                case .versions: VersionsSheet(page: page) { Task { await load(); onChange() } }
                case .upload: UploadView(mode: .newVersion(page)) { _ in Task { await load(); onChange() } }
                }
            }
        }
        .alert("Rename page", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { act { page = try await model.api.rename(id: id, title: newTitle) } }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ page: Page) -> some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            if page.deletedAt == nil {
                Button { act { try await model.togglePin(id: id, !page.pinned); await load() } } label: {
                    Image(systemName: page.pinned ? "pin.fill" : "pin")
                }
                .accessibilityLabel(page.pinned ? "Unpin" : "Pin")
                Spacer()
                Button { sheet = .share } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("Share")
                Spacer()
                // Design pages have their own pinned comments.
                if page.kind != "design" {
                    Button { sheet = .comments } label: { Image(systemName: "text.bubble") }
                        .accessibilityLabel("Comments")
                    Spacer()
                }
            }
            Button { sheet = .versions } label: { Image(systemName: "clock.arrow.circlepath") }
                .accessibilityLabel("Versions")
            Spacer()
            Button { act { openURL(try await model.api.frameURL(id: id).url) } } label: { Image(systemName: "safari") }
                .accessibilityLabel("Open in browser")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if page.exportUrl != nil {
                    Button("Export .xlsx", systemImage: "tablecells") { export(page, "xlsx") }.disabled(exportTask != nil)
                }
                ForEach(page.exportFormats, id: \.self) { f in
                    Button(f == "pdf" ? "Export PDF" : "Export PNG", systemImage: f == "pdf" ? "doc.richtext" : "photo") {
                        export(page, f)
                    }
                    .disabled(exportTask != nil)
                }
                if page.canEdit {
                    Button("Rename", systemImage: "pencil") { newTitle = page.title; renaming = true }
                    Button("New version", systemImage: "square.and.arrow.up") { sheet = .upload }
                }
                if page.role == .owner {
                    if page.deletedAt == nil {
                        Button("Move to Trash", systemImage: "trash", role: .destructive) {
                            act { try await model.api.trash(id: id); onChange(); dismiss() }
                        }
                    } else {
                        Button("Restore", systemImage: "arrow.uturn.backward") {
                            act { _ = try await model.api.restore(id: id); onChange(); await load() }
                        }
                    }
                }
            } label: {
                // A render can take up to 30 s; show it is still working.
                if exportTask != nil { ProgressView() } else { Image(systemName: "ellipsis.circle") }
            }
                .accessibilityLabel("More")
        }
    }

    private func export(_ page: Page, _ format: String) {
        guard exportTask == nil else { return }
        exportTask = Task {
            defer { exportTask = nil }
            do {
                let file = try await model.api.export(id: id, format: format)
                // The reader left the page while it downloaded.
                guard !Task.isCancelled else { return }
                try FileSharing.share(data: file.data, named: file.name ?? exportFilename(title: page.title, ext: format))
            } catch {
                if !Task.isCancelled { FileSharing.showError(error.localizedDescription, title: "Couldn't export") }
            }
        }
    }

    private func act(_ f: @escaping () async throws -> Void) {
        Task {
            do { try await f() } catch { self.error = error.localizedDescription }
        }
    }

    private func load() async {
        do {
            let d = try await model.api.page(id: id)
            if page == nil { model.markPageRead(id) }
            // Each fetch signs a new URL; reload only for a new version so pin/rename keep the reader's place.
            if frameURL == nil || d.page.version != page?.version {
                frameURL = d.frameUrl
                refreshAfter = TimeInterval(d.refreshAfterMs) / 1000
                loadedAt = Date()
            }
            page = d.page
            offlineCopy = nil
            // Once, after `page` is set: the sheet body needs it, and returning must not reopen it.
            if fragment == "comments", !commentsAsked { commentsAsked = true; sheet = .comments }
        } catch {
            if isNetworkFailure(error), frameURL == nil {
                offlineCopy = model.offline.entries().first { $0.id == id }
                if offlineCopy == nil { self.error = Self.needsNetwork }
                return
            }
            if case let APIError.server(status, _) = error, status == 403 || status == 404 {
                model.offline.remove(id)
                model.pending.save(id, .empty)
            }
            self.error = error.localizedDescription
        }
    }

    private func saveOffline(_ wv: WKWebView) {
        guard let page, page.kind == nil, page.deletedAt == nil else { return }
        let store = model.offline
        wv.createWebArchiveData { result in
            if case let .success(data) = result { store.store(data, id: page.id, title: page.title) }
        }
    }

    private func refreshFrame() async {
        do {
            let f = try await model.api.frameURL(id: id)
            frameURL = f.url
            refreshAfter = TimeInterval(f.refreshAfterMs) / 1000
            loadedAt = Date()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor @Observable final class PageSync {
    private let id: String
    private let store: PendingOpsStore
    private let offline: OfflineStore
    private var edits: OfflineEdits
    private var frame: URL?
    private var web: WKWebView?
    private var archived = false
    private var sawOffline = false
    private var busy = false
    private(set) var waiting: Int
    private(set) var live = false
    private(set) var notice: String?

    init(id: String, store: PendingOpsStore, offline: OfflineStore) {
        self.id = id
        self.store = store
        self.offline = offline
        let stored = store.load(id)
        edits = OfflineEdits(stored: stored)
        waiting = stored.count
    }

    func loaded(_ wv: WKWebView, url: URL) {
        web = wv
        guard url != frame else { return }
        frame = url
        edits = OfflineEdits(stored: store.load(id))
        archived = false
        waiting = edits.pending
    }

    func tick(page: Page) async {
        guard !busy, let wv = web, let frame, sameDocument(wv.url, frame) else { return }
        busy = true
        defer { busy = false }
        let status = parseSyncStatus(await evaluateString(wv, boundedJs(syncProbe, max: maxPendingChars)))
        switch edits.step(status) {
        case let .replay(ops):
            if await evaluateString(wv, "String(\(replayScript(ops)))") != "true" { edits.replayFailed() }
        case let .save(ops):
            store.save(id, ops)
        case .discard:
            store.save(id, .empty)
            notice = "Edits made offline were not saved: you can no longer edit this page."
        case .none:
            break
        }
        waiting = edits.pending
        live = status?.live == true
        if let status, status.known, !status.live { sawOffline = true }
        if live, page.deletedAt == nil, !archived || (sawOffline && waiting == 0) {
            archived = true
            sawOffline = false
            let offline = offline
            wv.createWebArchiveData { result in
                if case let .success(data) = result { offline.store(data, id: page.id, title: page.title, kind: page.kind) }
            }
        }
    }

    private func evaluateString(_ wv: WKWebView, _ script: String) async -> String? {
        await withCheckedContinuation { c in
            wv.evaluateJavaScript(script) { value, _ in c.resume(returning: value as? String) }
        }
    }
}
