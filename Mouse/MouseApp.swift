import MouseSupport
import SwiftUI

@main
struct MouseApp: App {
    @StateObject private var model = AppModel(buildInfo: AppBuildInfo.current(isDebug: isDebugBuild))

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}

private let isDebugBuild: Bool = {
    #if DEBUG
    true
    #else
    false
    #endif
}()
