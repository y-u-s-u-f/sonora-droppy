//
//  SonoraLiveActivity.swift
//  Sonora
//

import Combine
import DroppyKit
import SwiftUI

// MARK: - Live activity

/// The live activity: beside the notch while a refresh runs, gone when it
/// ends.
///
/// Its priority is a band (DroppyKit 1.23.0), never a number: Droppy compares
/// bands, and within one the activity whose presentation changed last wins,
/// so a number cannot outbid anybody. Pick the band that says what the row
/// is: `.ambient` something simply true, `.status` a state the user chose,
/// `.progress` work that runs and ends (this one), `.countdown` time running
/// out, `.attention` something to act on now.
///
/// The row takes no clicks of its own: a click on it opens the shelf at
/// `expandedWidgetID`, so the controls live in the widget. Droppy animates
/// the row in and out and clips each side to its own wing; the views below
/// carry no padding, frame or transition of their own.
extension SonoraDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func makeCompactLeading() -> AnyView {
        AnyView(
            Image(systemName: "arrow.clockwise")
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
        )
    }

    public func makeCompactTrailing() -> AnyView {
        AnyView(SonoraActivityCount(droplet: self))
    }

    /// A card Droppy does not mount: hovering the row opens the shelf.
    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }

    /// Takes the seat for the refresh, and gives it up when it is done.
    func showRefreshActivity() {
        activitySubject.send(
            LiveActivityState(
                priority: .progress,
                accessibilityTitle: "Sonora refreshing",
                expandedWidgetID: "sonora"
            )
        )
        activityTask?.cancel()
        activityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.activitySubject.send(nil)
        }
    }
}

/// The trailing wing: the count, in the row's own type.
private struct SonoraActivityCount: View {
    @ObservedObject var droplet: SonoraDroplet

    var body: some View {
        Text(verbatim: droplet.refreshCount.formatted())
            .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
    }
}
