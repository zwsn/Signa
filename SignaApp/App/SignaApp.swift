import SwiftUI
#if canImport(UIKit)
import UIKit

final class SignaAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            BackgroundIPADownloadManager.shared.registerBackgroundCompletionHandler(
                identifier: identifier,
                completionHandler: completionHandler
            )
        }
    }
}
#endif

@main
struct SignaApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(SignaAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel = SignaAppViewModel()

    var body: some Scene {
        WindowGroup {
            SignaRootTabView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
                .task {
                    await viewModel.refreshSourcesOnLaunchIfNeeded()
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .inactive || newPhase == .background {
                viewModel.flushPersistence()
            }
        }
    }
}
