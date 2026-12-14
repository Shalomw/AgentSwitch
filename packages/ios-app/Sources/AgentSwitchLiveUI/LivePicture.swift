import CoreGraphics
import Foundation
import ImageIO

/// A member's picture for the Live Activity in the one form the widget extension is sure to draw (user #1418: on an
/// iPhone the lock screen card drew the members' pictures blank — a grey circle for a member, nothing for a room): 96 px
/// square, 8 bits a channel in sRGB, drawn at 3× (32 pt, never larger than where it goes). The app writes it so and the
/// widget reads it so again, whatever an earlier build wrote; a picture with nothing on it counts as none, so the face
/// is drawn instead.
public enum LivePicture {
    public static let pixels = 96
    public static let scale: CGFloat = 3

    /// `image` redrawn in the standard form; nil when every pixel is clear or it cannot be drawn.
    public static func standard(_ image: CGImage, pixels: Int = pixels) -> CGImage? {
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: pixels * pixels * 4)
        guard stride(from: 3, to: pixels * pixels * 4, by: 4).contains(where: { bytes[$0] != 0 }) else { return nil }
        return context.makeImage()
    }

    /// The picture in a file, in the standard form; nil where there is none, or nothing on it.
    public static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return standard(image)
    }

    /// `image` in the standard form as a PNG; nil when there is nothing on it.
    public static func png(_ image: CGImage) -> Data? {
        guard let drawn = standard(image) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, drawn, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
