import SwiftUI
import UserNotifications

/// Owns the model so APNs callbacks and a cold-launch notification tap reach it before any view exists.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !model.isRunningTests {
            UNUserNotificationCenter.current().delegate = self
            UNUserNotificationCenter.current().setNotificationCategories(quickCategories())
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        model.pushToken(deviceToken)
    }

    // No token (e.g. no signing team): push stays off, in-app activity still works.
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        Task { await model.refreshUnread() }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        let note = (response as? UNTextInputNotificationResponse)?.userText
        guard let text = await quickActionResult(api: model.api, actionIdentifier: response.actionIdentifier,
                                                 userInfo: request.content.userInfo, note: note) else {
            model.openFromPush(request.content.userInfo)
            return
        }
        let result = UNMutableNotificationContent()
        result.title = request.content.title
        result.body = text
        result.userInfo = ["page_id": request.content.userInfo["page_id"] ?? "", "ref": request.content.userInfo["ref"] ?? ""]
        try? await center.add(UNNotificationRequest(identifier: request.identifier, content: result, trigger: nil))
    }
}

@main
struct ArtifoldApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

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
        .onOpenURL { model.open($0) }
    }
}
