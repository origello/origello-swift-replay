import Foundation
@_spi(OrigelloReplay) import Origello
@testable import OrigelloReplay
import XCTest

/// What OrigelloReplay asks of Sentry's SDK as Origello's state changes, and
/// what it records (Controller.swift).
final class ControllerTests: XCTestCase {
    // MARK: - Consent

    func testItWaitsForStartAndForOrigello() {
        let rig = Rig()
        rig.tell(Rig.counting())
        XCTAssertEqual(rig.backend.calls, [], "start() wasn't called")

        let other = Rig()
        other.controller.start()
        other.controller.sync()
        XCTAssertEqual(other.backend.calls, [], "Origello hasn't started")
        other.tell(Rig.counting())
        XCTAssertEqual(other.backend.starts.count, 1)
        let setup = other.backend.starts[0]
        XCTAssertEqual(setup.dsn, "https://dk_browser_AbC-d_9@in.origello.test/api/v1/1")
        XCTAssertEqual(setup.environment, "production")
        XCTAssertFalse(setup.record, "nothing recorded before record()")
        XCTAssertEqual(setup.cacheDirectory, Rig.cache)
    }

    func testNothingRunsBeforeAYes() {
        let rig = Rig()
        rig.controller.start()
        rig.controller.record(hide: .marked)
        var waiting = Rig.counting()
        waiting.counting = false
        waiting.sessionID = nil
        waiting.anonymousID = nil
        rig.tell(waiting)
        XCTAssertEqual(rig.backend.calls, [.forget(Rig.cache)], "nothing started; files from before go")
        XCTAssertEqual(rig.asker.asked, [], "no question to ingest")
        XCTAssertFalse(rig.controller.isRecording)
        XCTAssertNil(rig.choice, "the answer to recordings goes with the no")
    }

    func testCookielessRunsNothing() {
        let rig = Rig()
        rig.controller.start()
        var state = Rig.counting()
        state.cookieless = true
        state.sessionID = nil
        state.anonymousID = nil
        rig.tell(state)
        XCTAssertEqual(rig.backend.starts, [])
        XCTAssertEqual(rig.backend.calls, [.forget(Rig.cache)])
    }

    func testANoClosesForgetsAndEndsTheRecording() {
        let rig = Rig()
        rig.recording([])
        XCTAssertTrue(rig.controller.isRecording)
        XCTAssertEqual(rig.choice, Choice(record: true, hide: .marked))
        rig.backend.clear()

        var no = Rig.counting()
        no.counting = false
        no.sessionID = nil
        no.anonymousID = nil
        rig.tell(no)
        XCTAssertEqual(rig.backend.calls, [.close(forget: true)])
        XCTAssertFalse(rig.controller.isRecording)
        XCTAssertNil(rig.choice)

        // A yes again: crashes, but no recording until record() again.
        rig.backend.clear()
        rig.tell(Rig.counting(session: "s_2", anonymous: "a_2"))
        XCTAssertEqual(rig.backend.starts.count, 1)
        XCTAssertFalse(rig.backend.starts[0].record)
        XCTAssertFalse(rig.backend.work.contains(.buffering))
        XCTAssertFalse(rig.controller.isRecording)
    }

    // MARK: - The scope

    func testTheScopeNamesTheSessionAndThePerson() throws {
        let rig = Rig()
        rig.controller.start()
        rig.tell(Rig.counting())
        let scope = try XCTUnwrap(rig.backend.lastScope)
        XCTAssertEqual(scope, ScopeValues(sessionID: "s_1", anonymousID: "a_1", userID: nil, reason: nil, rule: nil))
        XCTAssertEqual(scope.tags["origello.session_id"], "s_1")
        XCTAssertEqual(scope.tags["origello.anonymous_id"], "a_1")
        XCTAssertEqual(scope.tags["origello.replay_reason"], .some(nil), "removed")
        XCTAssertEqual(scope.tags["origello.user_id"], .some(nil))

        rig.tell(Rig.counting(user: "u_42"))
        XCTAssertEqual(rig.backend.lastScope?.userID, "u_42")
        XCTAssertEqual(rig.backend.lastScope?.tags["origello.user_id"], "u_42")

        rig.backend.clear()
        rig.tell(Rig.counting(user: "u_42"))
        XCTAssertEqual(rig.backend.calls, [], "the same state changes nothing")

        rig.tell(Rig.counting(session: "s_2", anonymous: "a_9"))
        XCTAssertEqual(rig.backend.lastScope, ScopeValues(sessionID: "s_2", anonymousID: "a_9", userID: nil))
    }

    func testScreensNameSentrysScreen() {
        let rig = Rig()
        rig.screen("welcome")
        rig.controller.start()
        rig.tell(Rig.counting())
        XCTAssertTrue(rig.backend.calls.contains(.screen("welcome")), "the screen before start")
        rig.screen("checkout")
        XCTAssertEqual(rig.backend.calls.last, .screen("checkout"))
    }

    func testDebugModeIsAnEnvironment() {
        let rig = Rig()
        rig.controller.start()
        rig.tell(Rig.counting(debug: true))
        XCTAssertEqual(rig.backend.starts.first?.environment, "debug")
    }

    func testAnAddressSentryCantTakeWarnsOnce() {
        let rig = Rig()
        rig.controller.start()
        var state = Rig.counting()
        state.host = "not an address"
        rig.tell(state)
        rig.tell(state)
        XCTAssertEqual(rig.backend.starts, [])
        XCTAssertEqual(rig.lines.warnings.count, 1)
    }

    // MARK: - Recording

    func testRecordKeepsWhatComesBeforeAnError() throws {
        let rig = Rig()
        rig.controller.start()
        rig.tell(Rig.counting(user: "u_1"))
        rig.backend.clear()

        rig.controller.record(hide: .marked)
        rig.controller.sync()
        XCTAssertEqual(rig.backend.work, [.recording(true), .buffering])
        XCTAssertEqual(rig.backend.lastScope?.reason, "error")
        XCTAssertNil(rig.backend.lastScope?.rule)
        XCTAssertTrue(rig.controller.isRecording)
        XCTAssertEqual(rig.asker.asked, [FakeAsker.Asked(key: "dk_browser_AbC-d_9", host: "https://in.origello.test", user: "u_1")])
        XCTAssertEqual(rig.choice, Choice(record: true, hide: .marked))

        rig.answer(.rules([]))
        XCTAssertEqual(rig.backend.work, [.recording(true), .buffering], "no rule, so only errors")
        XCTAssertEqual(rig.waits.pending("visit").count, 0)
    }

    func testStopRecording() {
        let rig = Rig()
        rig.recording([])
        rig.backend.clear()
        rig.controller.stopRecording()
        rig.controller.sync()
        XCTAssertEqual(rig.backend.work, [.recording(false), .stop])
        XCTAssertNil(rig.backend.lastScope?.reason)
        XCTAssertFalse(rig.controller.isRecording)
        XCTAssertNil(rig.choice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.choiceFile.path))
    }

    func testTheAnswerIsRemembered() {
        let rig = Rig()
        rig.recording([], hide: .all)
        let next = Rig(folder: rig.folder)
        next.controller.start()
        next.tell(Rig.counting())
        XCTAssertEqual(next.backend.starts.count, 1)
        XCTAssertTrue(next.backend.starts[0].record)
        XCTAssertEqual(next.backend.starts[0].hide, .all)
        XCTAssertTrue(next.controller.isRecording)
    }

    func testHidingMoreStartsSentryAgain() {
        let rig = Rig()
        rig.recording([])
        rig.backend.clear()
        rig.controller.record(hide: .all)
        rig.controller.sync()
        XCTAssertEqual(rig.backend.calls.first, .close(forget: false))
        XCTAssertEqual(rig.backend.starts.count, 1)
        XCTAssertEqual(rig.backend.starts[0].hide, .all)
        XCTAssertTrue(rig.backend.work.contains(.buffering))
        XCTAssertEqual(rig.choice?.hide, .all)
    }

    // MARK: - What the project records

    func testAnOrdinaryVisitBeginsAfterFiveSeconds() throws {
        let rig = Rig()
        rig.recording([Rule(page: "/*")])
        let wait = try XCTUnwrap(rig.waits.pending("visit").first)
        XCTAssertEqual(wait.seconds, 5)
        rig.backend.clear()
        rig.clock.advance(5)
        rig.fire("visit")
        XCTAssertEqual(rig.backend.work, [.flush])
        XCTAssertEqual(rig.backend.lastScope?.reason, "sample")
        XCTAssertEqual(rig.backend.lastScope?.rule, "/*")
    }

    func testAVisitInTheBackgroundIsntRecorded() {
        let rig = Rig()
        rig.recording([Rule(page: "/*")])
        rig.tell(Rig.counting(foreground: false))
        rig.backend.clear()
        rig.fire("visit")
        XCTAssertEqual(rig.backend.work, [])
    }

    func testAScreenThatARuleNames() throws {
        let rig = Rig()
        rig.recording([Rule(page: "/checkout")])
        rig.screen("home")
        XCTAssertEqual(rig.waits.pending("visit").count, 0)
        rig.clock.advance(2)
        rig.screen("checkout")
        let wait = try XCTUnwrap(rig.waits.pending("visit").first)
        XCTAssertEqual(wait.seconds, 3, "five seconds into the visit")
        rig.backend.clear()
        rig.fire("visit")
        XCTAssertEqual(rig.backend.work, [.flush])
        XCTAssertEqual(rig.backend.lastScope?.reason, "page")
        XCTAssertEqual(rig.backend.lastScope?.rule, "/checkout")
    }

    func testANamedScreenGoesBeforeAnOrdinaryVisit() throws {
        let rig = Rig()
        rig.recording([Rule(page: "/settings*"), Rule(page: "/*")])
        rig.screen("settings/billing")
        XCTAssertEqual(rig.waits.pending("visit").count, 1)
        rig.fire("visit")
        XCTAssertEqual(rig.backend.lastScope?.reason, "page")
        XCTAssertEqual(rig.backend.lastScope?.rule, "/settings*")
    }

    func testAnEventThatARuleNamesBeginsAtOnce() {
        let rig = Rig()
        rig.recording([Rule(event: "order_placed")])
        rig.backend.clear()
        rig.tracked("cart_viewed")
        XCTAssertEqual(rig.backend.work, [])
        rig.tracked("order_placed")
        XCTAssertEqual(rig.backend.work, [.flush])
        XCTAssertEqual(rig.backend.lastScope?.reason, "event")
        XCTAssertEqual(rig.backend.lastScope?.rule, "order_placed")
        rig.tracked("order_placed")
        XCTAssertEqual(rig.backend.work, [.flush], "one recording a visit")
    }

    func testAnEventByItsIDNamesTheRuleByItsName() {
        let rig = Rig()
        rig.recording([Rule(event: "order_placed", evid: "e_1")])
        rig.tracked("e_1")
        XCTAssertEqual(rig.backend.lastScope?.reason, "event")
        XCTAssertEqual(rig.backend.lastScope?.rule, "order_placed")
    }

    func testWhatCameBeforeTheAnswerCounts() {
        let rig = Rig()
        rig.recording()
        rig.tracked("order_placed")
        rig.backend.clear()
        rig.answer(.rules([Rule(event: "order_placed")]))
        XCTAssertEqual(rig.backend.work, [.flush])
        XCTAssertEqual(rig.backend.lastScope?.reason, "event")
    }

    func testAStopAnswerRecordsNothingForTenMinutes() {
        let rig = Rig()
        rig.recording()
        rig.backend.clear()
        rig.answer(.stop("limit"))
        XCTAssertEqual(rig.backend.work, [.recording(false), .stop])
        XCTAssertFalse(rig.controller.isRecording)
        XCTAssertEqual(rig.choice?.record, true, "the person's answer stays")

        rig.clock.advance(5 * 60)
        rig.tell(Rig.counting(session: "s_2"))
        XCTAssertFalse(rig.controller.isRecording)

        rig.clock.advance(6 * 60)
        rig.tell(Rig.counting(session: "s_3"))
        XCTAssertTrue(rig.controller.isRecording)
        XCTAssertEqual(rig.asker.asked.count, 2)
    }

    func testNoAnswerKeepsErrorsAndAsksAtTheNextSession() {
        let rig = Rig()
        rig.recording()
        rig.answer(.failed)
        XCTAssertTrue(rig.controller.isRecording)
        rig.tell(Rig.counting(session: "s_2"))
        XCTAssertEqual(rig.asker.asked.count, 2)
    }

    func testRulesHoldForTenMinutes() {
        let rig = Rig()
        rig.recording([Rule(page: "/*")])
        rig.fire("visit")
        rig.clock.advance(60)
        rig.tell(Rig.counting(session: "s_2"))
        XCTAssertEqual(rig.asker.asked.count, 1, "the answer still holds")
        XCTAssertEqual(rig.waits.pending("visit").count, 1)

        rig.clock.advance(10 * 60)
        rig.tell(Rig.counting(session: "s_3"))
        XCTAssertEqual(rig.asker.asked.count, 2)
    }

    func testANewSessionEndsAWholeRecording() {
        let rig = Rig()
        rig.recording([Rule(event: "order_placed")])
        rig.tracked("order_placed")
        rig.backend.clear()
        rig.tell(Rig.counting(session: "s_2"))
        XCTAssertEqual(rig.backend.work, [.stop, .buffering])
        XCTAssertEqual(rig.backend.lastScope?.reason, "error")
        XCTAssertNil(rig.backend.lastScope?.rule)
        XCTAssertEqual(rig.backend.lastScope?.sessionID, "s_2")
    }

    func testANewPersonEndsTheRecording() {
        let rig = Rig()
        rig.recording([])
        rig.backend.clear()
        // reset(): nobody until the next event, then someone new.
        var nobody = Rig.counting()
        nobody.anonymousID = nil
        rig.tell(nobody)
        rig.tell(Rig.counting(anonymous: "a_2"))
        XCTAssertEqual(rig.backend.work, [.stop, .buffering], "one cut")
        XCTAssertEqual(rig.backend.lastScope?.anonymousID, "a_2")
    }

    func testAPendingVisitEndsWithItsSession() {
        let rig = Rig()
        rig.recording([Rule(page: "/checkout")])
        rig.screen("checkout")
        rig.tell(Rig.counting(session: "s_2"))
        rig.backend.clear()
        rig.fire("visit")
        XCTAssertEqual(rig.backend.work, [])
    }

    // MARK: - Ingest's stop

    /// A rate limit for replays stops Sentry's recording until its next
    /// session; flush() and startBuffering() would start it again.
    func testARecordingThatIngestStoppedStaysStoppedUntilTheNextSession() {
        let rig = Rig()
        rig.recording([Rule(page: "/*"), Rule(event: "order_placed")])
        rig.backend.recorderStopped = true
        rig.backend.clear()

        rig.fire("visit")
        rig.tracked("order_placed")
        XCTAssertEqual(rig.backend.work, [], "no flush")
        rig.tell(Rig.counting(anonymous: "a_2"))
        XCTAssertEqual(rig.backend.work, [], "a new person doesn't start it either")
        rig.controller.stopRecording()
        rig.controller.record(hide: .marked)
        rig.controller.sync()
        XCTAssertEqual(rig.backend.work, [.recording(false), .stop, .recording(true)], "no buffer before the next session")

        rig.tell(Rig.counting(session: "s_2", anonymous: "a_2"))
        XCTAssertFalse(rig.backend.recorderStopped)
        XCTAssertEqual(rig.backend.work.suffix(2), [.stop, .buffering])
        rig.fire("visit")
        XCTAssertEqual(rig.backend.work.last, .flush, "the next session records again")
    }

    func testAStopAfterAWholeRecordingStartsTheNextSessionAnew() {
        let rig = Rig()
        rig.recording([Rule(event: "order_placed")])
        rig.tracked("order_placed")
        rig.backend.recorderStopped = true
        rig.backend.clear()
        rig.tell(Rig.counting(session: "s_2"))
        XCTAssertEqual(rig.backend.work, [.stop, .buffering])
        XCTAssertFalse(rig.backend.recorderStopped)
    }

    func testANewStartOfSentryForgetsTheStop() {
        let rig = Rig()
        rig.recording([])
        rig.backend.recorderStopped = true
        rig.controller.record(hide: .all)
        rig.controller.sync()
        XCTAssertEqual(rig.backend.starts.count, 2)
        XCTAssertFalse(rig.backend.recorderStopped)
        XCTAssertEqual(rig.backend.work.last, .buffering)
    }

    // MARK: - Errors the app caught

    struct PaymentFailed: Error {}

    func testCaptureErrorWaitsForSentry() {
        let rig = Rig()
        rig.controller.captureError(PaymentFailed(), tags: ["order_id": "o_1"])
        rig.controller.start()
        rig.controller.sync()
        rig.controller.captureError(PaymentFailed(), tags: [:])
        XCTAssertEqual(rig.backend.captured.count, 0, "before start() and Origello")

        rig.tell(Rig.counting())
        rig.controller.captureError(PaymentFailed(), tags: ["order_id": "o_1"])
        XCTAssertEqual(rig.backend.captured.count, 1)
        XCTAssertEqual(rig.backend.captured.first?.1, ["order_id": "o_1"])

        var no = Rig.counting()
        no.counting = false
        rig.tell(no)
        rig.controller.captureError(PaymentFailed(), tags: [:])
        XCTAssertEqual(rig.backend.captured.count, 1, "nothing after a no")
    }

    func testAnErrorsFieldsAreText() {
        let date = Date(timeIntervalSince1970: 1_797_934_500.25)
        let id: String? = nil
        let tags = OrigelloReplay.ErrorFields.tags([
            "order_id": "o_1", "items": 3, "total": 12.5, "paid": false, "at": date,
            "link": URL(string: "https://fernlark.test/o/1")!, "coupon": id as Any,
            "_user_id": "u_1", "origello.session_id": "s_9", "": "empty",
        ])
        XCTAssertEqual(tags, [
            "order_id": "o_1", "items": "3", "total": "12.5", "paid": "false",
            "at": "2026-12-22T10:15:00.250Z", "link": "https://fernlark.test/o/1",
        ])

        var many: [String: Any] = [:]
        for n in 0..<15 { many[String(format: "f%02d", n)] = n }
        let kept = OrigelloReplay.ErrorFields.tags(many)
        XCTAssertEqual(kept.keys.sorted(), (0..<10).map { String(format: "f%02d", $0) })
    }

    // MARK: - Touches

    func testTouchesHeldBeforeStartAreHeldAfter() {
        let rig = Rig()
        rig.controller.holdTouches(true)
        rig.controller.holdTouches(true)
        rig.controller.start()
        rig.tell(Rig.counting())
        XCTAssertEqual(rig.backend.work.filter { $0 == .pauseTouches }.count, 1)
        rig.controller.holdTouches(false)
        rig.controller.sync()
        XCTAssertFalse(rig.backend.work.contains(.resumeTouches), "one view still holds them")
        rig.controller.holdTouches(false)
        rig.controller.sync()
        XCTAssertEqual(rig.backend.work.last, .resumeTouches)
    }
}
