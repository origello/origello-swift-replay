import Foundation
@_spi(OrigelloReplay) import Origello

/// Crashes and recordings of the screen, sent to Origello through Sentry's
/// SDK for Apple platforms. It needs no setup of its own: it takes the key and
/// the address that `Origello.start` was given, and Origello's consent.
///
/// ```swift
/// Origello.start(key: "dk_browser_…")
/// OrigelloReplay.start()           // crashes and frozen screens, from now on
///
/// // after the person said yes to recordings, with a sign while they run:
/// OrigelloReplay.record()
/// ```
///
/// - Nothing is sent while Origello doesn't count: before a yes with
///   `consent: .ask`, after `Origello.consent(false)`, and in cookieless
///   mode. A no also deletes what waits on the phone.
/// - Nothing is recorded before `record()`. After it, the 30 seconds before
///   an error or a crash are sent with it, and whole visits as the project's
///   settings say. The answer is kept until `stopRecording()` or a no.
/// - A recording hides only the views marked with `origelloHide()`, and
///   passwords, which iOS leaves out itself. `record(hide: .all)` hides all
///   text and pictures.
public enum OrigelloReplay {
    /// What a recording hides.
    public enum Hide: String, Codable, Sendable {
        /// The views marked with `origelloHide()`, and passwords.
        case marked
        /// All text and pictures, and the marked views.
        case all
    }

    /// Sends crashes and frozen screens from now on, while Origello counts.
    /// Call it after `Origello.start`, at the launch.
    public static func start() {
        controller.start()
    }

    /// Sends an error that the app caught, with up to 10 fields of its own,
    /// as the browser SDK's `captureError()` does. It goes only after
    /// `start()`, while Origello counts, and after `record()` with the 30
    /// seconds before it.
    ///
    /// ```swift
    /// do {
    ///     try await pay(order)
    /// } catch {
    ///     OrigelloReplay.captureError(error, ["order_id": order.id])
    /// }
    /// ```
    ///
    /// Field values are sent as text. Names that begin with `_` or
    /// `origello.` are Origello's, and left out.
    public static func captureError(_ error: any Error, _ fields: [String: Any] = [:]) {
        controller.captureError(error, tags: ErrorFields.tags(fields))
    }

    /// Records the screen, after the person said yes. Call it only after the
    /// app has asked (Apple's rule 2.5.14), and show a sign while
    /// `isRecording` is true. It starts what `start()` does, too.
    public static func record(hide: Hide = .marked) {
        controller.record(hide: hide)
    }

    /// Stops recording, when the person takes the yes back. Crashes are still
    /// sent.
    public static func stopRecording() {
        controller.stopRecording()
    }

    /// Whether the screen is being recorded, for the app's sign. Recording
    /// waits on Origello's consent, so it may be false after `record()`.
    public static var isRecording: Bool {
        controller.isRecording
    }

    static let controller: Controller = {
        let controller = Controller(
            backend: LiveBackend(),
            file: ChoiceFile(url: Origello.directory?.appendingPathComponent("replay.json")),
            cacheDirectory: SentrySetup.defaultCacheDirectory,
            log: Log(debug: false)
        )
        Origello.observe(controller)
        return controller
    }()

    /// Fields of captureError, as the tags of Sentry's event.
    enum ErrorFields {
        /// The most fields an error keeps, as in the browser.
        static let most = 10

        /// The fields as text, by their names: the first 10 of them, without
        /// nil values and Origello's own names.
        static func tags(_ fields: [String: Any]) -> [String: String] {
            var tags: [String: String] = [:]
            for name in fields.keys.sorted() {
                guard tags.count < most else { break }
                let reserved = name.isEmpty || name.hasPrefix("_") || name.hasPrefix("origello.")
                guard !reserved, let value = fields[name], let text = Origello.fieldText(value) else { continue }
                tags[name] = text
            }
            return tags
        }
    }

    /// While a view marked with `origelloHide(touches: true)` is on the
    /// screen, touches aren't recorded.
    static func holdTouches(_ hold: Bool) {
        controller.holdTouches(hold)
    }
}
