#if canImport(UIKit)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Unified UIKit document picker using `asCopy: true` and immediate temp staging.
/// Avoids SwiftUI file-importer presentation conflicts and dropped callbacks inside
/// `NavigationStack`, glass toolbars, and nested sheets on iOS 26/27.
struct SignaDocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let stagingPrefix: String
    let onPicked: @MainActor ([URL], URL) -> Void
    let onFailure: @MainActor (Error) -> Void
    let onCancel: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            stagingPrefix: stagingPrefix,
            onPicked: onPicked,
            onFailure: onFailure,
            onCancel: onCancel
        )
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
        let stagingPrefix: String
        let onPicked: @MainActor ([URL], URL) -> Void
        let onFailure: @MainActor (Error) -> Void
        let onCancel: @MainActor () -> Void
        private var didComplete = false

        init(
            stagingPrefix: String,
            onPicked: @escaping @MainActor ([URL], URL) -> Void,
            onFailure: @escaping @MainActor (Error) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.stagingPrefix = stagingPrefix
            self.onPicked = onPicked
            self.onFailure = onFailure
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !didComplete else { return }
            didComplete = true
            guard !urls.isEmpty else {
                onCancel()
                return
            }
            do {
                let (stagedURLs, stagingDir) = try Self.stagePickedFiles(urls, prefix: stagingPrefix)
                onPicked(stagedURLs, stagingDir)
            } catch {
                onFailure(error)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !didComplete else { return }
            didComplete = true
            onCancel()
        }

        private static func stagePickedFiles(_ urls: [URL], prefix: String) throws -> (urls: [URL], directory: URL) {
            let fm = FileManager.default
            let stagingDir = fm.temporaryDirectory
                .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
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
                    try copyFileSafely(from: sourceURL, to: targetURL)
                    staged.append(targetURL)
                }
                return (staged, stagingDir)
            } catch {
                try? fm.removeItem(at: stagingDir)
                throw error
            }
        }

        private static func copyFileSafely(from sourceURL: URL, to targetURL: URL) throws {
            let fm = FileManager.default
            do {
                try fm.copyItem(at: sourceURL, to: targetURL)
                return
            } catch {
                try? fm.removeItem(at: targetURL)
            }

            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }
            var coordinationError: NSError?
            var copyError: Error?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
                do {
                    try fm.copyItem(at: coordinatedURL, to: targetURL)
                } catch {
                    try? fm.removeItem(at: targetURL)
                    copyError = error
                }
            }
            if let copyError {
                throw copyError
            }
            if let coordinationError {
                throw coordinationError
            }
        }
    }
}
#endif
