import DroppyKit
import DroppyKitHarness
import Foundation
@testable import Sonora
import SonoraCore

func track(_ title: String, id: String? = nil, artists: [String] = ["Artist"], album: String = "Album",
           cover: String? = nil, duration: UInt64 = 200) -> SonoraTrack {
    SonoraTrack(id: id ?? title, title: title, artists: artists, album: album, cover: cover, duration: duration)
}

func current(_ track: SonoraTrack = track("Song"), state: SonoraPlaybackState = .playing, shuffle: Bool = false,
             repeatMode: SonoraRepeat = .off, liked: Bool = false, provider: String? = "youtube") -> SonoraCurrent {
    SonoraCurrent(state: state, track: track, position: 0, volume: 50, shuffle: shuffle, repeatMode: repeatMode,
                  provider: provider, liked: liked, origin: nil)
}

func entry(_ title: String, uid: String?, kind: SonoraQueueEntryKind = .queued) -> SonoraQueueEntry {
    SonoraQueueEntry(track: track(title), kind: kind, uid: uid)
}

func queue(_ upcoming: [SonoraQueueEntry]) -> SonoraQueueSnapshot {
    SonoraQueueSnapshot(previous: [], current: nil, upcoming: upcoming, truncated: false)
}

func lyrics(_ state: SonoraLyricsStatus, synced: Bool = true, instrumental: Bool = false,
            lines: [SonoraLyricsLine] = []) -> SonoraLyricsSnapshot {
    SonoraLyricsSnapshot(state: state, source: nil, instrumental: instrumental, synced: synced,
                         current: nil, next: nil, lines: lines, truncated: false)
}

/// Sonora's socket, answered by a closure the test sets, with every request
/// recorded and the watch stream driven by hand.
final class FakeTransport: SonoraTransporting, @unchecked Sendable {
    typealias Handler = @Sendable (SonoraRequest) async throws -> SonoraReply

    private let lock = NSLock()
    private var _requests: [SonoraRequest] = []
    private var _handler: Handler
    private var _watches: [AsyncThrowingStream<SonoraCurrent?, Error>.Continuation] = []
    private var _watchPositions: [Bool] = []

    init(handler: @escaping Handler = { _ in .done }) {
        _handler = handler
    }

    var requests: [SonoraRequest] { lock.withLock { _requests } }
    var watchCount: Int { lock.withLock { _watches.count } }
    var watchPositions: [Bool] { lock.withLock { _watchPositions } }

    func setHandler(_ handler: @escaping Handler) { lock.withLock { _handler = handler } }

    func count(_ request: SonoraRequest) -> Int { requests.filter { $0 == request }.count }

    func exchange(_ request: SonoraRequest, timeout: TimeInterval) async throws -> SonoraReply {
        let handler = lock.withLock {
            _requests.append(request)
            return _handler
        }
        return try await handler(request)
    }

    func watch(includePosition: Bool) -> AsyncThrowingStream<SonoraCurrent?, Error> {
        let (stream, continuation) = AsyncThrowingStream<SonoraCurrent?, Error>.makeStream()
        lock.withLock {
            _watches.append(continuation)
            _watchPositions.append(includePosition)
        }
        return stream
    }

    /// Ends the newest watch with `error`, as a dropped socket does.
    func finish(throwing error: Error) {
        lock.withLock { _watches.last }?.finish(throwing: error)
    }

    /// Emits on the newest watch, or on the one at `index`.
    func emit(_ current: SonoraCurrent?, on index: Int? = nil) {
        lock.withLock { index.map { _watches[$0] } ?? _watches.last }?.yield(current)
    }
}

/// A droplet activated on a harness host with the capabilities granted.
@MainActor
struct Rig {
    let transport: FakeTransport
    let droplet: SonoraDroplet
    let host: DropletHost

    init(granted: Set<DropletPermission> = [.networkClient, .mediaRead, .mediaTransport],
         handler: @escaping FakeTransport.Handler = { _ in .done }) throws {
        transport = FakeTransport(handler: handler)
        droplet = SonoraDroplet(bridge: SonoraBridge(transport: transport, retryDelay: .milliseconds(20)))
        let recorder = HarnessRecorder()
        recorder.grantedCapabilities = granted
        host = DropletHost.harness(dropletID: SonoraDroplet.id, recorder: recorder)
        try droplet.activate(host: host)
    }

    /// The newest state the droplet published to Droppy.
    var state: DropletMediaPlayerState {
        var latest = DropletMediaPlayerState.empty
        let subscription = droplet.mediaPlayerState.sink { latest = $0 }
        subscription.cancel()
        return latest
    }

    func setPreference(_ key: SonoraPreferences.Key, _ value: Bool) {
        host.preferences.setValue(value, forKey: key.rawValue)
    }

    /// Connects: waits for the watch, emits `current`, and waits for the
    /// first queue read to complete.
    func connect(_ current: SonoraCurrent?) async throws {
        try await eventually { transport.watchCount > 0 }
        let snapshotsBefore = transport.count(.queue(.snapshot))
        transport.emit(current)
        try await eventually {
            droplet.bridge.connection.isConnected
                && transport.count(.queue(.snapshot)) > snapshotsBefore
                && !droplet.bridge.isLoadingQueue
        }
    }
}

struct Timeout: Error, CustomStringConvertible {
    let description = "condition never became true"
}

@MainActor
func eventually(timeout: Duration = .seconds(2), _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw Timeout() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Lets queued main-actor work run, for asserting that something did NOT happen.
@MainActor
func settle() async {
    try? await Task.sleep(for: .milliseconds(80))
}
