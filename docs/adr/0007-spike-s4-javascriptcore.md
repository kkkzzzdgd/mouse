# 0007. Spike S4: JavaScriptCore hosts CatVod-style JS spiders

- Status: accepted (spike verdict: **go**)
- Date: 2027-01-01

## Context

TVBox subscriptions commonly carry JavaScript spiders (drpy2 / CatVod JS) alongside JAR spiders. Android runs them on QuickJS and embeds crypto-js and Cheerio; on iOS the system JavaScriptCore is the natural engine: it ships with the OS, has JIT on device (subject to Apple's WebKit/JSC rules — on iOS JavaScriptCore in third-party apps runs without JIT, unlike inside Safari/WKWebView, which still suits DOM-free spider scripts), and adds nothing to the binary.

Plan milestone S4 asked for a spike host exposing `req` / `pdfh` / `pdfa` / `pd` / `local` plus crypto-js, with a pass gate of **3/3 real fixture spiders returning a playable address, each in ≤ 2 seconds**.

## Verdict

**Go.** Three fixture spiders ran on macOS CI (GitHub Actions `macos-latest`, Xcode 26.6, JavaScriptCore) through `Packages/MouseSpiderJS`:

| Fixture | What it exercises | Result | Elapsed |
|---|---|---|---|
| HTML catalog / detail / play | `req` GET, `pdfa`, `pdfh` (Text, href, data-original), `pd` with relative URL join | 3/3 calls returned expected values; playable `https://…/2.m3u8` URL | 0.062 s |
| POST search with token cache | `req` POST JSON (`data`), headers, `local.get`/`local.set` token persistence across calls, `pdfa` over response HTML | Token logged in once, reused on the second search; playable id returned | 0.069 s |
| Signed API with crypto-js | Loads real `crypto-js` 4.2.0, MD5 known answer, AES-128-CBC encrypt/decrypt round-trip, GET with encoded query and custom headers | MD5 and AES known answers passed; playable URL returned | 0.072 s |

All three are two orders of magnitude inside the 2 s gate. Each test additionally asserts the 2 s budget in code.

## Decision

1. Spider JS runs on system `JavaScriptCore` (`JSContext`), one context per spider instance (`siteKey`), managed by `JSSpiderRuntime`.
2. The HTML selectors (`pdfh` / `pdfa` / `pd`) are implemented in Swift on a small, forgiving HTML parser (`CatVodHTML` + `HTMLParser` in `MouseSpiderJS`) rather than loading Cheerio (356 KB) at every spider start. This mirrors CatTV's own `HtmlParser.kt` contract (including `&&` attribute extraction, `:eq` index, `--` exclusion extension points to add later, and URL joining).
3. The host surface for M4 is: `req` / `_http` (GET, POST JSON via `data`, headers, params, timeout), `pdfh`, `pdfa`, `pd`, `joinUrl`, `local` (`get`/`set`/`delete`, backed by an injected store), `btoa`/`atob`, `console`. Cookies, sessions (`_session*`), `htmlQuery`, `getProxy`, and user-script (`cat.js` GM) support remain for M4.
4. Default HTTP uses a synchronous `URLSession` bridge on the calling thread; production code should run spiders on a dedicated worker queue and supply an `HTTPHandler` backed by the shared networking client.

## Consequences

- Cold start and selector work are sub-100 ms for typical spider calls on CI hardware; real-network spiders are bound by HTTP latency, which we manage with timeouts and the concurrency layer.
- Because we run our own parser rather than Cheerio, complex Cheerio pseudo-selectors (`:contains(...)`, complex `:not`) are not supported yet; adding them (or an optional Cheerio fallback for scripts that `import 'cheerio.min.js'`) is scheduled for M4. ES module `import` in JS spiders also needs a module loader (`JSContext.evaluateModule` is not available on iOS; we will use a small bundler/transform like CatTV's `evaluateModule` path or a JS-level ESM loader in M4).
- CryptoJS works out of the box as a script, so spiders that `import 'crypto-js.js'` can be served with a tiny CommonJS/UMD shim (`module.exports = CryptoJS`) in M4.

## Alternatives considered

- Loading `cat.js` / Cheerio on every context: heavier cold start (Cheerio is 356 KB) and pulls in a UMD bundle that assumes DOM globals we do not have.
- WKWebView JS evaluation for spiders: requires the main thread and WebKit content process; JavaScriptCore runs on a background queue, is cancellable, and avoids spinning a web view per spider.
