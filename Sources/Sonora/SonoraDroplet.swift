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

/// Connects Sonora to Droppy's own media player: Droppy draws the player,
/// the queue and the lyrics, and this droplet answers them over Sonora's
/// local socket.
@MainActor
public final class SonoraDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in the bundle's Info.plist and `id` in
    /// droplet.json. The loader refuses the bundle if the three disagree.
    public nonisolated static let id: DropletID = "sonora"

    let bridge: SonoraBridge
    private(set) var host: DropletHost?
    private var cancellables: Set<AnyCancellable> = []

    public override convenience init() {
        self.init(bridge: SonoraBridge())
    }

    init(bridge: SonoraBridge) {
        self.bridge = bridge
        super.init()
    }

    public func activate(host: DropletHost) throws {
        self.host = host
        bridge.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        host.preferences.didChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.bridge.preferencesDidChange() }
            .store(in: &cancellables)
        bridge.start(host: host)
    }

    public func deactivate() {
        cancellables.removeAll()
        bridge.stop()
        host = nil
    }
}

// MARK: - Media player

extension SonoraDroplet: MediaPlayerIntegrating {
    public var mediaPlayerDescriptor: DropletMediaPlayerDescriptor {
        DropletMediaPlayerDescriptor(
            displayName: "Sonora",
            bundleIdentifiers: ["dev.nolight.sonora", "dev.nolight.sonora.dev"],
            capabilities: [
                .favorite, .shuffle, .repeatMode, .repeatOne,
                .queue, .queuePlayItem, .queuePromoteNext,
                .customTransport, .lyrics,
            ],
            accentColor: DropletMediaAccentColor(red: 0.94, green: 0.34, blue: 0.42),
            favoriteStyle: .heart,
            symbolName: "music.note"
        )
    }

    public var mediaPlayerState: AnyPublisher<DropletMediaPlayerState, Never> {
        bridge.mediaStateSubject.eraseToAnyPublisher()
    }

    public func mediaSessionDidActivate(bundleIdentifier: String) { bridge.mediaSessionDidActivate() }
    public func mediaSessionDidDeactivate() {}
    public func trackDidChange(_ track: DropletMediaTrack) { bridge.trackDidChange() }
    public func toggleFavorite() { bridge.toggleFavorite() }
    public func setFavorite(_ isFavorite: Bool) { bridge.setFavorite(isFavorite) }
    public func toggleShuffle() { bridge.toggleShuffle() }
    public func setShuffle(_ isEnabled: Bool) { bridge.setShuffle(isEnabled) }
    public func cycleRepeatMode() { bridge.cycleRepeatMode() }
    public func setRepeatMode(_ mode: DropletMediaRepeatMode) { bridge.setRepeatMode(mode) }
    public func refreshQueue() { bridge.refreshQueue() }
    public func playQueueItem(id: String) { bridge.playQueueItem(id: id) }
    public func promoteQueueItemToNext(id: String) { bridge.promoteQueueItemToNext(id: id) }

    public func performMediaTransport(_ command: DropletMediaTransportCommand) -> Bool {
        bridge.performMediaTransport(command)
    }

    public func fetchLyrics(for track: DropletMediaTrack) async -> DropletMediaLyrics? {
        await bridge.fetchLyrics(for: track)
    }
}

// MARK: - Settings

extension SonoraDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(SonoraSettingsView(bridge: bridge))
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(title: "Connection", keywords: ["socket", "running", "provider"]),
            SettingsSearchEntry(title: "Sonora lyrics", keywords: ["lyrics", "synced", "LRCLIB"]),
            SettingsSearchEntry(title: "Suggested tracks", keywords: ["queue", "playing next", "autoplay"]),
            SettingsSearchEntry(title: "Direct playback controls", keywords: ["play", "pause", "skip", "seek", "MediaRemote"]),
        ]
    }
}
