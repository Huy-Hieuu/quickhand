import ApplicationServices

/// What an app reported since a point in its log.
public struct Changes<Handle> {
    public var elements: [Handle] = []
    /// Something was added, removed or moved, or too much happened: only a full walk is right.
    public var everything = false
    /// The point to ask from the next time.
    public var next = 0
}

/// Listens to apps on a thread of its own, so that an app never waits for us to take its messages (design.md D6, stage 2).
final class Watcher {
    /// About one element, which is asked again.
    private static let one: Set = [kAXValueChangedNotification, kAXTitleChangedNotification, kAXSelectedRowsChangedNotification,
                                   kAXSelectedChildrenChangedNotification, kAXSelectedCellsChangedNotification]
    /// About the shape of the window.
    private static let shape = [kAXCreatedNotification, kAXUIElementDestroyedNotification, kAXLayoutChangedNotification, kAXRowCountChangedNotification,
                                kAXWindowCreatedNotification, kAXSheetCreatedNotification, kAXMovedNotification, kAXResizedNotification,
                                kAXRowExpandedNotification, kAXRowCollapsedNotification, "AXExpandedChanged", "AXLoadComplete"]
    /// Without these an app cannot be watched.
    private static let needed = [kAXValueChangedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification, kAXLayoutChangedNotification]

    /// Only touched on the watcher's thread.
    private final class Log {
        var observer: AXObserver?
        var events: [(element: AXUIElement, shape: Bool)] = [], first = 0
        func add(_ element: AXUIElement, _ shape: Bool) {
            events.append((element, shape))
            if events.count > 2000 { events.removeFirst(1000); first += 1000 }
        }
    }

    private var logs: [pid_t: Log?] = [:]       // nil: not to be trusted, or it cannot be watched
    private var loop: CFRunLoop!
    private let meter: Meter

    init(_ meter: Meter) {
        self.meter = meter
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            loop = CFRunLoopGetCurrent()
            // A loop without a source would end at once.
            var context = CFRunLoopSourceContext()
            CFRunLoopAddSource(loop, CFRunLoopSourceCreate(nil, 0, &context), .defaultMode)
            ready.signal()
            CFRunLoopRun()
        }
        thread.start()
        ready.wait()
    }

    /// Runs on the watcher's thread, after everything that has arrived was written down.
    private func sync<R>(_ body: @escaping () -> R) -> R? {
        var result: R?
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            for _ in 0..<5000 where CFRunLoopRunInMode(.defaultMode, 0, true) != .handledSource { break }
            result = body()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        done.wait()
        return result
    }

    func distrust(_ pid: pid_t) {
        if case .some(.some(let log)) = logs[pid], let observer = log.observer {
            // There, so that no callback is using the log when it goes.
            _ = sync { [loop] in CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(observer), .defaultMode) }
        }
        logs[pid] = .some(nil)
    }

    /// Nil when this app cannot be watched. `since` nil only asks where the log stands now.
    func changes(_ pid: pid_t, since: Int?) -> Changes<AXUIElement>? {
        if logs[pid] == nil { logs[pid] = .some(start(pid)) }
        guard case .some(.some(let log)) = logs[pid] else { return nil }
        return sync {
            var changes = Changes<AXUIElement>()
            changes.next = log.first + log.events.count
            guard let since else { return changes }
            guard since >= log.first else { changes.everything = true; return changes }
            let new = log.events[(since - log.first)...]
            changes.everything = new.contains { $0.shape }
            changes.elements = new.map(\.element)
            return changes
        }
    }

    private func start(_ pid: pid_t) -> Log? {
        // An app that ended is dropped, so a new one with its pid gets an observer of its own.
        for old in logs.keys where kill(old, 0) != 0 { distrust(old); logs[old] = nil }
        let log = Log()
        let heard: AXObserverCallback = { _, element, name, log in
            Unmanaged<Log>.fromOpaque(log!).takeUnretainedValue().add(element, !Watcher.one.contains(name as String))
        }
        guard AXObserverCreate(pid, heard, &log.observer) == .success, let observer = log.observer else { return nil }
        let app = AXUIElementCreateApplication(pid)
        for name in Array(Self.one) + Self.shape {
            let error = meter.trip { AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(log).toOpaque()) }
            if error != .success, Self.needed.contains(name) || error == .cannotComplete { return nil }
        }
        CFRunLoopAddSource(loop, AXObserverGetRunLoopSource(observer), .defaultMode)
        return log
    }
}
