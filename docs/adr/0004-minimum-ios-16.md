# 0004. Minimum iOS 16 instead of 17

- Status: accepted
- Date: 2027-01-01

## Context

ADR 0001 set the minimum deployment target to iOS 17.0, which allowed the Observation framework (`@Observable`, `@Environment(SomeModel.self)`). The first real device check showed the constraint: the reference iPhone (iPhone 13 Pro Max) runs iOS 16.0 with TrollStore, and upgrading it would remove TrollStore. Installed on iOS 16 through TrollStore, the app crashed at launch before `main`:

```
Library not loaded: /usr/lib/swift/libswiftObservation.dylib
```

## Decision

The minimum deployment target is iOS 16.0 in `project.yml` and in `Packages/MouseCore`. App state uses `ObservableObject` with `@StateObject` and `@EnvironmentObject` instead of Observation.

## Consequences

- The app runs on iOS 16 installations that can carry TrollStore, which is the way the reference device installs builds.
- `@Observable` and other iOS 17-only APIs cannot be used unconditionally; anything newer needs an `#available` fallback at the call site.
- `MouseCore` stays platform-agnostic, so the lower minimum only affects the app target's SwiftUI code.
- When the deployment target rises again (for example once iOS 17 is the floor), moving back to Observation is a small, contained change.

## Alternatives considered

- **Keep iOS 17 and update the device**: updating to iOS 17 removes TrollStore on this device; not acceptable as a hard requirement.
- **Availability-gated Observation**: a duplicated state model for two OS versions, for no benefit today.

## Related

Amends [0001](0001-ios-only-native-swift.md) on the minimum OS version only.
