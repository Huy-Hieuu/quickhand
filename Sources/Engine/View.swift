/// The full block of a window: one line per element, then the counts (R11, R15).
public func block(_ reading: Reading) -> String {
    (reading.lines.map { String(repeating: " ", count: $0.depth) + $0.text() } + ["(\(reading.footer))"]).joined(separator: "\n")
}

/// What changed since these lines were shown (R16). Falls back to the full block when that is shorter.
public func diff(from old: [Line], to reading: Reading) -> String {
    let before = Dictionary(old.map { ($0.ref, $0.text()) }, uniquingKeysWith: { a, _ in a })
    let now = Set(reading.lines.map(\.ref))
    var out: [String] = []
    var changed = 0, added = 0
    for line in reading.lines {
        let text = line.text()
        if let was = before[line.ref] {
            if was != text { changed += 1; out.append("~ " + text) }
        } else { added += 1; out.append("+ " + text) }
    }
    let removed = old.map(\.ref).filter { !now.contains($0) }
    // The agent has seen these lines, so the refs are enough.
    if !removed.isEmpty { out.append("- " + removed.joined(separator: " ")) }
    if out.isEmpty { return "(no change, \(reading.footer))" }
    out.append("(\(changed) changed, \(added) added, \(removed.count) removed, \(reading.footer))")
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
