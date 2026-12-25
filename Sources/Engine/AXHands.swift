import ApplicationServices

/// Rung 1: accessibility actions and attribute writes, and nothing else (R26). No event is posted and no app is activated.
extension AXTree {
    public func press(_ handle: AXUIElement) -> Delivery {
        var names: CFArray?
        guard AXUIElementCopyActionNames(handle, &names) == .success, let names = names as? [String] else { return .refused("it does not say what it can do") }
        // Not AXConfirm, which submits, and not AXShowMenu, which opens a menu on the screen.
        guard let action = [kAXPressAction, kAXPickAction].first(where: names.contains) else { return .refused("it has no press action") }
        return delivery(AXUIElementPerformAction(handle, action as CFString))
    }

    public func write(_ handle: AXUIElement, _ value: Value) -> Delivery {
        guard settable(handle, kAXValueAttribute) else { return .refused("its value cannot be written, and nothing else was tried") }
        return switch value {
        case .text(let text): delivery(AXUIElementSetAttributeValue(handle, kAXValueAttribute as CFString, text as CFString))
        case .number(let number): delivery(AXUIElementSetAttributeValue(handle, kAXValueAttribute as CFString, number as CFNumber))
        }
    }

    public func select(_ handle: AXUIElement) -> Delivery {
        // The list first, because writing there replaces the selection instead of adding to it.
        if let list = attribute(handle, kAXParentAttribute), CFGetTypeID(list) == AXUIElementGetTypeID() {
            let list = list as! AXUIElement
            if settable(list, kAXSelectedRowsAttribute) { return delivery(AXUIElementSetAttributeValue(list, kAXSelectedRowsAttribute as CFString, [handle] as CFArray)) }
        }
        guard settable(handle, kAXSelectedAttribute) else { return .refused("it cannot be selected") }
        return delivery(AXUIElementSetAttributeValue(handle, kAXSelectedAttribute as CFString, kCFBooleanTrue))
    }

    private func settable(_ handle: AXUIElement, _ name: String) -> Bool {
        var yes: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(handle, name as CFString, &yes) == .success && yes.boolValue
    }

    /// Only the errors that say the element cannot do this prove that nothing happened.
    private func delivery(_ error: AXError) -> Delivery {
        switch error {
        case .success: .done
        case .actionUnsupported, .attributeUnsupported, .illegalArgument, .invalidUIElement, .notImplemented, .apiDisabled: .refused("the app turned it down")
        default: .unknown
        }
    }

    private final class Heard { var last = DispatchTime.now().uptimeNanoseconds }

    private static let changes = [
        kAXValueChangedNotification, kAXUIElementDestroyedNotification, kAXCreatedNotification, kAXLayoutChangedNotification, kAXTitleChangedNotification,
        kAXSelectedRowsChangedNotification, kAXSelectedChildrenChangedNotification, kAXRowCountChangedNotification, kAXFocusedUIElementChangedNotification,
        kAXWindowCreatedNotification, kAXSheetCreatedNotification, kAXFocusedWindowChangedNotification,
    ]

    /// Runs the step and waits until the app is quiet: no notification for 30 ms, at most 1.5 s (R23).
    public func settled(_ window: AXUIElement, _ body: () -> Delivery) -> Delivery {
        let ms: UInt64 = 1_000_000
        var pid = pid_t(), made: AXObserver?
        let heard = Heard()
        let callback: AXObserverCallback = { _, _, _, heard in Unmanaged<Heard>.fromOpaque(heard!).takeUnretainedValue().last = DispatchTime.now().uptimeNanoseconds }
        guard AXUIElementGetPid(window, &pid) == .success, AXObserverCreate(pid, callback, &made) == .success, let observer = made else {
            let result = body()
            usleep(100_000)     // deaf, so a fixed wait has to do
            return result
        }
        let app = AXUIElementCreateApplication(pid)
        for name in Self.changes where AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(heard).toOpaque()) == .cannotComplete { break }
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        defer { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        let result = body()
        if case .refused = result { return result }
        let start = DispatchTime.now().uptimeNanoseconds
        heard.last = start
        while true {
            let now = DispatchTime.now().uptimeNanoseconds, end = min(heard.last + 30 * ms, start + 1500 * ms)
            if now >= end { break }
            CFRunLoopRunInMode(.defaultMode, Double(end - now) / 1e9, true)
        }
        return withExtendedLifetime(heard) { result }
    }
}
