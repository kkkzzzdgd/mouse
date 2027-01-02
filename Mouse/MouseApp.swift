import SwiftUI

@main
struct MouseApp: App {
    @StateObject private var rootModel = AppRootModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(rootModel)
        }
    }
}
