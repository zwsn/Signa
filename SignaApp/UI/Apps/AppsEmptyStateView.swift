import SignaCore
import SwiftUI

struct AppsEmptyStateView: View {
    let filter: AppLibraryFilter
    var isImporting: Bool = false
    let onImport: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: isImporting ? 8 : 20)
            Image("v2-apps")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                if isImporting {
                    Text("Your app will appear here")
                        .font(.title2.bold())
                        .foregroundStyle(SignaTheme.primary)
                    Text("Once importing finishes, you can sign it right away.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                } else {
                    Text(filter == .library ? LocalizedStringKey("No apps in Library") : "No signed apps yet")
                        .font(.title2.bold())
                        .foregroundStyle(SignaTheme.primary)
                    Text(filter == .library
                         ? LocalizedStringKey("Import an .ipa file or download one from Sources to sign it on this iPhone.")
                         : "Signed apps appear here only after passing Signa’s integrity check.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
            }
            if filter == .library && !isImporting {
                Button(action: onImport) {
                    Text("Import IPA")
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                .padding(.horizontal, 28)
            }
            Spacer(minLength: 40)
        }
        .padding(.horizontal, SignaTheme.outerPadding)
    }
}
