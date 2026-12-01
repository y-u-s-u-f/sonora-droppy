import Darwin
import Foundation
import Testing
@testable import SonoraCore

/// A stand-in Sonora on a socket of its own: it reads one request line per
/// connection and answers with whatever the test's handler returns, then
/// either closes or holds the connection open and reports when the client
/// hangs up.
final class FakeSonora: @unchecked Sendable {
    enum Answer {
        /// Send these lines, then close.
        case lines([Data])
        /// Send these lines and wait for the client to close.
        case stream([Data])
        /// Close without answering.
        case hangUp
        /// Send these bytes one at a time, `interval` apart, then close.
        case dribble(Data, interval: TimeInterval)
    }

    let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var requests: [Data] = []
    private var clientClosedCount = 0
    private let handler: @Sendable (Data) -> Answer

    init(handler: @escaping @Sendable (Data) -> Answer) throws {
        path = NSTemporaryDirectory() + "sc-\(UUID().uuidString.prefix(8)).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { throw SonoraClientError.io(operation: "bind", code: errno) }
        listener = fd
        self.handler = handler
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    var receivedRequests: [Data] { lock.withLock { requests } }
    var clientsClosed: Int { lock.withLock { clientClosedCount } }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(path)
    }

    private func acceptLoop() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var line = Data()
        var byte: UInt8 = 0
        while read(client, &byte, 1) == 1 {
            if byte == 0x0A { break }
            line.append(byte)
        }
        lock.withLock { requests.append(line) }
        switch handler(line) {
        case .hangUp:
            return
        case .lines(let lines):
            for line in lines { send(line, to: client) }
        case .stream(let lines):
            for line in lines { send(line, to: client) }
            // Blocks until the client closes its end.
            while read(client, &byte, 1) > 0 {}
            lock.withLock { clientClosedCount += 1 }
        case .dribble(let bytes, let interval):
            for byte in bytes {
                send(Data([byte]), to: client)
                Thread.sleep(forTimeInterval: interval)
            }
        }
    }

    private func send(_ data: Data, to client: Int32) {
        _ = data.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
    }
}

func currentLine(_ current: SonoraCurrent?) throws -> Data {
    try SonoraWireCodec.encodeLine(SonoraReply.value(.current(current)))
}

/// How many descriptors this process has open.
func openDescriptorCount() -> Int {
    (0..<min(Int(getdtablesize()), 65_536)).filter { fcntl(Int32($0), F_GETFD) != -1 }.count
}

/// Polls until `condition` holds or `seconds` pass.
func eventually(within seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@Suite("Socket client against a fake Sonora", .serialized)
struct SocketClientTests {
    @Test func exchangeSendsOneLineAndReadsTheReply() async throws {
        let server = try FakeSonora { _ in .lines([try! SonoraWireCodec.encodeLine(SonoraReply.value(.volume(42)))]) }
        defer { server.stop() }
        let client = SonoraSocketClient(socketPath: server.path)
        let reply = try await client.exchange(.playback(.volume(nil)), timeout: 2)
        #expect(reply == .value(.volume(42)))
        #expect(try server.receivedRequests.map(jsonObject) == [jsonObject(#"{"v":2,"body":{"playback":{"volume":null}}}"#)])
    }

    @Test func noSocketMeansNotRunning() async {
        let client = SonoraSocketClient(socketPath: NSTemporaryDirectory() + "absent-\(UUID().uuidString.prefix(6)).sock")
        await #expect(throws: SonoraClientError.notRunning) {
            try await client.exchange(.playback(.currentTrack), timeout: 1)
        }
    }

    @Test func aHangUpIsClosed() async throws {
        let server = try FakeSonora { _ in .hangUp }
        defer { server.stop() }
        await #expect(throws: SonoraClientError.closed) {
            try await SonoraSocketClient(socketPath: server.path).exchange(.lyrics, timeout: 2)
        }
    }

    @Test func anotherVersionIsAMismatch() async throws {
        let server = try FakeSonora { _ in .lines([Data(#"{"v":3,"body":"done"}"#.utf8) + Data([0x0A])]) }
        defer { server.stop() }
        await #expect(throws: SonoraClientError.protocolMismatch(3)) {
            try await SonoraSocketClient(socketPath: server.path).exchange(.playback(.toggle), timeout: 2)
        }
    }

    @Test func silenceTimesOut() async throws {
        let server = try FakeSonora { _ in .stream([]) }
        defer { server.stop() }
        let started = Date()
        await #expect(throws: SonoraClientError.timedOut) {
            try await SonoraSocketClient(socketPath: server.path).exchange(.playback(.currentTrack), timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func aReplySplitAcrossWritesIsReassembled() async throws {
        let whole = try SonoraWireCodec.encodeLine(SonoraReply.value(.current(sampleCurrent)))
        let middle = whole.count / 2
        let server = try FakeSonora { _ in .lines([whole.prefix(middle), whole.suffix(from: middle)]) }
        defer { server.stop() }
        let reply = try await SonoraSocketClient(socketPath: server.path).exchange(.playback(.currentTrack), timeout: 2)
        #expect(reply == .value(.current(sampleCurrent)))
    }

    @Test func watchYieldsEveryEmitAndClosesTheSocketWhenCancelled() async throws {
        var paused = sampleCurrent
        paused.state = .paused
        let lines = [try currentLine(sampleCurrent), try currentLine(nil), try currentLine(paused)]
        // All three in one write: the reader must split them and surface the latest state without hanging under newest-1 buffering.
        let server = try FakeSonora { _ in .stream([lines.reduce(Data(), +)]) }
        defer { server.stop() }

        var received: [SonoraCurrent?] = []
        for try await current in SonoraSocketClient(socketPath: server.path).watch(includePosition: true) {
            received.append(current)
            if current == paused { break }
        }
        #expect(!received.isEmpty)
        #expect(received.last == .some(paused))
        let expected: [SonoraCurrent?] = [sampleCurrent, nil, paused]
        var cursor = 0
        for item in received {
            while cursor < expected.count && expected[cursor] != item { cursor += 1 }
            #expect(cursor < expected.count)
            cursor += 1
        }
        #expect(try server.receivedRequests.map(jsonObject) == [jsonObject(#"{"v":2,"body":{"watch":{"position":true}}}"#)])
        #expect(await eventually { server.clientsClosed == 1 })
    }

    @Test func cancellingTheTaskClosesAnIdleWatch() async throws {
        let server = try FakeSonora { _ in .stream([try! currentLine(nil)]) }
        defer { server.stop() }
        let client = SonoraSocketClient(socketPath: server.path)
        let firstEmit = AsyncStream<Void>.makeStream()
        let task = Task {
            for try await _ in client.watch(includePosition: false) {
                firstEmit.continuation.yield()
            }
        }
        for await _ in firstEmit.stream { break }
        task.cancel()
        #expect(await eventually { server.clientsClosed == 1 })
    }

    @Test func watchEndsWithClosedWhenSonoraQuits() async throws {
        let server = try FakeSonora { _ in .lines([try! currentLine(sampleCurrent)]) }
        defer { server.stop() }
        var received = 0
        await #expect(throws: SonoraClientError.closed) {
            for try await _ in SonoraSocketClient(socketPath: server.path).watch(includePosition: false) {
                received += 1
            }
        }
        #expect(received == 1)
    }

    @Test func watchSurfacesARefusal() async throws {
        let server = try FakeSonora { _ in .lines([try! SonoraWireCodec.encodeLine(SonoraReply.failed(.version(3)))]) }
        defer { server.stop() }
        await #expect(throws: SonoraWireFailure.version(3)) {
            for try await _ in SonoraSocketClient(socketPath: server.path).watch(includePosition: false) {}
        }
    }

    @Test func watchWithoutSonoraFailsAtOnce() async {
        let client = SonoraSocketClient(socketPath: NSTemporaryDirectory() + "absent-\(UUID().uuidString.prefix(6)).sock")
        await #expect(throws: SonoraClientError.notRunning) {
            for try await _ in client.watch(includePosition: false) {}
        }
    }

    @Test func aPreCancelledExchangeNeverReachesSonora() async throws {
        let server = try FakeSonora { _ in .lines([try! SonoraWireCodec.encodeLine(SonoraReply.done)]) }
        defer { server.stop() }
        let client = SonoraSocketClient(socketPath: server.path)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.exchange(.playback(.toggle), timeout: 2)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.receivedRequests.isEmpty)
    }

    @Test func cancellingAStalledExchangeReturnsPromptlyAndClosesTheSocket() async throws {
        let baseline = openDescriptorCount()
        let server = try FakeSonora { _ in .stream([]) }
        let client = SonoraSocketClient(socketPath: server.path)
        let task = Task { try await client.exchange(.playback(.currentTrack), timeout: 30) }
        #expect(await eventually { server.receivedRequests.count == 1 })
        let cancelled = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(cancelled) < 1)
        #expect(await eventually { server.clientsClosed == 1 })
        server.stop()
        #expect(await eventually { openDescriptorCount() == baseline })
    }

    @Test func aReplyDribbledPastTheTimeoutTimesOut() async throws {
        let line = try SonoraWireCodec.encodeLine(SonoraReply.value(.current(sampleCurrent)))
        let server = try FakeSonora { _ in .dribble(line, interval: 0.05) }
        defer { server.stop() }
        let started = Date()
        await #expect(throws: SonoraClientError.timedOut) {
            try await SonoraSocketClient(socketPath: server.path).exchange(.playback(.currentTrack), timeout: 0.5)
        }
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func aWholeReplyLongerThanTheLimitIsRefused() async throws {
        let line = try SonoraWireCodec.encodeLine(SonoraReply.value(.current(sampleCurrent)))
        #expect(line.count > 64)
        let server = try FakeSonora { _ in .lines([line]) }
        defer { server.stop() }
        let client = SonoraSocketClient(socketPath: server.path, maximumLineLength: 64)
        let error = await #expect(throws: SonoraClientError.self) {
            try await client.exchange(.playback(.currentTrack), timeout: 2)
        }
        guard case .malformed = error else {
            Issue.record("expected malformed, got \(String(describing: error))")
            return
        }
    }

    @Test func theDefaultPathIsInTheDarwinUserTempDirectory() {
        let path = SonoraSocketClient.defaultSocketPath()
        #expect(path?.hasSuffix("/sonora.sock") == true || path?.hasSuffix("/sonora-dev.sock") == true)
        #expect(path?.hasPrefix("/var/folders/") == true || path?.hasPrefix("/private/var/folders/") == true)
    }
}
