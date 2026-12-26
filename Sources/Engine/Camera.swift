import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Takes the image of one window. The tests have one that draws.
public protocol Camera {
    /// Only asks, and never raises a prompt.
    var allowed: Bool { get }
    /// The whole window, also when others cover it. `frame` and `title` say which of the app's windows it is.
    func picture(of app: App, frame: CGRect, title: String) throws -> CGImage
}

public struct ScreenCamera: Camera {
    public init() {}
    public var allowed: Bool { CGPreflightScreenCaptureAccess() }

    public func picture(of app: App, frame: CGRect, title: String) throws -> CGImage {
        // Without the permission the calls below would ask the person for it.
        guard allowed else { throw Failure(.no_permission, "no Screen Recording permission") }
        _ = CGMainDisplayID()       // connects this process to the window server, which ScreenCaptureKit expects to be done
        let content: SCShareableContent = try Self.wait { done in SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false, completionHandler: done) }
        // No public call leads from an accessibility element to a window number, so the window is found by its app and place.
        var fitting = content.windows.filter { $0.owningApplication?.processID == app.pid && $0.windowLayer == 0 && Self.same($0.frame, frame) }
        if fitting.count > 1 { fitting = fitting.filter { $0.title == title } }
        guard fitting.count == 1 else {
            throw Failure(fitting.isEmpty ? .not_found : .ambiguous, fitting.isEmpty ? "the system has no image of this window, it may be minimized" : "\(fitting.count) windows with this title are at the same place")
        }
        let filter = SCContentFilter(desktopIndependentWindow: fitting[0]), settings = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        settings.width = Int(frame.width * scale)
        settings.height = Int(frame.height * scale)
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.ignoreGlobalClipSingleWindow = true
        // A panel on top of it can be another window with secrets of its own.
        settings.includeChildWindows = false
        return try Self.wait { done in SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings, completionHandler: done) }
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    private final class Box<T>: @unchecked Sendable { var value: T?, error: Error? }

    /// The engine answers one request at a time and waits, 5 s at most.
    private static func wait<T>(_ start: (@escaping @Sendable (T?, Error?) -> Void) -> Void) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        start { box.value = $0; box.error = $1; done.signal() }
        guard done.wait(timeout: .now() + 5) == .success else { throw Failure(.timeout, "the system gave no image within 5 seconds") }
        guard let value = box.value else { throw Failure(.not_found, "the system gave no image (\((box.error as NSError?)?.code ?? 0))") }
        return value
    }
}

extension Session {
    static var recordingPane: String { "System Settings > Privacy & Security > Screen & System Audio Recording" }

    /// An image of one window, or of the part of it that an element takes. For what the text does not say.
    func look(_ args: Arguments, _ client: String) throws -> Reply {
        try args.only(1, ["app", "window"])
        guard let camera, camera.allowed else {
            throw Failure(.no_permission, "look needs Screen Recording, everything else works without it. A person can switch it on: \(Self.recordingPane). Who has to be in the list: quickhand doctor")
        }
        try permitted()
        let window: T.Handle, note: String?
        if let ref = args.words.first {
            guard args["app"] == nil, args["window"] == nil else { throw Failure(.bad_request, "look takes a ref or --app, not both") }
            guard let its = reader.window(of: ref) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
            (window, note) = (its, nil)
        } else { (window, note) = try target(args) }
        let app = try inScope(window)
        // Text first, because it is smaller and has refs. A window that gives none can only be looked at.
        if args.words.isEmpty, shown[client]?[window] == nil, reader.read(window: window).lines.count > 1 {
            throw Failure(.refused, "this window can be read as text, so see it first, and look only when that is not enough")
        }

        /// Where the window, the part and the secrets are now.
        func places() throws -> (window: CGRect, title: String, region: CGRect, secrets: Secrets) {
            guard case .alive(let facts) = tree.look(window), let frame = facts.frame, frame.width >= 1, frame.height >= 1 else { throw Failure(.not_found, "the window is gone or has no place on the screen") }
            var region = frame
            if let ref = args.words.first {
                switch reader.resolve(ref) {
                case .found(_, _, let facts):
                    guard let its = facts.frame else { throw Failure(.not_found, "it does not say where it is") }
                    region = its
                case .stale(let lines): throw Failure(.stale, staleReason(ref, lines))
                case .unknown: throw Failure(.not_found, "no such ref, refs come from see and find")
                case .noAnswer: throw Failure(.app_not_responding, "the app did not answer, try again")
                }
            }
            return (frame, facts.title.isEmpty ? facts.description : facts.title, region, try secrets(in: window))
        }
        // Looked for before and after the image: only when nothing moved in between do the places belong to it.
        var before = try places()
        for _ in 0..<3 {
            let image = try camera.picture(of: app, frame: before.window, title: before.title)
            try permitted()
            let after = try places()
            guard after.window == before.window, after.region == before.region, after.secrets == before.secrets else { before = after; continue }
            let picture = try Picture(image, of: before.window, showing: before.region, covering: before.secrets.frames)
            var reply = Reply(ok: true, text: ["\(picture.width)x\(picture.height) \(picture.mime), \(picture.data.count) bytes, of \(args.words.first ?? "window") in \(quote(before.title)) (\(quote(app.name)))",
                                               "\(before.secrets.frames.count) fields blacked out", before.secrets.sheet ? "a sheet is open on this window and is not in the image" : nil,
                                               before.secrets.named == 0 ? "this window names no elements, so a secret in it could not be found and blacked out" : nil, note].compactMap { $0 }.joined(separator: "\n"))
            reply.image = picture
            return reply
        }
        throw Failure(.refused, "the window keeps moving, so it is not sure where its secret fields are, and there is no image")
    }

    struct Secrets: Equatable { var frames: [CGRect] = [], sheet = false, named = 0 }

    /// The frames of all that has to be blacked out: secure fields, fields the gate calls sensitive, and what belongs to an app that is never read.
    /// A walk of its own and not the lines of a read, which leave things out. Not finished means no image.
    private func secrets(in window: T.Handle) throws -> Secrets {
        let policy = try policy(), step = try Step.parse(["set", "-", ""])[0]
        let end = DispatchTime.now().uptimeNanoseconds + 3_000_000_000, timeouts = tree.timeouts
        var found = Secrets(), seen = Set<T.Handle>()
        let unfinished = Failure(.timeout, "the window is too large or too slow to find every secret field in it, so there is no image")
        func cover(_ frame: CGRect?) throws {
            guard let frame else { throw Failure(.refused, "a secret field does not say where it is, so there is no image") }
            if frame.width > 0 && frame.height > 0 { found.frames.append(frame) }
        }
        func visit(_ handle: T.Handle, _ depth: Int) throws {
            guard seen.insert(handle).inserted else { return }
            guard depth < 100, seen.count <= 5000, DispatchTime.now().uptimeNanoseconds < end else { throw unfinished }
            switch tree.look(handle) {
            case .dead: return
            case .noAnswer: throw unfinished
            case .alive(let facts):
                if let owner = desktop.owner(of: handle), policy.denies(owner) { return try cover(facts.frame) }
                if facts.role == "AXSheet" { found.sheet = true }
                // The buttons of a title bar are there in a window that is one big canvas, too.
                if let kind = Kind(facts), !kind.isContainer, !["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(facts.subrole) { found.named += 1 }
                if facts.subrole == "AXSecureTextField" { return try cover(facts.frame) }
                if Kind(facts) == .field {
                    let own = facts.title.isEmpty ? facts.description : facts.title
                    if policy.sensitive(step, Line(kind: .field, label: own.isEmpty ? tree.label(for: handle) : own), facts) != nil { return try cover(facts.frame) }
                }
                if ["AXStaticText", "AXImage"].contains(facts.role) { return }
                for child in tree.children(handle, role: facts.role).shown { try visit(child, depth + 1) }
            }
        }
        try visit(window, 0)
        if tree.timeouts > timeouts { throw unfinished }
        return found
    }
}
