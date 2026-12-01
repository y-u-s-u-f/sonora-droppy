//
//  SonoraExpandedView.swift
//  Sonora
//
//  The panel that opens beside the notch: what plays, then the queue, the
//  lyrics, search, and the rest of Sonora's controls behind a tab bar.
//

import DroppyKit
import SonoraCore
import SwiftUI

struct SonoraPanel: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    let context: ExpandedSurfaceContext

    var body: some View {
        ExpandedSurfaceBox(context: context) {
            VStack(alignment: .leading, spacing: DroppySpacing.md) {
                SonoraPanelHeader(droplet: droplet, store: store)
                DropletGlassTabBar(
                    "Sonora sections",
                    items: SonoraExpandedTab.allCases.map {
                        DropletGlassTabBarItem(id: $0, title: $0.title, systemImage: $0.systemImage, showsTitle: true)
                    },
                    selection: Binding(get: { store.activeTab }, set: { if let tab = $0 { store.activeTab = tab } }),
                    size: .compact
                )
                .frame(maxWidth: .infinity)

                Group {
                    switch store.activeTab {
                    case .queue: SonoraQueueTab(store: store)
                    case .lyrics: SonoraLyricsTab(store: store)
                    case .search: SonoraSearchTab(droplet: droplet, store: store)
                    case .controls: SonoraMoreTab(store: store)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                if let message = store.statusMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .droppyWidgetText(.caption)
                        .lineLimit(2)
                        .transition(DroppyTransition.element)
                }
            }
        }
        .modifier(SonoraTracksVisibility(store: store))
        .allowsHitTesting(!context.isHostShelfTransitioning)
    }
}

/// The track, the playhead and the transport, so the panel never hides
/// what it controls.
private struct SonoraPanelHeader: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore

    var body: some View {
        if let current = store.current {
            HStack(spacing: DroppySpacing.md) {
                SonoraArtwork(image: store.coverImage, provider: current.provider)
                    .frame(width: DroppySpacing.xxl * 2, height: DroppySpacing.xxl * 2)
                VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                    Text(verbatim: current.track.title).droppyWidgetText(.title).lineLimit(1)
                    Text(verbatim: store.artistLine).droppyWidgetText(.secondary).lineLimit(1)
                    SonoraPlayhead(store: store, current: current, showsTimes: false)
                }
                HStack(spacing: DroppySpacing.sm) {
                    SonoraTransportRow(
                        droplet: droplet,
                        store: store,
                        current: current,
                        preferences: droplet.preferences,
                        isCompact: true
                    )
                }
                .environment(\.droppyWashControlSize, DroppyWashSize.paired)
            }
        } else {
            HStack(spacing: DroppySpacing.sm) {
                Label(store.emptyTitle, systemImage: "music.note").droppyWidgetText(.title)
                Spacer(minLength: 0)
                if !store.connection.isConnected {
                    Button("Open Sonora", systemImage: "arrow.up.forward.app") { store.launchSonora() }
                        .environment(\.droppyWashControlSize, DroppyWashSize.paired)
                }
            }
        }
    }
}

// MARK: - Queue

private struct SonoraQueueTab: View {
    @ObservedObject var store: SonoraStore

    var body: some View {
        if let queue = store.queue, !queue.upcoming.isEmpty {
            VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                HStack {
                    Text(verbatim: queue.truncated ? "Up next, first \(queue.upcoming.count)" : "Up next, \(queue.upcoming.count)")
                        .droppyWidgetText(.header)
                    Spacer(minLength: 0)
                    if queue.isEditable {
                        Button("Clear", systemImage: "xmark.circle") { confirmClear() }
                            .environment(\.droppyWashControlSize, DroppyWashSize.row)
                    }
                }
                if !queue.isEditable {
                    Text("Another device is steering playback, so the queue is read-only here.")
                        .droppyWidgetText(.caption)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DroppySpacing.xs) {
                        ForEach(Array(queue.upcoming.enumerated()), id: \.offset) { index, entry in
                            SonoraQueueRow(store: store, index: index, entry: entry, isEditable: queue.isEditable)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        } else {
            SonoraPanelEmpty(title: "Nothing up next", systemImage: "list.bullet", message: "Search to add music to the queue.")
        }
    }

    private func confirmClear() {
        Task { @MainActor in
            let confirmed = await DropletConfirmationDialog.confirm(
                title: "Clear the queue?",
                message: "Everything up next is removed. The track playing now keeps playing.",
                confirmTitle: "Clear",
                symbol: "xmark.circle",
                isDestructive: true
            )
            if confirmed { store.clearUpcoming() }
        }
    }
}

private struct SonoraQueueRow: View {
    @ObservedObject var store: SonoraStore
    let index: Int
    let entry: SonoraQueueEntry
    let isEditable: Bool

    var body: some View {
        HStack(spacing: DroppySpacing.sm) {
            Text(verbatim: "\(index + 1)")
                .droppyWidgetText(.caption)
                .monospacedDigit()
                .frame(minWidth: DroppySpacing.lg, alignment: .trailing)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: entry.track.title).droppyWidgetText(.body).lineLimit(1)
                Text(verbatim: subtitle).droppyWidgetText(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(verbatim: SonoraFormatting.formatDuration(entry.track.duration))
                .droppyWidgetText(.caption)
                .monospacedDigit()
            if let uid = entry.uid, isEditable {
                Button("Play now", systemImage: "play.fill") { store.jumpToUpcoming(uid: uid) }
                    .labelStyle(.iconOnly)
                    .environment(\.droppyWashControlSize, DroppyWashSize.row)
            }
        }
        .contentShape(Rectangle())
        .dropletContextMenu(entry.track.title) { [store, entry, isEditable] in
            guard let uid = entry.uid, isEditable else { return [] }
            return [
                DropletLiquidMenuItem(id: "play", title: "Play now", systemImage: "play.fill") { store.jumpToUpcoming(uid: uid) },
                DropletLiquidMenuItem(id: "next", title: "Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    store.playNextUpcoming(uid: uid)
                },
                DropletLiquidMenuItem(id: "remove", title: "Remove from queue", systemImage: "minus.circle", beginsGroup: true, isDestructive: true) {
                    Task { @MainActor in
                        let confirmed = await DropletConfirmationDialog.confirm(
                            title: "Remove from the queue?",
                            message: "\u{201C}\(entry.track.title)\u{201D} will not play.",
                            confirmTitle: "Remove",
                            symbol: "minus.circle",
                            isDestructive: true
                        )
                        if confirmed { store.removeUpcoming(uid: uid) }
                    }
                },
            ]
        }
    }

    private var subtitle: String {
        let artists = SonoraFormatting.cleanArtistLine(entry.track.artists)
        let kind = SonoraFormatting.queueKindLabel(entry.kind)
        return artists.isEmpty ? kind : "\(artists) \u{00B7} \(kind)"
    }
}

// MARK: - Lyrics

private struct SonoraLyricsTab: View {
    @ObservedObject var store: SonoraStore

    var body: some View {
        if let lyrics = store.lyrics, lyrics.state == .ready, !lyrics.lines.isEmpty {
            let active = store.activeLyricIndex
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DroppySpacing.sm) {
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                            SonoraLyricRow(store: store, line: line, isActive: index == active, isPast: active.map { index < $0 } ?? false)
                                .id(index)
                        }
                        if let source = lyrics.source {
                            Text(verbatim: "Lyrics from \(source)").droppyWidgetText(.caption)
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: active) { _, index in
                    guard let index else { return }
                    withAnimation(.smooth) { proxy.scrollTo(index, anchor: .center) }
                }
                .onAppear {
                    if let active { proxy.scrollTo(active, anchor: .center) }
                }
            }
        } else {
            switch store.lyrics?.state {
            case .loading:
                SonoraPanelEmpty(title: "Finding lyrics", systemImage: "quote.bubble", message: nil)
            case .instrumental:
                SonoraPanelEmpty(title: "Instrumental", systemImage: "pianokeys", message: nil)
            case .disabled:
                SonoraPanelEmpty(title: "Lyrics are off", systemImage: "quote.bubble", message: "Turn lyrics on in Sonora\u{2019}s settings.")
            default:
                SonoraPanelEmpty(title: "No lyrics for this track", systemImage: "quote.bubble", message: nil)
            }
        }
    }
}

private struct SonoraLyricRow: View {
    let store: SonoraStore
    let line: SonoraLyricsLine
    let isActive: Bool
    let isPast: Bool

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: line.text.isEmpty ? "\u{266A}" : line.text)
                .droppyWidgetText(isActive ? .title : .body)
            if let romanized = line.romanized, !romanized.isEmpty {
                Text(verbatim: romanized).droppyWidgetText(.caption)
            }
        }
        .opacity(isActive ? 1 : (isPast ? 0.45 : 0.7))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        if let start = line.startMs {
            content
                .onTapGesture { store.seek(to: start / 1000) }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Plays from this line")
        } else {
            content
        }
    }
}

// MARK: - Search

private struct SonoraSearchTab: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore

    var body: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            HStack(spacing: DroppySpacing.sm) {
                DroppyShelfTextField(placeholder, text: $store.searchQuery) { store.search() }
                DropletLiquidMenuPicker(
                    "Search for",
                    selection: Binding(
                        get: { store.searchKind?.rawValue ?? "all" },
                        set: { store.setSearchKind(SonoraSearchKind(rawValue: $0)) }
                    ),
                    options: [SettingsPickerOption(id: "all", title: "Everything", icon: "square.grid.2x2")]
                        + SonoraSearchKind.allCases.map { SettingsPickerOption(id: $0.rawValue, title: Self.title(for: $0), icon: Self.symbol(for: $0)) }
                )
                .fixedSize()
            }
            if store.isSearching {
                SonoraPanelEmpty(title: "Searching", systemImage: "magnifyingglass", message: nil)
            } else if store.searchResults.isEmpty {
                SonoraPanelEmpty(
                    title: store.searchQuery.isEmpty ? "Search \(providerName)" : "No results",
                    systemImage: "magnifyingglass",
                    message: store.searchQuery.isEmpty ? "Press Return to search, then play a result or add it to the queue." : nil
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DroppySpacing.xs) {
                        ForEach(Array(store.searchResults.enumerated()), id: \.offset) { _, hit in
                            SonoraSearchRow(droplet: droplet, store: store, hit: hit)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .onAppear { droplet.requestKeyboardFocus() }
    }

    private var providerName: String {
        store.current?.provider.map(SonoraFormatting.providerDisplayName) ?? "Sonora"
    }

    private var placeholder: String { "Search \(providerName)" }

    static func title(for kind: SonoraSearchKind) -> String {
        switch kind {
        case .song: return "Songs"
        case .album: return "Albums"
        case .artist: return "Artists"
        case .playlist: return "Playlists"
        }
    }

    static func symbol(for kind: SonoraSearchKind) -> String {
        switch kind {
        case .song: return "music.note"
        case .album: return "square.stack"
        case .artist: return "music.mic"
        case .playlist: return "music.note.list"
        }
    }
}

private struct SonoraSearchRow: View {
    let droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore
    let hit: SonoraSearchHit

    var body: some View {
        HStack(spacing: DroppySpacing.sm) {
            Image(systemName: SonoraSearchTab.symbol(for: hit.kind))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: hit.title).droppyWidgetText(.body).lineLimit(1)
                Text(verbatim: subtitle).droppyWidgetText(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Play now", systemImage: "play.fill") { store.playLinkNow(hit) }
                .labelStyle(.iconOnly)
            Button("Add to queue", systemImage: "plus") { store.addLinkToQueue(hit) }
                .labelStyle(.iconOnly)
        }
        .environment(\.droppyWashControlSize, DroppyWashSize.row)
        .contentShape(Rectangle())
        .dropletContextMenu(hit.title) { [droplet, store, hit] in
            [
                DropletLiquidMenuItem(id: "play", title: "Play now", systemImage: "play.fill") { store.playLinkNow(hit) },
                DropletLiquidMenuItem(id: "next", title: "Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    store.playLinkNext(hit)
                },
                DropletLiquidMenuItem(id: "add", title: "Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    store.addLinkToQueue(hit)
                },
                DropletLiquidMenuItem(id: "copy", title: "Copy link", systemImage: "link", beginsGroup: true) {
                    droplet.copyToPasteboard(hit.link)
                },
            ]
        }
    }

    private var subtitle: String {
        let by = SonoraFormatting.cleanSearchBy(hit.by)
        let duration = hit.duration.map(SonoraFormatting.formatDuration)
        return [SonoraSearchTab.title(for: hit.kind), by.isEmpty ? nil : by, duration]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }
}

// MARK: - More

private struct SonoraMoreTab: View {
    @ObservedObject var store: SonoraStore
    @State private var joinCode = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DroppySpacing.lg) {
                if let current = store.current {
                    VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                        Text("Playback").droppyWidgetText(.header)
                        HStack(spacing: DroppySpacing.sm) {
                            Button(store.muted ? "Unmute" : "Mute", systemImage: store.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                                store.toggleMute()
                            }
                            .labelStyle(.iconOnly)
                            Slider(
                                value: Binding(
                                    get: { Double(current.volume) },
                                    set: { store.setVolume(UInt8(clamping: Int($0.rounded()))) }
                                ),
                                in: 0...100
                            )
                            .accessibilityLabel("Volume")
                            Text(verbatim: "\(current.volume)")
                                .droppyWidgetText(.caption)
                                .monospacedDigit()
                        }
                        HStack(spacing: DroppyWashChoiceButtonStyle.spacing) {
                            Button("Shuffle", systemImage: "shuffle") { store.toggleShuffle() }
                                .buttonStyle(DroppyWashChoiceButtonStyle(isSelected: current.shuffle, accent: .accentColor))
                            Button(repeatTitle(current.repeatMode), systemImage: current.repeatMode == .one ? "repeat.1" : "repeat") {
                                store.cycleRepeat()
                            }
                            .buttonStyle(DroppyWashChoiceButtonStyle(isSelected: current.repeatMode != .off, accent: .accentColor))
                        }
                    }
                }

                let providers = store.providers
                if !providers.isEmpty {
                    VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                        Text("Provider").droppyWidgetText(.header)
                        HStack(spacing: DroppyWashChoiceButtonStyle.spacing) {
                            ForEach(providers) { provider in
                                Button(SonoraFormatting.providerDisplayName(provider.slug), systemImage: SonoraFormatting.providerSymbol(provider.slug)) {
                                    store.switchProvider(slug: provider.slug)
                                }
                                .buttonStyle(DroppyWashChoiceButtonStyle(isSelected: provider.current, accent: .accentColor))
                                .disabled(!provider.stored || provider.current)
                            }
                        }
                        Text("Sign in to a provider in Sonora to switch to it here.").droppyWidgetText(.caption)
                    }
                }

                VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                    Text("Listen together").droppyWidgetText(.header)
                    if let session = store.session {
                        Text(verbatim: session.hosting
                            ? "Hosting \(session.code) with \(session.members.count) listening"
                            : "Joined \(session.code) with \(session.members.count) listening")
                            .droppyWidgetText(.body)
                        HStack(spacing: DroppySpacing.sm) {
                            Button("Copy code", systemImage: "doc.on.doc") { store.copySessionCode() }
                            Button("Leave", systemImage: "rectangle.portrait.and.arrow.right") { store.leaveSession() }
                        }
                    } else {
                        HStack(spacing: DroppySpacing.sm) {
                            Button("Host", systemImage: "person.2.wave.2") { store.startSession() }
                            DroppyShelfTextField("Session code", text: $joinCode) { join() }
                            Button("Join", systemImage: "arrow.right.circle") { join() }
                                .disabled(joinCode.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
        }
        .scrollIndicators(.never)
        .environment(\.droppyWashControlSize, DroppyWashSize.paired)
    }

    private func join() {
        let code = joinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        store.joinSession(code: code)
        joinCode = ""
    }

    private func repeatTitle(_ mode: SonoraRepeat) -> String {
        switch mode {
        case .off: return "Repeat"
        case .all: return "Repeat all"
        case .one: return "Repeat one"
        }
    }
}

/// A glyph, a line and maybe a hint, centred where a list would be.
private struct SonoraPanelEmpty: View {
    let title: String
    let systemImage: String
    let message: String?

    var body: some View {
        VStack(spacing: DroppySpacing.xs) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            Text(title).droppyWidgetText(.title)
            if let message {
                Text(message).droppyWidgetText(.caption).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
