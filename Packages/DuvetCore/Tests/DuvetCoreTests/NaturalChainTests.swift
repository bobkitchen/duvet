import Foundation
import Testing
@testable import DuvetCore

/// A rough stand-in for a voice message: 3 s of quiet room tone, then a
/// 120 Hz voice with harmonics, opening and closing like syllables, plus
/// boomy 220 Hz energy and 40 Hz rumble throughout.
///
/// The voice's harmonics fall at 12 dB per octave with scattered phases, as a
/// real voice's do. `peaky` makes them fall at 6 dB per octave, all in
/// phase: a sawtooth with far sharper peaks than speech.
func fixtureTake(level: Double = 0.1, peaky: Bool = false, roomToneSeconds: Double = 3, speechSeconds: Double = 3) -> [Float] {
    var noise = SeededNoise()
    let roomTone = (0..<Int(roomToneSeconds * rate)).map { _ in Float.random(in: -0.001...0.001, using: &noise) }
    let speech = (0..<Int(speechSeconds * rate)).map { n -> Float in
        let t = Double(n) / rate
        let syllables = max(0, sin(2 * .pi * 4 * t))
        var voice = 0.0
        for h in 1...20 {
            let k = Double(h)
            voice += peaky
                ? sin(2 * .pi * 120 * k * t) / k
                : sin(2 * .pi * 120 * k * t + 2.399_963 * k) / (k * k)
        }
        let boom = 0.6 * sin(2 * .pi * 220 * t)
        let rumble = 0.3 * sin(2 * .pi * 40 * t)
        return Float(level * (syllables * (voice + boom) + rumble)) + Float.random(in: -0.001...0.001, using: &noise)
    }
    return roomTone + speech
}

@Suite("Natural chain")
struct NaturalChainTests {
    let take = fixtureTake()
    var start: Int { Int(3 * rate) }

    /// Most of the fixture's loudness is its 120 and 220 Hz tones, far more
    /// than in a real voice, so taking the boom out would leave only its peaks.
    static var withoutBoom: NaturalChain.Settings {
        var settings = NaturalChain.Settings()
        settings.automaticBoom = false
        settings.boomCutDB = 0
        return settings
    }

    @Test func landsOnLoudnessAndPeakTargets() throws {
        let (out, report) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: Self.withoutBoom)
        let lufs = Loudness.integratedLUFS(out, sampleRate: rate)
        #expect(abs(lufs - -16) < 0.5)
        #expect(Loudness.truePeakDB(out) <= -1 + 0.05)
        #expect(report.reachedTarget)
        #expect(abs(report.outputLUFS - lufs) < 0.001)
    }

    @Test func aFewSpikesDoNotKeepItQuiet() throws {
        var x = take
        for second in [3.6, 4.3, 5.0] {
            let at = Int(second * rate)
            for k in 0..<48 { x[at + k] += Float(0.9 * sin(.pi * Double(k) / 48)) }
        }
        var before = Self.withoutBoom, after = before
        before.maxSpikeDB = 0
        after.maxSpikeDB = 12
        let quiet = try NaturalChain.render(x, sampleRate: rate, startFrame: start, settings: before)
        let (out, report) = try NaturalChain.render(x, sampleRate: rate, startFrame: start, settings: after)
        #expect(!quiet.report.reachedTarget && report.outputLUFS > quiet.report.outputLUFS + 3, "\(quiet.report.outputLUFS) \(report.outputLUFS)")
        #expect(Loudness.truePeakDB(out) <= -1 + 0.05)
    }

    /// A door slam that was cut out must not hold the rest back.
    @Test func aLoudMomentCutOutDoesNotKeepTheRestQuiet() throws {
        var x = take
        let loud = Int(4.0 * rate)..<Int(4.5 * rate)
        for i in loud { x[i] += Float(0.95 * sin(2 * .pi * 300 * Double(i) / rate)) }
        for i in x.indices where !loud.contains(i) { x[i] *= 0.2 }
        let cut = (loud.lowerBound - start - 480)..<(loud.upperBound - start + 480)
        let (out, report) = try NaturalChain.render(NaturalChain.prepare(x, sampleRate: rate, startFrame: start, settings: Self.withoutBoom),
                                                    settings: Self.withoutBoom, cuts: [cut])
        #expect(out.count == x.count - start - cut.count)
        // About as loud as if the slam had never been there.
        var clean = take
        for i in clean.indices where !loud.contains(i) { clean[i] *= 0.2 }
        clean.removeSubrange((cut.lowerBound + start)..<(cut.upperBound + start))
        let (_, without) = try NaturalChain.render(clean, sampleRate: rate, startFrame: start, settings: Self.withoutBoom)
        #expect(abs(report.outputLUFS - without.outputLUFS) < 1 && report.outputLUFS > -17, "\(report.outputLUFS) \(without.outputLUFS)")
        #expect(abs(Loudness.integratedLUFS(out, sampleRate: rate) - report.outputLUFS) < 0.01)
    }

    @Test func aCutAtTheVeryStartStillFadesIn() throws {
        let from = start + Int(0.3 * rate)
        let (out, _) = try NaturalChain.render(NaturalChain.prepare(take, sampleRate: rate, startFrame: start), cuts: [0..<(from - start)])
        #expect(out.first == 0 && abs(out[10]) < 0.05)
    }

    /// A bang getting louder pushes the voice down by about as much, never far more.
    @Test func aBangFarAboveTheVoiceDoesNotSwallowIt() {
        func voiceLevel(bangDB: Double) -> Double {
            let voice = (0..<Int(6 * rate)).map { Float(0.002 * sin(2 * .pi * 200 * Double($0) / rate) * (sin(2 * .pi * 3 * Double($0) / rate) > 0 ? 1 : 0.0001)) }
            var x = voice
            for k in 0..<Int(0.02 * rate) { x[Int(3.05 * rate) + k] = Float(0.002 * pow(10, bangDB / 20) * sin(2 * .pi * 500 * Double(k) / rate)) }
            _ = LoudnessStep(targetLUFS: -16, ceilingDB: -1, maxGainDB: 60, maxLimitingDB: 3, maxSpikeDB: 12).process(&x, sampleRate: rate)
            return Loudness.integratedLUFS(Array(x[0..<Int(2.5 * rate)]), sampleRate: rate)
        }
        let at = [38.0, 42, 46].map(voiceLevel)
        #expect(at[0] - at[1] < 6 && at[1] - at[2] < 6, "\(at)")
    }

    @Test func oneBrokenSampleDoesNotSpoilTheRest() throws {
        for bad in [Float.nan, .infinity] {
            var x = take
            x[x.count / 2] = bad
            let (out, report) = try NaturalChain.render(x, sampleRate: rate, startFrame: start)
            #expect(out.allSatisfy(\.isFinite) && report.outputLUFS.isFinite)
            var y = x
            _ = LoudnessStep(targetLUFS: -16, ceilingDB: -1, maxGainDB: 30, maxLimitingDB: 3, maxSpikeDB: 12).process(&y, sampleRate: rate)
        }
    }

    @Test func otherTargetsWork() throws {
        var settings = Self.withoutBoom
        settings.targetLUFS = -14
        settings.maxLimitingDB = 6   // as CleanOptions sets it for Loud
        let (out, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: settings)
        #expect(abs(Loudness.integratedLUFS(out, sampleRate: rate) - -14) < 0.5)
        #expect(Loudness.truePeakDB(out) <= -1 + 0.05)
    }

    @Test func leavesOutTheRoomToneAndKeepsTheRest() throws {
        let (out, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start)
        #expect(out.count == take.count - start)
    }

    @Test func removesRumbleAndTamesBoomOnlyWhenAsked() throws {
        let speech = Array(take[start...])
        let (plain, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start)
        var settings = NaturalChain.Settings()
        settings.automaticBoom = true
        let (out, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: settings)
        // Compare each band with the voice at 1.2 kHz, before and after.
        // Narrow filters, so the 120 Hz voice doesn't leak into the 40 Hz reading.
        func relative(_ x: [Float], _ f: Double) -> Double { bandDB(x, at: f, q: 20) - bandDB(x, at: 1_200, q: 20) }
        for x in [plain, out] { #expect(relative(x, 40) - relative(speech, 40) < -20) }
        #expect(abs(relative(plain, 120) - relative(speech, 120)) < 1)
        // Its 120 Hz tone stands out most, so that's where the cut goes.
        #expect(relative(out, 120) - relative(speech, 120) < -4)
    }

    @Test func aVeryPeakyTakeIsNotSquashed() throws {
        let (out, report) = try NaturalChain.render(fixtureTake(peaky: true), sampleRate: rate, startFrame: start)
        #expect(!report.reachedTarget)
        // The usual 3 dB, and barely more: its peaks aren't brief spikes.
        #expect(report.limitedDB < 4.5, "\(report)")
        #expect(report.outputLUFS < -16)
        #expect(Loudness.truePeakDB(out) <= -1 + 0.05)
    }

    @Test func aNearSilentTakeIsNotBlownUp() throws {
        let whisper = fixtureTake(level: 0.0002)
        let (out, report) = try NaturalChain.render(whisper, sampleRate: rate, startFrame: start)
        #expect(!report.reachedTarget)
        #expect(report.gainDB <= 30 + 1e-9)
        #expect(Loudness.truePeakDB(out) <= -1 + 0.05)
    }

    @Test func noiseRemovalRunsOnTheWholeTakeAndIsMeasuredOnTheRoomTone() throws {
        let take = fixtureTake()
        let calls = Calls()
        // A stand-in that turns the room tone down by 20 dB.
        let (out, report) = try NaturalChain.render(take, sampleRate: rate, startFrame: start) { samples, limit in
            calls.record(samples.count, limit)
            var y = samples
            for i in 0..<start { y[i] *= 0.1 }
            return y
        }
        #expect(calls.values == [Calls.Value(count: take.count, limit: NaturalChain.NoiseReduction.medium)])
        #expect(report.denoised)
        #expect(out.count == take.count - start)
        let before = try #require(report.roomToneBeforeDB), after = try #require(report.roomToneAfterDB)
        #expect(abs((before - after) - 20) < 0.01)
        #expect(after < report.outputLUFS - 20)
    }

    @Test func noiseRemovalCanBeTurnedOff() throws {
        var settings = NaturalChain.Settings()
        settings.noiseReductionDB = NaturalChain.NoiseReduction.off
        let (_, report) = try NaturalChain.render(fixtureTake(), sampleRate: rate, startFrame: start, settings: settings) { _, _ in
            Issue.record("the denoiser should not run")
            return []
        }
        #expect(!report.denoised)
        #expect(report.roomToneBeforeDB == nil)
    }

    @Test func silenceComesBackUnchanged() throws {
        let silence = [Float](repeating: 0, count: 48_000)
        let (out, report) = try NaturalChain.render(silence, sampleRate: rate)
        #expect(out == silence)
        #expect(report.gainDB == 0)
        #expect(!report.reachedTarget)
    }
}

@Suite("WAV files")
struct WAVFileTests {
    @Test func floatRoundTrip() throws {
        let samples: [Float] = [0, 0.5, -0.25, 1, -1, 0.123_456]
        let audio = try WAVFile.decode(WAVFile.encode(samples, sampleRate: 48_000))
        #expect(audio.samples == samples)
        #expect(audio.sampleRate == 48_000)
        #expect(audio.channelCount == 1)
    }

    @Test func readsStereo16BitPCMAsTheFirstChannel() throws {
        var data = Data("RIFF".utf8)
        func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        le32(36 + 8)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        le32(16); le16(1); le16(2); le32(44_100); le32(44_100 * 4); le16(4); le16(16)
        data.append(contentsOf: Array("data".utf8))
        le32(8)
        le16(UInt16(bitPattern: 16_384)); le16(0)
        le16(UInt16(bitPattern: -32_768)); le16(0)
        let audio = try WAVFile.decode(data)
        #expect(audio.samples == [0.5, -1])
        #expect(audio.sampleRate == 44_100)
        #expect(audio.channelCount == 2)
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: WAVFile.WAVError.notWAV) { try WAVFile.decode(Data("hello".utf8)) }
    }
}

/// Records a denoiser's calls from inside a `@Sendable` closure.
final class Calls: @unchecked Sendable {
    struct Value: Equatable { var count: Int; var limit: Double }
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func record(_ count: Int, _ limit: Double) { lock.withLock { stored.append(Value(count: count, limit: limit)) } }
}
