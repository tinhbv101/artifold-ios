import SwiftUI

struct ShareSheet: View {
    let page: Page
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: Sharing?
    @State private var email = ""
    @State private var role = "viewer"
    @State private var suggestions: [String] = []
    @State private var error: String?
    @State private var copied = false
    @State private var asked: ConfirmQuestion?

    // The server lets only the owner read or change sharing.
    private var canShare: Bool { page.role == .owner && page.deletedAt == nil }
    private var isOwner: Bool { canShare }

    var body: some View {
        NavigationStack {
            Form {
                if canShare {
                    Section("Invite") {
                        TextField("Add people by email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        ForEach(suggestions.filter { $0 != email }.prefix(4), id: \.self) { s in
                            Button(s) { email = s }.foregroundStyle(.ink)
                        }
                        Picker("Role", selection: $role) {
                            Text("Can view").tag("viewer")
                            Text("Can edit").tag("editor")
                        }
                        Button("Invite") {
                            act { try await model.api.share(id: page.id, email: email.trimmingCharacters(in: .whitespaces), role: role); email = "" }
                        }
                        .disabled(!email.contains("@"))
                    }
                }
                if let sharing {
                    Section("People with access") {
                        LabeledContent(page.owner.display, value: "Owner")
                        ForEach(sharing.shares, id: \.email) { s in
                            if canShare {
                                Picker(s.email, selection: Binding(get: { s.role }, set: { r in
                                    act { try await model.api.share(id: page.id, email: s.email, role: r) }
                                })) {
                                    Text("Can view").tag("viewer")
                                    Text("Can edit").tag("editor")
                                }
                                .swipeActions {
                                    Button("Remove", role: .destructive) { act { try await model.api.unshare(id: page.id, email: s.email) } }
                                }
                            } else {
                                LabeledContent(s.email, value: s.role == "editor" ? "Can edit" : "Can view")
                            }
                        }
                    }
                    Section("Team") {
                        Picker("Everyone on the team", selection: Binding(get: { sharing.teamRole }, set: { r in
                            act { try await model.api.setTeamAccess(id: page.id, role: r) }
                        })) {
                            Text("No access").tag("none")
                            Text("Can view").tag("viewer")
                            Text("Can edit").tag("editor")
                        }
                        .disabled(!canShare)
                    }
                    Section {
                        Toggle("Public link", isOn: Binding(get: { sharing.publicUrl != nil }, set: { on in
                            publicLink(on)
                        }))
                        .disabled(!isOwner)
                        if let url = sharing.publicUrl {
                            Text(url.absoluteString).font(.footnote.monospaced()).foregroundStyle(.muted).textSelection(.enabled)
                            Button(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") {
                                UIPasteboard.general.url = url
                                copied = true
                            }
                        }
                    } footer: {
                        Text("Anyone with the public link can view the current version without signing in.")
                    }
                    Section {
                        ShareLink(item: sharing.publicUrl ?? model.api.baseURL.appendingPathComponent("a/\(page.id)"),
                                  subject: Text(page.title)) {
                            Label("Share via…", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if !canShare {
                    Section {
                        ShareLink(item: model.api.baseURL.appendingPathComponent("a/\(page.id)"), subject: Text(page.title)) {
                            Label("Share via…", systemImage: "square.and.arrow.up")
                        }
                    } footer: { Text("Only the owner can change who has access.") }
                }
                if let error { Text(error).foregroundStyle(.clay) }
            }
            .scrollContentBackground(.hidden)
            .background(.paper)
            .navigationTitle("Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirm("Show data to anyone with the link?", action: "Continue", $asked) { publicLink(true, confirm: $0.confirm) }
            .task { if canShare { await load() } }
            .task(id: email) {
                guard canShare, email.count >= 2 else { suggestions = []; return }
                try? await Task.sleep(for: .milliseconds(250))
                suggestions = (try? await model.api.emails(query: email)) ?? []
            }
        }
    }

    private func publicLink(_ on: Bool, confirm: String? = nil) {
        act {
            do {
                _ = try await model.api.setPublicLink(id: page.id, on, confirm: confirm)
            } catch let e as APIError {
                guard let q = ConfirmQuestion(e, pageId: page.id) else { throw e }
                asked = q
            }
        }
    }

    private func act(_ f: @escaping () async throws -> Void) {
        Task {
            do { try await f(); error = nil } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        do { sharing = try await model.api.sharing(id: page.id) } catch { self.error = error.localizedDescription }
    }
}
