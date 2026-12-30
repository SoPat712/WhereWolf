import ActivityKit
import SwiftUI
import WidgetKit

// iOS 27 gives the Island less room on some screens.
struct IslandWidth<Full: View, Narrow: View>: View {
    @ViewBuilder let full: Full
    @ViewBuilder let narrow: Narrow

    var body: some View {
        if #available(iOS 27.0, *) { Limited(full: full, narrow: narrow) } else { full }
    }

    @available(iOS 27.0, *)
    private struct Limited: View {
        @Environment(\.isDynamicIslandLimitedInWidth) private var isLimited
        let full: Full
        let narrow: Narrow

        var body: some View {
            if isLimited { narrow } else { full }
        }
    }
}

struct TripLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            TripLockScreenView(attributes: context.attributes, state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TripExpandedLeading(mode: context.state.mode)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TripExpandedTrailing(start: context.attributes.tripStart)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TripExpandedBottom(state: context.state)
                }
            } compactLeading: {
                TripCompactLeading(mode: context.state.mode)
            } compactTrailing: {
                IslandWidth {
                    ElapsedTime(start: context.attributes.tripStart).frame(maxWidth: 56)
                } narrow: {
                    ElapsedTime(start: context.attributes.tripStart).font(.caption2).frame(maxWidth: 40)
                }
            } minimal: {
                TripMinimalView(mode: context.state.mode)
            }
        }
    }
}
