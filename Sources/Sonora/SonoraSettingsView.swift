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
                DropletControlRow(title: "Connection", icon: "music.note") {
                    HStack(spacing: DroppySpacing.sm) {
                        DropletValuePill(text: connectionText)
                        if bridge.connection == .disconnected {
                            Button("Open Sonora") { bridge.launchSonora() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if let provider = bridge.connection.current?.provider, !provider.isEmpty {
                    DropletControlRow(title: "Provider", icon: SonoraFormatting.providerSymbol(provider)) {
                        DropletValuePill(text: SonoraFormatting.providerDisplayName(provider))
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Media player")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Sonora lyrics",
                        icon: "quote.bubble",
                        subtitle: "Uses synced lyrics from Sonora before falling back to LRCLIB.",
                        isOn: preferences.binding(.useSonoraLyrics)
                    )
                    DropletToggleRow(
                        title: "Suggested tracks in queue",
                        icon: "sparkles",
                        subtitle: "Shows Sonora\u{2019}s autoplay suggestions in Playing Next.",
                        isOn: preferences.binding(.includeSuggestedInQueue)
                    )
                    DropletToggleRow(
                        title: "Direct playback controls",
                        icon: "playpause",
                        subtitle: "Sends play, skip and seek over Sonora\u{2019}s socket instead of MediaRemote.",
                        isOn: preferences.binding(.useDirectTransport)
                    )
                }
            }
        }
    }

    private var connectionText: String {
        switch bridge.connection {
        case .disconnected: return "Not running"
        case .protocolMismatch: return "Needs an update"
        case .networkNotGranted: return "No network access"
        case .idle: return "Connected"
        case .loaded(let current): return current.isPlaying ? "Playing" : "Paused"
        }
    }
}
