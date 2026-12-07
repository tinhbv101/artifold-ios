import SwiftUI

struct PageView: View {
    let id: String
    var onChange: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page?
    @State private var frameURL: URL?
    @State private var loadedAt = Date()
    @State private var refreshAfter: TimeInterval = 600
    @State private var error: String?
    @State private var sheet: Sheet?
    @State private var renaming = false
    @State private var newTitle = ""

    enum Sheet: String, Identifiable { case share, comments, versions, upload; var id: String { rawValue } }

    var body: some View {
        Group {
            if let frameURL {
                ContentWebView(url: frameURL).ignoresSafeArea(edges: .bottom)
            } else if let error {
                ContentUnavailableView("Can't open this page", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paper)
        .navigationTitle(page?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if let page { toolbar(page) } }
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            // Like the web: swap in a fresh signed URL when coming back after it may have expired.
            if phase == .active, frameURL != nil, Date().timeIntervalSince(loadedAt) > refreshAfter {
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
                Button { act { try await model.api.setPinned(id: id, !page.pinned); await load() } } label: {
                    Image(systemName: page.pinned ? "pin.fill" : "pin")
                }
                .accessibilityLabel(page.pinned ? "Unpin" : "Pin")
                Spacer()
                Button { sheet = .share } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("Share")
                Spacer()
                Button { sheet = .comments } label: { Image(systemName: "text.bubble") }
                    .accessibilityLabel("Comments")
                Spacer()
            }
            Button { sheet = .versions } label: { Image(systemName: "clock.arrow.circlepath") }
                .accessibilityLabel("Versions")
            Spacer()
            Button { act { openURL(try await model.api.frameURL(id: id).url) } } label: { Image(systemName: "safari") }
                .accessibilityLabel("Open in browser")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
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
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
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
            // Each fetch signs a new URL; reload only for a new version so pin/rename keep the reader's place.
            if frameURL == nil || d.page.version != page?.version {
                frameURL = d.frameUrl
                refreshAfter = TimeInterval(d.refreshAfterMs) / 1000
                loadedAt = Date()
            }
            page = d.page
        } catch {
            self.error = error.localizedDescription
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
