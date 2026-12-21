import AVFoundation
import Observation

/// Plays one take at a time.
@MainActor
@Observable
final class TakePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: UUID?
    /// Seconds into the playing file, updated while it plays.
    private(set) var position: Double = 0
    /// True while the playing file is paused (it keeps its place).
    private(set) var isPaused = false
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// The output device's UID, or nil for the system default. A change
    /// moves whatever is playing to the new device.
    var outputDeviceUID: String? {
        didSet { player?.currentDevice = outputDeviceUID }
    }

    /// Plays `url` from `start` seconds, or stops it if `id` is playing.
    func toggle(id: UUID, url: URL, startingAt start: Double = 0) throws {
        if playingID == id {
            stop()
            return
        }
        stop()
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.currentDevice = outputDeviceUID
        player.prepareToPlay()
        if start > 0 { player.currentTime = min(start, player.duration) }
        player.play()
        self.player = player
        playingID = id
        position = player.currentTime
        startTicker()
    }

    /// Plays `url` from `start` seconds. If `id` is already playing, it only
    /// moves there.
    func play(id: UUID, url: URL, from start: Double) throws {
        if playingID != id || player == nil {
            stop()
            try toggle(id: id, url: url)
        }
        guard let player else { return }
        player.currentTime = min(max(0, start), max(0, player.duration - 0.01))
        position = player.currentTime
        if isPaused { resume() }
    }

    func pause() {
        guard let player, !isPaused else { return }
        player.pause()
        isPaused = true
        ticker?.cancel()
        position = player.currentTime
    }

    func resume() {
        guard let player, isPaused else { return }
        player.play()
        isPaused = false
        startTicker()
    }

    /// Follows the player's position about 30 times a second.
    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.player else { return }
                self.position = player.currentTime
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// Plays `seconds` of `url` from `start` (one sound in a take), or stops
    /// it if it's already playing.
    func toggle(id: UUID, url: URL, from start: Double, seconds: Double) throws {
        if playingID == id {
            stop()
            return
        }
        try toggle(id: id, url: url)
        guard let player else { return }
        player.currentTime = max(0, start)
        let current = ObjectIdentifier(player)
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, let playing = self.player, ObjectIdentifier(playing) == current else { return }
            self.stop()
        }
    }

    @ObservationIgnored private var stopTask: Task<Void, Never>?

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        playingID = nil
        position = 0
        isPaused = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            // Ignore a late callback from a player that has since been replaced.
            if let current = self.player, ObjectIdentifier(current) == finished {
                self.stop()
            }
        }
    }
}
