import SignaCore
import SwiftUI

struct IPAURLSheet: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rawURL = ""
    @State private var busy = false
    @State private var errorMessage: LocalizedStringKey?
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
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
            }
            .onAppear { isFocused = true }
        }
    }

    private func importFromURL() {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        guard let url = try? UniversalSourceParser.validateHTTPSURL(trimmed) else {
            errorMessage = "Enter a valid HTTPS URL to an .ipa file."
            return
        }
        busy = true
        errorMessage = nil
        model.startBackgroundIPAImport(from: url)
        dismiss()
    }
}
