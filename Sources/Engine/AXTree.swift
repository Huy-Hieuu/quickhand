import ApplicationServices

/// The live tree. This file only reads, everything that changes an app is in AXHands.swift.
public final class AXTree: Tree {
    public private(set) var timeouts = 0
    public let meter = Meter()

    private static let first = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXSelectedAttribute, kAXExpandedAttribute, kAXPositionAttribute, kAXSizeAttribute,
    ] as CFArray

    /// Children taken from a container that cannot name its visible rows.
    private static let most = 500

    private var watcher: Watcher?

    /// `watching`: listen to apps, so that a read asks only for what changed. Off until X2 has shown that they report every change.
    public init(watching: Bool = false) {
        if watching { watcher = Watcher(meter) }
        // Set on the system-wide element, the timeout holds for every element this process uses.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Float(Budget().seconds))
    }

    public func changes(_ window: AXUIElement, since: Int?) -> Changes<AXUIElement>? {
        var pid = pid_t()
        guard let watcher, AXUIElementGetPid(window, &pid) == .success else { return nil }
        return watcher.changes(pid, since: since)
    }

    public func distrust(_ window: AXUIElement) {
        var pid = pid_t()
        if AXUIElementGetPid(window, &pid) == .success { watcher?.distrust(pid) }
    }

    public func look(_ handle: AXUIElement) -> Look { look(handle, []).0 }

    public func look(_ handle: AXUIElement, _ ahead: Ahead) -> (Look, Early<AXUIElement>) {
        var raw: CFArray?, early = Early<AXUIElement>()
        let names = ahead.isEmpty ? Self.first : Self.first as! [String] + (ahead.contains(.value) ? [kAXValueAttribute] : []) + (ahead.contains(.children) ? [kAXChildrenAttribute] : []) as CFArray
        switch meter.trip({ AXUIElementCopyMultipleAttributeValues(handle, names, AXCopyMultipleAttributeOptions(), &raw) }) {
        case .success: break
        case .cannotComplete: timeouts += 1; return (.noAnswer, early)
        default: return (.dead, early)
        }
        // A missing attribute comes back as an error value, which no cast below accepts.
        guard let v = raw as? [AnyObject], v.count == CFArrayGetCount(names), let role = v[0] as? String else { return (.dead, early) }
        var facts = Facts(role: role)
        facts.subrole = v[1] as? String ?? ""
        facts.title = v[2] as? String ?? ""
        facts.description = v[3] as? String ?? ""
        facts.identifier = v[4] as? String ?? ""
        facts.enabled = v[5] as? Bool ?? true
        facts.focused = v[6] as? Bool ?? false
        facts.selected = v[7] as? Bool ?? false
        facts.expanded = v[8] as? Bool
        var origin = CGPoint.zero, size = CGSize.zero
        if unpack(v[9], .cgPoint, &origin), unpack(v[10], .cgSize, &size) { facts.frame = CGRect(origin: origin, size: size) }
        if ahead.contains(.value) { early.value = .some(read(v[11])) }
        if ahead.contains(.children) {
            // shortcut: this answer has no limit, and the reader only asks for it where the last one was below it.
            let all = v[v.count - 1] as? [AXUIElement] ?? []
            early.children = (Array(all.prefix(Self.most)), all.count)
        }
        // An app that stalls in the middle marks the rest as not answered.
        for late in v[11...] where CFGetTypeID(late) == AXValueGetTypeID() {
            var error = AXError.success
            if AXValueGetValue(late as! AXValue, .axError, &error), error == .cannotComplete { timeouts += 1 }
        }
        return (.alive(facts), early)
    }

    private func unpack<T: BitwiseCopyable>(_ value: AnyObject, _ type: AXValueType, _ out: inout T) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(value as! AXValue, type, &out)
    }

    public func value(_ handle: AXUIElement) -> Value? { read(attribute(handle, kAXValueAttribute)) }

    private func read(_ value: AnyObject?) -> Value? {
        switch value {
        case let text as String: return .text(text)
        case let number as NSNumber: return .number(number.doubleValue)
        case let text as NSAttributedString: return .text(text.string)
        default: return nil
        }
    }

    public func label(for handle: AXUIElement) -> String {
        guard let other = attribute(handle, kAXTitleUIElementAttribute), CFGetTypeID(other) == AXUIElementGetTypeID() else { return "" }
        let label = other as! AXUIElement
        // Only from a plain text, so that no field's value is ever read this way.
        guard attribute(label, kAXRoleAttribute) as? String == kAXStaticTextRole else { return attribute(label, kAXTitleAttribute) as? String ?? "" }
        return attribute(label, kAXValueAttribute) as? String ?? ""
    }

    public func hint(_ handle: AXUIElement) -> String? { attribute(handle, kAXPlaceholderValueAttribute) as? String }

    public func shortcut(_ handle: AXUIElement) -> String? {
        guard let key = attribute(handle, kAXMenuItemCmdCharAttribute) as? String, !key.isEmpty, attribute(handle, kAXMenuItemCmdModifiersAttribute) as? Int == 0 else { return nil }
        return key.uppercased()
    }

    public func around(_ handle: AXUIElement) -> [String]? {
        var roles: [String] = [], at = handle
        for _ in 0..<100 {
            guard let parent = attribute(at, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            at = parent as! AXUIElement
            guard let role = attribute(at, kAXRoleAttribute) as? String else { return nil }
            roles.append(role)
            if role == kAXWindowRole || role == kAXSheetRole { return roles }
        }
        return nil
    }

    public func children(_ handle: AXUIElement, role: String) -> (shown: [AXUIElement], total: Int) {
        let (visible, all): (String?, String) = switch role {
        case "AXTable", "AXOutline": (kAXVisibleRowsAttribute, kAXRowsAttribute)
        case "AXList": (kAXVisibleChildrenAttribute, kAXChildrenAttribute)
        default: (nil, kAXChildrenAttribute)
        }
        if let visible, let shown = attribute(handle, visible) as? [AXUIElement], !shown.isEmpty {
            return (shown, max(shown.count, count(handle, all)))
        }
        var some: CFArray?
        guard answered(meter.trip { AXUIElementCopyAttributeValues(handle, kAXChildrenAttribute as CFString, 0, Self.most, &some) }),
              let shown = some as? [AXUIElement] else { return ([], 0) }
        return (shown, shown.count < Self.most ? shown.count : max(shown.count, count(handle, kAXChildrenAttribute)))
    }

    private func count(_ handle: AXUIElement, _ name: String) -> Int {
        var n: CFIndex = 0
        _ = answered(meter.trip { AXUIElementGetAttributeValueCount(handle, name as CFString, &n) })
        return n
    }

    func attribute(_ handle: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return answered(meter.trip { AXUIElementCopyAttributeValue(handle, name as CFString, &value) }) ? value : nil
    }

    private func answered(_ error: AXError) -> Bool {
        if error == .cannotComplete { timeouts += 1 }
        return error == .success
    }
}
