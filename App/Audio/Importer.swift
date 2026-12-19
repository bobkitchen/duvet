import AVFoundation
import UniformTypeIdentifiers
import VoiceoverCore

/// Reads any audio file, or the sound of a video, as 48 kHz mono samples.
enum Importer {
    /// What can be dropped or chosen: audio of any kind, and video for its sound.
    static let contentTypes: [UTType] = [.audio, .movie]

    enum ImportError: LocalizedError {
        case noAudio
        case unreadable
        case empty

        var errorDescription: String? {
            switch self {
            case .noAudio: "it has no sound"
            case .unreadable: "it couldn't be read"
            case .empty: "it's silent or empty"
            }
        }
    }

    /// The file's first sound track at 48 kHz, folded to one channel (a
    /// side that's silent, as from a mic in one input of an interface, is
    /// left out rather than halving the level).
    static func read(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw ImportError.noAudio }
        let descriptions = try await track.load(.formatDescriptions)
        let sourceChannels = descriptions.first
            .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 1
        let channels = sourceChannels >= 2 ? 2 : 1

        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: CleanRenderer.sampleRate,
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            guard reader.canAdd(output) else { throw ImportError.unreadable }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? ImportError.unreadable }

            var split = [[Float]](repeating: [], count: channels)
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                var interleaved = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
                let status = interleaved.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { throw ImportError.unreadable }
                let frames = interleaved.count / channels
                for c in 0..<channels {
                    split[c].reserveCapacity(split[c].count + frames)
                    for f in 0..<frames { split[c].append(interleaved[f * channels + c]) }
                }
            }
            if reader.status == .failed { throw reader.error ?? ImportError.unreadable }
            let mono = Silence.foldToMono(split)
            guard !mono.isEmpty, mono.contains(where: { $0 != 0 }) else { throw ImportError.empty }
            return mono
        }.value
    }
}
