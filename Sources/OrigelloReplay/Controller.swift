import Foundation
@_spi(OrigelloReplay) import Origello

/// What the controller asks of Sentry's SDK, in order. Sentry.swift does it
/// with SentrySDK, on the main thread; tests with a fake.
protocol Backend: AnyObject, Sendable {
    /// Starts Sentry's SDK: crashes, sessions, and with `setup.record` the
    /// 30 seconds before an error.
    func start(_ setup: SentrySetup)
    /// Stops it. With forget, nothing more is sent, not even what waits, and
    /// its files are deleted.
    func close(forget: Bool)
    /// Deletes Sentry's files, while it doesn't run.
    func forget(_ cacheDirectory: String)
    func setScope(_ scope: ScopeValues)
    /// Names the screen in Sentry's events and recordings, as Origello does.
    func setScreen(_ name: String)
    /// Whether an error sends the 30 seconds before it, now and in Sentry's
    /// next sessions.
    func setRecording(_ on: Bool)
    /// Keeps the last 30 seconds on the phone, for an error.
    func startBuffering()
    /// Sends what is kept and records the rest of the visit.
    func flush()
    func stopReplay()
    func pauseTouches()
    func resumeTouches()
    /// Whether ingest told Sentry's recorder to stop, with a rate limit for
    /// replays, since forgetStop(). Sentry's SDK then records nothing until
    /// its next session, and the controller doesn't start it again before
    /// Origello's next session.
    var recorderStopped: Bool { get }
    func forgetStop()
    /// Sends an error that the app caught. On the caller's thread, so that
    /// the stack is the caller's.
    func capture(_ error: any Error, tags: [String: String])
}

/// What Sentry's scope says of Origello: the session and the person on every
/// crash and recording, and why a recording began.
struct ScopeValues: Equatable, Sendable {
    var sessionID: String?
    var anonymousID: String?
    var userID: String?
    /// error, page, event or sample, as a browser's recording says (docs/33).
    var reason: String?
    var rule: String?

    static let sessionTag = "origello.session_id"
    static let anonymousTag = "origello.anonymous_id"
    static let reasonTag = "origello.replay_reason"
    static let ruleTag = "origello.replay_rule"
    /// Origello's user ID, beside Sentry's user, so that an event keeps a
    /// user only when it is Origello's: without one, Sentry's SDK names its
    /// own random installation ID. SentrySetup.event removes this tag.
    static let userTag = "origello.user_id"

    /// The tags, nil for one to remove.
    var tags: [String: String?] {
        [
            ScopeValues.sessionTag: sessionID, ScopeValues.anonymousTag: anonymousID,
            ScopeValues.reasonTag: reason, ScopeValues.ruleTag: rule, ScopeValues.userTag: userID,
        ]
    }
}

/// The person's answer to recordings, kept as Origello keeps its consent:
/// replay.json beside Origello's files.
struct Choice: Codable, Equatable, Sendable {
    var record = false
    var hide: OrigelloReplay.Hide = .marked
}

struct ChoiceFile: Sendable {
    var url: URL?

    func load() -> Choice? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Choice.self, from: data)
    }

    func save(_ choice: Choice) {
        guard let url else { return }
        guard choice.record else {
            delete()
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(choice).write(to: url, options: .atomic)
    }

    func delete() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// OrigelloReplay's work, in order on one queue: it follows Origello (an
/// OrigelloObserver), starts and stops Sentry's SDK, keeps its scope current,
/// and decides what is recorded.
///
/// - Nothing runs while Origello doesn't count, or in cookieless mode. When
///   consent is taken back, nothing more is sent and Sentry's files go.
/// - Nothing is recorded before `record()`. After it, the 30 seconds before
///   an error are kept on the phone and sent with it, and whole visits are
///   recorded as the project's settings say: ingest names them when asked
///   (Rules.swift), as for the browser's recorder.
final class Controller: OrigelloObserver, @unchecked Sendable {
    /// How long ingest's rules hold, as in the browser.
    static let rulesFor: Double = 10 * 60
    /// A visit shorter than this makes no recording of its screen.
    static let visitAge: Double = 5

    let queue = DispatchQueue(label: "com.origello.replay")
    private let backend: Backend
    private let asker: RulesAsking
    private let scheduler: Scheduler
    private let now: @Sendable () -> Date
    private let file: ChoiceFile
    private let cacheDirectory: String
    /// Notes show in Origello's debug mode, as its own do.
    private var log: Log

    // Everything below belongs to the queue.

    private var started = false
    private var origello: Observed?
    private var choice: Choice
    private var saved: Choice?
    private var running: SentrySetup? {
        didSet {
            liveLock.lock()
            live = running != nil
            liveLock.unlock()
        }
    }
    /// Whether Sentry's SDK runs, for captureError on the caller's thread.
    private let liveLock = NSLock()
    private var live = false
    private var warned = false
    private var scope = ScopeValues()
    private var applied: ScopeValues?
    private var screen: String?
    private var touchHolds = 0
    /// Recording: the 30 seconds before an error are kept.
    private var armed = false
    /// A whole visit is recorded.
    private var whole = false
    /// The Origello session and person that the recording belongs to.
    private var session: String?
    private var person: String?
    private var sessionSince: Date?
    private var rules: [Rule]?
    private var rulesAt: Date?
    private var asking = false
    /// When ingest said that the project records nothing now.
    private var refusedAt: Date?
    /// Screens and events of the visit, while the rules are on their way.
    private var seen: [Seen] = []
    private var pending: Pending?

    private enum Seen {
        case screen(String)
        case event(String)
    }

    /// A recording that begins once the visit is 5 seconds old.
    private struct Pending {
        var reason: String
        var rule: String
        var session: String?
        var timer: Cancellable
    }

    init(
        backend: Backend, asker: RulesAsking = RulesClient(), scheduler: Scheduler = DispatchScheduler(),
        now: @escaping @Sendable () -> Date = { Date() }, file: ChoiceFile, cacheDirectory: String, log: Log
    ) {
        self.backend = backend
        self.asker = asker
        self.scheduler = scheduler
        self.now = now
        self.file = file
        self.cacheDirectory = cacheDirectory
        self.log = log
        let kept = file.load()
        choice = kept ?? Choice()
        saved = kept
    }

    // MARK: - Calls, from any thread

    func start() {
        queue.async {
            self.started = true
            self.reconcile()
        }
    }

    func record(hide: OrigelloReplay.Hide) {
        queue.async {
            self.started = true
            self.choice = Choice(record: true, hide: hide)
            self.refusedAt = nil
            self.reconcile()
        }
    }

    func stopRecording() {
        queue.async {
            self.choice.record = false
            self.reconcile()
        }
    }

    var isRecording: Bool {
        queue.sync { running != nil && armed }
    }

    /// Sends an error that the app caught, while Sentry's SDK runs.
    func captureError(_ error: any Error, tags: [String: String]) {
        liveLock.lock()
        let live = self.live
        liveLock.unlock()
        guard live else {
            queue.async { self.log.note("OrigelloReplay: captureError() before start(), or while Origello doesn't count: not sent") }
            return
        }
        backend.capture(error, tags: tags)
    }

    /// A view that stops touches while it is on the screen, such as a PIN pad.
    func holdTouches(_ hold: Bool) {
        queue.async {
            let before = self.touchHolds
            self.touchHolds = max(0, before + (hold ? 1 : -1))
            guard self.running != nil else { return }
            if before == 0 && self.touchHolds > 0 { self.backend.pauseTouches() }
            if before > 0 && self.touchHolds == 0 { self.backend.resumeTouches() }
        }
    }

    /// Waits until the queue has done what was asked so far. For tests.
    func sync() {
        queue.sync {}
    }

    // MARK: - From Origello

    func origelloChanged(_ state: Observed) {
        queue.async {
            let before = self.origello
            self.origello = state
            self.log.debug = state.debug
            // A no, or no yes yet: the answer to recordings goes too.
            if !state.counting && (before == nil || before?.counting == true) {
                self.choice = Choice()
                self.saved = nil
                self.file.delete()
            }
            self.reconcile()
        }
    }

    func origelloScreen(_ name: String) {
        queue.async {
            self.screen = name
            if self.running != nil { self.backend.setScreen(name) }
            self.saw(.screen(name))
        }
    }

    func origelloTracked(_ event: String) {
        queue.async { self.saw(.event(event)) }
    }

    // MARK: - Running

    /// Brings Sentry's SDK where Origello's state and the person's choice say.
    private func reconcile() {
        guard started, let state = origello else { return }
        guard state.counting, !state.cookieless else {
            if running != nil {
                backend.close(forget: true)
                running = nil
            } else {
                backend.forget(cacheDirectory)
            }
            stopped()
            return
        }
        guard let setup = SentrySetup(state, record: choice.record, hide: choice.hide, cacheDirectory: cacheDirectory) else {
            if !warned {
                warned = true
                log.warn("OrigelloReplay can't start: Origello's host isn't an address that Sentry's SDK can send to")
            }
            return
        }
        if saved != choice {
            file.save(choice)
            saved = choice
        }
        if let running, running.needsRestart(for: setup) {
            backend.close(forget: false)
            self.running = nil
            stopped()
        }
        if running == nil {
            backend.start(setup)
            running = setup
            // A new start of Sentry's SDK is a session of its own, with no
            // rate limits.
            if backend.recorderStopped { backend.forgetStop() }
            if let screen { backend.setScreen(screen) }
            if touchHolds > 0 { backend.pauseTouches() }
        }
        follow(state)
        let refused = refusedAt.map { now().timeIntervalSince($0) < Controller.rulesFor } ?? false
        let wanted = choice.record && !refused
        if wanted && !armed {
            arm()
        } else if !wanted && armed {
            disarm()
        }
        applyScope()
    }

    /// Sentry's SDK stopped: it begins anew.
    private func stopped() {
        armed = false
        whole = false
        applied = nil
        session = nil
        person = nil
        cancelPending()
    }

    /// A new person ends the recording; a new session begins another.
    private func follow(_ state: Observed) {
        let newPerson = person != nil && state.anonymousID != person
        if state.anonymousID != nil || newPerson { person = state.anonymousID }
        let newSession = state.sessionID != nil && state.sessionID != session
        if state.sessionID != nil { session = state.sessionID }
        // A recording that ingest stopped stays stopped until the next session.
        if newPerson && armed && !backend.recorderStopped {
            cut()
        }
        if newSession {
            sessionSince = now()
            seen = []
            cancelPending()
            let stopped = backend.recorderStopped
            if stopped { backend.forgetStop() }
            if armed && (whole || stopped) { cut() }
            if armed { askRules() }
        }
    }

    private func applyScope() {
        guard running != nil, let state = origello else { return }
        scope.sessionID = state.sessionID
        scope.anonymousID = state.anonymousID
        scope.userID = state.userID
        if scope != applied {
            backend.setScope(scope)
            applied = scope
        }
    }

    // MARK: - Recording

    private func arm() {
        backend.setRecording(true)
        if !backend.recorderStopped { backend.startBuffering() }
        armed = true
        whole = false
        scope.reason = "error"
        scope.rule = nil
        askRules()
    }

    private func disarm() {
        backend.setRecording(false)
        backend.stopReplay()
        armed = false
        whole = false
        scope.reason = nil
        scope.rule = nil
        cancelPending()
    }

    /// Ends the recording, and keeps the 30 seconds before an error again.
    private func cut() {
        backend.stopReplay()
        backend.startBuffering()
        whole = false
        scope.reason = "error"
        scope.rule = nil
        cancelPending()
    }

    /// Records the rest of the visit, from 30 seconds before.
    private func begin(_ reason: String, _ rule: String) {
        guard armed, !whole, running != nil else { return }
        cancelPending()
        // Sentry's flush() would start a recording that ingest stopped.
        guard !backend.recorderStopped else { return }
        scope.reason = reason
        scope.rule = rule
        applyScope()
        backend.flush()
        whole = true
    }

    private func cancelPending() {
        pending?.timer.cancel()
        pending = nil
    }

    // MARK: - The project's rules

    private func askRules() {
        guard armed, let state = origello else { return }
        if let at = rulesAt, rules != nil, now().timeIntervalSince(at) < Controller.rulesFor {
            evaluate()
            return
        }
        guard !asking else { return }
        asking = true
        asker.ask(key: state.key, host: state.host, user: state.userID) { [weak self] answer in
            guard let self else { return }
            self.queue.async { self.heard(answer) }
        }
    }

    private func heard(_ answer: RulesAnswer) {
        asking = false
        switch answer {
        case .rules(let list):
            rules = list
            rulesAt = now()
            evaluate()
        case .stop(let reason):
            // The project takes no recording now: none is made, for 10 minutes.
            log.note("replay: Origello records nothing now (\(reason))")
            rules = nil
            rulesAt = nil
            refusedAt = now()
            reconcile()
        case .failed:
            // Errors still send the 30 seconds before them; the next session asks again.
            rulesAt = nil
            seen = []
        }
    }

    /// The rules came, or a session began with rules that still hold.
    private func evaluate() {
        guard armed, !whole, let rules else { return }
        let before = seen
        seen = []
        for item in before {
            check(item, rules)
            if whole { return }
        }
        if rules.contains(where: { $0.page == Rule.anyPage }) { plan("sample", Rule.anyPage) }
    }

    private func saw(_ item: Seen) {
        guard armed, !whole else { return }
        guard let rules, !asking else {
            seen.append(item)
            return
        }
        check(item, rules)
    }

    private func check(_ item: Seen, _ rules: [Rule]) {
        switch item {
        case .screen(let name):
            if let page = rules.first(where: { $0.fits(screen: name) })?.page { plan("page", page) }
        case .event(let name):
            if let event = rules.first(where: { $0.fits(event: name) })?.event { begin("event", event) }
        }
    }

    /// Begins a recording once the visit is 5 seconds old, if the app is on
    /// the screen then. A screen that the settings name goes before an
    /// ordinary visit.
    private func plan(_ reason: String, _ rule: String) {
        if let pending, pending.reason != "sample" || reason == "sample" { return }
        cancelPending()
        let age = now().timeIntervalSince(sessionSince ?? now())
        let session = self.session
        let timer = scheduler.after(max(0, Controller.visitAge - age), "visit", on: queue) { [weak self] in
            self?.due(session)
        }
        pending = Pending(reason: reason, rule: rule, session: session, timer: timer)
    }

    private func due(_ session: String?) {
        guard let pending, pending.session == session, self.session == session else { return }
        self.pending = nil
        guard origello?.foreground == true else { return }
        begin(pending.reason, pending.rule)
    }
}
