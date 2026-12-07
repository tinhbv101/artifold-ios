import SwiftUI
import UniformTypeIdentifiers

/// New page, or a new version of an existing one, from files or a folder picked in Files.
struct UploadView: View {
    enum Mode { case create, newVersion(Page) }
    let mode: Mode
    var onDone: (Page) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var files: [UploadFile] = []
    @State private var picking: [UTType]?
    @State private var busy = false
    @State private var error: String?

    private var heading: String {
        if case .create = mode { return "New page" }
        return "New version"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(isCreate ? "Title" : "New title (optional)", text: $title)
                }
                Section {
                    Button("Choose files", systemImage: "doc.badge.plus") { picking = [.item] }
                    Button("Choose a folder", systemImage: "folder.badge.plus") { picking = [.folder] }
                } footer: {
                    Text("Include an index.html. Folders keep their structure.")
                }
                if !files.isEmpty {
                    Section("\(files.count) files") {
                        ForEach(files, id: \.path) { f in
                            LabeledContent(f.path, value: ByteCountFormatter.string(fromByteCount: Int64(f.data.count), countStyle: .file))
                                .font(.footnote)
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.clay) }
            }
            .scrollContentBackground(.hidden)
            .background(.paper)
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button("Upload") { upload() }.disabled(files.isEmpty || (isCreate && title.isEmpty))
                    }
                }
            }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: picking ?? [.item], allowsMultipleSelection: true) { result in
                do { files = try Self.read(try result.get()) } catch { self.error = error.localizedDescription }
            }
        }
    }

    private var isCreate: Bool { if case .create = mode { true } else { false } }

    private func upload() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let page: Page
                switch mode {
                case .create: page = try await model.api.createPage(title: title, files: files)
                case let .newVersion(p): page = try await model.api.newVersion(id: p.id, baseVersion: p.version, title: title, files: files)
                }
                onDone(page)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    /// Reads picked files; a folder contributes its files with paths relative to it.
    static func read(_ urls: [URL]) throws -> [UploadFile] {
        var out: [UploadFile] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let base = url.standardizedFileURL.path + "/"
                let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                           options: [.skipsHiddenFiles])
                while let item = items?.nextObject() as? URL {
                    guard (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                    out.append(UploadFile(path: String(item.standardizedFileURL.path.dropFirst(base.count)), data: try Data(contentsOf: item)))
                }
            } else {
                out.append(UploadFile(path: url.lastPathComponent, data: try Data(contentsOf: url)))
            }
        }
        return out
    }
}
