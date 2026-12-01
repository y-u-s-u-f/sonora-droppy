import Foundation
import Testing
@testable import SonoraCore

@Suite("Formatting")
struct FormattingTests {
    @Test func youTubeCoversAreAskedForAgainAtTheRequestedSize() {
        let url = SonoraFormatting.upscaledCoverURL("https://yt3.googleusercontent.com/49XQ9=w120-h120-l90-rj", size: 544)
        #expect(url?.absoluteString == "https://yt3.googleusercontent.com/49XQ9=w544-h544-l90-rj")
        let lh = SonoraFormatting.upscaledCoverURL("https://lh3.googleusercontent.com/abc=w60-h60")
        #expect(lh?.absoluteString == "https://lh3.googleusercontent.com/abc=w512-h512")
    }

    @Test func otherHostsAreLeftAlone() {
        let spotify = "https://i.scdn.co/image/ab67616d0000b273=w120-h120"
        #expect(SonoraFormatting.upscaledCoverURL(spotify)?.absoluteString == spotify)
        let lookalike = "https://googleusercontent.com.evil.example/x=w120-h120"
        #expect(SonoraFormatting.upscaledCoverURL(lookalike)?.absoluteString == lookalike)
        let noSize = "https://yt3.googleusercontent.com/abc"
        #expect(SonoraFormatting.upscaledCoverURL(noSize)?.absoluteString == noSize)
    }

    @Test func emptyOrUnusableCoversAreNil() {
        #expect(SonoraFormatting.upscaledCoverURL(nil) == nil)
        #expect(SonoraFormatting.upscaledCoverURL("") == nil)
        #expect(SonoraFormatting.upscaledCoverURL("   ") == nil)
        #expect(SonoraFormatting.upscaledCoverURL("file:///Users/me/cover.jpg") == nil)
        #expect(SonoraFormatting.upscaledCoverURL("not a url") == nil)
    }

    @Test func durations() {
        #expect(SonoraFormatting.formatDuration(0) == "0:00")
        #expect(SonoraFormatting.formatDuration(9) == "0:09")
        #expect(SonoraFormatting.formatDuration(213) == "3:33")
        #expect(SonoraFormatting.formatDuration(3599) == "59:59")
        #expect(SonoraFormatting.formatDuration(3723) == "1:02:03")
    }

    @Test func providerNames() {
        #expect(SonoraFormatting.providerDisplayName("youtube") == "YouTube Music")
        #expect(SonoraFormatting.providerDisplayName("spotify") == "Spotify")
        #expect(SonoraFormatting.providerDisplayName("apple") == "Apple Music")
        #expect(SonoraFormatting.providerDisplayName("subsonic") == "Subsonic")
        #expect(SonoraFormatting.providerDisplayName("jellyfin") == "Jellyfin")
        #expect(SonoraFormatting.providerDisplayName("plex") == "Plex")
        #expect(SonoraFormatting.providerDisplayName("deezer") == "Deezer")
        #expect(SonoraFormatting.providerDisplayName("tidal") == "TIDAL")
        #expect(SonoraFormatting.providerDisplayName("local") == "Local Library")
        #expect(SonoraFormatting.providerDisplayName("qobuz") == "Qobuz")
    }

    @Test func activeLyricIsTheLastStartedLine() {
        let lines = [
            SonoraLyricsLine(startMs: 1000, text: "a", romanized: nil),
            SonoraLyricsLine(startMs: 5000, text: "b", romanized: nil),
            SonoraLyricsLine(startMs: 9000, text: "c", romanized: nil),
        ]
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: 0) == nil)
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: 1) == 0)
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: 5) == 1)
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: 8) == 1)
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: 600) == 2)
        #expect(SonoraFormatting.activeLyricIndex(in: [], positionSeconds: 10) == nil)
        let plain = [SonoraLyricsLine(startMs: nil, text: "x", romanized: nil)]
        #expect(SonoraFormatting.activeLyricIndex(in: plain, positionSeconds: 10) == nil)
    }

    @Test func aPositionPastAnyTrackLengthLandsOnTheLastTimedLineWithoutTrapping() {
        let lines = [
            SonoraLyricsLine(startMs: 1_000, text: "one", romanized: nil),
            SonoraLyricsLine(startMs: 4_000, text: "two", romanized: nil),
            SonoraLyricsLine(startMs: nil, text: "", romanized: nil),
        ]
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: .max) == 1)
        #expect(SonoraFormatting.activeLyricIndex(in: lines, positionSeconds: .max / 1000 + 1) == 1)
    }

    @Test func aScrubLandsOnTheEndsExactly() {
        #expect(SonoraFormatting.seekPosition(fraction: 1, duration: .max) == .max)
        #expect(SonoraFormatting.seekPosition(fraction: 1.5, duration: 200) == 200)
        #expect(SonoraFormatting.seekPosition(fraction: 0, duration: 200) == 0)
        #expect(SonoraFormatting.seekPosition(fraction: -0.2, duration: 200) == 0)
        #expect(SonoraFormatting.seekPosition(fraction: 0.5, duration: 200) == 100)
    }

    @Test func artistAndByLines() {
        #expect(SonoraFormatting.cleanArtistLine(["Pop Smoke", " Lil Tjay "]) == "Pop Smoke, Lil Tjay")
        #expect(SonoraFormatting.cleanArtistLine([""]) == "")
        #expect(SonoraFormatting.cleanSearchBy(" Fabregas Métis Noir") == "Fabregas Métis Noir")
        #expect(SonoraFormatting.cleanSearchBy("A ,  B") == "A, B")
        #expect(SonoraFormatting.cleanSearchBy("") == "")
    }

    @Test func originLabels() {
        #expect(SonoraFormatting.originLabel(nil) == nil)
        #expect(SonoraFormatting.originLabel(SonoraOrigin(kind: .playlist, id: "p", name: "izzy2shiesty")) == "Playlist \u{00B7} izzy2shiesty")
        #expect(SonoraFormatting.originLabel(SonoraOrigin(kind: .liked, id: "", name: nil)) == "Liked songs")
        #expect(SonoraFormatting.originLabel(SonoraOrigin(kind: .artistRadio, id: "a", name: " ")) == "Artist radio")
    }

    @Test func progress() {
        #expect(SonoraFormatting.progress(position: 0, duration: 0) == nil)
        #expect(SonoraFormatting.progress(position: 50, duration: 200) == 0.25)
        #expect(SonoraFormatting.progress(position: 214, duration: 213) == 1)
    }

    @Test func repeatCycles() {
        #expect(SonoraRepeat.off.next == .all)
        #expect(SonoraRepeat.all.next == .one)
        #expect(SonoraRepeat.one.next == .off)
    }

    @Test func connectionStateFromWatch() {
        #expect(SonoraConnectionState(watched: nil) == .idle)
        #expect(SonoraConnectionState(watched: sampleCurrent) == .loaded(sampleCurrent))
        #expect(SonoraConnectionState.idle.isConnected)
        #expect(SonoraConnectionState.disconnected.isConnected == false)
        #expect(SonoraConnectionState.protocolMismatch(3).isConnected == false)
        #expect(SonoraConnectionState.loaded(sampleCurrent).current == sampleCurrent)
    }

    @Test func contextKeyIgnoresPositionButNotTheTrack() {
        var ticked = sampleCurrent
        ticked.position += 1
        ticked.volume = 10
        #expect(ticked.contextKey == sampleCurrent.contextKey)
        var next = sampleCurrent
        next.track.id = "other"
        #expect(next.contextKey != sampleCurrent.contextKey)
        var switched = sampleCurrent
        switched.provider = "spotify"
        #expect(switched.contextKey != sampleCurrent.contextKey)
    }

    @Test func accessoryAndTabsAreStable() {
        #expect(SonoraAccessoryAction.allCases.map(\.rawValue) == ["like", "shuffle", "repeatMode", "mute", "queue", "lyrics"])
        #expect(SonoraExpandedTab.allCases.map(\.title) == ["Queue", "Lyrics", "Search", "More"])
    }
}
