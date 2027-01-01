import MouseSupport
import Observation

/// Root object graph of the app.
///
/// Everything the UI reads is exposed here as state; views never reach into services directly.
@Observable
@MainActor
final class AppModel {
    let buildInfo: AppBuildInfo

    init(buildInfo: AppBuildInfo) {
        self.buildInfo = buildInfo
    }
}
