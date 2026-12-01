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
    @ObservedObject var droplet: SonoraDroplet
    @ObservedObject var store: SonoraStore

    var body: some View {
        let preferences = droplet.preferences
        DropletSettingsPane {
            DropletSettingsCard {
                DropletControlRow(title: "Connection", icon: "music.note") {
                    HStack(spacing: DroppySpacing.sm) {
                        DropletValuePill(text: connectionText)
                        if !store.connection.isConnected, store.connection != .networkNotGranted {
                            Button("Open Sonora") { store.launchSonora() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Widget")
            } content: {
                DropletSettingsCard {
                    accessoryRow(.leadingAccessory, title: "Left control", icon: "arrow.left.to.line", preferences: preferences)
                    accessoryRow(.trailingAccessory, title: "Right control", icon: "arrow.right.to.line", preferences: preferences)
                    DropletToggleRow(
                        title: "Lyric line",
                        icon: "quote.bubble",
                        subtitle: "Shows the synced line playing now under the artist.",
                        isOn: preferences.binding(.showLyricLine)
                    )
                    DropletToggleRow(
                        title: "Provider",
                        icon: "music.note.house",
                        subtitle: "Names the service that plays the track.",
                        isOn: preferences.binding(.showProviderBadge)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Around the notch")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Live activity",
                        icon: "waveform",
                        subtitle: "Keeps the cover beside the notch while Sonora has a track.",
                        isOn: preferences.binding(.enableLiveActivity)
                    )
                    DropletToggleRow(
                        title: "Action HUDs",
                        icon: "checkmark.bubble",
                        subtitle: "Confirms a like, shuffle, repeat or queue change on the notch.",
                        isOn: preferences.binding(.enableActionHUDs)
                    )
                    DropletToggleRow(
                        title: "Lock screen",
                        icon: "lock",
                        subtitle: "Shows the track on the lock screen.",
                        isOn: preferences.binding(.enableLockScreenStatus)
                    )
                    DropletToggleRow(
                        title: "Command Center",
                        icon: "menubar.rectangle",
                        subtitle: "Adds a Sonora tile under Droppy\u{2019}s menu bar icon.",
                        isOn: preferences.binding(.enableMenuBarExtra)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Shortcuts")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Keyboard shortcuts",
                        icon: "keyboard",
                        infoTip: "Play or pause, next track, like, and the queue and lyrics panel. None is set until you pick the keys."
                    ) {
                        Button("Assign") { droplet.openShortcuts() }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private var connectionText: String {
        switch store.connection {
        case .disconnected: return "Not running"
        case .protocolMismatch: return "Needs an update"
        case .networkNotGranted: return "No network access"
        case .idle: return "Connected"
        case .loaded(let current): return current.isPlaying ? "Playing" : "Paused"
        }
    }

    private func accessoryRow(
        _ key: SonoraPreferences.Key,
        title: String,
        icon: String,
        preferences: SonoraPreferences
    ) -> some View {
        let selected = preferences.accessory(key)
        return settingsUnifiedPickerRow(
            title: title,
            subtitle: "Beside play and pause when the widget is alone.",
            icon: icon,
            options: SonoraAccessoryAction.allCases,
            groupPosition: .only,
            isSelected: { $0 == selected },
            action: { preferences.setAccessory($0, for: key) }
        ) { option, isSelected, isEnabled in
            settingsUnifiedSegmentLabel(icon: option.systemImage, title: option.title, isSelected: isSelected, isEnabled: isEnabled)
        }
    }
}
