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
    @Published private(set) var queueError: SonoraQueueError?

    private struct ControlRevisions {
        var favorite: UInt64 = 0
        var shuffle: UInt64 = 0
        var repeatMode: UInt64 = 0
        var playback: UInt64 = 0

        mutating func advanceAll() {
            favorite &+= 1
            shuffle &+= 1
            repeatMode &+= 1
            playback &+= 1
        }
    }

    let mediaStateSubject = CurrentValueSubject<DropletMediaPlayerState, Never>(.empty)

    private let transport: any SonoraTransporting
    private let retryDelay: Duration
    private var host: DropletHost?
    private var watchTask: Task<Void, Never>?
    private var queueRefreshTask: Task<Void, Never>?
    /// The last queue edit or skip; the next one waits for it, so a move and
    /// the skip after it never interleave with another. Queue reads run outside
    /// this chain so a slow snapshot never delays the next transport command.
    private var queueEditTask: Task<Void, Never>?
    /// Serializes control writes (like, shuffle, repeat, play/pause) so rapid
    /// clicks reach Sonora in order and an older reply never overwrites a newer one.
    private var controlEditTask: Task<Void, Never>?
    private var commandTasks: [UUID: Task<Void, Never>] = [:]
    /// Moves only on `start` and `stop`: work begun in an earlier activation
    /// never writes into this one.
    private var activationGeneration: UInt64 = 0
    /// Moves on every watch restart, so an old watch never applies an emit.
    private var watchGeneration: UInt64 = 0
    /// Moves on every watch event or disconnect, so a delayed `currentTrack`
    /// reconciliation never overwrites newer watch state.
    private var watchEventRevision: UInt64 = 0
    /// Moves on every queue read, so an older reply never lands on a newer one.
    private var queueRefreshGeneration: UInt64 = 0
    /// Moves on every track, session, idle, or lifecycle boundary so in-flight
    /// lyrics requests never return obsolete lines.
    private var lyricsEpoch: UInt64 = 0
    private var controlRevisions = ControlRevisions()

    init(transport: any SonoraTransporting = SonoraSocketClient(), retryDelay: Duration = .seconds(3)) {
        self.transport = transport
        self.retryDelay = retryDelay
    }

    var preferences: SonoraPreferences { SonoraPreferences(service: host?.preferences) }

    /// Every socket waits on `network-client`; reading and publishing media
    /// state also requires `media-read` or `media-transport`.
    private var canReachSonora: Bool { host?.isGranted(.networkClient) == true }
    private var hasMediaGrant: Bool {
        host?.isGranted(.mediaRead) == true || host?.isGranted(.mediaTransport) == true
    }
    private var canReadMedia: Bool { canReachSonora && hasMediaGrant }
    private var canControlMedia: Bool { canReachSonora && host?.isGranted(.mediaTransport) == true }

    /// Whether work that already started may still talk to Sonora or write
    /// what it heard.
    private var isLive: Bool { !Task.isCancelled && canReadMedia }

    // MARK: Lifecycle

    func start(host: DropletHost) {
        activationGeneration &+= 1
        watchGeneration &+= 1
        watchEventRevision &+= 1
        lyricsEpoch &+= 1
        controlRevisions.advanceAll()
        self.host = host
        guard hasMediaGrant else {
            connection = .mediaAccessNotGranted
            publishMediaState()
            return
        }
        guard canReachSonora else {
            connection = .networkNotGranted
            publishMediaState()
            return
        }
        publishMediaState()
        restartWatch()
    }

    /// Stops every task `start` and the media callbacks began, and forgets
    /// the state.
    func stop() {
        activationGeneration &+= 1
        watchGeneration &+= 1
        watchEventRevision &+= 1
        queueRefreshGeneration &+= 1
        lyricsEpoch &+= 1
        controlRevisions.advanceAll()
        watchTask?.cancel()
        watchTask = nil
        queueRefreshTask?.cancel()
        queueRefreshTask = nil
        queueEditTask?.cancel()
        queueEditTask = nil
        controlEditTask?.cancel()
        controlEditTask = nil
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
        lyricsEpoch &+= 1
        guard canReadMedia else { return }
        if connection.isConnected {
            let expectedWatch = watchEventRevision
            let expectedActivation = activationGeneration
            let expectedRevisions = controlRevisions
            perform {
                await $0.reconcile(
                    expectedWatchRevision: expectedWatch,
                    expectedActivation: expectedActivation,
                    expectedRevisions: expectedRevisions
                )
            }
            refreshQueue()
        } else {
            restartWatch()
        }
    }

    func trackDidChange() {
        lyricsEpoch &+= 1
        guard canReadMedia else { return }
        if connection.isConnected {
            refreshQueue()
        } else {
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
                        self.apply(current, fromWatch: true)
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
        !Task.isCancelled && watchGeneration == generation && canReadMedia
    }

    private func apply(_ current: SonoraCurrent?, fromWatch: Bool) {
        if fromWatch { watchEventRevision &+= 1 }
        let previous = connection
        let next = SonoraConnectionState(watched: current)
        if current == nil || current?.contextKey != previous.current?.contextKey {
            lyricsEpoch &+= 1
        }
        if connection != next { connection = next }
        if !previous.isConnected || current?.contextKey != previous.current?.contextKey {
            refreshQueue()
        }
        publishMediaState()
    }

    private func lost(_ error: Error) {
        watchEventRevision &+= 1
        lyricsEpoch &+= 1
        let next: SonoraConnectionState
        switch error {
        case SonoraClientError.protocolMismatch(let version), SonoraWireFailure.version(let version):
            next = .protocolMismatch(version)
        default:
            next = .disconnected
        }
        if connection != next {
            connection = next
            queueRefreshTask?.cancel()
            queueRefreshGeneration &+= 1
            queue = nil
            isLoadingQueue = false
            queueError = nil
        }
        publishMediaState()
    }

    // MARK: Favorite, shuffle, repeat

    func toggleFavorite() {
        setFavorite(!(connection.current?.liked ?? mediaStateSubject.value.isFavorite))
    }

    func setFavorite(_ isFavorite: Bool) {
        guard canControlMedia, let target = connection.current else { return }
        controlRevisions.favorite &+= 1
        let revisions = controlRevisions
        let watchRev = watchEventRevision
        let activation = activationGeneration
        optimistically { $0.liked = isFavorite }
        editControl { bridge in
            guard bridge.activationGeneration == activation,
                  let live = bridge.connection.current,
                  Self.isSameTrack(live, target)
            else { return }
            let reply = await bridge.request(.like(isFavorite ? .on : .off))
            guard !Task.isCancelled,
                  bridge.activationGeneration == activation,
                  bridge.controlRevisions.favorite == revisions.favorite,
                  bridge.watchEventRevision == watchRev
            else { return }
            switch reply {
            case .value(.liked(let actual)):
                bridge.optimistically { if Self.isSameTrack($0, target) { $0.liked = actual } }
            case .some:
                break
            case nil:
                await bridge.reconcile(
                    expectedWatchRevision: watchRev,
                    expectedActivation: activation,
                    expectedRevisions: revisions
                )
            }
        }
    }

    func toggleShuffle() {
        setShuffle(!(connection.current?.shuffle ?? mediaStateSubject.value.isShuffleEnabled))
    }

    func setShuffle(_ isEnabled: Bool) {
        guard canControlMedia else { return }
        controlRevisions.shuffle &+= 1
        let revisions = controlRevisions
        let watchRev = watchEventRevision
        let activation = activationGeneration
        optimistically { $0.shuffle = isEnabled }
        editControl { bridge in
            let reply = await bridge.request(.playback(.shuffle(isEnabled ? .on : .off)))
            guard reply == nil,
                  !Task.isCancelled,
                  bridge.activationGeneration == activation,
                  bridge.controlRevisions.shuffle == revisions.shuffle,
                  bridge.watchEventRevision == watchRev
            else { return }
            await bridge.reconcile(
                expectedWatchRevision: watchRev,
                expectedActivation: activation,
                expectedRevisions: revisions
            )
        }
    }

    /// `off`, `all`, `one`, then `off` again.
    func cycleRepeatMode() {
        let mode = connection.current?.repeatMode ?? SonoraMediaMapping.mapRepeatMode(mediaStateSubject.value.repeatMode)
        setRepeatMode(SonoraMediaMapping.mapRepeatMode(mode.next))
    }

    func setRepeatMode(_ mode: DropletMediaRepeatMode) {
        guard canControlMedia else { return }
        controlRevisions.repeatMode &+= 1
        let revisions = controlRevisions
        let watchRev = watchEventRevision
        let activation = activationGeneration
        let sonoraMode = SonoraMediaMapping.mapRepeatMode(mode)
        optimistically { $0.repeatMode = sonoraMode }
        editControl { bridge in
            let reply = await bridge.request(.playback(.repeatMode(sonoraMode)))
            guard reply == nil,
                  !Task.isCancelled,
                  bridge.activationGeneration == activation,
                  bridge.controlRevisions.repeatMode == revisions.repeatMode,
                  bridge.watchEventRevision == watchRev
            else { return }
            await bridge.reconcile(
                expectedWatchRevision: watchRev,
                expectedActivation: activation,
                expectedRevisions: revisions
            )
        }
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
        guard !Task.isCancelled, queueRefreshGeneration == generation else { return }
        guard let result else {
            isLoadingQueue = false
            publishMediaState()
            return
        }
        switch result {
        case .success(.value(.queue(let snapshot))):
            queue = snapshot
        case .success(.failed(let failure)):
            queueError = SonoraQueueError(failure: failure)
        case .success:
            queueError = .unexpectedReply
        case .failure(let error):
            queueError = SonoraQueueError(error: error)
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
            queueError = .steeredReadOnly
            publishMediaState()
        }
        return false
    }

    /// Runs `edit` after every earlier edit has finished, then schedules a
    /// queue refresh outside the mutation chain so a slow snapshot never
    /// delays the next skip or reorder.
    private func editQueue(_ edit: @escaping @MainActor (SonoraBridge) async -> Void) {
        let previous = queueEditTask
        let generation = activationGeneration
        queueEditTask = perform { bridge in
            await previous?.value
            guard !Task.isCancelled, bridge.activationGeneration == generation, bridge.canControlMedia else { return }
            await edit(bridge)
            guard !Task.isCancelled, bridge.activationGeneration == generation else { return }
            bridge.refreshQueue()
        }
    }

    private func editControl(_ work: @escaping @MainActor (SonoraBridge) async -> Void) {
        let previous = controlEditTask
        let generation = activationGeneration
        controlEditTask = perform { bridge in
            await previous?.value
            guard !Task.isCancelled, bridge.activationGeneration == generation, bridge.canControlMedia else { return }
            await work(bridge)
        }
    }

    // MARK: Transport

    /// `false` hands the command back to Droppy, which sends it over MediaRemote.
    func performMediaTransport(_ command: DropletMediaTransportCommand) -> Bool {
        guard preferences.useDirectTransport, canControlMedia, connection.isConnected else { return false }
        switch command {
        case .togglePlayPause:
            sendPlaybackState(.toggle) { $0.state = $0.state == .playing ? .paused : .playing }
        case .play:
            sendPlaybackState(.play) { $0.state = .playing }
        case .pause:
            sendPlaybackState(.pause) { $0.state = .paused }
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

    private func sendPlaybackState(_ command: SonoraPlaybackCommand, optimistic: (inout SonoraCurrent) -> Void) {
        controlRevisions.playback &+= 1
        let revisions = controlRevisions
        let watchRev = watchEventRevision
        let activation = activationGeneration
        optimistically(optimistic)
        editControl { bridge in
            let reply = await bridge.request(.playback(command))
            guard reply == nil,
                  !Task.isCancelled,
                  bridge.activationGeneration == activation,
                  bridge.controlRevisions.playback == revisions.playback,
                  bridge.watchEventRevision == watchRev
            else { return }
            await bridge.reconcile(
                expectedWatchRevision: watchRev,
                expectedActivation: activation,
                expectedRevisions: revisions
            )
        }
    }

    // MARK: Lyrics

    /// Sonora's lyrics for `track`, or `nil` so Droppy looks them up itself.
    /// Sonora fetches lyrics after a track starts, so a `loading` answer is
    /// asked again until 3.5 seconds pass, inside Droppy's 5-second limit.
    func fetchLyrics(for track: DropletMediaTrack) async -> DropletMediaLyrics? {
        guard preferences.useSonoraLyrics, canReadMedia, !Task.isCancelled else { return nil }
        let generation = activationGeneration
        let epoch = lyricsEpoch
        let deadline = ContinuousClock.now + .seconds(3.5)
        var verifiedViaProbe = false

        if connection.current.map({ SonoraMediaMapping.tracksMatch($0.track, track) }) != true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return nil }
            guard case .success(.value(.current(let current))) = await exchange(.playback(.currentTrack), timeout: min(1.5, remaining.timeInterval)),
                  isFetchingLyrics(generation, epoch: epoch),
                  let current, SonoraMediaMapping.tracksMatch(current.track, track)
            else { return nil }
            verifiedViaProbe = true
        }

        while isFetchingLyrics(generation, epoch: epoch) {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return nil }
            guard case .success(.value(.lyrics(let snapshot))) = await exchange(.lyrics, timeout: min(2, remaining.timeInterval)),
                  isFetchingLyrics(generation, epoch: epoch)
            else { return nil }
            if snapshot.state == .loading {
                let wait = min(.milliseconds(450), ContinuousClock.now.duration(to: deadline))
                guard wait > .zero else { return nil }
                try? await Task.sleep(for: wait)
                continue
            }
            if case .loaded(let current) = connection {
                guard SonoraMediaMapping.tracksMatch(current.track, track) else { return nil }
            } else if !verifiedViaProbe {
                return nil
            }
            return SonoraMediaMapping.mapLyrics(snapshot)
        }
        return nil
    }

    private func isFetchingLyrics(_ generation: UInt64, epoch: UInt64) -> Bool {
        !Task.isCancelled && activationGeneration == generation && lyricsEpoch == epoch && canReadMedia
    }

    // MARK: Opening Sonora

    /// Opens Sonora, or brings it forward when it runs.
    func launchSonora() {
        guard let host, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.nolight.sonora") else { return }
        host.workspace.open(app)
    }

    // MARK: Plumbing

    private func publishMediaState() {
        guard hasMediaGrant else {
            if mediaStateSubject.value != .empty { mediaStateSubject.send(.empty) }
            return
        }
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

    /// Replaces an optimistic change that did not go through with what
    /// Sonora really has, unless the watch already delivered a newer state.
    /// Any control edited after reconciliation began keeps its newer value.
    private func reconcile(
        expectedWatchRevision: UInt64,
        expectedActivation: UInt64,
        expectedRevisions: ControlRevisions
    ) async {
        guard case .value(.current(let fetched)) = await request(.playback(.currentTrack)) else { return }
        guard !Task.isCancelled,
              activationGeneration == expectedActivation,
              watchEventRevision == expectedWatchRevision,
              canReadMedia
        else { return }
        guard var current = fetched else {
            apply(nil, fromWatch: false)
            return
        }
        if let existing = connection.current {
            if controlRevisions.favorite != expectedRevisions.favorite, Self.isSameTrack(current, existing) {
                current.liked = existing.liked
            }
            if controlRevisions.shuffle != expectedRevisions.shuffle {
                current.shuffle = existing.shuffle
            }
            if controlRevisions.repeatMode != expectedRevisions.repeatMode {
                current.repeatMode = existing.repeatMode
            }
            if controlRevisions.playback != expectedRevisions.playback {
                current.state = existing.state
            }
        }
        apply(current, fromWatch: false)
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
        guard canReadMedia else { return nil }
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
