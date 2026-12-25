import SignaCore
import SwiftUI

struct IPAURLSheet: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rawURL = ""
    @State private var busy = false
    @State private var errorMessage: LocalizedStringKey?
    @State private var preflightTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                VStack(spacing: 18) {
                    SignaRecessedField(
                        label: "HTTPS IPA URL",
                        text: $rawURL,
                        placeholder: "https://example.com/app.ipa",
                        isFocused: isFocused,
                        isTechnical: true
                    )
                    .keyboardType(.URL)
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit(importFromURL)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(SignaTheme.block)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Spacer(minLength: 8)

                    Button {
                        importFromURL()
                    } label: {
                        if busy {
                            ProgressView().tint(SignaTheme.onInk)
                        } else {
                            Text("Import IPA")
                        }
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    .disabled(busy || rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(SignaTheme.outerPadding)
            }
            .navigationTitle("Import from URL")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        preflightTask?.cancel()
                        preflightTask = nil
                        dismiss()
                    }
                }
            }
            .onAppear { isFocused = true }
            .onDisappear {
                preflightTask?.cancel()
                preflightTask = nil
            }
        }
    }

    private func importFromURL() {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        let candidateURL: URL
        do {
            candidateURL = try RemoteIPAURLValidator.validateCandidateURL(trimmed)
        } catch {
            errorMessage = "Enter a valid HTTPS URL to an .ipa file."
            return
        }

        busy = true
        errorMessage = nil
        isFocused = false
        preflightTask?.cancel()
        preflightTask = Task { @MainActor in
            do {
                _ = try await RemoteIPAURLValidator.preflightRemoteIPA(url: candidateURL)
                guard !Task.isCancelled else { return }
                model.startBackgroundIPAImport(from: candidateURL)
                dismiss()
            } catch is CancellationError {
                busy = false
            } catch let error as RemoteIPAValidationError {
                busy = false
                switch error {
                case .notIPAFile:
                    errorMessage = "This link does not point to a valid .ipa file."
                case .invalidURL, .notIPAURL:
                    errorMessage = "Enter a valid HTTPS URL to an .ipa file."
                case .httpStatus, .unreachable:
                    errorMessage = "Couldn’t download this IPA. Check the HTTPS URL and try again."
                }
            } catch {
                busy = false
                errorMessage = "Couldn’t download this IPA. Check the HTTPS URL and try again."
            }
            preflightTask = nil
        }
    }
}
