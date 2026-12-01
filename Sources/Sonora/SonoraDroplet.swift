//
//  SonoraDroplet.swift
//  Sonora
//

import Combine
import DroppyKit
import SonoraCore
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(SonoraPrincipal)
public final class SonoraPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { SonoraDroplet() }
}

/// Sonora's player on the shelf, beside the notch, on the lock screen and in
/// the Command Center, talking to the Sonora app over its own socket.
@MainActor
public final class SonoraDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in the bundle's Info.plist and `id` in
    /// droplet.json. The loader refuses the bundle if the three disagree.
    public nonisolated static let id: DropletID = "sonora"

    static let widgetID: ShelfWidgetID = "sonora"
    static let panelID: ExpandedSurfaceID = "sonora.panel"

    let store: SonoraStore
    private(set) var host: DropletHost?
    private var cancellables: Set<AnyCancellable> = []
    private var publishedActivityKey: ActivityKey?
    private var publishedLockEntry: LockScreenStatusEntry?
    let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)
    let lockScreenSubject = CurrentValueSubject<LockScreenStatusEntry?, Never>(nil)

    static let shortcutIDs = ["sonora.toggle", "sonora.next", "sonora.like", "sonora.browser"]

    public override init() {
        store = SonoraStore()
        super.init()
    }

    var preferences: SonoraPreferences { SonoraPreferences(service: host?.preferences) }

    // MARK: Lifecycle

    public func activate(host: DropletHost) throws {
        self.host = host

        store.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        store.$connection
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.publishSurfaces() }
            .store(in: &cancellables)
        host.preferences.didChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.applyPreferences()
            }
            .store(in: &cancellables)
        store.onFeedback = { [weak self] feedback in self?.announce(feedback) }

        registerShortcuts(on: host)

        applyPreferences()
        store.start(host: host)
    }

    public func deactivate() {
        if let host {
            Self.shortcutIDs.forEach { host.shortcuts.unregister(id: $0) }
            host.notchSurface.dismissExpandedSurface(Self.panelID)
        }
        cancellables.removeAll()
        store.onFeedback = nil
        store.stop()
        publishedActivityKey = nil
        publishedLockEntry = nil
        activitySubject.send(nil)
        lockScreenSubject.send(nil)
        host = nil
    }

    private func applyPreferences() {
        let preferences = preferences
        store.setWantsPositionWhileHidden(preferences.enableLiveActivity)
        publishSurfaces()
    }

    // MARK: Opening things

    /// Opens the queue, lyrics, search and more beside the notch.
    func openPanel(_ tab: SonoraExpandedTab) {
        store.activeTab = tab
        guard let host else { return }
        if host.notchSurface.presentExpandedSurface(ExpandedSurfacePresentationRequest(surfaceID: Self.panelID)) == nil {
            store.showStatus("Droppy could not open the panel right now.")
        }
    }

    func openSettings() {
        _ = host?.workspace.openSettings()
    }

    func openShortcuts() {
        _ = host?.workspace.openShortcuts()
    }

    func copyToPasteboard(_ text: String) {
        _ = host?.workspace.copyToPasteboard(text)
    }

    /// Lets the panel's search field take keystrokes (`shelf-write`).
    func requestKeyboardFocus() {
        _ = host?.shelf.requestKeyboardFocus()
    }

    // MARK: Shortcuts

    private func registerShortcuts(on host: DropletHost) {
        let entries: [(String, String, @MainActor @Sendable (SonoraDroplet) -> Void)] = [
            ("sonora.toggle", "Play or pause Sonora", { $0.store.toggle() }),
            ("sonora.next", "Next track in Sonora", { $0.store.next() }),
            ("sonora.like", "Like the current track in Sonora", { $0.store.toggleLike() }),
            ("sonora.browser", "Open Sonora\u{2019}s queue and lyrics", { $0.openPanel($0.store.activeTab) }),
        ]
        for (id, title, action) in entries {
            host.shortcuts.register(id: id, title: title, defaultShortcut: nil) { [weak self] in
                guard let self else { return }
                action(self)
            }
        }
    }

    // MARK: HUDs

    /// Says on the notch that an action the user took went through: one
    /// glyph at the outer left, the words at the outer right.
    private func announce(_ feedback: SonoraFeedback) {
        guard let host, preferences.enableActionHUDs else { return }
        let symbol: String
        let text: String
        switch feedback {
        case .liked(let liked):
            symbol = liked ? "heart.fill" : "heart"
            text = liked ? "Liked" : "Removed from likes"
        case .shuffle(let on):
            symbol = "shuffle"
            text = on ? "Shuffle on" : "Shuffle off"
        case .repeatMode(let mode):
            symbol = mode == .one ? "repeat.1" : "repeat"
            text = mode == .off ? "Repeat off" : (mode == .all ? "Repeat all" : "Repeat one")
        case .muted(let muted):
            symbol = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
            text = muted ? "Muted" : "Unmuted"
        case .queued(let placement):
            symbol = placement == .now ? "play.fill" : "text.line.first.and.arrowtriangle.forward"
            text = placement == .now ? "Playing now" : (placement == .next ? "Plays next" : "Added to queue")
        }
        let request = DropletHUDRequest(id: "sonora.action", accessibilityLabel: text) {
            Image(systemName: symbol)
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
        } trailing: {
            Text(verbatim: text)
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                .lineLimit(1)
        }
        // A refusal is normal (another HUD holds the notch); never retried.
        _ = host.hud.present(request)
    }

    // MARK: Live activity and lock screen

    /// What the live activity row shows; it is republished only when this changes.
    private struct ActivityKey: Equatable {
        let title: String
        let isPlaying: Bool
    }

    private func publishSurfaces() {
        let preferences = preferences
        let current = store.current

        let activity = current.flatMap { current -> ActivityKey? in
            guard preferences.enableLiveActivity, host != nil else { return nil }
            return ActivityKey(title: current.track.title, isPlaying: current.isPlaying)
        }
        if activity != publishedActivityKey {
            publishedActivityKey = activity
            activitySubject.send(activity.map { key in
                let store = store
                return LiveActivityState(
                    priority: .status,
                    kind: .nowPlaying,
                    accessibilityTitle: key.isPlaying ? "Sonora is playing \(key.title)" : "Sonora is paused on \(key.title)",
                    accessibilityValue: { [weak store] in
                        guard let current = store?.current else { return "" }
                        return "\(SonoraFormatting.formatDuration(current.position)) of \(SonoraFormatting.formatDuration(current.track.duration))"
                    },
                    expandedWidgetID: Self.widgetID.rawValue
                )
            })
        }

        let entry = current.flatMap { current -> LockScreenStatusEntry? in
            guard preferences.enableLockScreenStatus, host != nil else { return nil }
            let artists = SonoraFormatting.cleanArtistLine(current.track.artists)
            return LockScreenStatusEntry(
                id: "sonora.now-playing",
                systemImage: current.isPlaying ? "play.fill" : "pause.fill",
                text: current.track.title,
                detail: artists.isEmpty ? nil : artists,
                roundedCenterText: current.isPlaying ? "\u{266A}" : "II",
                roundedBottomText: current.track.title,
                ticksEverySecond: false
            )
        }
        if entry != publishedLockEntry {
            publishedLockEntry = entry
            lockScreenSubject.send(entry)
        }
    }
}

// MARK: - Shelf widget

/// `ShelfWidgetCompositionProviding` refines `ShelfWidgetProviding`: Droppy
/// owns the widget's box and the droplet returns only its content.
extension SonoraDroplet: ShelfWidgetCompositionProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        [
            ShelfWidgetDescriptor(
                id: Self.widgetID,
                title: "Sonora",
                systemImage: "music.note",
                layoutTraits: ShelfWidgetLayoutTraits(
                    // Content heights: the cover beside the title, artist,
                    // progress and lyric line, then the transport row;
                    // Droppy adds the insets its clip needs. Alone the cover
                    // stage wraps beside the camera where it fits.
                    single: ShelfWidgetModeSize(width: 420, contentHeight: 146),
                    split: ShelfWidgetModeSize(width: 240, contentHeight: 120),
                    splitMinimumWidth: 196,
                    header: .standard
                ),
                focusPolicy: .none,
                searchKeywords: ["music", "player", "now playing", "queue", "lyrics", "sonora"]
            )
        ]
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        AnyView(SonoraWidget(droplet: self, store: store, mountLayout: layout))
    }
}

// MARK: - Expanded surface

extension SonoraDroplet: ExpandedSurfaceHosting, ExpandedSurfaceProviding {
    public var expandedSurfaceProvider: (any ExpandedSurfaceProviding)? { self }

    public var expandedSurfaces: [ExpandedSurfaceDescriptor] {
        [
            ExpandedSurfaceDescriptor(
                id: Self.panelID,
                title: "Sonora",
                systemImage: "music.note.list",
                suppresses: [.shelfWidgets, .autoCollapse]
            )
        ]
    }

    public func makeExpandedSurfaceView(_ id: ExpandedSurfaceID, context: ExpandedSurfaceContext) -> AnyView {
        AnyView(SonoraPanel(droplet: self, store: store, context: context))
    }

    public func expandedSurfaceSize(_ id: ExpandedSurfaceID, fitting proposal: ExpandedSurfaceSizeProposal) -> CGSize? {
        // Wide enough for a queue row's title and its controls, tall
        // enough for eight rows; never past the host's ceiling.
        CGSize(
            width: min(proposal.maximumSize.width, max(proposal.standardSize.width, 440)),
            height: min(proposal.maximumSize.height, max(proposal.standardSize.height, 380))
        )
    }
}

// MARK: - Live activity

extension SonoraDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        AnyView(SonoraCompactLeading(store: store, context: context))
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        AnyView(SonoraCompactTrailing(store: store))
    }

    /// Not mounted: hovering or clicking the row opens the shelf.
    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }
}

// MARK: - Lock screen

extension SonoraDroplet: LockScreenStatusProviding {
    public var lockScreenStatus: AnyPublisher<LockScreenStatusEntry?, Never> {
        lockScreenSubject.eraseToAnyPublisher()
    }
}

// MARK: - Command Center

extension SonoraDroplet: MenuBarExtraProviding {
    /// Called again on every broadcast and preference change, so switching
    /// "Show in Command Center" applies at once.
    public func makeMenuBarExtra() -> MenuBarExtraDescriptor? {
        guard preferences.enableMenuBarExtra else { return nil }
        return MenuBarExtraDescriptor(title: "Sonora", systemImage: "music.note") { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(SonoraMenuBarView(droplet: self, store: self.store))
        }
    }
}

// MARK: - Settings

extension SonoraDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(SonoraSettingsView(droplet: self, store: store))
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(title: "Widget controls", keywords: ["accessory", "like", "shuffle", "repeat", "queue", "lyrics"]),
            SettingsSearchEntry(title: "Live activity", keywords: ["notch", "now playing"]),
            SettingsSearchEntry(title: "Lock screen", keywords: ["lock"]),
            SettingsSearchEntry(title: "Command Center", keywords: ["menu bar"]),
        ]
    }
}

// MARK: - HUD

/// HUDs say that an action the user took went through (Settings, "Action HUDs").
extension SonoraDroplet: HUDPresenting {}

// MARK: - droppy://droplet/sonora/<action>

extension SonoraDroplet: DropletURLHandling {
    static let maximumURLQueryLength = 200

    public func handle(_ request: DropletURLRequest) {
        switch request.path.lowercased() {
        case "toggle": store.toggle()
        case "play": store.play()
        case "pause": store.pause()
        case "next": store.next()
        case "prev", "previous": store.previous()
        case "like": store.toggleLike()
        case "shuffle": store.toggleShuffle()
        case "repeat": store.cycleRepeat()
        case "queue": openPanel(.queue)
        case "lyrics": openPanel(.lyrics)
        case "search":
            if let text = request.query["q"]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                store.searchQuery = String(text.prefix(Self.maximumURLQueryLength))
                store.search()
            }
            openPanel(.search)
        case "providers", "more": openPanel(.controls)
        case "": openPanel(store.activeTab)
        default: break
        }
    }
}

// MARK: - MCP tools

extension SonoraDroplet: MCPToolProviding {
    public var mcpTools: [DropletMCPTool] {
        [
            DropletMCPTool(
                name: "sonora_now_playing",
                title: "Now playing in Sonora",
                summary: "The track Sonora is playing, its position, volume, shuffle, repeat, provider and source, or null when nothing is loaded.",
                inputSchemaJSON: #"{"type":"object","properties":{}}"#
            ),
            DropletMCPTool(
                name: "sonora_playback",
                title: "Control Sonora playback",
                summary: "Play, pause, toggle, skip, go back, like, shuffle, cycle repeat, seek to a second, or set the volume. Returns the current track after the change.",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["play","pause","toggle","next","previous","like","shuffle","repeat","seek","volume"]},"seconds":{"type":"integer","minimum":0,"description":"For seek: seconds into the track."},"volume":{"type":"integer","minimum":0,"maximum":100,"description":"For volume."}},"required":["action"]}"#
            ),
            DropletMCPTool(
                name: "sonora_queue",
                title: "Sonora queue",
                summary: "Lists the queue, or plays, plays next or queues a link from sonora_search.",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["list","play","play-next","add"]},"link":{"type":"string","description":"A link of the current provider, as sonora_search returns it."}},"required":["action"]}"#
            ),
            DropletMCPTool(
                name: "sonora_search",
                title: "Search with Sonora",
                summary: "Searches Sonora's current provider and returns hits with the link the queue tool takes.",
                inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"kind":{"type":"string","enum":["song","album","artist","playlist"]},"limit":{"type":"integer","minimum":1,"maximum":50}},"required":["query"]}"#
            ),
            DropletMCPTool(
                name: "sonora_provider",
                title: "Sonora provider",
                summary: "Lists Sonora's providers and which one is current, or switches to one with a stored account.",
                inputSchemaJSON: #"{"type":"object","properties":{"slug":{"type":"string","description":"Switch to this provider; leave out to list."}}}"#
            ),
        ]
    }

    public func performMCPTool(named name: String, argumentsJSON: String) async throws -> String {
        guard host?.isGranted(.networkClient) == true else { throw SonoraMCPError.networkNotGranted }
        let arguments = try SonoraMCPArguments(json: argumentsJSON)
        let client = SonoraSocketClient()
        func run(_ request: SonoraRequest, timeout: TimeInterval = 10) async throws -> SonoraReply {
            try Task.checkCancellation()
            guard host?.isGranted(.networkClient) == true else { throw SonoraMCPError.networkNotGranted }
            let reply = try await client.exchange(request, timeout: timeout)
            if case .failed(let failure) = reply { throw failure }
            return reply
        }
        func runSerialized(_ request: SonoraRequest, timeout: TimeInterval = 10) async throws -> SonoraReply {
            try await store.serializedQueueOperation {
                try await run(request, timeout: timeout)
            }
        }
        func current() async throws -> String {
            guard case .value(.current(let value)) = try await run(.playback(.currentTrack)) else { throw SonoraClientError.unexpectedReply }
            return try Self.json(value)
        }

        switch name {
        case "sonora_now_playing":
            return try await current()
        case "sonora_playback":
            let request: SonoraRequest
            let serializesWithQueue: Bool
            switch try arguments.requiredString("action") {
            case "play": request = .playback(.play); serializesWithQueue = false
            case "pause": request = .playback(.pause); serializesWithQueue = false
            case "toggle": request = .playback(.toggle); serializesWithQueue = false
            case "next": request = .playback(.next); serializesWithQueue = true
            case "previous": request = .playback(.previous); serializesWithQueue = true
            case "like": request = .like(.toggle); serializesWithQueue = false
            case "shuffle": request = .playback(.shuffle(.toggle)); serializesWithQueue = false
            case "repeat": request = .playback(.repeatMode((store.current?.repeatMode ?? .off).next)); serializesWithQueue = false
            case "seek":
                guard let seconds = try arguments.integer("seconds", in: 0...Int.max) else { throw SonoraMCPError.missing("seconds") }
                request = .playback(.seekTime(.to(UInt64(seconds))))
                serializesWithQueue = false
            case "volume":
                guard let volume = try arguments.integer("volume", in: 0...100) else { throw SonoraMCPError.missing("volume") }
                request = .playback(.volume(.to(UInt8(volume))))
                serializesWithQueue = false
            case let action:
                throw SonoraMCPError.invalid("action", action)
            }
            if serializesWithQueue {
                _ = try await runSerialized(request)
            } else {
                _ = try await run(request)
            }
            return try await current()
        case "sonora_queue":
            let action = try arguments.requiredString("action")
            let placement: (([SonoraItem]) -> SonoraQueueCommand)
            switch action {
            case "list":
                guard case .value(.queue(let queue)) = try await run(.queue(.snapshot)) else { throw SonoraClientError.unexpectedReply }
                return try Self.json(queue)
            case "play": placement = SonoraQueueCommand.play
            case "play-next": placement = SonoraQueueCommand.playNext
            case "add": placement = SonoraQueueCommand.add
            default: throw SonoraMCPError.invalid("action", action)
            }
            guard let link = try arguments.string("link"), !link.isEmpty else { throw SonoraMCPError.missing("link") }
            _ = try await runSerialized(.queue(placement([.link(link)])), timeout: 30)
            return #"{"ok":true}"#
        case "sonora_search":
            guard let text = try arguments.string("query"), !text.isEmpty else { throw SonoraMCPError.missing("query") }
            let kind = try arguments.string("kind").map { raw in
                guard let kind = SonoraSearchKind(rawValue: raw) else { throw SonoraMCPError.invalid("kind", raw) }
                return kind
            }
            let limit = UInt16(try arguments.integer("limit", in: 1...50) ?? 10)
            guard case .value(.hits(let hits)) = try await run(.search(SonoraSearchQuery(text: text, kind: kind, limit: limit)), timeout: 30) else {
                throw SonoraClientError.unexpectedReply
            }
            return try Self.json(hits)
        case "sonora_provider":
            if let slug = try arguments.string("slug"), !slug.isEmpty {
                _ = try await run(.provider(.current(slug)), timeout: 60)
            }
            guard case .value(.providers(let providers)) = try await run(.provider(.list)) else { throw SonoraClientError.unexpectedReply }
            return try Self.json(providers)
        default:
            throw SonoraMCPError.unknownTool(name)
        }
    }

    private static func json<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

/// A tool call's arguments, checked against the tool's schema before
/// anything reaches Sonora.
struct SonoraMCPArguments {
    private let values: [String: Any]

    init(json: String) throws {
        guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            values = [:]
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)), let values = object as? [String: Any] else {
            throw SonoraMCPError.malformedArguments
        }
        self.values = values
    }

    func string(_ key: String) throws -> String? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        guard let string = value as? String else { throw SonoraMCPError.invalid(key, "\(value)") }
        return string
    }

    func requiredString(_ key: String) throws -> String {
        guard let string = try string(key) else { throw SonoraMCPError.missing(key) }
        return string
    }

    /// A whole number in `range`; a fraction, a Boolean, an out-of-range
    /// integer or a string is refused without floating-point rounding.
    func integer(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number)
        else { throw SonoraMCPError.invalid(key, "\(value)") }
        var raw: Int64 = 0
        guard CFNumberGetValue(number, .sInt64Type, &raw),
              let integer = Int(exactly: raw),
              range.contains(integer)
        else { throw SonoraMCPError.invalid(key, "\(value)") }
        return integer
    }
}

enum SonoraMCPError: Error, LocalizedError {
    case missing(String)
    case invalid(String, String)
    case malformedArguments
    case networkNotGranted
    case unknownTool(String)

    var errorDescription: String? {
        switch self {
        case .missing(let argument): return "The \(argument) argument is missing."
        case .invalid(let argument, let value): return "The \(argument) argument cannot be \(value)."
        case .malformedArguments: return "The arguments are not a JSON object."
        case .networkNotGranted: return "Sonora\u{2019}s droplet has no network access, so it cannot reach Sonora\u{2019}s socket. Allow it in the droplet\u{2019}s settings."
        case .unknownTool(let name): return "Sonora has no tool called \(name)."
        }
    }
}
