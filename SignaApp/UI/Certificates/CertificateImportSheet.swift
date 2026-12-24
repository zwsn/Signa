import SignaCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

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
    @State private var activePicker: PickerKind?
    @State private var stagedDirectories: [URL] = []
    @State private var busy = false
    @State private var errorMessage: ImportErrorText?
    @FocusState private var passwordFocused: Bool

    private enum ImportMode: Hashable { case zip, files }

    private enum ImportErrorText {
        case localized(LocalizedStringKey)
        case verbatim(String)
    }

    private enum PickerKind: String, Identifiable {
        case zip
        case p12
        case profiles

        var id: String { rawValue }

        var contentTypes: [UTType] {
            switch self {
            case .zip:
                [.zip]
            case .p12:
                [.pkcs12]
            case .profiles:
                Self.profileContentTypes
            }
        }

        var allowsMultipleSelection: Bool {
            self == .profiles
        }

        func accepts(_ url: URL) -> Bool {
            let ext = url.pathExtension.lowercased()
            switch self {
            case .zip:
                return ext == "zip"
            case .p12:
                return ext == "p12" || ext == "pfx"
            case .profiles:
                return ext == "mobileprovision"
            }
        }

        var invalidFormatErrorKey: LocalizedStringKey {
            switch self {
            case .zip:
                "Please choose a .zip certificate archive."
            case .p12:
                "Please choose a .p12 or .pfx certificate file."
            case .profiles:
                "Please choose .mobileprovision profile files."
            }
        }

        private static let profileContentTypes: [UTType] = {
            var types: [UTType] = []
            for candidate in [UTType("com.apple.mobileprovision"), UTType(filenameExtension: "mobileprovision")] {
                if let candidate, !types.contains(candidate) {
                    types.append(candidate)
                }
            }
            return types
        }()
    }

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
                                        passwordFocused = false
                                        activePicker = .zip
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image("v2-archive")
                                                .resizable()
                                                .scaledToFit()
                                                .frame(width: 44, height: 44)
                                            VStack(alignment: .leading, spacing: 2) {
                                                if let zipURL {
                                                    Text(verbatim: zipURL.lastPathComponent)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(SignaTheme.primary)
                                                        .lineLimit(1)
                                                } else {
                                                    Text("Choose Certificate ZIP")
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(SignaTheme.primary)
                                                        .lineLimit(1)
                                                }
                                                Text("Contains .p12 and .mobileprovision files")
                                                    .font(.caption)
                                                    .foregroundStyle(SignaTheme.secondary)
                                            }
                                            Spacer(minLength: 8)
                                            trailingStatusGlyph(selected: zipURL != nil)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: SignaTheme.minimumTarget, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button {
                                        passwordFocused = false
                                        activePicker = .p12
                                    } label: {
                                        fileRow(
                                            title: p12URL.map { Text(verbatim: $0.lastPathComponent) } ?? Text("Choose .p12 Certificate"),
                                            icon: "key",
                                            selected: p12URL != nil
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    Divider()
                                    Button {
                                        passwordFocused = false
                                        activePicker = .profiles
                                    } label: {
                                        fileRow(
                                            title: profileURLs.isEmpty
                                                ? Text("Choose .mobileprovision Profiles")
                                                : Text("\(profileURLs.count) profiles selected"),
                                            icon: "files",
                                            selected: !profileURLs.isEmpty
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
                                        .focused($passwordFocused)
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
                                cleanupStagedDirectories()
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
                            Group {
                                switch errorMessage {
                                case .localized(let key):
                                    Text(key)
                                case .verbatim(let text):
                                    Text(verbatim: text)
                                }
                            }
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
                    Button("Cancel") {
                        cleanupStagedDirectories()
                        dismiss()
                    }
                    .disabled(busy)
                }
            }
            .sheet(item: $activePicker) { kind in
                #if canImport(UIKit)
                CertificateDocumentPicker(
                    contentTypes: kind.contentTypes,
                    allowsMultipleSelection: kind.allowsMultipleSelection,
                    onPicked: { stagedURLs, stagingDir in
                        guard !stagedURLs.isEmpty, stagedURLs.allSatisfy(kind.accepts) else {
                            try? FileManager.default.removeItem(at: stagingDir)
                            errorMessage = .localized(kind.invalidFormatErrorKey)
                            activePicker = nil
                            return
                        }
                        stagedDirectories.append(stagingDir)
                        errorMessage = nil
                        switch kind {
                        case .zip:
                            zipURL = stagedURLs.first
                        case .p12:
                            p12URL = stagedURLs.first
                        case .profiles:
                            profileURLs = stagedURLs
                        }
                        activePicker = nil
                    },
                    onFailure: { error in
                        errorMessage = .verbatim(error.localizedDescription)
                        activePicker = nil
                    },
                    onCancel: {
                        activePicker = nil
                    }
                )
                .ignoresSafeArea()
                #endif
            }
            .onDisappear {
                if activePicker == nil && !busy {
                    cleanupStagedDirectories()
                }
            }
        }
    }

    private var canImport: Bool {
        switch mode {
        case .zip: zipURL != nil
        case .files: p12URL != nil && !profileURLs.isEmpty
        }
    }

    private func fileRow(title: Text, icon: String, selected: Bool) -> some View {
        HStack(spacing: 12) {
            SignaGlyph(name: icon, size: 20)
                .foregroundStyle(SignaTheme.ink)
                .frame(width: 34, height: 34)
                .background(SignaTheme.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailingStatusGlyph(selected: selected)
        }
        .frame(maxWidth: .infinity, minHeight: SignaTheme.minimumTarget, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func trailingStatusGlyph(selected: Bool) -> some View {
        if selected {
            SignaGlyph(name: "check", size: 16)
                .foregroundStyle(SignaTheme.pass)
        } else {
            SignaGlyph(name: "next", size: 14, mirrorsInRTL: true)
                .foregroundStyle(SignaTheme.quiet)
        }
    }

    private func cleanupStagedDirectories() {
        let fm = FileManager.default
        for dir in stagedDirectories {
            try? fm.removeItem(at: dir)
        }
        stagedDirectories.removeAll()
    }

    private func importSelected() {
        guard canImport, !busy else { return }
        passwordFocused = false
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
                cleanupStagedDirectories()
                if let onImported {
                    onImported()
                } else {
                    dismiss()
                }
            } catch {
                errorMessage = .verbatim(error.localizedDescription)
            }
        }
    }
}

#if canImport(UIKit)
private struct CertificateDocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPicked: @MainActor ([URL], URL) -> Void
    let onFailure: @MainActor (Error) -> Void
    let onCancel: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked, onFailure: onFailure, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: @MainActor ([URL], URL) -> Void
        let onFailure: @MainActor (Error) -> Void
        let onCancel: @MainActor () -> Void

        init(
            onPicked: @escaping @MainActor ([URL], URL) -> Void,
            onFailure: @escaping @MainActor (Error) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onPicked = onPicked
            self.onFailure = onFailure
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !urls.isEmpty else {
                onCancel()
                return
            }
            do {
                let (stagedURLs, stagingDir) = try Self.stagePickedFiles(urls)
                onPicked(stagedURLs, stagingDir)
            } catch {
                onFailure(error)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }

        private static func stagePickedFiles(_ urls: [URL]) throws -> (urls: [URL], directory: URL) {
            let fm = FileManager.default
            let stagingDir = fm.temporaryDirectory
                .appendingPathComponent("SignaCertPick-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            var staged: [URL] = []
            do {
                for (index, sourceURL) in urls.enumerated() {
                    let fileName = sourceURL.lastPathComponent.isEmpty ? "file-\(index)" : sourceURL.lastPathComponent
                    var targetURL = stagingDir.appendingPathComponent(fileName)
                    if fm.fileExists(atPath: targetURL.path) {
                        let subDir = stagingDir.appendingPathComponent("\(index)", isDirectory: true)
                        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
                        targetURL = subDir.appendingPathComponent(fileName)
                    }
                    do {
                        try fm.copyItem(at: sourceURL, to: targetURL)
                    } catch {
                        let didAccess = sourceURL.startAccessingSecurityScopedResource()
                        defer {
                            if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
                        }
                        let data = try Data(contentsOf: sourceURL)
                        try data.write(to: targetURL, options: .atomic)
                    }
                    staged.append(targetURL)
                }
                return (staged, stagingDir)
            } catch {
                try? fm.removeItem(at: stagingDir)
                throw error
            }
        }
    }
}
#endif
