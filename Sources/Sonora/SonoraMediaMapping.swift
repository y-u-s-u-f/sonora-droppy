//
//  SonoraMediaMapping.swift
//  Sonora
//
//  Sonora's wire models turned into what Droppy's media player draws.
//  Pure functions: no state, no I/O.
//

import DroppyKit
import Foundation
import SonoraCore

enum SonoraMediaMapping {
    /// Droppy keeps at most 25 Playing Next rows.
    static let maxQueueRows = 25
    /// Droppy keeps at most 1,000 lyric lines.
    static let maxLyricLines = 1_000
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    /// Droppy loads artwork only from `https`, `file` or loopback `http`.
    /// Google's image server takes its size in the URL (`=w120-h120`), so a
    /// YouTube Music cover is asked for again at `size`.
    static func sanitizedArtworkURL(_ raw: String?, size: Int) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased()
        else { return nil }
        switch scheme {
        case "https":
            return SonoraFormatting.upscaledCoverURL(raw, size: size)
        case "file":
            return url
        case "http":
            guard let host = url.host?.lowercased(), loopbackHosts.contains(host) else { return nil }
            return url
        default:
            return nil
        }
    }

    static func mapRepeatMode(_ mode: SonoraRepeat) -> DropletMediaRepeatMode {
        switch mode {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        }
    }

    static func mapRepeatMode(_ mode: DropletMediaRepeatMode) -> SonoraRepeat {
        switch mode {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        @unknown default: return .off
        }
    }

    /// Sonora's upcoming rows. A row without a `uid` (another device steers
    /// playback) gets a read-only id that no queue edit accepts.
    static func mapQueue(_ snapshot: SonoraQueueSnapshot?, includeSuggested: Bool) -> [DropletMediaQueueItem] {
        guard let snapshot else { return [] }
        return snapshot.upcoming.enumerated()
            .filter { includeSuggested || $0.element.kind != .suggested }
            .prefix(maxQueueRows)
            .map { index, entry in
                let track = entry.track
                return DropletMediaQueueItem(
                    id: entry.uid ?? "readonly:\(index):\(track.id ?? track.title)",
                    title: track.title,
                    artist: SonoraFormatting.cleanArtistLine(track.artists),
                    album: track.album.isEmpty ? nil : track.album,
                    duration: track.duration > 0 ? TimeInterval(track.duration) : nil,
                    artworkURL: sanitizedArtworkURL(track.cover, size: 256),
                    isCurrent: false,
                    isUpcoming: true
                )
            }
    }

    /// Synced lines when Sonora has timestamps, plain lines otherwise, and
    /// `nil` for anything Droppy should look up itself.
    static func mapLyrics(_ snapshot: SonoraLyricsSnapshot) -> DropletMediaLyrics? {
        guard snapshot.state == .ready, !snapshot.instrumental, !snapshot.lines.isEmpty else { return nil }
        if snapshot.synced {
            let lines = snapshot.lines
                .compactMap { line in line.startMs.map { DropletMediaLyricLine(timestamp: Double($0) / 1000, text: line.text) } }
                .prefix(maxLyricLines)
            if !lines.isEmpty { return .synced(Array(lines)) }
        }
        let plain = snapshot.lines
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(maxLyricLines)
        return plain.isEmpty ? nil : .plain(Array(plain))
    }

    /// Whether Droppy's track is the one Sonora plays. The title decides;
    /// MediaRemote may name only the primary artist where Sonora names them
    /// all, so artists only need to share one name.
    static func tracksMatch(_ sonora: SonoraTrack, _ droppy: DropletMediaTrack) -> Bool {
        let title = normalized(droppy.title)
        guard !title.isEmpty else { return true }
        guard normalized(sonora.title) == title else { return false }
        let artist = normalized(droppy.artist)
        let artists = sonora.artists.map(normalized).filter { !$0.isEmpty }
        guard !artist.isEmpty, !artists.isEmpty else { return true }
        return artists.contains { artist.contains($0) || $0.contains(artist) }
    }

    static func makeState(
        connection: SonoraConnectionState,
        queue: SonoraQueueSnapshot?,
        isLoadingQueue: Bool,
        queueError: String?,
        includeSuggested: Bool
    ) -> DropletMediaPlayerState {
        let current = connection.current
        let rows = mapQueue(queue, includeSuggested: includeSuggested)
        return DropletMediaPlayerState(
            isFavorite: current?.liked ?? false,
            isShuffleEnabled: current?.shuffle ?? false,
            repeatMode: current.map { mapRepeatMode($0.repeatMode) } ?? .off,
            queue: rows,
            isLoadingQueue: isLoadingQueue,
            queueStatusMessage: rows.isEmpty ? queueStatus(connection, queueError: queueError) : nil,
            artworkURL: sanitizedArtworkURL(current?.track.cover, size: 512),
            nowPlaying: nil
        )
    }

    private static func queueStatus(_ connection: SonoraConnectionState, queueError: String?) -> String? {
        switch connection {
        case .disconnected:
            return String(dropletLocalized: "Sonora is not running.")
        case .networkNotGranted:
            return String(dropletLocalized: "Allow network access in Sonora\u{2019}s settings.")
        case .mediaAccessNotGranted:
            return nil
        case .protocolMismatch(let version):
            return String(format: String(dropletLocalized: "Update Sonora (protocol %u is not supported)."), version)
        case .idle, .loaded:
            return queueError
        }
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
