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
    /// The main window first. Nil when the app did not answer.
    func windows(of app: App) -> [Handle]?
    /// The app whose process an element lives in.
    func owner(of handle: Handle) -> App?
}

public struct LiveDesktop: Desktop {
    private let tree: AXTree
    public init(_ tree: AXTree) { self.tree = tree }

    public var trusted: Bool { AXIsProcessTrusted() }
    public var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

    /// From the window list and not from NSWorkspace, whose list only updates while a main run loop turns.
    public func apps() -> [App] {
        let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var seen = Set<pid_t>()
        return windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0, let pid = window[kCGWindowOwnerPID as String] as? pid_t, seen.insert(pid).inserted,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited else { return nil }
            return App(pid: pid, name: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "")
        }
    }

    public func owner(of handle: AXUIElement) -> App? {
        var pid = pid_t()
        guard AXUIElementGetPid(handle, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return App(pid: pid, name: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "")
    }

    public func windows(of app: App) -> [AXUIElement]? {
        let element = AXUIElementCreateApplication(app.pid)
        var raw: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &raw)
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
