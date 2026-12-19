import AVFoundation
import Observation

/// Plays one take at a time.
@MainActor
@Observable
final class TakePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?

    /// The output device's UID, or nil for the system default. A change
    /// moves whatever is playing to the new device.
    var outputDeviceUID: String? {
        didSet { player?.currentDevice = outputDeviceUID }
    }

    func toggle(id: UUID, url: URL) throws {
        if playingID == id {
            stop()
            return
        }
        stop()
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.currentDevice = outputDeviceUID
        player.prepareToPlay()
        player.play()
        self.player = player
        playingID = id
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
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
