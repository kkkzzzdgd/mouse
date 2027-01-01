import Foundation
@testable import MouseSpiderJVM
import Testing

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func findResources() -> (runtime: URL, jar: URL)? {
    let bundle = Bundle.module.bundleURL
    let candidateRuntime = bundle.appendingPathComponent("runtime", isDirectory: true)
    let candidateJar = bundle.appendingPathComponent("Fixtures/SpiderProbe.jar")
    if FileManager.default.fileExists(atPath: candidateRuntime.path)
        && FileManager.default.fileExists(atPath: candidateJar.path)
    {
        return (candidateRuntime, candidateJar)
    }
    // Flattened Bundle.module resource layout: SpiderProbe.jar sits at the top level.
    let flatJar = bundle.appendingPathComponent("SpiderProbe.jar")
    if FileManager.default.fileExists(atPath: candidateRuntime.path)
        && FileManager.default.fileExists(atPath: flatJar.path)
    {
        return (candidateRuntime, flatJar)
    }
    return nil
}

private func rssMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<natural_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / (1024 * 1024)
}

/// Minimal HTTP server on a background thread for the JVM's `HttpURLConnection`.
private final class LoopbackHTTPServer: @unchecked Sendable {
    private let socketFD: Int32
    private(set) var port: UInt16 = 0
    private var running = true

    init() throws {
        socketFD = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(socketFD, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(socketFD, 16) == 0 else {
            close(socketFD)
            throw NSError(domain: "LoopbackServer", code: 1)
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in getsockname(socketFD, generic, &len) }
        }
        port = UInt16(bigEndian: actual.sin_port)
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    deinit {
        running = false
        close(socketFD)
    }

    private func acceptLoop() {
        while running {
            let client = accept(socketFD, nil, nil)
            if client < 0 { break }
            var buffer = [UInt8](repeating: 0, count: 2048)
            _ = read(client, &buffer, buffer.count)
            let body = "#EXTM3U\n#EXTINF:4,\nseg0.ts\n"
            let response =
                "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            _ = response.withCString { write(client, $0, strlen($0)) }
            close(client)
        }
    }
}

@Suite("JVM spider spike S1")
struct JVMSpikeTests {
    @Test("JAR spider end-to-end: cold start, category, memory delta, HTTP from Java, 200 calls no crash")
    func runProbe() throws {
        guard let resources = findResources() else {
            Issue.record("runtime or SpiderProbe.jar not found in test bundle: \(Bundle.module.bundlePath)")
            return
        }
        let server = try LoopbackHTTPServer()

        let beforeRSS = rssMB()
        let clock = ContinuousClock()
        let start = clock.now
        try JvmRuntime.start(runtimeDirectory: resources.runtime, classPath: resources.jar)
        let initElapsed = clock.now - start

        let ext = "{\"host\":\"http://127.0.0.1:\(server.port)\"}"
        let initResult = try JvmRuntime.callString(
            "SpiderProbe", "init", signature: "(Ljava/lang/String;)Ljava/lang/String;", arg0: ext)
        let home = try JvmRuntime.callString("SpiderProbe", "homeContent", signature: "()Ljava/lang/String;")

        // Category latency
        let catStart = clock.now
        let category = try JvmRuntime.callString(
            "SpiderProbe", "categoryContent", signature: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;",
            arg0: "1", arg1: "1")
        let catElapsed = clock.now - catStart

        let detail = try JvmRuntime.callString(
            "SpiderProbe", "detailContent", signature: "(Ljava/lang/String;)Ljava/lang/String;", arg0: "1-1")
        let search = try JvmRuntime.callString(
            "SpiderProbe", "searchContent", signature: "(Ljava/lang/String;)Ljava/lang/String;", arg0: "星战")

        // Player via HTTP from Java
        let player = try JvmRuntime.callString(
            "SpiderProbe", "playerContent", signature: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;",
            arg0: "line1", arg1: "1")

        // 200 consecutive calls
        var failures = 0
        for _ in 0..<200 {
            do {
                _ = try JvmRuntime.callString(
                    "SpiderProbe", "categoryContent",
                    signature: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", arg0: "1", arg1: "2")
            } catch {
                failures += 1
            }
        }
        let afterRSS = rssMB()
        let throughput = JvmRuntime.callLong("SpiderProbe", "sha256ThroughputBytesPerSecond")

        func secs(_ d: Duration) -> String {
            String(format: "%.3f", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
        }

        let report = """
            S1-JVM-REPORT coldStartSec=\(secs(initElapsed)) categorySec=\(secs(catElapsed)) rssBeforeMB=\(String(format: "%.1f", beforeRSS)) rssAfterMB=\(String(format: "%.1f", afterRSS)) rssDeltaMB=\(String(format: "%.1f", afterRSS - beforeRSS)) failuresIn200=\(failures) sha256MBps=\(throughput / 1_048_576)
            S1-JVM-INIT \(initResult)
            S1-JVM-HOME \(home)
            S1-JVM-CATEGORY \(category)
            S1-JVM-DETAIL \(detail)
            S1-JVM-SEARCH \(search)
            S1-JVM-PLAYER \(player)
            """
        FileHandle.standardError.write(Data((report + "\n").utf8))

        #expect(initResult.hasPrefix("ok:"))
        #expect(home.contains("type_id"))
        #expect(category.contains("vod_id"))
        #expect(detail.contains("详情") || detail.contains("vod_id"))
        #expect(search.contains("vod_id"))
        #expect(
            player.contains("\"code\":200") && player.contains("\"hasExtm3u\":true"),
            "JVM HTTP loopback must succeed: \(player)")
        #expect(failures == 0)
        #expect(afterRSS - beforeRSS <= 150)
    }
}
