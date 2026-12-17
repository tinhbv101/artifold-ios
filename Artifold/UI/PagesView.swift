import SwiftUI

struct PagesView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: PageTab = .mine
    @State private var query = ""
    @State private var pages: [Page] = []
    @State private var loading = false
    @State private var error: String?
    @State private var showNew = false
    @State private var showSettings = false
    @State private var path: [Route] = []

    enum Route: Hashable { case page(PageRoute), activity }

    private var heading: String {
        switch tab {
        case .mine: "Your pages"
        case .shared: "Shared with you"
        case .team: "Team pages"
        case .trash: "Trash"
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                Picker("Pages", selection: $tab) {
                    ForEach(PageTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                if let error {
                    Text(error).font(.footnote).foregroundStyle(.clay).padding()
                }
                if pages.isEmpty && !loading {
                    ContentUnavailableView(query.isEmpty ? "No pages yet" : "No matches",
                                           systemImage: tab == .trash ? "trash" : "doc.richtext",
                                           description: Text(emptyHint))
                        .padding(.top, 40)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14)], spacing: 14) {
                    ForEach(pages) { page in
                        NavigationLink(value: Route.page(PageRoute(id: page.id))) { PageCard(page: page) }
                            .buttonStyle(.plain)
                            .contextMenu { menu(for: page) }
                    }
                }
                .padding(.horizontal)
            }
            .background(.paper)
            .navigationTitle(heading)
            .searchable(text: $query, prompt: "Search")
            .refreshable { await load() }
            .task(id: "\(tab.rawValue)|\(query)") {
                try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 300))
                if !Task.isCancelled { await load() }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .page(p): PageView(id: p.id, fragment: p.fragment, onChange: { Task { await load() } })
                case .activity: ActivityView { path.append(.page($0)) }
                }
            }
            .onChange(of: model.pendingPage, initial: true) { _, link in
                guard let link else { return }
                model.pendingPage = nil
                path.append(.page(link))
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "person.crop.circle") }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(.activity) } label: {
                        Image(systemName: "bell")
                            .overlay(alignment: .topTrailing) {
                                if model.unread > 0 {
                                    Text(model.unread > 99 ? "99+" : "\(model.unread)")
                                        .font(.caption2.weight(.bold)).monospacedDigit()
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 16, minHeight: 16)
                                        .background(.clay, in: Capsule())
                                        .foregroundStyle(.white)
                                        .offset(x: 10, y: -8)
                                }
                            }
                    }
                    .accessibilityLabel(model.unread > 0 ? "Hoạt động, \(model.unread) chưa đọc" : "Hoạt động")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New page")
                }
            }
            .sheet(isPresented: $showNew) {
                UploadView(mode: .create) { page in
                    Task { await load() }
                    path.append(.page(PageRoute(id: page.id)))
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private var emptyHint: String {
        switch tab {
        case .mine: "Publish from Claude Code, or tap + to upload."
        case .shared: "Pages people share with you show up here."
        case .team: "Pages shared with the whole team show up here."
        case .trash: "Trashed pages show up here."
        }
    }

    @ViewBuilder private func menu(for page: Page) -> some View {
        if page.deletedAt == nil {
            Button(page.pinned ? "Unpin" : "Pin", systemImage: page.pinned ? "pin.slash" : "pin") {
                run { try await model.api.setPinned(id: page.id, !page.pinned) }
            }
            if page.role == .owner {
                Button("Move to Trash", systemImage: "trash", role: .destructive) {
                    run { try await model.api.trash(id: page.id) }
                }
            }
        } else if page.role == .owner {
            Button("Restore", systemImage: "arrow.uturn.backward") {
                run { _ = try await model.api.restore(id: page.id) }
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let list = try await model.api.pageList(tab: tab, query: query)
            pages = list.pages
            if let unread = list.unread { model.unread = unread }
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct PageCard: View {
    let page: Page

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Thumbnail(page: page)
                .overlay(alignment: .topLeading) {
                    if let kind = page.kindLabel {
                        Text(kind)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.card, in: Capsule())
                            .foregroundStyle(.ink)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if page.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .padding(6)
                            .background(.card, in: Circle())
                            .foregroundStyle(.clay)
                            .padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(page.title)
                    .font(.system(.headline, design: .serif))
                    .foregroundStyle(.ink)
                    // Reserve two lines so every card in a grid row has the same height.
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                Text("\(page.owner.display) · \(page.updatedAt, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.muted)
                    .lineLimit(1)
                Label(page.visibility.label, systemImage: page.visibility.icon)
                    .font(.caption2)
                    .foregroundStyle(.muted)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.line))
        .accessibilityElement(children: .combine)
    }
}

extension Visibility {
    var label: String {
        switch self {
        case .private: "Only you"
        case .shared: "Shared"
        case .team: "Team"
        }
    }

    var icon: String {
        switch self {
        case .private: "lock"
        case .shared: "person.2"
        case .team: "building.2"
        }
    }
}
