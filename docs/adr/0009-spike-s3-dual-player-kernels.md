# 0009. Spike S3: dual playback kernels — AVPlayer + libmpv (MPVKit), with a Range-aware loopback proxy

- Status: accepted (spike verdict: **go** — AVPlayer + MPVKit; **no-go** on KSPlayer)
- Date: 2027-01-02

## Context

Mouse must cover the union of CatTV (ExoPlayer/Media3) and xiugou-tv (libmpv):
HLS/MP4 with headers, RTSP/RTMP/DASH and unusual containers, HEVC HDR, embedded ASS subtitles, and low latency / low memory. AVPlayer cannot inject `Referer`/`Cookie` onto HLS segments; libmpv covers those containers but needs a header-aware transport and a separate PiP/AirPlay path.

Milestone S3 compared **MPVKit/libmpv 1.1.1 (non-GPL `MPVKit` product)** vs **KSPlayer** vs **AVPlayer + loopback proxy** on an iOS Simulator (GitHub Actions `macos-latest`, Xcode 26.6, iPhone simulator arm64).

## Verdict

**Go on AVPlayer + MPVKit (libmpv) dual-kernel architecture. No-go on KSPlayer via SwiftPM.**

Spike workflow run `53193813678` passed **5/5** playback tests (`XCODE_TEST_EXIT=0`) on real ffmpeg-generated media served from a local Range HTTP server:

| Scenario | Kernel | Measured result |
|---|---|---|
| H.264 MP4 start + seek | AVPlayer | Ready in **1,109 ms** (earlier run 867 ms), playing, seek to 3.0 s in **2 ms** |
| HEVC Main10 HDR (`bt2020` / `smpte2084`) | AVPlayer | Playing (`pos=2.50 s`, `1280x720`, `dur=6.0 s`) |
| MP4 through loopback proxy with `Referer`/`Cookie`/`User-Agent` | AVPlayer + `LoopbackProxy` | `state=playing`, `pos=1.85 s`, `duration=5.0 s`, headers verified on upstream requests |
| HLS through loopback proxy (m3u8 + `.ts` segment rewriting) | AVPlayer + `LoopbackProxy` | `state=ready`, `duration=8.0 s`, playlist and segments fetched via proxy with injected headers |
| MP4 load + seek + HLS with headers | libmpv (`MpvEngine`) | Load **285 ms** (earlier run 583 ms), playing, seek completes within **620 ms**, HLS playing at `pos=3.0 s` |
| HEVC Main10 HDR | libmpv | Playing (`pos=2.3 s`, `1280x720`, `dur=6.0 s`) |
| MKV + ASS + SRT embedded subtitle tracks | libmpv | Playing (`duration=6.023 s`), enumerates **both** subtitle tracks `["sub:chi", "sub:eng"]` |
| 1080p60 H.264 memory footprint (libass + FFmpeg linked) | libmpv | Playing to `pos=4.9 s`, RSS **272.0 → 285.0 MB** (delta **+13.0 MB**, budget ≤ 250 MB delta) |

**KSPlayer SwiftPM integration failed (`KSPLAYER_BUILD_EXIT=1`)** in every run (including a minimal SwiftPM executable target depending on `KSPlayer`): compilation fails with `no such module 'Libavcodec'` inside `KSPlayer.framework`'s `.private.swiftinterface`. Additionally the KSPlayer repository is ~163 MB and its license is GPL-3.0, whereas MPVKit's non-GPL `MPVKit` product links cleanly once system frameworks (`CoreText`, `UIKit`, `Metal`, etc.) are declared.

## Decision

1. Keep `PlaybackEngine` as the protocol boundary (`Packages/MousePlayer/Sources/MousePlayer/PlaybackEngine.swift`) with `AVPlayerEngine` and `MpvEngine`.
2. **Default kernel is AVPlayer** for HLS, MP4, HDR/Dolby Vision, AirPlay and system PiP. **Fallback/compatibility kernel is libmpv (MPVKit)** for RTSP/RTMP, MKV/TS/WebM, embedded ASS subtitle tracks and GLSL shaders, selected by `KernelSelector` (M3) with automatic fallback.
3. **AVPlayer header injection goes through `LoopbackProxy`** (127.0.0.1 ephemeral port, `Network.framework` `NWListener`): rewrites m3u8 segment and `URI="…"` URLs, injects `Referer`/`Cookie`/`User-Agent` upstream, and **forwards HTTP `Range` and `Content-Range` headers** (required by AVPlayer for MP4 progressive playback — omitting `Range` causes `Operation Stopped`). In M3 this moves to `MouseProxy` (SwiftNIO) and gains the per-launch token, playlist ad purification via `MouseM3U8`, and `rules[].exclude` regex support.
4. MPVKit system framework linkage (`CoreText`, `CoreMedia`, `CoreVideo`, `Metal`, `QuartzCore`, `UIKit`, `AudioToolbox`, `Accelerate`) is declared in `MousePlayer/Package.swift`. Note that adding `.treatAllWarnings(as: .error)` to a package whose dependency tree includes local packages causes `xcodebuild` to combine `-warnings-as-errors` with its default `-suppress-warnings` (a hard compiler conflict); CI builds that package pass `SWIFT_SUPPRESS_WARNINGS=NO`.

## Consequences

- M3 can build on working `PlaybackEngine` conformances instead of unverified prototypes; both engines already pass AVPlayer/MKV/HEVC/HLS playback on simulator.
- Remaining S3 items to close in M3 on real hardware (dogfood): visible video output for `MpvEngine` (currently `vo=null`/`ao=null` during demux/decode verification; needs a Metal `CAMetalLayer` + `mpv_render_context` integration and PiP path verification), RTSP/TCP live streaming tests, and real-device thermal/memory profiling.
- KSPlayer is rejected; we do not ship a third player stack.

## Alternatives considered

- **KSPlayer (VLCKit/FFmpeg based)**: SwiftPM consumer build broken out of the box (`Libavcodec` module not found), heavier repo footprint, GPL-3.0. Rejected.
- **AVPlayer only**: cannot decode MKV or render ASS track metadata cleanly, lacks libass and RTSP/RTMP. Rejected as sole kernel (CatTV also pairs ExoPlayer with fallback decoders).
- **libmpv only**: gives up system AirPlay, native PiP, Dolby Vision pipeline and lowest-power HLS path. Rejected as sole kernel.
