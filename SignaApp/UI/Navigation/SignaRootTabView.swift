import SignaCore
import SwiftUI

@MainActor
struct SignaRootTabView: View {
    @State private var viewModel: SignaAppViewModel
    @Environment(\.locale) private var systemLocale
    @Environment(\.layoutDirection) private var systemDirection

    init() {
        self.init(viewModel: SignaAppViewModel())
    }

    init(viewModel: SignaAppViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    private var direction: LayoutDirection {
        switch viewModel.languagePreference {
        case .system: systemDirection
        case .arabic: .rightToLeft
        case .english, .simplifiedChinese: .leftToRight
        }
    }

    var body: some View {
        @Bindable var model = viewModel
        let locale = viewModel.languagePreference.localeIdentifier.map(Locale.init(identifier:)) ?? systemLocale
        Group {
            adaptiveTabs
        }
        .environment(viewModel)
        .environment(\.locale, locale)
        .environment(\.layoutDirection, direction)
        .tint(SignaTheme.ink)
        .id(direction)
        .fullScreenCover(
            isPresented: Binding(
                get: { !model.hasCompletedOnboarding },
                set: { if !$0 { model.completeOnboarding() } }
            )
        ) {
            OnboardingFlowView()
                .environment(viewModel)
                .environment(\.locale, locale)
                .environment(\.layoutDirection, direction)
                .tint(SignaTheme.ink)
                .id(direction)
        }
    }

    @ViewBuilder private var adaptiveTabs: some View {
        if #available(iOS 26, *) {
            tabs.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            tabs
        }
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var model = viewModel
        if #available(iOS 18, *) {
            TabView(selection: $model.selectedTab) {
                ForEach(SignaTab.allCases) { tab in
                    Tab(value: tab) {
                        destination(tab)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            Image(viewModel.selectedTab == tab ? tab.selectedAssetName : tab.idleAssetName)
                                .renderingMode(.original)
                        }
                    }
                }
            }
        } else {
            TabView(selection: $model.selectedTab) {
                ForEach(SignaTab.allCases) { tab in
                    destination(tab)
                        .tabItem {
                            Label {
                                Text(tab.title)
                            } icon: {
                                Image(viewModel.selectedTab == tab ? tab.selectedAssetName : tab.idleAssetName)
                                    .renderingMode(.original)
                            }
                        }
                        .tag(tab)
                }
            }
        }
    }

    @ViewBuilder private func destination(_ tab: SignaTab) -> some View {
        switch tab {
        case .apps:
            AppsTabView()
        case .sources:
            SourcesTabView()
        case .certificates:
            CertificatesTabView()
        case .settings:
            SettingsTabView()
        }
    }
}

private extension SignaTab {
    var title: LocalizedStringKey {
        switch self {
        case .apps: "Apps"
        case .sources: "Sources"
        case .certificates: "Certificates"
        case .settings: "Settings"
        }
    }

    var selectedAssetName: String {
        switch self {
        case .apps: "v2-tab-apps"
        case .sources: "v2-tab-sources"
        case .certificates: "v2-tab-certificates"
        case .settings: "v2-tab-settings"
        }
    }

    var idleAssetName: String {
        "\(selectedAssetName)-idle"
    }
}
