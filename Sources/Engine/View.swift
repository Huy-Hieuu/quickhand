/// The full block of a window: one line per element, then what is missing, if anything is (R11, R15).
/// `controls`: only what can be operated and what holds it, and how much was left out.
public func block(_ reading: Reading, controls: Bool = false) -> String {
    var lines = spoken(reading.lines)
    let all = lines.count
    if controls {
        lines = lines.enumerated().filter { i, line in
            // A row stays when it holds a control, because it says which one that is.
            line.kind == .row ? i + 1 < all && lines[i + 1].depth > line.depth : !line.kind.isText && line.kind != .image
        }.map(\.element)
    }
    // Everything is inside the window of the first line, so the first level of indentation would say nothing. Under a list it says what is a row.
    let whole = lines.first?.kind == .window && lines.dropFirst().allSatisfy { $0.depth > 0 } ? 1 : 0
    var lists: [Int] = [], out: [String] = []
    for line in lines {
        lists.removeAll { $0 >= line.depth }
        // Directly under a list a line without a role is a row, and a text there is named.
        let role: Bool? = lists.last == line.depth - 1 ? line.kind != .row : nil
        out.append(String(repeating: " ", count: max(0, line.depth - whole)) + line.text(role: role))
        if line.kind == .list { lists.append(line.depth) }
    }
    let gaps = (all > lines.count ? ["\(all - lines.count) texts and rows left out"] : []) + reading.gaps
    return (out + (gaps.isEmpty ? [] : ["(\(gaps.joined(separator: ", ")))"])).joined(separator: "\n")
}

/// Without the texts that only repeat the label of the field right behind them, as forms have them. `find` still finds them.
private func spoken(_ lines: [Line]) -> [Line] {
    lines.enumerated().filter { i, line in
        guard line.kind == .text, i + 1 < lines.count else { return true }
        let next = lines[i + 1]
        return !(next.kind.hasValue && next.label == line.label && next.depth == line.depth)
    }.map(\.element)
}

/// What changed since these lines were shown (R16). Falls back to the full block when that is shorter.
public func diff(from old: [Line], to reading: Reading) -> String {
    let before = Dictionary(spoken(old).map { ($0.ref, $0.text()) }, uniquingKeysWith: { a, _ in a })
    let now = Set(reading.lines.map(\.ref))
    var out: [String] = []
    for line in spoken(reading.lines) {
        let text = line.text()
        if let was = before[line.ref] { if was != text { out.append("~ " + text) } } else { out.append("+ " + text) }
    }
    // The agent has seen these lines, so the refs are enough.
    let removed = spoken(old).map(\.ref).filter { !now.contains($0) }
    if !removed.isEmpty { out.append("- " + removed.joined(separator: " ")) }
    if out.isEmpty { return "(no change" + (reading.early.map { ", " + $0 } ?? "") + ")" }
    if let early = reading.early { out.append("(\(early))") }
    let text = out.joined(separator: "\n"), full = block(reading)
    return full.utf8.count < text.utf8.count ? full : text
}

/// All matches, the best first. A reply shows 8 of them (R17).
public func find(_ query: String, role: String? = nil, in reading: Reading) -> [Line] {
    let wanted = query.lowercased()
    func score(_ line: Line) -> Int {
        if let role, line.kind.rawValue != role { return 0 }
        var texts = [line.label] + line.cells
        if case .text(let value)? = line.value { texts.append(value) }
        let best = texts.map { text -> Int in
            let text = text.lowercased()
            if text == wanted { return 4 }
            if text.hasPrefix(wanted) { return 3 }
            if text.contains(" " + wanted) { return 2 }
            return text.contains(wanted) ? 1 : 0
        }.max()!
        // Between equal matches, the one that can be acted on.
        return best == 0 ? 0 : best * 2 + (line.kind.isText || line.kind.isContainer && line.kind != .row ? 0 : 1)
    }
    return reading.lines.map { ($0, score($0)) }.filter { $0.1 > 0 }.enumerated()
        .sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }.map(\.element.0)
}
