// Apple Sound Isolation (AUSoundIsolation) on one file, rendered offline.
//
//   swift apple_isolation.swift in.wav out.wav [--mix 0-100] [--voice hq|standard]
//
// Uses the system audio unit (kAudioUnitSubType_AUSoundIsolation, macOS 13+) in an
// AVAudioEngine running in offline manual-rendering mode. Parameters, per Apple's
// AudioToolbox docs: kAUSoundIsolationParam_WetDryMixPercent (0-100) and
// kAUSoundIsolationParam_SoundToIsolate (Voice, or HighQualityVoice on macOS 15+).
// Writes 32-bit float WAV at the input's sample rate, latency-compensated.

import AVFoundation
import AudioToolbox
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String }

func parseArguments() throws -> (URL, URL, Float, Bool) {
    var args = Array(CommandLine.arguments.dropFirst())
    var mix: Float = 100
    var highQuality = true
    if let i = args.firstIndex(of: "--mix"), i + 1 < args.count {
        mix = Float(args[i + 1]) ?? 100
        args.removeSubrange(i...(i + 1))
    }
    if let i = args.firstIndex(of: "--voice"), i + 1 < args.count {
        highQuality = args[i + 1] != "standard"
        args.removeSubrange(i...(i + 1))
    }
    guard args.count == 2 else {
        throw Failure(description: "usage: swift apple_isolation.swift in.wav out.wav [--mix 0-100] [--voice hq|standard]")
    }
    return (URL(fileURLWithPath: args[0]), URL(fileURLWithPath: args[1]), max(0, min(100, mix)), highQuality)
}

func setParameter(_ unit: AudioUnit, _ id: AudioUnitParameterID, _ value: Float, _ name: String) throws {
    let status = AudioUnitSetParameter(unit, id, kAudioUnitScope_Global, 0, value, 0)
    if status != noErr { throw Failure(description: "could not set \(name) (OSStatus \(status))") }
}

func render() throws {
    let (inURL, outURL, mix, highQuality) = try parseArguments()
    let file = try AVAudioFile(forReading: inURL)
    let format = file.processingFormat  // deinterleaved Float32

    let description = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_AUSoundIsolation,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0, componentFlagsMask: 0)
    let effect = AVAudioUnitEffect(audioComponentDescription: description)
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.attach(effect)
    engine.connect(player, to: effect, format: format)
    engine.connect(effect, to: engine.mainMixerNode, format: format)

    let maxFrames: AVAudioFrameCount = 4096
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)

    try setParameter(effect.audioUnit, kAUSoundIsolationParam_WetDryMixPercent, mix, "wet/dry mix")
    let sound = highQuality ? kAUSoundIsolationSoundType_HighQualityVoice : kAUSoundIsolationSoundType_Voice
    do {
        try setParameter(effect.audioUnit, kAUSoundIsolationParam_SoundToIsolate, Float(sound), "sound to isolate")
    } catch {
        FileHandle.standardError.write("warning: \(error); using the default voice model\n".data(using: .utf8)!)
    }

    try engine.start()
    player.scheduleFile(file, at: nil)
    player.play()

    let latencyFrames = AVAudioFramePosition((effect.auAudioUnit.latency * format.sampleRate).rounded())
    let totalFrames = file.length + latencyFrames
    var toSkip = latencyFrames

    let renderFormat = engine.manualRenderingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: renderFormat, frameCapacity: engine.manualRenderingMaximumFrameCount) else {
        throw Failure(description: "could not allocate render buffer")
    }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: renderFormat.sampleRate,
        AVNumberOfChannelsKey: renderFormat.channelCount,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let output = try AVAudioFile(forWriting: outURL, settings: settings,
                                 commonFormat: .pcmFormatFloat32, interleaved: false)

    var stalls = 0
    while engine.manualRenderingSampleTime < totalFrames {
        let remaining = totalFrames - engine.manualRenderingSampleTime
        let frames = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
        let status = try engine.renderOffline(frames, to: buffer)
        switch status {
        case .success:
            stalls = 0
            let got = AVAudioFramePosition(buffer.frameLength)
            if toSkip >= got { toSkip -= got; continue }
            if toSkip > 0, let channels = buffer.floatChannelData {
                // drop the effect's latency from the start of the file
                let keep = Int(got - toSkip), skip = Int(toSkip)
                for ch in 0..<Int(renderFormat.channelCount) {
                    memmove(channels[ch], channels[ch] + skip, keep * MemoryLayout<Float>.size)
                }
                buffer.frameLength = AVAudioFrameCount(keep)
                toSkip = 0
            }
            try output.write(from: buffer)
        case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
            stalls += 1
            if stalls > 1000 { throw Failure(description: "render stalled (\(status.rawValue))") }
        case .error:
            throw Failure(description: "offline render failed")
        @unknown default:
            throw Failure(description: "unknown render status \(status.rawValue)")
        }
    }
    player.stop()
    engine.stop()
}

do {
    try render()
} catch {
    FileHandle.standardError.write("apple_isolation: \(error)\n".data(using: .utf8)!)
    exit(1)
}
