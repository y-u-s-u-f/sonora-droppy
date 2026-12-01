//
//  SonoraFormatting.swift
//  SonoraCore
//
//  What the droplet's surfaces show, decided once, outside SwiftUI.
//

import Foundation

public enum SonoraFormatting {
    /// A sharper cover. Google's image server (YouTube Music) takes its size
    /// in the URL, `=w120-h120…`, so the 120px thumbnail Sonora reports is
    /// asked for again at `size`. Every other host returns what it returned.
    public static func upscaledCoverURL(_ raw: String?, size: Int = 512) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host?.lowercased()
        else { return nil }
        guard host == "googleusercontent.com" || host.hasSuffix(".googleusercontent.com"),
              let range = raw.range(of: #"=w\d+-h\d+"#, options: .regularExpression)
        else { return url }
        return URL(string: raw.replacingCharacters(in: range, with: "=w\(size)-h\(size)")) ?? url
    }

    /// `3:07`, or `1:02:03` past the hour.
    public static func formatDuration(_ seconds: UInt64) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let rest = seconds % 60
        if hours > 0 {
            return String(format: "%llu:%02llu:%02llu", hours, minutes, rest)
        }
        return String(format: "%llu:%02llu", minutes, rest)
    }

    /// The name a person knows a provider by.
    public static func providerDisplayName(_ slug: String) -> String {
        switch slug.lowercased() {
        case "youtube": return "YouTube Music"
        case "spotify": return "Spotify"
        case "apple": return "Apple Music"
        case "subsonic": return "Subsonic"
        case "jellyfin": return "Jellyfin"
        case "plex": return "Plex"
        case "deezer": return "Deezer"
        case "tidal": return "TIDAL"
        case "local": return "Local Library"
        default: return slug.prefix(1).uppercased() + slug.dropFirst()
        }
    }

    /// The SF Symbol for a provider: none of these are logos.
    public static func providerSymbol(_ slug: String?) -> String {
        switch slug?.lowercased() {
        case "local": return "internaldrive"
        case "subsonic", "jellyfin", "plex": return "server.rack"
        default: return "music.note"
        }
    }

    /// The line a synced lyric is on at `positionSeconds`: the last one that
    /// has started. `nil` before the first line and for plain lyrics.
    public static func activeLyricIndex(in lines: [SonoraLyricsLine], positionSeconds: UInt64) -> Int? {
        let (product, overflowed) = positionSeconds.multipliedReportingOverflow(by: 1000)
        let now = overflowed ? UInt64.max : product
        var active: Int?
        for (index, line) in lines.enumerated() {
            guard let start = line.startMs else { continue }
            if start <= now { active = index } else { break }
        }
        return active
    }

    /// "Artist, Artist", trimmed, with the provider's empty names dropped.
    public static func cleanArtistLine(_ artists: [String]) -> String {
        artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// A search hit's `by` without the stray whitespace some providers send.
    public static func cleanSearchBy(_ raw: String) -> String {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Where the music comes from, in words: "Playlist · izzy2shiesty".
    public static func originLabel(_ origin: SonoraOrigin?) -> String? {
        guard let origin else { return nil }
        let kind: String
        switch origin.kind {
        case .album: kind = "Album"
        case .playlist: kind = "Playlist"
        case .artist: kind = "Artist"
        case .radio: kind = "Radio"
        case .albumRadio: kind = "Album radio"
        case .playlistRadio: kind = "Playlist radio"
        case .artistRadio: kind = "Artist radio"
        case .liked: return "Liked songs"
        case .local: kind = "Local files"
        }
        guard let name = origin.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return kind }
        return "\(kind) \u{00B7} \(name)"
    }

    /// Where the playhead is, 0...1, or `nil` for a track with no length.
    public static func progress(position: UInt64, duration: UInt64) -> Double? {
        guard duration > 0 else { return nil }
        return min(1, Double(position) / Double(duration))
    }

    /// The second a scrub to `fraction` of the bar lands on: the ends exactly,
    /// never past `duration`.
    public static func seekPosition(fraction: Double, duration: UInt64) -> UInt64 {
        if fraction >= 1 { return duration }
        if fraction <= 0 { return 0 }
        return min(duration, UInt64(fraction * Double(duration)))
    }

    /// The label on a queue row's kind.
    public static func queueKindLabel(_ kind: SonoraQueueEntryKind) -> String {
        switch kind {
        case .context: return "Up next"
        case .queued: return "Queued"
        case .suggested: return "Suggested"
        }
    }
}

// MARK: - Settings and navigation

/// What the transport row's two outer buttons do. The user picks one for
/// each side in Settings.
public enum SonoraAccessoryAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case like, shuffle, repeatMode, mute, queue, lyrics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .like: return "Like"
        case .shuffle: return "Shuffle"
        case .repeatMode: return "Repeat"
        case .mute: return "Mute"
        case .queue: return "Queue"
        case .lyrics: return "Lyrics"
        }
    }

    /// The symbol in Settings, where no state is shown.
    public var systemImage: String {
        switch self {
        case .like: return "heart"
        case .shuffle: return "shuffle"
        case .repeatMode: return "repeat"
        case .mute: return "speaker.slash"
        case .queue: return "list.bullet"
        case .lyrics: return "quote.bubble"
        }
    }
}

/// The expanded surface's sections.
public enum SonoraExpandedTab: String, Codable, Sendable, CaseIterable, Identifiable {
    case queue, lyrics, search, controls

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .queue: return "Queue"
        case .lyrics: return "Lyrics"
        case .search: return "Search"
        case .controls: return "More"
        }
    }

    public var systemImage: String {
        switch self {
        case .queue: return "list.bullet"
        case .lyrics: return "quote.bubble"
        case .search: return "magnifyingglass"
        case .controls: return "slider.horizontal.3"
        }
    }
}

/// Where the droplet stands with Sonora. One value, so no surface can show a
/// track while another says Sonora is gone.
public enum SonoraConnectionState: Sendable, Equatable {
    /// Sonora is not running, or its socket refused us.
    case disconnected
    /// Sonora speaks another protocol version.
    case protocolMismatch(UInt32)
    /// The user has not granted the droplet `network-client`, so it never
    /// opens Sonora's socket.
    case networkNotGranted
    /// Sonora is running with nothing loaded.
    case idle
    case loaded(SonoraCurrent)

    public var current: SonoraCurrent? {
        if case .loaded(let current) = self { return current }
        return nil
    }

    public var isConnected: Bool {
        switch self {
        case .idle, .loaded: return true
        case .disconnected, .protocolMismatch, .networkNotGranted: return false
        }
    }

    /// What a watch emit means.
    public init(watched current: SonoraCurrent?) {
        self = current.map(SonoraConnectionState.loaded) ?? .idle
    }
}
