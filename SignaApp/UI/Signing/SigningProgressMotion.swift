import SignaCore
import SwiftUI

/// Resolve both centers in one coordinate space without making the rail or
/// the meter depend on a timer, device width, layout direction or label height.
struct SigningMotionAnchors: PreferenceKey {
    var meter: Anchor<CGPoint>?
    var step: Anchor<CGPoint>?

    static var defaultValue: Self { Self() }

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.meter = next.meter ?? value.meter
        value.step = next.step ?? value.step
    }
}

struct SigningProgressMotion: View {
    nonisolated static let diameter: CGFloat = 224
    let anchors: SigningMotionAnchors
    let jobID: UUID
    let progress: Double
    let gate: SigningMotionGate

    var body: some View {
        GeometryReader { proxy in
            if let meter = anchors.meter {
                MeasuredSigningArc(
                    progress: progress, center: proxy[meter],
                    step: gate.isRunning ? anchors.step.map { proxy[$0] } : nil
                )
                .animation(gate.allowsInterpolation ? .easeOut(duration: 0.25) : nil, value: progress)
                // Drop an in-flight interpolation on a job change or motion restriction.
                .id(jobID)
                .id(gate.allowsInterpolation)
                .transition(.identity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MeasuredSigningArc: View, Animatable {
    var progress: Double
    let center: CGPoint
    let step: CGPoint?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(1, max(0, progress))
        let colors = SigningMotionColors(dark: scheme == .dark, increased: contrast == .increased)
        // Allow the stroke to extend outside the original 224 pt layout slot
        // without clipping the Canvas. The centerline is still at radius 112.
        let width: CGFloat = 14
        let size = SigningProgressMotion.diameter + width
        let circle = Circle().inset(by: width / 2)
        let arc = circle.trim(from: 0, to: p)
        ZStack {
            ZStack {
                circle.stroke(colors.track, lineWidth: width)
                arc.stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            .frame(width: size, height: size)
            .rotationEffect(.degrees(-90))
            .position(center)

            if let step {
                let strip = SigningSheen(progress: p, colors: colors)
                let feather = AngularGradient(
                    stops: SigningMotionMath.featherStops(progress: p).map {
                        .init(color: .white.opacity($0.opacity), location: $0.position)
                    },
                    center: .center
                )
                let mask = arc.stroke(feather, style: StrokeStyle(lineWidth: width, lineCap: .butt))
                SigningMotionClock { phase in
                    ZStack {
                        Canvas { context, size in
                            strip.draw(in: &context, size: size, phase: phase)
                        }
                        .mask(mask)
                        .frame(width: size, height: size)
                        .rotationEffect(.degrees(-90))
                        .position(center)

                        SigningRipple(phase: phase, color: colors.ripple)
                            .position(step)
                    }
                }
                .transition(.identity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        // Only the parent scalar interpolates. Never animate a second trim,
        // the mask, the phase wrap, or the removal of the timeline.
        .transaction { $0.animation = nil }
    }
}

/// Mounted only for an active sign pass. A new measurement changes the strip,
/// not this view's identity. Resuming creates a fresh epoch, not a catch-up tick.
private struct SigningMotionClock<Content: View>: View {
    @State private var origin = Date.now
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = max(0, context.date.timeIntervalSince(origin))
            content(SigningMotionMath.phase(elapsed: elapsed))
        }
    }
}

private struct SigningMotionColors {
    let dark: Bool
    let increased: Bool

    // SignaTheme.ink already has the four measured-arc variants.
    private static let lightTrack = Color(signaHex: "#8993AD") ?? SignaTheme.tint
    private static let darkTrack = Color(signaHex: "#405D8F") ?? SignaTheme.tint
    private static let ice = Color(signaHex: "#FBFFFF") ?? .white
    private static let cyan = Color(signaHex: "#78F6FD") ?? .white
    private static let frost = Color(signaHex: "#B6FDFF") ?? .white
    private static let navy = Color(signaHex: "#1853BA") ?? .blue
    private static let deepNavy = Color(signaHex: "#113D9A") ?? .blue
    private static let lightRipple = Color(signaHex: "#2447C5") ?? SignaTheme.ink
    private static let darkRipple = Color(signaHex: "#A5E8FF") ?? SignaTheme.ink

    var track: Color { increased ? (dark ? Self.darkTrack : Self.lightTrack) : SignaTheme.tint }
    var ripple: Color { dark ? Self.darkRipple : Self.lightRipple }
    var core: Color { dark || increased ? .white : Self.ice }
    var shoulder: Color {
        if dark { return increased ? Self.deepNavy : Self.navy }
        return increased ? .white.opacity(0.45) : Self.cyan
    }
    var inner: Color { dark && !increased ? Self.frost : shoulder }
}

private struct SigningSheen {
    private let degrees: Double
    private let packet: Path
    private let startHalf: Path
    private let endHalf: Path
    private let gradient: Gradient
    private let width: CGFloat

    init(progress: Double, colors: SigningMotionColors) {
        degrees = progress * 360
        width = colors.increased ? 9.5 : 10
        // Conic stops are full turns. Build the packet once per measured
        // fraction, then translate its origin along the channel on each tick.
        let span = SigningMotionMath.packetLength
        let diameter = SigningProgressMotion.diameter
        var path = Path()
        path.addArc(
            center: .zero, radius: diameter / 2, startAngle: .zero,
            endAngle: .degrees(span * degrees), clockwise: false
        )
        packet = path
        // A packet is shorter than half a circle. At a seam, these two
        // half-planes exclude the overflow of the other copy, even at p = 1.
        startHalf = Path(CGRect(x: -diameter, y: 0, width: 2 * diameter, height: diameter))
        endHalf = startHalf.applying(CGAffineTransform(rotationAngle: (2 * progress - 1) * .pi))

        let edge = (span - SigningMotionMath.coreLength) / 2
        let shoulder = colors.shoulder
        gradient = Gradient(stops: [
            .init(color: shoulder.opacity(0), location: 0),
            .init(color: shoulder, location: 0.065 * progress),
            .init(color: shoulder, location: 0.095 * progress),
            .init(color: colors.inner, location: 0.13 * progress),
            .init(color: colors.core, location: edge * progress),
            .init(color: colors.core, location: (span - edge) * progress),
            .init(color: colors.inner, location: (span - 0.13) * progress),
            .init(color: shoulder, location: (span - 0.095) * progress),
            .init(color: shoulder, location: (span - 0.065) * progress),
            .init(color: shoulder.opacity(0), location: span * progress)
        ])
    }

    func draw(in context: inout GraphicsContext, size: CGSize, phase: Double) {
        guard degrees > 0 else { return }
        context.translateBy(x: size.width / 2, y: size.height / 2)
        SigningMotionMath.forEachSpan(phase: phase) { origin, visible in
            var pass = context
            if visible.lowerBound == 0 { pass.clip(to: startHalf) }
            if visible.upperBound == 1 { pass.clip(to: endHalf) }
            pass.rotate(by: .degrees(origin * degrees))
            pass.stroke(packet, with: .conicGradient(gradient, center: .zero), lineWidth: width)
        }
    }
}

private struct SigningRipple: View {
    let phase: Double
    let color: Color

    var body: some View {
        let t = SigningMotionMath.ripplePhase(phase)
        Canvas { context, size in
            let stroke = 2.25
            let radius = (SigningMotionMath.rippleDiameter(at: t) - stroke) / 2
            let ring = CGRect(
                x: size.width / 2 - radius, y: size.height / 2 - radius,
                width: radius * 2, height: radius * 2
            )
            context.opacity = SigningMotionMath.rippleOpacity(at: t)
            context.stroke(Path(ellipseIn: ring), with: .color(color), lineWidth: stroke)
        }
        .frame(width: 40, height: 40)
    }
}

struct SigningPhaseRail: View {
    let activePhase: SigningPhase
    let completed: Bool
    let pulsingPhase: SigningPhase?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let phases: [SigningPhase] = [.unpack, .prepare, .sign, .verify, .package]
        return HStack(alignment: .top, spacing: 0) {
            ForEach(phases, id: \.self) { phase in
                let isDone = completed || phase.rawValue < activePhase.rawValue
                let isCurrent = !completed && phase == activePhase
                let isPulsing = pulsingPhase == phase
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(isDone ? SignaTheme.pass : (isCurrent ? SignaTheme.ink : SignaTheme.tint))
                            .frame(width: 28, height: 28)
                            .scaleEffect(isPulsing ? 1.12 : 1.0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        if isDone {
                            SignaGlyph(name: "check", size: 13)
                                .foregroundStyle(SignaTheme.onInk)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        } else {
                            Text(verbatim: "\(phase.rawValue)")
                                .font(.caption.bold())
                                .foregroundStyle(isCurrent ? SignaTheme.onInk : SignaTheme.quiet)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .anchorPreference(key: SigningMotionAnchors.self, value: .center) {
                        phase == .sign && isCurrent ? .init(step: $0) : .init()
                    }
                    Text(phase.shortLabel)
                        .font(.caption2.weight(isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? SignaTheme.primary : SignaTheme.quiet)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
    }
}

private extension SigningPhase {
    var shortLabel: LocalizedStringKey {
        switch self {
        case .download: "Download"
        case .unpack: "Unpack"
        case .prepare: "Prepare"
        case .sign: "Sign"
        case .verify: "Verify"
        case .package: "Package"
        case .install: "Install"
        }
    }
}
