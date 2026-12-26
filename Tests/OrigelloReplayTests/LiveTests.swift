import Foundation
@_spi(OrigelloReplay) import Origello
@testable import OrigelloReplay
import Sentry
import XCTest

/// Sentry's own SDK, started as OrigelloReplay starts it, sending through the
/// gate to a fake ingest.
final class LiveTests: XCTestCase {
    /// Ingest: every request that the gate lets through comes here.
    final class Catcher: URLProtocol, @unchecked Sendable {
        struct Caught {
            var url: URL
            var headers: [String: String]
            var body: Data
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var all: [Caught] = []
        nonisolated(unsafe) private static var headers: [String: String] = [:]

        static func reset() {
            lock.lock()
            all = []
            headers = [:]
            lock.unlock()
        }

        /// The headers of ingest's answers from now on.
        static func answer(with headers: [String: String]) {
            lock.lock()
            self.headers = headers
            lock.unlock()
        }

        static var caught: [Caught] {
            lock.lock()
            defer { lock.unlock() }
            return all
        }

        static func session() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Catcher.self]
            return URLSession(configuration: configuration)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Catcher.lock.lock()
            let body = request.httpBody ?? request.httpBodyStream.map(Catcher.read) ?? Data()
            Catcher.all.append(Caught(url: request.url!, headers: request.allHTTPHeaderFields ?? [:], body: body))
            let headers = Catcher.headers
            Catcher.lock.unlock()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static func read(_ stream: InputStream) -> Data {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            return data
        }
    }

    /// An envelope's items: their headers and JSON.
    static func items(_ caught: Catcher.Caught) -> [(header: [String: Any], payload: [String: Any])] {
        var body = caught.body
        if caught.headers["Content-Encoding"] == "gzip" { body = gunzip(body) }
        let lines = body.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Data($0) }
        var items: [(header: [String: Any], payload: [String: Any])] = []
        var at = 1
        while at + 1 < lines.count {
            let header = (try? JSONSerialization.jsonObject(with: lines[at])) as? [String: Any] ?? [:]
            let payload = (try? JSONSerialization.jsonObject(with: lines[at + 1])) as? [String: Any] ?? [:]
            items.append((header, payload))
            at += 2
        }
        return items
    }

    /// A gzip member as Sentry's SDK writes it: a 10-byte header, deflate,
    /// and 8 bytes at the end.
    static func gunzip(_ data: Data) -> Data {
        guard data.count > 18, data[data.startIndex] == 0x1F, data[data.startIndex + 1] == 0x8B else { return data }
        let deflated = data.subdata(in: (data.startIndex + 10)..<(data.endIndex - 8))
        return (try? (deflated as NSData).decompressed(using: .zlib) as Data) ?? Data()
    }

    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("origello-replay-live-\(UUID().uuidString)")
        Catcher.reset()
        Gate.inner = Catcher.session()
    }

    override func tearDown() {
        SentrySDK.close()
        Gate.inner = URLSession(configuration: .ephemeral)
        Gate.isOpen = true
        Gate.recordingsStopped = false
        try? FileManager.default.removeItem(at: folder)
    }

    /// Runs the main queue, where LiveBackend works, until done says so.
    private func wait(_ seconds: Double = 10, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return done()
    }

    private func events() -> [(caught: Catcher.Caught, event: [String: Any])] {
        Catcher.caught.flatMap { caught in
            LiveTests.items(caught).filter { $0.header["type"] as? String == "event" }.map { (caught, $0.payload) }
        }
    }

    func testSentrysSDKSendsToOrigelloWithItsNames() throws {
        let backend = LiveBackend()
        backend.adjust = { options in
            // Not in a test runner.
            options.enableCrashHandler = false
            options.enableAppHangTracking = false
        }
        let setup = try XCTUnwrap(SentrySetup(
            Observed(key: "dk_browser_AbC-d_9", host: "https://in.origello.test"),
            record: false, hide: .marked, cacheDirectory: folder.path
        ))
        backend.start(setup)
        backend.setScope(ScopeValues(sessionID: "s_1", anonymousID: "a_1", userID: "u_42", reason: nil, rule: nil))
        XCTAssertTrue(wait { SentrySDK.isEnabled })
        _ = wait(0.2) { false }

        SentrySDK.capture(message: "checkout failed")
        XCTAssertTrue(wait { !self.events().isEmpty }, "an event arrived")
        let (caught, event) = try XCTUnwrap(events().first)

        XCTAssertEqual(caught.url.absoluteString, "https://in.origello.test/api/v1/api/1/envelope/")
        XCTAssertTrue(caught.headers["X-Sentry-Auth"]?.contains("sentry_key=dk_browser_AbC-d_9") == true, caught.headers["X-Sentry-Auth"] ?? "")
        let tags = try XCTUnwrap(event["tags"] as? [String: String])
        XCTAssertEqual(tags["origello.session_id"], "s_1")
        XCTAssertEqual(tags["origello.anonymous_id"], "a_1")
        XCTAssertNil(tags["origello.replay_reason"])
        XCTAssertNil(tags["origello.user_id"], "only for the check")
        let user = try XCTUnwrap(event["user"] as? [String: Any])
        XCTAssertEqual(user["id"] as? String, "u_42")
        XCTAssertNil(user["ip_address"])
        XCTAssertEqual(event["environment"] as? String, "production")
        XCTAssertEqual(event["release"] as? String, Options().releaseName)
        let sdk = try XCTUnwrap(event["sdk"] as? [String: Any])
        XCTAssertEqual((sdk["settings"] as? [String: Any])?["infer_ip"] as? String, "never")

        // A new person, then a no: nothing more goes out, and the files go.
        backend.setScope(ScopeValues(sessionID: "s_1", anonymousID: "a_2", userID: nil, reason: nil, rule: nil))
        _ = wait(0.2) { false }
        SentrySDK.capture(message: "second")
        XCTAssertTrue(wait { self.events().count == 2 })
        let second = try XCTUnwrap(events().last?.event)
        XCTAssertEqual((second["tags"] as? [String: String])?["origello.anonymous_id"], "a_2")
        XCTAssertNil(second["user"], "not Sentry's installation ID")

        Catcher.reset()
        Gate.isOpen = false
        SentrySDK.capture(message: "after the no")
        _ = wait(1) { false }
        XCTAssertEqual(Catcher.caught.count, 0, "the gate let nothing through")

        backend.close(forget: true)
        XCTAssertTrue(wait { !SentrySDK.isEnabled })
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Sentry's files are deleted")
        XCTAssertFalse(Gate.isOpen)
    }

    /// A backend with Sentry's SDK started, sending to the Catcher.
    private func started() throws -> LiveBackend {
        let backend = LiveBackend()
        backend.adjust = { options in
            options.enableCrashHandler = false
            options.enableAppHangTracking = false
        }
        let setup = try XCTUnwrap(SentrySetup(
            Observed(key: "dk_browser_AbC-d_9", host: "https://in.origello.test"),
            record: false, hide: .marked, cacheDirectory: folder.path
        ))
        backend.start(setup)
        backend.setScope(ScopeValues(sessionID: "s_1", anonymousID: "a_1", userID: nil, reason: nil, rule: nil))
        XCTAssertTrue(wait { SentrySDK.isEnabled })
        _ = wait(0.2) { false }
        return backend
    }

    struct PaymentFailed: Error {
        var code = 7
    }

    func testCaptureErrorSendsTheErrorWithItsFields() throws {
        let backend = try started()
        backend.capture(PaymentFailed(), tags: ["order_id": "o_1", "items": "3"])
        XCTAssertTrue(wait { !self.events().isEmpty })
        let event = try XCTUnwrap(events().first?.event)
        let tags = try XCTUnwrap(event["tags"] as? [String: String])
        XCTAssertEqual(tags["order_id"], "o_1")
        XCTAssertEqual(tags["items"], "3")
        XCTAssertEqual(tags["origello.session_id"], "s_1", "the scope's tags stay")
        let exceptions = try XCTUnwrap((event["exception"] as? [String: Any])?["values"] as? [[String: Any]])
        XCTAssertTrue((exceptions.first?["type"] as? String)?.contains("PaymentFailed") == true, "\(exceptions)")
        let threads = (event["threads"] as? [String: Any])?["values"] as? [[String: Any]] ?? []
        XCTAssertTrue(threads.contains { $0["stacktrace"] != nil }, "the stack where it was caught")
    }

    func testAnAnswerThatStopsReplaysIsNoticed() throws {
        let backend = try started()
        Catcher.answer(with: ["X-Sentry-Rate-Limits": "86400:transaction;span;session:organization:disabled"])
        SentrySDK.capture(message: "first")
        XCTAssertTrue(wait { self.events().count == 1 })
        _ = wait(0.2) { false }
        XCTAssertFalse(backend.recorderStopped, "only other kinds are limited")

        Catcher.answer(with: ["X-Sentry-Rate-Limits": "60:replay:key"])
        SentrySDK.capture(message: "second")
        XCTAssertTrue(wait { backend.recorderStopped })
        backend.forgetStop()
        XCTAssertFalse(backend.recorderStopped)
    }

    func testWhichAnswersStopReplays() {
        func answer(_ status: Int, _ limits: String?) -> HTTPURLResponse {
            HTTPURLResponse(
                url: URL(string: "https://in.origello.test/")!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: limits.map { ["X-Sentry-Rate-Limits": $0] } ?? [:]
            )!
        }
        XCTAssertTrue(Gate.stopsRecordings(answer(200, "60:replay:key")))
        XCTAssertTrue(Gate.stopsRecordings(answer(200, "3600:replay:key")))
        XCTAssertTrue(Gate.stopsRecordings(answer(200, "10:error;replay:key, 5:session:key")))
        XCTAssertTrue(Gate.stopsRecordings(answer(200, "30::organization")), "every kind")
        XCTAssertTrue(Gate.stopsRecordings(answer(429, nil)))
        XCTAssertFalse(Gate.stopsRecordings(answer(200, "86400:transaction;span;profile:organization:disabled")))
        XCTAssertFalse(Gate.stopsRecordings(answer(429, "30:error:key")))
        XCTAssertFalse(Gate.stopsRecordings(answer(200, nil)))
        XCTAssertFalse(Gate.stopsRecordings(answer(200, "nonsense")))
    }
}
