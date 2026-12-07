import SwiftUI

struct CommentsSheet: View {
    let page: Page
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [Comment] = []
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if comments.isEmpty {
                    Text("No comments yet.").foregroundStyle(.muted)
                }
                ForEach(comments) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c.author.display).font(.subheadline.weight(.semibold)).foregroundStyle(.ink)
                            Spacer()
                            Text(c.createdAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.muted)
                        }
                        Text(c.body).foregroundStyle(.ink)
                    }
                    .listRowBackground(Color.card)
                    .swipeActions {
                        if c.canDelete {
                            Button("Delete", role: .destructive) {
                                Task {
                                    do { try await model.api.deleteComment(id: page.id, c.id); await load() } catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.clay) }
            }
            .scrollContentBackground(.hidden)
            .background(.paper)
            .safeAreaInset(edge: .bottom) {
                if page.deletedAt == nil {
                    HStack {
                        TextField("Add a comment", text: $draft, axis: .vertical).lineLimit(1...4)
                        Button("Post") { post() }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding()
                    .background(.card)
                }
            }
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
    }

    private func post() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                comments.append(try await model.api.addComment(id: page.id, body: body))
                draft = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func load() async {
        do { comments = try await model.api.comments(id: page.id) } catch { self.error = error.localizedDescription }
    }
}
