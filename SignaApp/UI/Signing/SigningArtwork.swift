import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SigningArtwork {
    private static func thumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func context(size: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                         bytesPerRow: 4 * size, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    /// Export a bounded square PNG, not the original photo or its metadata.
    static func iconPNG(_ data: Data) async -> Data? {
        guard let image = thumbnail(data, maxPixels: 1024), let canvas = context(size: 1024),
              !Task.isCancelled else { return nil }
        let scale = 1024 / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: (1024 - width) / 2, y: (1024 - height) / 2,
                                      width: width, height: height))
        let output = NSMutableData()
        guard let result = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, result, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
