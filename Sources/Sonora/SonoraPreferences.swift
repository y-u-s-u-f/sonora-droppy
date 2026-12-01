//
//  SonoraPreferences.swift
//  Sonora
//
//  The droplet's settings, stored in Droppy's preferences for this droplet
//  (`host.preferences`), never `UserDefaults.standard`.
//

import DroppyKit
import SonoraCore
import SwiftUI

@MainActor
struct SonoraPreferences {
    enum Key: String, CaseIterable {
        case leadingAccessory, trailingAccessory
        case showLyricLine, showProviderBadge
        case enableLiveActivity, enableLockScreenStatus, enableMenuBarExtra, enableActionHUDs
    }

    /// `nil` before activation and after deactivation: every read is its default.
    let service: (any DropletPreferencesService)?

    var leadingAccessory: SonoraAccessoryAction { accessory(.leadingAccessory) }
    var trailingAccessory: SonoraAccessoryAction { accessory(.trailingAccessory) }
    var showLyricLine: Bool { flag(.showLyricLine) }
    var showProviderBadge: Bool { flag(.showProviderBadge) }
    /// Off until the user switches it on: it pins the notch (Good citizen).
    var enableLiveActivity: Bool { flag(.enableLiveActivity) }
    var enableLockScreenStatus: Bool { flag(.enableLockScreenStatus) }
    var enableMenuBarExtra: Bool { flag(.enableMenuBarExtra) }
    var enableActionHUDs: Bool { flag(.enableActionHUDs) }

    static func defaultFlag(_ key: Key) -> Bool {
        switch key {
        case .showLyricLine, .showProviderBadge, .enableActionHUDs: return true
        case .enableLiveActivity, .enableLockScreenStatus, .enableMenuBarExtra: return false
        case .leadingAccessory, .trailingAccessory: return false
        }
    }

    static func defaultAccessory(_ key: Key) -> SonoraAccessoryAction {
        key == .trailingAccessory ? .queue : .like
    }

    func flag(_ key: Key) -> Bool {
        service?.value(forKey: key.rawValue, default: Self.defaultFlag(key)) ?? Self.defaultFlag(key)
    }

    func accessory(_ key: Key) -> SonoraAccessoryAction {
        service?.value(forKey: key.rawValue, as: SonoraAccessoryAction.self) ?? Self.defaultAccessory(key)
    }

    func binding(_ key: Key) -> Binding<Bool> {
        let service = service
        return Binding(
            get: { service?.value(forKey: key.rawValue, default: Self.defaultFlag(key)) ?? Self.defaultFlag(key) },
            set: { service?.setValue($0, forKey: key.rawValue) }
        )
    }

    func setAccessory(_ action: SonoraAccessoryAction, for key: Key) {
        service?.setValue(action, forKey: key.rawValue)
    }
}
