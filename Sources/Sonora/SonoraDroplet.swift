//
//  SonoraDroplet.swift
//  Sonora
//

import Combine
import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(SonoraPrincipal)
public final class SonoraPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { SonoraDroplet() }
}

/// Sonora.
@MainActor
public final class SonoraDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in the bundle's Info.plist and `id` in
    /// droplet.json. The loader refuses the bundle if the three disagree.
    public nonisolated static let id: DropletID = "sonora"

    private var host: DropletHost?

    /// What the widget shows. Replace it with the droplet's real state.
    @Published private(set) var refreshCount = 0
    @Published private(set) var lastRefresh: Date?

    /// What the live activity publishes; `nil` gives up the seat.
    let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)
    var activityTask: Task<Void, Never>?

    public func activate(host: DropletHost) throws {
        self.host = host
        host.log.info("Sonora activated")
    }

    public func deactivate() {
        // Everything activate() started is torn down here. Swift cannot unload
        // code, so anything left running keeps running until Droppy relaunches.
        activityTask?.cancel()
        activityTask = nil
        activitySubject.send(nil)
        host = nil
    }

    /// What the widget's control does. Replace it with the real action.
    func refresh() {
        refreshCount += 1
        lastRefresh = Date()
        host?.log.info("Sonora refreshed")
        showRefreshActivity()
    }
}

// MARK: - Shelf widget

/// `ShelfWidgetCompositionProviding` (DroppyKit 1.23.0): Droppy owns the
/// widget's box. It pads the content by what its clip needs for the mount,
/// makes it fill the card, gives it the mount's type, ink and wash controls,
/// blocks a second entrance and takes no clicks while the shelf springs. The
/// droplet only says what goes inside, so none of that can be forgotten or
/// doubled. A number of your own (a frame, a padding, a font size, a
/// diameter) is almost always one Droppy already has: `droppykit lint` names
/// the block to use instead.
extension SonoraDroplet: ShelfWidgetCompositionProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        [
            ShelfWidgetDescriptor(
                id: "sonora",
                title: "Sonora",
                systemImage: "drop.fill",
                layoutTraits: ShelfWidgetLayoutTraits(
                    // Each composition has its own size, so the widget alone
                    // can be much bigger than in a row. Widths are the card's
                    // at the Regular shelf size; heights are the CONTENT's,
                    // the header row included: Droppy adds the insets its
                    // clip needs for each placement, so no number budgets for
                    // them. A height that follows the content is
                    // ShelfWidgetModeSize(width:height: .fitting(range: 72...200)).
                    single: ShelfWidgetModeSize(width: 420, contentHeight: 96),
                    split: ShelfWidgetModeSize(width: 210, contentHeight: 64),
                    // The widget starts with ShelfWidgetHeader (in its
                    // scaffold), so its row may rise beside the camera on a
                    // notched Mac and the camera island wherever it fits.
                    // Leave it out for a widget with no such row.
                    header: .standard
                )
            )
        ]
    }

    /// Content only. Droppy pads it, fills and clips the card, gives it its
    /// font and wash controls, blocks a second entrance transition and takes
    /// no clicks while the shelf springs, so none of that is yours to do.
    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        AnyView(SonoraWidget(droplet: self))
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

/// The widget: one composition alone on the shelf, one in a row.
///
/// Droppy picks which by the mount, never by a width. Each is a
/// `ShelfWidgetScaffold`: the header (symbol, title and the widget's
/// controls, wrapped around the camera where the host offers it), then the
/// content, laid out in the room that is left. A plain `Button` in it is
/// Droppy's flat wash at the mount's size, a disc for a symbol and a pill
/// for a word; only the one action the widget is for takes
/// `.buttonStyle(DroppyWashButtonStyle(tone: .accent(color)))`.
private struct SonoraWidget: View {
    @ObservedObject var droplet: SonoraDroplet

    var body: some View {
        DropletWidgetComposition {
            ShelfWidgetScaffold("Sonora", systemImage: "drop.fill") {
                refreshButton
            } content: {
                // Alone there is room for more than in a row: the count and
                // when it last changed.
                VStack(alignment: .leading, spacing: 0) {
                    ShelfWidgetReadout(droplet.refreshCount.formatted())
                    ShelfWidgetValueRow(
                        "Last refresh",
                        value: droplet.lastRefresh?.formatted(date: .omitted, time: .shortened) ?? "Never"
                    )
                }
            }
        } split: {
            ShelfWidgetScaffold("Sonora", systemImage: "drop.fill") {
                refreshButton
            } content: {
                ShelfWidgetReadout(droplet.refreshCount.formatted())
            }
        }
    }

    /// The widget's one control.
    private var refreshButton: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            droplet.refresh()
        }
        .labelStyle(.iconOnly)
        .help("Refresh")
    }
}
