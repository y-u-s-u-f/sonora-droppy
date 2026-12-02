import DroppyKit
import Foundation
@testable import Sonora
import SonoraCore
import Testing

/// Answers like a running Sonora: `current` for the current track, `snapshot`
/// for the queue, `done` for every command.
func sonora(current: SonoraCurrent? = nil, queue snapshot: SonoraQueueSnapshot = queue([])) -> FakeTransport.Handler {
    { request in
        switch request {
        case .playback(.currentTrack): return .value(.current(current))
        case .queue(.snapshot): return .value(.queue(snapshot))
        default: return .done
        }
    }
}

@MainActor
@Suite("Sonora bridge", .serialized)
struct BridgeTests {
    // MARK: Watch

    @Test func watchPublishesStateAndRefreshesQueueOnTrackChange() async throws {
        let rig = try Rig(handler: sonora(queue: queue([entry("Next", uid: "n1")])))
        let first = current(track("One", cover: "https://lh3.googleusercontent.com/a=w120-h120"),
                            shuffle: true, repeatMode: .all, liked: true)
        try await rig.connect(first)

        #expect(rig.transport.watchPositions == [false])
        #expect(rig.state.isFavorite)
        #expect(rig.state.isShuffleEnabled)
        #expect(rig.state.repeatMode == .all)
        #expect(rig.state.artworkURL?.absoluteString == "https://lh3.googleusercontent.com/a=w512-h512")
        #expect(rig.state.queue.map(\.id) == ["n1"])
        #expect(rig.transport.count(.queue(.snapshot)) == 1)

        // A play/pause emit for the same track reads nothing again.
        var paused = first
        paused.state = .paused
        rig.transport.emit(paused)
        await settle()
        #expect(rig.transport.count(.queue(.snapshot)) == 1)

        rig.transport.emit(current(track("Two")))
        try await eventually { rig.transport.count(.queue(.snapshot)) == 2 }
        try await eventually { !rig.state.isFavorite && rig.state.repeatMode == .off }
    }

    @Test func withoutNetworkTheSocketIsNeverOpened() async throws {
        let rig = try Rig(granted: [.mediaRead, .mediaTransport])
        await settle()
        #expect(rig.transport.watchCount == 0)
        #expect(rig.state.queueStatusMessage == "Allow network access in Sonora\u{2019}s settings.")
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        rig.droplet.refreshQueue()
        await settle()
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func sessionActivationReconnectsWithoutWaitingForTheRetry() async throws {
        let rig = try Rig()
        try await eventually { rig.transport.watchCount == 1 }
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        try await eventually { rig.transport.watchCount == 2 }
        rig.transport.emit(current())
        try await eventually { rig.droplet.bridge.connection.isConnected }
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        try await eventually { rig.transport.count(.playback(.currentTrack)) == 1 }
        #expect(rig.transport.watchCount == 2)
    }

    @Test func includeSuggestedRepublishesImmediately() async throws {
        let rig = try Rig(handler: sonora(queue: queue([entry("A", uid: "a"), entry("S", uid: "s", kind: .suggested)])))
        try await rig.connect(current())
        #expect(rig.state.queue.map(\.id) == ["a", "s"])
        rig.setPreference(.includeSuggestedInQueue, false)
        try await eventually { rig.state.queue.map(\.id) == ["a"] }
        #expect(rig.transport.count(.queue(.snapshot)) == 1)
    }

    // MARK: Favorite, shuffle, repeat

    @Test func favoriteSendsExplicitLikes() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current())
        rig.droplet.setFavorite(true)
        #expect(rig.state.isFavorite)
        rig.droplet.setFavorite(false)
        rig.droplet.toggleFavorite()
        try await eventually { rig.transport.count(.like(.on)) == 2 && rig.transport.count(.like(.off)) == 1 }
        #expect(rig.state.isFavorite)
    }

    @Test func refusedFavoriteReconciles() async throws {
        let rig = try Rig(handler: sonora(current: current(liked: false)))
        try await rig.connect(current(liked: false))
        rig.transport.setHandler { request in
            if case .like = request { return .failed(.favoriteUpdateFailed) }
            return try await sonora(current: current(liked: false))(request)
        }
        rig.droplet.setFavorite(true)
        #expect(rig.state.isFavorite)
        try await eventually { rig.transport.count(.playback(.currentTrack)) == 1 && !rig.state.isFavorite }
    }

    @Test func likeReplyForAnEarlierTrackIsIgnored() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current(track("One")))
        rig.transport.setHandler { request in
            if case .like = request {
                try await Task.sleep(for: .milliseconds(150))
                return .value(.liked(true))
            }
            return try await sonora()(request)
        }
        rig.droplet.setFavorite(true)
        rig.transport.emit(current(track("Two"), liked: false))
        try await eventually { rig.droplet.bridge.connection.current?.track.title == "Two" }
        try await Task.sleep(for: .milliseconds(250))
        #expect(!rig.state.isFavorite)
    }

    @Test func shuffleSendsExplicitSwitchesAndReconcilesOnFailure() async throws {
        let rig = try Rig(handler: sonora(current: current(shuffle: false)))
        try await rig.connect(current(shuffle: false))
        rig.droplet.setShuffle(true)
        #expect(rig.state.isShuffleEnabled)
        rig.droplet.setShuffle(false)
        try await eventually { rig.transport.count(.playback(.shuffle(.on))) == 1 && rig.transport.count(.playback(.shuffle(.off))) == 1 }

        rig.transport.setHandler { request in
            if case .playback(.shuffle) = request { throw SonoraClientError.timedOut }
            return try await sonora(current: current(shuffle: false))(request)
        }
        rig.droplet.toggleShuffle()
        #expect(rig.state.isShuffleEnabled)
        try await eventually { rig.transport.count(.playback(.currentTrack)) == 1 && !rig.state.isShuffleEnabled }
    }

    @Test func repeatCyclesOffAllOneOff() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current(repeatMode: .off))
        rig.droplet.cycleRepeatMode()
        #expect(rig.state.repeatMode == .all)
        rig.droplet.cycleRepeatMode()
        #expect(rig.state.repeatMode == .one)
        rig.droplet.cycleRepeatMode()
        #expect(rig.state.repeatMode == .off)
        rig.droplet.setRepeatMode(.one)
        try await eventually { rig.transport.requests.filter { if case .playback(.repeatMode) = $0 { true } else { false } }.count == 4 }
        let sent = rig.transport.requests.compactMap { request -> SonoraRepeat? in
            if case .playback(.repeatMode(let mode)) = request { return mode }
            return nil
        }
        #expect(sent == [.all, .one, .off, .one])
    }

    // MARK: Queue

    @Test func playQueueItemMovesThenSkipsWithoutInterleaving() async throws {
        let snapshot = queue([entry("A", uid: "a"), entry("B", uid: "b")])
        let rig = try Rig(handler: sonora(queue: snapshot))
        try await rig.connect(current())
        rig.transport.setHandler { request in
            if case .queue(.move) = request { try await Task.sleep(for: .milliseconds(100)) }
            return try await sonora(queue: snapshot)(request)
        }
        let before = rig.transport.requests.count

        rig.droplet.playQueueItem(id: "b")
        #expect(rig.droplet.performMediaTransport(.nextTrack))
        rig.droplet.promoteQueueItemToNext(id: "a")
        func mutations() -> [SonoraRequest] {
            rig.transport.requests.dropFirst(before).filter { $0 != .queue(.snapshot) }
        }
        try await eventually(timeout: .seconds(3)) { mutations().count == 4 }

        #expect(mutations() == [
            .queue(.move(uid: "b", gap: 0)),
            .playback(.next),
            .playback(.next),
            .queue(.move(uid: "a", gap: 0)),
        ])
        try await eventually { !rig.droplet.bridge.isLoadingQueue }
    }

    @Test func slowQueueSnapshotDoesNotBlockNextTransportCommand() async throws {
        let rig = try Rig(handler: sonora(queue: queue([entry("A", uid: "a")])))
        try await rig.connect(current())
        rig.transport.setHandler { request in
            if case .queue(.snapshot) = request {
                try await Task.sleep(for: .seconds(5))
                return .value(.queue(queue([])))
            }
            return .done
        }
        let before = rig.transport.requests.count

        #expect(rig.droplet.performMediaTransport(.nextTrack))
        try await eventually { rig.transport.requests.dropFirst(before).contains(.queue(.snapshot)) }
        #expect(rig.droplet.performMediaTransport(.previousTrack))
        try await eventually(timeout: .milliseconds(500)) {
            rig.transport.requests.dropFirst(before).contains(.playback(.previous))
        }
        rig.droplet.deactivate()
    }

    @Test func readOnlyQueueRowsAreNeverSent() async throws {
        let steered = queue([entry("A", uid: nil, kind: .context)])
        let rig = try Rig(handler: sonora(queue: steered))
        try await rig.connect(current())
        let id = try #require(rig.state.queue.first?.id)
        #expect(id.hasPrefix("readonly:"))

        rig.droplet.playQueueItem(id: id)
        rig.droplet.promoteQueueItemToNext(id: id)
        rig.droplet.playQueueItem(id: "missing")
        await settle()
        #expect(!rig.transport.requests.contains { if case .queue(.move) = $0 { true } else { false } })
        #expect(rig.droplet.bridge.queueError == .steeredReadOnly)
    }

    @Test func olderQueueReplyNeverOverwritesANewerOne() async throws {
        let rig = try Rig(handler: sonora(queue: queue([entry("A", uid: "a")])))
        try await rig.connect(current())
        let snapshots = Counter()
        rig.transport.setHandler { request in
            guard case .queue(.snapshot) = request else { return .done }
            if snapshots.next() == 0 {
                try await Task.sleep(for: .milliseconds(150))
                return .value(.queue(queue([entry("Old", uid: "old")])))
            }
            return .value(.queue(queue([entry("New", uid: "new")])))
        }
        // The promote reads the queue back slowly; a refresh asked for after
        // it answers first and must win.
        rig.droplet.promoteQueueItemToNext(id: "a")
        try await eventually { snapshots.value == 1 }
        rig.droplet.refreshQueue()
        try await eventually { rig.state.queue.map(\.id) == ["new"] }
        #expect(!rig.state.isLoadingQueue)
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.state.queue.map(\.id) == ["new"])
        #expect(!rig.state.isLoadingQueue)
    }

    @Test func queueFailureIsShownWhenEmpty() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current())
        rig.transport.setHandler { _ in .failed(.busy) }
        rig.droplet.refreshQueue()
        try await eventually { rig.state.queueStatusMessage == SonoraWireFailure.busy.errorDescription }
        #expect(!rig.state.isLoadingQueue)
    }

    // MARK: Transport

    @Test func transportCommandsGoOverTheSocket() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current(track("S", duration: 200), state: .playing))
        let commands: [DropletMediaTransportCommand] = [
            .togglePlayPause, .play, .pause, .nextTrack, .previousTrack,
            .seek(42.6), .seek(500), .seek(-3), .seek(.nan),
        ]
        for command in commands { #expect(rig.droplet.performMediaTransport(command)) }
        let expected: [SonoraRequest] = [
            .playback(.toggle), .playback(.play), .playback(.pause), .playback(.next), .playback(.previous),
            .playback(.seekTime(.to(43))), .playback(.seekTime(.to(200))),
            .playback(.seekTime(.to(0))), .playback(.seekTime(.to(0))),
        ]
        try await eventually { expected.allSatisfy { rig.transport.requests.contains($0) } }
        #expect(rig.transport.count(.playback(.seekTime(.to(0)))) == 2)
        #expect(rig.droplet.bridge.connection.current?.state == .paused)
    }

    @Test func transportFallsBackToMediaRemote() async throws {
        let rig = try Rig(handler: sonora())
        try await eventually { rig.transport.watchCount > 0 }
        #expect(!rig.droplet.performMediaTransport(.togglePlayPause))

        rig.transport.emit(current())
        try await eventually { rig.droplet.bridge.connection.isConnected }
        rig.setPreference(.useDirectTransport, false)
        #expect(!rig.droplet.performMediaTransport(.nextTrack))

        let readOnly = try Rig(granted: [.networkClient, .mediaRead], handler: sonora())
        try await readOnly.connect(current())
        #expect(!readOnly.droplet.performMediaTransport(.play))
    }

    // MARK: Lyrics

    @Test func lyricsRetryWhileSonoraIsLoading() async throws {
        let calls = Counter()
        let ready = lyrics(.ready, lines: [SonoraLyricsLine(startMs: 2_000, text: "Hi", romanized: nil)])
        let rig = try Rig(handler: { request in
            if case .lyrics = request { return .value(.lyrics(calls.next() == 0 ? lyrics(.loading) : ready)) }
            return try await sonora()(request)
        })
        try await rig.connect(current(track("Song", artists: ["Main", "Feat"])))
        let result = await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "Song", artist: "Main"))
        #expect(result == .synced([DropletMediaLyricLine(timestamp: 2, text: "Hi")]))
        #expect(rig.transport.count(.lyrics) == 2)
    }

    @Test func plainLyricsAreReturned() async throws {
        let plain = lyrics(.ready, synced: false, lines: [SonoraLyricsLine(startMs: nil, text: "Words", romanized: nil)])
        let rig = try Rig(handler: { request in
            if case .lyrics = request { return .value(.lyrics(plain)) }
            return try await sonora()(request)
        })
        try await rig.connect(current(track("Song")))
        #expect(await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "Song")) == .plain(["Words"]))
    }

    @Test func lyricsForAnotherTrackAreNil() async throws {
        let rig = try Rig(handler: { request in
            if case .lyrics = request {
                return .value(.lyrics(lyrics(.ready, lines: [SonoraLyricsLine(startMs: 0, text: "x", romanized: nil)])))
            }
            return try await sonora(current: current(track("Song")))(request)
        })
        try await rig.connect(current(track("Song")))
        #expect(await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "Different")) == nil)
        #expect(rig.transport.count(.playback(.currentTrack)) == 1)
        #expect(rig.transport.count(.lyrics) == 0)
    }

    @Test func lyricsHonorThePreferenceAndCancellation() async throws {
        let rig = try Rig(handler: { request in
            if case .lyrics = request {
                return .value(.lyrics(lyrics(.ready, lines: [SonoraLyricsLine(startMs: 0, text: "x", romanized: nil)])))
            }
            return try await sonora()(request)
        })
        try await rig.connect(current(track("Song")))
        let request = DropletMediaTrack(title: "Song")

        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await rig.droplet.fetchLyrics(for: request)
        }
        #expect(await cancelled.value == nil)

        rig.setPreference(.useSonoraLyrics, false)
        #expect(await rig.droplet.fetchLyrics(for: request) == nil)
        #expect(rig.transport.count(.lyrics) == 0)
    }

    // MARK: Lifecycle

    @Test func deactivateCancelsAndStaleEmitsNeverLand() async throws {
        let rig = try Rig(handler: { request in
            if case .queue(.snapshot) = request { try await Task.sleep(for: .seconds(5)) }
            return .done
        })
        try await eventually { rig.transport.watchCount == 1 }
        rig.transport.emit(current(liked: true))
        try await eventually { rig.state.isFavorite && rig.state.isLoadingQueue }

        rig.droplet.deactivate()
        #expect(rig.state == .empty)
        rig.transport.emit(current(liked: true), on: 0)
        await settle()
        #expect(rig.state == .empty)
        #expect(rig.droplet.bridge.connection == .disconnected)

        try rig.droplet.activate(host: rig.host)
        try await eventually { rig.transport.watchCount == 2 }
        rig.transport.emit(current(shuffle: true), on: 0)
        await settle()
        #expect(!rig.state.isShuffleEnabled)
        rig.transport.emit(current(shuffle: true), on: 1)
        try await eventually { rig.state.isShuffleEnabled }
        rig.droplet.deactivate()
    }

    @Test func lostConnectionClearsTheQueueAndRetries() async throws {
        let rig = try Rig(handler: sonora(queue: queue([entry("A", uid: "a")])))
        try await rig.connect(current())
        #expect(!rig.state.queue.isEmpty)
        rig.transport.finish(throwing: SonoraClientError.notRunning)
        try await eventually { rig.droplet.bridge.connection == .disconnected }
        #expect(rig.state.queue.isEmpty)
        #expect(rig.state.queueStatusMessage == "Sonora is not running.")
        try await eventually { rig.transport.watchCount == 2 }

        rig.transport.finish(throwing: SonoraClientError.protocolMismatch(3))
        try await eventually { rig.droplet.bridge.connection == .protocolMismatch(3) }
        rig.droplet.deactivate()
    }

    @Test func startingWithSonoraClosedPublishesDisconnectedStatus() async throws {
        let rig = try Rig()
        #expect(rig.state.queueStatusMessage == "Sonora is not running.")
        try await eventually { rig.transport.watchCount == 1 }
        rig.transport.finish(throwing: SonoraClientError.notRunning)
        try await eventually { rig.transport.watchCount >= 2 }
        #expect(rig.state.queueStatusMessage == "Sonora is not running.")
        rig.droplet.deactivate()
    }

    @Test func networkOnlyGrantNeverWatchesOrPublishesMedia() async throws {
        let rig = try Rig(granted: [.networkClient], handler: sonora(current: current(liked: true)))
        await settle()
        #expect(rig.transport.watchCount == 0)
        #expect(rig.droplet.bridge.connection == .mediaAccessNotGranted)
        #expect(rig.state == .empty)
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        rig.droplet.trackDidChange(DropletMediaTrack(title: "Song"))
        rig.droplet.refreshQueue()
        await settle()
        #expect(rig.transport.watchCount == 0)
        #expect(rig.transport.requests.isEmpty)
        #expect(rig.state == .empty)
    }

    @Test func delayedFavoriteOnNeverOverwritesLaterFavoriteOff() async throws {
        let rig = try Rig(handler: sonora())
        try await rig.connect(current(liked: false))
        rig.transport.setHandler { request in
            if request == .like(.on) {
                try await Task.sleep(for: .milliseconds(120))
                return .value(.liked(true))
            }
            if request == .like(.off) {
                return .value(.liked(false))
            }
            return try await sonora()(request)
        }
        rig.droplet.setFavorite(true)
        rig.droplet.setFavorite(false)
        #expect(!rig.state.isFavorite)
        try await eventually { rig.transport.count(.like(.on)) == 1 && rig.transport.count(.like(.off)) == 1 }
        let likeRequests = rig.transport.requests.filter { if case .like = $0 { true } else { false } }
        #expect(likeRequests == [.like(.on), .like(.off)])
        #expect(!rig.state.isFavorite)
    }

    @Test func delayedReconcileNeverRestoresPreviousTrackAfterWatchUpdate() async throws {
        let trackA = current(track("Track A"), liked: false)
        let trackB = current(track("Track B"), liked: true)
        let rig = try Rig(handler: sonora(current: trackA))
        try await rig.connect(trackA)
        rig.transport.setHandler { request in
            if case .playback(.currentTrack) = request {
                try await Task.sleep(for: .milliseconds(150))
                return .value(.current(trackA))
            }
            return try await sonora(current: trackA)(request)
        }
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        try await eventually { rig.transport.count(.playback(.currentTrack)) == 1 }
        rig.transport.emit(trackB)
        try await eventually { rig.droplet.bridge.connection.current?.track.title == "Track B" }
        try await Task.sleep(for: .milliseconds(220))
        #expect(rig.droplet.bridge.connection.current?.track.title == "Track B")
        #expect(rig.state.isFavorite)
    }

    @Test func lyricsInvalidatedByIdleOrTrackChangeReturnNil() async throws {
        let obsolete = lyrics(.ready, synced: false, lines: [SonoraLyricsLine(startMs: nil, text: "obsolete", romanized: nil)])
        let rig = try Rig(handler: { request in
            if case .lyrics = request {
                try await Task.sleep(for: .milliseconds(120))
                return .value(.lyrics(obsolete))
            }
            return try await sonora()(request)
        })
        try await rig.connect(current(track("Song A")))

        let idleTask = Task { @MainActor in
            await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "Song A"))
        }
        try await eventually { rig.transport.count(.lyrics) == 1 }
        rig.transport.emit(nil)
        #expect(await idleTask.value == nil)

        rig.transport.emit(current(track("Song A")))
        try await eventually { rig.droplet.bridge.connection.current?.track.title == "Song A" }
        let trackChangeTask = Task { @MainActor in
            await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "Song A"))
        }
        try await eventually { rig.transport.count(.lyrics) == 2 }
        rig.droplet.trackDidChange(DropletMediaTrack(title: "Song B"))
        #expect(await trackChangeTask.value == nil)
    }

    @Test func queuedFavoriteDoesNotLikeANewerTrack() async throws {
        let songA = current(track("Song A"), state: .playing, liked: false)
        let songB = current(track("Song B"), state: .playing, liked: false)
        let rig = try Rig(handler: sonora(current: songA))
        try await rig.connect(songA)
        rig.transport.setHandler { request in
            if request == .playback(.pause) {
                try await Task.sleep(for: .milliseconds(120))
                return .done
            }
            return try await sonora(current: songA)(request)
        }
        #expect(rig.droplet.performMediaTransport(.pause))
        rig.droplet.setFavorite(true)
        rig.transport.emit(songB)
        try await eventually { rig.droplet.bridge.connection.current?.track.title == "Song B" }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.transport.count(.like(.on)) == 0)
        #expect(!rig.state.isFavorite)
    }

    @Test func delayedReconcilePreservesNewerShuffleEdit() async throws {
        let initial = current(track("Song A"), shuffle: false)
        let rig = try Rig(handler: sonora(current: initial))
        try await rig.connect(initial)
        rig.transport.setHandler { request in
            if request == .playback(.currentTrack) {
                try await Task.sleep(for: .milliseconds(120))
                return .value(.current(initial))
            }
            return try await sonora(current: initial)(request)
        }
        rig.droplet.mediaSessionDidActivate(bundleIdentifier: "dev.nolight.sonora")
        try await eventually { rig.transport.count(.playback(.currentTrack)) == 1 }
        rig.droplet.setShuffle(true)
        #expect(rig.state.isShuffleEnabled)
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.state.isShuffleEnabled)
    }

    @Test func whitespaceOnlyTitleNeverReturnsLyrics() async throws {
        let rig = try Rig(handler: { request in
            if case .lyrics = request {
                return .value(.lyrics(lyrics(.ready, lines: [SonoraLyricsLine(startMs: 0, text: "x", romanized: nil)])))
            }
            return try await sonora(current: current(track("Song A")))(request)
        })
        try await rig.connect(current(track("Song A")))
        #expect(await rig.droplet.fetchLyrics(for: DropletMediaTrack(title: "   ", artist: "Other")) == nil)
        #expect(rig.transport.count(.lyrics) == 0)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
}
