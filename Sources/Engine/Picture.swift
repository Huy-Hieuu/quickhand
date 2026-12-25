import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image as it leaves the engine: cut to what was asked for, secrets blacked out, bounded in size.
public struct Picture: Codable, Equatable {
    public var data: Data, mime: String, width: Int, height: Int

    /// The longer side in pixels, and the bytes. In base64 it stays far below the longest message of the socket.
    static let longest = 1280.0, heaviest = 300_000

    init(data: Data, mime: String, width: Int, height: Int) { self.data = data; self.mime = mime; self.width = width; self.height = height }

    /// All frames in points on the screen. `image` shows `window` and nothing else.
    init(_ image: CGImage, of window: CGRect, showing region: CGRect, covering secrets: [CGRect]) throws {
        let region = region.intersection(window)
        guard region.width >= 1, region.height >= 1 else { throw Failure(.not_found, "it is not on the visible part of the window") }
        let sharp = Double(image.width) / window.width
        var scale = min(sharp, Self.longest / max(region.width, region.height))
        // Smaller and smaller until it fits. A picture of noise is the only thing that takes more than a few rounds.
        for _ in 0..<12 {
            let drawn = try Self.draw(image, window, region, secrets, scale)
            for (type, quality) in [(UTType.png, 1.0), (.jpeg, 0.8), (.jpeg, 0.5)] {
                let data = NSMutableData()
                guard let file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(file, drawn, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(file), data.length <= Self.heaviest else { continue }
                (self.data, mime, width, height) = (data as Data, type.preferredMIMEType!, drawn.width, drawn.height)
                return
            }
            scale *= 0.7
        }
        throw Failure(.refused, "the image cannot be made small enough")
    }

    private static func draw(_ image: CGImage, _ window: CGRect, _ region: CGRect, _ secrets: [CGRect], _ scale: Double) throws -> CGImage {
        let size = CGSize(width: max(1, (region.width * scale).rounded()), height: max(1, (region.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure(.refused, "no memory for the image") }
        let all = CGRect(origin: .zero, size: size)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(all)
        context.interpolationQuality = .high
        /// From the screen, whose y goes down, to the context, whose y goes up.
        func place(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - region.minX) * scale, y: size.height - (r.maxY - region.minY) * scale, width: r.width * scale, height: r.height * scale)
        }
        context.draw(image, in: place(window))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        // A little more than the field, for its frame and for the pixels that scaling mixes.
        for secret in secrets { context.fill(place(secret.insetBy(dx: -3, dy: -3)).integral) }
        guard let drawn = context.makeImage() else { throw Failure(.refused, "no memory for the image") }
        return drawn
    }
}
