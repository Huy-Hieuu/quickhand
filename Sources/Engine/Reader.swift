import CoreGraphics
import Foundation

public struct Budget {
    /// Also how long one call may wait for the app: a busy app that stalls for a second still gets read.
    public var seconds: Double
    public var nodes: Int
    public init(seconds: Double = 3, nodes: Int = 3000) { self.seconds = seconds; self.nodes = nodes }
}

/// One finished walk.
public struct Reading {
    public var lines: [Line] = []
    public var rowsHidden = 0
    public var offScreen = 0
    public var stopped: String?
    public var milliseconds = 0.0

    var footer: String {
        var parts = ["\(lines.count) elements"]
        if rowsHidden > 0 { parts.append("\(rowsHidden) rows not shown") }
        if offScreen > 0 { parts.append("\(offScreen) off screen") }
        if let stopped { parts.append("stopped early: \(stopped), more exists") }
        return parts.joined(separator: ", ") + String(format: ", %.0f ms", milliseconds)
    }
}

public enum Resolution<Handle> {
    case found(Handle, Line, Facts)
    case stale([Line])
    case unknown
    case noAnswer
}

/// Walks windows and owns the refs. One per engine, so a ref is unique across windows.
public final class Reader<T: Tree> {
    /// Never the value, so typing into a field does not change its identity. For text elements the text is the label.
    struct Fingerprint: Hashable {
        var kind: Kind
        var identifier: String
        var label: String
    }

    struct Entry {
        var handle: T.Handle
        var fingerprint: Fingerprint
        var window: T.Handle
        var seen: Int
    }

    private let tree: T
    private var entries: [String: Entry] = [:]
    private var refs: [T.Handle: String] = [:]
    private var lastRef = 0
    private var walks = 0
    /// What the last read of each window had to ask an element for after its facts. The next one asks for it in the same call.
    private var asked: [T.Handle: [T.Handle: Ahead]] = [:]

    public init(_ tree: T) { self.tree = tree }

    /// How many refs one window keeps before the ones not in its last read are dropped.
    static var kept: Int { 5000 }

    // MARK: Reading

    /// Reads a whole window, or only what is inside `from`.
    public func read(window: T.Handle, from: T.Handle? = nil, budget: Budget = Budget()) -> Reading {
        let start = DispatchTime.now().uptimeNanoseconds
        walks += 1
        let timeouts = tree.timeouts
        var walk = Walk(deadline: start + UInt64(budget.seconds * 1e9), nodes: budget.nodes, hints: asked[window] ?? [:])
        visit(from ?? window, 0, nil, 0, &walk)
        bind(&walk, window)
        visited = Array(walk.seen)
        if tree.timeouts > timeouts { walk.reading.stopped = "the app did not answer" }
        // Only a whole read knows which elements are gone.
        asked[window] = from == nil && walk.reading.stopped == nil ? walk.asked : walk.hints.merging(walk.asked) { $1 }
        walk.reading.milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        return walk.reading
    }

    private struct Walk {
        var deadline: UInt64
        var nodes: Int
        var hints: [T.Handle: Ahead] = [:]
        var asked: [T.Handle: Ahead] = [:]
        var early: [T.Handle: Early<T.Handle>] = [:]
        var reading = Reading()
        var found: [(handle: T.Handle, fingerprint: Fingerprint)] = []
        var seen = Set<T.Handle>()

        mutating func spend() -> Bool {
            if reading.stopped != nil { return false }
            if nodes <= 0 { reading.stopped = "node budget"; return false }
            if DispatchTime.now().uptimeNanoseconds > deadline { reading.stopped = "time budget"; return false }
            nodes -= 1
            return true
        }

        mutating func look(_ tree: T, _ handle: T.Handle, in parent: String) -> Facts? {
            // An app can name an element inside itself, and a walk must not go round.
            guard spend(), seen.insert(handle).inserted else { return nil }
            // Rows and cells always have something inside, so that is asked for from the start.
            let (look, answers) = tree.look(handle, hints[handle] ?? (["AXTable", "AXOutline", "AXRow"].contains(parent) ? .children : []))
            switch look {
            case .alive(let facts):
                early[handle] = answers
                return facts
            case .dead: return nil
            case .noAnswer: reading.stopped = "the app did not answer"; return nil
            }
        }

        /// The value and the children, from the call that brought the facts or from one of their own.
        mutating func value(_ tree: T, _ handle: T.Handle, _ role: String) -> Value? {
            asked[handle, default: []].formUnion(Ahead.allowed(role).intersection(.value))
            if Ahead.allowed(role).contains(.value), let value = early[handle]?.value { return value }
            return tree.value(handle)
        }

        mutating func children(_ tree: T, _ handle: T.Handle, _ role: String) -> (shown: [T.Handle], total: Int) {
            let known = Ahead.allowed(role).contains(.children) ? early[handle]?.children : nil
            let children = known ?? tree.children(handle, role: role)
            if children.total == children.shown.count { asked[handle, default: []].formUnion(Ahead.allowed(role).intersection(.children)) }
            return children
        }

        mutating func emit(_ line: Line, _ handle: T.Handle, _ fingerprint: Fingerprint) {
            reading.lines.append(line)
            found.append((handle, fingerprint))
        }
    }

    private func visit(_ handle: T.Handle, in parent: String = "", _ depth: Int, _ clip: CGRect?, _ indent: Int, _ walk: inout Walk) {
        guard depth < 100, let facts = walk.look(tree, handle, in: parent) else { return }
        if let clip, let frame = facts.frame, !frame.intersects(clip) { walk.reading.offScreen += 1; return }
        guard let kind = Kind(facts) else {
            // An unknown role may still hold known elements.
            return descend(handle, facts, depth, clip, indent, &walk)
        }
        // Title bar buttons have no label and closing windows is not a step of `act`.
        if ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(facts.subrole) { return }
        var (line, inside) = describe(handle, facts, kind, &walk)

        if kind == .row {
            if line.cells.isEmpty && inside.isEmpty { return }
            emit(line, handle, facts, indent, &walk)
            for (child, childFacts, childKind) in inside {
                let (childLine, _) = describe(child, childFacts, childKind, &walk)
                emit(childLine, child, childFacts, indent + 1, &walk)
            }
            return
        }
        guard kind.isContainer else {
            // A picture without a name and an empty text say nothing.
            if (kind.isText || kind == .image) && line.label.isEmpty { return }
            return emit(line, handle, facts, indent, &walk)
        }

        var childClip = clip
        if ["AXWindow", "AXScrollArea", "AXSheet"].contains(facts.role), let frame = facts.frame {
            // A sheet may reach outside its window, so it starts a clip of its own.
            childClip = facts.role == "AXScrollArea" ? (clip.map { $0.intersection(frame) } ?? frame) : frame
        }
        let (children, total) = kind == .list && !walk.spend() ? ([], 0) : walk.children(tree, handle, facts.role)
        let hidden = kind == .list ? max(0, total - children.count) : 0
        walk.reading.rowsHidden += hidden
        guard kind == .window || kind == .sheet || !line.label.isEmpty || hidden > 0 else {
            children.forEach { visit($0, in: facts.role, depth + 1, childClip, indent, &walk) }
            return
        }
        if kind == .list { line.total = total; line.shown = children.count }
        emit(line, handle, facts, indent, &walk)
        children.forEach { visit($0, in: facts.role, depth + 1, childClip, indent + 1, &walk) }
    }

    private func descend(_ handle: T.Handle, _ facts: Facts, _ depth: Int, _ clip: CGRect?, _ indent: Int, _ walk: inout Walk) {
        walk.children(tree, handle, facts.role).shown.forEach { visit($0, in: facts.role, depth + 1, clip, indent, &walk) }
    }

    private func emit(_ line: Line, _ handle: T.Handle, _ facts: Facts, _ indent: Int, _ walk: inout Walk) {
        var line = line
        line.depth = indent
        walk.emit(line, handle, Fingerprint(kind: line.kind, identifier: facts.identifier, label: line.label))
    }

    private typealias Inside = [(T.Handle, Facts, Kind)]

    /// Everything a line says about one element. Reading and checking a ref share it, so they cannot disagree.
    private func describe(_ handle: T.Handle, _ facts: Facts, _ kind: Kind, _ walk: inout Walk) -> (Line, Inside) {
        var line = Line(kind: kind, label: facts.title.isEmpty ? facts.description : facts.title)
        var inside: Inside = []
        // Forms often keep the label in an element of its own, and web pages do.
        if line.label.isEmpty && kind.hasValue { line.label = tree.label(for: handle) }
        if kind == .text || (kind == .heading && line.label.isEmpty) {
            if case .text(let text)? = walk.value(tree, handle, facts.role) { line.label = text }
        }
        if kind == .row || (line.label.isEmpty && kind.labelFromInside) {
            var texts: [String] = []
            gather(handle, facts.role, 0, &texts, &inside, &walk)
            if kind == .row { line.cells = texts }
            line.label = texts.joined(separator: " ")
        }
        if facts.subrole == "AXSecureTextField" { line.flags.append("secure") } else if kind.hasValue { line.value = walk.value(tree, handle, facts.role) }
        if facts.focused { line.flags.append("focused") }
        if !facts.enabled { line.flags.append("disabled") }
        if facts.selected { line.flags.append("selected") }
        if let expanded = facts.expanded { line.flags.append(expanded ? "expanded" : "collapsed") }
        return (line, inside)
    }

    private func gather(_ handle: T.Handle, _ role: String, _ depth: Int, _ texts: inout [String], _ inside: inout Inside, _ walk: inout Walk) {
        guard depth < 20 else { return }
        for child in walk.children(tree, handle, role).shown {
            guard let facts = walk.look(tree, child, in: role) else { continue }
            guard let kind = Kind(facts) else { gather(child, facts.role, depth + 1, &texts, &inside, &walk); continue }
            if kind.isText || kind == .image {
                let text = describe(child, facts, kind, &walk).0.label
                if !text.isEmpty { texts.append(text) }
            } else if kind.isContainer {
                gather(child, facts.role, depth + 1, &texts, &inside, &walk)
            } else {
                inside.append((child, facts, kind))
            }
        }
    }

    // MARK: Refs

    /// The line of a window itself, for a list of windows. Nil when it did not answer.
    func name(window: T.Handle) -> Line? {
        guard case .alive(let facts) = tree.look(window), let kind = Kind(facts) else { return nil }
        var walk = Walk(deadline: .max, nodes: 0)
        emit(Line(kind: kind, label: facts.title.isEmpty ? facts.description : facts.title), window, facts, 0, &walk)
        bind(&walk, window)
        return walk.reading.lines[0]
    }

    /// Every element the last read looked at, printed or not. For bench/floor.
    public private(set) var visited: [T.Handle] = []

    var windows: Set<T.Handle> { Set(entries.values.map(\.window)) }

    /// Gives every line the ref its handle has, or a new one.
    /// A rebuilt element is a new handle and gets a new ref: moving the old ref to a lookalike would let a later action hit it unseen.
    private func bind(_ walk: inout Walk, _ window: T.Handle) {
        for (i, item) in walk.found.enumerated() {
            let ref = refs[item.handle] ?? { lastRef += 1; return "e\(lastRef)" }()
            refs[item.handle] = ref
            entries[ref] = Entry(handle: item.handle, fingerprint: item.fingerprint, window: window, seen: walks)
            walk.reading.lines[i].ref = ref
        }
        let mine = entries.filter { $0.value.window == window }
        if mine.count > Self.kept { mine.filter { $0.value.seen < walks }.forEach { drop($0.key, $0.value) } }
    }

    private func drop(_ ref: String, _ entry: Entry) {
        entries[ref] = nil
        refs[entry.handle] = nil
    }

    /// Call when a window closed. Its refs become unknown and are not given out again.
    public func forget(window: T.Handle) {
        asked[window] = nil
        entries.filter { $0.value.window == window }.forEach { drop($0.key, $0.value) }
    }

    /// Checks a ref before use (R19 to R21): the kept handle if it is still the same element.
    /// Otherwise the lines that look like it, each with its own ref, so the caller chooses and the engine never guesses.
    public func resolve(_ ref: String, budget: Budget = Budget()) -> Resolution<T.Handle> {
        guard let entry = entries[ref] else { return .unknown }
        switch tree.look(entry.handle) {
        case .noAnswer: return .noAnswer
        case .alive(let facts):
            var walk = Walk(deadline: DispatchTime.now().uptimeNanoseconds + UInt64(budget.seconds * 1e9), nodes: budget.nodes)
            if let kind = Kind(facts), kind == entry.fingerprint.kind, facts.identifier == entry.fingerprint.identifier {
                var (line, _) = describe(entry.handle, facts, kind, &walk)
                if line.label == entry.fingerprint.label { line.ref = ref; return .found(entry.handle, line, facts) }
            }
        case .dead: break
        }
        let old = entry.fingerprint
        let reading = read(window: entry.window, budget: budget)
        if reading.stopped != nil && reading.lines.isEmpty { return .noAnswer }
        let candidates = reading.lines.filter {
            $0.kind == old.kind && ($0.label == old.label || !old.identifier.isEmpty && entries[$0.ref]?.fingerprint.identifier == old.identifier)
        }
        return .stale(Array(candidates.prefix(8)))
    }

    /// Whether the kept element no longer answers for itself.
    func isDead(_ ref: String) -> Bool {
        guard let entry = entries[ref], case .dead = tree.look(entry.handle) else { return false }
        return true
    }

    /// Where a ref lives, for a read of its window.
    public func window(of ref: String) -> T.Handle? { entries[ref]?.window }
}
