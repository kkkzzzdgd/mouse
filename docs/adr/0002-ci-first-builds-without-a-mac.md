# 0002. CI-first builds without a Mac

- Status: accepted
- Date: 2027-01-01

## Context

Development happens on a Windows machine with no access to macOS or Xcode. Compiling and signing an iOS app requires both. GitHub Actions provides macOS runners free of charge for public repositories.

## Decision

All iOS builds, simulator tests and release artifacts are produced by GitHub Actions macOS runners (`ios.yml`, `dogfood.yml`). The development machine only runs what it can: the platform-agnostic `MouseCore` package with `swift test` under Swift for Windows, plus formatting with `swift-format`. Real-device verification is done by the owner, who installs the unsigned `.ipa` through AltStore / SideStore / Sideloadly.

## Consequences

- Domain logic must live in packages that build without Apple frameworks; this is also what makes it testable everywhere (`Packages/MouseCore`).
- There is no Instruments and no interactive simulator. Performance work relies on an in-app performance HUD and log export rather than external tooling, and UI bugs are reproduced through snapshot and XCUITest cases on CI.
- Feedback loops are minutes, not seconds. Each change therefore goes in with tests that can fail on Windows first.
- Simulator names are resolved at run time (`scripts/ci/pick_simulator.sh`) because runner images change; the Xcode version is pinned to `latest-stable` and logged.
- Releases are unsigned IPAs with SHA-256 checksums; sideload tools apply the user's signature.

## Alternatives considered

- **Cloud Mac / buying a Mac**: would shorten loops, but is not required for correctness and can be adopted later without changing the architecture.
- **Cross-compiling from Windows**: not supported for iOS SDK targets.
