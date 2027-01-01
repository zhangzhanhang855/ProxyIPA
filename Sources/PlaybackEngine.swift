import AVFoundation
import Combine
import MediaPlayer

@MainActor
final class PlaybackEngine: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0

    var onEnd: (() -> Void)?
    var onStarted: (() -> Void)?
    var onError: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?

    private let player = AVPlayer()
    private var playbackRate: Float = 1
    private var metadata: [String: Any] = [:]
    private var reportedStart = false
    private var generation = UUID()
    private var pendingPosition: Double?
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var notificationTokens: [NSObjectProtocol] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        })
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            let endedItem = notification.object as? AVPlayerItem
            Task { @MainActor in
                guard let self, let endedItem, endedItem === self.player.currentItem else { return }
                self.refresh()
                self.onEnd?()
            }
        })
        notificationTokens.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            let failedItem = notification.object as? AVPlayerItem
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                guard let self, let failedItem, failedItem === self.player.currentItem else { return }
                self.onError?(message ?? "音频播放中断")
            }
        })
        installRemoteControls()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
    }

    func load(url: URL, title: String, artist: String, album: String, position: Double, rate: Float, volume: Float) async throws {
        try Task.checkCancellation()
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default)
        try audioSession.setActive(true)
        stop()
        let item = AVPlayerItem(url: url)
        let token = generation
        pendingPosition = position.isFinite && position > 0 ? position : nil
        self.position = pendingPosition ?? 0
        metadata = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist, MPMediaItemPropertyAlbumTitle: album]
        setRate(rate)
        setVolume(volume)
        observations.append(item.observe(\.status, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == token, let current = self.player.currentItem else { return }
                switch current.status {
                case .readyToPlay:
                    if let position = self.pendingPosition {
                        self.pendingPosition = nil
                        self.seek(position)
                        self.player.playImmediately(atRate: self.playbackRate)
                    }
                    self.refresh()
                case .failed:
                    self.pendingPosition = nil
                    self.refresh()
                    self.onError?(current.error?.localizedDescription ?? "无法读取音频")
                default: break
                }
            }
        })
        player.replaceCurrentItem(with: item)
        if pendingPosition == nil { player.playImmediately(atRate: playbackRate) }
        refresh()
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if player.timeControlStatus != .paused || pendingPosition != nil { pause() }
        else { player.playImmediately(atRate: playbackRate); refresh() }
    }

    func pause() {
        pendingPosition = nil
        player.pause()
        refresh()
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, let item = player.currentItem else { return }
        let length = item.duration.seconds
        let target = length.isFinite && length > 0 ? min(max(seconds, 0), length) : max(seconds, 0)
        pendingPosition = nil
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        publishNowPlaying()
    }

    func setRate(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        playbackRate = rate
        if player.timeControlStatus != .paused { player.rate = rate }
        publishNowPlaying()
    }

    func setVolume(_ volume: Float) { if volume.isFinite { player.volume = min(max(volume, 0), 1) } }
    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func stop() {
        generation = UUID()
        pendingPosition = nil
        if observations.count > 1 { observations.removeLast(observations.count - 1) }
        player.pause()
        player.replaceCurrentItem(with: nil)
        metadata = [:]
        position = 0
        duration = 0
        isPlaying = false
        reportedStart = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func refresh() {
        guard let item = player.currentItem else { return }
        let length = item.duration.seconds
        duration = length.isFinite ? max(length, 0) : 0
        let seconds = player.currentTime().seconds
        if pendingPosition == nil, seconds.isFinite { position = max(seconds, 0) }
        isPlaying = player.timeControlStatus == .playing
        if isPlaying && !reportedStart {
            reportedStart = true
            onStarted?()
        }
        publishNowPlaying()
    }

    private func publishNowPlaying() {
        guard !metadata.isEmpty else { return }
        var info = metadata
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackRate : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playbackRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func installRemoteControls() {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand) { engine in
            if engine.player.currentItem != nil && engine.player.timeControlStatus == .paused && engine.pendingPosition == nil { engine.toggle() }
        }
        bind(center.pauseCommand) { $0.pause() }
        bind(center.togglePlayPauseCommand) { $0.toggle() }
        bind(center.nextTrackCommand) { $0.onNext?() }
        bind(center.previousTrackCommand) { $0.onPrevious?() }
        let command = center.changePlaybackPositionCommand
        let target = command.addTarget { [weak self] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(seconds) }
            return .success
        }
        remoteTargets.append((command, target))
    }

    private func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (PlaybackEngine) -> Void) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }
            return .success
        }
        remoteTargets.append((command, target))
    }
}
