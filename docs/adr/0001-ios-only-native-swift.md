# 0001. iOS only, native Swift and SwiftUI

- Status: accepted (minimum OS amended by [0004](0004-minimum-ios-16.md))
- Date: 2027-01-01

## Context

Mouse fuses the capabilities of two open-source players, CatTV (Android, Kotlin/Compose/Media3, AGPL-3.0) and 修狗TV xiugou-tv (Windows, Flutter/libmpv plus a JVM companion process, GPL-3.0), into one product that must be more complete, faster and more maintainable than either. The product is distributed by self-signing / sideloading first (AltStore, SideStore, TrollStore), not through the App Store.

Neither parent has iOS code, so nothing can be reused as code; both serve as behavioural specifications and as sources of data and script assets (JavaScript libraries, shader files, block lists, the CatVod `Spider` contract).

## Decision

Mouse is an iOS-only application written in Swift with SwiftUI, targeting iPhone and iPad from iOS 17.0, with tvOS kept out of scope but not designed out. Sideloading is the primary distribution channel.

## Consequences

- Platform integration (Picture in Picture, AirPlay, lock-screen controls, background audio, Share sheet, Files, Widgets, App Intents) is first class instead of a bridge away.
- Running spider plugins downloaded from user configs is allowed: a JVM may be embedded for JAR spiders and JavaScriptCore for JS spiders. An App Store build would have to ship without those runtimes (see ADR on the JVM once the spike concludes).
- The Java companion sources of xiugou-tv (`android.*` shims, CatVod contract) can be compiled for the embedded JVM; everything else is rewritten in Swift.
- tvOS support later means keeping focus-engine concerns in the design system, not in feature code.

## Alternatives considered

- **Flutter**: reuses xiugou-tv's Dart logic, but its UI is desktop-shaped and untested, iOS integration is weaker, and the player and spider host would still be native plugins.
- **Kotlin Multiplatform / Compose Multiplatform**: no code to reuse on iOS either, heavier toolchain for a single target.
- **Two native apps sharing a spider host**: double the business logic; rejected on maintainability.
