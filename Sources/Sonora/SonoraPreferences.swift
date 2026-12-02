//
//  SonoraPreferences.swift
//  Sonora
//
//  The droplet's settings, stored in Droppy's preferences for this droplet
//  (`host.preferences`), never `UserDefaults.standard`.
//

import DroppyKit
import SwiftUI

@MainActor
struct SonoraPreferences {
    enum Key: String, CaseIterable {
        case useSonoraLyrics, includeSuggestedInQueue, useDirectTransport
    }

    /// `nil` before activation and after deactivation: every read is its default.
    let service: (any DropletPreferencesService)?

    var useSonoraLyrics: Bool { flag(.useSonoraLyrics) }
    var includeSuggestedInQueue: Bool { flag(.includeSuggestedInQueue) }
    var useDirectTransport: Bool { flag(.useDirectTransport) }

    func flag(_ key: Key) -> Bool {
        service?.value(forKey: key.rawValue, default: true) ?? true
    }

    func binding(_ key: Key) -> Binding<Bool> {
        let service = service
        return Binding(
            get: { service?.value(forKey: key.rawValue, default: true) ?? true },
            set: { service?.setValue($0, forKey: key.rawValue) }
        )
    }
}
