import SignaCore
import SwiftUI

/// Shared with the WidgetKit extension (`SignaLiveActivity`).
/// Zero pen/nib imagery anywhere — uses the exact B1 Baby Seal monochrome silhouette (`mark.svg`).
/// Zero sensitive identifiers (app name, bundle ID, team ID, UDID, URL, token) ever appear here.
enum SignaLiveActivityViews {
    static func compactLeading(_ state: SignaLiveActivityState, limited: Bool = false) -> some View {
        let item = ActivityPresentation(state)
        return BabySealBadge(size: limited ? 18 : 20, tint: item.islandInk)
            .accessibilityLabel(Text(item.title))
    }

    static func compactTrailing(_ state: SignaLiveActivityState, limited: Bool = false) -> some View {
        let item = ActivityPresentation(state)
        return ViewThatFits(in: .horizontal) {
            if !limited {
                if item.stage == .working(.verify), let passed = state.verificationPassedCount, let total = state.verificationTotalCount {
                    Text("\(passed)/\(total)")
                        .font(.caption.bold())
                        .monospacedDigit()
                        .fixedSize()
                } else if item.showsProgress {
                    ActivityPercent(value: item.progress)
                        .font(.caption.bold())
                        .fixedSize()
                } else {
                    Text(item.compactLabel)
                        .font(.caption2.bold())
                        .lineLimit(1)
                }
            }
            ActivityRingGlyph(item: item, diameter: limited ? 18 : 22)
        }
        .foregroundStyle(item.islandInk)
    }

    static func minimal(_ state: SignaLiveActivityState) -> some View {
        let item = ActivityPresentation(state)
        return ZStack {
            if item.showsProgress {
                Circle().stroke(item.islandInk.opacity(0.28), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.08, item.progress))
                    .stroke(item.islandInk, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle().stroke(item.islandInk.opacity(0.85), lineWidth: 1.8)
            }
            BabySealBadge(size: 13, tint: item.islandInk)
        }
        .frame(width: 24, height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.title))
    }

    static func expanded(_ state: SignaLiveActivityState) -> some View {
        ActivityBanner(item: ActivityPresentation(state), state: state, onIsland: true)
    }

    static func lockScreen(_ state: SignaLiveActivityState) -> some View {
        ActivityBanner(item: ActivityPresentation(state), state: state, onIsland: false)
    }
}

/// Exact monochrome B1 Baby Seal silhouette (`Design/V2Assets/vectors/mark.svg`, even-odd cutout).
struct BabySealMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100.0
        var path = Path()

        // Outer capsule body (rotated 27° around origin, centered at 53, 44).
        path.move(to: CGPoint(x: 0, y: -34.8))
        path.addCurve(to: CGPoint(x: -36.8, y: 7.8), control1: CGPoint(x: -23.2, y: -34.8), control2: CGPoint(x: -36.8, y: -15.3))
        path.addCurve(to: CGPoint(x: 0, y: 46.4), control1: CGPoint(x: -36.8, y: 31.9), control2: CGPoint(x: -27.6, y: 46.4))
        path.addCurve(to: CGPoint(x: 36.8, y: 7.8), control1: CGPoint(x: 27.6, y: 46.4), control2: CGPoint(x: 36.8, y: 31.9))
        path.addCurve(to: CGPoint(x: 0, y: -34.8), control1: CGPoint(x: 36.8, y: -15.3), control2: CGPoint(x: 23.2, y: -34.8))
        path.closeSubpath()

        // Eyes
        path.addEllipse(in: CGRect(x: -17.94, y: -11.74, width: 8.68, height: 8.68))
        path.addEllipse(in: CGRect(x: 9.26, y: -11.74, width: 8.68, height: 8.68))
        // Oval nose
        path.addEllipse(in: CGRect(x: -4.52, y: -4.40, width: 9.04, height: 6.24))

        // Shallow W-shaped snout
        path.move(to: CGPoint(x: -14, y: 4.2))
        path.addCurve(to: CGPoint(x: -10.15, y: 4.25), control1: CGPoint(x: -13.65, y: 2.05), control2: CGPoint(x: -10.3, y: 1.97))
        path.addCurve(to: CGPoint(x: -1.75, y: 5.7), control1: CGPoint(x: -9.72, y: 8.56), control2: CGPoint(x: -4.33, y: 9.12))
        path.addQuadCurve(to: CGPoint(x: 1.75, y: 5.7), control: CGPoint(x: 0, y: 3.32))
        path.addCurve(to: CGPoint(x: 10.15, y: 4.25), control1: CGPoint(x: 4.33, y: 9.12), control2: CGPoint(x: 9.72, y: 8.56))
        path.addCurve(to: CGPoint(x: 14, y: 4.2), control1: CGPoint(x: 10.3, y: 1.97), control2: CGPoint(x: 13.65, y: 2.05))
        path.addCurve(to: CGPoint(x: 0, y: 10.1), control1: CGPoint(x: 13.9, y: 11.54), control2: CGPoint(x: 5.73, y: 14.6))
        path.addCurve(to: CGPoint(x: -14, y: 4.2), control1: CGPoint(x: -5.73, y: 14.6), control2: CGPoint(x: -13.9, y: 11.54))
        path.closeSubpath()

        // Left tucked flipper arc
        path.move(to: CGPoint(x: -24.5, y: 19.3))
        path.addCurve(to: CGPoint(x: -20.55, y: 18.7), control1: CGPoint(x: -24.9, y: 17), control2: CGPoint(x: -21.5, y: 16.3))
        path.addCurve(to: CGPoint(x: -13.6, y: 18.15), control1: CGPoint(x: -15.5, y: 29.3), control2: CGPoint(x: -4.75, y: 27.6))
        path.addCurve(to: CGPoint(x: -10.2, y: 15.76), control1: CGPoint(x: -15.3, y: 15.85), control2: CGPoint(x: -12.55, y: 13.6))
        path.addCurve(to: CGPoint(x: -24.5, y: 19.3), control1: CGPoint(x: 3.37, y: 32.08), control2: CGPoint(x: -18.21, y: 37.72))
        path.closeSubpath()

        // Right tucked flipper arc
        path.move(to: CGPoint(x: 24.5, y: 19.3))
        path.addCurve(to: CGPoint(x: 20.55, y: 18.7), control1: CGPoint(x: 24.9, y: 17), control2: CGPoint(x: 21.5, y: 16.3))
        path.addCurve(to: CGPoint(x: 13.6, y: 18.15), control1: CGPoint(x: 15.5, y: 29.3), control2: CGPoint(x: 4.75, y: 27.6))
        path.addCurve(to: CGPoint(x: 10.2, y: 15.76), control1: CGPoint(x: 15.3, y: 15.85), control2: CGPoint(x: 12.55, y: 13.6))
        path.addCurve(to: CGPoint(x: 24.5, y: 19.3), control1: CGPoint(x: -3.37, y: 32.08), control2: CGPoint(x: 18.21, y: 37.72))
        path.closeSubpath()

        var transform = CGAffineTransform.identity
        transform = transform.translatedBy(x: rect.minX + 53 * scale, y: rect.minY + 44 * scale)
        transform = transform.rotated(by: 27 * .pi / 180)
        transform = transform.scaledBy(x: 1.08 * scale, y: 1.08 * scale)
        return path.applying(transform)
    }
}

private struct BabySealBadge: View {
    let size: CGFloat
    let tint: Color

    var body: some View {
        BabySealMarkShape()
            .fill(tint, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

extension SigningPhase {
    var signaTitle: LocalizedStringResource {
        switch self {
        case .download: "Downloading"
        case .unpack: "Unpacking"
        case .prepare: "Preparing"
        case .sign: "Signing"
        case .verify: "Verifying"
        case .package: "Packaging"
        case .install: "Local transfer"
        }
    }
}

struct ActivityPresentation {
    enum Stage: Equatable {
        case downloading, downloadReady, working(SigningPhase), ready, serving, sent, transferred, failed
    }

    let stage: Stage
    let progress: Double
    let phase: SigningPhase
    let isIndeterminate: Bool

    init(_ state: SignaLiveActivityState) {
        phase = state.phase
        isIndeterminate = state.isIndeterminate
        progress = state.fractionCompleted.isFinite ? min(max(state.fractionCompleted, 0), 1) : 0
        if state.phase == .download {
            if state.hasFailed {
                stage = .failed
            } else if state.isVerified {
                stage = .downloadReady
            } else {
                stage = .downloading
            }
        } else if state.hasFailed {
            stage = .failed
        } else if state.phase == .install {
            if !state.isVerified || !state.hasSignedPackage || state.transportUsed != .localZeroUpload {
                stage = .failed
            } else if state.transferCompleted {
                stage = .transferred
            } else {
                stage = state.sentToiOS ? .sent : .serving
            }
        } else if state.phase == .package, state.isVerified, state.hasSignedPackage {
            stage = .ready
        } else {
            stage = .working(state.phase)
        }
    }

    var showsProgress: Bool {
        switch stage {
        case .downloading: !isIndeterminate
        case .working: true
        case .downloadReady, .ready, .serving, .sent, .transferred, .failed: false
        }
    }

    var title: LocalizedStringResource {
        switch stage {
        case .downloading: "Downloading"
        case .downloadReady: "Added to Library"
        case .working(let p): p.signaTitle
        case .ready: "Ready to install"
        case .serving: "Ready to install"
        case .sent: "Sent to iOS"
        case .transferred: "Sent to Home Screen"
        case .failed: phase == .download ? "Download failed" : "Verification failed"
        }
    }

    var compactLabel: LocalizedStringResource {
        switch stage {
        case .downloading: "Download"
        case .downloadReady: "Saved"
        case .ready, .serving: "Ready"
        case .sent: "Sent"
        case .transferred: "Done"
        case .failed: "Check"
        case .working: "Working"
        }
    }

    var subtitle: LocalizedStringResource {
        switch stage {
        case .downloading:
            isIndeterminate ? "Downloading package…" : "Saving to Library"
        case .downloadReady:
            "Open Signa to sign"
        case .working(let p):
            LocalizedStringResource("Step \(min(max(p.rawValue, 1), 5)) of 5")
        case .ready, .serving:
            "Open Signa to continue"
        case .sent:
            "Check your Home Screen"
        case .transferred:
            "Check your Home Screen"
        case .failed:
            phase == .download ? "Open Signa to retry" : "Open Signa to review"
        }
    }

    var islandInk: Color {
        switch stage {
        case .downloadReady, .ready, .serving, .transferred:
            Color(red: 0.51, green: 0.90, blue: 0.76) // V2 Mint
        case .failed:
            Color(red: 1.0, green: 0.68, blue: 0.73)  // V2 Block Night
        default:
            Color(red: 0.65, green: 0.76, blue: 1.0)  // V2 Cobalt Night
        }
    }
}

private struct ActivityRingGlyph: View {
    let item: ActivityPresentation
    let diameter: CGFloat

    var body: some View {
        ZStack {
            if item.showsProgress {
                Circle().stroke(lineWidth: 2).opacity(0.28)
                Circle()
                    .trim(from: 0, to: max(0.08, item.progress))
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle().fill(item.islandInk.opacity(0.22))
                Image(systemName: item.stage == .sent ? "arrow.forward" : (item.stage == .failed ? "exclamationmark" : "checkmark"))
                    .font(.system(size: diameter * 0.45, weight: .bold))
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

private struct ActivityPercent: View {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(value, format: .percent.precision(.fractionLength(0)))
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(reduceMotion ? .identity : .numericText(value: value))
    }
}

private struct ActivityBanner: View {
    let item: ActivityPresentation
    let state: SignaLiveActivityState
    let onIsland: Bool
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.redactionReasons) private var redaction
    @Environment(\.colorScheme) private var scheme

    private var hideDetails: Bool { dimmed || redaction.contains(.privacy) }

    private var accent: Color {
        if onIsland || scheme == .dark { return item.islandInk }
        switch item.stage {
        case .ready, .serving:
            return Color(red: 0.03, green: 0.41, blue: 0.33)
        case .failed:
            return Color(red: 0.68, green: 0.15, blue: 0.23)
        default:
            return Color(red: 0.14, green: 0.28, blue: 0.77)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accent.opacity(0.14))
                        .frame(width: 40, height: 40)
                    BabySealBadge(size: 24, tint: accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(hideDetails ? LocalizedStringResource("Open Signa for details") : item.title)
                        .font(.headline)
                        .lineLimit(1)
                    if !hideDetails {
                        Text(item.subtitle)
                            .font(.caption)
                            .opacity(0.76)
                    } else {
                        Text(verbatim: "Signa")
                            .font(.caption)
                            .opacity(0.72)
                    }
                }
                Spacer(minLength: 4)
                if !hideDetails {
                    if item.stage == .working(.verify), let passed = state.verificationPassedCount, let total = state.verificationTotalCount {
                        Text("\(passed)/\(total)")
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(accent)
                    } else if item.showsProgress {
                        ActivityPercent(value: item.progress)
                            .font(.headline)
                            .foregroundStyle(accent)
                    } else if item.stage == .downloading && item.isIndeterminate {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .foregroundStyle(accent)
                    } else {
                        Image(systemName: item.stage == .sent ? "arrow.forward.circle.fill" : (item.stage == .failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill"))
                            .font(.title3)
                            .foregroundStyle(accent)
                    }
                }
            }

            if !hideDetails && item.showsProgress {
                GeometryReader { proxy in
                    Capsule()
                        .fill(accent.opacity(0.20))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(accent)
                                .frame(width: proxy.size.width * item.progress)
                        }
                }
                .frame(height: 5)
            }
        }
        .padding(.horizontal, onIsland ? 6 : 16)
        .padding(.vertical, onIsland ? 6 : 14)
        .frame(minHeight: onIsland ? 64 : 82)
        .accessibilityElement(children: .combine)
    }
}
