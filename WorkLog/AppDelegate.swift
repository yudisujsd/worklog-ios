import UIKit
import SwiftUI

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    private func route(_ url: URL) -> Bool {
        guard url.scheme == "worklog", url.host == "today" else { return false }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("WorkLogOpenToday"), object: nil)
        }
        return true
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        route(url)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: WorkLogRootView())
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
