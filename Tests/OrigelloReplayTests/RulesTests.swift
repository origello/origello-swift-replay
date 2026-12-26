import Foundation
@testable import OrigelloReplay
import XCTest

/// The project's rules, asked of ingest as the browser asks (Rules.swift).
final class RulesTests: XCTestCase {
    func testPagesAsTheBrowserMatchesThem() {
        XCTAssertTrue(Rule.isPage("/checkout", "/checkout"))
        XCTAssertTrue(Rule.isPage("/checkout", "/checkout/"))
        XCTAssertTrue(Rule.isPage("/checkout/", "/checkout"))
        XCTAssertFalse(Rule.isPage("/checkout", "/checkout/done"))
        XCTAssertTrue(Rule.isPage("/checkout*", "/checkout/done"))
        XCTAssertTrue(Rule.isPage("/orders/*/edit", "/orders/42/edit"))
        XCTAssertFalse(Rule.isPage("/orders/*/edit", "/orders/42/view"))
        XCTAssertTrue(Rule.isPage("*/edit", "/orders/42/edit"))
        XCTAssertTrue(Rule.isPage("/a**b", "/a-b"))
        XCTAssertFalse(Rule.isPage("/ab*ba", "/aba"), "the pieces can't overlap")
        XCTAssertTrue(Rule.isPage("/*", "/anything"))
    }

    func testARuleFitsAScreenWithOrWithoutTheSlash() {
        XCTAssertTrue(Rule(page: "/checkout").fits(screen: "checkout"))
        XCTAssertTrue(Rule(page: "checkout").fits(screen: "checkout"))
        XCTAssertTrue(Rule(page: "/settings*").fits(screen: "settings/billing"))
        XCTAssertTrue(Rule(page: "*Checkout").fits(screen: "Checkout"))
        XCTAssertFalse(Rule(page: "/checkout").fits(screen: "Checkout"), "names are as the app gives them")
        XCTAssertFalse(Rule(page: "/*").fits(screen: "checkout"), "the ordinary visits' rule names no screen")
        XCTAssertFalse(Rule(event: "order_placed").fits(screen: "order_placed"))
    }

    func testAnEventByItsNameOrItsID() {
        let rule = Rule(event: "order_placed", evid: "e_1")
        XCTAssertTrue(rule.fits(event: "order_placed"))
        XCTAssertTrue(rule.fits(event: "e_1"))
        XCTAssertFalse(rule.fits(event: "order"))
        XCTAssertFalse(Rule(page: "/checkout").fits(event: "/checkout"))
    }

    func testTheQuestion() throws {
        let request = try XCTUnwrap(RulesClient.request(key: "dk_browser_x", host: "https://in.origello.test", user: "u_1"))
        XCTAssertEqual(request.url?.absoluteString, "https://in.origello.test/api/v1/replays")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self),
            #"{"key":"dk_browser_x","part":0,"platform":"ios","user":"u_1","v":1}"# + "\n"
        )

        let anonymous = try XCTUnwrap(RulesClient.request(key: "dk_browser_x", host: "https://in.origello.test", user: nil))
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(anonymous.httpBody), as: UTF8.self),
            #"{"key":"dk_browser_x","part":0,"platform":"ios","v":1}"# + "\n"
        )
    }

    func testTheAnswers() {
        let ok = #"{"status":"ok","rules":[{"page":"/checkout"},{"event":"order_placed","evid":"e_1"},{"page":"/*"}]}"#
        XCTAssertEqual(
            RulesClient.answer(status: 202, data: Data(ok.utf8)),
            .rules([Rule(page: "/checkout"), Rule(event: "order_placed", evid: "e_1"), Rule(page: "/*")])
        )
        XCTAssertEqual(RulesClient.answer(status: 202, data: Data(#"{"status":"ok"}"#.utf8)), .rules([]))
        XCTAssertEqual(RulesClient.answer(status: 202, data: Data(#"{"status":"stop","reason":"limit"}"#.utf8)), .stop("limit"))
        XCTAssertEqual(RulesClient.answer(status: 500, data: Data(ok.utf8)), .failed)
        XCTAssertEqual(RulesClient.answer(status: 202, data: Data("<html>".utf8)), .failed)
        XCTAssertEqual(RulesClient.answer(status: 0, data: nil), .failed)
    }
}
