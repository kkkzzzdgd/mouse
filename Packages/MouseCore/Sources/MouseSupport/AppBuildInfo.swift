import Foundation

/// Identity of the running build, shown in Settings → About and embedded in every diagnostic export.
///
/// `commit` and `buildID` are written by CI into `Info.plist` (`MouseCommit`, `MouseBuildID`);
/// local builds leave them empty, which the UI renders as “本地构建”.
public struct AppBuildInfo: Sendable, Hashable, Codable {
    public var version: String
    public var build: String
    public var commit: String
    public var buildID: String
    public var isDebug: Bool

    public init(version: String, build: String, commit: String = "", buildID: String = "", isDebug: Bool = false) {
        self.version = version
        self.build = build
        self.commit = commit
        self.buildID = buildID
        self.isDebug = isDebug
    }

    /// Reads `CFBundleShortVersionString`, `CFBundleVersion`, `MouseCommit` and `MouseBuildID`
    /// from an `Info.plist` dictionary; missing keys fall back to empty strings.
    public init(infoDictionary: [String: Any], isDebug: Bool) {
        func string(_ key: String) -> String {
            infoDictionary[key] as? String ?? ""
        }
        version = string("CFBundleShortVersionString")
        build = string("CFBundleVersion")
        commit = string("MouseCommit")
        buildID = string("MouseBuildID")
        self.isDebug = isDebug
    }

    public static func current(bundle: Bundle = .main, isDebug: Bool) -> AppBuildInfo {
        AppBuildInfo(infoDictionary: bundle.infoDictionary ?? [:], isDebug: isDebug)
    }

    /// First seven characters of the commit, the conventional short form.
    public var shortCommit: String {
        guard commit.count > 7 else { return commit }
        return String(commit.prefix(7))
    }

    /// One-line rendering, for example `0.1.0 (12) · 1a2b3c4`.
    public var shortDescription: String {
        var parts = ["\(version) (\(build))"]
        if !commit.isEmpty {
            parts.append(shortCommit)
        }
        return parts.joined(separator: " · ")
    }
}
