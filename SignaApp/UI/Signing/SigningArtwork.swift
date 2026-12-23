import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct InkSample: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    private var luminance: Double {
        func linear(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: Self) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func tinted(by icon: Self, protecting foregrounds: [Self]) -> Self {
        let wash = Self(red: red * 0.94 + icon.red * 0.06,
                        green: green * 0.94 + icon.green * 0.06,
                        blue: blue * 0.94 + icon.blue * 0.06)
        return foregrounds.allSatisfy { wash.contrast(with: $0) >= 4.5 } ? wash : self
    }
}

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

    static func sample(_ data: Data) async -> InkSample? {
        guard let image = thumbnail(data, maxPixels: 48), let canvas = context(size: 1) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let rgba = canvas.data?.assumingMemoryBound(to: UInt8.self), rgba[3] > 16 else { return nil }
        let alpha = Double(rgba[3])
        return InkSample(red: Double(rgba[0]) / alpha, green: Double(rgba[1]) / alpha,
                         blue: Double(rgba[2]) / alpha)
    }
}

/// One opaque header row. Resolve all colors in the current sheet environment so
/// dark elevated backgrounds and increased-contrast assets stay in the calculation.
struct SigningHeaderTint: ViewModifier {
    let icon: Data?
    @Environment(\.self) private var environment
    @State private var sample: InkSample?

    private func rgb(_ color: Color) -> InkSample {
        let resolved = color.resolve(in: environment)
        return InkSample(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }

    private var background: Color {
        let base = Color(uiColor: .secondarySystemGroupedBackground)
        guard let sample else { return base }
        let foregrounds = [SignaTheme.primary, SignaTheme.secondary, SignaTheme.ink].map(rgb)
        let surface = rgb(base)
        let safeBase = foregrounds.allSatisfy { surface.contrast(with: $0) >= 4.5 }
            ? surface : rgb(SignaTheme.group)
        let tint = safeBase.tinted(by: sample, protecting: foregrounds)
        return Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue)
    }

    func body(content: Content) -> some View {
        content
            .listRowBackground(background)
            .task(id: icon) {
                sample = nil
                guard let icon else { return }
                let value = await SigningArtwork.sample(icon)
                if !Task.isCancelled { sample = value }
            }
    }
}
