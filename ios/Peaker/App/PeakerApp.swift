import SwiftUI
import UIKit

@main
struct PeakerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .task { await model.start() }
        }
        .commands { PeakerCommands(model: model) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Without the system's "Find" in the menu bar: ⌘F is the peak search (`PeakerCommands`).
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let menu = UIMainMenuSystem.Configuration()
        menu.findingPreference = .removed
        UIMainMenuSystem.shared.setBuildConfiguration(menu)
        return true
    }

    /// iOS launched or woke the app because pack downloads in a background session finished.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard let downloader = BackgroundDownloader.shared(identifier: identifier) else {
            completionHandler()
            return
        }
        // UIKit calls this on the main thread and expects the handler to be called there.
        nonisolated(unsafe) let handler = completionHandler
        downloader.handleEvents { handler() }
    }
}
