import ApplicationServices
import Foundation

/// Rung 1: accessibility actions and attribute writes (R26). No event is posted and no app is activated.
extension AXTree {
    public func press(_ handle: AXUIElement) -> Delivery {
        var names: CFArray?
        guard meter.trip({ AXUIElementCopyActionNames(handle, &names) }) == .success, let names = names as? [String] else { return .refused("it does not say what it can do") }
        // Not AXConfirm, which submits, and not AXShowMenu, which opens a menu on the screen.
        guard let action = [kAXPressAction, kAXPickAction].first(where: names.contains) else { return .refused("it has no press action") }
        return delivery(meter.trip { AXUIElementPerformAction(handle, action as CFString) })
    }

    public func write(_ handle: AXUIElement, _ value: Value) -> Delivery {
        guard settable(handle, kAXValueAttribute) else { return .refused("its value cannot be written, and nothing else was tried") }
        return switch value {
        case .text(let text): delivery(meter.trip { AXUIElementSetAttributeValue(handle, kAXValueAttribute as CFString, text as CFString) })
        case .number(let number): delivery(meter.trip { AXUIElementSetAttributeValue(handle, kAXValueAttribute as CFString, number as CFNumber) })
        }
    }

    public func select(_ handle: AXUIElement) -> Delivery {
        // The list first, because writing there replaces the selection instead of adding to it.
        if let list = attribute(handle, kAXParentAttribute), CFGetTypeID(list) == AXUIElementGetTypeID() {
            let list = list as! AXUIElement
            if settable(list, kAXSelectedRowsAttribute) { return delivery(meter.trip { AXUIElementSetAttributeValue(list, kAXSelectedRowsAttribute as CFString, [handle] as CFArray) }) }
        }
        guard settable(handle, kAXSelectedAttribute) else { return .refused("it cannot be selected") }
        return delivery(meter.trip { AXUIElementSetAttributeValue(handle, kAXSelectedAttribute as CFString, kCFBooleanTrue) })
    }

    public func insert(_ handle: AXUIElement, _ text: String) -> Delivery {
        guard let old = attribute(handle, kAXValueAttribute) as? String else { return .refused("its text cannot be read") }
        if old.isEmpty { return write(handle, .text(text)) }
        // Without the focus a native field counts as selected from end to end, and the text would replace what is there.
        if attribute(handle, kAXFocusedAttribute) as? Bool != true, !cursorToEnd(handle) { return .refused("the cursor cannot be put behind its text") }
        guard settable(handle, kAXSelectedTextAttribute) else { return .refused("no text can be inserted") }
        return delivery(meter.trip { AXUIElementSetAttributeValue(handle, kAXSelectedTextAttribute as CFString, text as CFString) })
    }

    public func focus(_ handle: AXUIElement) -> Delivery {
        guard settable(handle, kAXFocusedAttribute) else { return .refused("it cannot take the focus") }
        return delivery(meter.trip { AXUIElementSetAttributeValue(handle, kAXFocusedAttribute as CFString, kCFBooleanTrue) })
    }

    public func cursorToEnd(_ handle: AXUIElement) -> Bool {
        guard let length = (attribute(handle, kAXValueAttribute) as? String)?.utf16.count else { return false }
        if length == 0 { return true }
        var range = CFRange(location: length, length: 0)
        guard settable(handle, kAXSelectedTextRangeAttribute), let value = AXValueCreate(.cfRange, &range),
              meter.trip({ AXUIElementSetAttributeValue(handle, kAXSelectedTextRangeAttribute as CFString, value) }) == .success,
              let now = attribute(handle, kAXSelectedTextRangeAttribute), CFGetTypeID(now) == AXValueGetTypeID() else { return false }
        var got = CFRange()
        return AXValueGetValue(now as! AXValue, .cfRange, &got) && got.location == length && got.length == 0
    }

    public func scroll(_ handle: AXUIElement, _ direction: String, _ pages: Int) -> Delivery {
        let action = "AXScroll\(direction.capitalized)ByPage"
        var at = handle
        for _ in 0..<20 {
            var names: CFArray?
            if meter.trip({ AXUIElementCopyActionNames(at, &names) }) == .success, (names as? [String])?.contains(action) == true {
                for page in 0..<pages {
                    let result = delivery(meter.trip { AXUIElementPerformAction(at, action as CFString) })
                    // Refused half way is no longer "nothing happened".
                    if result != .done { return page == 0 ? result : .unknown }
                }
                return .done
            }
            guard let parent = attribute(at, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            at = parent as! AXUIElement
        }
        return .refused("nothing around it can scroll \(direction)")
    }

    /// The answer of the app to one call that may take as long as the menu is open.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var error: AXError?
        var now: AXError? { get { lock.withLock { error } } set { lock.withLock { error = newValue } } }
    }
    private final class Menu { var element: AXUIElement? }

    /// The answer alone proves nothing: some apps say success and show no menu while they are behind other windows, and others only answer when the menu closes.
    /// So the call runs on a thread of its own, and the menu itself is looked for.
    public func openMenu(_ handle: AXUIElement, limit: Int) -> Opening<AXUIElement> {
        var names: CFArray?, pid = pid_t(), made: AXObserver?
        guard meter.trip({ AXUIElementCopyActionNames(handle, &names) }) == .success, (names as? [String])?.contains(kAXShowMenuAction) == true, AXUIElementGetPid(handle, &pid) == .success else {
            return Opening(.refused("it has no context menu"))
        }
        let opened = Menu(), before = popups(pid), answer = Answer()
        let callback: AXObserverCallback = { _, element, _, menu in Unmanaged<Menu>.fromOpaque(menu!).takeUnretainedValue().element = element }
        if AXObserverCreate(pid, callback, &made) == .success, let made {
            _ = meter.trip { AXObserverAddNotification(made, AXUIElementCreateApplication(pid), kAXMenuOpenedNotification as CFString, Unmanaged.passUnretained(opened).toOpaque()) }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(made), .defaultMode)
        }
        defer { if let made { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(made), .defaultMode) } }
        nonisolated(unsafe) let element = handle
        Thread.detachNewThread { answer.now = AXUIElementPerformAction(element, kAXShowMenuAction as CFString) }
        let start = DispatchTime.now().uptimeNanoseconds, end = start + UInt64(limit) * 1_000_000
        return withExtendedLifetime(opened) {
            while true {
                // Returns at once when there is no source to wait for.
                if CFRunLoopRunInMode(.defaultMode, 0.02, true) == .finished { usleep(20_000) }
                let said = answer.now.map(delivery)
                if case .refused? = said { return Opening(said!) }
                let seen = !popups(pid).subtracting(before).isEmpty
                if let menu = opened.element ?? (seen ? menu(around: handle, pid) : nil), !children(menu, role: "AXMenu").shown.isEmpty { return Opening(said ?? .done, menu: menu, seen: true) }
                // A call without an answer can still open a menu, so it is waited for as long as it may take.
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= end, said != nil || now >= end + UInt64(Budget().seconds * 1e9) { return Opening(said ?? .unknown, seen: seen) }
            }
        }
    }

    public func closeMenu(_ menu: AXUIElement) -> Bool {
        var pid = pid_t()
        guard AXUIElementGetPid(menu, &pid) == .success else { return true }
        _ = meter.trip { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
        for _ in 0..<25 { if popups(pid).isEmpty { return true }; usleep(20_000) }
        return false
    }

    /// The menus an app has on the screen, by their window numbers.
    private func popups(_ pid: pid_t) -> Set<Int> {
        let windows = meter.clock(\.system) { CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] }
        return Set(windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)), window[kCGWindowOwnerPID as String] as? pid_t == pid else { return nil }
            return window[kCGWindowNumber as String] as? Int
        })
    }

    /// An open menu is a child of the element, of something around it, or of the app.
    private func menu(around handle: AXUIElement, _ pid: pid_t) -> AXUIElement? {
        var places = [handle]
        while places.count < 20, let parent = attribute(places.last!, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() { places.append(parent as! AXUIElement) }
        for place in places + [AXUIElementCreateApplication(pid)] {
            if let menu = children(place, role: "").shown.first(where: { attribute($0, kAXRoleAttribute) as? String == kAXMenuRole }) { return menu }
        }
        return nil
    }

    private func settable(_ handle: AXUIElement, _ name: String) -> Bool {
        var yes: DarwinBoolean = false
        return meter.trip { AXUIElementIsAttributeSettable(handle, name as CFString, &yes) } == .success && yes.boolValue
    }

    /// Only the errors that say the element cannot do this prove that nothing happened.
    private func delivery(_ error: AXError) -> Delivery {
        switch error {
        case .success: .done
        case .actionUnsupported, .attributeUnsupported, .illegalArgument, .invalidUIElement, .notImplemented, .apiDisabled: .refused("the app turned it down")
        default: .unknown
        }
    }

    private final class Heard { var last = DispatchTime.now().uptimeNanoseconds, any = false }

    private static let changes = [
        kAXValueChangedNotification, kAXUIElementDestroyedNotification, kAXCreatedNotification, kAXLayoutChangedNotification, kAXTitleChangedNotification,
        kAXSelectedRowsChangedNotification, kAXSelectedChildrenChangedNotification, kAXRowCountChangedNotification, kAXFocusedUIElementChangedNotification,
        kAXWindowCreatedNotification, kAXSheetCreatedNotification, kAXFocusedWindowChangedNotification,
        kAXSelectedTextChangedNotification,
    ]

    /// Runs the step and waits until the app is quiet: no notification for 30 ms, and no longer than the step allows (R23).
    /// After posted events the first notification may take up to 300 ms, because posting says nothing about arriving.
    public func settled(_ handle: AXUIElement, late: Bool, limit: Int, _ body: () -> Delivery) -> Delivery {
        let ms: UInt64 = 1_000_000
        var pid = pid_t(), made: AXObserver?
        let heard = Heard()
        let callback: AXObserverCallback = { _, _, _, heard in
            let heard = Unmanaged<Heard>.fromOpaque(heard!).takeUnretainedValue()
            heard.last = DispatchTime.now().uptimeNanoseconds
            heard.any = true
        }
        guard AXUIElementGetPid(handle, &pid) == .success, AXObserverCreate(pid, callback, &made) == .success, let observer = made else {
            let result = body()
            usleep(late ? 300_000 : 100_000)     // deaf, so a fixed wait has to do
            return result
        }
        let app = AXUIElementCreateApplication(pid)
        for name in Self.changes where meter.trip({ AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(heard).toOpaque()) }) == .cannotComplete { break }
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        defer { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        let result = body()
        if case .refused = result { return result }
        let start = DispatchTime.now().uptimeNanoseconds
        heard.last = start
        heard.any = false
        meter.clock(\.settle) {
            while true {
                let now = DispatchTime.now().uptimeNanoseconds, end = min(heard.last + (late && !heard.any ? 300 : 30) * ms, start + UInt64(limit) * ms)
                if now >= end { break }
                CFRunLoopRunInMode(.defaultMode, Double(end - now) / 1e9, true)
            }
        }
        return withExtendedLifetime(heard) { result }
    }
}
