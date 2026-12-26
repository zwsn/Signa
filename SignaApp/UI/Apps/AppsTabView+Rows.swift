import SignaCore
import SwiftUI

extension AppsTabView {
    func appRow(_ app: ImportedAppItem) -> some View {
        AppRowView(
            app: app,
            onPrimaryAction: {
                if app.isSigned {
                    path.append(AppsDestination.install(app))
                } else {
                    path.append(AppsDestination.sign(app))
                }
            },
            onDelete: { pendingDeleteApp = app }
        )
        .padding(.horizontal, SignaTheme.outerPadding)
        .padding(.vertical, 5)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                pendingDeleteApp = app
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
        }
        .confirmationDialog(
            "Delete this app?",
            isPresented: Binding(
                get: { pendingDeleteApp?.id == app.id },
                set: { if !$0 && pendingDeleteApp?.id == app.id { pendingDeleteApp = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.removeApp(id: app.id)
                pendingDeleteApp = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteApp = nil
            }
        } message: {
            Text("This removes the IPA package from Signa.")
        }
    }

    func searchAppRow(_ app: ImportedAppItem) -> some View {
        AppRowView(
            app: app,
            onPrimaryAction: {
                if app.isSigned {
                    path.append(AppsDestination.install(app))
                } else {
                    path.append(AppsDestination.sign(app))
                }
            },
            onDelete: { pendingDeleteApp = app }
        )
        .confirmationDialog(
            "Delete this app?",
            isPresented: Binding(
                get: { pendingDeleteApp?.id == app.id },
                set: { if !$0 && pendingDeleteApp?.id == app.id { pendingDeleteApp = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.removeApp(id: app.id)
                pendingDeleteApp = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteApp = nil
            }
        } message: {
            Text("This removes the IPA package from Signa.")
        }
    }
}

/// V2.1 Inline Importing IPA Card (U03L / U03D):
/// Live streaming progress during copy/download; hides numeric readout during package inspection.
struct SignaImportingIPACard: View {
    let progress: IPAImportProgress
    let onCancel: () -> Void
    @State private var spinning = false
    @State private var sweepOffset: CGFloat = -0.35
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return f
    }()

    var body: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    thumbnailRing
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Importing IPA")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.primary)
                            .lineLimit(1)
                        LTRIsolated(progress.fileName, monospaced: true, singleLine: true, truncation: .middle)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if progress.canCancel {
                        Button("Cancel", action: onCancel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 6) {
                    HStack {
                        if progress.stage == .inspecting {
                            Text("Inspecting package…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SignaTheme.ink)
                            Spacer()
                        } else if let fraction = progress.fractionCompleted {
                            Text("\(Int((fraction * 100).rounded()))%")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(SignaTheme.ink)
                            Spacer()
                            LTRIsolated(
                                "\(Self.formatter.string(fromByteCount: progress.bytesCompleted)) / \(Self.formatter.string(fromByteCount: progress.totalBytesExpected))",
                                monospaced: false,
                                singleLine: true
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SignaTheme.secondary)
                        } else {
                            LTRIsolated(
                                Self.formatter.string(fromByteCount: progress.bytesCompleted),
                                monospaced: false,
                                singleLine: true
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SignaTheme.secondary)
                            Spacer()
                        }
                    }
                    progressBar
                }
            }
            .frame(minHeight: 87)
        }
    }

    private var thumbnailRing: some View {
        ZStack {
            Circle()
                .stroke(
                    SignaTheme.tint,
                    style: (reduceMotion && progress.fractionCompleted == nil)
                        ? StrokeStyle(lineWidth: 3, dash: [4, 4])
                        : StrokeStyle(lineWidth: 3)
                )
            if let fraction = progress.fractionCompleted {
                Circle()
                    .trim(from: 0, to: max(0.05, fraction))
                    .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else if !reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.30)
                    .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : -90))
                    .animation(.linear(duration: 1.75).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
                    .onDisappear { spinning = false }
            }
            Image("v2-app")
                .resizable()
                .scaledToFill()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
        }
        .frame(width: 54, height: 54)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if reduceMotion && progress.fractionCompleted == nil {
                    Capsule()
                        .stroke(SignaTheme.ink.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .frame(height: 6)
                } else {
                    Capsule()
                        .fill(SignaTheme.tint)
                        .frame(height: 6)
                    if let fraction = progress.fractionCompleted {
                        Capsule()
                            .fill(SignaTheme.ink)
                            .frame(width: max(6, geo.size.width * fraction), height: 6)
                    } else if !reduceMotion {
                        Capsule()
                            .fill(SignaTheme.ink)
                            .frame(width: max(36, geo.size.width * 0.34), height: 6)
                            .offset(x: geo.size.width * sweepOffset)
                            .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false), value: sweepOffset)
                            .onAppear { sweepOffset = 1.0 }
                            .onDisappear { sweepOffset = -0.35 }
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 6)
    }
}

enum AppsDestination: Hashable {
    case sign(ImportedAppItem)
    case install(ImportedAppItem)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.sign(let a), .sign(let b)), (.install(let a), .install(let b)):
            return a.id == b.id
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .sign(let app):
            hasher.combine(0)
            hasher.combine(app.id)
        case .install(let app):
            hasher.combine(1)
            hasher.combine(app.id)
        }
    }
}
