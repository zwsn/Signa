import SignaCore
import SwiftUI
import UserNotifications

/// First-launch V2 onboarding flow: F01 Permissions Warm-Up -> F02 Purchased Choice -> F03–F06 Connect or F07 Import/Skip.
struct OnboardingFlowView: View {
    @Environment(SignaAppViewModel.self) private var model
    @State private var path: [Step] = []
    @State private var requestingPermissions = false

    private enum Step: Hashable {
        case purchasedChoice
        case connectOrder
        case bringYourOwn
    }

    var body: some View {
        NavigationStack(path: $path) {
            permissionsStep
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .purchasedChoice:
                        purchasedStep
                    case .connectOrder:
                        ConnectOrderView {
                            model.completeOnboarding()
                        }
                    case .bringYourOwn:
                        bringYourOwnStep
                    }
                }
        }
        .interactiveDismissDisabled()
        .onChange(of: model.pendingProviderDeepLink, initial: true) { _, newLink in
            if newLink != nil && path.last != .connectOrder {
                path.append(.connectOrder)
            }
        }
    }

    private var permissionsStep: some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 24) {
                Spacer(minLength: 8)
                Image("v2-welcome")
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("Welcome to Signa")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(SignaTheme.primary)
                        .multilineTextAlignment(.center)
                    Text("Before we start, here’s what Signa may ask for — and why.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    permissionRow(
                        asset: "v2-bell",
                        title: "Notifications",
                        detail: "Optional alerts for signing and background downloads."
                    )
                    permissionRow(
                        asset: "v2-network",
                        title: "Local Network",
                        detail: "Requested on install to hand signed apps directly to iOS."
                    )
                    permissionRow(
                        asset: "v2-lens",
                        title: "Camera",
                        detail: "Only requested when you choose to scan a sync QR code."
                    )
                }

                Spacer(minLength: 8)

                Button {
                    guard !requestingPermissions else { return }
                    requestingPermissions = true
                    Task { @MainActor in
                        _ = try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .badge, .sound])
                        requestingPermissions = false
                        path.append(.purchasedChoice)
                    }
                } label: {
                    if requestingPermissions {
                        ProgressView().tint(SignaTheme.onInk)
                    } else {
                        Text("Continue")
                    }
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
            }
            .padding(.horizontal, SignaTheme.outerPadding)
            .padding(.bottom, 20)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func permissionRow(asset: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        SignaCard(cornerRadius: 20, padding: 12) {
            HStack(spacing: 12) {
                Image(asset)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SignaTheme.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(SignaTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var purchasedStep: some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 22) {
                Spacer(minLength: 6)
                Image("v2-purchased")
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 208)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("Have you purchased a UDIDSign certificate?")
                        .font(.title.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .multilineTextAlignment(.center)
                    Text("Signa works with UDIDSign orders or any .p12 and provisioning profile you own.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    Button {
                        path.append(.connectOrder)
                    } label: {
                        choiceCard(
                            title: "Yes, I purchased",
                            detail: "Bind your order and pull your certificate automatically.",
                            icon: "key",
                            emphasized: true
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        path.append(.bringYourOwn)
                    } label: {
                        choiceCard(
                            title: "No, I’ll use my own",
                            detail: "Import your own files or ZIP, or skip for now.",
                            icon: "files",
                            emphasized: false
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 8)
            }
            .padding(.horizontal, SignaTheme.outerPadding)
            .padding(.bottom, 20)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choiceCard(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        icon: String,
        emphasized: Bool
    ) -> some View {
        SignaCard(
            cornerRadius: 22,
            padding: 16,
            backgroundColor: emphasized ? SignaTheme.tint : SignaTheme.group,
            strokeColor: emphasized ? SignaTheme.ink.opacity(0.45) : nil
        ) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(emphasized ? SignaTheme.ink : SignaTheme.tint)
                        .frame(width: 44, height: 44)
                    SignaGlyph(name: icon, size: 20)
                        .foregroundStyle(emphasized ? SignaTheme.onInk : SignaTheme.ink)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                SignaGlyph(name: "next", size: 16, mirrorsInRTL: true)
                    .foregroundStyle(emphasized ? SignaTheme.ink : SignaTheme.quiet)
            }
            .frame(minHeight: 52)
        }
    }

    private var bringYourOwnStep: some View {
        OnboardingImportOrSkipView {
            model.completeOnboarding()
        }
    }
}

private struct OnboardingImportOrSkipView: View {
    let onDone: () -> Void
    @State private var showingImport = false

    var body: some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 22) {
                Spacer(minLength: 8)
                Image("v2-manual")
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("Import your certificate now?")
                        .font(.title.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .multilineTextAlignment(.center)
                    Text("Bring a .p12 file with matching .mobileprovision profiles, or a single ZIP archive.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                Spacer(minLength: 8)

                VStack(spacing: 12) {
                    Button {
                        showingImport = true
                    } label: {
                        Text("Import Files or ZIP")
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                    Button(action: onDone) {
                        Text("Skip to Signa")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, SignaTheme.outerPadding)
            .padding(.bottom, 20)
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingImport) {
            CertificateImportSheet(onImported: {
                showingImport = false
                onDone()
            })
        }
    }
}
