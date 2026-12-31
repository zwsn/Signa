import Foundation
import os
import SignaCore
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Drives ActivityKit Live Activities with strict privacy (`SignaLiveActivityState`)
/// and graceful degradation when Live Activities are disabled or when
/// `SignaLiveActivity.appex` is stripped by explicit-profile sideloading.
/// All ActivityKit XPC calls execute FIFO on a background actor so `@MainActor` never stalls.
@MainActor
final class SignaLiveActivityController {
    #if canImport(ActivityKit) && os(iOS)
    private let worker = LiveActivityWorker()
    private var lastTask: Task<Void, Never>?
    #endif

    func sync(with snapshot: SigningJobSnapshot?) {
        guard let snapshot else {
            endImmediately()
            return
        }
        let state = SignaLiveActivityState(from: snapshot)
        let autoDismiss: TimeInterval? = {
            if snapshot.errorMessage != nil { return 15 }
            if state.transferCompleted { return 6 }
            return nil
        }()
        sync(state: state, jobID: snapshot.jobID, autoDismissAfterSeconds: autoDismiss)
    }

    func sync(
        state: SignaLiveActivityState,
        jobID: UUID,
        autoDismissAfterSeconds: TimeInterval? = nil
    ) {
        #if canImport(ActivityKit) && os(iOS)
        let previous = lastTask
        let worker = self.worker
        lastTask = Task.detached(priority: .utility) {
            await previous?.value
            await worker.sync(state: state, jobID: jobID, autoDismissAfterSeconds: autoDismissAfterSeconds)
        }
        #else
        _ = (state, jobID, autoDismissAfterSeconds)
        #endif
    }

    func endImmediately() {
        #if canImport(ActivityKit) && os(iOS)
        let previous = lastTask
        let worker = self.worker
        lastTask = Task.detached(priority: .utility) {
            await previous?.value
            await worker.endImmediately()
        }
        #endif
    }
}

#if canImport(ActivityKit) && os(iOS)
private actor LiveActivityWorker {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app",
        category: "LiveActivity"
    )
    private var currentActivityID: String?
    private var activeJobID: UUID?
    private var lastEmittedState: SignaLiveActivityState?
    private var lastUpdateDate: Date = .distantPast

    func sync(
        state: SignaLiveActivityState,
        jobID: UUID,
        autoDismissAfterSeconds: TimeInterval?
    ) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Self.logger.debug("Live Activities disabled by user or system.")
            return
        }

        let staleDate = Date().addingTimeInterval(240)

        if let autoDismissAfterSeconds {
            let dismissal = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(autoDismissAfterSeconds))
            let content = ActivityContent(state: state, staleDate: nil)
            if let targetID = currentActivityID, activeJobID == jobID {
                currentActivityID = nil
                activeJobID = nil
                lastEmittedState = nil
                await endActivity(id: targetID, content: content, dismissalPolicy: dismissal)
            } else {
                do {
                    let attributes = SignaSigningActivityAttributes(jobID: jobID)
                    let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
                    await activity.end(content, dismissalPolicy: dismissal)
                } catch {
                    Self.logger.error("Live Activity completion request failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }

        if currentActivityID == nil || activeJobID != jobID {
            let existing = Activity<SignaSigningActivityAttributes>.activities
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            let attributes = SignaSigningActivityAttributes(jobID: jobID)
            let content = ActivityContent(state: state, staleDate: staleDate)
            do {
                let activity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                currentActivityID = activity.id
                activeJobID = jobID
                lastEmittedState = state
                lastUpdateDate = Date()
            } catch {
                Self.logger.error("Live Activity request failed: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        guard let targetID = currentActivityID else { return }
        let now = Date()
        let shouldUpdate: Bool = {
            guard let last = lastEmittedState else { return true }
            if state.phase != last.phase
                || state.isVerified != last.isVerified
                || state.hasSignedPackage != last.hasSignedPackage
                || state.sentToiOS != last.sentToiOS
                || state.hasFailed != last.hasFailed
                || state.isIndeterminate != last.isIndeterminate
                || state.transferCompleted != last.transferCompleted
                || state.isSourceDownload != last.isSourceDownload {
                return true
            }
            if abs(state.fractionCompleted - last.fractionCompleted) >= 0.02 {
                return true
            }
            return now.timeIntervalSince(lastUpdateDate) >= 0.5
        }()

        guard shouldUpdate else { return }
        lastEmittedState = state
        lastUpdateDate = now
        let content = ActivityContent(state: state, staleDate: staleDate)
        await updateActivity(id: targetID, content: content)
    }

    func endImmediately() async {
        currentActivityID = nil
        activeJobID = nil
        lastEmittedState = nil
        let existing = Activity<SignaSigningActivityAttributes>.activities
        for activity in existing {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func updateActivity(
        id: String,
        content: ActivityContent<SignaLiveActivityState>
    ) async {
        guard let activity = Activity<SignaSigningActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        await activity.update(content)
    }

    private func endActivity(
        id: String,
        content: ActivityContent<SignaLiveActivityState>?,
        dismissalPolicy: ActivityUIDismissalPolicy
    ) async {
        guard let activity = Activity<SignaSigningActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        await activity.end(content, dismissalPolicy: dismissalPolicy)
    }
}
#endif
