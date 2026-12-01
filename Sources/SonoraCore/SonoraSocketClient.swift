//
//  SonoraSocketClient.swift
//  SonoraCore
//
//  Talks to the running Sonora app over its single-instance socket, the one
//  its own `sonora` command line uses: a Unix stream socket in the user's
//  Darwin temporary directory, one request per connection. No process is
//  started, and every blocking call runs on a queue of the client's own,
//  never on the main actor or Swift's cooperative threads.
//

import Darwin
import Foundation

/// The seam the droplet talks through: the socket in Droppy, a mock in tests.
public protocol SonoraTransporting: Sendable {
    /// Sends one request and reads its one reply.
    func exchange(_ request: SonoraRequest, timeout: TimeInterval) async throws -> SonoraReply
    /// The current track, again on every change (every second while playing
    /// when `includePosition`), until Sonora quits or the stream is cancelled.
    /// `nil` means nothing is loaded.
    func watch(includePosition: Bool) -> AsyncThrowingStream<SonoraCurrent?, Error>
}

public enum SonoraClientError: Error, Sendable, Equatable, LocalizedError {
    /// No socket, or nobody listening on it.
    case notRunning
    case timedOut
    /// Sonora closed the connection without answering.
    case closed
    case io(operation: String, code: Int32)
    case malformed(String)
    case protocolMismatch(UInt32)
    /// The reply was not the kind the request asks for.
    case unexpectedReply

    public var errorDescription: String? {
        switch self {
        case .notRunning: return "Sonora is not running."
        case .timedOut: return "Sonora did not answer in time."
        case .closed: return "Sonora closed the connection without answering."
        case .io(let operation, let code): return "Could not \(operation) Sonora\u{2019}s socket (\(String(cString: strerror(code))))."
        case .malformed: return "Sonora sent something this droplet cannot read."
        case .protocolMismatch(let version): return "Sonora speaks protocol \(version), not \(SonoraProtocol.version). Update Sonora or this droplet."
        case .unexpectedReply: return "Sonora answered with something else."
        }
    }
}

public final class SonoraSocketClient: SonoraTransporting, Sendable {
    public static let defaultTimeout: TimeInterval = 10
    /// A line longer than this is not a reply (the queue and the lyrics are
    /// capped upstream at a few hundred kilobytes).
    public static let defaultMaximumLineLength = 8 * 1024 * 1024

    private let pathOverride: String?
    let maximumLineLength: Int
    private let queue = DispatchQueue(label: "sonora.droplet.socket", qos: .userInitiated, attributes: .concurrent)

    /// - Parameters:
    ///   - socketPath: A socket of your own, for tests; `nil` finds Sonora's.
    ///   - maximumLineLength: The longest reply line accepted, newline excluded.
    public init(socketPath: String? = nil, maximumLineLength: Int = SonoraSocketClient.defaultMaximumLineLength) {
        self.pathOverride = socketPath
        self.maximumLineLength = maximumLineLength
    }

    /// Resolved on every connection, so a Sonora started after the droplet is found.
    public var socketPath: String? {
        pathOverride ?? Self.defaultSocketPath()
    }

    /// `$(getconf DARWIN_USER_TEMP_DIR)sonora.sock`, as Sonora's
    /// `single.rs` derives it (not `$TMPDIR`); a development build's
    /// `sonora-dev.sock` when only that one exists.
    public static func defaultSocketPath(fileManager: FileManager = .default) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return nil }
        let directory = String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let release = directory + "sonora.sock"
        let development = directory + "sonora-dev.sock"
        if !fileManager.fileExists(atPath: release), fileManager.fileExists(atPath: development) {
            return development
        }
        return release
    }

    // MARK: Exchange

    /// `timeout` bounds the whole exchange, connect to last byte. Cancelling
    /// the task wakes a blocked call and throws `CancellationError`.
    public func exchange(_ request: SonoraRequest, timeout: TimeInterval = SonoraSocketClient.defaultTimeout) async throws -> SonoraReply {
        try Task.checkCancellation()
        guard let path = socketPath else { throw SonoraClientError.notRunning }
        let line = try SonoraWireCodec.encode(request)
        let deadline = ContinuousClock.now + .seconds(max(0, timeout))
        let limit = maximumLineLength
        let connection = SonoraExchangeConnection()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try SonoraWireCodec.decodeReply(connection.run(path: path, line: line, deadline: deadline, maximumLineLength: limit))
                    })
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    // MARK: Watch

    public func watch(includePosition: Bool) -> AsyncThrowingStream<SonoraCurrent?, Error> {
        let path = socketPath
        let limit = maximumLineLength
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reader = SonoraWatchReader(continuation: continuation, maximumLineLength: limit)
            continuation.onTermination = { _ in reader.cancel() }
            reader.start(path: path, includePosition: includePosition)
        }
    }
}

// MARK: - One exchange

/// The descriptor of one exchange. The blocking queue owns it and closes it
/// exactly once; cancellation only shuts it down, under the same lock, so a
/// blocked `connect`, `write` or `read` returns and the number is never
/// reused while the other side still holds it.
final class SonoraExchangeConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var isCancelled = false

    func run(path: String, line: Data, deadline: ContinuousClock.Instant, maximumLineLength: Int) throws -> Data {
        let socket = try SonoraSocket(deadline: deadline)
        guard adopt(socket.fd) else {
            socket.close()
            throw CancellationError()
        }
        defer { release() }
        do {
            try checkNotCancelled()
            try socket.connect(to: path)
            try checkNotCancelled()
            try socket.write(line)
            try checkNotCancelled()
            return try socket.readLine(maximumLength: maximumLineLength)
        } catch {
            if lock.withLock({ isCancelled }) { throw CancellationError() }
            throw error
        }
    }

    private func checkNotCancelled() throws {
        if lock.withLock({ isCancelled }) { throw CancellationError() }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
        }
    }

    private func adopt(_ descriptor: Int32) -> Bool {
        lock.withLock {
            guard !isCancelled else { return false }
            fd = descriptor
            return true
        }
    }

    private func release() {
        lock.withLock {
            Darwin.close(fd)
            fd = -1
        }
    }
}

// MARK: - One connection

/// A blocking stream socket whose every call shares one deadline. Use it on
/// a queue of your own.
struct SonoraSocket {
    let fd: Int32
    let deadline: ContinuousClock.Instant

    init(deadline: ContinuousClock.Instant) throws {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SonoraClientError.io(operation: "open", code: errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        self.fd = fd
        self.deadline = deadline
    }

    func connect(to path: String) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw SonoraClientError.io(operation: "reach", code: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        try arm(SO_SNDTIMEO)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            switch errno {
            case ENOENT, ECONNREFUSED, ENOTDIR: throw SonoraClientError.notRunning
            case EAGAIN, ETIMEDOUT: throw SonoraClientError.timedOut
            case let code: throw SonoraClientError.io(operation: "connect to", code: code)
            }
        }
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                try arm(SO_SNDTIMEO)
                let result = Darwin.write(fd, base + sent, raw.count - sent)
                if result > 0 {
                    sent += result
                } else if result < 0, errno == EINTR {
                    continue
                } else if result < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    throw SonoraClientError.timedOut
                } else {
                    throw SonoraClientError.io(operation: "write to", code: errno)
                }
            }
        }
    }

    /// Reads up to the first newline, which it drops.
    func readLine(maximumLength: Int) throws -> Data {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            try arm(SO_RCVTIMEO)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let received = chunk[0..<count]
                let newline = received.firstIndex(of: 0x0A)
                line.append(contentsOf: received[received.startIndex..<(newline ?? received.endIndex)])
                guard line.count <= maximumLength else {
                    throw SonoraClientError.malformed("reply longer than \(maximumLength) bytes")
                }
                if newline != nil { return line }
            } else if count == 0 {
                throw SonoraClientError.closed
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                throw SonoraClientError.timedOut
            } else {
                throw SonoraClientError.io(operation: "read from", code: errno)
            }
        }
    }

    func close() {
        Darwin.close(fd)
    }

    /// Sets `option` to the time left before the deadline, so a peer that
    /// trickles bytes cannot stretch the exchange past it.
    private func arm(_ option: Int32) throws {
        let left = ContinuousClock.now.duration(to: deadline)
        guard left > .zero else { throw SonoraClientError.timedOut }
        let (seconds, attoseconds) = left.components
        // A zero timeval means no timeout at all: never round down to it.
        var interval = timeval(tv_sec: Int(seconds), tv_usec: Int32(max(1, attoseconds / 1_000_000_000_000)))
        setsockopt(fd, SOL_SOCKET, option, &interval, socklen_t(MemoryLayout<timeval>.size))
    }
}

// MARK: - Watch reader

/// A `watch` connection read without blocking: a dispatch read source on a
/// non-blocking socket, so no thread waits through a paused track. Every
/// stored property is touched only on `queue`, which is what makes the
/// unchecked `Sendable` true; cancelling closes the socket there.
final class SonoraWatchReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sonora.droplet.watch", qos: .utility)
    private let continuation: AsyncThrowingStream<SonoraCurrent?, Error>.Continuation
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var isCancelled = false
    private let maximumLineLength: Int

    init(continuation: AsyncThrowingStream<SonoraCurrent?, Error>.Continuation, maximumLineLength: Int) {
        self.continuation = continuation
        self.maximumLineLength = maximumLineLength
    }

    func start(path: String?, includePosition: Bool) {
        queue.async { [self] in
            guard !isCancelled else { return }
            do {
                guard let path else { throw SonoraClientError.notRunning }
                let socket = try SonoraSocket(deadline: .now + .seconds(5))
                do {
                    try socket.connect(to: path)
                    try socket.write(SonoraWireCodec.encode(.watch(position: includePosition)))
                } catch {
                    socket.close()
                    throw error
                }
                _ = fcntl(socket.fd, F_SETFL, fcntl(socket.fd, F_GETFL) | O_NONBLOCK)
                let source = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: queue)
                source.setEventHandler { [weak self] in self?.drain(socket.fd) }
                source.setCancelHandler { socket.close() }
                self.source = source
                source.resume()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            isCancelled = true
            source?.cancel()
            source = nil
        }
    }

    private func drain(_ fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                guard emitLines() else { return }
            } else if count == 0 {
                finish(SonoraClientError.closed)
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else {
                finish(SonoraClientError.io(operation: "read from", code: errno))
                return
            }
        }
    }

    /// Yields every whole line in the buffer; false once the stream ended.
    private func emitLines() -> Bool {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            guard line.count <= maximumLineLength else {
                finish(SonoraClientError.malformed("watch line too long"))
                return false
            }
            buffer.removeSubrange(buffer.startIndex...newline)
            do {
                switch try SonoraWireCodec.decodeReply(Data(line)) {
                case .value(.current(let current)):
                    continuation.yield(current)
                case .failed(let failure):
                    throw failure
                case .done, .value:
                    throw SonoraClientError.unexpectedReply
                }
            } catch {
                finish(error)
                return false
            }
        }
        guard buffer.count <= maximumLineLength else {
            finish(SonoraClientError.malformed("watch line too long"))
            return false
        }
        return true
    }

    private func finish(_ error: Error) {
        source?.cancel()
        source = nil
        continuation.finish(throwing: error)
    }
}
