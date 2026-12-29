/// One step of `act`. Every verb takes a fixed number of words, so a text to type can be any word, `then` included.
struct Step {
    enum Verb: String { case press, set, select, type, key, scroll, menu, context, attach }
    var verb: Verb
    /// The app for `menu`, a ref for all others.
    var ref: String
    var value: String?, chord: Chord?, via: Via?, path: [String] = [], direction = "", pages = 1
    /// How long the app may take to come to rest and an expectation to come true (R23).
    var limit = 1500
    var expect: Expectation?
    /// Only for `attach`: the copy that is pasted.
    var file: Staged?
    /// Whether the app may come to the front for this step.
    var foreground = false

    static let most = 16

    /// All steps or none: nothing is delivered when a later one cannot be read.
    static func parse(_ words: [String]) throws -> [Step] {
        var rest = words[...], steps = [try Step(&rest)]
        while let word = rest.popFirst() {
            guard word == "then" else { throw Failure(.bad_request, "\(quote(word)) is not understood, after a step comes: then, expect, --via or --limit") }
            steps.append(try Step(&rest))
        }
        guard steps.count <= most else { throw Failure(.bad_request, "at most \(most) steps in one call") }
        return steps
    }

    private init(_ rest: inout ArraySlice<String>) throws {
        guard let verb = rest.popFirst().flatMap(Verb.init) else {
            throw Failure(.bad_request, "a step is press REF, set REF VALUE, select REF, type REF TEXT, key REF CHORD, scroll REF DIRECTION, attach REF PATH, context REF TITLE or menu APP TITLE TITLE")
        }
        self.verb = verb
        ref = try rest.next("\(verb) needs \(verb == .menu ? "an app" : "a ref")")
        switch verb {
        case .press, .select: break
        case .set, .type: value = try rest.next("\(verb) needs a ref and one value")
        case .attach: value = try rest.next("attach needs a ref and the path of a file")
        case .key:
            value = try rest.next("key needs a ref and a chord")
            chord = try Chord(value!)
        case .scroll:
            direction = try rest.next("scroll needs a ref and up, down, left or right")
            guard ["up", "down", "left", "right"].contains(direction) else { throw Failure(.bad_request, "a direction is up, down, left or right") }
            if let pages = rest.first.flatMap(Int.init) {
                guard 1...20 ~= pages else { throw Failure(.bad_request, "scroll 1 to 20 pages") }
                self.pages = pages
                rest.removeFirst()
            }
        case .menu:
            while let word = rest.first, !["then", "expect"].contains(word), !word.hasPrefix("--") { path.append(word); rest.removeFirst() }
            guard path.count > 1 else { throw Failure(.bad_request, "menu needs an app, a menu and an item") }
        case .context:
            // Without a title it only says what is in the menu.
            if let word = rest.first, !["then", "expect"].contains(word), !word.hasPrefix("--") { path = [word]; rest.removeFirst() }
        }
        while let word = rest.first, word != "then" {
            rest.removeFirst()
            switch word {
            case "--via" where verb == .type && via == nil:
                via = Via(rawValue: try rest.next("--via is ax or event"))
                guard via == .ax || via == .event else { throw Failure(.bad_request, "--via is ax or event") }
            case "--limit":
                guard let ms = Int(try rest.next("--limit needs milliseconds")), 1...10_000 ~= ms else { throw Failure(.bad_request, "--limit is 1 to 10000 milliseconds") }
                limit = ms
            case "--foreground" where [.attach, .menu, .context].contains(verb): foreground = true
            case "expect" where expect == nil: expect = try Expectation(&rest)
            default: throw Failure(.bad_request, "\(quote(word)) is not understood after \(verb)")
            }
        }
    }
}

/// What a step should lead to. The engine looks, it never acts to make it true.
struct Expectation {
    enum What { case enabled(Bool), value(String, whole: Bool), gone, exists(Kind?, String), window(String) }
    var what: What, ref: String?, words: String

    init(_ rest: inout ArraySlice<String>) throws {
        let start = rest, usage = "expect REF enabled, disabled, gone, value TEXT or value~ TEXT, or: exists [ROLE] TEXT, window TITLE"
        let first = try rest.next(usage)
        switch first {
        case "exists":
            let word = try rest.next(usage)
            if let kind = Kind(rawValue: word), let text = rest.first, text != "then", !text.hasPrefix("--") { rest.removeFirst(); what = .exists(kind, text) }
            else { what = .exists(nil, word) }
        case "window": what = .window(try rest.next(usage))
        default:
            ref = first
            switch try rest.next(usage) {
            case "enabled": what = .enabled(true)
            case "disabled": what = .enabled(false)
            case "gone": what = .gone
            case "value": what = .value(try rest.next(usage), whole: true)
            case "value~": what = .value(try rest.next(usage), whole: false)
            case let word where word.hasPrefix("value~"): what = .value(String(word.dropFirst(6)), whole: false)
            default: throw Failure(.bad_request, usage)
            }
        }
        words = start[..<rest.startIndex].map { $0.contains(where: { !($0.isLetter || $0.isNumber || $0 == "~") }) || $0.isEmpty ? quote($0) : $0 }.joined(separator: " ")
    }

    /// Whether the answer needs a read of the window.
    var needsRead: Bool { switch what { case .exists, .window, .gone: true; case .enabled, .value: false } }
}

private extension ArraySlice<String> {
    mutating func next(_ usage: String) throws -> String {
        guard let word = popFirst() else { throw Failure(.bad_request, usage) }
        return word
    }
}

/// The rungs (D9). The third one, the foreground, exists for `attach`, `menu` and `context` and only when the caller asks for it (R27).
enum Via: String { case ax, event, foreground }
