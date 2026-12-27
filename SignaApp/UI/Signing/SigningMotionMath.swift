import SignaCore

struct SigningMotionGate {
    var phase: SigningPhase
    var completed: Bool
    var isFailed: Bool
    var confirmCancel: Bool
    var sceneActive: Bool
    var isVisible: Bool
    var reduceMotion: Bool
    var isLowPowerMode: Bool

    var allowsInterpolation: Bool { !reduceMotion && !isLowPowerMode }

    private static let runningPhases: Set<SigningPhase> = [.unpack, .prepare, .sign, .verify, .package]

    var isRunning: Bool {
        !completed && !isFailed && Self.runningPhases.contains(phase) && !confirmCancel
            && sceneActive && isVisible && allowsInterpolation
    }
}

enum SigningMotionMath {
    static let packetLength = 0.36
    static let coreLength = 0.06

    /// Start with the crest fully inside the channel and the outline at rest.
    /// Neither the reported sample nor its arrival time participates in this clock.
    static func phase(elapsed: Double) -> Double {
        (0.67 + elapsed / 1.60).truncatingRemainder(dividingBy: 1)
    }

    /// Coordinates are fractions of the *filled* arc. The packet's local origin
    /// can be outside the channel; only the visible part of each copy is drawn.
    static func forEachSpan(phase: Double, draw: (Double, Range<Double>) -> Void) {
        let start = phase - packetLength / 2
        let end = phase + packetLength / 2
        draw(start, max(0, start)..<min(1, end))
        let wrappedStart = start + 1
        if wrappedStart < 1 {
            draw(wrappedStart, wrappedStart..<1)
        } else if end > 1 {
            draw(start - 1, 0..<(end - 1))
        }
    }

    /// Gradient positions are turns of the full circle, not fractions of the
    /// packet. A very short arc has two overlapping fades and no opaque plateau.
    static func featherStops(progress: Double) -> [(position: Double, opacity: Double)] {
        guard progress > 0 else { return [(0, 0), (1, 0)] }
        let fade = 2.5 / 360
        if progress <= 2 * fade {
            return [(0, 0), (progress / 2, progress / (2 * fade)), (progress, 0)]
        }
        return [(0, 0), (fade, 1), (progress - fade, 1), (progress, 0)]
    }

    static func ripplePhase(_ phase: Double) -> Double {
        phase < 0.75 ? phase + 0.25 : phase - 0.75
    }

    static func rippleDiameter(at t: Double) -> Double {
        let remaining = 1 - t
        return 39 - (39 - 32.6) * remaining * remaining * remaining
    }

    private static let opacityKeys = [
        (0.0, 0.0), (0.17, 0.96), (0.40, 0.93), (0.68, 0.56), (0.90, 0.0)
    ]

    static func rippleOpacity(at t: Double) -> Double {
        for (a, b) in zip(opacityKeys, opacityKeys.dropFirst()) where t < b.0 {
            let u = (t - a.0) / (b.0 - a.0)
            return a.1 + (b.1 - a.1) * u
        }
        return 0
    }
}
