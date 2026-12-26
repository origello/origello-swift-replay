import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@_spi(OrigelloReplay) import Origello

/// What a project records beside errors: visits that open a screen, or in
/// which the app tracks an event, and a few ordinary visits a day. An admin
/// names them in the project's settings, as for the web (docs/33, "Pages and
/// events"), and the package asks ingest for them as the browser's recorder
/// does: with a part 0 (sdk/src/replay/rules.ts and index.ts).
struct Rule: Equatable, Sendable, Decodable {
    /// A page's path, in which * stands for any text. For an app it names a
    /// screen: "/checkout" and "checkout*" both fit the screen "checkout".
    var page: String?
    /// An event's name, and its ID in the project, which the app may track
    /// it by too.
    var event: String?
    var evid: String?

    /// The rule of a few ordinary visits a day (pkg/replays AnyPage).
    static let anyPage = "/*"

    /// Whether the rule names the event, by its name or its ID, as the
    /// browser's recorder matches it.
    func fits(event name: String) -> Bool {
        guard let event else { return false }
        return event == name || evid == name
    }

    /// Whether the rule names the screen. The settings save a page with a
    /// slash in front, and a screen's name has none, so both are tried.
    func fits(screen: String) -> Bool {
        guard let page, page != Rule.anyPage else { return false }
        return Rule.isPage(page, screen) || Rule.isPage(page, "/" + screen)
    }

    /// Whether a path is one of a page rule's, as rules.ts isPage says: * is
    /// any text, and a slash at the end makes no difference.
    static func isPage(_ page: String, _ path: String) -> Bool {
        let pieces = withoutEnd(page).components(separatedBy: "*")
        let end = withoutEnd(path)
        let first = pieces[0]
        guard pieces.count > 1 else { return end == first }
        guard end.hasPrefix(first) else { return false }
        var at = end.index(end.startIndex, offsetBy: first.count)
        for piece in pieces.dropFirst().dropLast() where !piece.isEmpty {
            guard let found = end.range(of: piece, range: at..<end.endIndex) else { return false }
            at = found.upperBound
        }
        let last = pieces[pieces.count - 1]
        return end.distance(from: at, to: end.endIndex) >= last.count && end.hasSuffix(last)
    }

    private static func withoutEnd(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

/// Ingest's answer to a part 0.
enum RulesAnswer: Equatable, Sendable {
    /// The rules that may still begin a recording today.
    case rules([Rule])
    /// The project records nothing now: off, at its limit, or a person it
    /// ignores.
    case stop(String)
    /// No answer, or one that isn't ingest's.
    case failed
}

protocol RulesAsking: Sendable {
    func ask(key: String, host: String, user: String?, _ done: @escaping @Sendable (RulesAnswer) -> Void)
}

/// Asks ingest with the line `{"v":1,"key":…,"part":0,"user":…}`, as the
/// browser does, and `"platform":"ios"`, so that ingest can tell an app.
struct RulesClient: RulesAsking {
    var session: URLSession = RulesClient.defaultSession

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func request(key: String, host: String, user: String?) -> URLRequest? {
        guard let url = URL(string: host + "/api/v1/replays") else { return nil }
        var line: [String: Any] = ["v": 1, "key": key, "part": 0, "platform": "ios"]
        if let user { line["user"] = user }
        guard var body = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return nil }
        body.append(0x0A)
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        // As the browser's: the key is in the line, and text needs no preflight.
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func answer(status: Int, data: Data?) -> RulesAnswer {
        struct Said: Decodable {
            var status: String?
            var reason: String?
            var rules: [Rule]?
        }
        guard (200..<300).contains(status), let data, let said = try? JSONDecoder().decode(Said.self, from: data) else {
            return .failed
        }
        switch said.status {
        case "ok": return .rules(said.rules ?? [])
        case "stop": return .stop(said.reason ?? "")
        default: return .failed
        }
    }

    func ask(key: String, host: String, user: String?, _ done: @escaping @Sendable (RulesAnswer) -> Void) {
        guard let request = RulesClient.request(key: key, host: host, user: user) else {
            done(.failed)
            return
        }
        session.dataTask(with: request) { data, response, error in
            let status = error == nil ? (response as? HTTPURLResponse)?.statusCode ?? 0 : 0
            done(RulesClient.answer(status: status, data: data))
        }.resume()
    }
}
