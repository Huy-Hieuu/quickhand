import CoreGraphics

/// What the first call on an element returns. The value is left out on purpose:
/// role and subrole have to be known before a value may be read, because a secure field's value never is (R14).
public struct Facts {
    public var role: String
    public var subrole = ""
    public var title = ""
    public var description = ""
    public var identifier = ""
    public var enabled = true
    public var focused = false
    public var selected = false
    public var expanded: Bool?
    public var frame: CGRect?

    public init(role: String) { self.role = role }
}

public enum Look {
    case alive(Facts)
    case dead
    /// The app did not answer in time. Not the same as dead: the element may well exist.
    case noAnswer
}

public enum Value: Equatable {
    case text(String)
    case number(Double)
}

/// What to ask for together with the facts, to save a round trip each.
public struct Ahead: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let value = Ahead(rawValue: 1), children = Ahead(rawValue: 2)

    /// What may be asked for before the role is known for sure, going by an earlier role.
    /// Never the value of an element that takes text, because it may be secure by now (R14).
    /// Never the children of a list, because that would be every row and not only the visible ones.
    static func allowed(_ role: String) -> Ahead {
        switch role {
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField": .children
        case "AXTable", "AXOutline", "AXList", "AXGrid": .value
        default: [.value, .children]
        }
    }
}

/// The answers to `Ahead`. Nil means not asked, so the caller asks.
public struct Early<Handle> {
    public var value: Value??
    public var children: (shown: [Handle], total: Int)?
    public init() {}
}

/// What came of asking for a context menu. An app can say yes and show none, so the answer and the menu are two things.
public struct Opening<Handle> {
    public var delivery: Delivery, menu: Handle?
    /// A menu is on the screen, also when what is in it cannot be found.
    public var seen: Bool
    public init(_ delivery: Delivery, menu: Handle? = nil, seen: Bool = false) { self.delivery = delivery; self.menu = menu; self.seen = seen }
}

/// The app side of a read. The live one calls the Accessibility API, the tests use a tree in memory.
public protocol Tree {
    associatedtype Handle: Hashable
    /// Calls that got no answer in time, so a walk can say that it may have missed something (R15).
    var timeouts: Int { get }
    func look(_ handle: Handle) -> Look
    /// The same look, with more asked in the same call.
    func look(_ handle: Handle, _ ahead: Ahead) -> (Look, Early<Handle>)
    func value(_ handle: Handle) -> Value?
    /// The text of the element that labels this one, for a control that has no label itself. Empty when there is none.
    func label(for handle: Handle) -> String
    /// Children on screen where the element can tell (tables, outlines, lists), else all, with the full count.
    func children(_ handle: Handle, role: String) -> (shown: [Handle], total: Int)

    /// The roles of everything around an element, the nearest first, up to its window. Nil when that cannot be told.
    func around(_ handle: Handle) -> [String]?

    /// The hint that an empty field shows, nil without one.
    func hint(_ handle: Handle) -> String?

    /// The key of a menu item that goes with cmd alone, such as "V". Nil without one.
    func shortcut(_ handle: Handle) -> String?

    /// What the app reported since a point in its log, nil when nobody listens to it. `since` nil asks for the point only.
    func changes(_ window: Handle, since: Int?) -> Changes<Handle>?
    /// The app left out a change. Nobody listens to it any more.
    func distrust(_ window: Handle)

    /// The element's default action, once.
    func press(_ handle: Handle) -> Delivery
    func write(_ handle: Handle, _ value: Value) -> Delivery
    /// Makes a row the only selected one.
    func select(_ handle: Handle) -> Delivery
    /// Puts a text in at the cursor, or at the end when the element does not have the focus. Never over a text that is there.
    func insert(_ handle: Handle, _ text: String) -> Delivery
    func focus(_ handle: Handle) -> Delivery
    /// Asks an element once for its context menu, and looks for the menu for up to `limit` milliseconds.
    func openMenu(_ handle: Handle, limit: Int) -> Opening<Handle>
    /// Closes an open menu without choosing. False when it is still there.
    func closeMenu(_ menu: Handle) -> Bool
    /// Puts the cursor behind the text. False when that cannot be done.
    func cursorToEnd(_ handle: Handle) -> Bool
    var canPost: Bool { get }
    /// Key events to the process of an element. They reach whatever has the focus there.
    func post(_ keys: [Key], _ handle: Handle) -> Delivery
    /// Scrolls the area that holds an element by whole pages.
    func scroll(_ handle: Handle, _ direction: String, _ pages: Int) -> Delivery
    /// Runs one of the calls above and returns when the app has come to rest, or after `limit` milliseconds.
    /// `late`: the call returns before the app has seen it, so the first sign of it is waited for.
    func settled(_ handle: Handle, late: Bool, limit: Int, _ body: () -> Delivery) -> Delivery
}

public extension Tree {
    func changes(_ window: Handle, since: Int?) -> Changes<Handle>? { nil }
    func distrust(_ window: Handle) {}
}
