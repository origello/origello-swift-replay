import Foundation
@_spi(OrigelloReplay) import Origello
@testable import OrigelloReplay
import XCTest

/// Sentry's SDK as the controller sees it: the calls, in order.
final class FakeBackend: Backend, @unchecked Sendable {
    enum Call: Equatable {
        case start(SentrySetup)
        case close(forget: Bool)
        case forget(String)
        case scope(ScopeValues)
        case screen(String)
        case recording(Bool)
        case buffering
        case flush
        case stop
        case pauseTouches
        case resumeTouches
    }

    private let lock = NSLock()
    private var all: [Call] = []

    private func add(_ call: Call) {
        lock.lock()
        all.append(call)
        lock.unlock()
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }

    /// The calls but the scope's.
    var work: [Call] {
        calls.filter { if case .scope = $0 { return false } else { return true } }
    }

    var lastScope: ScopeValues? {
        calls.compactMap { if case .scope(let scope) = $0 { return scope } else { return nil } }.last
    }

    var starts: [SentrySetup] {
        calls.compactMap { if case .start(let setup) = $0 { return setup } else { return nil } }
    }

    func clear() {
        lock.lock()
        all = []
        lock.unlock()
    }

    func start(_ setup: SentrySetup) { add(.start(setup)) }
    func close(forget: Bool) { add(.close(forget: forget)) }
    func forget(_ cacheDirectory: String) { add(.forget(cacheDirectory)) }
    func setScope(_ scope: ScopeValues) { add(.scope(scope)) }
    func setScreen(_ name: String) { add(.screen(name)) }
    func setRecording(_ on: Bool) { add(.recording(on)) }
    func startBuffering() { add(.buffering) }
    func flush() { add(.flush) }
    func stopReplay() { add(.stop) }
    func pauseTouches() { add(.pauseTouches) }
    func resumeTouches() { add(.resumeTouches) }

    private var stopped = false
    private var errors: [(String, [String: String])] = []

    /// Whether ingest stopped the recorder, as the test says.
    var recorderStopped: Bool {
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

    func forgetStop() { recorderStopped = false }

    func capture(_ error: any Error, tags: [String: String]) {
        lock.lock()
        errors.append((String(describing: error), tags))
        lock.unlock()
    }

    /// The errors captured: their descriptions and tags.
    var captured: [(String, [String: String])] {
        lock.lock()
        defer { lock.unlock() }
        return errors
    }
}

/// Ingest's answers to part 0, given when the test says.
final class FakeAsker: RulesAsking, @unchecked Sendable {
    struct Asked: Equatable {
        var key: String
        var host: String
        var user: String?
    }

    private let lock = NSLock()
    private var all: [Asked] = []
    private var waiting: [@Sendable (RulesAnswer) -> Void] = []

    func ask(key: String, host: String, user: String?, _ done: @escaping @Sendable (RulesAnswer) -> Void) {
        lock.lock()
        all.append(Asked(key: key, host: host, user: user))
        waiting.append(done)
        lock.unlock()
    }

    var asked: [Asked] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }

    /// Answers the questions that wait.
    func answer(_ answer: RulesAnswer) {
        lock.lock()
        let due = waiting
        waiting = []
        lock.unlock()
        for done in due { done(answer) }
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_797_934_500)

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    func advance(_ seconds: Double) {
        lock.lock()
        time = time.addingTimeInterval(seconds)
        lock.unlock()
    }
}

/// Waits that run when the test fires them.
final class Waits: Scheduler, @unchecked Sendable {
    struct Wait {
        var seconds: Double
        var label: String
        var queue: DispatchQueue
        var work: @Sendable () -> Void
        var cancellable: Cancellable
    }

    private let lock = NSLock()
    private var waits: [Wait] = []

    func after(_ seconds: Double, _ label: String, on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) -> Cancellable {
        let cancellable = Cancellable()
        lock.lock()
        waits.append(Wait(seconds: seconds, label: label, queue: queue, work: work, cancellable: cancellable))
        lock.unlock()
        return cancellable
    }

    func pending(_ label: String) -> [Wait] {
        lock.lock()
        defer { lock.unlock() }
        return waits.filter { $0.label == label && !$0.cancellable.isCancelled }
    }

    func fire(_ label: String) {
        lock.lock()
        let due = waits.filter { $0.label == label }
        waits.removeAll { $0.label == label }
        lock.unlock()
        for wait in due where !wait.cancellable.isCancelled {
            wait.queue.async(execute: wait.work)
        }
    }
}

final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []

    func add(_ line: String) {
        lock.lock()
        all.append(line)
        lock.unlock()
    }

    var warnings: [String] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }
}

/// A controller with fakes, and files in a folder of the test's own.
final class Rig {
    let backend = FakeBackend()
    let asker = FakeAsker()
    let clock: Clock
    let waits = Waits()
    let lines = Lines()
    let folder: URL
    var controller: Controller!

    static let cache = "/tmp/origello-replay-tests/sentry"

    /// Whether the folder is this rig's own, to delete when it goes.
    private let owns: Bool

    init(folder: URL? = nil, clock: Clock = Clock()) {
        self.clock = clock
        owns = folder == nil
        self.folder = folder ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("origello-replay-tests-\(UUID().uuidString)", isDirectory: true)
        controller = make()
    }

    deinit {
        controller?.sync()
        if owns { try? FileManager.default.removeItem(at: folder) }
    }

    func make() -> Controller {
        let clock = self.clock
        let lines = self.lines
        return Controller(
            backend: backend, asker: asker, scheduler: waits, now: { clock.now },
            file: ChoiceFile(url: choiceFile), cacheDirectory: Rig.cache,
            log: Log(debug: false) { warning, message in if warning { lines.add(message) } }
        )
    }

    var choiceFile: URL { folder.appendingPathComponent("replay.json") }

    var choice: Choice? { ChoiceFile(url: choiceFile).load() }

    /// Origello's state as an app with consent has it.
    static func counting(
        session: String = "s_1", anonymous: String = "a_1", user: String? = nil, foreground: Bool = true, debug: Bool = false
    ) -> Observed {
        Observed(
            key: "dk_browser_AbC-d_9", host: "https://in.origello.test", debug: debug, counting: true,
            foreground: foreground, sessionID: session, anonymousID: anonymous, userID: user
        )
    }

    func tell(_ state: Observed) {
        controller.origelloChanged(state)
        controller.sync()
    }

    func screen(_ name: String) {
        controller.origelloScreen(name)
        controller.sync()
    }

    func tracked(_ event: String) {
        controller.origelloTracked(event)
        controller.sync()
    }

    func answer(_ answer: RulesAnswer) {
        asker.answer(answer)
        controller.sync()
    }

    func fire(_ label: String) {
        controller.sync()
        waits.fire(label)
        controller.sync()
    }

    /// Started, counting and recording, with an answer of rules.
    func recording(_ rules: [Rule]? = nil, hide: OrigelloReplay.Hide = .marked) {
        controller.start()
        tell(Rig.counting())
        controller.record(hide: hide)
        controller.sync()
        if let rules { answer(.rules(rules)) }
    }
}
