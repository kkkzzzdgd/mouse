# 0010. Spike S1: embedded OpenJDK Mobile Zero for JAR spiders

- Status: accepted (spike verdict: **no-go** on embedded Zero JVM; fall back per plan §8)
- Date: 2027-01-02

## Context

TVBox subscriptions heavily rely on JAR spiders (`csp_*` classes packaged as Java bytecode inside `.jar` archives, loaded through `DexSpiderLoader`/`JarLoader` on Android or xiugou-tv's companion process). Milestone **S1** required an embedded JVM on iOS (where JIT code generation is prohibited by code-signing rules outside TrollStore): build OpenJDK Mobile (`openjdk/mobile`, pinned commit `c13417aa36f8f44755d0984b58aa735d0b41f233`, JDK 28-internal) **Zero** interpreter as a static XCFramework, start `JNI_CreateJavaVM` inside an iOS Simulator, load a CatVod-shaped probe JAR, and measure cold start ≤ 1.5 s, category ≤ 3 s, memory delta ≤ 150 MB, Java loopback HTTP, and 200 calls without crashing.

## What we achieved (verified on GitHub Actions macOS runners)

1. **Built OpenJDK Mobile Zero for iOS Simulator** as a 60 MB `jlink` runtime image plus static native archives:
   - Fixed Zero WX macro mismatches (`MACOS_AARCH64` guards in `thread.inline.hpp`, `os_bsd_zero.cpp`) and libffi include paths (`include/ffi`).
   - Packaged and cached both the finished XCFramework + runtime and the incremental build tree (`actions/cache`), so later runs restored in seconds.
2. **Compiled `SpiderProbe.jar` (`javac --release`) and linked it into an iOS Simulator test bundle**: resolved `libjli.a` launcher symbol collisions (`java_md.o` vs `java_md_macosx.o`) by linking original sub-archives with `-Wl,-force_load` (excluding `libjli.a`/`libjsig.a`) plus re-fetched `libffi.a` (avoiding `libtool` merging of same-named `.o` members).
3. **The VM starts via JNI**: `JNI_CreateJavaVM` succeeds, Hotspot initializes G1 GC, allocates Java heap and metaspace, executes `java.lang.Object` `<clinit>` via `ZeroInterpreter`, and registers `java.lang.Object`'s five JNI native methods (`hashCode`, `wait0`, `notify`, `notifyAll`, `clone`).

## Why it fails: root cause in Zero + Continuations

Startup crashes reproducibly (`SIGSEGV`, `si_addr = 0x0`) at ~0.03–0.11 s during `java.lang.System.<clinit>` / `java.lang.ClassLoader.<clinit>` before any application JAR code runs.

**Evidence gathered via pre-JVM signal handler, register dump, and inline machine-code analysis:**
- Faulting instruction in `ZeroInterpreter::main_loop` (decoded from raw instruction words):
  `f9400028` (`ldr x8, [x1]`) → `d63f0100` (`blr x8`) — an indirect branch through a method's interpreter entry pointer whose value is **`0x0`**.
- Hotspot source (`src/hotspot/share/oops/method.cpp` lines 1310–1322):
  ```cpp
  if (h_method->is_continuation_native_intrinsic()) {
      _from_interpreted_entry = nullptr;
      ...
      AdapterHandlerLibrary::create_native_wrapper(h_method);
  }
  ```
  For virtual-thread / continuation native intrinsics, Hotspot clears the interpreter entry and expects `create_native_wrapper` to generate a JIT/assembly i2c wrapper. On **Zero** (which has no TemplateInterpreter code generation), the interpreter entry is never populated for these methods; resolving and invoking them during core class initialization branches directly to `nullptr`.

Changing thread stack size (32 MB pthread + `-Xss16m`), disabling compressed class pointers and compact object headers, or altering `dlopen(NULL, RTLD_FIRST)` handling all produced the identical faulting instruction and state, confirming this is a structural limitation of running unmodified `openjdk/mobile` Zero on iOS 26 Simulator with virtual-thread intrinsics enabled.

## Decision

Per the approved plan's **S1 fallback rule (§8 Risk & Fallback: "Zero 解释器性能不足 / OpenJDK 构建脆弱 → 不达标则回退为 JS + 规则型 + 远程伴生桥")**, Mouse **will not ship an embedded Zero JVM** as its default JAR strategy.

Adopt a tiered spider architecture:

1. **Native CMS + native rule spiders** (`MouseCms`, XPath / XBiubiu / AppYsV2 / T4 rules in `MouseCore`): fastest, no runtime bridge, covers a large share of TVBox sources.
2. **JavaScriptCore spiders** (`Packages/MouseSpiderJS`, validated `go` in ADR 0007): runs CatVod JS / drpy2 spiders natively on device with 0.07 s cold execution.
3. **Optional remote JVM companion bridge** (`MouseSpiderJVM` replaced by a network adapter implementing the companion protocol of xiugou-tv `SpiderServer`): users who need heavy `csp_*` JAR sites can run the companion on their own PC/NAS or a small container; requests are marshalled over local-network HTTP with timeouts and cancellation.

## Consequences

- We avoid a multi-hundred-MB JVM binary bloat, fragile zero-JIT patches, unbounded thread memory overhead, and long cold-start times on every user device.
- Users without a companion get CMS + JS + rule spiders (the majority of working public TVBox sources in 2026–2027, especially CMS type 0/1/4 and drpy JS sites). Pure JAR-only sources without JS equivalents require the optional companion — an explicit trade-off we document honestly for users rather than shipping a crashing JVM.
- Re-evaluation triggers: if OpenJDK Mobile fixes `create_native_wrapper` / `ContinuationEntry` for Zero (or ships a non-JIT mobile port supporting Java 21 with continuation intrinsics disabled), S1 can be re-spiked using the build and linking pipeline recorded in `spike/s1-jvm` (which already compiles and links cleanly).

## Alternatives considered

- **Patching Hotspot `Continuations` / `create_native_wrapper` for Zero ourselves**: deep VM internals (stack walking, virtual thread preemption, entry point invariants); high risk of additional platform-specific crashes, and even success would still carry slow Zero interpretation cost against S1's ≤1.5 s cold-start budget.
- **Running Server/Client VM on iOS Simulator and on device via TrollStore**: simulator supports JIT (Server VM), but App Store / standard sideloaded devices forbid runtime `MAP_JIT` pages, and relying on TrollStore-only code execution contradicts our sideload-friendly distribution model.
- **Cloud/public JAR execution service**: violates privacy and offline usability expectations and adds a dependency we cannot guarantee; an optional *user-controlled* companion is safer and under the user's control.
