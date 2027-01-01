import MouseSupport
import SwiftUI

@main
struct MouseApp: App {
    @State private var model = AppModel(buildInfo: AppBuildInfo.current(isDebug: isDebugBuild))

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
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
