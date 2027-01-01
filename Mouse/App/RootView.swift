import MouseSupport
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(String(localized: "build.version")) {
                        Text(model.buildInfo.version)
                    }
                    .accessibilityIdentifier("build-info.version")

                    LabeledContent(String(localized: "build.commit")) {
                        Text(
                            model.buildInfo.commit.isEmpty
                                ? String(localized: "build.local") : model.buildInfo.shortCommit)
                    }
                    .accessibilityIdentifier("build-info.commit")

                    LabeledContent(String(localized: "build.run")) {
                        Text(
                            model.buildInfo.buildID.isEmpty ? String(localized: "build.local") : model.buildInfo.buildID
                        )
                    }
                    .accessibilityIdentifier("build-info.run")
                } header: {
                    Text(String(localized: "build.header"))
                } footer: {
                    Text(String(localized: "root.footer"))
                }
            }
            .navigationTitle(String(localized: "root.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
