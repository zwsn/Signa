import ActivityKit
import SignaCore
import SwiftUI
import WidgetKit

struct SignaSigningLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SignaSigningActivityAttributes.self) { context in
            SignaLiveActivityViews.lockScreen(context.state)
                .widgetURL(ActivityPresentation(context.state).returnURL)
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
            .widgetURL(ActivityPresentation(context.state).returnURL)
        }
    }
}
