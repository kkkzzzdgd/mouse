import Combine
import MouseSupport

/// Root object graph of the app.
///
/// Everything the UI reads is exposed here as state; views never reach into services directly.
/// `ObservableObject` rather than `@Observable`: the Observation framework needs iOS 17, and the
/// reference device runs iOS 16 (see ADR 0004).
@MainActor
final class AppModel: ObservableObject {
    let buildInfo: AppBuildInfo

    init(buildInfo: AppBuildInfo) {
        self.buildInfo = buildInfo
    }
}
