//
//  SonoraOtherSurfaces.swift
//  Sonora
//
//  The live activity's two wings and the Command Center tile.
//

import DroppyKit
import SonoraCore
import SwiftUI

// MARK: - Live activity

/// The leading wing: the cover, or the provider's glyph while it loads.
/// No button, no timer, no transition of its own: Droppy mounts and animates
/// the row and a click on it opens the shelf at the widget.
struct SonoraCompactLeading: View {
    @ObservedObject var store: SonoraStore
    let context: CompactLiveActivityContext

    var body: some View {
        let side = min(context.slotSize.width, context.slotSize.height)
        Group {
            if let image = store.coverImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: DroppyRadius.xs, style: .continuous))
            } else {
                Image(systemName: SonoraFormatting.providerSymbol(store.current?.provider))
                    .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

/// The trailing wing: a waveform while it plays, a pause glyph while it
/// does not, swapped with Droppy's compact transition.
struct SonoraCompactTrailing: View {
    @ObservedObject var store: SonoraStore

    var body: some View {
        let isPlaying = store.current?.isPlaying == true
        ZStack {
            Image(systemName: isPlaying ? "waveform" : "pause.fill")
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                .id(isPlaying)
                .transition(DroppyTransition.compactContent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

// MARK: - Command Center

/// The tile's content in the Command Center: what plays and the transport,
/// in the panel's own native controls.
struct SonoraMenuBarView: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore

    var body: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            if let current = store.current {
                HStack(spacing: DroppySpacing.md) {
                    SonoraArtwork(image: store.coverImage, provider: current.provider)
                        .frame(width: DroppySpacing.xxl * 2, height: DroppySpacing.xxl * 2)
                    VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                        Text(verbatim: current.track.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(verbatim: store.artistLine)
                            .font(.system(size: 12))
                            .foregroundStyle(AdaptiveColors.secondaryTextAuto)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: DroppySpacing.lg) {
                    Button("Previous", systemImage: "backward.fill") { store.previous() }
                    Button(current.isPlaying ? "Pause" : "Play", systemImage: current.isPlaying ? "pause.fill" : "play.fill") {
                        store.toggle()
                    }
                    Button("Next", systemImage: "forward.fill") { store.next() }
                    Spacer(minLength: 0)
                    Button(current.liked ? "Unlike" : "Like", systemImage: current.liked ? "heart.fill" : "heart") {
                        store.toggleLike()
                    }
                    Button("Queue", systemImage: "list.bullet") { droplet.openPanel(.queue) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            } else {
                Text(store.emptyTitle)
                    .font(.system(size: 13, weight: .semibold))
                if !store.connection.isConnected {
                    Button("Open Sonora") { store.launchSonora() }
                        .buttonStyle(.borderless)
                }
            }
        }
        .foregroundStyle(AdaptiveColors.primaryTextAuto)
        .padding(.vertical, DroppySpacing.xs)
        .frame(minWidth: 240, alignment: .leading)
    }
}
