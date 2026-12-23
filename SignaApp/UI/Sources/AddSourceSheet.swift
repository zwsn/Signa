import SignaCore
import SwiftUI

/// Direct Add Source sheet (S11–S12): NO preview step.
/// Validates HTTPS locally, blocks plaintext HTTP with plain guidance, and adds directly as a compact row.
struct AddSourceSheet: View {
    let onDuplicate: (String) -> Void
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rawURL = ""
    @State private var inlineError: LocalizedStringKey?
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                VStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Paste a community source URL. Signa adds it directly and shows progress on the source card.")
                            .font(.subheadline)
                            .foregroundStyle(SignaTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    SignaRecessedField(
                        label: "HTTPS Source URL",
                        text: $rawURL,
                        placeholder: "https://example.com/apps.json",
                        isFocused: isFocused,
                        isTechnical: true
                    )
                    .keyboardType(.URL)
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .onChange(of: rawURL) {
                        if inlineError != nil {
                            inlineError = nil
                        }
                    }

                    if let inlineError {
                        HStack(alignment: .top, spacing: 8) {
                            SignaGlyph(name: "lock", size: 16)
                                .padding(.top, 2)
                            Text(inlineError)
                                .font(.footnote.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(SignaTheme.block)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Text("Only HTTPS feeds are supported. AltStore v2, SideStore, ESign, Feather, and Scarlet JSON formats are recognized automatically.")
                        .font(.caption)
                        .foregroundStyle(SignaTheme.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 8)

                    Button("Add Source", action: submit)
                        .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                        .disabled(rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 18)
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { isFocused = true }
        }
    }

    private func submit() {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let outcome = try model.addSource(rawURL: trimmed)
            dismiss()
            if case .duplicate(let existingID) = outcome {
                onDuplicate(existingID)
            }
        } catch SourceParserError.insecureSchemeBlocked {
            inlineError = "HTTP links are blocked for security. Enter an HTTPS source URL."
        } catch SourceParserError.credentialsForbidden {
            inlineError = "Source URLs cannot contain embedded usernames or passwords."
        } catch {
            inlineError = "Enter a valid HTTPS URL (for example, https://example.com/apps.json)."
        }
    }
}
