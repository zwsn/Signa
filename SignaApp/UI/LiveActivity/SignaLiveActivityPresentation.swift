import Foundation
import SignaCore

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

    enum AccentTone: Equatable { case cobalt, mint, block }

    let stage: Stage
    let progress: Double
    let phase: SigningPhase
    let isIndeterminate: Bool
    let isSourceDownload: Bool

    init(_ state: SignaLiveActivityState) {
        phase = state.phase
        isIndeterminate = state.isIndeterminate
        isSourceDownload = state.isSourceDownload
        progress = state.fractionCompleted.isFinite ? min(max(state.fractionCompleted, 0), 1) : 0
        if state.hasFailed {
            stage = .failed
        } else if state.phase == .download {
            stage = state.isVerified ? .downloadReady : .downloading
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
        case .ready, .serving: "Ready to install"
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
        case .sent, .transferred:
            "Check your Home Screen"
        case .failed:
            phase == .download ? "Open Signa to retry" : "Open Signa to review"
        }
    }

    var accentTone: AccentTone {
        switch stage {
        case .downloading, .working, .sent: .cobalt
        case .downloadReady, .ready, .serving, .transferred: .mint
        case .failed: .block
        }
    }

    var returnURL: URL? {
        let route: String
        switch stage {
        case .downloading:
            route = isSourceDownload ? "source-download" : "direct-download"
        case .downloadReady:
            route = "download-ready"
        case .failed:
            if phase == .download {
                route = isSourceDownload ? "source-download-failed" : "direct-download-failed"
            } else {
                route = "signing"
            }
        case .working, .ready, .serving, .sent, .transferred:
            route = "signing"
        }
        return URL(string: "signa://signing-activity?route=\(route)")
    }
}
