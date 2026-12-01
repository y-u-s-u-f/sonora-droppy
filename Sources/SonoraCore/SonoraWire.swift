//
//  SonoraWire.swift
//  SonoraCore
//
//  Sonora's IPC protocol, version 2: one newline-terminated JSON envelope
//  `{"v":2,"body":…}` each way, one request per connection. The types mirror
//  `crates/cli/src/commands.rs` and `crates/cli/src/wire.rs` (Sonora 0.51.1),
//  which serde encodes externally tagged in kebab case: a unit variant is a
//  bare string (`"done"`), any other variant a one-key object
//  (`{"value":{"volume":100}}`).
//

import Foundation

public enum SonoraProtocol {
    /// `wire::VERSION`. Sonora bumps it on every breaking change.
    public static let version: UInt32 = 2
}

// MARK: - Shared enums

public enum SonoraPlaybackState: String, Codable, Sendable, Equatable {
    case playing, paused, loading, idle
}

public enum SonoraRepeat: String, Codable, Sendable, Equatable, CaseIterable {
    case off, all, one

    /// Off, then the whole queue, then the one track, then off again.
    public var next: SonoraRepeat {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

public enum SonoraSearchKind: String, Codable, Sendable, Equatable, CaseIterable {
    case song, album, artist, playlist
}

public enum SonoraSwitch: String, Codable, Sendable, Equatable {
    case on, off, toggle
}

public enum SonoraOriginKind: String, Codable, Sendable, Equatable {
    case album, playlist, artist, radio, liked, local
    case albumRadio = "album-radio"
    case playlistRadio = "playlist-radio"
    case artistRadio = "artist-radio"
}

public enum SonoraQueueEntryKind: String, Codable, Sendable, Equatable {
    case context, queued, suggested
}

public enum SonoraLyricsStatus: String, Codable, Sendable, Equatable {
    case idle, disabled, loading, ready, instrumental, missing, failed
}

// MARK: - Models

public struct SonoraTrack: Codable, Sendable, Equatable {
    public var id: String?
    public var title: String
    public var artists: [String]
    public var album: String
    public var cover: String?
    /// Whole seconds.
    public var duration: UInt64

    public init(id: String?, title: String, artists: [String], album: String, cover: String?, duration: UInt64) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.cover = cover
        self.duration = duration
    }
}

public struct SonoraOrigin: Codable, Sendable, Equatable {
    public var kind: SonoraOriginKind
    /// Empty for liked songs.
    public var id: String
    public var name: String?

    public init(kind: SonoraOriginKind, id: String, name: String?) {
        self.kind = kind
        self.id = id
        self.name = name
    }
}

public struct SonoraCurrent: Codable, Sendable, Equatable {
    public var state: SonoraPlaybackState
    public var track: SonoraTrack
    /// Whole seconds into the track.
    public var position: UInt64
    public var volume: UInt8
    public var shuffle: Bool
    public var repeatMode: SonoraRepeat
    public var provider: String?
    public var liked: Bool
    public var origin: SonoraOrigin?

    enum CodingKeys: String, CodingKey {
        case state, track, position, volume, shuffle, provider, liked, origin
        case repeatMode = "repeat"
    }

    public init(
        state: SonoraPlaybackState,
        track: SonoraTrack,
        position: UInt64,
        volume: UInt8,
        shuffle: Bool,
        repeatMode: SonoraRepeat,
        provider: String?,
        liked: Bool,
        origin: SonoraOrigin?
    ) {
        self.state = state
        self.track = track
        self.position = position
        self.volume = volume
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.provider = provider
        self.liked = liked
        self.origin = origin
    }

    /// `provider`, `liked` and `origin` are `#[serde(default)]` upstream.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(SonoraPlaybackState.self, forKey: .state)
        track = try container.decode(SonoraTrack.self, forKey: .track)
        position = try container.decode(UInt64.self, forKey: .position)
        volume = try container.decode(UInt8.self, forKey: .volume)
        shuffle = try container.decode(Bool.self, forKey: .shuffle)
        repeatMode = try container.decode(SonoraRepeat.self, forKey: .repeatMode)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        liked = try container.decodeIfPresent(Bool.self, forKey: .liked) ?? false
        origin = try container.decodeIfPresent(SonoraOrigin.self, forKey: .origin)
    }

    public var isPlaying: Bool { state == .playing }

    /// What the queue, the lyrics and the session hang off. A position tick
    /// leaves it alone; a new track, provider or source changes it.
    public var contextKey: SonoraContextKey {
        SonoraContextKey(trackID: track.id, title: track.title, provider: provider, origin: origin)
    }
}

public struct SonoraContextKey: Sendable, Equatable {
    public var trackID: String?
    public var title: String
    public var provider: String?
    public var origin: SonoraOrigin?

    public init(trackID: String?, title: String, provider: String?, origin: SonoraOrigin?) {
        self.trackID = trackID
        self.title = title
        self.provider = provider
        self.origin = origin
    }
}

public struct SonoraQueueEntry: Codable, Sendable, Equatable {
    public var track: SonoraTrack
    public var kind: SonoraQueueEntryKind
    /// Absent when another device steers playback; the queue is then read-only.
    public var uid: String?

    public init(track: SonoraTrack, kind: SonoraQueueEntryKind, uid: String?) {
        self.track = track
        self.kind = kind
        self.uid = uid
    }
}

public struct SonoraQueueSnapshot: Codable, Sendable, Equatable {
    public var previous: [SonoraQueueEntry]
    public var current: SonoraQueueEntry?
    public var upcoming: [SonoraQueueEntry]
    public var truncated: Bool

    enum CodingKeys: String, CodingKey { case previous, current, upcoming, truncated }

    public init(previous: [SonoraQueueEntry], current: SonoraQueueEntry?, upcoming: [SonoraQueueEntry], truncated: Bool) {
        self.previous = previous
        self.current = current
        self.upcoming = upcoming
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        previous = try container.decode([SonoraQueueEntry].self, forKey: .previous)
        current = try container.decodeIfPresent(SonoraQueueEntry.self, forKey: .current)
        upcoming = try container.decode([SonoraQueueEntry].self, forKey: .upcoming)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }

    /// Every queue edit is refused while another device steers playback.
    public var isEditable: Bool {
        upcoming.allSatisfy { $0.uid != nil } && current.map { $0.uid != nil } ?? true
    }
}

public struct SonoraLyricsLine: Codable, Sendable, Equatable {
    /// Milliseconds into the track; `nil` for plain lyrics.
    public var startMs: UInt64?
    public var text: String
    public var romanized: String?

    enum CodingKeys: String, CodingKey {
        case text, romanized
        case startMs = "start_ms"
    }

    public init(startMs: UInt64?, text: String, romanized: String?) {
        self.startMs = startMs
        self.text = text
        self.romanized = romanized
    }
}

public struct SonoraLyricsSnapshot: Codable, Sendable, Equatable {
    public var state: SonoraLyricsStatus
    public var source: String?
    public var instrumental: Bool
    public var synced: Bool
    public var current: SonoraLyricsLine?
    public var next: SonoraLyricsLine?
    public var lines: [SonoraLyricsLine]
    public var truncated: Bool

    enum CodingKeys: String, CodingKey { case state, source, instrumental, synced, current, next, lines, truncated }

    public init(
        state: SonoraLyricsStatus,
        source: String?,
        instrumental: Bool,
        synced: Bool,
        current: SonoraLyricsLine?,
        next: SonoraLyricsLine?,
        lines: [SonoraLyricsLine],
        truncated: Bool
    ) {
        self.state = state
        self.source = source
        self.instrumental = instrumental
        self.synced = synced
        self.current = current
        self.next = next
        self.lines = lines
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(SonoraLyricsStatus.self, forKey: .state)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        instrumental = try container.decode(Bool.self, forKey: .instrumental)
        synced = try container.decode(Bool.self, forKey: .synced)
        current = try container.decodeIfPresent(SonoraLyricsLine.self, forKey: .current)
        next = try container.decodeIfPresent(SonoraLyricsLine.self, forKey: .next)
        lines = try container.decode([SonoraLyricsLine].self, forKey: .lines)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

public struct SonoraSearchHit: Codable, Sendable, Equatable, Identifiable {
    public var kind: SonoraSearchKind
    public var id: String
    public var title: String
    /// Artists joined with ", ", a playlist's owner, or empty; may carry
    /// stray whitespace from the provider (see ``SonoraFormatting/cleanSearchBy(_:)``).
    public var by: String
    public var duration: UInt64?
    /// What `queue add` / `play-next` / `play` take.
    public var link: String

    enum CodingKeys: String, CodingKey { case kind, id, title, by, duration, link }

    public init(kind: SonoraSearchKind, id: String, title: String, by: String, duration: UInt64?, link: String) {
        self.kind = kind
        self.id = id
        self.title = title
        self.by = by
        self.duration = duration
        self.link = link
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(SonoraSearchKind.self, forKey: .kind)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try container.decode(String.self, forKey: .title)
        by = try container.decode(String.self, forKey: .by)
        duration = try container.decodeIfPresent(UInt64.self, forKey: .duration)
        link = try container.decode(String.self, forKey: .link)
    }
}

public struct SonoraProvider: Codable, Sendable, Equatable, Identifiable {
    public var slug: String
    /// Signed in on this Mac.
    public var stored: Bool
    public var current: Bool

    public var id: String { slug }

    public init(slug: String, stored: Bool, current: Bool) {
        self.slug = slug
        self.stored = stored
        self.current = current
    }
}

public struct SonoraSessionInfo: Codable, Sendable, Equatable {
    public var code: String
    public var provider: String
    public var hosting: Bool
    public var members: [String]

    public init(code: String, provider: String, hosting: Bool, members: [String]) {
        self.code = code
        self.provider = provider
        self.hosting = hosting
        self.members = members
    }
}

public struct SonoraPlaylistSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var isPublic: Bool
    public var owned: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, owned
        case isPublic = "public"
    }

    public init(id: String, name: String, isPublic: Bool, owned: Bool) {
        self.id = id
        self.name = name
        self.isPublic = isPublic
        self.owned = owned
    }
}

// MARK: - Requests

/// What `queue add` and friends take.
public enum SonoraItem: Sendable, Equatable {
    case link(String)
    /// An absolute file path.
    case path(String)
    case search(text: String, kind: SonoraSearchKind)
    case local(text: String, kind: SonoraSearchKind)
}

public enum SonoraVolumeLevel: Sendable, Equatable {
    case to(UInt8)
    case by(Int8)
}

public enum SonoraSeekTime: Sendable, Equatable {
    case to(UInt64)
    case by(Int64)
}

public enum SonoraPlaybackCommand: Sendable, Equatable {
    case play, pause, toggle, next, previous
    /// A percentage of the track, 0...100.
    case seek(UInt8)
    case seekTime(SonoraSeekTime)
    case currentTrack
    /// `nil` reads the volume.
    case volume(SonoraVolumeLevel?)
    /// `nil` reads the state.
    case mute(SonoraSwitch?)
    case shuffle(SonoraSwitch?)
    case repeatMode(SonoraRepeat?)
}

public enum SonoraQueueCommand: Sendable, Equatable {
    case snapshot
    case add([SonoraItem])
    case playNext([SonoraItem])
    /// 1-based: 1 plays next.
    case at(items: [SonoraItem], position: Int)
    case play([SonoraItem])
    case remove(uid: String)
    /// `gap` is a 0-based insertion gap: 0 is the front, which plays next.
    case move(uid: String, gap: Int)
    case clearUpcoming
}

public enum SonoraProviderCommand: Sendable, Equatable {
    case list
    /// `nil` reads the current provider; a slug switches to it.
    case current(String?)
}

public enum SonoraSessionCommand: Sendable, Equatable {
    case status, start, leave
    case join(String?)
}

public enum SonoraPlaylistCommand: Sendable, Equatable {
    case list
    case create(name: String, tracks: [String], local: Bool)
    case rename(id: String, name: String)
    case visibility(id: String, isPublic: Bool)
    case addTracks(id: String, tracks: [String])
    case removeTracks(id: String, tracks: [String])
    case delete(id: String)
}

public struct SonoraSearchQuery: Sendable, Equatable {
    public var text: String
    public var kind: SonoraSearchKind?
    public var limit: UInt16

    public init(text: String, kind: SonoraSearchKind?, limit: UInt16) {
        self.text = text
        self.kind = kind
        self.limit = limit
    }
}

public enum SonoraRequest: Sendable, Equatable {
    case playback(SonoraPlaybackCommand)
    case queue(SonoraQueueCommand)
    case provider(SonoraProviderCommand)
    case search(SonoraSearchQuery)
    case watch(position: Bool)
    case session(SonoraSessionCommand)
    case playlists(SonoraPlaylistCommand)
    case lyrics
    /// `nil` reads whether the current track is liked.
    case like(SonoraSwitch?)
}

// MARK: - Replies

public enum SonoraWireValue: Sendable, Equatable {
    case current(SonoraCurrent?)
    case volume(UInt8)
    case muted(Bool)
    case shuffle(Bool)
    case repeatMode(SonoraRepeat)
    case providers([SonoraProvider])
    case provider(String?)
    case hits([SonoraSearchHit])
    case session(SonoraSessionInfo?)
    case queue(SonoraQueueSnapshot)
    case lyrics(SonoraLyricsSnapshot)
    case liked(Bool)
    case playlists([SonoraPlaylistSummary])
}

/// Every refusal `wire::Failure` names.
public enum SonoraWireFailure: Error, Sendable, Equatable, LocalizedError {
    case version(UInt32)
    case malformed
    case unsupported
    case signedOut
    case noCurrentTrack
    case missingTrackId
    case otherProvider(link: String, current: String)
    case unqueueable(String)
    case unreadable(String)
    case unfetched(String)
    case unknownProvider(String)
    case noAccount(String)
    case signInFailed(String)
    case busy
    case favoriteUpdateFailed
    case nothingFound(String)
    case steeredReadOnly
    case accountChanged
    case readOnlyPlaylist
    case unknownQueueEntry(String)

    public var errorDescription: String? {
        switch self {
        case .version(let version): return "Sonora speaks protocol \(version), not \(SonoraProtocol.version). Update Sonora or this droplet."
        case .malformed: return "Sonora could not read the request."
        case .unsupported: return "This version of Sonora cannot do that."
        case .signedOut: return "No provider is signed in."
        case .noCurrentTrack: return "There is no current track."
        case .missingTrackId: return "The current track has no provider id."
        case .otherProvider(let link, let current): return "The link \(link) is for another provider, but \(SonoraFormatting.providerDisplayName(current)) is the current one."
        case .unqueueable(let item): return "\u{201C}\(item)\u{201D} cannot be queued."
        case .unreadable(let path): return "Cannot read \u{201C}\(path)\u{201D}."
        case .unfetched(let link): return "Cannot fetch \u{201C}\(link)\u{201D}."
        case .unknownProvider(let slug): return "No provider is called \u{201C}\(slug)\u{201D}."
        case .noAccount(let slug): return "There is no stored \(SonoraFormatting.providerDisplayName(slug)) account. Sign in from Sonora."
        case .signInFailed(let slug): return "Could not sign in to \(SonoraFormatting.providerDisplayName(slug))."
        case .busy: return "Sonora is busy; try again in a moment."
        case .favoriteUpdateFailed: return "Could not update the current track\u{2019}s favorite state."
        case .nothingFound(let query): return "Nothing found for \u{201C}\(query)\u{201D}."
        case .steeredReadOnly: return "Another device has playback; its queue cannot be edited here."
        case .accountChanged: return "The account changed while the command was waiting."
        case .readOnlyPlaylist: return "The provider picks this playlist\u{2019}s tracks, so it cannot be edited."
        case .unknownQueueEntry: return "That track is no longer in the upcoming queue."
        }
    }
}

public enum SonoraReply: Sendable, Equatable {
    case done
    case value(SonoraWireValue)
    case failed(SonoraWireFailure)
}

// MARK: - Coding

/// One key of an externally tagged serde enum.
struct SonoraTag: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringLiteral value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private extension Encoder {
    /// A unit variant: the bare tag.
    func encodeUnit(_ tag: String) throws {
        var container = singleValueContainer()
        try container.encode(tag)
    }

    /// A newtype variant: `{tag: value}`. An `Optional` payload encodes `null`.
    func encodeVariant<Payload: Encodable>(_ tag: String, _ payload: Payload) throws {
        var container = container(keyedBy: SonoraTag.self)
        try container.encode(payload, forKey: SonoraTag(tag))
    }

    /// A struct variant: `{tag: {field: value, …}}`.
    func encodeStruct(_ tag: String, _ fields: (inout KeyedEncodingContainer<SonoraTag>) throws -> Void) throws {
        var container = container(keyedBy: SonoraTag.self)
        var nested = container.nestedContainer(keyedBy: SonoraTag.self, forKey: SonoraTag(tag))
        try fields(&nested)
    }
}

/// The tag and payload decoder of one externally tagged value.
private enum SonoraTagged {
    case unit(String)
    case variant(String, KeyedDecodingContainer<SonoraTag>)

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let tag = try? single.decode(String.self) {
            self = .unit(tag)
            return
        }
        let container = try decoder.container(keyedBy: SonoraTag.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "expected one variant tag"))
        }
        self = .variant(key.stringValue, container)
    }

    func unknown(_ decoder: Decoder) -> DecodingError {
        let tag: String
        switch self {
        case .unit(let name): tag = name
        case .variant(let name, _): tag = name
        }
        return .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown variant \(tag)"))
    }
}

private extension KeyedDecodingContainer where Key == SonoraTag {
    func payload<T: Decodable>(_ tag: String, as type: T.Type = T.self) throws -> T {
        try decode(T.self, forKey: SonoraTag(tag))
    }
}

extension SonoraItem: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .link(let link): try encoder.encodeVariant("link", link)
        case .path(let path): try encoder.encodeVariant("path", path)
        case .search(let text, let kind):
            try encoder.encodeStruct("search") { try $0.encode(text, forKey: "text"); try $0.encode(kind, forKey: "kind") }
        case .local(let text, let kind):
            try encoder.encodeStruct("local") { try $0.encode(text, forKey: "text"); try $0.encode(kind, forKey: "kind") }
        }
    }
}

extension SonoraPlaybackCommand: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .play: try encoder.encodeUnit("play")
        case .pause: try encoder.encodeUnit("pause")
        case .toggle: try encoder.encodeUnit("toggle")
        case .next: try encoder.encodeUnit("next")
        case .previous: try encoder.encodeUnit("previous")
        case .currentTrack: try encoder.encodeUnit("current-track")
        case .seek(let percent): try encoder.encodeVariant("seek", percent)
        case .seekTime(.to(let seconds)): try encoder.encodeStruct("seek-time") { try $0.encode(seconds, forKey: "to") }
        case .seekTime(.by(let seconds)): try encoder.encodeStruct("seek-time") { try $0.encode(seconds, forKey: "by") }
        case .volume(nil): try encoder.encodeVariant("volume", Optional<Int>.none)
        case .volume(.to(let level)?): try encoder.encodeStruct("volume") { try $0.encode(level, forKey: "to") }
        case .volume(.by(let delta)?): try encoder.encodeStruct("volume") { try $0.encode(delta, forKey: "by") }
        case .mute(let toggle): try encoder.encodeVariant("mute", toggle)
        case .shuffle(let toggle): try encoder.encodeVariant("shuffle", toggle)
        case .repeatMode(let mode): try encoder.encodeVariant("repeat", mode)
        }
    }
}

extension SonoraQueueCommand: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .snapshot: try encoder.encodeUnit("snapshot")
        case .clearUpcoming: try encoder.encodeUnit("clear-upcoming")
        case .add(let items): try encoder.encodeVariant("add", items)
        case .playNext(let items): try encoder.encodeVariant("play-next", items)
        case .play(let items): try encoder.encodeVariant("play", items)
        case .at(let items, let position):
            try encoder.encodeStruct("at") { try $0.encode(items, forKey: "items"); try $0.encode(position, forKey: "position") }
        case .remove(let uid): try encoder.encodeStruct("remove") { try $0.encode(uid, forKey: "uid") }
        case .move(let uid, let gap):
            try encoder.encodeStruct("move") { try $0.encode(uid, forKey: "uid"); try $0.encode(gap, forKey: "gap") }
        }
    }
}

extension SonoraProviderCommand: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .list: try encoder.encodeUnit("list")
        case .current(let slug): try encoder.encodeVariant("current", slug)
        }
    }
}

extension SonoraSessionCommand: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .status: try encoder.encodeUnit("status")
        case .start: try encoder.encodeUnit("start")
        case .leave: try encoder.encodeUnit("leave")
        case .join(let code): try encoder.encodeVariant("join", code)
        }
    }
}

extension SonoraPlaylistCommand: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .list: try encoder.encodeUnit("list")
        case .create(let name, let tracks, let local):
            try encoder.encodeStruct("create") {
                try $0.encode(name, forKey: "name"); try $0.encode(tracks, forKey: "tracks"); try $0.encode(local, forKey: "local")
            }
        case .rename(let id, let name):
            try encoder.encodeStruct("rename") { try $0.encode(id, forKey: "id"); try $0.encode(name, forKey: "name") }
        case .visibility(let id, let isPublic):
            try encoder.encodeStruct("visibility") { try $0.encode(id, forKey: "id"); try $0.encode(isPublic, forKey: "public") }
        case .addTracks(let id, let tracks):
            try encoder.encodeStruct("add-tracks") { try $0.encode(id, forKey: "id"); try $0.encode(tracks, forKey: "tracks") }
        case .removeTracks(let id, let tracks):
            try encoder.encodeStruct("remove-tracks") { try $0.encode(id, forKey: "id"); try $0.encode(tracks, forKey: "tracks") }
        case .delete(let id): try encoder.encodeStruct("delete") { try $0.encode(id, forKey: "id") }
        }
    }
}

extension SonoraRequest: Encodable {
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .playback(let command): try encoder.encodeVariant("playback", command)
        case .queue(let command): try encoder.encodeVariant("queue", command)
        case .provider(let command): try encoder.encodeVariant("provider", command)
        case .session(let command): try encoder.encodeVariant("session", command)
        case .playlists(let command): try encoder.encodeVariant("playlists", command)
        case .lyrics: try encoder.encodeUnit("lyrics")
        case .like(let toggle): try encoder.encodeVariant("like", toggle)
        case .watch(let position): try encoder.encodeStruct("watch") { try $0.encode(position, forKey: "position") }
        case .search(let query):
            try encoder.encodeStruct("search") {
                try $0.encode(query.text, forKey: "text")
                try $0.encode(query.kind, forKey: "kind")
                try $0.encode(query.limit, forKey: "limit")
            }
        }
    }
}

extension SonoraWireValue: Codable {
    public init(from decoder: Decoder) throws {
        let tagged = try SonoraTagged(from: decoder)
        guard case .variant(let tag, let container) = tagged else { throw tagged.unknown(decoder) }
        switch tag {
        case "current": self = .current(try container.payload(tag))
        case "volume": self = .volume(try container.payload(tag))
        case "muted": self = .muted(try container.payload(tag))
        case "shuffle": self = .shuffle(try container.payload(tag))
        case "repeat": self = .repeatMode(try container.payload(tag))
        case "providers": self = .providers(try container.payload(tag))
        case "provider": self = .provider(try container.payload(tag))
        case "hits": self = .hits(try container.payload(tag))
        case "session": self = .session(try container.payload(tag))
        case "queue": self = .queue(try container.payload(tag))
        case "lyrics": self = .lyrics(try container.payload(tag))
        case "liked": self = .liked(try container.payload(tag))
        case "playlists": self = .playlists(try container.payload(tag))
        default: throw tagged.unknown(decoder)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .current(let value): try encoder.encodeVariant("current", value)
        case .volume(let value): try encoder.encodeVariant("volume", value)
        case .muted(let value): try encoder.encodeVariant("muted", value)
        case .shuffle(let value): try encoder.encodeVariant("shuffle", value)
        case .repeatMode(let value): try encoder.encodeVariant("repeat", value)
        case .providers(let value): try encoder.encodeVariant("providers", value)
        case .provider(let value): try encoder.encodeVariant("provider", value)
        case .hits(let value): try encoder.encodeVariant("hits", value)
        case .session(let value): try encoder.encodeVariant("session", value)
        case .queue(let value): try encoder.encodeVariant("queue", value)
        case .lyrics(let value): try encoder.encodeVariant("lyrics", value)
        case .liked(let value): try encoder.encodeVariant("liked", value)
        case .playlists(let value): try encoder.encodeVariant("playlists", value)
        }
    }
}

extension SonoraWireFailure: Codable {
    public init(from decoder: Decoder) throws {
        let tagged = try SonoraTagged(from: decoder)
        switch tagged {
        case .unit("malformed"): self = .malformed
        case .unit("unsupported"): self = .unsupported
        case .unit("signed-out"): self = .signedOut
        case .unit("no-current-track"): self = .noCurrentTrack
        case .unit("missing-track-id"): self = .missingTrackId
        case .unit("busy"): self = .busy
        case .unit("favorite-update-failed"): self = .favoriteUpdateFailed
        case .unit("steered-read-only"): self = .steeredReadOnly
        case .unit("account-changed"): self = .accountChanged
        case .unit("read-only-playlist"): self = .readOnlyPlaylist
        case .variant(let tag, let container):
            switch tag {
            case "version": self = .version(try container.payload(tag))
            case "other-provider":
                let fields = try container.nestedContainer(keyedBy: SonoraTag.self, forKey: SonoraTag(tag))
                self = .otherProvider(link: try fields.decode(String.self, forKey: "link"), current: try fields.decode(String.self, forKey: "current"))
            case "unqueueable": self = .unqueueable(try container.payload(tag))
            case "unreadable": self = .unreadable(try container.payload(tag))
            case "unfetched": self = .unfetched(try container.payload(tag))
            case "unknown-provider": self = .unknownProvider(try container.payload(tag))
            case "no-account": self = .noAccount(try container.payload(tag))
            case "sign-in-failed": self = .signInFailed(try container.payload(tag))
            case "nothing-found": self = .nothingFound(try container.payload(tag))
            case "unknown-queue-entry": self = .unknownQueueEntry(try container.payload(tag))
            default: throw tagged.unknown(decoder)
            }
        default: throw tagged.unknown(decoder)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .version(let version): try encoder.encodeVariant("version", version)
        case .malformed: try encoder.encodeUnit("malformed")
        case .unsupported: try encoder.encodeUnit("unsupported")
        case .signedOut: try encoder.encodeUnit("signed-out")
        case .noCurrentTrack: try encoder.encodeUnit("no-current-track")
        case .missingTrackId: try encoder.encodeUnit("missing-track-id")
        case .busy: try encoder.encodeUnit("busy")
        case .favoriteUpdateFailed: try encoder.encodeUnit("favorite-update-failed")
        case .steeredReadOnly: try encoder.encodeUnit("steered-read-only")
        case .accountChanged: try encoder.encodeUnit("account-changed")
        case .readOnlyPlaylist: try encoder.encodeUnit("read-only-playlist")
        case .otherProvider(let link, let current):
            try encoder.encodeStruct("other-provider") { try $0.encode(link, forKey: "link"); try $0.encode(current, forKey: "current") }
        case .unqueueable(let value): try encoder.encodeVariant("unqueueable", value)
        case .unreadable(let value): try encoder.encodeVariant("unreadable", value)
        case .unfetched(let value): try encoder.encodeVariant("unfetched", value)
        case .unknownProvider(let value): try encoder.encodeVariant("unknown-provider", value)
        case .noAccount(let value): try encoder.encodeVariant("no-account", value)
        case .signInFailed(let value): try encoder.encodeVariant("sign-in-failed", value)
        case .nothingFound(let value): try encoder.encodeVariant("nothing-found", value)
        case .unknownQueueEntry(let value): try encoder.encodeVariant("unknown-queue-entry", value)
        }
    }
}

extension SonoraReply: Codable {
    public init(from decoder: Decoder) throws {
        let tagged = try SonoraTagged(from: decoder)
        switch tagged {
        case .unit("done"): self = .done
        case .variant("value", let container): self = .value(try container.payload("value"))
        case .variant("failed", let container): self = .failed(try container.payload("failed"))
        default: throw tagged.unknown(decoder)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .done: try encoder.encodeUnit("done")
        case .value(let value): try encoder.encodeVariant("value", value)
        case .failed(let failure): try encoder.encodeVariant("failed", failure)
        }
    }
}

// MARK: - Envelope

/// Encodes requests and decodes replies, one line each.
public enum SonoraWireCodec {
    struct Envelope<Body: Encodable>: Encodable {
        let v: UInt32
        let body: Body
    }

    struct ReplyEnvelope: Decodable {
        let v: UInt32
        let body: SonoraReply
    }

    struct VersionHeader: Decodable {
        let v: UInt32
    }

    /// The request line, newline included.
    public static func encode(_ request: SonoraRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(Envelope(v: SonoraProtocol.version, body: request))
        line.append(0x0A)
        return line
    }

    /// Any envelope line, for tests and the mock server.
    public static func encodeLine<Body: Encodable>(_ body: Body, version: UInt32 = SonoraProtocol.version) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(Envelope(v: version, body: body))
        line.append(0x0A)
        return line
    }

    /// One reply line. A version other than ``SonoraProtocol/version`` is a
    /// ``SonoraClientError/protocolMismatch(_:)`` before the body is read, as
    /// `wire::receive` does.
    public static func decodeReply(_ line: Data) throws -> SonoraReply {
        let decoder = JSONDecoder()
        let header: VersionHeader
        do {
            header = try decoder.decode(VersionHeader.self, from: line)
        } catch {
            throw SonoraClientError.malformed(String(describing: error))
        }
        guard header.v == SonoraProtocol.version else { throw SonoraClientError.protocolMismatch(header.v) }
        do {
            return try decoder.decode(ReplyEnvelope.self, from: line).body
        } catch {
            throw SonoraClientError.malformed(String(describing: error))
        }
    }
}
