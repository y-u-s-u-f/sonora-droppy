import Darwin
import Foundation
import Testing
@testable import SonoraCore

/// Read-only checks against the Sonora running on this Mac, skipped when it
/// is not. Nothing here plays, pauses, seeks, likes, or touches the queue or
/// the volume: every request is a read.
let liveSocket: String? = {
    guard let path = SonoraSocketClient.defaultSocketPath(), acceptsConnections(path) else { return nil }
    return path
}()

/// Whether something listens on `path`: a stale socket file left by a
/// Sonora that quit refuses the connection.
func acceptsConnections(_ path: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        raw.copyBytes(from: bytes)
        raw[bytes.count] = 0
    }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    } == 0
}

@Suite("Live Sonora, read-only", .serialized, .enabled(if: liveSocket != nil, "Sonora is not running"))
struct LiveSonoraTests {
    let client = SonoraSocketClient()

    @Test func currentTrack() async throws {
        guard case .value(.current(let current)) = try await client.exchange(.playback(.currentTrack), timeout: 5) else {
            Issue.record("expected a current value")
            return
        }
        if let current {
            #expect(!current.track.title.isEmpty)
            #expect(current.volume <= 100)
            #expect(current.track.duration == 0 || current.position <= current.track.duration + 1)
        }
    }

    @Test func queueSnapshot() async throws {
        guard case .value(.queue(let queue)) = try await client.exchange(.queue(.snapshot), timeout: 5) else {
            Issue.record("expected a queue")
            return
        }
        #expect(queue.upcoming.count <= 100)
        #expect(queue.previous.count <= 100)
    }

    @Test func lyrics() async throws {
        guard case .value(.lyrics(let lyrics)) = try await client.exchange(.lyrics, timeout: 5) else {
            Issue.record("expected lyrics")
            return
        }
        #expect(lyrics.lines.count <= 500)
        if lyrics.synced {
            #expect(lyrics.lines.allSatisfy { $0.startMs != nil })
        }
    }

    @Test func providers() async throws {
        guard case .value(.providers(let providers)) = try await client.exchange(.provider(.list), timeout: 5) else {
            Issue.record("expected providers")
            return
        }
        #expect(providers.map(\.slug).contains("youtube"))
        #expect(providers.filter(\.current).count <= 1)
        guard case .value(.provider(let current)) = try await client.exchange(.provider(.current(nil)), timeout: 5) else {
            Issue.record("expected the current provider")
            return
        }
        #expect(current == providers.first(where: \.current)?.slug)
    }

    @Test func sessionStatus() async throws {
        guard case .value(.session) = try await client.exchange(.session(.status), timeout: 5) else {
            Issue.record("expected a session value")
            return
        }
    }

    @Test func readsWithoutChanging() async throws {
        guard case .value(.muted) = try await client.exchange(.playback(.mute(nil)), timeout: 5) else {
            Issue.record("expected the mute state")
            return
        }
        guard case .value(.volume(let volume)) = try await client.exchange(.playback(.volume(nil)), timeout: 5) else {
            Issue.record("expected the volume")
            return
        }
        #expect(volume <= 100)
        let liked = try await client.exchange(.like(nil), timeout: 5)
        switch liked {
        case .value(.liked), .failed(.noCurrentTrack), .failed(.signedOut), .failed(.missingTrackId): break
        default: Issue.record("unexpected like reply \(liked)")
        }
        let playlists = try await client.exchange(.playlists(.list), timeout: 20)
        switch playlists {
        case .value(.playlists), .failed(.signedOut): break
        default: Issue.record("unexpected playlists reply \(playlists)")
        }
    }

    @Test func watchDeliversTheFirstEmitAndStopsCleanly() async throws {
        let before = openSocketCount()
        var first: SonoraCurrent??
        for try await current in client.watch(includePosition: false) {
            first = .some(current)
            break
        }
        #expect(first != nil)
        // The cancelled watch must give its descriptor back.
        #expect(await eventually { openSocketCount() <= before })
    }
}

/// Unix sockets this process holds open.
func openSocketCount() -> Int {
    (0..<Int32(getdtablesize())).filter { fd in
        var info = stat()
        return fstat(fd, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
    }.count
}
