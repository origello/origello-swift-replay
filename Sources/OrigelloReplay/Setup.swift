import Foundation
@_spi(OrigelloReplay) import Origello

/// How Sentry's SDK is set up, decided from Origello's state and the person's
/// choice. A plain value, so that tests can read it, and the controller can
/// tell whether a change needs Sentry's SDK started again (`apply(to:)`, in
/// Sentry.swift, sets Sentry's options from it).
struct SentrySetup: Equatable, Sendable {
    /// https://<key>@<host>/api/v1/1: Sentry's SDK posts to
    /// <host>/api/v1/api/1/envelope/, which ingest takes with the browser key
    /// (docs/33, "Errors from servers"). The number means nothing.
    var dsn: String
    /// "debug" in Origello's debug mode, as its events are; else
    /// "production", Sentry's own default.
    var environment: String
    /// Origello's address, whose requests stay out of the steps.
    var origelloHost: String
    /// Whether the person said yes to recordings: the 30 seconds before an
    /// error are kept on the phone, and sent with it.
    var record: Bool
    var hide: OrigelloReplay.Hide
    /// Sentry's files: envelopes waiting to be sent, crash reports, sessions
    /// and recordings. A folder of our own, so that a no deletes them.
    var cacheDirectory: String

    /// Sentry's sessions end after 30 minutes in the background, as
    /// Origello's do, and its recordings with them (docs/41, "Several
    /// recordings in one visit").
    static let sessionInterval: UInt = 30 * 60 * 1000

    init?(_ state: Observed, record: Bool, hide: OrigelloReplay.Hide, cacheDirectory: String) {
        guard let dsn = SentrySetup.dsn(key: state.key, host: state.host) else { return nil }
        self.dsn = dsn
        environment = state.debug ? "debug" : "production"
        origelloHost = state.host
        self.record = record
        self.hide = hide
        self.cacheDirectory = cacheDirectory
    }

    /// Whether going from self to setup needs Sentry's SDK started again:
    /// it reads these only when it starts. Whether it records doesn't.
    func needsRestart(for setup: SentrySetup) -> Bool {
        var same = setup
        same.record = record
        return same != self
    }

    /// The DSN for Origello's key and address. A path of the address, for a
    /// proxy, stays in front.
    static func dsn(key: String, host: String) -> String? {
        guard !key.isEmpty, var components = URLComponents(string: host), components.host?.isEmpty == false else { return nil }
        components.user = key
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path + "/api/v1/1"
        components.query = nil
        components.fragment = nil
        return components.string
    }

    /// Caches/com.origello.sdk/sentry, in the app's own container.
    static var defaultCacheDirectory: String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("com.origello.sdk", isDirectory: true)
            .appendingPathComponent("sentry", isDirectory: true).path
    }
}
