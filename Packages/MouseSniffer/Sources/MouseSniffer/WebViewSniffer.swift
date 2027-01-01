import Foundation
import WebKit

/// Opens a URL in an offscreen (or visible) `WKWebView` and waits for the first media address.
///
/// Runs on the main thread because `WKWebView` is main-actor bound. A fresh `WKWebsiteDataStore`
/// can be supplied per page or shared so a login in one page carries into the next.
@MainActor
public final class WebViewSniffer: NSObject {
    public let matcher: any SniffMatcher
    public private(set) var candidates: [SniffedMedia] = []
    public private(set) var webView: WKWebView?

    private let scriptMessageHandlerName = SniffInjection.scriptMessageName
    private var continuations: [CheckedContinuation<SniffedMedia?, Never>] = []
    private var timeoutTask: Task<Void, Never>?

    public init(matcher: any SniffMatcher = VideoSniffMatcher()) {
        self.matcher = matcher
        super.init()
    }

    /// Sniffs `url` for at most `timeout` seconds; returns the first match or `nil`.
    ///
    /// `customUserScript` overrides the default JS hooks (useful when a site needs its own rule).
    public func sniff(
        url: URL,
        timeout: TimeInterval = 5,
        headers: [String: String] = [:],
        userAgent: String? = nil,
        dataStore: WKWebsiteDataStore? = nil,
        customUserScript: String? = nil
    ) async -> SniffedMedia? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? WKWebsiteDataStore.nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: customUserScript ?? SniffInjection.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        configuration.userContentController.add(self, name: scriptMessageHandlerName)

        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let view = WKWebView(frame: frame, configuration: configuration)
        if let userAgent {
            view.customUserAgent = userAgent
        }
        self.webView = view

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SniffedMedia?, Never>) in
                continuations.append(continuation)
                let task = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    self?.finish(with: nil)
                }
                timeoutTask = task
                var request = URLRequest(url: url)
                request.allHTTPHeaderFields = headers
                view.load(request)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(with: nil) }
        }
    }

    /// Stops sniffing and releases the web view and its script handler.
    public func stop() {
        finish(with: nil)
    }

    private func finish(with value: SniffedMedia?) {
        guard !continuations.isEmpty else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: scriptMessageHandlerName)
        let pending = continuations
        continuations = []
        if let value { candidates.append(value) }
        for continuation in pending { continuation.resume(returning: value) }
    }
}

extension WebViewSniffer: WKScriptMessageHandler {
    nonisolated public func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.name == SniffInjection.scriptMessageName, let body = message.body as? [String: Any] else {
            return
        }
        Task { @MainActor in
            guard let candidate = SniffedMedia(message: body) else { return }
            self.candidates.append(candidate)
            if self.matcher.matches(candidate) {
                self.finish(with: candidate)
            }
        }
    }
}
