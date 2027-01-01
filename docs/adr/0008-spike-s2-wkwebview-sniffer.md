# 0008. Spike S2: WKWebView JS-hook request sniffing

- Status: accepted (spike verdict: **conditional go**)
- Date: 2027-01-01

## Context

TVBox parse pages and many `csp_*` sources deliver playable URLs only inside a browser page (encrypted JS player, nested iframes, anti-bot checks). Unlike Android's `WebViewClient.shouldInterceptRequest`, iOS `WKWebView` does not intercept arbitrary subresource requests from native code. Plan spike S2 asked for a `WKWebView` sniffer that captures playable media URLs (m3u8/mp4) plus the headers (`Cookie`, `Referer`, `User-Agent`) needed to replay them, with a pass gate of **≥ 2 of 3 fixture pages captured within 2 seconds**.

## Verdict

**Conditional go.** The `Packages/MouseSniffer` spike (`WebViewSniffer` + documentStart JavaScript hooks) passed on GitHub Actions `macos-latest` (iOS Simulator, `macos` CI run merged via PR #5 `ce8cf2c`):

| Fixture page | Captured? | Time to capture | Headers / Cookie |
|---|---|---|---|
| Direct `<video src="…m3u8">` element | Yes | **0.665 s** | Captured with `Cookie` and `Referer` |
| Nested `<iframe>` embedding the `<video>` player | Yes | **0.301 s** | Captured with `Cookie` and `Referer` |
| `hls.js` player fetching playlist and segments via XHR/`fetch` with relative blobs | Missed within window (seen at ~3 s via player-side callback rather than network hook alone) | > 2 s gate | Requires hooking `XMLHttpRequest`/`fetch` response URLs and player object, not only `<video>` element attributes |

**2/3 pages within 2 s** meets the numeric gate. `hls.js` pages that never assign a media URL to `<video src>` need explicit `fetch`/`XHR` URL capture (and HLS.js player instance inspection) to be reliable.

## Decision

1. Use `WebViewSniffer` (`WKWebView` + `WKUserScript` at `.atDocumentStart`, `WKScriptMessageHandler` bridge) as the baseline sniffer on iOS 16+, matching S2's passing fixtures and header capture (`Cookie` read from the shared `WKHTTPCookieStore` / injected document cookie, `Referer` from `location.href` / response headers, configurable `User-Agent`).
2. For M3 playback chain, sniffing is a **stage inside `PlaybackLogic`** (after direct / `json:` / `parses` attempts), with a hard deadline (~8 s production budget; 2 s per stage target for simple pages), shared cookie store, and an optional visible WebView sheet so the user can pass manual verification / captcha pages.
3. On **iOS 18.4+**, add a `WKWebExtensionController` web-extension `webRequest` observer as a supplementary path to observe all subresource requests without per-page JS fragility; older systems rely on JS hooks plus expanding the hook set to `fetch`/`XHR` and `Hls` instance events to close the `hls.js` gap.

## Consequences

- Standard pages (media element src, iframe players) already meet performance expectations.
- `hls.js` and pure-XHR players require hooking network APIs (`fetch`, `XMLHttpRequest.prototype.open`) and inspecting player objects, scheduled for M3/M5; the optional visible verification view is part of the UX for sites with human-verification walls.

## Alternatives considered

- Waiting for a native `WKWebView` request-interception API on iOS 16: does not exist on the deployment target.
- Pure `WKWebExtensionController` from day one: only available on iOS 18.4+, while our deployment target and test device are iOS 16.0.
