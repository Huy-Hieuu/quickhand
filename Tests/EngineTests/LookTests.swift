import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Engine

/// Draws the window as green, with red where the secrets are, at two pixels a point like a sharp display.
private final class FakeCamera: Camera {
    var allowed = true, shots = 0, secrets: [CGRect] = [], during: () -> Void = {}
    func picture(of app: App, frame: CGRect, title: String) throws -> CGImage {
        shots += 1
        let c = CGContext(data: nil, width: Int(frame.width * 2), height: Int(frame.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        for s in secrets { c.fill(CGRect(x: (s.minX - frame.minX) * 2, y: (frame.maxY - s.maxY) * 2, width: s.width * 2, height: s.height * 2)) }
        during()
        return c.makeImage()!
    }
}

/// How many pixels are mostly red, green and black.
private func colors(_ picture: Picture) -> (red: Int, green: Int, black: Int) {
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(picture.data as CFData, nil)!, 0, nil)!
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4), out = (red: 0, green: 0, black: 0)
    let c = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    for i in stride(from: 0, to: bytes.count, by: 4) {
        if bytes[i] > 60 { out.red += 1 } else if bytes[i + 1] > 128 { out.green += 1 } else if bytes[i + 1] < 30 { out.black += 1 }
    }
    return out
}

/// The invoice window at 100,50, with a passcode and a field that the gate calls sensitive.
private final class Studio {
    let d = Desk(), camera = FakeCamera(), pass: Int, order: Int, window: Int
    var t: FakeTree { d.i.t }
    init() {
        window = d.i.window
        let t = d.i.t
        pass = t.nodes.first { $0.value.facts.title == "Passcode" }!.key
        order = t.add("AXTextField", "Payment", value: .text("4111"), frame: CGRect(x: 120, y: 150, width: 100, height: 20))
        t.nodes[window]!.children.append(order)
        t.nodes[window]!.facts.frame = CGRect(x: 100, y: 50, width: 400, height: 300)
        t.nodes[pass]!.facts.frame = CGRect(x: 120, y: 100, width: 100, height: 20)
        t.nodes[d.i.amount]!.facts.frame = CGRect(x: 120, y: 70, width: 100, height: 20)
        camera.secrets = [t.nodes[pass]!.facts.frame!, t.nodes[order]!.facts.frame!]
        d.session.camera = camera
    }
    func ref(_ label: String) -> String { String(d.ask("find", label, "--app", "ledger").text.split(separator: " ")[0]) }
    func see() { _ = d.ask("see", "--app", "ledger") }
}

@Test func secretsAreBlackBeforeTheImageLeaves() throws {
    let s = Studio()
    s.see()
    let reply = s.d.ask("look", "--app", "ledger"), picture = try #require(reply.image)
    #expect(reply.ok && reply.text.hasPrefix("800x600 image/png, ") && reply.text.hasSuffix("of window in \"Invoice 0042\" (\"Ledger\")\n2 fields blacked out"), "\(reply.text)")
    let seen = colors(picture)
    #expect(seen.red == 0 && seen.green > 400_000 && 16_000...30_000 ~= seen.black, "\(seen)")
    // One element: a secret one is all black, another one has nothing black in it.
    let secret = colors(try #require(s.d.ask("look", s.ref("Passcode")).image)), open = colors(try #require(s.d.ask("look", s.ref("Amount")).image))
    #expect(secret.red + secret.green == 0 && secret.black == 200 * 40)
    #expect(open.red == 0 && open.black == 0 && open.green == 200 * 40)
    #expect(s.t.secureReads == 0 && s.t.did.isEmpty)
}

/// What the image could show and nobody could black out ends in no image at all.
@Test func inDoubtThereIsNoImage() {
    let cases: [(String, (Studio) -> Void)] = [
        ("no permission", { $0.camera.allowed = false }),
        ("no camera", { $0.d.session.camera = nil }),
        ("a secret without a place", { $0.t.nodes[$0.pass]!.facts.frame = nil }),
        ("no answer", { $0.t.silent = true }),
        ("locked", { $0.d.desktop.locked = true }),
        ("locked meanwhile", { s in s.camera.during = { s.d.desktop.locked = true } }),
        ("always moving", { s in s.camera.during = { s.t.nodes[s.pass]!.facts.frame!.origin.y += 5 } }),
        ("too many elements", { s in s.t.nodes[s.window]!.children += (0..<5001).map { _ in s.t.add("AXButton", "x") } }),
    ]
    for (name, change) in cases {
        let s = Studio()
        s.see()
        change(s)
        let reply = s.d.ask("look", "--app", "ledger")
        #expect(!reply.ok && reply.image == nil, "\(name): \(reply.text)")
    }
    let s = Studio()
    s.camera.allowed = false
    #expect(s.d.ask("look", "--app", "ledger").text.contains("System Settings > Privacy & Security > Screen & System Audio Recording"))
    #expect(s.camera.shots == 0)
}

/// It moved once: the image that belongs to the old places is thrown away.
@Test func anImageFromAnotherMomentIsTakenAgain() throws {
    let s = Studio()
    s.see()
    s.camera.during = { [unowned s] in
        guard s.camera.shots == 1 else { return }
        s.t.nodes[s.pass]!.facts.frame!.origin.y += 60
        s.camera.secrets[0].origin.y += 60
    }
    #expect(colors(try #require(s.d.ask("look", "--app", "ledger").image)).red == 0)
    #expect(s.camera.shots == 2)
}

@Test func textComesFirst() {
    let s = Studio()
    #expect(s.d.ask("look", "--app", "ledger").text.contains("see it first") && s.camera.shots == 0)
    // A window without elements has nothing to read.
    s.t.nodes[s.window]!.children = [s.t.add("AXGroup")]
    s.camera.secrets = []
    #expect(s.d.ask("look", "--app", "ledger").text.contains("names no elements, so a secret in it could not be found"))
    #expect(s.d.ask("look", "e1", "--app", "ledger").text.hasPrefix("bad_request") && s.d.ask("look", "e999").text.hasPrefix("not_found"))
}

@Test func anImageIsNeverLarge() throws {
    let frame = CGRect(x: 0, y: 0, width: 3000, height: 1000)
    let c = CGContext(data: nil, width: 3000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let plain = try Picture(c.makeImage()!, of: frame, showing: frame, covering: [])
    #expect(plain.width == 1280 && plain.height == 427 && plain.mime == "image/png")
    // Noise is what no format makes small.
    let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<(c.bytesPerRow * 1000) { bytes[i] = UInt8.random(in: 0...255) }
    let noise = try Picture(c.makeImage()!, of: frame, showing: frame, covering: [])
    #expect(noise.data.count <= Picture.heaviest && noise.width <= 1280)
    #expect(try JSONEncoder().encode(noise).count < 1 << 20)       // the longest message of the socket
}
