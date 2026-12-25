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

    public init() {
        // Set on the system-wide element, the timeout holds for every element this process uses.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Float(Budget().seconds))
    }

    public func look(_ handle: AXUIElement) -> Look {
        var raw: CFArray?
        switch meter.trip({ AXUIElementCopyMultipleAttributeValues(handle, Self.first, AXCopyMultipleAttributeOptions(), &raw) }) {
        case .success: break
        case .cannotComplete: timeouts += 1; return .noAnswer
        default: return .dead
        }
        // A missing attribute comes back as an error value, which no cast below accepts.
        guard let v = raw as? [AnyObject], v.count == 11, let role = v[0] as? String else { return .dead }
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
        return .alive(facts)
    }

    private func unpack<T: BitwiseCopyable>(_ value: AnyObject, _ type: AXValueType, _ out: inout T) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(value as! AXValue, type, &out)
    }

    public func value(_ handle: AXUIElement) -> Value? {
        switch attribute(handle, kAXValueAttribute) {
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
