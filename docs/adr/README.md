# Architecture Decision Records

An ADR captures a decision that is expensive to reverse: the context, the decision, its consequences and the alternatives that were rejected. Keep each one short; link to code and to the plan for details.

File naming: `NNNN-kebab-case-title.md`, numbered in the order decisions are taken. An ADR is never edited after the fact to hide a reversal — supersede it with a new one and add `Superseded by NNNN` at the top of the old file.

## Template

```markdown
# NNNN. Title

- Status: proposed | accepted | superseded by NNNN
- Date: YYYY-MM-DD

## Context
What forces are at play? What is the problem?

## Decision
What we decided, in one or two sentences.

## Consequences
What becomes easier, harder or possible because of this.

## Alternatives considered
The options that were rejected and why.
```

## Index

| ADR | Title | Status |
|---|---|---|
| 0001 | [iOS only, native Swift and SwiftUI](0001-ios-only-native-swift.md) | accepted |
| 0002 | [CI-first builds without a Mac](0002-ci-first-builds-without-a-mac.md) | accepted |
| 0003 | [Generated Xcode project, strict Swift 6 toolchain](0003-generated-project-and-strict-toolchain.md) | accepted |
| 0004 | [Minimum iOS 16 instead of 17](0004-minimum-ios-16.md) | accepted |
| 0007 | [Spike S4: JavaScriptCore hosts CatVod-style JS spiders](0007-spike-s4-javascriptcore.md) | accepted (go) |
<<<<<<< HEAD
=======
| 0008 | [Spike S2: WKWebView JS-hook sniffing](0008-spike-s2-wkwebview-sniffer.md) | accepted (conditional go) |
| 0009 | [Spike S3: AVPlayer + libmpv dual kernels, KSPlayer rejected](0009-spike-s3-dual-player-kernels.md) | accepted (go) |
| 0010 | [Spike S1: embedded OpenJDK Mobile Zero for JAR spiders](0010-spike-s1-embedded-jvm.md) | accepted (no-go; JS + rules + companion bridge) |
>>>>>>> 48bdeee (docs: record spike S1 verdict (no-go on embedded Zero JVM) in ADR 0010)
