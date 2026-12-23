import SignaCore
import SwiftUI
import UniformTypeIdentifiers

/// V2 Add Certificate Sheet (B42): Files (.p12 + .mobileprovision) & ZIP first, plus Connect Order handoff.
struct CertificateImportSheet: View {
    var onImported: (() -> Void)? = nil

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var p12URL: URL?
    @State private var profileURLs: [URL] = []
    @State private var zipURL: URL?
    @State private var password = ""
    @State private var mode: ImportMode = .zip
    @State private var pickingP12 = false
    @State private var pickingProfiles = false
    @State private var pickingZIP = false
    @State private var busy = false
    @State private var errorMessage: String?

    private enum ImportMode: Hashable { case zip, files }
    private static let p12Type = UTType(filenameExtension: "p12") ?? .data
    private static let provType = UTType(filenameExtension: "mobileprovision") ?? .data

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        Picker("Import format", selection: $mode) {
                            Text("ZIP Archive").tag(ImportMode.zip)
                            Text("Separate Files").tag(ImportMode.files)
                        }
                        .pickerStyle(.segmented)

                        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                            VStack(spacing: 14) {
                                if mode == .zip {
                                    Button {
                                        pickingZIP = true
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image("v2-archive")
                                                .resizable()
                                                .scaledToFit()
                                                .frame(width: 44, height: 44)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(zipURL?.lastPathComponent ?? "Choose Certificate ZIP")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(SignaTheme.primary)
                                                    .lineLimit(1)
                                                Text("Contains .p12 and .mobileprovision files")
                                                    .font(.caption)
                                                    .foregroundStyle(SignaTheme.secondary)
                                            }
                                            Spacer()
                                        }
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button { pickingP12 = true } label: {
                                        fileRow(
                                            title: p12URL?.lastPathComponent ?? "Choose .p12 Certificate",
                                            icon: "key"
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    Divider()
                                    Button { pickingProfiles = true } label: {
                                        fileRow(
                                            title: profileURLs.isEmpty
                                                ? "Choose .mobileprovision Profiles"
                                                : "\(profileURLs.count) profiles selected",
                                            icon: "files"
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Certificate Password")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SignaTheme.secondary)
                                    SecureField("Leave blank if none", text: $password)
                                        .font(.body)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(SignaTheme.base, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SignaTheme.secondary.opacity(0.22), lineWidth: 1))
                                }

                                Button {
                                    importSelected()
                                } label: {
                                    if busy {
                                        ProgressView().tint(SignaTheme.onInk)
                                    } else {
                                        Text("Import Certificate")
                                    }
                                }
                                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                                .disabled(!canImport || busy)
                            }
                        }

                        NavigationLink {
                            ConnectOrderView {
                                if let onImported { onImported() } else { dismiss() }
                            }
                        } label: {
                            SignaCard(cornerRadius: 20, padding: 14, backgroundColor: SignaTheme.tint) {
                                HStack(spacing: 12) {
                                    SignaGlyph(name: "scan", size: 20)
                                        .foregroundStyle(SignaTheme.ink)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Connect UDIDSign Order")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(SignaTheme.primary)
                                        Text("Optional 1-tap QR or Order ID sync")
                                            .font(.caption)
                                            .foregroundStyle(SignaTheme.secondary)
                                    }
                                    Spacer()
                                    SignaGlyph(name: "next", size: 15, mirrorsInRTL: true)
                                        .foregroundStyle(SignaTheme.ink)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(SignaTheme.block)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                    .padding(SignaTheme.outerPadding)
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
            }
            .fileImporter(isPresented: $pickingZIP, allowedContentTypes: [.zip, .data]) { res in
                if case .success(let url) = res { zipURL = url }
            }
            .fileImporter(isPresented: $pickingP12, allowedContentTypes: [Self.p12Type, .pkcs12, .data]) { res in
                if case .success(let url) = res { p12URL = url }
            }
            .fileImporter(
                isPresented: $pickingProfiles,
                allowedContentTypes: [Self.provType, .data],
                allowsMultipleSelection: true
            ) { res in
                if case .success(let urls) = res { profileURLs = urls }
            }
        }
    }

    private var canImport: Bool {
        switch mode {
        case .zip: zipURL != nil
        case .files: p12URL != nil && !profileURLs.isEmpty
        }
    }

    private func fileRow(title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            SignaGlyph(name: icon, size: 20)
                .foregroundStyle(SignaTheme.ink)
                .frame(width: 34, height: 34)
                .background(SignaTheme.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)
            Spacer()
            SignaGlyph(name: "next", size: 14, mirrorsInRTL: true)
                .foregroundStyle(SignaTheme.quiet)
        }
        .frame(minHeight: 40)
    }

    private func importSelected() {
        guard canImport, !busy else { return }
        busy = true
        errorMessage = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                switch mode {
                case .zip:
                    guard let zipURL else { return }
                    try await model.importCertificateBundleZIP(from: zipURL, password: password)
                case .files:
                    guard let p12URL else { return }
                    try await model.importCertificateFiles(p12URL: p12URL, password: password, profileURLs: profileURLs)
                }
                if let onImported {
                    onImported()
                } else {
                    dismiss()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
