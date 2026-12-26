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

extension ProviderQRScanner {
    func floatingCloseButton(darkBackdrop: Bool) -> some View {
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

    var floatingPhotosButton: some View {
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

    // MARK: - F23-Scan-Unavailable

    func unavailableContent(denied: Bool) -> some View {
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

    var topInlineBar: some View {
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
}

/// Restrained four-corner viewfinder brackets (zero laser animation).
struct ViewfinderCornerFrame: View {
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

struct Camera: UIViewControllerRepresentable {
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
