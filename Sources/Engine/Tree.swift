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

/// The app side of a read. The live one calls the Accessibility API, the tests use a tree in memory.
public protocol Tree {
    associatedtype Handle: Hashable
    /// Calls that got no answer in time, so a walk can say that it may have missed something (R15).
    var timeouts: Int { get }
    func look(_ handle: Handle) -> Look
    func value(_ handle: Handle) -> Value?
    /// Children on screen where the element can tell (tables, outlines, lists), else all, with the full count.
    func children(_ handle: Handle, role: String) -> (shown: [Handle], total: Int)
}
