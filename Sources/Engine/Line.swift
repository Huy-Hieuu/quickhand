/// The roles the engine knows. A role is text from another app, so an unknown one is never printed (R12).
enum Kind: String {
    case window, sheet, group, list, row, tabs, toolbar
    case text, heading, image
    case button, checkbox, radio, popup, menubutton, link, slider, stepper, field, disclosure, menu, menuitem, progress

    init?(_ facts: Facts) {
        switch facts.role {
        case "AXWindow": self = .window
        case "AXSheet", "AXDrawer": self = .sheet
        case "AXTable", "AXOutline", "AXList", "AXGrid": self = .list
        case "AXRow": self = .row
        case "AXTabGroup": self = .tabs
        case "AXToolbar": self = .toolbar
        case "AXStaticText": self = .text
        case "AXHeading": self = .heading
        case "AXImage": self = .image
        case "AXButton": self = .button
        case "AXCheckBox": self = .checkbox
        case "AXRadioButton": self = .radio
        case "AXPopUpButton": self = .popup
        case "AXMenuButton": self = .menubutton
        case "AXLink": self = .link
        case "AXSlider": self = .slider
        case "AXIncrementor": self = .stepper
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField": self = .field
        case "AXDisclosureTriangle": self = .disclosure
        case "AXMenu": self = .menu
        case "AXMenuItem": self = .menuitem
        case "AXProgressIndicator": self = .progress
        case "AXGroup", "AXWebArea", "AXSplitGroup", "AXScrollArea", "AXCell", "AXLayoutArea", "AXBrowser": self = .group
        default: return nil
        }
    }

    var isContainer: Bool { [.window, .sheet, .group, .list, .row, .tabs, .toolbar, .menu].contains(self) }
    var isText: Bool { [.text, .heading].contains(self) }
    var hasValue: Bool { [.checkbox, .radio, .popup, .slider, .stepper, .field, .progress, .disclosure].contains(self) }
    /// Without a label of its own, the text inside is the label. Web buttons and links are built that way.
    var labelFromInside: Bool { [.button, .link, .menubutton, .menuitem, .row, .heading].contains(self) }
}

public struct Line: Equatable {
    public var ref = ""
    var kind: Kind
    var label: String
    /// The texts of a row, one per cell. Other elements have none.
    var cells: [String] = []
    var value: Value?
    var flags: [String] = []
    var total: Int?
    var shown = 0
    public var depth = 0

    init(kind: Kind, label: String) { self.kind = kind; self.label = label }

    /// The line without indentation, which is also what a diff compares. A plain text needs no role, so a line without one is a text.
    /// `role` decides for a line whose place says something else: a row under its list has none either.
    public func text(full: Bool = false, role: Bool? = nil) -> String {
        let limit = full ? Int.max : Line.limit
        var out = ref + (role ?? (kind != .text) ? " " + kind.rawValue : "")
        if cells.isEmpty { out += " " + quote(label, limit) } else { cells.forEach { out += " " + quote($0, limit) } }
        switch value {
        case .text(let text): out += " =" + quote(text, limit)
        case .number(let number) where kind == .checkbox || kind == .radio: out += number == 0 ? " =off" : number == 1 ? " =on" : " =mixed"
        case .number(let number): out += number == number.rounded() && abs(number) < 1e15 ? " =\(Int(number))" : " =\(number)"
        case nil: break
        }
        if let total { out += shown == total ? " \(total) rows" : " \(shown) of \(total) rows" }
        return flags.reduce(out) { $0 + " " + $1 }
    }

    public static let limit = 120
}

/// Text from another app, always inside quotes and never able to end them or to start a line (R12).
public func quote(_ text: String, _ limit: Int = Line.limit) -> String {
    var out = "\""
    var count = 0
    for scalar in text.unicodeScalars {
        if count == limit { return out + "\"...(\(text.unicodeScalars.count) characters)" }
        count += 1
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
            switch scalar.properties.generalCategory {
            // Control and format characters include the ones that reverse or hide text on a terminal.
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                // The joiner is what holds one emoji together, and it is harmless.
                if scalar == "\u{200D}" { out.unicodeScalars.append(scalar) } else { out += "\\u{\(String(scalar.value, radix: 16))}" }
            default: out.unicodeScalars.append(scalar)
            }
        }
    }
    return out + "\""
}
