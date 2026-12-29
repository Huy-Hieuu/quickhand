import AppKit

public struct App: Equatable {
    public var pid: pid_t
    public var name: String
    public var bundle: String
    public init(pid: pid_t, name: String, bundle: String) { self.pid = pid; self.name = name; self.bundle = bundle }
}

/// Which apps run and which windows they have. The tests use one in memory.
public protocol Desktop {
    associatedtype Handle: Hashable
    var trusted: Bool { get }
    var locked: Bool { get }
    /// Front to back.
    func apps() -> [App]
    /// One running app, asked for by itself: naming every app on the Mac is most of what a request costs outside the app.
    func app(_ pid: pid_t) -> App?
    /// The main window first. Nil when the app did not answer.
    func windows(of app: App) -> [Handle]?
    /// The app whose process an element lives in.
    func owner(of handle: Handle) -> App?
    func isMain(_ window: Handle, of app: App) -> Bool
    /// Whether an app is the active one. It is asked itself, so nobody outside the scope is.
    func isFront(_ app: App) -> Bool
    func menuBar(of app: App) -> Handle?
    /// The app of the topmost ordinary window.
    func top() -> pid_t?
    func bringBack(_ pid: pid_t) -> Bool
    /// Every ordinary window on this Mac by its number: whose it is and whether it is on the screen. Nothing else about it is asked.
    func allWindows() -> [Int: (pid: pid_t, shown: Bool)]
}

public struct LiveDesktop: Desktop {
    private let tree: AXTree
    public init(_ tree: AXTree) { self.tree = tree }

    public var trusted: Bool { tree.meter.clock(\.system) { AXIsProcessTrusted() } }
    public var locked: Bool {
        tree.meter.clock(\.system) { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
    }

    /// From the window list and not from NSWorkspace, whose list only updates while a main run loop turns.
    public func apps() -> [App] {
        tree.meter.clock(\.system) {
            let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            var seen = Set<pid_t>()
            return windows.compactMap { window in
                guard window[kCGWindowLayer as String] as? Int == 0, let pid = window[kCGWindowOwnerPID as String] as? pid_t, seen.insert(pid).inserted else { return nil }
                return running(pid)
            }
        }
    }

    public func app(_ pid: pid_t) -> App? { tree.meter.clock(\.system) { running(pid) } }

    private func running(_ pid: pid_t) -> App? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited else { return nil }
        return App(pid: pid, name: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "")
    }

    public func owner(of handle: AXUIElement) -> App? {
        var pid = pid_t()
        guard AXUIElementGetPid(handle, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return App(pid: pid, name: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "")
    }

    public func isMain(_ window: AXUIElement, of app: App) -> Bool {
        guard let main = tree.attribute(AXUIElementCreateApplication(app.pid), kAXMainWindowAttribute), CFGetTypeID(main) == AXUIElementGetTypeID() else { return false }
        return main as! AXUIElement == window
    }

    public func isFront(_ app: App) -> Bool { tree.attribute(AXUIElementCreateApplication(app.pid), kAXFrontmostAttribute) as? Bool ?? false }

    public func menuBar(of app: App) -> AXUIElement? {
        guard let bar = tree.attribute(AXUIElementCreateApplication(app.pid), kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        return (bar as! AXUIElement)
    }

    public func top() -> pid_t? {
        let windows = tree.meter.clock(\.system) { CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] }
        return windows.first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }

    public func allWindows() -> [Int: (pid: pid_t, shown: Bool)] {
        let windows = tree.meter.clock(\.system) { CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] }
        var found: [Int: (pid: pid_t, shown: Bool)] = [:]
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let number = window[kCGWindowNumber as String] as? Int, let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            found[number] = (pid, window[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
        return found
    }

    public func bringBack(_ pid: pid_t) -> Bool {
        tree.meter.trip { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue) } == .success
    }

    public func windows(of app: App) -> [AXUIElement]? {
        let element = AXUIElementCreateApplication(app.pid)
        var raw: AnyObject?
        let error = tree.meter.trip { AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &raw) }
        if error == .cannotComplete { return nil }
        var windows = raw as? [AXUIElement] ?? []
        if let main = tree.attribute(element, kAXMainWindowAttribute), CFGetTypeID(main) == AXUIElementGetTypeID() {
            let main = main as! AXUIElement
            windows.removeAll { $0 == main }
            windows.insert(main, at: 0)
        }
        // While the screen is locked macOS names the app itself as its window, and as its own child.
        return windows.filter { $0 != element }
    }
}
