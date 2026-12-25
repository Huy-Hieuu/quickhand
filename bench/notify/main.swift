import ApplicationServices
import Engine
import Foundation

// Falsifier X2: does a read that trusts notifications say the same as a full walk? Usage: notify PID. Reads only.
// One line of JSON per line on stdin: it reads the window both ways and compares. bench/changes.py makes the changes in between.
func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(1) }
func say(_ fields: [String: Any]) {
    print(String(decoding: try! JSONSerialization.data(withJSONObject: fields, options: .sortedKeys), as: UTF8.self))
    fflush(stdout)
}
guard let pid = CommandLine.arguments.dropFirst().first.flatMap(Int32.init) else { fail("usage: notify PID") }
let tree = AXTree(watching: true), desktop = LiveDesktop(tree)
guard desktop.trusted else { fail("no Accessibility grant") }
guard !desktop.locked else { fail("the screen is locked") }
guard let window = desktop.windows(of: App(pid: pid, name: "", bundle: ""))?.first else { fail("no window") }

/// A reading without refs and times, which differ between two readers.
func lines(_ reading: Reading) -> [String] { reading.lines.map { var line = $0; line.ref = ""; return "\(line)" } }
let quick = Reader(tree), full = Reader(tree)
quick.guarded = false
_ = quick.read(window: window)
var before = lines(full.read(window: window))
guard var point = tree.changes(window, since: nil)?.next else { fail("the app cannot be watched") }
say(["ready": true, "lines": before.count])

while readLine() != nil {
    var start = tree.meter.times.trips
    let one = quick.readChanges(window: window), quickTrips = tree.meter.times.trips - start
    start = tree.meter.times.trips
    let all = full.read(window: window), fullTrips = tree.meter.times.trips - start
    let heard = tree.changes(window, since: point)
    point = heard?.next ?? point
    let now = lines(all)
    var same = lines(one) == now, late = false
    if !same {
        // The app may have changed between the two walks, so only a difference that stays is a wrong answer.
        usleep(200_000)
        same = lines(quick.readChanges(window: window)) == lines(full.read(window: window))
        late = same
    }
    say(["changed": now != before, "heard": heard?.elements.count ?? -1, "same": same, "late": late, "stopped": all.stopped ?? "",
         "quick_ms": one.milliseconds, "full_ms": all.milliseconds, "quick_trips": quickTrips, "full_trips": fullTrips])
    // Start level again, so that one missed change counts once.
    if !same { _ = quick.read(window: window) }
    before = lines(full.read(window: window))
}
