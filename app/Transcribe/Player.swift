import AVFoundation
import MediaPlayer
import Observation

/// Plays a document's recording and reports the time about 20 times a second while it plays.
@Observable @MainActor
final class Player {
    let url: URL
    let duration: TimeInterval
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    /// Why the recording cannot be played, once AVFoundation has given up on it.
    private(set) var failure: String?
    var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if isPlaying { player.rate = rate }
            NowPlaying.update(self)
        }
    }
    private let player: AVPlayer
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []

    /// Resuming after a pause goes back this far, as in f4, so the listener hears the end of the last phrase again.
    static let resumeRewind: TimeInterval = 2

    init(url: URL, duration: TimeInterval) {
        self.url = url
        self.duration = duration
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .spectral
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
            [weak self] time in
            // Before the item is ready the time can be invalid.
            if time.isNumeric { MainActor.assumeIsolated { self?.time = time.seconds } }
        }
        observations = [
            player.observe(\.timeControlStatus) { [weak self] player, _ in
                let playing = player.timeControlStatus != .paused
                Task { @MainActor in
                    guard let self, self.isPlaying != playing else { return }
                    self.isPlaying = playing
                    NowPlaying.update(self)
                }
            },
            item.observe(\.status) { [weak self] item, _ in
                let failure = item.status == .failed ? item.error?.localizedDescription ?? "It could not be played." : nil
                Task { @MainActor in self?.failure = failure }
            },
        ]
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    func play(from start: TimeInterval) {
        seek(to: start)
        player.play()
    }

    /// Plays on from where it paused, a little earlier.
    func resume() {
        play(from: max(0, time - Self.resumeRewind))
    }

    func pause() {
        player.pause()
    }

    func skip(by seconds: TimeInterval) {
        seek(to: min(max(0, time + seconds), duration))
    }

    func seek(to seconds: TimeInterval) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        NowPlaying.update(self)
    }
}

/// A document window's recording: found through the bookmark in its transcript, or missing.
@Observable @MainActor
final class Playback {
    enum State {
        /// No bookmark, or it no longer leads to a readable file.
        case missing
        case ready(Player)
    }

    private(set) var state = State.missing
    /// The recording's waveform for the scrubber, once it is read.
    private(set) var levels: [Float]?
    private var scoped: URL?

    var player: Player? {
        if case .ready(let player) = state { player } else { nil }
    }

    /// Opens the recording the bookmark points to. Returns a fresh bookmark when the stored one is stale.
    func open(_ bookmark: Data?, duration: TimeInterval) -> Data? {
        close()
        var stale = false
        guard let bookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale)
        else { return nil }
        // Access lasts as long as the window, since the player reads the file while it plays.
        guard url.startAccessingSecurityScopedResource() else { return nil }
        scoped = url
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        state = .ready(Player(url: url, duration: duration))
        Task {
            levels = try? await Task.detached(priority: .utility) { try Levels.load(url, count: 240) }.value
        }
        return stale ? try? url.bookmarkData(options: .withSecurityScope) : nil
    }

    func close() {
        if let player {
            player.pause()
            NowPlaying.release(player)
        }
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
        state = .missing
        levels = nil
    }
}

/// The system's Now Playing controls and the keyboard's media keys, for the window that played last.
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
        center.skipBackwardCommand.preferredIntervals = [5]
        center.skipBackwardCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.skip(by: -5) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [5]
        center.skipForwardCommand.addTarget { _ in
            Task { @MainActor in NowPlaying.editor?.skip(by: 5) }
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
