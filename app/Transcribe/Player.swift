import AVFoundation
import MediaPlayer
import Observation
import TranscribeKit

@Observable @MainActor
final class Player {
    let url: URL
    let duration: TimeInterval
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var failure: String?
    var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if isPlaying { player.rate = rate }
            NowPlaying.update(self)
        }
    }
    var store: ((_ played: [Range<TimeInterval>], _ time: TimeInterval) -> Void)?
    private var played: [Range<TimeInterval>] = []
    private var reported: TimeInterval?
    private let player: AVPlayer
    private var timeObserver: Any?
    private var stopObserver: Any?
    private var observations: [NSKeyValueObservation] = []

    static var resumeRewind: TimeInterval {
        UserDefaults.standard.object(forKey: "resumeRewind") as? Double ?? 2
    }

    init(url: URL, duration: TimeInterval) {
        self.url = url
        self.duration = duration
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .spectral
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
            [weak self] time in
            guard time.isNumeric else { return }
            MainActor.assumeIsolated { self?.report(time.seconds) }
        }
        observations = [
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    let playing = self.player.timeControlStatus != .paused
                    guard self.isPlaying != playing else { return }
                    self.isPlaying = playing
                    NowPlaying.update(self)
                    if !playing { self.storeProgress() }
                }
            },
            item.observe(\.status) { [weak self] item, _ in
                let failure = item.status == .failed ? item.error?.localizedDescription ?? "" : nil
                Task { @MainActor in self?.failure = failure }
            },
        ]
    }

    private func report(_ now: TimeInterval) {
        if player.timeControlStatus == .playing, let reported, reported < now, now - reported <= 2 {
            played = played.adding([reported..<now])
            if played.total >= 30 { storeProgress() }
        }
        reported = now
        time = now
    }

    func storeProgress() {
        let played = played
        self.played = []
        store?(played, time)
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let stopObserver { player.removeTimeObserver(stopObserver) }
    }

    func play(from start: TimeInterval) {
        clearStop()
        seek(to: start)
        player.play()
    }

    func play(from start: TimeInterval, until end: TimeInterval, restingAt rest: TimeInterval) {
        play(from: start)
        stopObserver = player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: CMTime(seconds: end, preferredTimescale: 1000))], queue: .main
        ) { [weak self] in
            MainActor.assumeIsolated {
                self?.pause()
                self?.seek(to: rest)
            }
        }
    }

    private func clearStop() {
        if let stopObserver { player.removeTimeObserver(stopObserver) }
        stopObserver = nil
    }

    func resume() {
        play(from: max(0, time - Self.resumeRewind))
    }

    func pause() {
        clearStop()
        if player.currentTime().isNumeric { report(player.currentTime().seconds) }
        player.pause()
    }

    func skip(by seconds: TimeInterval) {
        seek(to: min(max(0, time + seconds), duration))
    }

    func seek(to seconds: TimeInterval) {
        clearStop()
        time = seconds
        reported = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        NowPlaying.update(self)
    }
}

@Observable @MainActor
final class Playback {
    enum State {
        case missing
        case ready(Player)
    }

    private(set) var state = State.missing
    private(set) var levels: [Float]?

    var player: Player? {
        if case .ready(let player) = state { player } else { nil }
    }

    func open(
        _ bookmark: Data?, duration: TimeInterval, store: @escaping (_ played: [Range<TimeInterval>], _ time: TimeInterval) -> Void
    ) -> Data? {
        close()
        var stale = false
        guard let bookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else { return nil }
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        let player = Player(url: url, duration: duration)
        player.store = store
        state = .ready(player)
        Task {
            let loaded = try? await Task.detached(priority: .utility) { try Levels.load(url) }.value
            if self.player === player { levels = loaded }
        }
        return stale ? try? url.bookmarkData() : nil
    }

    func close() {
        if let player {
            player.pause()
            player.storeProgress()
            player.store = nil
            NowPlaying.release(player)
        }
        state = .missing
        levels = nil
    }
}

@MainActor
enum NowPlaying {
    static weak var editor: EditorModel?
    private static var registered = false

    static func claim(_ editor: EditorModel) {
        self.editor = editor
        guard !registered else { return }
        registered = true
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.playPause() }
            return .success
        }
        center.playCommand.addTarget { _ in
            Task { @MainActor in if NowPlaying.editor?.player?.isPlaying == false { NowPlaying.editor?.playPause() } }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.player?.pause() }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: EditorModel.skip)]
        center.skipBackwardCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.skip(by: -EditorModel.skip) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: EditorModel.skip)]
        center.skipForwardCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.skip(by: EditorModel.skip) }
            return .success
        }
    }

    static func update(_ player: Player) {
        guard editor?.player === player else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: player.url.lastPathComponent,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.time,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? Double(player.rate) : 0,
        ]
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    static func release(_ player: Player) {
        guard editor?.player === player else { return }
        editor = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
