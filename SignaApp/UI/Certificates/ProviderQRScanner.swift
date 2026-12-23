import AVFoundation
import PhotosUI
import SignaCore
import SwiftUI
import Vision
import VisionKit
#if canImport(UIKit)
import UIKit
#endif

enum ProviderQRDecodeError: Error, Equatable {
    case noCodeFound
    case multipleCodesFound
    case invalidLink

    var localizedMessage: LocalizedStringKey {
        switch self {
        case .noCodeFound:
            "No QR code found in that image."
        case .multipleCodesFound:
            "Multiple QR codes found. Choose an image with one code."
        case .invalidLink:
            "Choose or scan a single valid Signa sync QR code."
        }
    }
}

/// The camera and Photos paths only produce an offer. Neither can redeem it.
enum ProviderQR {
    static func parse(_ value: String?) throws -> CertSyncDeepLink {
        guard let value, let url = URL(string: value) else {
            throw ProviderQRDecodeError.invalidLink
        }
        do {
            return try CertSyncProviderClient.parseDeepLink(url)
        } catch {
            throw ProviderQRDecodeError.invalidLink
        }
    }

    static func readImage(_ data: Data) async throws -> CertSyncDeepLink {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(data: data, options: [:]).perform([request])
        guard let results = request.results, !results.isEmpty else {
            throw ProviderQRDecodeError.noCodeFound
        }
        guard results.count == 1 else {
            throw ProviderQRDecodeError.multipleCodesFound
        }
        return try parse(results.first?.payloadStringValue)
    }
}

/// UI V2.3 Rev 2 unified full-screen QR scanner (`F23-Scan`):
/// live camera + bottom-corner single-layer glass Photos button + camera-denied & invalid recovery states.
struct ProviderQRScanner: View {
    let receive: (CertSyncDeepLink) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var phase: Phase = .requesting
    @State private var canUseCamera = false
    @State private var cameraDenied = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isPhotoPickerPresented = false
    @State private var deliveredResult = false
    @State private var arcSpinning = false
    @State private var scannerGeneration = 0
    @AccessibilityFocusState private var errorTitleFocused: Bool

    private enum Phase: Equatable {
        case requesting
        case scanning
        case readingCamera
        case readingPhoto
        case unavailable(denied: Bool)
        case invalid(reason: ProviderQRDecodeError)
    }

    var body: some View {
        ZStack {
            switch phase {
            case .requesting:
                SignaPaperBackground()
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(SignaTheme.ink)
                }
                .overlay(alignment: .topLeading) {
                    floatingCloseButton(darkBackdrop: false)
                        .padding(.horizontal, 17)
                        .padding(.top, 8)
                }

            case .scanning, .readingCamera:
                liveScannerContent

            case .readingPhoto:
                photoReadingContent

            case .unavailable(let denied):
                unavailableContent(denied: denied)

            case .invalid(let reason):
                invalidContent(reason: reason)
            }
        }
        .photosPicker(
            isPresented: $isPhotoPickerPresented,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .onChange(of: phase) { _, newPhase in
            if case .invalid = newPhase {
                errorTitleFocused = true
            }
        }
        .onChange(of: scenePhase) { _, newScenePhase in
            if newScenePhase == .active, case .unavailable(denied: true) = phase {
                Task { await checkCameraAvailability() }
            }
        }
        .task {
            await checkCameraAvailability()
        }
        .task(id: selectedPhotoItem) {
            guard let item = selectedPhotoItem else { return }
            await decodePickedPhoto(item)
        }
    }

    // MARK: - F23-Scan-Live & Reading

    private var liveScannerContent: some View {
        let isReading = (phase == .readingCamera)
        return ZStack {
            Color.black.ignoresSafeArea()

            Camera(
                isActive: phase == .scanning && !isPhotoPickerPresented,
                generation: scannerGeneration
            ) { result in
                guard !deliveredResult else { return }
                switch result {
                case .success(let link):
                    handleCameraSuccess(link)
                case .failure(.unavailable):
                    canUseCamera = false
                    phase = .unavailable(denied: cameraDenied)
                case .failure(.invalid):
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.155)) {
                        phase = .invalid(reason: .invalidLink)
                    }
                }
            }
            .id(scannerGeneration)
            .ignoresSafeArea()
            .privacySensitive()

            // Subtle dark vignette keeping viewfinder readable over arbitrary scenes.
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 24) {
                ViewfinderCornerFrame(isReading: isReading)
                    .frame(width: 266, height: 266)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.11), value: isReading)

                HStack(spacing: 8) {
                    if isReading {
                        readingArcSpinner(tint: Color(red: 0.51, green: 0.90, blue: 0.76))
                        Text("Reading QR code…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.white)
                    } else {
                        Text("Point at a Signa order QR code")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.white)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.72), in: Capsule())
                .accessibilityElement(children: .combine)
            }
            .allowsHitTesting(false)

            // Top-leading Close button (mirrored automatically in RTL)
            VStack {
                HStack {
                    floatingCloseButton(darkBackdrop: true)
                    Spacer()
                }
                Spacer()
            }
            .padding(.horizontal, 17)
            .padding(.top, 8)

            // Bottom-trailing single-layer glass Photos button (mirrored to bottom-leading in RTL)
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    floatingPhotosButton
                        .disabled(isReading)
                }
            }
            .padding(.horizontal, 23)
            .padding(.bottom, 23)
        }
    }

    private func floatingCloseButton(darkBackdrop: Bool) -> some View {
        Button {
            deliveredResult = true
            dismiss()
        } label: {
            SignaGlyph(name: "close", size: 18)
                .foregroundStyle(darkBackdrop ? Color.white : SignaTheme.primary)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(ScannerGlassSurface(
            shape: Circle(),
            darkBackdrop: darkBackdrop,
            reduceTransparency: reduceTransparency,
            scheme: scheme
        ))
        .accessibilityLabel("Cancel")
    }

    private var floatingPhotosButton: some View {
        Button {
            isPhotoPickerPresented = true
        } label: {
            HStack(spacing: 8) {
                Image("v2-album-qr")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityHidden(true)
                Text("Photos")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
            }
            .padding(.horizontal, 18)
            .frame(minWidth: 116, minHeight: 56)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(ScannerGlassSurface(
            shape: Capsule(),
            darkBackdrop: true,
            reduceTransparency: reduceTransparency,
            scheme: scheme
        ))
        .accessibilityLabel("Choose QR Image from Photos")
    }

    private func readingArcSpinner(tint: Color) -> some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.28), lineWidth: 2)
            Circle()
                .trim(from: 0, to: 0.30)
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(arcSpinning && !reduceMotion ? 360 : -90))
                .animation(
                    reduceMotion ? nil : .linear(duration: 1.05).repeatForever(autoreverses: false),
                    value: arcSpinning
                )
                .onAppear { arcSpinning = true }
                .onDisappear { arcSpinning = false }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    // MARK: - Neutral Photo Reading Screen

    private var photoReadingContent: some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 16) {
                readingArcSpinner(tint: SignaTheme.ink)
                    .scaleEffect(1.5)
                    .padding(6)
                Text("Reading QR code…")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
            }
            VStack {
                HStack {
                    floatingCloseButton(darkBackdrop: false)
                    Spacer()
                }
                Spacer()
            }
            .padding(.horizontal, 17)
            .padding(.top, 8)
        }
    }

    // MARK: - F23-Scan-Unavailable

    private func unavailableContent(denied: Bool) -> some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 0) {
                topInlineBar
                Spacer(minLength: 16)
                VStack(spacing: 22) {
                    ZStack(alignment: .bottomTrailing) {
                        Image("v2-lens")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 132, height: 132)
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(SignaTheme.group)
                                .frame(width: 44, height: 44)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(SignaTheme.ink.opacity(0.18), lineWidth: 1)
                                }
                            Image("v2-album-qr")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 26, height: 26)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .offset(x: 8, y: 6)
                    }
                    .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text(denied ? LocalizedStringKey("Camera access is off") : "Camera unavailable")
                            .font(.title2.bold())
                            .foregroundStyle(SignaTheme.primary)
                            .multilineTextAlignment(.center)
                        Text(
                            denied
                                ? LocalizedStringKey("Choose a saved order QR code. You don’t need camera access.")
                                : "Choose a saved order QR code from Photos."
                        )
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    }

                    VStack(spacing: 12) {
                        Button {
                            isPhotoPickerPresented = true
                        } label: {
                            HStack(spacing: 8) {
                                Image("v2-album-qr")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 20, height: 20)
                                    .environment(\.layoutDirection, .leftToRight)
                                    .accessibilityHidden(true)
                                Text("Choose QR Image from Photos")
                            }
                        }
                        .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                        if denied {
                            Button {
                                #if canImport(UIKit)
                                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(settingsURL)
                                }
                                #endif
                            } label: {
                                HStack(spacing: 5) {
                                    Text("Open Settings")
                                    SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(SignaTheme.ink)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button("Cancel") {
                                deliveredResult = true
                                dismiss()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.secondary)
                            .frame(minHeight: 44)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                Spacer(minLength: 24)
            }
        }
    }

    // MARK: - F23-Scan-Invalid

    private func invalidContent(reason: ProviderQRDecodeError) -> some View {
        ZStack {
            SignaPaperBackground()
            VStack(spacing: 0) {
                topInlineBar
                Spacer(minLength: 16)
                VStack(spacing: 22) {
                    ZStack(alignment: .bottomTrailing) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .fill(SignaTheme.tint)
                                .frame(width: 120, height: 120)
                            SignaGlyph(name: "scan", size: 54)
                                .foregroundStyle(SignaTheme.ink.opacity(0.65))
                        }
                        ZStack {
                            Circle()
                                .fill(SignaTheme.cautionBg)
                                .frame(width: 42, height: 42)
                                .overlay {
                                    Circle().strokeBorder(SignaTheme.caution.opacity(0.45), lineWidth: 1.5)
                                }
                            SignaGlyph(name: "alert", size: 22)
                                .foregroundStyle(SignaTheme.caution)
                        }
                        .offset(x: 8, y: 8)
                    }
                    .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text("Invalid QR code")
                            .font(.title2.bold())
                            .foregroundStyle(SignaTheme.primary)
                            .multilineTextAlignment(.center)
                            .accessibilityFocused($errorTitleFocused)
                        Text(reason.localizedMessage)
                            .font(.subheadline)
                            .foregroundStyle(SignaTheme.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    VStack(spacing: 12) {
                        if canUseCamera {
                            Button("Try Camera Again") {
                                scannerGeneration += 1
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.155)) {
                                    phase = .scanning
                                }
                            }
                            .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                            Button {
                                isPhotoPickerPresented = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image("v2-album-qr")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 20, height: 20)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .accessibilityHidden(true)
                                    Text("Choose Another Photo")
                                }
                                .font(.headline)
                                .foregroundStyle(SignaTheme.ink)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(SignaTheme.tint, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                isPhotoPickerPresented = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image("v2-album-qr")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 20, height: 20)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .accessibilityHidden(true)
                                    Text("Choose Another Photo")
                                }
                            }
                            .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                            if cameraDenied {
                                Button {
                                    #if canImport(UIKit)
                                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                        openURL(settingsURL)
                                    }
                                    #endif
                                } label: {
                                    HStack(spacing: 5) {
                                        Text("Open Settings")
                                        SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(SignaTheme.ink)
                                    .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button("Cancel") {
                                    deliveredResult = true
                                    dismiss()
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(SignaTheme.secondary)
                                .frame(minHeight: 44)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                Spacer(minLength: 24)
            }
        }
    }

    private var topInlineBar: some View {
        ZStack {
            Text("Scan QR Code")
                .font(.headline)
                .foregroundStyle(SignaTheme.primary)
            HStack {
                floatingCloseButton(darkBackdrop: false)
                Spacer()
            }
        }
        .padding(.horizontal, 17)
        .padding(.top, 8)
    }

    // MARK: - Camera & Photo Handling

    private func checkCameraAvailability() async {
        // Ask only after an explicit scan action. Missing usage description,
        // unsupported hardware, or denied permission always keeps Photos usable.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil,
              DataScannerViewController.isSupported else {
            canUseCamera = false
            cameraDenied = false
            phase = .unavailable(denied: false)
            return
        }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            let available = DataScannerViewController.isAvailable
            canUseCamera = available
            cameraDenied = false
            phase = available ? .scanning : .unavailable(denied: false)
        case .denied, .restricted:
            canUseCamera = false
            cameraDenied = true
            phase = .unavailable(denied: true)
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, !deliveredResult else { return }
            let available = granted && DataScannerViewController.isAvailable
            canUseCamera = available
            cameraDenied = !granted
            phase = available ? .scanning : .unavailable(denied: !granted)
        @unknown default:
            canUseCamera = false
            cameraDenied = false
            phase = .unavailable(denied: false)
        }
    }

    private func handleCameraSuccess(_ link: CertSyncDeepLink) {
        deliveredResult = true
        phase = .readingCamera
        SignaHaptics.selection()
        Task { @MainActor in
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled else { return }
            receive(link)
            dismiss()
        }
    }

    private func decodePickedPhoto(_ item: PhotosPickerItem) async {
        let previousPhase = phase
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.155)) {
            phase = .readingPhoto
        }
        defer { selectedPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw ProviderQRDecodeError.invalidLink
            }
            guard !Task.isCancelled, !deliveredResult else { return }
            let link = try await Task.detached(priority: .userInitiated) {
                try await ProviderQR.readImage(data)
            }.value
            guard !Task.isCancelled, !deliveredResult else { return }
            deliveredResult = true
            SignaHaptics.selection()
            receive(link)
            dismiss()
        } catch let decodeError as ProviderQRDecodeError {
            guard !Task.isCancelled, !deliveredResult else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.155)) {
                phase = .invalid(reason: decodeError)
            }
        } catch is CancellationError {
            if !deliveredResult {
                phase = previousPhase
            }
        } catch {
            guard !Task.isCancelled, !deliveredResult else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.155)) {
                phase = .invalid(reason: .invalidLink)
            }
        }
    }
}

/// Restrained four-corner viewfinder brackets (zero laser animation).
private struct ViewfinderCornerFrame: View {
    let isReading: Bool

    var body: some View {
        let strokeColor = isReading
            ? Color(red: 0.51, green: 0.90, blue: 0.76) // V2 Mint Night
            : Color.white.opacity(0.92)
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let len: CGFloat = 30
            let radius: CGFloat = 18

            Path { p in
                // Top-left
                p.move(to: CGPoint(x: 0, y: len))
                p.addLine(to: CGPoint(x: 0, y: radius))
                p.addQuadCurve(to: CGPoint(x: radius, y: 0), control: .zero)
                p.addLine(to: CGPoint(x: len, y: 0))

                // Top-right
                p.move(to: CGPoint(x: w - len, y: 0))
                p.addLine(to: CGPoint(x: w - radius, y: 0))
                p.addQuadCurve(to: CGPoint(x: w, y: radius), control: CGPoint(x: w, y: 0))
                p.addLine(to: CGPoint(x: w, y: len))

                // Bottom-right
                p.move(to: CGPoint(x: w, y: h - len))
                p.addLine(to: CGPoint(x: w, y: h - radius))
                p.addQuadCurve(to: CGPoint(x: w - radius, y: h), control: CGPoint(x: w, y: h))
                p.addLine(to: CGPoint(x: w - len, y: h))

                // Bottom-left
                p.move(to: CGPoint(x: len, y: h))
                p.addLine(to: CGPoint(x: radius, y: h))
                p.addQuadCurve(to: CGPoint(x: 0, y: h - radius), control: CGPoint(x: 0, y: h))
                p.addLine(to: CGPoint(x: 0, y: h - len))
            }
            .stroke(strokeColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct ScannerGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let darkBackdrop: Bool
    let reduceTransparency: Bool
    let scheme: ColorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background {
                    if reduceTransparency {
                        shape
                            .fill(darkBackdrop ? Color.black.opacity(0.82) : SignaTheme.group)
                            .overlay(shape.strokeBorder(darkBackdrop ? Color.white.opacity(0.24) : SignaTheme.secondary.opacity(0.28), lineWidth: 1))
                    } else {
                        shape
                            .fill(.ultraThinMaterial)
                            .environment(\.colorScheme, darkBackdrop ? .dark : scheme)
                            .overlay(
                                shape.strokeBorder(
                                    darkBackdrop ? Color.white.opacity(0.20) : (scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06)),
                                    lineWidth: 0.75
                                )
                            )
                    }
                }
        }
    }
}

private struct Camera: UIViewControllerRepresentable {
    enum Failure: Error { case unavailable, invalid }
    let isActive: Bool
    let generation: Int
    let complete: (Result<CertSyncDeepLink, Failure>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        let coordinator = context.coordinator
        coordinator.complete = complete
        scanner.delegate = coordinator
        if isActive {
            Task { @MainActor in
                guard scanner.delegate != nil, !scanner.isScanning else { return }
                do { try scanner.startScanning() }
                catch { coordinator.finish(scanner, .failure(.unavailable)) }
            }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.complete = complete
        guard scanner.delegate != nil else { return }
        if isActive {
            if !scanner.isScanning {
                Task { @MainActor in
                    guard scanner.delegate != nil, !scanner.isScanning else { return }
                    do { try scanner.startScanning() }
                    catch { coordinator.finish(scanner, .failure(.unavailable)) }
                }
            }
        } else if scanner.isScanning {
            scanner.stopScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: DataScannerViewControllerDelegate {
        var complete: (Result<CertSyncDeepLink, Failure>) -> Void

        init(complete: @escaping (Result<CertSyncDeepLink, Failure>) -> Void) {
            self.complete = complete
        }

        func dataScanner(
            _ scanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard allItems.count == 1, case .barcode(let barcode) = allItems.first,
                  let link = try? ProviderQR.parse(barcode.payloadStringValue) else {
                finish(scanner, .failure(.invalid))
                return
            }
            finish(scanner, .success(link))
        }

        func dataScanner(
            _ scanner: DataScannerViewController,
            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
        ) {
            finish(scanner, .failure(.unavailable))
        }

        func finish(_ scanner: DataScannerViewController, _ result: Result<CertSyncDeepLink, Failure>) {
            guard scanner.delegate != nil else { return }
            scanner.delegate = nil
            scanner.stopScanning()
            complete(result)
        }
    }
}
