import SwiftUI

@main
struct ASETestApp: App {
    init() {
        AppToken.saveFromLaunch()
        Notifier.shared.listen()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
