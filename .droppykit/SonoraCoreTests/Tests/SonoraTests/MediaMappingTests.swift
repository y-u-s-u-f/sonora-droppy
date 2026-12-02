import DroppyKit
import Foundation
@testable import Sonora
import SonoraCore
import Testing

@Suite("Media mapping")
struct MediaMappingTests {
    @Test func repeatModesRoundTrip() {
        for mode in SonoraRepeat.allCases {
            #expect(SonoraMediaMapping.mapRepeatMode(SonoraMediaMapping.mapRepeatMode(mode)) == mode)
        }
        #expect(SonoraMediaMapping.mapRepeatMode(SonoraRepeat.one) == .one)
        #expect(SonoraMediaMapping.mapRepeatMode(DropletMediaRepeatMode.all) == .all)
    }

    @Test func queueIsCappedAtTwentyFiveRows() {
        let upcoming = (0..<40).map { entry("T\($0)", uid: "u\($0)") }
        let rows = SonoraMediaMapping.mapQueue(queue(upcoming), includeSuggested: true)
        #expect(rows.count == 25)
        #expect(rows.first?.id == "u0")
        #expect(rows.last?.id == "u24")
    }

    @Test func suggestedRowsFollowThePreference() {
        let snapshot = queue([entry("A", uid: "a"), entry("B", uid: "b", kind: .suggested), entry("C", uid: "c", kind: .context)])
        #expect(SonoraMediaMapping.mapQueue(snapshot, includeSuggested: true).map(\.id) == ["a", "b", "c"])
        #expect(SonoraMediaMapping.mapQueue(snapshot, includeSuggested: false).map(\.id) == ["a", "c"])
        #expect(SonoraMediaMapping.mapQueue(nil, includeSuggested: true).isEmpty)
    }

    @Test func rowsCarryTheTrack() {
        let row = SonoraQueueEntry(
            track: SonoraTrack(id: "x", title: "Title", artists: [" One ", "", "Two"], album: "",
                               cover: "https://lh3.googleusercontent.com/a=w120-h120", duration: 0),
            kind: .queued, uid: "u")
        let mapped = SonoraMediaMapping.mapQueue(queue([row]), includeSuggested: true)[0]
        #expect(mapped.title == "Title")
        #expect(mapped.artist == "One, Two")
        #expect(mapped.album == nil)
        #expect(mapped.duration == nil)
        #expect(mapped.artworkURL?.absoluteString == "https://lh3.googleusercontent.com/a=w256-h256")
        #expect(!mapped.isCurrent && mapped.isUpcoming)

        let full = SonoraMediaMapping.mapQueue(queue([entry("T", uid: "u")]), includeSuggested: true)[0]
        #expect(full.album == "Album")
        #expect(full.duration == 200)
    }

    @Test func rowsWithoutUIDGetReadOnlyIDs() {
        let snapshot = queue([
            SonoraQueueEntry(track: track("A", id: "id-a"), kind: .context, uid: nil),
            SonoraQueueEntry(track: SonoraTrack(id: nil, title: "B", artists: [], album: "", cover: nil, duration: 0), kind: .context, uid: nil),
        ])
        #expect(SonoraMediaMapping.mapQueue(snapshot, includeSuggested: true).map(\.id) == ["readonly:0:id-a", "readonly:1:B"])
    }

    @Test func artworkOnlyFromAllowedSchemes() {
        func url(_ raw: String?) -> String? { SonoraMediaMapping.sanitizedArtworkURL(raw, size: 512)?.absoluteString }
        #expect(url("https://yt3.googleusercontent.com/a=w120-h120-l90") == "https://yt3.googleusercontent.com/a=w512-h512-l90")
        #expect(url("https://i.scdn.co/image/abc") == "https://i.scdn.co/image/abc")
        #expect(url("file:///Users/me/cover.jpg") == "file:///Users/me/cover.jpg")
        #expect(url("http://127.0.0.1:8080/c.jpg") == "http://127.0.0.1:8080/c.jpg")
        #expect(url("http://localhost/c.jpg") == "http://localhost/c.jpg")
        #expect(url("http://[::1]:9000/c.jpg") == "http://[::1]:9000/c.jpg")
        #expect(url("http://example.com/c.jpg") == nil)
        #expect(url("http://lh3.googleusercontent.com/a=w120-h120") == nil)
        #expect(url("javascript:alert(1)") == nil)
        #expect(url("data:image/png;base64,AAAA") == nil)
        #expect(url("") == nil)
        #expect(url(nil) == nil)
    }

    @Test func syncedLyricsAreInSeconds() {
        let snapshot = lyrics(.ready, lines: [
            SonoraLyricsLine(startMs: 1_500, text: "One", romanized: nil),
            SonoraLyricsLine(startMs: nil, text: "skipped", romanized: nil),
            SonoraLyricsLine(startMs: 12_250, text: "Two", romanized: nil),
        ])
        #expect(SonoraMediaMapping.mapLyrics(snapshot) == .synced([
            DropletMediaLyricLine(timestamp: 1.5, text: "One"),
            DropletMediaLyricLine(timestamp: 12.25, text: "Two"),
        ]))
    }

    @Test func lyricsAreCappedAtOneThousandLines() {
        let lines = (0..<1_500).map { SonoraLyricsLine(startMs: UInt64($0) * 1000, text: "L\($0)", romanized: nil) }
        guard case .synced(let synced) = SonoraMediaMapping.mapLyrics(lyrics(.ready, lines: lines)) else {
            Issue.record("expected synced lyrics")
            return
        }
        #expect(synced.count == 1_000)
        guard case .plain(let plain) = SonoraMediaMapping.mapLyrics(lyrics(.ready, synced: false, lines: lines)) else {
            Issue.record("expected plain lyrics")
            return
        }
        #expect(plain.count == 1_000)
    }

    @Test func plainLyricsDropBlankLines() {
        let snapshot = lyrics(.ready, synced: false, lines: [
            SonoraLyricsLine(startMs: nil, text: " One ", romanized: nil),
            SonoraLyricsLine(startMs: nil, text: "  ", romanized: nil),
            SonoraLyricsLine(startMs: nil, text: "Two", romanized: nil),
        ])
        #expect(SonoraMediaMapping.mapLyrics(snapshot) == .plain(["One", "Two"]))
        let untimedSynced = lyrics(.ready, synced: true, lines: [SonoraLyricsLine(startMs: nil, text: "Only", romanized: nil)])
        #expect(SonoraMediaMapping.mapLyrics(untimedSynced) == .plain(["Only"]))
    }

    @Test func lyricsDroppyShouldLookUpItselfAreNil() {
        let line = [SonoraLyricsLine(startMs: 0, text: "x", romanized: nil)]
        #expect(SonoraMediaMapping.mapLyrics(lyrics(.ready, instrumental: true, lines: line)) == nil)
        #expect(SonoraMediaMapping.mapLyrics(lyrics(.ready)) == nil)
        for state in [SonoraLyricsStatus.loading, .missing, .failed, .idle, .disabled, .instrumental] {
            #expect(SonoraMediaMapping.mapLyrics(lyrics(state, lines: line)) == nil)
        }
    }

    @Test func tracksMatchOnTitleAndToleratePrimaryArtist() {
        let sonora = track("Song Title", artists: ["Main", "Featured"])
        #expect(SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: " song title ", artist: "Main")))
        #expect(SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "Song Title", artist: "Main, Featured")))
        #expect(SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "Song Title")))
        #expect(!SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "")))
        #expect(!SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "   ", artist: "Someone Else")))
        #expect(!SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "Other", artist: "Main")))
        #expect(!SonoraMediaMapping.tracksMatch(sonora, DropletMediaTrack(title: "Song Title", artist: "Someone Else")))
    }

    @Test func stateFollowsTheCurrentTrack() {
        let playing = current(track("S", cover: "https://lh3.googleusercontent.com/a=w60-h60"),
                              shuffle: true, repeatMode: .one, liked: true)
        let state = SonoraMediaMapping.makeState(connection: .loaded(playing), queue: queue([entry("A", uid: "a")]),
                                                 isLoadingQueue: true, queueError: .busy, includeSuggested: true)
        #expect(state.isFavorite && state.isShuffleEnabled)
        #expect(state.repeatMode == .one)
        #expect(state.queue.map(\.id) == ["a"])
        #expect(state.isLoadingQueue)
        #expect(state.queueStatusMessage == nil)
        #expect(state.artworkURL?.absoluteString == "https://lh3.googleusercontent.com/a=w512-h512")
        #expect(state.nowPlaying == nil)
    }

    @Test func emptyQueueSaysWhy() {
        func message(_ connection: SonoraConnectionState, _ error: SonoraQueueError? = nil) -> String? {
            SonoraMediaMapping.makeState(connection: connection, queue: nil, isLoadingQueue: false,
                                         queueError: error, includeSuggested: true).queueStatusMessage
        }
        #expect(message(.disconnected) == "Sonora is not running.")
        #expect(message(.networkNotGranted) == "Allow network access in Sonora\u{2019}s settings.")
        #expect(message(.mediaAccessNotGranted) == nil)
        #expect(message(.protocolMismatch(9)) == "Update Sonora (protocol 9 is not supported).")
        #expect(message(.idle) == nil)
        #expect(message(.loaded(current()), .busy) == SonoraQueueError.busy.localizedMessage)
        #expect(SonoraMediaMapping.makeState(connection: .idle, queue: nil, isLoadingQueue: false, queueError: nil,
                                             includeSuggested: true) == DropletMediaPlayerState.empty)
    }
}
