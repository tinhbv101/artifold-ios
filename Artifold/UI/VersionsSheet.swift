import SwiftUI

struct VersionsSheet: View {
    let page: Page
    var onRestore: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [Version] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(versions) { v in
                    NavigationLink {
                        ContentWebView(url: v.frameUrl)
                            .ignoresSafeArea(edges: .bottom)
                            .navigationTitle("Version \(v.version)")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                if page.canEdit && v.version != page.version {
                                    Button("Restore") { restore(v) }
                                }
                            }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Version \(v.version)").font(.system(.body, design: .serif)).foregroundStyle(.ink)
                                if v.version == page.version {
                                    Text("Current").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.claysoft, in: Capsule()).foregroundStyle(.clay)
                                }
                            }
                            Text("\(v.createdBy) · \(v.createdAt, format: .dateTime.day().month().hour().minute())")
                                .font(.caption).foregroundStyle(.muted)
                        }
                    }
                    .listRowBackground(Color.card)
                }
                if let error { Text(error).foregroundStyle(.clay) }
            }
            .scrollContentBackground(.hidden)
            .background(.paper)
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                do { versions = try await model.api.versions(id: page.id) } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func restore(_ v: Version) {
        Task {
            do {
                _ = try await model.api.restoreVersion(id: page.id, v.version)
                onRestore()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
