//
//  SonoraBridge.swift
//  Sonora
//
//  The one owner of what the droplet knows about Sonora and of every
//  request it sends. A `watch` connection without positions follows the
//  current track, so nothing wakes up once a second; the queue is read again
//  when the track changes. Every change republishes Droppy's media state.
//

import AppKit
import Combine
import DroppyKit
import SonoraCore

@MainActor
final class SonoraBridge: ObservableObject {
    @Published private(set) var connection: SonoraConnectionState = .disconnected
    @Published private(set) var queue: SonoraQueueSnapshot?
    @Published private(set) var isLoadingQueue = false
    @Published private(set) var queueError: String?

    let mediaStateSubject = CurrentValueSubject<DropletMediaPlayerState, Never>(.empty)

    private let transport: any SonoraTransporting
    private let retryDelay: Duration
    private var host: DropletHost?
    private var watchTask: Task<Void, Never>?
    private var queueRefreshTask: Task<Void, Never>?
    /// The last queue edit or skip; the next one waits for it, so a move and
    /// the skip after it never interleave with another.
    private var queueEditTask: Task<Void, Never>?
    private var commandTasks: [UUID: Task<Void, Never>] = [:]
    /// Moves only on `start` and `stop`: work begun in an earlier activation
    /// never writes into this one.
    private var activationGeneration: UInt64 = 0
    /// Moves on every watch restart, so an old watch never applies an emit.
    private var watchGeneration: UInt64 = 0
    /// Moves on every queue read, so an older reply never lands on a newer one.
    private var queueRefreshGeneration: UInt64 = 0

    init(transport: any SonoraTransporting = SonoraSocketClient(), retryDelay: Duration = .seconds(3)) {
        self.transport = transport
        self.retryDelay = retryDelay
    }

    var preferences: SonoraPreferences { SonoraPreferences(service: host?.preferences) }

    /// Every socket waits on the user's `network-client` grant.
    private var canReachSonora: Bool { host?.isGranted(.networkClient) == true }
    private var canReadMedia: Bool {
        canReachSonora && (host?.isGranted(.mediaRead) == true || host?.isGranted(.mediaTransport) == true)
    }
    private var canControlMedia: Bool { canReachSonora && host?.isGranted(.mediaTransport) == true }

    /// Whether work that already started may still talk to Sonora or write
    /// what it heard.
    private var isLive: Bool { !Task.isCancelled && canReachSonora }

    // MARK: Lifecycle

    func start(host: DropletHost) {
        activationGeneration &+= 1
        watchGeneration &+= 1
        self.host = host
        guard canReachSonora else {
            connection = .networkNotGranted
            publishMediaState()
            return
        }
        restartWatch()
    }

    /// Stops every task `start` and the media callbacks began, and forgets
    /// the state.
    func stop() {
        activationGeneration &+= 1
        watchGeneration &+= 1
        queueRefreshGeneration &+= 1
        watchTask?.cancel()
        watchTask = nil
        queueRefreshTask?.cancel()
        queueRefreshTask = nil
        queueEditTask?.cancel()
        queueEditTask = nil
        commandTasks.values.forEach { $0.cancel() }
        commandTasks.removeAll()
        host = nil
        connection = .disconnected
        queue = nil
        isLoadingQueue = false
        queueError = nil
        mediaStateSubject.send(.empty)
    }

    func preferencesDidChange() {
        objectWillChange.send()
        publishMediaState()
    }

    // MARK: Droppy's media session

    func mediaSessionDidActivate() {
        guard canReachSonora else { return }
        if connection.isConnected {
            perform { await $0.reconcile() }
            refreshQueue()
        } else {
            restartWatch()
        }
    }

    func trackDidChange() {
        if connection.isConnected {
            refreshQueue()
        } else if canReachSonora {
            restartWatch()
        }
    }

    // MARK: Watch

    private func restartWatch() {
        watchTask?.cancel()
        watchGeneration &+= 1
        let generation = watchGeneration
        watchTask = Task { [weak self, transport, retryDelay] in
            while self?.isWatching(generation) == true {
                do {
                    for try await current in transport.watch(includePosition: false) {
                        guard let self, self.isWatching(generation) else { return }
                        self.apply(current)
                    }
                    guard let self, self.isWatching(generation) else { return }
                    self.lost(SonoraClientError.closed)
                } catch {
                    guard let self, self.isWatching(generation) else { return }
                    self.lost(error)
                }
                try? await Task.sleep(for: retryDelay)
            }
        }
    }

    private func isWatching(_ generation: UInt64) -> Bool {
        !Task.isCancelled && watchGeneration == generation && canReachSonora
    }

    private func apply(_ current: SonoraCurrent?) {
        let previous = connection
        let next = SonoraConnectionState(watched: current)
        if connection != next { connection = next }
        if !previous.isConnected || current?.contextKey != previous.current?.contextKey {
            refreshQueue()
        }
        publishMediaState()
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
        queueRefreshTask?.cancel()
        queueRefreshGeneration &+= 1
        queue = nil
        isLoadingQueue = false
        queueError = nil
        publishMediaState()
    }

    // MARK: Favorite, shuffle, repeat

    func toggleFavorite() {
        setFavorite(!(connection.current?.liked ?? mediaStateSubject.value.isFavorite))
    }

    func setFavorite(_ isFavorite: Bool) {
        guard canControlMedia, let target = connection.current else { return }
        optimistically { $0.liked = isFavorite }
        perform { bridge in
            switch await bridge.request(.like(isFavorite ? .on : .off)) {
            case .value(.liked(let actual)):
                bridge.optimistically { if Self.isSameTrack($0, target) { $0.liked = actual } }
            case .some:
                break
            case nil:
                await bridge.reconcile()
            }
        }
    }

    func toggleShuffle() {
        setShuffle(!(connection.current?.shuffle ?? mediaStateSubject.value.isShuffleEnabled))
    }

    func setShuffle(_ isEnabled: Bool) {
        guard canControlMedia else { return }
        optimistically { $0.shuffle = isEnabled }
        sendReconciling(.playback(.shuffle(isEnabled ? .on : .off)))
    }

    /// `off`, `all`, `one`, then `off` again.
    func cycleRepeatMode() {
        let mode = connection.current?.repeatMode ?? SonoraMediaMapping.mapRepeatMode(mediaStateSubject.value.repeatMode)
        setRepeatMode(SonoraMediaMapping.mapRepeatMode(mode.next))
    }

    func setRepeatMode(_ mode: DropletMediaRepeatMode) {
        guard canControlMedia else { return }
        let sonoraMode = SonoraMediaMapping.mapRepeatMode(mode)
        optimistically { $0.repeatMode = sonoraMode }
        sendReconciling(.playback(.repeatMode(sonoraMode)))
    }

    /// Provider plus track identity, so a reply for the previous track never
    /// lands on the next one.
    private static func isSameTrack(_ lhs: SonoraCurrent, _ rhs: SonoraCurrent) -> Bool {
        guard lhs.provider == rhs.provider else { return false }
        if let id = rhs.track.id { return lhs.track.id == id }
        return lhs.track.id == nil && lhs.track.title == rhs.track.title && lhs.track.artists == rhs.track.artists
    }

    // MARK: Queue

    func refreshQueue() {
        guard canReadMedia else { return }
        queueRefreshTask?.cancel()
        queueRefreshTask = Task { [weak self] in await self?.loadQueue() }
    }

    private func loadQueue() async {
        guard canReadMedia else { return }
        queueRefreshGeneration &+= 1
        let generation = queueRefreshGeneration
        isLoadingQueue = true
        queueError = nil
        publishMediaState()
        let result = await exchange(.queue(.snapshot), timeout: 10)
        guard !Task.isCancelled, queueRefreshGeneration == generation, let result else { return }
        switch result {
        case .success(.value(.queue(let snapshot))):
            queue = snapshot
        case .success(.failed(let failure)):
            queueError = failure.errorDescription
        case .success:
            queueError = SonoraClientError.unexpectedReply.errorDescription
        case .failure(let error):
            queueError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isLoadingQueue = false
        publishMediaState()
    }

    /// There is no jump in Sonora's protocol: move the row to the front
    /// (gap 0 plays next), then skip to it.
    func playQueueItem(id: String) {
        guard canControlMedia, isEditableQueueItem(id) else { return }
        editQueue { bridge in
            guard await bridge.request(.queue(.move(uid: id, gap: 0))) != nil else { return }
            _ = await bridge.request(.playback(.next))
        }
    }

    func promoteQueueItemToNext(id: String) {
        guard canControlMedia, isEditableQueueItem(id) else { return }
        editQueue { _ = await $0.request(.queue(.move(uid: id, gap: 0))) }
    }

    /// Only a row Sonora gave a `uid` can be moved; a read-only row's id is
    /// never sent.
    private func isEditableQueueItem(_ id: String) -> Bool {
        guard let queue else { return false }
        if queue.upcoming.contains(where: { $0.uid == id }) { return true }
        if !queue.isEditable {
            queueError = SonoraWireFailure.steeredReadOnly.errorDescription
            publishMediaState()
        }
        return false
    }

    /// Runs `edit` after every earlier edit has finished, then reads the
    /// queue back.
    private func editQueue(_ edit: @escaping @MainActor (SonoraBridge) async -> Void) {
        let previous = queueEditTask
        queueEditTask = perform { bridge in
            await previous?.value
            guard !Task.isCancelled else { return }
            await edit(bridge)
            await bridge.loadQueue()
        }
    }

    // MARK: Transport

    /// `false` hands the command back to Droppy, which sends it over MediaRemote.
    func performMediaTransport(_ command: DropletMediaTransportCommand) -> Bool {
        guard preferences.useDirectTransport, canControlMedia, connection.isConnected else { return false }
        switch command {
        case .togglePlayPause:
            optimistically { $0.state = $0.state == .playing ? .paused : .playing }
            sendReconciling(.playback(.toggle))
        case .play:
            optimistically { $0.state = .playing }
            sendReconciling(.playback(.play))
        case .pause:
            optimistically { $0.state = .paused }
            sendReconciling(.playback(.pause))
        case .nextTrack:
            editQueue { _ = await $0.request(.playback(.next)) }
        case .previousTrack:
            editQueue { _ = await $0.request(.playback(.previous)) }
        case .seek(let seconds):
            var target = seconds.isFinite ? max(0, seconds) : 0
            if let duration = connection.current?.track.duration, duration > 0 {
                target = min(target, Double(duration))
            }
            send(.playback(.seekTime(.to(UInt64(min(target, Double(UInt32.max)).rounded())))))
        @unknown default:
            return false
        }
        return true
    }

    // MARK: Lyrics

    /// Sonora's lyrics for `track`, or `nil` so Droppy looks them up itself.
    /// Sonora fetches lyrics after a track starts, so a `loading` answer is
    /// asked again until 3.5 seconds pass, inside Droppy's 5-second limit.
    func fetchLyrics(for track: DropletMediaTrack) async -> DropletMediaLyrics? {
        guard preferences.useSonoraLyrics, canReadMedia, !Task.isCancelled else { return nil }
        let generation = activationGeneration
        let deadline = ContinuousClock.now + .seconds(3.5)

        if connection.current.map({ SonoraMediaMapping.tracksMatch($0.track, track) }) != true {
            guard case .success(.value(.current(let current))) = await exchange(.playback(.currentTrack), timeout: 1.5),
                  isFetchingLyrics(generation),
                  let current, SonoraMediaMapping.tracksMatch(current.track, track)
            else { return nil }
        }

        while isFetchingLyrics(generation) {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return nil }
            guard case .success(.value(.lyrics(let snapshot))) = await exchange(.lyrics, timeout: min(2, remaining.timeInterval)),
                  isFetchingLyrics(generation)
            else { return nil }
            if snapshot.state == .loading {
                try? await Task.sleep(for: min(.milliseconds(450), ContinuousClock.now.duration(to: deadline)))
                continue
            }
            if let current = connection.current, !SonoraMediaMapping.tracksMatch(current.track, track) { return nil }
            return SonoraMediaMapping.mapLyrics(snapshot)
        }
        return nil
    }

    private func isFetchingLyrics(_ generation: UInt64) -> Bool {
        !Task.isCancelled && activationGeneration == generation && canReadMedia
    }

    // MARK: Opening Sonora

    /// Opens Sonora, or brings it forward when it runs.
    func launchSonora() {
        guard let host, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.nolight.sonora") else { return }
        host.workspace.open(app)
    }

    // MARK: Plumbing

    private func publishMediaState() {
        let next = SonoraMediaMapping.makeState(
            connection: connection,
            queue: queue,
            isLoadingQueue: isLoadingQueue,
            queueError: queueError,
            includeSuggested: preferences.includeSuggestedInQueue
        )
        if next != mediaStateSubject.value { mediaStateSubject.send(next) }
    }

    private func optimistically(_ change: (inout SonoraCurrent) -> Void) {
        guard var current = connection.current else { return }
        change(&current)
        connection = .loaded(current)
        publishMediaState()
    }

    private func send(_ request: SonoraRequest) {
        perform { _ = await $0.request(request) }
    }

    /// Sends a change Droppy already shows, and reads the track back if
    /// Sonora did not take it.
    private func sendReconciling(_ request: SonoraRequest) {
        perform { bridge in
            if await bridge.request(request) == nil { await bridge.reconcile() }
        }
    }

    /// Replaces an optimistic change that did not go through with what
    /// Sonora really has.
    private func reconcile() async {
        guard case .value(.current(let current)) = await request(.playback(.currentTrack)) else { return }
        apply(current)
    }

    /// Sonora's answer or the error that stopped it; `nil` once the work is
    /// no longer live.
    private func exchange(_ request: SonoraRequest, timeout: TimeInterval = 10) async -> Result<SonoraReply, Error>? {
        guard isLive else { return nil }
        do {
            let reply = try await transport.exchange(request, timeout: timeout)
            return isLive ? .success(reply) : nil
        } catch {
            return isLive ? .failure(error) : nil
        }
    }

    /// The reply when Sonora took the request, `nil` otherwise.
    private func request(_ request: SonoraRequest, timeout: TimeInterval = 10) async -> SonoraReply? {
        guard case .success(let reply) = await exchange(request, timeout: timeout) else { return nil }
        if case .failed = reply { return nil }
        return reply
    }

    /// Runs work a callback started; `stop()` cancels whatever still runs.
    @discardableResult
    private func perform(_ work: @escaping @MainActor (SonoraBridge) async -> Void) -> Task<Void, Never>? {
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
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
