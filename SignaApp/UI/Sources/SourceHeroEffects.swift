import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
#if canImport(UIKit)
import UIKit

/// Pure CoreImage precomputation helpers for UI V2.5 Source Detail hero plates.
/// Runs off the main actor when source artwork changes or appearance updates so scrolling stays 120Hz-ready.
enum SourceHeroImageProcessor {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    nonisolated static func makeAmbientIconBloom(from image: UIImage) -> UIImage? {
        let targetSide: CGFloat = 240
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let normalized = UIGraphicsImageRenderer(size: CGSize(width: targetSide, height: targetSide), format: format).image { _ in
            let size = image.size
            guard size.width > 0, size.height > 0 else { return }
            let fillScale = max(targetSide / size.width, targetSide / size.height)
            let drawW = size.width * fillScale
            let drawH = size.height * fillScale
            let originX = (targetSide - drawW) / 2
            let originY = (targetSide - drawH) / 2
            image.draw(in: CGRect(x: originX, y: originY, width: drawW, height: drawH))
        }
        guard let cg = normalized.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        let extent = input.extent

        let saturation = CIFilter.colorControls()
        saturation.inputImage = input.clampedToExtent()
        saturation.saturation = 1.32
        guard let saturated = saturation.outputImage else { return nil }

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = saturated
        blur.radius = 29
        guard let blurred = blur.outputImage else { return nil }

        // Slight ~1.15x center crop avoids any soft outer border falloff.
        let cropRect = extent.insetBy(dx: 16, dy: 16)
        guard let outputCG = ciContext.createCGImage(blurred, from: cropRect) else { return nil }
        return UIImage(cgImage: outputCG)
    }

    nonisolated static func makeBlurredHeaderPlate(from image: UIImage) -> UIImage? {
        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let maxSide: CGFloat = 480
        let ratio = min(1, maxSide / max(srcSize.width, srcSize.height))
        let targetSize = CGSize(
            width: max(1, (srcSize.width * ratio).rounded()),
            height: max(1, (srcSize.height * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let cg = normalized.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        let extent = input.extent

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = input.clampedToExtent()
        blur.radius = 10
        guard let blurred = blur.outputImage,
              let outputCG = ciContext.createCGImage(blurred, from: extent)
        else {
            return nil
        }
        return UIImage(cgImage: outputCG)
    }
}

/// Strictly isolated observable chrome state read ONLY by the floating top bar,
/// preventing scroll offset changes from invalidating the main ScrollView or app rows.
@MainActor
@Observable
final class SourceDetailChromeState {
    var topScrimProgress: CGFloat = 0
    var compactProgress: CGFloat = 0
    var titleExtraHeight: CGFloat = 0

    func update(displacementY: CGFloat, isSearching: Bool, reduceMotion: Bool) {
        let scrollUp = max(0, -displacementY)

        let compactStart: CGFloat = 132 + titleExtraHeight
        let rawCompact = min(max((scrollUp - compactStart) / 20, 0), 1)
        let nextCompact: CGFloat = reduceMotion ? (scrollUp >= compactStart + 10 ? 1 : 0) : rawCompact
        let nextScrim: CGFloat = reduceMotion ? nextCompact : min(max((scrollUp - 33) / 95, 0), 1)

        if shouldUpdate(current: compactProgress, next: nextCompact) {
            compactProgress = nextCompact
        }
        if shouldUpdate(current: topScrimProgress, next: nextScrim) {
            topScrimProgress = nextScrim
        }
    }

    private func shouldUpdate(current: CGFloat, next: CGFloat) -> Bool {
        if current == next { return false }
        if next == 0 || next == 1 { return true }
        return abs(current - next) > 0.004
    }
}

/// Editorial ambient mesh / radial wash used when neither headerURL nor iconURL is available (S25-Hero 1C).
struct SourceAmbientTintMeshView: View {
    let tintHex: String?
    let scheme: ColorScheme

    var body: some View {
        let palette = resolvedPalette
        ZStack {
            if #available(iOS 18, *) {
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        [0.0, 0.0], [0.5, 0.0], [1.0, 0.0],
                        [0.0, 0.48], [0.54, 0.42], [1.0, 0.52],
                        [0.0, 1.0], [0.5, 1.0], [1.0, 1.0],
                    ],
                    colors: palette
                )
            } else {
                ZStack {
                    palette[8]
                    RadialGradient(
                        colors: [palette[0], palette[0].opacity(0)],
                        center: .topLeading,
                        startRadius: 10,
                        endRadius: 280
                    )
                    RadialGradient(
                        colors: [palette[4], palette[4].opacity(0)],
                        center: .center,
                        startRadius: 8,
                        endRadius: 240
                    )
                    RadialGradient(
                        colors: [palette[2], palette[2].opacity(0)],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 260
                    )
                }
            }

            Color.clear
                .overlay {
                    Image("v2-wallet-tide")
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .opacity(scheme == .dark ? 0.14 : 0.10)
                .blendMode(scheme == .dark ? .plusLighter : .multiply)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }

    private var resolvedPalette: [Color] {
        let primaryRGB = Self.sRGB(fromHex: tintHex) ?? (0.082, 0.345, 0.749) // Signa Cobalt #1558BF
        let secondaryRGB: (Double, Double, Double) = tintHex == nil
            ? (0.165, 0.651, 0.604) // Signa Mint #2AA69A
            : Self.shiftHueSlightly(primaryRGB)
        let baseRGB: (Double, Double, Double) = scheme == .dark
            ? (0.043, 0.071, 0.141) // #0B1224
            : (0.949, 0.961, 0.984) // #F2F5FB

        if scheme == .dark {
            return [
                Self.mix(primaryRGB, baseRGB, amount: 0.34),
                Self.mix(secondaryRGB, baseRGB, amount: 0.44),
                Self.mix(primaryRGB, baseRGB, amount: 0.56),
                Self.mix(secondaryRGB, baseRGB, amount: 0.52),
                Self.mix(primaryRGB, secondaryRGB, amount: 0.42).mapToColor(mixedWith: baseRGB, amount: 0.28),
                Self.mix(primaryRGB, baseRGB, amount: 0.62),
                Self.mix(baseRGB, primaryRGB, amount: 0.22),
                Self.mix(baseRGB, secondaryRGB, amount: 0.18),
                Self.color(baseRGB),
            ]
        } else {
            return [
                Self.mix(primaryRGB, baseRGB, amount: 0.46),
                Self.mix(secondaryRGB, baseRGB, amount: 0.56),
                Self.mix(primaryRGB, baseRGB, amount: 0.68),
                Self.mix(secondaryRGB, baseRGB, amount: 0.62),
                Self.mix(primaryRGB, secondaryRGB, amount: 0.40).mapToColor(mixedWith: baseRGB, amount: 0.42),
                Self.mix(primaryRGB, baseRGB, amount: 0.76),
                Self.mix(baseRGB, primaryRGB, amount: 0.16),
                Self.mix(baseRGB, secondaryRGB, amount: 0.12),
                Self.color(baseRGB),
            ]
        }
    }

    private static func sRGB(fromHex hex: String?) -> (Double, Double, Double)? {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF) / 255.0,
            Double((value >> 8) & 0xFF) / 255.0,
            Double(value & 0xFF) / 255.0
        )
    }

    private static func shiftHueSlightly(_ rgb: (Double, Double, Double)) -> (Double, Double, Double) {
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let shifted = (h + 0.08).truncatingRemainder(dividingBy: 1.0)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var bl: CGFloat = 0
        UIColor(hue: shifted, saturation: max(0.38, min(0.85, s)), brightness: max(0.45, min(0.92, b)), alpha: 1)
            .getRed(&r, green: &g, blue: &bl, alpha: &a)
        return (Double(r), Double(g), Double(bl))
    }

    private static func mix(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        amount: Double
    ) -> Color {
        let t = max(0, min(1, amount))
        return Color(
            .sRGB,
            red: a.0 + (b.0 - a.0) * t,
            green: a.1 + (b.1 - a.1) * t,
            blue: a.2 + (b.2 - a.2) * t,
            opacity: 1
        )
    }

    private static func mix(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        amount: Double
    ) -> RGBPair {
        let t = max(0, min(1, amount))
        return RGBPair(
            r: a.0 + (b.0 - a.0) * t,
            g: a.1 + (b.1 - a.1) * t,
            b: a.2 + (b.2 - a.2) * t
        )
    }

    private static func color(_ c: (Double, Double, Double)) -> Color {
        Color(.sRGB, red: c.0, green: c.1, blue: c.2, opacity: 1)
    }

    private struct RGBPair {
        let r: Double
        let g: Double
        let b: Double

        func mapToColor(mixedWith target: (Double, Double, Double), amount: Double) -> Color {
            let t = max(0, min(1, amount))
            return Color(
                .sRGB,
                red: r + (target.0 - r) * t,
                green: g + (target.1 - g) * t,
                blue: b + (target.2 - b) * t,
                opacity: 1
            )
        }
    }
}

/// UI V2.5 Source Detail hero header (S25-Hero 1A/1B/1C + S25-Motion 2A/2B/2D).
/// Keeps every scroll transform local to `.visualEffect` directly on untransformed children
/// so pull-down sticky stretch and -0.35x parallax blur stay strictly synchronized without layout churn.
struct SourceDetailHeroArtwork: View {
    let headerImage: UIImage?
    let blurredHeaderImage: UIImage?
    let ambientBloomImage: UIImage?
    let tintHex: String?
    let scrollCoordinateSpace: String
    let reduceMotion: Bool
    let scheme: ColorScheme

    private var restHeight: CGFloat {
        headerImage != nil ? 196 : 180
    }

    var body: some View {
        let height = restHeight
        let spaceName = scrollCoordinateSpace
        let isReduced = reduceMotion

        ZStack(alignment: .bottom) {
            if isReduced {
                reduceMotionUnderfill
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .visualEffect { content, proxy in
                        let minY: CGFloat = proxy.frame(in: .named(spaceName)).minY
                        let pull: CGFloat = max(0, minY)
                        let scaleY: CGFloat = pull > 0 ? (height + pull) / height : 1
                        return content
                            .scaleEffect(x: 1, y: scaleY, anchor: .top)
                            .offset(y: -pull)
                    }
            }

            ambientBackdropLayer(height: height)
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipped()
                .visualEffect { content, proxy in
                    let minY: CGFloat = proxy.frame(in: .named(spaceName)).minY
                    let pull: CGFloat = max(0, minY)
                    let scrollUp: CGFloat = max(0, -minY)
                    let scale: CGFloat = (!isReduced && pull > 0) ? (height + pull) / height : 1
                    let yOffset: CGFloat = pull > 0 ? -pull : (isReduced ? 0 : scrollUp * 0.65)
                    return content
                        .scaleEffect(x: scale, y: scale, anchor: .top)
                        .offset(y: yOffset)
                }

            if let headerImage {
                Color.clear
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        Image(uiImage: headerImage)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
                    .visualEffect { content, proxy in
                        let minY: CGFloat = proxy.frame(in: .named(spaceName)).minY
                        let pull: CGFloat = max(0, minY)
                        let scrollUp: CGFloat = max(0, -minY)
                        let scale: CGFloat = (!isReduced && pull > 0) ? (height + pull) / height : 1
                        let yOffset: CGFloat = pull > 0 ? -pull : (isReduced ? 0 : scrollUp * 0.65)
                        return content
                            .scaleEffect(x: scale, y: scale, anchor: .top)
                            .offset(y: yOffset)
                    }

                if !isReduced, let blurredHeaderImage {
                    Color.clear
                        .frame(height: height)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            Image(uiImage: blurredHeaderImage)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                        .visualEffect { content, proxy in
                            let minY: CGFloat = proxy.frame(in: .named(spaceName)).minY
                            let pull: CGFloat = max(0, minY)
                            let scrollUp: CGFloat = max(0, -minY)
                            let scale: CGFloat = pull > 0 ? (height + pull) / height : 1
                            let yOffset: CGFloat = pull > 0 ? -pull : scrollUp * 0.65
                            let blurMix: Double = Double(min(max((scrollUp - 3) / 105, 0), 1))
                            return content
                                .opacity(blurMix)
                                .scaleEffect(x: scale, y: scale, anchor: .top)
                                .offset(y: yOffset)
                        }
                }
            }

            if !isReduced {
                SignaTheme.base
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .visualEffect { content, proxy in
                        let minY: CGFloat = proxy.frame(in: .named(spaceName)).minY
                        let pull: CGFloat = max(0, minY)
                        let scrollUp: CGFloat = max(0, -minY)
                        let scale: CGFloat = pull > 0 ? (height + pull) / height : 1
                        let yOffset: CGFloat = pull > 0 ? -pull : scrollUp * 0.65
                        let veil: Double = Double(min(max((scrollUp - 18) / 134, 0), 1)) * 0.72
                        return content
                            .opacity(veil)
                            .scaleEffect(x: scale, y: scale, anchor: .top)
                            .offset(y: yOffset)
                    }
                    .allowsHitTesting(false)
            }

            // 80 pt dissolve always rides 1:1 with the hero bottom edge into SignaTheme.base.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: SignaTheme.base.opacity(0.62), location: 0.55),
                    .init(color: SignaTheme.base, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 80)
            .allowsHitTesting(false)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ambientBackdropLayer(height: CGFloat) -> some View {
        if let ambientBloomImage {
            ZStack {
                Color.clear
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        Image(uiImage: ambientBloomImage)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                SignaTheme.base
                    .opacity(scheme == .dark ? 0.34 : 0.28)
                Color.clear
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        Image("v2-wallet-tide")
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .opacity(scheme == .dark ? 0.15 : 0.11)
                    .blendMode(scheme == .dark ? .plusLighter : .multiply)
            }
        } else {
            SourceAmbientTintMeshView(tintHex: tintHex, scheme: scheme)
        }
    }

    @ViewBuilder
    private var reduceMotionUnderfill: some View {
        if let ambientBloomImage {
            Color.clear
                .overlay {
                    Image(uiImage: ambientBloomImage)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .opacity(scheme == .dark ? 0.72 : 0.8)
        } else {
            SourceAmbientTintMeshView(tintHex: tintHex, scheme: scheme)
        }
    }
}
#endif
