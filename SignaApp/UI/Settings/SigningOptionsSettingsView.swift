import SignaCore
import SwiftUI

/// Locked UI V2.6 Rev 3 · S26-Settings pushed page:
/// Persistent defaults applied to all future signings. Changes take effect immediately.
struct SigningOptionsSettingsView: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var bindableModel = model
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 14) {
                    SigningOptionsScopeBanner(scope: .defaultConfiguration)
                    SigningOptionsCard(options: $bindableModel.defaultSigningOptions, baseline: nil)
                    if !model.defaultSigningOptions.isFactoryDefault {
                        Button {
                            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18)) {
                                model.defaultSigningOptions = .factoryDefaults
                            }
                        } label: {
                            HStack(spacing: 7) {
                                SignaGlyph(name: "undo", size: 15, mirrorsInRTL: true)
                                Text("Reset to Defaults")
                            }
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(SignaTheme.ink)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 170, minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("Signing Options")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .signaInteractivePop()
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                SignaToolbarIconButton(
                    glyph: "back",
                    size: 18,
                    mirrorsInRTL: true,
                    accessibilityLabel: "Back"
                ) {
                    dismiss()
                }
            }
        }
    }
}
