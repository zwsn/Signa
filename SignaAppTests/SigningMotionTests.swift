import SignaCore
import XCTest

final class SigningMotionTests: XCTestCase {
    private typealias Motion = SigningMotionMath

    private var running: SigningMotionGate {
        SigningMotionGate(
            phase: .sign, completed: false, isFailed: false, confirmCancel: false,
            sceneActive: true, isVisible: true, reduceMotion: false, isLowPowerMode: false
        )
    }

    func testClockRequiresEveryRunningCondition() {
        XCTAssertTrue(running.isRunning)
        let activePhases: Set<SigningPhase> = [.unpack, .prepare, .sign, .verify, .package]
        for phase in SigningPhase.allCases {
            var gate = running
            gate.phase = phase
            XCTAssertEqual(gate.isRunning, activePhases.contains(phase), "\(phase)")
            XCTAssertTrue(gate.allowsInterpolation)
        }
        let blockers: [WritableKeyPath<SigningMotionGate, Bool>] = [
            \.completed, \.isFailed, \.confirmCancel, \.sceneActive, \.isVisible, \.reduceMotion, \.isLowPowerMode
        ]
        for blocker in blockers {
            var gate = running
            gate[keyPath: blocker].toggle()
            XCTAssertFalse(gate.isRunning, "\(blocker)")
            XCTAssertEqual(gate.allowsInterpolation, !gate.reduceMotion && !gate.isLowPowerMode)
        }
    }

    func testFirstFrameIsVisibleAndResumeDoesNotReplayARipple() {
        let phase = Motion.phase(elapsed: 0)
        XCTAssertGreaterThan(phase, 0.18)
        XCTAssertLessThan(phase, 0.82)
        XCTAssertEqual(Motion.rippleOpacity(at: Motion.ripplePhase(phase)), 0)
        XCTAssertEqual(Motion.phase(elapsed: 1.60), phase, accuracy: 1e-12)
        XCTAssertEqual(Motion.phase(elapsed: 6.40), phase, accuracy: 1e-12)
        XCTAssertEqual(Motion.ripplePhase(0.75), 0, accuracy: 1e-12)
        XCTAssertEqual(Motion.ripplePhase(0.92), 0.17, accuracy: 1e-12)
        XCTAssertEqual(Motion.ripplePhase(0), 0.25, accuracy: 1e-12)
    }

    func testContinuousClockwiseTravelIsIndependentOfReportedWork() {
        let length = 2 * Double.pi * 112 * 0.62
        let start = Motion.phase(elapsed: 8)
        let moved = Motion.phase(elapsed: 8.24) - start
        XCTAssertEqual(moved * length, 65.4, accuracy: 0.1)
        XCTAssertEqual(Motion.phase(elapsed: 14.4), start, accuracy: 1e-12)
        // Cross several seams with one constant, positive increment.
        for tick in 1...640 {
            let now = Motion.phase(elapsed: Double(tick) / 100)
            let previous = Motion.phase(elapsed: Double(tick - 1) / 100)
            XCTAssertTrue((0..<1).contains(now))
            XCTAssertEqual(now - previous + (now < previous ? 1 : 0), 1.0 / 160, accuracy: 1e-12)
        }
    }

    func testPacketWrapsInsideTheMeasuredChannelWithNoDeadFrame() {
        XCTAssertEqual(Motion.coreLength * 2 * .pi * 112 * 0.62, 26.18, accuracy: 0.01)
        for tick in 0..<1000 {
            let phase = Double(tick) / 1000
            var length = 0.0
            var core = 0.0
            var pieces = 0
            Motion.forEachSpan(phase: phase) { origin, range in
                XCTAssertGreaterThanOrEqual(range.lowerBound, 0)
                XCTAssertLessThanOrEqual(range.upperBound, 1)
                XCTAssertGreaterThan(range.upperBound, range.lowerBound)
                length += range.upperBound - range.lowerBound
                let center = origin + Motion.packetLength / 2
                let left = max(range.lowerBound, center - Motion.coreLength / 2)
                let right = min(range.upperBound, center + Motion.coreLength / 2)
                core += max(0, right - left)
                pieces += 1
            }
            XCTAssertEqual(length, 0.36, accuracy: 1e-12)
            XCTAssertEqual(core, 0.06, accuracy: 1e-12)
            XCTAssertEqual(pieces, phase < 0.18 || phase > 0.82 ? 2 : 1)
        }
    }

    func testCapFeatherUsesAbsoluteDegreesEvenOnShortArcs() throws {
        XCTAssertTrue(Motion.featherStops(progress: 0).allSatisfy { $0.opacity == 0 })
        for p in [0.01, 0.48, 0.62, 0.73, 1.0] {
            let stops = Motion.featherStops(progress: p)
            XCTAssertEqual(stops.first?.position, 0)
            XCTAssertEqual(stops.last?.position, p)
            XCTAssertEqual(stops.first?.opacity, 0)
            XCTAssertEqual(stops.last?.opacity, 0)
            XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.position < $1.position })
            let left = try XCTUnwrap(stops.dropFirst().first)
            let right = try XCTUnwrap(stops.dropLast().last)
            XCTAssertEqual(left.position * 360, min(2.5, p * 180), accuracy: 1e-12)
            XCTAssertEqual((p - right.position) * 360, min(2.5, p * 180), accuracy: 1e-12)
            XCTAssertEqual(left.opacity, min(1, p * 180 / 2.5), accuracy: 1e-12)
            XCTAssertEqual(right.opacity, left.opacity)
        }
    }

    func testRippleKeyframesRestAndExpansion() {
        for (phase, alpha) in [(0.0, 0.0), (0.17, 0.96), (0.40, 0.93), (0.68, 0.56), (0.90, 0), (1, 0)] {
            XCTAssertEqual(Motion.rippleOpacity(at: phase), alpha, accuracy: 1e-12)
        }
        XCTAssertEqual(Motion.rippleDiameter(at: 0), 32.6)
        XCTAssertEqual(Motion.rippleDiameter(at: 1), 39)
        var previous = 32.6
        for tick in 0...100 {
            let t = Double(tick) / 100
            let diameter = Motion.rippleDiameter(at: t)
            XCTAssertTrue((previous...39).contains(diameter))
            previous = diameter
            let alpha = Motion.rippleOpacity(at: t)
            XCTAssertTrue((0...0.96).contains(alpha))
            if t >= 0.90 { XCTAssertEqual(alpha, 0) }
        }
    }
}
