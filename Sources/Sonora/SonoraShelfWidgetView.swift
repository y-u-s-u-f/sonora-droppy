//
//  SonoraShelfWidgetView.swift
//  Sonora
//
//  The shelf widget. Droppy owns the box (ShelfWidgetCompositionProviding):
//  it pads, clips and styles the controls, so nothing here sets a frame, a
//  card or a padding of its own.
//

import DroppyKit
import SonoraCore
import SwiftUI

struct SonoraWidget: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    /// The layout Droppy handed the factory; the environment's wins once mounted.
    let mountLayout: ShelfWidgetLayout
    @Environment(\.dropletWidgetLayout) private var environmentLayout

    private var layout: ShelfWidgetLayout { environmentLayout ?? mountLayout }

    var body: some View {
        Group {
            if let current = store.current {
                SonoraNowPlaying(droplet: droplet, store: store, current: current, layout: layout)
            } else {
                // The scaffold's header keeps the widget's header presence
                // the same as the descriptor's `.standard` in every state.
                ShelfWidgetScaffold("Sonora", systemImage: "music.note") {
                    ShelfWidgetEmptyState(
                        store.emptyTitle,
                        systemImage: store.connection.isConnected ? "music.note" : "music.note.slash",
                        message: layout.isSplit ? nil : store.emptyMessage,
                        action: emptyAction
                    )
                }
            }
        }
        .modifier(SonoraTracksVisibility(store: store))
    }

    private var emptyAction: ShelfWidgetEmptyState.Action? {
        switch store.connection {
        case .disconnected:
            return .init("Open Sonora", systemImage: "arrow.up.forward.app") { store.launchSonora() }
        case .idle:
            return .init("Search", systemImage: "magnifyingglass") { droplet.openPanel(.search) }
        case .networkNotGranted:
            return .init("Settings", systemImage: "gearshape") { droplet.openSettings() }
        case .protocolMismatch, .loaded:
            return nil
        }
    }
}

/// The cover on the left; title, artist, where it plays from and the
/// playhead beside it; the transport row under them.
private struct SonoraNowPlaying: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    let current: SonoraCurrent
    let layout: ShelfWidgetLayout

    var body: some View {
        let preferences = droplet.preferences
        ShelfWidgetStageScaffold {
            SonoraArtwork(image: store.coverImage, provider: current.provider)
        } trailing: {
            SonoraOptionsButton(droplet: droplet, store: store)
        } content: {
            VStack(alignment: .leading, spacing: layout.metrics.rowSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: current.track.title)
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: store.artistLine)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                // The options disc sits at the top trailing corner when the
                // header is not wrapped beside the camera: keep the words
                // clear of it.
                .padding(.trailing, layout.isWrapped ? 0 : layout.metrics.headerControlSize)

                if layout.isSingle {
                    SonoraDetailLine(store: store, current: current, preferences: preferences)
                }
                SonoraPlayhead(store: store, current: current, showsTimes: layout.isSingle)
            }
        } footer: {
            SonoraTransportRow(droplet: droplet, store: store, current: current, preferences: preferences, isCompact: layout.isSplit)
        }
    }
}

/// The synced lyric line while there is one, otherwise where the music
/// comes from and which service plays it.
private struct SonoraDetailLine: View {
    @ObservedObject var store: SonoraStore
    let current: SonoraCurrent
    let preferences: SonoraPreferences

    var body: some View {
        Group {
            if preferences.showLyricLine, let line = store.activeLyricLine, !line.text.isEmpty {
                Label {
                    Text(verbatim: line.text).lineLimit(1)
                } icon: {
                    Image(systemName: "quote.bubble")
                }
                .id(line.text)
                .transition(DroppyTransition.element)
            } else if let detail {
                Label {
                    Text(verbatim: detail).lineLimit(1)
                } icon: {
                    Image(systemName: SonoraFormatting.providerSymbol(current.provider))
                }
                .transition(DroppyTransition.element)
            }
        }
        .droppyWidgetText(.caption)
    }

    private var detail: String? {
        let origin = SonoraFormatting.originLabel(current.origin)
        let provider = preferences.showProviderBadge ? current.provider.map(SonoraFormatting.providerDisplayName) : nil
        switch (origin, provider) {
        case let (origin?, provider?): return "\(origin) \u{00B7} \(provider)"
        case let (origin?, nil): return origin
        case let (nil, provider?): return provider
        case (nil, nil): return nil
        }
    }
}

/// The cover art, or the provider's glyph on a raised tile while it loads.
struct SonoraArtwork: View {
    let image: NSImage?
    let provider: String?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .transition(DroppyTransition.element)
            } else {
                AdaptiveColors.notchSurfaceCardFill
                Image(systemName: SonoraFormatting.providerSymbol(provider))
                    .font(.title2)
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: DroppyRadius.medium, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A thin bar the user can click or drag to seek, with the elapsed and
/// remaining times under it.
struct SonoraPlayhead: View {
    @ObservedObject var store: SonoraStore
    let current: SonoraCurrent
    let showsTimes: Bool
    @State private var scrubFraction: Double?

    var body: some View {
        let duration = current.track.duration
        let fraction = scrubFraction ?? store.progress ?? 0
        VStack(spacing: DroppySpacing.xs) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(AdaptiveColors.notchSurfaceTertiaryText.opacity(0.35))
                    Capsule()
                        .fill(AdaptiveColors.notchSurfacePrimaryText)
                        .frame(width: proxy.size.width * fraction)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            scrubFraction = min(1, max(0, value.location.x / max(proxy.size.width, 1)))
                        }
                        .onEnded { _ in
                            if let scrubFraction, duration > 0 {
                                store.seek(to: SonoraFormatting.seekPosition(fraction: scrubFraction, duration: duration))
                            }
                            scrubFraction = nil
                        }
                )
            }
            .frame(height: DroppySpacing.xs)

            if showsTimes {
                HStack {
                    Text(verbatim: SonoraFormatting.formatDuration(scrubFraction.map { SonoraFormatting.seekPosition(fraction: $0, duration: duration) } ?? current.position))
                    Spacer(minLength: 0)
                    Text(verbatim: duration > 0 ? SonoraFormatting.formatDuration(duration) : "")
                }
                .droppyWidgetText(.caption)
                .monospacedDigit()
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(SonoraFormatting.formatDuration(current.position)) of \(SonoraFormatting.formatDuration(duration))")
        .accessibilityAdjustableAction { direction in
            store.seek(by: direction == .increment ? 10 : -10)
        }
    }
}

/// Previous, play or pause, next, with the two controls the user picked in
/// Settings on either side alone on the shelf.
struct SonoraTransportRow: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    let current: SonoraCurrent
    let preferences: SonoraPreferences
    let isCompact: Bool

    var body: some View {
        if !isCompact {
            SonoraAccessoryButton(droplet: droplet, store: store, current: current, action: preferences.leadingAccessory)
        }
        Button("Previous", systemImage: "backward.fill") { store.previous() }
            .labelStyle(.iconOnly)
        Button(current.isPlaying ? "Pause" : "Play", systemImage: current.isPlaying ? "pause.fill" : "play.fill") {
            store.toggle()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(DroppyWashButtonStyle(tone: .accent(.accentColor)))
        Button("Next", systemImage: "forward.fill") { store.next() }
            .labelStyle(.iconOnly)
        if !isCompact {
            SonoraAccessoryButton(droplet: droplet, store: store, current: current, action: preferences.trailingAccessory)
        }
    }
}

/// One of the controls the user can put beside the transport.
struct SonoraAccessoryButton: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    let current: SonoraCurrent
    let action: SonoraAccessoryAction

    var body: some View {
        Button(title, systemImage: systemImage) { perform() }
            .labelStyle(.iconOnly)
            .opacity(isOn ? 1 : 0.6)
            .accessibilityValue(isOn ? "On" : "Off")
    }

    private var isOn: Bool {
        switch action {
        case .like: return current.liked
        case .shuffle: return current.shuffle
        case .repeatMode: return current.repeatMode != .off
        case .mute: return store.muted
        case .queue, .lyrics: return true
        }
    }

    private var title: String {
        switch action {
        case .like: return current.liked ? "Unlike" : "Like"
        case .mute: return store.muted ? "Unmute" : "Mute"
        default: return action.title
        }
    }

    private var systemImage: String {
        switch action {
        case .like: return current.liked ? "heart.fill" : "heart"
        case .repeatMode: return current.repeatMode == .one ? "repeat.1" : "repeat"
        case .mute: return store.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        default: return action.systemImage
        }
    }

    private func perform() {
        switch action {
        case .like: store.toggleLike()
        case .shuffle: store.toggleShuffle()
        case .repeatMode: store.cycleRepeat()
        case .mute: store.toggleMute()
        case .queue: droplet.openPanel(.queue)
        case .lyrics: droplet.openPanel(.lyrics)
        }
    }
}

/// The "..." disc: the panel's tabs, the track's own actions, the provider
/// and the app.
struct SonoraOptionsButton: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore

    var body: some View {
        DropletOptionsButton("Sonora options") { [droplet, store] in
            Self.items(droplet: droplet, store: store)
        }
    }

    @MainActor
    static func items(droplet: SonoraDroplet, store: SonoraStore) -> [DropletLiquidMenuItem] {
        var items = SonoraExpandedTab.allCases.map { tab in
            DropletLiquidMenuItem(id: "tab.\(tab.rawValue)", title: tab.title, systemImage: tab.systemImage) {
                droplet.openPanel(tab)
            }
        }
        if let current = store.current {
            items.append(DropletLiquidMenuItem(
                id: "like",
                title: current.liked ? "Remove from likes" : "Like",
                systemImage: current.liked ? "heart.slash" : "heart",
                beginsGroup: true
            ) { store.toggleLike() })
            items.append(DropletLiquidMenuItem(id: "shuffle", title: "Shuffle", systemImage: "shuffle", isSelected: current.shuffle) {
                store.toggleShuffle()
            })
            items.append(DropletLiquidMenuItem(
                id: "repeat",
                title: current.repeatMode == .one ? "Repeat one" : "Repeat",
                systemImage: current.repeatMode == .one ? "repeat.1" : "repeat",
                isSelected: current.repeatMode != .off
            ) { store.cycleRepeat() })
            let playlists = store.ownedPlaylists
            if !playlists.isEmpty, current.track.id != nil {
                items.append(DropletLiquidMenuItem(
                    id: "playlists",
                    title: "Add to playlist",
                    systemImage: "text.badge.plus",
                    children: playlists.map { playlist in
                        DropletLiquidMenuItem(id: "playlist.\(playlist.id)", title: playlist.name, systemImage: "music.note.list") {
                            store.addCurrentTrackToPlaylist(id: playlist.id)
                        }
                    }
                ))
            }
        }
        let providers = store.storedProviders
        if providers.count > 1 {
            items.append(DropletLiquidMenuItem(
                id: "providers",
                title: "Switch provider",
                systemImage: "arrow.triangle.swap",
                beginsGroup: true,
                children: providers.map { provider in
                    DropletLiquidMenuItem(
                        id: "provider.\(provider.slug)",
                        title: SonoraFormatting.providerDisplayName(provider.slug),
                        systemImage: SonoraFormatting.providerSymbol(provider.slug),
                        isSelected: provider.current
                    ) { store.switchProvider(slug: provider.slug) }
                }
            ))
        }
        items.append(DropletLiquidMenuItem(id: "open", title: "Open Sonora", systemImage: "arrow.up.forward.app", beginsGroup: true) {
            store.launchSonora()
        })
        items.append(DropletLiquidMenuItem(id: "settings", title: "Settings", systemImage: "gearshape") {
            droplet.openSettings()
        })
        return items
    }
}

/// Counts this view as a surface that shows the playhead while the user can
/// see it, so the watch asks Sonora for positions only then.
struct SonoraTracksVisibility: ViewModifier {
    let store: SonoraStore
    @Environment(\.dropletWidgetIsVisible) private var isVisible
    @State private var counted = false

    func body(content: Content) -> some View {
        content
            .onAppear { update(isVisible) }
            .onDisappear { update(false) }
            .onChange(of: isVisible) { _, visible in update(visible) }
    }

    private func update(_ visible: Bool) {
        guard visible != counted else { return }
        counted = visible
        store.surfaceVisibilityChanged(visible)
    }
}
