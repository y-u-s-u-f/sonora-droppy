//
//  SonoraStore.swift
//  Sonora
//
//  Everything the surfaces show about Sonora, and every action they take.
//  One `watch` connection follows the current track. The queue and lyrics
//  are read again when the track or its source changes; providers,
//  playlists, mute and the session on connecting and when the provider
//  changes; never on a position tick.
//

import AppKit
import DroppyKit
import SonoraCore
import SwiftUI

/// What the droplet may announce on the notch after the user acts.
enum SonoraFeedback: Equatable {
    case liked(Bool)
    case shuffle(Bool)
    case repeatMode(SonoraRepeat)
    case muted(Bool)
    case queued(Placement)

    enum Placement: Equatable { case now, next, end }
}

@MainActor
final class SonoraStore: ObservableObject {
    @Published private(set) var connection: SonoraConnectionState = .disconnected
    @Published private(set) var queue: SonoraQueueSnapshot?
    @Published private(set) var lyrics: SonoraLyricsSnapshot?
    @Published private(set) var providers: [SonoraProvider] = []
    @Published private(set) var playlists: [SonoraPlaylistSummary] = []
    @Published private(set) var session: SonoraSessionInfo?
    @Published private(set) var muted = false
    @Published var searchQuery = ""
    @Published var searchKind: SonoraSearchKind?
    @Published private(set) var searchResults: [SonoraSearchHit] = []
    @Published private(set) var isSearching = false
    @Published var activeTab: SonoraExpandedTab = .queue
    @Published private(set) var coverImage: NSImage?
    @Published private(set) var statusMessage: String?

    /// Set by the droplet: an action the user took went through.
    var onFeedback: ((SonoraFeedback) -> Void)?

    private let transport: any SonoraTransporting
    private var host: DropletHost?
    private var watchTask: Task<Void, Never>?
    private var watchesPosition = false
    private var accountTask: Task<Void, Never>?
    private var trackTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var commandTasks: [UUID: Task<Void, Never>] = [:]
    private var serializedCancels: [UUID: () -> Void] = [:]
    /// The last queue edit; the next one waits for it, so a move and the skip
    /// after it never interleave with another edit.
    /// Increments only on `start` / `stop` so shelf watch restarts do not
    /// invalidate in-flight volume or queue operations.
    private var activationGeneration: UInt64 = 0
    private var watchGeneration: UInt64 = 0
    private var queueEditTask: Task<Void, Never>?
    private var volumeTask: Task<Void, Never>?
    private var pendingVolume: UInt8?
    private var visibleSurfaces = 0
    private var wantsPositionWhileHidden = false
    private var coverURL: URL?
    private var coverCache: [URL: NSImage] = [:]
    private var coverOrder: [URL] = []
    private var coverFailures: [URL: Int] = [:]
    private static let coverCacheLimit = 12
    private static let coverAttemptLimit = 3
    nonisolated private static let coverByteLimit = 8 * 1024 * 1024
    private static let retryDelay: Duration = .seconds(3)

    init(transport: any SonoraTransporting = SonoraSocketClient()) {
        self.transport = transport
    }

    var current: SonoraCurrent? { connection.current }

    // MARK: Lifecycle

    func start(host: DropletHost) {
        activationGeneration &+= 1
        watchGeneration &+= 1
        self.host = host
        guard canReachSonora else {
            connection = .networkNotGranted
            return
        }
        restartWatch()
    }

    /// Stops every task `start` and the actions began, and forgets the state.
    func stop() {
        activationGeneration &+= 1
        watchGeneration &+= 1
        watchTask?.cancel()
        watchTask = nil
        accountTask?.cancel()
        accountTask = nil
        trackTask?.cancel()
        trackTask = nil
        searchTask?.cancel()
        searchTask = nil
        coverTask?.cancel()
        coverTask = nil
        statusTask?.cancel()
        statusTask = nil
        commandTasks.values.forEach { $0.cancel() }
        commandTasks.removeAll()
        serializedCancels.values.forEach { $0() }
        serializedCancels.removeAll()
        queueEditTask = nil
        volumeTask = nil
        pendingVolume = nil
        host = nil
        visibleSurfaces = 0
        connection = .disconnected
        queue = nil
        lyrics = nil
        providers = []
        playlists = []
        session = nil
        searchResults = []
        isSearching = false
        coverImage = nil
        coverURL = nil
        coverCache.removeAll()
        coverOrder.removeAll()
        coverFailures.removeAll()
        statusMessage = nil
    }

    /// The live activity and the lock screen need the position while no
    /// surface is up; set from the droplet's preferences.
    func setWantsPositionWhileHidden(_ wants: Bool) {
        wantsPositionWhileHidden = wants
        restartWatchIfDemandChanged()
    }

    /// A surface that shows the playhead appeared or went away: the watch
    /// only asks for second-by-second positions while one is up.
    func surfaceVisibilityChanged(_ isVisible: Bool) {
        visibleSurfaces = max(0, visibleSurfaces + (isVisible ? 1 : -1))
        restartWatchIfDemandChanged()
        if isVisible, connection.isConnected { refreshQueue() }
    }

    private var demandsPosition: Bool { visibleSurfaces > 0 || wantsPositionWhileHidden }

    /// Every socket and cover download waits on the user's `network-client` grant.
    private var canReachSonora: Bool { host?.isGranted(.networkClient) == true }

    /// Whether work that already started may still talk to Sonora or write
    /// what it heard: false once its task is cancelled or the droplet stopped.
    private var isLive: Bool { !Task.isCancelled && canReachSonora }

    private func restartWatchIfDemandChanged() {
        guard canReachSonora, demandsPosition != watchesPosition else { return }
        restartWatch()
    }

    private func restartWatch() {
        watchTask?.cancel()
        watchGeneration &+= 1
        let generation = watchGeneration
        let includePosition = demandsPosition
        watchesPosition = includePosition
        watchTask = Task { [weak self, transport] in
            while !Task.isCancelled {
                guard self?.watchGeneration == generation, self?.canReachSonora == true else { return }
                do {
                    for try await current in transport.watch(includePosition: includePosition) {
                        guard !Task.isCancelled, let store = self, store.watchGeneration == generation, store.canReachSonora else { return }
                        store.apply(current)
                    }
                    guard !Task.isCancelled, let store = self, store.watchGeneration == generation, store.canReachSonora else { return }
                    store.lost(SonoraClientError.closed)
                } catch {
                    guard !Task.isCancelled, let store = self, store.watchGeneration == generation, store.canReachSonora else { return }
                    store.lost(error)
                }
                try? await Task.sleep(for: Self.retryDelay)
            }
        }
    }

    private func apply(_ current: SonoraCurrent?) {
        let wasConnected = connection.isConnected
        let previous = connection.current
        let next = SonoraConnectionState(watched: current)
        if connection != next { connection = next }
        if !wasConnected || current?.provider != previous?.provider {
            refreshAccount()
        }
        if !wasConnected || current?.contextKey != previous?.contextKey {
            refreshTrack()
        }
        loadCover(SonoraFormatting.upscaledCoverURL(current?.track.cover))
    }

    private func lost(_ error: Error) {
        let next: SonoraConnectionState
        switch error {
        case SonoraClientError.protocolMismatch(let version), SonoraWireFailure.version(let version):
            next = .protocolMismatch(version)
        default:
            next = .disconnected
        }
        guard connection != next else { return }
        connection = next
        accountTask?.cancel()
        trackTask?.cancel()
        queue = nil
        lyrics = nil
        session = nil
        loadCover(nil)
    }

    // MARK: Reads

    /// Providers, playlists, mute and the session, each published as it arrives.
    private func refreshAccount() {
        accountTask?.cancel()
        accountTask = Task { [weak self] in
            await self?.fetchAll([
                (.provider(.list), 5),
                (.playlists(.list), 30),
                (.playback(.mute(nil)), 5),
                (.session(.status), 5),
            ])
        }
    }

    /// The queue and the lyrics of the track playing now.
    private func refreshTrack() {
        trackTask?.cancel()
        trackTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.fetch(.queue(.snapshot), timeout: 5) }
                group.addTask { await self.refreshLyrics() }
            }
        }
    }

    private func fetchAll(_ requests: [(SonoraRequest, TimeInterval)]) async {
        await withTaskGroup(of: Void.self) { group in
            for (request, timeout) in requests {
                group.addTask { [weak self] in await self?.fetch(request, timeout: timeout) }
            }
        }
    }

    private func fetch(_ request: SonoraRequest, timeout: TimeInterval) async {
        guard case .value(let value) = await self.request(request, timeout: timeout, reportsFailure: false) else { return }
        publish(value)
    }

    private func publish(_ value: SonoraWireValue) {
        switch value {
        case .queue(let value): queue = value
        case .lyrics(let value): lyrics = value
        case .muted(let value): muted = value
        case .session(let value): session = value
        case .providers(let value): providers = value
        case .playlists(let value): playlists = value
        case .current, .volume, .shuffle, .repeatMode, .provider, .hits, .liked: break
        }
    }

    /// Sonora looks lyrics up after the track starts; ask again a few times
    /// while it reports `loading`.
    private func refreshLyrics() async {
        for attempt in 0..<6 {
            guard case .value(.lyrics(let value)) = await request(.lyrics, timeout: 5, reportsFailure: false) else { return }
            lyrics = value
            guard value.state == .loading, attempt < 5 else { return }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    func refreshQueue() {
        perform { await $0.reloadQueue() }
    }

    // MARK: Transport

    func toggle() {
        optimistically { $0.state = $0.state == .playing ? .paused : .playing }
        sendReconciling(.playback(.toggle))
    }

    func play() { send(.playback(.play)) }
    func pause() { send(.playback(.pause)) }
    func next() {
        editQueue { store in
            _ = await store.request(.playback(.next))
        }
    }
    func previous() {
        editQueue { store in
            _ = await store.request(.playback(.previous))
        }
    }

    func seek(to seconds: UInt64) {
        optimistically { $0.position = min(seconds, $0.track.duration) }
        sendReconciling(.playback(.seekTime(.to(seconds))))
    }

    func seek(by seconds: Int64) {
        send(.playback(.seekTime(.by(seconds))))
    }

    func toggleLike() {
        guard let current else { return }
        let target = current
        let liked = !current.liked
        optimistically { $0.liked = liked }
        perform { store in
            switch await store.request(.like(.toggle)) {
            case .value(.liked(let value)):
                store.optimistically { if Self.isSameTrack($0, target) { $0.liked = value } }
                store.onFeedback?(.liked(value))
            case .done:
                store.onFeedback?(.liked(liked))
            default:
                await store.reconcile()
            }
        }
    }

    /// Provider plus track identity, so switching providers to a track with a
    /// colliding id never applies the previous provider's like reply.
    private static func isSameTrack(_ lhs: SonoraCurrent, _ rhs: SonoraCurrent) -> Bool {
        guard lhs.provider == rhs.provider else { return false }
        if let id = rhs.track.id { return lhs.track.id == id }
        return lhs.track.id == nil && lhs.track.title == rhs.track.title && lhs.track.artists == rhs.track.artists
    }

    func toggleShuffle() {
        guard let current else { return }
        let shuffle = !current.shuffle
        optimistically { $0.shuffle = shuffle }
        perform { store in
            if await store.request(.playback(.shuffle(.toggle))) != nil {
                store.onFeedback?(.shuffle(shuffle))
            } else {
                await store.reconcile()
            }
        }
    }

    func cycleRepeat() {
        guard let current else { return }
        let mode = current.repeatMode.next
        optimistically { $0.repeatMode = mode }
        perform { store in
            if await store.request(.playback(.repeatMode(mode))) != nil {
                store.onFeedback?(.repeatMode(mode))
            } else {
                await store.reconcile()
            }
        }
    }

    /// A slider sends a value per pixel: one request is in flight at a time
    /// and the next carries only the latest level, so an older level can
    /// never land after a newer one.
    func setVolume(_ level: UInt8) {
        let level = min(level, 100)
        optimistically { $0.volume = level }
        pendingVolume = level
        guard volumeTask == nil else { return }
        let generation = activationGeneration
        volumeTask = perform { store in
            while !Task.isCancelled, store.activationGeneration == generation, let level = store.pendingVolume {
                store.pendingVolume = nil
                guard await store.request(.playback(.volume(.to(level)))) != nil else {
                    guard !Task.isCancelled, store.activationGeneration == generation else { break }
                    if store.pendingVolume == nil {
                        await store.reconcile()
                        if store.pendingVolume == nil { break }
                    }
                    continue
                }
            }
            if !Task.isCancelled, store.activationGeneration == generation { store.volumeTask = nil }
        }
    }

    func toggleMute() {
        let next = !muted
        muted = next
        perform { store in
            switch await store.request(.playback(.mute(.toggle))) {
            case .value(.muted(let value)):
                store.muted = value
                store.onFeedback?(.muted(value))
            case .done:
                store.onFeedback?(.muted(next))
            default:
                if store.isLive { store.muted = !next }
            }
        }
    }

    // MARK: Queue

    /// There is no jump in Sonora's protocol: move the row to the front
    /// (gap 0 plays next), then skip to it.
    func jumpToUpcoming(uid: String) {
        editQueue { store in
            guard await store.request(.queue(.move(uid: uid, gap: 0))) != nil else { return }
            guard await store.request(.playback(.next)) != nil else { return }
        }
    }

    func playNextUpcoming(uid: String) {
        editQueue { store in
            _ = await store.request(.queue(.move(uid: uid, gap: 0)))
        }
    }

    func removeUpcoming(uid: String) {
        queue?.upcoming.removeAll { $0.uid == uid }
        editQueue { store in
            _ = await store.request(.queue(.remove(uid: uid)))
        }
    }

    func clearUpcoming() {
        editQueue { store in
            _ = await store.request(.queue(.clearUpcoming))
        }
    }

    /// Runs `edit` after every earlier queue edit has finished, then reads
    /// the queue back.
    private func editQueue(_ edit: @escaping @MainActor (SonoraStore) async -> Void) {
        let previous = queueEditTask
        queueEditTask = perform { store in
            await previous?.value
            await edit(store)
            await store.reloadQueue()
        }
    }

    /// Serializes an external queue or track-skip operation (such as an MCP
    /// tool call) behind any in-flight widget queue edit so a two-step jump
    /// cannot be interleaved.
    func serializedQueueOperation<Value: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let previous = queueEditTask
        let generation = activationGeneration
        let id = UUID()
        let task = Task<Value, Error> { @MainActor [weak self] in
            defer { self?.serializedCancels.removeValue(forKey: id) }
            await previous?.value
            try Task.checkCancellation()
            guard let self, self.activationGeneration == generation else { throw CancellationError() }
            return try await operation()
        }
        serializedCancels[id] = { task.cancel() }
        let handle = Task<Void, Never> { @MainActor in
            _ = try? await task.value
        }
        queueEditTask = handle
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func reloadQueue() async {
        await fetch(.queue(.snapshot), timeout: 10)
    }

    // MARK: Search

    func search() {
        let text = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        guard !text.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        let query = SonoraSearchQuery(text: text, kind: searchKind, limit: 20)
        searchTask = Task { [weak self] in
            guard let self else { return }
            let reply = await self.request(.search(query), timeout: 30)
            guard !Task.isCancelled else { return }
            self.isSearching = false
            if case .value(.hits(let hits)) = reply { self.searchResults = hits }
        }
    }

    func setSearchKind(_ kind: SonoraSearchKind?) {
        guard searchKind != kind else { return }
        searchKind = kind
        if !searchQuery.isEmpty { search() }
    }

    func playLinkNow(_ hit: SonoraSearchHit) { enqueue(hit, .now) }
    func playLinkNext(_ hit: SonoraSearchHit) { enqueue(hit, .next) }
    func addLinkToQueue(_ hit: SonoraSearchHit) { enqueue(hit, .end) }

    private func enqueue(_ hit: SonoraSearchHit, _ placement: SonoraFeedback.Placement) {
        let items = [SonoraItem.link(hit.link)]
        let command: SonoraQueueCommand
        switch placement {
        case .now: command = .play(items)
        case .next: command = .playNext(items)
        case .end: command = .add(items)
        }
        editQueue { store in
            guard await store.request(.queue(command), timeout: 30) != nil else { return }
            store.onFeedback?(.queued(placement))
        }
    }

    // MARK: Library, provider, session

    var ownedPlaylists: [SonoraPlaylistSummary] { playlists.filter(\.owned) }

    func addCurrentTrackToPlaylist(id: String) {
        guard let track = current?.track.id else {
            report(SonoraWireFailure.missingTrackId)
            return
        }
        perform { store in
            if await store.request(.playlists(.addTracks(id: id, tracks: [track])), timeout: 30) != nil {
                let name = store.playlists.first { $0.id == id }?.name ?? "the playlist"
                store.showStatus("Added to \(name).")
            }
        }
    }

    func switchProvider(slug: String) {
        perform { store in
            guard await store.request(.provider(.current(slug)), timeout: 60) != nil else { return }
            store.refreshAccount()
        }
    }

    func startSession() { sessionCommand(.start) }
    func joinSession(code: String) { sessionCommand(.join(code.trimmingCharacters(in: .whitespacesAndNewlines))) }
    func leaveSession() { sessionCommand(.leave) }

    private func sessionCommand(_ command: SonoraSessionCommand) {
        perform { store in
            guard await store.request(.session(command), timeout: 30) != nil else { return }
            await store.fetch(.session(.status), timeout: 10)
        }
    }

    func copySessionCode() {
        guard let code = session?.code, host?.workspace.copyToPasteboard(code) == true else { return }
        showStatus("Copied the session code.")
    }

    /// Opens Sonora, or brings it forward when it runs.
    func launchSonora() {
        guard let host else { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.nolight.sonora"), host.workspace.open(app) {
            return
        }
        showStatus("Sonora is not installed.")
    }

    // MARK: Plumbing

    private func send(_ request: SonoraRequest) {
        perform { store in _ = await store.request(request) }
    }

    /// Sends a request whose change the surfaces already show, and reads the
    /// track back if Sonora did not take it.
    private func sendReconciling(_ request: SonoraRequest) {
        perform { store in
            if await store.request(request) == nil { await store.reconcile() }
        }
    }

    /// Replaces an optimistic change that did not go through with what
    /// Sonora really has.
    private func reconcile() async {
        guard case .value(.current(let current)) = await request(.playback(.currentTrack), reportsFailure: false) else { return }
        apply(current)
    }

    /// The reply, or `nil` after a refusal, a failed exchange or once the
    /// work is no longer live; a failure is reported unless told not to.
    @discardableResult
    private func request(_ request: SonoraRequest, timeout: TimeInterval = 10, reportsFailure: Bool = true) async -> SonoraReply? {
        guard isLive else { return nil }
        do {
            let reply = try await transport.exchange(request, timeout: timeout)
            guard isLive else { return nil }
            if case .failed(let failure) = reply {
                if reportsFailure { report(failure) }
                return nil
            }
            return reply
        } catch {
            if reportsFailure { report(error) }
            return nil
        }
    }

    /// Runs an action the user took; `stop()` cancels whatever is still running.
    @discardableResult
    private func perform(_ work: @escaping @MainActor (SonoraStore) async -> Void) -> Task<Void, Never>? {
        guard canReachSonora else { return nil }
        let id = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.commandTasks[id] = nil
        }
        commandTasks[id] = task
        return task
    }

    private func optimistically(_ change: (inout SonoraCurrent) -> Void) {
        guard var current = connection.current else { return }
        change(&current)
        connection = .loaded(current)
    }

    private func report(_ error: Error) {
        guard !Task.isCancelled else { return }
        showStatus((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    /// A line the surfaces show for a few seconds.
    func showStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    // MARK: Cover

    private func loadCover(_ url: URL?) {
        guard url != coverURL else { return }
        coverURL = url
        coverTask?.cancel()
        guard let url else {
            coverImage = nil
            return
        }
        if let cached = coverCache[url] {
            coverImage = cached
            return
        }
        coverImage = nil
        guard canReachSonora, coverFailures[url, default: 0] < Self.coverAttemptLimit else { return }
        coverTask = Task { [weak self] in
            let data = await Self.downloadCover(url)
            guard !Task.isCancelled, let self, self.coverURL == url else { return }
            guard let data, let image = NSImage(data: data), image.isValid else {
                self.coverFailures[url, default: 0] += 1
                // Forget the URL so the next emit of this track tries again.
                self.coverURL = nil
                return
            }
            self.coverFailures[url] = nil
            self.remember(image, for: url)
            self.coverImage = image
        }
    }

    /// The body of a 2xx reply, or `nil` past `coverByteLimit`.
    nonisolated private static func downloadCover(_ url: URL) async -> Data? {
        guard let (bytes, response) = try? await URLSession.shared.bytes(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard response.expectedContentLength <= coverByteLimit else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= coverByteLimit else { return nil }
            }
        } catch {
            return nil
        }
        return data
    }

    private func remember(_ image: NSImage, for url: URL) {
        coverCache[url] = image
        coverOrder.removeAll { $0 == url }
        coverOrder.append(url)
        while coverOrder.count > Self.coverCacheLimit {
            coverCache[coverOrder.removeFirst()] = nil
        }
    }
}

// MARK: - What the surfaces read

extension SonoraStore {
    var activeLyricIndex: Int? {
        guard let lyrics, lyrics.synced, let current else { return nil }
        return SonoraFormatting.activeLyricIndex(in: lyrics.lines, positionSeconds: current.position)
    }

    /// The synced line playing now, for the widget's lyric line.
    var activeLyricLine: SonoraLyricsLine? {
        activeLyricIndex.flatMap { lyrics?.lines[$0] }
    }

    var artistLine: String {
        current.map { SonoraFormatting.cleanArtistLine($0.track.artists) } ?? ""
    }

    var progress: Double? {
        current.flatMap { SonoraFormatting.progress(position: $0.position, duration: $0.track.duration) }
    }

    var storedProviders: [SonoraProvider] { providers.filter(\.stored) }

    /// What the empty widget says.
    var emptyTitle: String {
        switch connection {
        case .disconnected: return "Sonora is not running"
        case .protocolMismatch: return "Update Sonora"
        case .networkNotGranted: return "Sonora needs network access"
        case .idle, .loaded: return "Nothing is playing"
        }
    }

    var emptyMessage: String {
        switch connection {
        case .disconnected: return "Open Sonora to control it from here."
        case .protocolMismatch(let version): return "Sonora speaks protocol \(version); this droplet speaks \(SonoraProtocol.version)."
        case .networkNotGranted: return "Allow network access in this droplet\u{2019}s settings to reach Sonora\u{2019}s socket."
        case .idle, .loaded: return "Pick something in Sonora, or search here."
        }
    }
}
