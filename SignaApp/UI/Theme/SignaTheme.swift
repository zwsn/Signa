import SwiftUI

enum SignaTheme {
    // 15 V2 Color Sets (Day / Night / High-Contrast Day / High-Contrast Night)
    static let ink = Color("AccentColor")
    static let primaryCapsule = Color("PrimaryCapsule")
    static let onInk = Color("ContentOnInk")
    static let base = Color("SurfaceBase")
    static let group = Color("SurfaceGroup")
    static let tint = Color("SurfaceTint")
    static let primary = Color("ContentPrimary")
    static let secondary = Color("ContentSecondary")
    static let quiet = Color("ContentQuiet")
    static let pass = Color("SignalPass")
    static let passBg = Color("SignalPassBg")
    static let caution = Color("SignalCaution")
    static let cautionBg = Color("SignalCautionBg")
    static let block = Color("SignalBlock")
    static let blockBg = Color("SignalBlockBg")

    // V2 Geometry & Rhythm Tokens (DESIGN.md §5)
    static let outerPadding: CGFloat = 20
    static let cardInset: CGFloat = 14
    static let cardRadius: CGFloat = 23
    static let editorialRadius: CGFloat = 26
    static let sheetRadius: CGFloat = 34
    static let capsuleHeight: CGFloat = 54
    static let sourceRowHeight: CGFloat = 72
    static let appIconSize: CGFloat = 48
    static let minimumTarget: CGFloat = 44

    enum Motion {
        static func cardSpring(reduceMotion: Bool) -> Animation {
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.88)
        }

        static func selection(reduceMotion: Bool) -> Animation {
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.88)
        }

        static func hero(reduceMotion: Bool) -> Animation {
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.86)
        }

        static func stepPulse(reduceMotion: Bool) -> Animation {
            reduceMotion ? .easeOut(duration: 0.10) : .spring(response: 0.18, dampingFraction: 0.65)
        }
    }

    enum InkStroke {
        static func selection(reduceMotion: Bool) -> Animation {
            Motion.selection(reduceMotion: reduceMotion)
        }

        static func reveal(reduceMotion: Bool) -> AnyTransition {
            reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94))
        }
    }
}

extension Color {
    /// Parses `#RRGGBB` or `RRGGBB` strings (e.g., AltStore v2 `tintColor`) safely.
    init?(signaHex: String?) {
        guard let raw = signaHex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

/// Keeps punctuation in technical identifiers (domains, Bundle IDs, Team IDs, versions, hashes, error codes)
/// in logical LTR order inside RTL sentences. Never apply to natural-language prose.
struct LTRIsolated: View {
    let value: String
    var monospaced: Bool = true
    var singleLine: Bool = false
    var truncation: Text.TruncationMode = .tail

    init(
        _ value: String,
        monospaced: Bool = true,
        singleLine: Bool = false,
        truncation: Text.TruncationMode = .tail
    ) {
        self.value = value
        self.monospaced = monospaced
        self.singleLine = singleLine
        self.truncation = truncation
    }

    static func string(_ value: String) -> String {
        let clean = value.unicodeScalars.filter { !$0.properties.isBidiControl }
        return "\u{2066}" + String(clean) + "\u{2069}"
    }

    var body: some View {
        let base = Text(verbatim: Self.string(value))
        Group {
            if singleLine {
                base.lineLimit(1).truncationMode(truncation)
            } else {
                base.fixedSize(horizontal: false, vertical: true)
            }
        }
        .fontDesign(monospaced ? .monospaced : .default)
        .environment(\.layoutDirection, .leftToRight)
    }
}
