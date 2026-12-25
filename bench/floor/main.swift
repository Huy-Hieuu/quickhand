import ApplicationServices
import Engine
import Foundation

// How fast can a read of one window be at all? Usage: floor PID. Reads only, prints one line of JSON.
// It takes the elements our reader visits and asks for them in four ways, taking turns:
//   trip      one attribute per element: the bare round trip
//   once      everything in one call per element: the least a reader can do that visits every element
//   parallel  the same calls from four threads
//   reader    the engine's own read
struct Element { var handle: AXUIElement, names: CFArray }

func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(1) }
guard let pid = CommandLine.arguments.dropFirst().first.flatMap(Int32.init) else { fail("usage: floor PID") }
let tree = AXTree(), desktop = LiveDesktop(tree)
guard desktop.trusted else { fail("no Accessibility grant") }
guard !desktop.locked else { fail("the screen is locked") }
guard let window = desktop.windows(of: App(pid: pid, name: "", bundle: ""))?.first else { fail("no window") }

let reader = Reader(tree)
let first = reader.read(window: window)
let facts = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXEnabledAttribute,
             kAXFocusedAttribute, kAXSelectedAttribute, kAXExpandedAttribute, kAXPositionAttribute, kAXSizeAttribute]
let elements = reader.visited.map { handle -> Element in
    guard case .alive(let known) = tree.look(handle) else { return Element(handle: handle, names: facts as CFArray) }
    // The value of a secure field is not asked for here either.
    let value = known.subrole == "AXSecureTextField" ? [] : [kAXValueAttribute]
    let children = ["AXTable", "AXOutline"].contains(known.role) ? kAXVisibleRowsAttribute : kAXChildrenAttribute
    return Element(handle: handle, names: facts + value + [children] as CFArray)
}
let role = [kAXRoleAttribute] as CFArray
func ask(_ handle: AXUIElement, _ names: CFArray) {
    var out: CFArray?
    AXUIElementCopyMultipleAttributeValues(handle, names, AXCopyMultipleAttributeOptions(), &out)
}
func time(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}

let ways: [(String, () -> Void)] = [
    ("trip", { elements.forEach { ask($0.handle, role) } }),
    ("once", { elements.forEach { ask($0.handle, $0.names) } }),
    ("parallel", { DispatchQueue.concurrentPerform(iterations: 4) { part in
        for i in stride(from: part, to: elements.count, by: 4) { ask(elements[i].handle, elements[i].names) }
    } }),
    ("reader", { _ = reader.read(window: window) }),
]
var all: [String: [Double]] = [:]
let end = Date() + 20
for round in 0..<44 where Date() < end {
    for i in ways.indices {
        let (name, body) = ways[(i + round) % ways.count], ms = time(body)
        if round >= 4 { all[name, default: []].append(ms) }
    }
}
let result: [String: Any] = ["elements": elements.count, "lines": first.lines.count, "ms": all.mapValues { $0.map { ($0 * 1000).rounded() / 1000 } }]
print(String(decoding: try! JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
