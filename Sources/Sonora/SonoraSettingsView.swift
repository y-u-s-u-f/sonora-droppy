//
//  SonoraSettingsView.swift
//  Sonora
//
//  The droplet's page in Droppy's Settings. Droppy already shows the
//  droplet's icon, name and summary above it, so the pane starts with its
//  first setting.
//

import DroppyKit
import SonoraCore
import SwiftUI

struct SonoraSettingsView: View {
    @ObservedObject var bridge: SonoraBridge

    var body: some View {
        let preferences = bridge.preferences
        DropletSettingsPane {
            DropletSettingsCard {
                DropletControlRow(title: String(dropletLocalized: "Connection"), icon: "music.note") {
                    HStack(spacing: DroppySpacing.sm) {
                        DropletValuePill(text: connectionText)
                        if bridge.connection == .disconnected {
                            Button(String(dropletLocalized: "Open Sonora")) { bridge.launchSonora() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if let provider = bridge.connection.current?.provider, !provider.isEmpty {
                    DropletControlRow(title: String(dropletLocalized: "Provider"), icon: SonoraFormatting.providerSymbol(provider)) {
                        DropletValuePill(text: SonoraFormatting.providerDisplayName(provider))
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader(LocalizedStringKey(String(dropletLocalized: "Media player")))
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: String(dropletLocalized: "Sonora lyrics"),
                        icon: "quote.bubble",
                        subtitle: String(dropletLocalized: "Uses synced lyrics from Sonora before falling back to LRCLIB."),
                        isOn: preferences.binding(.useSonoraLyrics)
                    )
                    DropletToggleRow(
                        title: String(dropletLocalized: "Suggested tracks in queue"),
                        icon: "sparkles",
                        subtitle: String(dropletLocalized: "Shows Sonora\u{2019}s autoplay suggestions in Playing Next."),
                        isOn: preferences.binding(.includeSuggestedInQueue)
                    )
                    DropletToggleRow(
                        title: String(dropletLocalized: "Direct playback controls"),
                        icon: "playpause",
                        subtitle: String(dropletLocalized: "Sends play, skip and seek over Sonora\u{2019}s socket instead of MediaRemote."),
                        isOn: preferences.binding(.useDirectTransport)
                    )
                }
            }
        }
    }

    private var connectionText: String {
        switch bridge.connection {
        case .disconnected: return String(dropletLocalized: "Not running")
        case .protocolMismatch: return String(dropletLocalized: "Needs an update")
        case .networkNotGranted: return String(dropletLocalized: "No network access")
        case .mediaAccessNotGranted: return String(dropletLocalized: "No media access")
        case .idle: return String(dropletLocalized: "Connected")
        case .loaded(let current):
            return current.isPlaying ? String(dropletLocalized: "Playing") : String(dropletLocalized: "Paused")
        }
    }
}
