import SwiftUI

/// "Hoạt động": mentions, replies, comments and shares; a tap opens the page where it happened.
struct ActivityView: View {
    let open: (PageRoute) -> Void
    @Environment(AppModel.self) private var model
    @State private var items: [ActivityItem]?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.clay).listRowBackground(Color.paper)
            }
            ForEach(items ?? []) { item in
                Button { tap(item) } label: { Row(item: item) }
                    .listRowBackground(Color.paper)
            }
        }
        .listStyle(.plain)
        .overlay {
            if items?.isEmpty == true {
                ContentUnavailableView("Chưa có hoạt động nào.", systemImage: "bell")
            } else if items == nil && error == nil {
                ProgressView()
            }
        }
        .background(.paper)
        .scrollContentBackground(.hidden)
        .navigationTitle("Hoạt động")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if items?.contains(where: { !$0.read }) == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đánh dấu đã đọc tất cả") {
                        Task {
                            await attempt { model.unread = try await model.api.markAllRead() }
                            await load()
                        }
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func tap(_ item: ActivityItem) {
        // Not tied to this view, so leaving it does not cancel the request.
        if !item.read { Task { @MainActor [model] in model.unread = (try? await model.api.markRead(ids: [item.id])) ?? model.unread } }
        open(PageRoute(id: item.pageId, fragment: refFragment(item.ref)))
    }

    private func load() async {
        await attempt {
            let feed = try await model.api.notifications()
            items = feed.items
            model.unread = feed.unread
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
            Text((who.isEmpty ? "Ai đó" : who).prefix(1).uppercased())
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
        .accessibilityLabel("\(item.read ? item.line : "\(item.line), chưa đọc"), \(item.createdAt.formatted(.relative(presentation: .named)))")
    }
}
