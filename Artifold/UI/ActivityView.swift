import SwiftUI

/// Mentions, replies, comments and shares; a tap opens the page where it happened.
struct ActivityView: View {
    let open: (PageRoute) -> Void
    @Environment(AppModel.self) private var model
    private static let pageSize = 50
    @State private var feed: ActivityPage?
    private var items: [ActivityItem]? { feed?.items }
    @State private var error: String?
    @State private var notice: String?

    var body: some View {
        List {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.clay).listRowBackground(Color.paper)
            }
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(.muted).listRowBackground(Color.paper)
            }
            ForEach(items ?? []) { item in
                Button { tap(item) } label: { Row(item: item) }
                    .contextMenu { menu(item) }
                    .listRowBackground(Color.paper)
            }
            if let feed, feed.hasMore, error == nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Loading more")
                    .listRowBackground(Color.paper)
                    .task(id: feed.items.count) { await more() }
            }
        }
        .listStyle(.plain)
        .overlay {
            if items?.isEmpty == true {
                ContentUnavailableView("No activity yet.", systemImage: "bell")
            } else if items == nil && error == nil {
                ProgressView()
            }
        }
        .background(.paper)
        .scrollContentBackground(.hidden)
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if items?.contains(where: { !$0.read }) == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Mark all as read") {
                        Task {
                            await attempt { model.unread = try await model.api.markAllRead() }
                            await reload(want: feed?.items.count ?? Self.pageSize)
                        }
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await reload(want: feed?.items.count ?? Self.pageSize) }
    }

    @ViewBuilder private func menu(_ item: ActivityItem) -> some View {
        ForEach(Snooze.allCases, id: \.self) { preset in
            Button(preset.label, systemImage: "clock") { Task { await snooze(item, preset) } }
        }
        if !item.pageTitle.isEmpty {
            Divider()
            ForEach(Watch.allCases, id: \.self) { mode in
                Button(mode.label, systemImage: mode.symbol) { Task { await watch(item, mode) } }
            }
        }
    }

    private func snooze(_ item: ActivityItem, _ preset: Snooze) async {
        await attempt {
            try await model.api.snooze(item.id, preset)
            notice = nil
        }
        if error == nil { await reload(want: feed?.items.count ?? Self.pageSize) }
    }

    private func watch(_ item: ActivityItem, _ mode: Watch) async {
        notice = nil
        await attempt {
            try await model.api.setWatch(pageId: item.pageId, mode)
            notice = mode.done
        }
    }

    private func tap(_ item: ActivityItem) {
        open(PageRoute(id: item.pageId, fragment: refFragment(item.ref)))
        guard item.pageId.isEmpty else { return }
        Task {
            await attempt { model.unread = try await model.api.markRead(ids: [item.id]) }
            if error == nil { await reload(want: feed?.items.count ?? Self.pageSize) }
        }
    }

    private func load() async {
        await reload(want: Self.pageSize)
    }

    private func reload(want: Int) async {
        await attempt {
            let api = model.api
            let (page, unread) = try await reloadFeed(want: want, limit: Self.pageSize) { try await api.notifications(before: $0, limit: Self.pageSize) }
            feed = page
            model.unread = unread
        }
    }

    private func more() async {
        guard let shown = feed else { return }
        await attempt {
            let next = try await model.api.notifications(before: shown.before, limit: Self.pageSize)
            if feed?.items.map(\.id) == shown.items.map(\.id) { feed = shown.plus(next.items, limit: Self.pageSize) }
            model.unread = next.unread
        }
    }

    private func attempt(_ f: () async throws -> Void) async {
        do {
            try await f()
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct Row: View {
    let item: ActivityItem

    var body: some View {
        HStack(spacing: 12) {
            let who = item.actorName.trimmingCharacters(in: .whitespaces)
            Group {
                if let symbol = item.symbol { Image(systemName: symbol) } else { Text((who.isEmpty ? "Someone" : who).prefix(1).uppercased()) }
            }
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(item.read ? Color.sunk : Color.claysoft, in: Circle())
                .foregroundStyle(.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.line)
                    .font(.subheadline.weight(item.read ? .regular : .semibold))
                    .foregroundStyle(.ink)
                    .multilineTextAlignment(.leading)
                Text(item.createdAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !item.read {
                Circle().fill(.clay).frame(width: 8, height: 8)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.read ? item.line : "\(item.line), unread"), \(item.createdAt.formatted(.relative(presentation: .named)))")
    }
}
