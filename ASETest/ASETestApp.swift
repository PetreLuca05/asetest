import SwiftUI

@main
struct ASETestApp: App {
    init() {
        AppToken.saveFromLaunch()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
