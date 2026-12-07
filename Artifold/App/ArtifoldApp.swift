import SwiftUI

@main
struct ArtifoldApp: App {
    @State private var model = AppModel()

    init() {
        // Serif (New York) navigation titles, as in the web's Paper look.
        func serif(_ style: UIFont.TextStyle) -> UIFont {
            let d = UIFont.preferredFont(forTextStyle: style).fontDescriptor.withDesign(.serif)!
                .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
            return UIFont(descriptor: d, size: 0)
        }
        let ink = UIColor(resource: .ink)
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: serif(.largeTitle), .foregroundColor: ink]
        UINavigationBar.appearance().titleTextAttributes = [.font: serif(.headline), .foregroundColor: ink]
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(model.theme.scheme)
                .tint(.clay)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isRunningTests {
                Color.paper
            } else if model.user != nil {
                PagesView()
            } else {
                SignInView()
            }
        }
        .task { await model.start() }
    }
}
