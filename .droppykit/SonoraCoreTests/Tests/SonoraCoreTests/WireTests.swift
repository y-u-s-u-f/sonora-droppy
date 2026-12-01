import Foundation
import Testing
@testable import SonoraCore

/// Both sides as Foundation objects, so key order does not matter.
func jsonObject(_ data: Data) throws -> NSObject {
    try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as! NSObject
}

func jsonObject(_ text: String) throws -> NSObject {
    try jsonObject(Data(text.utf8))
}

func expectRequest(_ request: SonoraRequest, encodesAs body: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let line = try SonoraWireCodec.encode(request)
    #expect(line.last == 0x0A, sourceLocation: sourceLocation)
    #expect(try jsonObject(line) == jsonObject(#"{"v":2,"body":\#(body)}"#), sourceLocation: sourceLocation)
}

func reply(_ body: String) throws -> SonoraReply {
    try SonoraWireCodec.decodeReply(Data(#"{"v":2,"body":\#(body)}"#.utf8))
}

let sampleTrackJSON = #"{"id":"ikhYCN6-Fgg","title":"Mood Swings (feat. Lil Tjay)","artists":["Pop Smoke"],"album":"Shoot For The Stars Aim For The Moon","cover":"https://yt3.googleusercontent.com/abc=w120-h120-l90-rj","duration":213}"#

let sampleTrack = SonoraTrack(
    id: "ikhYCN6-Fgg",
    title: "Mood Swings (feat. Lil Tjay)",
    artists: ["Pop Smoke"],
    album: "Shoot For The Stars Aim For The Moon",
    cover: "https://yt3.googleusercontent.com/abc=w120-h120-l90-rj",
    duration: 213
)

let sampleCurrentJSON = #"{"state":"playing","track":\#(sampleTrackJSON),"position":203,"volume":100,"shuffle":true,"repeat":"off","provider":"youtube","liked":false,"origin":{"kind":"playlist","id":"PLdFv8dx-QBfo","name":"izzy2shiesty"}}"#

let sampleCurrent = SonoraCurrent(
    state: .playing,
    track: sampleTrack,
    position: 203,
    volume: 100,
    shuffle: true,
    repeatMode: .off,
    provider: "youtube",
    liked: false,
    origin: SonoraOrigin(kind: .playlist, id: "PLdFv8dx-QBfo", name: "izzy2shiesty")
)

@Suite("Requests encode as Sonora's serde does")
struct RequestEncodingTests {
    @Test func playbackUnitVariants() throws {
        try expectRequest(.playback(.play), encodesAs: #"{"playback":"play"}"#)
        try expectRequest(.playback(.pause), encodesAs: #"{"playback":"pause"}"#)
        try expectRequest(.playback(.toggle), encodesAs: #"{"playback":"toggle"}"#)
        try expectRequest(.playback(.next), encodesAs: #"{"playback":"next"}"#)
        try expectRequest(.playback(.previous), encodesAs: #"{"playback":"previous"}"#)
        try expectRequest(.playback(.currentTrack), encodesAs: #"{"playback":"current-track"}"#)
    }

    @Test func seeking() throws {
        try expectRequest(.playback(.seek(50)), encodesAs: #"{"playback":{"seek":50}}"#)
        try expectRequest(.playback(.seekTime(.to(90))), encodesAs: #"{"playback":{"seek-time":{"to":90}}}"#)
        try expectRequest(.playback(.seekTime(.by(-10))), encodesAs: #"{"playback":{"seek-time":{"by":-10}}}"#)
    }

    @Test func volumeMuteShuffleRepeat() throws {
        try expectRequest(.playback(.volume(nil)), encodesAs: #"{"playback":{"volume":null}}"#)
        try expectRequest(.playback(.volume(.to(40))), encodesAs: #"{"playback":{"volume":{"to":40}}}"#)
        try expectRequest(.playback(.volume(.by(-5))), encodesAs: #"{"playback":{"volume":{"by":-5}}}"#)
        try expectRequest(.playback(.mute(nil)), encodesAs: #"{"playback":{"mute":null}}"#)
        try expectRequest(.playback(.mute(.on)), encodesAs: #"{"playback":{"mute":"on"}}"#)
        try expectRequest(.playback(.mute(.off)), encodesAs: #"{"playback":{"mute":"off"}}"#)
        try expectRequest(.playback(.mute(.toggle)), encodesAs: #"{"playback":{"mute":"toggle"}}"#)
        try expectRequest(.playback(.shuffle(.toggle)), encodesAs: #"{"playback":{"shuffle":"toggle"}}"#)
        try expectRequest(.playback(.shuffle(nil)), encodesAs: #"{"playback":{"shuffle":null}}"#)
        try expectRequest(.playback(.repeatMode(nil)), encodesAs: #"{"playback":{"repeat":null}}"#)
        try expectRequest(.playback(.repeatMode(.all)), encodesAs: #"{"playback":{"repeat":"all"}}"#)
        try expectRequest(.playback(.repeatMode(.one)), encodesAs: #"{"playback":{"repeat":"one"}}"#)
        try expectRequest(.playback(.repeatMode(.off)), encodesAs: #"{"playback":{"repeat":"off"}}"#)
    }

    @Test func queueCommands() throws {
        let link = SonoraItem.link("https://music.youtube.com/watch?v=dtQlcQs72yY")
        try expectRequest(.queue(.snapshot), encodesAs: #"{"queue":"snapshot"}"#)
        try expectRequest(.queue(.clearUpcoming), encodesAs: #"{"queue":"clear-upcoming"}"#)
        try expectRequest(.queue(.add([link])), encodesAs: #"{"queue":{"add":[{"link":"https://music.youtube.com/watch?v=dtQlcQs72yY"}]}}"#)
        try expectRequest(.queue(.playNext([link])), encodesAs: #"{"queue":{"play-next":[{"link":"https://music.youtube.com/watch?v=dtQlcQs72yY"}]}}"#)
        try expectRequest(.queue(.play([link])), encodesAs: #"{"queue":{"play":[{"link":"https://music.youtube.com/watch?v=dtQlcQs72yY"}]}}"#)
        try expectRequest(.queue(.at(items: [link], position: 2)), encodesAs: #"{"queue":{"at":{"items":[{"link":"https://music.youtube.com/watch?v=dtQlcQs72yY"}],"position":2}}}"#)
        try expectRequest(.queue(.remove(uid: "sonora-1")), encodesAs: #"{"queue":{"remove":{"uid":"sonora-1"}}}"#)
        try expectRequest(.queue(.move(uid: "sonora-1", gap: 0)), encodesAs: #"{"queue":{"move":{"uid":"sonora-1","gap":0}}}"#)
    }

    @Test func itemVariants() throws {
        try expectRequest(.queue(.add([.path("/Music/a.flac")])), encodesAs: #"{"queue":{"add":[{"path":"/Music/a.flac"}]}}"#)
        try expectRequest(.queue(.add([.search(text: "x", kind: .song)])), encodesAs: #"{"queue":{"add":[{"search":{"text":"x","kind":"song"}}]}}"#)
        try expectRequest(.queue(.add([.local(text: "y", kind: .album)])), encodesAs: #"{"queue":{"add":[{"local":{"text":"y","kind":"album"}}]}}"#)
    }

    @Test func providerSearchWatch() throws {
        try expectRequest(.provider(.list), encodesAs: #"{"provider":"list"}"#)
        try expectRequest(.provider(.current(nil)), encodesAs: #"{"provider":{"current":null}}"#)
        try expectRequest(.provider(.current("spotify")), encodesAs: #"{"provider":{"current":"spotify"}}"#)
        try expectRequest(.search(SonoraSearchQuery(text: "test", kind: nil, limit: 10)), encodesAs: #"{"search":{"text":"test","kind":null,"limit":10}}"#)
        try expectRequest(.search(SonoraSearchQuery(text: "t", kind: .playlist, limit: 5)), encodesAs: #"{"search":{"text":"t","kind":"playlist","limit":5}}"#)
        try expectRequest(.watch(position: true), encodesAs: #"{"watch":{"position":true}}"#)
        try expectRequest(.watch(position: false), encodesAs: #"{"watch":{"position":false}}"#)
    }

    @Test func sessionPlaylistsLyricsLike() throws {
        try expectRequest(.session(.status), encodesAs: #"{"session":"status"}"#)
        try expectRequest(.session(.start), encodesAs: #"{"session":"start"}"#)
        try expectRequest(.session(.leave), encodesAs: #"{"session":"leave"}"#)
        try expectRequest(.session(.join("123456")), encodesAs: #"{"session":{"join":"123456"}}"#)
        try expectRequest(.session(.join(nil)), encodesAs: #"{"session":{"join":null}}"#)
        try expectRequest(.playlists(.list), encodesAs: #"{"playlists":"list"}"#)
        try expectRequest(.playlists(.create(name: "n", tracks: ["l"], local: false)), encodesAs: #"{"playlists":{"create":{"name":"n","tracks":["l"],"local":false}}}"#)
        try expectRequest(.playlists(.rename(id: "p", name: "n")), encodesAs: #"{"playlists":{"rename":{"id":"p","name":"n"}}}"#)
        try expectRequest(.playlists(.visibility(id: "p", isPublic: true)), encodesAs: #"{"playlists":{"visibility":{"id":"p","public":true}}}"#)
        try expectRequest(.playlists(.addTracks(id: "p", tracks: ["a"])), encodesAs: #"{"playlists":{"add-tracks":{"id":"p","tracks":["a"]}}}"#)
        try expectRequest(.playlists(.removeTracks(id: "p", tracks: ["a"])), encodesAs: #"{"playlists":{"remove-tracks":{"id":"p","tracks":["a"]}}}"#)
        try expectRequest(.playlists(.delete(id: "p")), encodesAs: #"{"playlists":{"delete":{"id":"p"}}}"#)
        // serde's own form for a unit variant; Sonora also accepts {"lyrics":null}.
        try expectRequest(.lyrics, encodesAs: #""lyrics""#)
        try expectRequest(.like(nil), encodesAs: #"{"like":null}"#)
        try expectRequest(.like(.toggle), encodesAs: #"{"like":"toggle"}"#)
    }
}

@Suite("Replies decode as Sonora sends them")
struct ReplyDecodingTests {
    @Test func done() throws {
        #expect(try reply(#""done""#) == .done)
    }

    @Test func currentTrack() throws {
        #expect(try reply(#"{"value":{"current":\#(sampleCurrentJSON)}}"#) == .value(.current(sampleCurrent)))
    }

    @Test func nothingLoadedIsNullCurrent() throws {
        #expect(try reply(#"{"value":{"current":null}}"#) == .value(.current(nil)))
    }

    @Test func currentDefaultsProviderLikedAndOrigin() throws {
        let body = #"{"value":{"current":{"state":"idle","track":{"id":null,"title":"x","artists":[""],"album":"","cover":null,"duration":0},"position":0,"volume":50,"shuffle":false,"repeat":"one"}}}"#
        guard case .value(.current(let current?)) = try reply(body) else {
            Issue.record("expected a current track")
            return
        }
        #expect(current.provider == nil)
        #expect(current.liked == false)
        #expect(current.origin == nil)
        #expect(current.repeatMode == .one)
        #expect(current.state == .idle)
        #expect(current.track.id == nil)
    }

    @Test func everyOriginKind() throws {
        for (raw, kind) in [("album", SonoraOriginKind.album), ("playlist", .playlist), ("artist", .artist), ("radio", .radio),
                            ("album-radio", .albumRadio), ("playlist-radio", .playlistRadio), ("artist-radio", .artistRadio),
                            ("liked", .liked), ("local", .local)] {
            let origin = try JSONDecoder().decode(SonoraOrigin.self, from: Data(#"{"kind":"\#(raw)","id":"","name":null}"#.utf8))
            #expect(origin.kind == kind)
        }
    }

    @Test func scalarValues() throws {
        #expect(try reply(#"{"value":{"volume":100}}"#) == .value(.volume(100)))
        #expect(try reply(#"{"value":{"muted":true}}"#) == .value(.muted(true)))
        #expect(try reply(#"{"value":{"shuffle":false}}"#) == .value(.shuffle(false)))
        #expect(try reply(#"{"value":{"repeat":"all"}}"#) == .value(.repeatMode(.all)))
        #expect(try reply(#"{"value":{"provider":"youtube"}}"#) == .value(.provider("youtube")))
        #expect(try reply(#"{"value":{"provider":null}}"#) == .value(.provider(nil)))
        #expect(try reply(#"{"value":{"liked":false}}"#) == .value(.liked(false)))
        #expect(try reply(#"{"value":{"session":null}}"#) == .value(.session(nil)))
    }

    @Test func providersSessionPlaylists() throws {
        #expect(try reply(#"{"value":{"providers":[{"slug":"youtube","stored":true,"current":true},{"slug":"spotify","stored":false,"current":false}]}}"#)
            == .value(.providers([SonoraProvider(slug: "youtube", stored: true, current: true), SonoraProvider(slug: "spotify", stored: false, current: false)])))
        #expect(try reply(#"{"value":{"session":{"code":"123456","provider":"youtube","hosting":true,"members":["Host","Friend"]}}}"#)
            == .value(.session(SonoraSessionInfo(code: "123456", provider: "youtube", hosting: true, members: ["Host", "Friend"]))))
        #expect(try reply(#"{"value":{"playlists":[{"id":"PLdFv8dx-QBfo","name":"izzy2shiesty","public":false,"owned":true}]}}"#)
            == .value(.playlists([SonoraPlaylistSummary(id: "PLdFv8dx-QBfo", name: "izzy2shiesty", isPublic: false, owned: true)])))
    }

    @Test func searchHitsKeepByAsSentAndDefaultTheID() throws {
        let body = #"{"value":{"hits":[{"kind":"album","id":"MPREb_pg25oO7OdC4","title":"TESTING","by":"A$AP Rocky","duration":null,"link":"https://music.youtube.com/browse/MPREb_pg25oO7OdC4"},{"kind":"song","title":"Test","by":" Fabregas Métis Noir","duration":447,"link":"https://music.youtube.com/watch?v=dtQlcQs72yY"}]}}"#
        guard case .value(.hits(let hits)) = try reply(body) else {
            Issue.record("expected hits")
            return
        }
        #expect(hits.count == 2)
        #expect(hits[0].kind == .album)
        #expect(hits[0].duration == nil)
        #expect(hits[1].id == "")
        #expect(hits[1].by == " Fabregas Métis Noir")
        #expect(SonoraFormatting.cleanSearchBy(hits[1].by) == "Fabregas Métis Noir")
        #expect(hits[1].duration == 447)
    }

    @Test func queueWithAndWithoutUIDs() throws {
        let body = #"{"value":{"queue":{"previous":[],"current":{"track":\#(sampleTrackJSON),"kind":"context","uid":"sonora-dd97d548d7ce54a3"},"upcoming":[{"track":\#(sampleTrackJSON),"kind":"queued","uid":"sonora-1"},{"track":\#(sampleTrackJSON),"kind":"suggested","uid":"sonora-2"}],"truncated":true}}}"#
        guard case .value(.queue(let queue)) = try reply(body) else {
            Issue.record("expected a queue")
            return
        }
        #expect(queue.truncated)
        #expect(queue.current?.uid == "sonora-dd97d548d7ce54a3")
        #expect(queue.upcoming.map(\.kind) == [.queued, .suggested])
        #expect(queue.isEditable)

        let steered = #"{"value":{"queue":{"previous":[],"current":{"track":\#(sampleTrackJSON),"kind":"context"},"upcoming":[{"track":\#(sampleTrackJSON),"kind":"context"}]}}}"#
        guard case .value(.queue(let readOnly)) = try reply(steered) else {
            Issue.record("expected a queue")
            return
        }
        #expect(readOnly.upcoming[0].uid == nil)
        #expect(readOnly.truncated == false)
        #expect(readOnly.isEditable == false)
    }

    @Test func syncedLyricsWithRomanization() throws {
        let body = #"{"value":{"lyrics":{"state":"ready","source":"LrcLib","instrumental":false,"synced":true,"current":{"start_ms":198990,"text":"今日","romanized":"kyou"},"next":null,"lines":[{"start_ms":230,"text":"Mood swings","romanized":null},{"start_ms":198990,"text":"今日","romanized":"kyou"}],"truncated":false}}}"#
        guard case .value(.lyrics(let lyrics)) = try reply(body) else {
            Issue.record("expected lyrics")
            return
        }
        #expect(lyrics.state == .ready)
        #expect(lyrics.synced)
        #expect(lyrics.source == "LrcLib")
        #expect(lyrics.current == SonoraLyricsLine(startMs: 198990, text: "今日", romanized: "kyou"))
        #expect(lyrics.next == nil)
        #expect(lyrics.lines.count == 2)
        #expect(lyrics.lines[0].startMs == 230)
    }

    @Test func plainAndMissingLyrics() throws {
        let plain = #"{"value":{"lyrics":{"state":"ready","source":"Spotify","instrumental":false,"synced":false,"current":null,"next":null,"lines":[{"start_ms":null,"text":"one","romanized":null}]}}}"#
        guard case .value(.lyrics(let lyrics)) = try reply(plain) else {
            Issue.record("expected lyrics")
            return
        }
        #expect(lyrics.synced == false)
        #expect(lyrics.lines[0].startMs == nil)
        #expect(lyrics.truncated == false)

        let missing = #"{"value":{"lyrics":{"state":"missing","source":null,"instrumental":false,"synced":false,"current":null,"next":null,"lines":[],"truncated":false}}}"#
        guard case .value(.lyrics(let none)) = try reply(missing) else {
            Issue.record("expected lyrics")
            return
        }
        #expect(none.state == .missing)
        #expect(none.lines.isEmpty)
    }

    @Test func everyFailure() throws {
        let cases: [(String, SonoraWireFailure)] = [
            (#"{"version":3}"#, .version(3)),
            (#""malformed""#, .malformed),
            (#""unsupported""#, .unsupported),
            (#""signed-out""#, .signedOut),
            (#""no-current-track""#, .noCurrentTrack),
            (#""missing-track-id""#, .missingTrackId),
            (#"{"other-provider":{"link":"https://open.spotify.com/x","current":"youtube"}}"#, .otherProvider(link: "https://open.spotify.com/x", current: "youtube")),
            (#"{"unqueueable":"x"}"#, .unqueueable("x")),
            (#"{"unreadable":"/a"}"#, .unreadable("/a")),
            (#"{"unfetched":"l"}"#, .unfetched("l")),
            (#"{"unknown-provider":"z"}"#, .unknownProvider("z")),
            (#"{"no-account":"spotify"}"#, .noAccount("spotify")),
            (#"{"sign-in-failed":"tidal"}"#, .signInFailed("tidal")),
            (#""busy""#, .busy),
            (#""favorite-update-failed""#, .favoriteUpdateFailed),
            (#"{"nothing-found":"q"}"#, .nothingFound("q")),
            (#""steered-read-only""#, .steeredReadOnly),
            (#""account-changed""#, .accountChanged),
            (#""read-only-playlist""#, .readOnlyPlaylist),
            (#"{"unknown-queue-entry":"sonora-1"}"#, .unknownQueueEntry("sonora-1")),
        ]
        for (json, failure) in cases {
            #expect(try reply(#"{"failed":\#(json)}"#) == .failed(failure), "\(json)")
            #expect(failure.errorDescription?.isEmpty == false)
            // And back again, as Sonora would print it.
            let line = try SonoraWireCodec.encodeLine(SonoraReply.failed(failure))
            #expect(try SonoraWireCodec.decodeReply(line.dropLast()) == .failed(failure))
        }
    }

    @Test func everyValueRoundTrips() throws {
        let values: [SonoraWireValue] = [
            .current(sampleCurrent), .current(nil), .volume(7), .muted(true), .shuffle(true), .repeatMode(.one),
            .providers([SonoraProvider(slug: "plex", stored: true, current: false)]), .provider(nil),
            .hits([SonoraSearchHit(kind: .song, id: "a", title: "b", by: "c", duration: 3, link: "d")]),
            .session(SonoraSessionInfo(code: "1", provider: "youtube", hosting: false, members: [])),
            .queue(SonoraQueueSnapshot(previous: [], current: nil, upcoming: [], truncated: false)),
            .lyrics(SonoraLyricsSnapshot(state: .instrumental, source: nil, instrumental: true, synced: false, current: nil, next: nil, lines: [], truncated: false)),
            .liked(true), .playlists([]),
        ]
        for value in values {
            let line = try SonoraWireCodec.encodeLine(SonoraReply.value(value))
            #expect(try SonoraWireCodec.decodeReply(line.dropLast()) == .value(value))
        }
    }

    @Test func anotherEnvelopeVersionIsAMismatch() {
        #expect(throws: SonoraClientError.protocolMismatch(3)) {
            try SonoraWireCodec.decodeReply(Data(#"{"v":3,"body":"done"}"#.utf8))
        }
    }

    @Test func garbageIsMalformed() {
        #expect {
            try SonoraWireCodec.decodeReply(Data("not json".utf8))
        } throws: { error in
            if case SonoraClientError.malformed = error { return true }
            return false
        }
        #expect {
            try SonoraWireCodec.decodeReply(Data(#"{"v":2,"body":{"value":{"brand-new":1}}}"#.utf8))
        } throws: { error in
            if case SonoraClientError.malformed = error { return true }
            return false
        }
    }
}
