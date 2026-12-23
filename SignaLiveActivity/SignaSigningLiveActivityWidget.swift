import ActivityKit
import SignaCore
import SwiftUI
import WidgetKit

struct SignaSigningLiveActivityWidget: Widget {
    private static let returnURL = URL(string: "signa://signing-activity")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SignaSigningActivityAttributes.self) { context in
            SignaLiveActivityViews.lockScreen(context.state)
                .widgetURL(Self.returnURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    SignaLiveActivityViews.expanded(context.state)
                }
            } compactLeading: {
                SignaLiveActivityViews.compactLeading(context.state)
            } compactTrailing: {
                SignaLiveActivityViews.compactTrailing(context.state)
            } minimal: {
                SignaLiveActivityViews.minimal(context.state)
            }
            .widgetURL(Self.returnURL)
        }
    }
}
