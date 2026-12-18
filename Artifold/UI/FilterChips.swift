import SwiftUI

struct Facets {
    var tags: [Tag] = []
    var folders: [Folder] = []
    var views: [SavedView] = []
}

struct FilterChips: View {
    let filter: PageFilter
    let facets: Facets
    let onChange: (PageFilter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row {
                if filter.narrowed {
                    chip("Clear filters", icon: "xmark", on: false) { onChange(PageFilter(tab: filter.tab, q: filter.q)) }
                }
                ForEach(facets.views) { v in
                    chip(v.name, icon: "bookmark", on: false) { onChange(PageFilter.parse(v.query)) }
                        .accessibilityHint("Saved view")
                }
                ForEach(pageKinds, id: \.wire) { k in
                    chip(k.label, on: filter.kind == k.wire) { update { $0.kind = filter.kind == k.wire ? nil : k.wire } }
                }
            }
            if !facets.folders.isEmpty || !facets.tags.isEmpty {
                row {
                    if let current = facets.folders.first(where: { $0.id == filter.folder }) {
                        chip("Up", icon: "chevron.left", on: false) { update { $0.folder = current.parentId } }
                            .accessibilityLabel("Parent folder")
                        chip(current.name, icon: "folder", on: true) { update { $0.folder = current.parentId } }
                    }
                    ForEach(childFolders(facets.folders, of: facets.folders.first { $0.id == filter.folder }?.id)) { f in
                        chip(f.name, icon: "folder", on: false) { update { $0.folder = f.id } }
                    }
                    ForEach(facets.tags, id: \.name) { t in
                        chip("#\(t.name) · \(t.count)", on: filter.tag == t.name) {
                            update { $0.tag = filter.tag == t.name ? nil : t.name }
                        }
                    }
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func update(_ change: (inout PageFilter) -> Void) {
        var f = filter
        change(&f)
        onChange(f)
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content() }.padding(.horizontal)
        }
    }

    private func chip(_ title: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Label(title, systemImage: icon) } else { Text(title) }
            }
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(on ? Color.clay.opacity(0.18) : Color.card, in: Capsule())
            .overlay(Capsule().stroke(on ? Color.clay : Color.line))
            .foregroundStyle(.ink)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
