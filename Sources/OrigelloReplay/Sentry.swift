import Foundation
#if canImport(UIKit)
import UIKit
#endif
@_spi(OrigelloReplay) import Origello
import Sentry

extension SentrySetup {
    /// Sentry's options: crashes, frozen apps, sessions and, after record(),
    /// recordings, sent to Origello. Everything else is off: tracing,
    /// profiling, logs, metrics, attachments, screenshots, the view tree,
    /// requests' bodies and headers, and the IP address.
    func apply(to options: Options) {
        options.dsn = dsn
        options.environment = environment
        // releaseName stays Sentry's: <bundle ID>@<version>+<build>.
        options.debug = false
        options.cacheDirectoryPath = cacheDirectory
        // close() waits for nothing on the main thread: what is left waits in
        // the files for the next start, or is deleted after a no.
        options.shutdownTimeInterval = 0

        // Sessions, for crash-free users, last as long as Origello's.
        options.enableAutoSessionTracking = true
        options.sessionTrackingIntervalMillis = SentrySetup.sessionInterval

        // No tracing, so no spans, and no trace headers on the app's requests.
        options.tracesSampleRate = nil
        options.tracesSampler = nil
        options.enableAutoPerformanceTracing = false
        options.enableNetworkTracking = false
        options.enableFileIOTracing = false
        options.enableDataSwizzling = false
        options.enableCoreDataTracing = false
        options.enableTimeToFullDisplayTracing = false
        options.tracePropagationTargets = []
        options.enablePropagateTraceparent = false
        options.enableGraphQLOperationTracking = false

        // Only crashes and errors: no logs, metrics or failed requests.
        options.enableLogs = false
        options.beforeSendLog = { _ in nil }
        options.beforeSendMetric = { _ in nil }
        options.enableCaptureFailedRequests = false
        options.enableSpotlight = false

        // No IP address, no attachments.
        options.sendDefaultPii = false
        options.maxAttachmentSize = 0
        options.sendClientReports = false

        let host = origelloHost
        options.beforeBreadcrumb = { SentrySetup.step($0, origelloHost: host) }
        options.beforeSend = { SentrySetup.event($0) }

        #if os(iOS)
        options.enableUIViewControllerTracing = false
        options.enableUserInteractionTracing = false
        options.enablePreWarmedAppStartTracing = false
        options.attachScreenshot = false
        options.attachViewHierarchy = false

        let replay = options.sessionReplay
        // Never a whole visit by chance: Controller begins those, as the
        // project's settings say.
        replay.sessionSampleRate = 0
        // The 30 seconds before an error, only after record().
        replay.onErrorSampleRate = record ? 1 : 0
        replay.maskAllText = hide == .all
        replay.maskAllImages = hide == .all
        replay.unmaskedViewClasses = hide == .marked ? SentrySetup.listBackground : []
        replay.networkDetailAllowUrls = []
        replay.networkCaptureBodies = false
        #endif
    }

    /// A step before a crash, or in a recording. Origello's own requests stay
    /// out, and an address keeps no query or fragment.
    static func step(_ crumb: Breadcrumb, origelloHost: String) -> Breadcrumb? {
        guard crumb.type == "http" || crumb.category == "http" else { return crumb }
        if let url = crumb.data?["url"] as? String, url.hasPrefix(origelloHost + "/api/") {
            return nil
        }
        crumb.setData(value: nil, key: "http.query")
        crumb.setData(value: nil, key: "http.fragment")
        return crumb
    }

    /// An error, a crash or a recording keeps Origello's user ID, and
    /// nothing else of the user: not Sentry's installation ID, which it names
    /// when there is no user.
    static func event(_ event: Event) -> Event? {
        let named = event.tags?[ScopeValues.userTag]
        event.tags?[ScopeValues.userTag] = nil
        if let id = event.user?.userId, id == named {
            event.user = User(userId: id)
        } else {
            event.user = nil
        }
        event.serverName = nil
        event.request = nil
        return event
    }

    #if os(iOS)
    /// The view that SwiftUI's List draws its background with. Sentry's SDK
    /// always covers it, so with nothing else hidden, a List would be blank
    /// in the recording (docs/41, "What was tried"). It isn't Apple's public
    /// API, so its name is spelled in base64, as Sentry's SDK does with such
    /// names, and nothing breaks when a version of iOS doesn't have it.
    static var listBackground: [AnyClass] {
        let encoded = "X1VJQ29sbGVjdGlvblZpZXdMaXN0TGF5b3V0U2VjdGlvbkJhY2tncm91bmRDb2xvckRlY29yYXRpb25WaWV3"
        guard let data = Data(base64Encoded: encoded), let name = String(data: data, encoding: .utf8),
            let found = NSClassFromString(name)
        else { return [] }
        return [found]
    }
    #endif
}

/// What Sentry's SDK sends goes through the gate: it lets requests through
/// while Origello counts, and none after a no, not even what waits in
/// Sentry's files (those are deleted).
final class Gate: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var opened = true
    nonisolated(unsafe) private static var stopped = false
    nonisolated(unsafe) private static var through: URLSession = URLSession(configuration: .ephemeral)

    static var isOpen: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return opened
        }
        set {
            lock.lock()
            opened = newValue
            lock.unlock()
        }
    }

    /// Whether an answer told Sentry's SDK to stop its recordings, since
    /// this was last set to false.
    static var recordingsStopped: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }
        set {
            lock.lock()
            stopped = newValue
            lock.unlock()
        }
    }

    /// Whether an answer stops Sentry's recordings, as Sentry's SDK reads it:
    /// X-Sentry-Rate-Limits with replays or every category
    /// (`60:replay:key`, `30::organization`), or a 429 without that header.
    static func stopsRecordings(_ response: HTTPURLResponse) -> Bool {
        guard let limits = response.value(forHTTPHeaderField: "X-Sentry-Rate-Limits") else {
            return response.statusCode == 429
        }
        for limit in limits.split(separator: ",") {
            let parts = limit.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 2, let seconds = Double(parts[0].trimmingCharacters(in: .whitespaces)), seconds > 0 else {
                continue
            }
            let categories = parts[1].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            if categories.isEmpty || categories.contains("replay") { return true }
        }
        return false
    }

    /// Where requests go when the gate is open. Tests replace it.
    static var inner: URLSession {
        get {
            lock.lock()
            defer { lock.unlock() }
            return through
        }
        set {
            lock.lock()
            through = newValue
            lock.unlock()
        }
    }

    /// The session that Sentry's SDK sends with.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Gate.self]
        return URLSession(configuration: configuration)
    }()

    private var forwarded: URLSessionDataTask?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard Gate.isOpen else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        var forwarded = request
        if forwarded.httpBody == nil, let stream = forwarded.httpBodyStream {
            forwarded.httpBodyStream = nil
            forwarded.httpBody = Gate.read(stream)
        }
        let task = Gate.inner.dataTask(with: forwarded) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            if let response {
                if let http = response as? HTTPURLResponse, Gate.stopsRecordings(http) {
                    Gate.recordingsStopped = true
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        self.forwarded = task
        task.resume()
    }

    override func stopLoading() {
        forwarded?.cancel()
    }

    private static func read(_ stream: InputStream) -> Data {
        var data = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Sentry's SDK, on the main thread, in the order the controller asks.
final class LiveBackend: Backend, @unchecked Sendable {
    /// The options Sentry's SDK runs with: its recorder reads
    /// onErrorSampleRate from them when an error comes and when a session
    /// starts, so record() and stopRecording() change it there. Main thread.
    private var options: Options?
    /// Changes the options before Sentry's SDK starts. For tests, which turn
    /// off its crash handler.
    var adjust: (@Sendable (Options) -> Void)?

    private func main(_ work: @escaping @Sendable () -> Void) {
        DispatchQueue.main.async(execute: work)
    }

    func start(_ setup: SentrySetup) {
        main {
            Gate.isOpen = true
            let options = Options()
            setup.apply(to: options)
            options.urlSession = Gate.session
            self.adjust?(options)
            self.options = options
            SentrySDK.start(options: options)
        }
    }

    func close(forget: Bool) {
        main {
            let folder = self.options?.cacheDirectoryPath
            if forget { Gate.isOpen = false }
            SentrySDK.close()
            self.options = nil
            if forget, let folder { LiveBackend.delete(folder) }
        }
    }

    func forget(_ cacheDirectory: String) {
        main { LiveBackend.delete(cacheDirectory) }
    }

    /// Deletes Sentry's files now, and again once what it was doing ended.
    private static func delete(_ folder: String) {
        try? FileManager.default.removeItem(atPath: folder)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            guard !Gate.isOpen else { return }
            try? FileManager.default.removeItem(atPath: folder)
        }
    }

    func setScope(_ values: ScopeValues) {
        main {
            SentrySDK.configureScope { scope in
                for (key, value) in values.tags {
                    if let value {
                        scope.setTag(value: value, key: key)
                    } else {
                        scope.removeTag(key: key)
                    }
                }
                scope.setUser(values.userID.map { User(userId: $0) })
            }
        }
    }

    func setScreen(_ name: String) {
        #if os(iOS)
        main { SentrySDK.internal.screen.setCurrent(name) }
        #endif
    }

    func setRecording(_ on: Bool) {
        #if os(iOS)
        main { self.options?.sessionReplay.onErrorSampleRate = on ? 1 : 0 }
        #endif
    }

    func startBuffering() {
        #if os(iOS)
        main { SentrySDK.replay.startBuffering() }
        #endif
    }

    func flush() {
        #if os(iOS)
        main { SentrySDK.replay.flush() }
        #endif
    }

    func stopReplay() {
        #if os(iOS)
        main { SentrySDK.replay.stop() }
        #endif
    }

    func pauseTouches() {
        #if os(iOS)
        main { SentrySDK.replay.pauseTouchTracking() }
        #endif
    }

    func resumeTouches() {
        #if os(iOS)
        main { SentrySDK.replay.resumeTouchTracking() }
        #endif
    }

    var recorderStopped: Bool { Gate.recordingsStopped }

    func forgetStop() {
        Gate.recordingsStopped = false
    }

    func capture(_ error: any Error, tags: [String: String]) {
        SentrySDK.capture(error: error) { scope in
            for (key, value) in tags { scope.setTag(value: value, key: key) }
        }
    }
}
