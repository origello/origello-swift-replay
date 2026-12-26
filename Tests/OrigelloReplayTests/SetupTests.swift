import Foundation
@_spi(OrigelloReplay) import Origello
@testable import OrigelloReplay
import Sentry
import XCTest

/// The DSN and the options given to Sentry's SDK (Setup.swift, Sentry.swift).
final class SetupTests: XCTestCase {
    func testTheDSNHoldsTheBrowserKey() throws {
        let dsn = try XCTUnwrap(SentrySetup.dsn(key: "dk_browser_AbC-d_9", host: "https://in.origello.test"))
        XCTAssertEqual(dsn, "https://dk_browser_AbC-d_9@in.origello.test/api/v1/1")

        // Sentry's SDK takes it, and posts where ingest listens.
        let parsed = try SentryDsn(string: dsn)
        XCTAssertEqual(parsed.url.user, "dk_browser_AbC-d_9")
        XCTAssertEqual(parsed.getEnvelopeEndpoint().absoluteString, "https://in.origello.test/api/v1/api/1/envelope/")
    }

    func testTheDSNKeepsAPortAndAPath() throws {
        let local = try XCTUnwrap(SentrySetup.dsn(key: "dk_browser_x", host: "http://127.0.0.1:4244"))
        XCTAssertEqual(try SentryDsn(string: local).getEnvelopeEndpoint().absoluteString, "http://127.0.0.1:4244/api/v1/api/1/envelope/")

        let proxied = try XCTUnwrap(SentrySetup.dsn(key: "dk_browser_x", host: "https://example.com/origello/"))
        XCTAssertEqual(proxied, "https://dk_browser_x@example.com/origello/api/v1/1")
        XCTAssertEqual(try SentryDsn(string: proxied).getEnvelopeEndpoint().absoluteString, "https://example.com/origello/api/v1/api/1/envelope/")
    }

    func testNoDSNWithoutAKeyOrAHost() {
        XCTAssertNil(SentrySetup.dsn(key: "", host: "https://in.origello.test"))
        XCTAssertNil(SentrySetup.dsn(key: "dk_browser_x", host: "in.origello.test"))
        XCTAssertNil(SentrySetup.dsn(key: "dk_browser_x", host: ""))
    }

    private func setup(record: Bool = false, hide: OrigelloReplay.Hide = .marked, debug: Bool = false) throws -> SentrySetup {
        try XCTUnwrap(SentrySetup(
            Observed(key: "dk_browser_x", host: "https://in.origello.test", debug: debug),
            record: record, hide: hide, cacheDirectory: "/tmp/origello-replay-tests/sentry"
        ))
    }

    func testARestartOnlyForWhatSentryReadsAtItsStart() throws {
        let base = try setup()
        XCTAssertFalse(base.needsRestart(for: try setup(record: true)), "recording changes on the way")
        XCTAssertTrue(base.needsRestart(for: try setup(hide: .all)))
        XCTAssertTrue(base.needsRestart(for: try setup(debug: true)))
    }

    func testTheOptions() throws {
        let options = Options()
        try setup().apply(to: options)

        XCTAssertEqual(options.dsn, "https://dk_browser_x@in.origello.test/api/v1/1")
        XCTAssertEqual(options.environment, "production")
        XCTAssertEqual(options.releaseName, Options().releaseName, "Sentry's own: <bundle ID>@<version>+<build>")
        XCTAssertEqual(options.cacheDirectoryPath, "/tmp/origello-replay-tests/sentry")
        XCTAssertEqual(options.shutdownTimeInterval, 0)

        XCTAssertTrue(options.enableCrashHandler)
        XCTAssertTrue(options.enableAutoSessionTracking)
        XCTAssertEqual(options.sessionTrackingIntervalMillis, 1_800_000)
        XCTAssertTrue(options.enableAppHangTracking)
        XCTAssertTrue(options.enableAutoBreadcrumbTracking)

        XCTAssertNil(options.tracesSampleRate)
        XCTAssertNil(options.tracesSampler)
        XCTAssertFalse(options.isTracingEnabled)
        XCTAssertFalse(options.enableAutoPerformanceTracing)
        XCTAssertFalse(options.enableNetworkTracking)
        XCTAssertFalse(options.enableFileIOTracing)
        XCTAssertFalse(options.enableCoreDataTracing)
        XCTAssertEqual(options.tracePropagationTargets.count, 0, "no trace headers on the app's requests")
        XCTAssertFalse(options.enablePropagateTraceparent)

        XCTAssertFalse(options.enableLogs)
        XCTAssertFalse(options.enableCaptureFailedRequests)
        XCTAssertFalse(options.sendDefaultPii)
        XCTAssertEqual(options.maxAttachmentSize, 0)
        XCTAssertFalse(options.sendClientReports)
        XCTAssertNotNil(options.beforeSendLog)
        XCTAssertNotNil(options.beforeSendMetric)
        XCTAssertNotNil(options.beforeBreadcrumb)
        XCTAssertNotNil(options.beforeSend)

        #if os(iOS)
        XCTAssertFalse(options.enableUIViewControllerTracing)
        XCTAssertFalse(options.enableUserInteractionTracing)
        XCTAssertFalse(options.attachScreenshot)
        XCTAssertFalse(options.attachViewHierarchy)
        XCTAssertEqual(options.sessionReplay.sessionSampleRate, 0)
        XCTAssertEqual(options.sessionReplay.onErrorSampleRate, 0)
        XCTAssertFalse(options.sessionReplay.maskAllText)
        XCTAssertFalse(options.sessionReplay.maskAllImages)
        XCTAssertFalse(options.sessionReplay.networkCaptureBodies)
        XCTAssertEqual(options.sessionReplay.networkDetailAllowUrls.count, 0)
        #endif
    }

    #if os(iOS)
    func testRecordingAndHidingAll() throws {
        let marked = Options()
        try setup(record: true).apply(to: marked)
        XCTAssertEqual(marked.sessionReplay.onErrorSampleRate, 1)
        XCTAssertEqual(marked.sessionReplay.sessionSampleRate, 0, "whole visits only as the project says")
        XCTAssertEqual(marked.sessionReplay.unmaskedViewClasses.map { NSStringFromClass($0) }, ["_UICollectionViewListLayoutSectionBackgroundColorDecorationView"], "a List isn't blank")

        let all = Options()
        try setup(record: true, hide: .all).apply(to: all)
        XCTAssertTrue(all.sessionReplay.maskAllText)
        XCTAssertTrue(all.sessionReplay.maskAllImages)
        XCTAssertEqual(all.sessionReplay.unmaskedViewClasses.count, 0)
    }
    #endif

    func testDebugModeIsAnEnvironment() throws {
        let options = Options()
        try setup(debug: true).apply(to: options)
        XCTAssertEqual(options.environment, "debug")
    }

    // MARK: - Steps and events

    func testOrigellosOwnRequestsArentSteps() throws {
        let own = Breadcrumb(level: .info, category: "http")
        own.type = "http"
        own.setData(value: "https://in.origello.test/api/v1/events/batch", key: "url")
        XCTAssertNil(SentrySetup.step(own, origelloHost: "https://in.origello.test"))

        let other = Breadcrumb(level: .info, category: "http")
        other.type = "http"
        other.setData(value: "https://api.example.com/orders", key: "url")
        other.setData(value: "email=jo%40example.com", key: "http.query")
        other.setData(value: "top", key: "http.fragment")
        other.setData(value: 500, key: "status_code")
        let kept = try XCTUnwrap(SentrySetup.step(other, origelloHost: "https://in.origello.test"))
        XCTAssertEqual(kept.data?["url"] as? String, "https://api.example.com/orders")
        XCTAssertNil(kept.data?["http.query"], "no query")
        XCTAssertNil(kept.data?["http.fragment"])
        XCTAssertEqual(kept.data?["status_code"] as? Int, 500)

        let tap = Breadcrumb(level: .info, category: "touch")
        XCTAssertTrue(SentrySetup.step(tap, origelloHost: "https://in.origello.test") === tap)
    }

    func testAnEventKeepsOnlyOrigellosUserID() throws {
        let event = Event(level: .error)
        let user = User(userId: "u_1")
        user.email = "jo@example.com"
        user.ipAddress = "203.0.113.9"
        user.username = "jo"
        event.user = user
        event.tags = ["origello.user_id": "u_1", "origello.session_id": "s_1"]
        event.serverName = "Jo's iPhone"
        let kept = try XCTUnwrap(SentrySetup.event(event))
        XCTAssertEqual(kept.user?.userId, "u_1")
        XCTAssertNil(kept.user?.email)
        XCTAssertNil(kept.user?.ipAddress)
        XCTAssertNil(kept.user?.username)
        XCTAssertNil(kept.serverName)
        XCTAssertEqual(kept.tags, ["origello.session_id": "s_1"])
    }

    func testSentrysInstallationIDIsNoUser() throws {
        let event = Event(level: .error)
        event.user = User(userId: "992DC7D1-E748-4DDA-9C08-B8EE93EBC1FF")
        event.tags = ["origello.session_id": "s_1"]
        XCTAssertNil(try XCTUnwrap(SentrySetup.event(event)).user)
    }
}
