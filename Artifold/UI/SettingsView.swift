import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if let user = model.user {
                    Section("Account") {
                        LabeledContent("Name", value: user.name)
                        LabeledContent("Email", value: user.email)
                    }
                }
                Section("Appearance") {
                    Picker("Theme", selection: $model.theme) {
                        Text("System").tag(Theme.system)
                        Text("Light").tag(Theme.light)
                        Text("Dark").tag(Theme.dark)
                    }
                }
                Section {
                    NavigationLink("API keys") { KeysView() }
                    if model.user?.isAdmin == true { NavigationLink("Members") { MembersView() } }
                }
                Section {
                    Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                } footer: {
                    Text("Server: \(model.api.baseURL.host() ?? "")")
                }
            }
            .scrollContentBackground(.hidden)
            .background(.paper)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct KeysView: View {
    @Environment(AppModel.self) private var model
    @State private var keys: [APIKey] = []
    @State private var name = ""
    @State private var created: String?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Work laptop", text: $name)
                Button("Create key") {
                    act { created = try await model.api.createKey(name: name).key; name = "" }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Text("Keys let Claude Code publish pages as you over MCP.")
            }
            if let created {
                Section {
                    Text(created).font(.footnote.monospaced()).textSelection(.enabled)
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = created }
                } header: { Text("New key") } footer: { Text("Copy it now: it will not be shown again.") }
            }
            Section("Your keys") {
                ForEach(keys.filter { $0.revokedAt == nil }) { k in
                    VStack(alignment: .leading) {
                        Text(k.name).foregroundStyle(.ink)
                        Text("\(k.prefix)… · \(k.lastUsedAt.map { "used \($0.formatted(.relative(presentation: .named)))" } ?? "never used")")
                            .font(.caption).foregroundStyle(.muted)
                    }
                    .swipeActions { Button("Revoke", role: .destructive) { act { try await model.api.deleteKey(k.id) } } }
                }
            }
            if let error { Text(error).foregroundStyle(.clay) }
        }
        .scrollContentBackground(.hidden)
        .background(.paper)
        .navigationTitle("API keys")
        .task { await load() }
    }

    private func act(_ f: @escaping () async throws -> Void) {
        Task {
            do { try await f(); error = nil } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        do { keys = try await model.api.keys() } catch { self.error = error.localizedDescription }
    }
}

struct MembersView: View {
    @Environment(AppModel.self) private var model
    @State private var members: [Member] = []
    @State private var adminEmail = ""
    @State private var email = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("name@company.com", text: $email)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Add member") { act { try await model.api.addMember(email: email); email = "" } }
                    .disabled(!email.contains("@"))
            } footer: {
                Text("Only these Google accounts can sign in.")
            }
            Section("Members") {
                ForEach(members) { m in
                    Text(m.email)
                        .swipeActions {
                            if m.email != model.user?.email && m.email != adminEmail {
                                Button("Remove", role: .destructive) { act { try await model.api.removeMember(email: m.email) } }
                            }
                        }
                }
            }
            if let error { Text(error).foregroundStyle(.clay) }
        }
        .scrollContentBackground(.hidden)
        .background(.paper)
        .navigationTitle("Members")
        .task { await load() }
    }

    private func act(_ f: @escaping () async throws -> Void) {
        Task {
            do { try await f(); error = nil } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        do {
            let m = try await model.api.members()
            members = m.allowed
            adminEmail = m.adminEmail
        } catch { self.error = error.localizedDescription }
    }
}
