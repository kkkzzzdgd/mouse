import Foundation
import JavaScriptCore

/// Everything the host needs to know about one outgoing request.
public struct JSHTTPRequest: Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval

    public init(
        url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
        timeout: TimeInterval = 10
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

/// A response handed back to JavaScript as `{ code, headers, content }`.
public struct JSHTTPResponse: Sendable {
    public var status: Int
    public var headers: [(name: String, value: String)]
    public var body: Data

    public init(status: Int, headers: [(name: String, value: String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Failures of a JavaScript spider run.
public enum JSSpiderError: Error, Sendable, CustomStringConvertible {
    /// A script could not be evaluated.
    case script(String)
    /// A script threw.
    case exception(String)
    /// A function the caller wanted does not exist on the global object.
    case missingFunction(String)
    /// The HTTP handler failed.
    case http(String)

    public var description: String {
        switch self {
        case .script(let message): "script error: \(message)"
        case .exception(let message): "JavaScript exception: \(message)"
        case .missingFunction(let name): "missing JavaScript function: \(name)"
        case .http(let message): "HTTP error: \(message)"
        }
    }
}

/// Runs JavaScript spiders on JavaScriptCore.
///
/// The host mirrors the functions CatVod-style spiders expect: `req` / `_http`, `pdfh`, `pdfa`,
/// `pd`, `joinUrl`, `local`, `btoa` / `atob` and a console. The HTML helpers run in Swift
/// (``CatVodHTML``) instead of loading Cheerio, which keeps a spider's cold start to one script.
public final class JSSpiderRuntime {
    public typealias HTTPHandler = (JSHTTPRequest) throws -> JSHTTPResponse

    public let siteKey: String
    private let context: JSContext
    private let http: HTTPHandler
    private var storage: [String: String]
    private var pendingException: String?
    public private(set) var logs: [String] = []

    public init(
        siteKey: String = "default", storage: [String: String] = [:],
        http: @escaping HTTPHandler = JSSpiderRuntime.urlSessionHTTP
    ) {
        self.siteKey = siteKey
        self.storage = storage
        self.http = http
        self.context = JSContext()
        context.exceptionHandler = { [weak self] _, exception in
            self?.pendingException = exception?.toString() ?? "unknown JavaScript exception"
        }
        installHostFunctions()
        _ = context.evaluateScript(Self.prelude, withSourceURL: URL(string: "mouse-prelude.js"))
    }

    // MARK: - Running scripts

    /// Evaluates `script` in the runtime's global context.
    @discardableResult
    public func evaluate(_ script: String, source: String = "spider.js") throws -> JSValue {
        pendingException = nil
        let value = context.evaluateScript(script, withSourceURL: URL(string: source))
        if let exception = takeException() { throw JSSpiderError.exception(exception) }
        if let value { return value }
        return JSValue(undefinedIn: context)
    }

    /// Calls a global function with string or value arguments.
    @discardableResult
    public func call(_ function: String, _ arguments: [Any] = []) throws -> JSValue {
        guard let target = context.objectForKeyedSubscript(function), !target.isUndefined else {
            throw JSSpiderError.missingFunction(function)
        }
        pendingException = nil
        let value = target.call(withArguments: arguments)
        if let exception = takeException() { throw JSSpiderError.exception(exception) }
        if let value { return value }
        return JSValue(undefinedIn: context)
    }

    private func takeException() -> String? {
        let exception = pendingException
        pendingException = nil
        return exception
    }

    // MARK: - Host functions

    private func installHostFunctions() {
        let log: @convention(block) (String) -> Void = { [weak self] message in
            self?.logs.append(message)
        }
        let encode: @convention(block) (String) -> String = { text in
            Data(text.utf8).base64EncodedString()
        }
        let decode: @convention(block) (String) -> String = { text in
            guard let data = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        let httpBlock: @convention(block) (String, JSValue) -> JSValue = { [weak self] url, options in
            guard let self else { return JSValue(undefinedIn: nil) }
            return self.handleHTTP(url: url, options: options)
        }
        let pdfh: @convention(block) (String, String) -> String = { html, rule in
            CatVodHTML.parseDomForUrl(html: html, rule: rule, addURL: "")
        }
        let pdfa: @convention(block) (String, String) -> NSArray = { html, rule in
            CatVodHTML.parseDomForArray(html: html, rule: rule) as NSArray
        }
        let pdFunction: @convention(block) (String, String, String?) -> String = { html, rule, addURL in
            CatVodHTML.parseDomForUrl(html: html, rule: rule, addURL: addURL ?? "")
        }
        let join: @convention(block) (String, String) -> String = { parent, child in
            CatVodHTML.joinUrl(parent: parent, child: child)
        }
        let localGet: @convention(block) (String) -> String = { [weak self] key in
            self?.storage[key] ?? ""
        }
        let localSet: @convention(block) (String, String) -> Void = { [weak self] key, value in
            self?.storage[key] = value
        }
        let localDelete: @convention(block) (String) -> Void = { [weak self] key in
            self?.storage.removeValue(forKey: key)
        }

        setFunction("__log", log)
        setFunction("__b64encode", encode)
        setFunction("__b64decode", decode)
        setFunction("_http", httpBlock)
        setFunction("pdfh", pdfh)
        setFunction("pdfa", pdfa)
        setFunction("pd", pdFunction)
        setFunction("joinUrl", join)
        setFunction("__localGet", localGet)
        setFunction("__localSet", localSet)
        setFunction("__localDelete", localDelete)
    }

    /// Exposes a `@convention(block)` closure as a global JavaScript function.
    private func setFunction<T>(_ name: String, _ block: T) {
        context.setObject(unsafeBitCast(block, to: AnyObject.self), forKeyedSubscript: name as NSString)
    }

    // MARK: - HTTP bridge

    private func handleHTTP(url: String, options: JSValue) -> JSValue {
        let request = makeRequest(url: url, options: options)
        let completion = options.isObject ? options.forProperty("complete") : nil
        do {
            let object = responseObject(try http(request))
            if let completion, completion.isObject {
                _ = completion.call(withArguments: [object])
                return JSValue(undefinedIn: context)
            }
            return object
        } catch {
            let object = errorObject(String(describing: error))
            if let completion, completion.isObject {
                _ = completion.call(withArguments: [object])
                return JSValue(undefinedIn: context)
            }
            return object
        }
    }

    private func makeRequest(url: String, options: JSValue) -> JSHTTPRequest {
        var request = JSHTTPRequest(url: url)
        guard options.isObject else { return request }
        if let method = string(options, "method") { request.method = method.uppercased() }
        if let timeout = number(options, "timeout"), timeout > 0 { request.timeout = timeout }
        if let headers = options.forProperty("headers"), headers.isObject, let dictionary = headers.toDictionary() {
            for (name, value) in dictionary where !(value is [Any]) && !(value is [AnyHashable: Any]) {
                request.headers[String(describing: name)] = String(describing: value)
            }
        }
        if let body = string(options, "body") { request.body = Data(body.utf8) }
        if let data = options.forProperty("data"), data.isObject, !data.isNull,
            let text = context.objectForKeyedSubscript("__jsonStringify")?.call(withArguments: [data])?.toString()
        {
            request.body = Data(text.utf8)
            if !request.headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
                request.headers["Content-Type"] = "application/json"
            }
        }
        if request.method == "GET", let params = options.forProperty("params"), params.isObject,
            let url = appendingQuery(to: request.url, params: params)
        {
            request.url = url
        }
        return request
    }

    private func string(_ object: JSValue, _ key: String) -> String? {
        guard let value = object.forProperty(key), value.isString else { return nil }
        return value.toString()
    }

    private func number(_ object: JSValue, _ key: String) -> Double? {
        guard let value = object.forProperty(key), value.isNumber else { return nil }
        return value.toDouble()
    }

    private func appendingQuery(to url: String, params: JSValue) -> String? {
        guard let dictionary = params.toDictionary(), !dictionary.isEmpty,
            var components = URLComponents(string: url)
        else { return nil }
        let items = dictionary.map { key, value in
            URLQueryItem(name: String(describing: key), value: String(describing: value))
        }
        components.queryItems = (components.queryItems ?? []) + items
        return components.url?.absoluteString
    }

    /// A fresh JavaScript object; `fatalError` would mean the context is already gone.
    private func newObject() -> JSValue {
        guard let object = JSValue(newObjectIn: context) else {
            fatalError("cannot create a JavaScript object in the current context")
        }
        return object
    }

    private func responseObject(_ response: JSHTTPResponse) -> JSValue {
        let object = newObject()
        object.setObject(response.status, forKeyedSubscript: "code" as NSString)
        let headers = newObject()
        for header in response.headers {
            headers.setObject(header.value, forKeyedSubscript: header.name as NSString)
        }
        object.setObject(headers, forKeyedSubscript: "headers" as NSString)
        object.setObject(String(decoding: response.body, as: UTF8.self), forKeyedSubscript: "content" as NSString)
        return object
    }

    private func errorObject(_ message: String) -> JSValue {
        let object = newObject()
        object.setObject("", forKeyedSubscript: "code" as NSString)
        object.setObject(newObject(), forKeyedSubscript: "headers" as NSString)
        object.setObject("", forKeyedSubscript: "content" as NSString)
        object.setObject(message, forKeyedSubscript: "error" as NSString)
        return object
    }

    // MARK: - Default HTTP

    /// Synchronous HTTP used when no handler is supplied: a URLSession request awaited on a semaphore.
    public static func urlSessionHTTP(_ request: JSHTTPRequest) throws -> JSHTTPResponse {
        guard let url = URL(string: request.url) else { throw JSSpiderError.http("bad URL: \(request.url)") }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeout
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let box = HTTPResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: urlRequest) { data, response, error in
            let http = response as? HTTPURLResponse
            var headers: [(name: String, value: String)] = []
            if let http {
                for (key, value) in http.allHeaderFields {
                    headers.append((String(describing: key), String(describing: value)))
                }
            }
            box.complete(
                status: http?.statusCode ?? 0, headers: headers, body: data ?? Data(),
                error: error?.localizedDescription)
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        if let message = box.errorMessage { throw JSSpiderError.http(message) }
        return JSHTTPResponse(status: box.status, headers: box.headers, body: box.body)
    }
}

/// Carries the URLSession callback result back to the waiting JS thread.
private final class HTTPResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatus = 0
    private var storedHeaders: [(name: String, value: String)] = []
    private var storedBody = Data()
    private var storedError: String?

    func complete(status: Int, headers: [(name: String, value: String)], body: Data, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        storedStatus = status
        storedHeaders = headers
        storedBody = body
        storedError = error
    }

    var status: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedStatus
    }
    var headers: [(name: String, value: String)] {
        lock.lock()
        defer { lock.unlock() }
        return storedHeaders
    }
    var body: Data {
        lock.lock()
        defer { lock.unlock() }
        return storedBody
    }
    var errorMessage: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }
}

extension JSSpiderRuntime {
    /// The glue that turns the host functions into the globals CatVod-style scripts use.
    private static let prelude = """
        (function (g) {
          var hostLog = g.__log;
          function stringify(value) {
            if (typeof value === 'string') return value;
            if (value instanceof Error) return String(value.stack || value.message || value);
            try { return JSON.stringify(value); } catch (e) { return String(value); }
          }
          var consoleLog = function () {
            hostLog(Array.prototype.map.call(arguments, stringify).join(' '));
          };
          g.console = { log: consoleLog, info: consoleLog, warn: consoleLog, error: consoleLog, debug: consoleLog };
          g.print = consoleLog;
          g.global = g;
          g.window = g;
          g.self = g;
          g.__jsonStringify = function (value) { try { return JSON.stringify(value); } catch (e) { return String(value); } };
          g.btoa = function (text) { return __b64encode(String(text)); };
          g.atob = function (text) { return __b64decode(String(text)); };
          g.setTimeout = function (fn) { if (typeof fn === 'function') fn(); return 0; };
          g.clearTimeout = function () {};
          g.setInterval = function () { return 0; };
          g.clearInterval = function () {};
          g.local = {
            get: function (key, fallback) {
              var value = __localGet(String(key));
              if (value === '') return fallback === undefined ? '' : fallback;
              return value;
            },
            set: function (key, value) { __localSet(String(key), String(value)); },
            'delete': function (key) { __localDelete(String(key)); }
          };
          g.req = function (url, options) { return _http(String(url), options === undefined ? {} : options); };
        })(this);
        """
}
