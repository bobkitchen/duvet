import Foundation
import Testing
@testable import DuvetCore

@Suite("One-off sounds")
struct SoundTests {
    let rate = 48_000.0

    func noise(_ count: Int, level: Float, seed: UInt64 = 1) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level
        }
    }

    /// Words at 0.5–1.5 s and 2.5–3.5 s of a 4 s take.
    func voice() -> [Float] {
        (0..<Int(4 * rate)).map { i in
            let t = Double(i) / rate
            // Each word fades in and out over 20 ms.
            func envelope(_ a: Double, _ b: Double) -> Double {
                guard t >= a, t < b else { return 0 }
                return min(1, (t - a) / 0.02, (b - t) / 0.02)
            }
            let on = envelope(0.5, 1.5) + envelope(2.5, 3.5)
            let buzz = (1...10).reduce(0.0) { $0 + sin(2 * .pi * 140 * Double($1) * t) / Double($1) }
            return Float(0.15 * on * buzz)
        }
    }

    /// A bark-like burst: a decaying 2–4 kHz noise, 0.2 s long.
    func burst(at seconds: Double, level: Float = 0.5) -> (samples: [Float], range: Range<Int>) {
        let start = Int(seconds * rate), length = Int(0.2 * rate)
        let n = noise(length, level: 1, seed: 7)
        var out = [Float](repeating: 0, count: Int(4 * rate))
        for k in 0..<length {
            let t = Double(k) / rate
            let tone = sin(2 * .pi * 3_000 * t) * 0.7 + Double(n[k]) * 0.3
            out[start + k] = Float(tone * exp(-t / 0.05)) * level
        }
        return (out, start..<(start + length))
    }

    func add(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map(+) }

    func rms(_ x: [Float], _ r: Range<Int>) -> Double { SoundRemoval.rms(x, r) }

    func windows(_ kind: String, from: Double, to: Double, confidence: Double = 0.8) -> [ClassifierWindow] {
        stride(from: from, through: to - 1, by: 0.25).map {
            ClassifierWindow(start: $0, duration: 1, confidences: ["speech": 0.9].merging([kind: confidence]) { _, new in new })
        }
    }

    // MARK: Finding

    @Test func aShortSoundIsPlacedWithin50ms() {
        let b = burst(at: 1.85)
        let take = add(add(voice(), noise(Int(4 * rate), level: 0.002)), b.samples)
        let events = SoundFinder.events(windows: windows("dog_bark", from: 1.0, to: 2.75), samples: take, sampleRate: rate)
        #expect(events.count == 1)
        let e = events[0]
        #expect(e.kind == "dog" && !e.remove && e.isUnwanted && e.title == "Dog bark")
        #expect(abs(e.startSeconds - 1.85) < 0.05)
        // Its fading tail is included, but not the word at 2.5 s.
        #expect(e.endSeconds > 1.95 && e.endSeconds < 2.5)
    }

    @Test func weakOrUnlistedClassesAreIgnored() {
        let take = noise(Int(4 * rate), level: 0.01)
        #expect(SoundFinder.events(windows: windows("dog_bark", from: 0, to: 2, confidence: 0.1), samples: take, sampleRate: rate).isEmpty)
        #expect(SoundFinder.events(windows: windows("speech", from: 0, to: 2), samples: take, sampleRate: rate).isEmpty)
        // Speech can score a door at 0.33; a real one scores 0.9 or more.
        #expect(SoundFinder.events(windows: windows("door", from: 0, to: 2, confidence: 0.33), samples: take, sampleRate: rate).isEmpty)
        // One window alone isn't enough.
        let single = [ClassifierWindow(start: 1, duration: 1, confidences: ["knock": 0.9])]
        #expect(SoundFinder.events(windows: single, samples: take, sampleRate: rate).isEmpty)
    }

    @Test func laughterIsNotOfferedAndSeparateHitsStaySeparate() {
        let take = noise(Int(4 * rate), level: 0.01)
        var w = windows("laughter", from: 0, to: 1.5)
        w += windows("siren", from: 2.5, to: 4)
        let events = SoundFinder.events(windows: w, samples: take, sampleRate: rate)
        #expect(events.map(\.kind) == ["laughter", "siren"])
        #expect(events.allSatisfy { !$0.remove } && !events[0].isUnwanted && events[1].isUnwanted)
    }

    @Test func everyCatalogueClassIsOneAppleKnows() {
        // A sample of Apple's version 1 identifiers, to catch typos.
        let known: Set<String> = ["dog_bark", "car_horn", "cough", "sneeze", "knock", "door_slam", "door_bell", "ringtone",
                                  "typing_computer_keyboard", "dishes_pots_pans", "glass_clink", "bird", "baby_crying",
                                  "laughter", "wind_noise_microphone", "breathing", "siren", "hiccup"]
        #expect(known.isSubset(of: SoundCatalog.allClasses))
        #expect(Set(SoundCatalog.kinds.map(\.key)).count == SoundCatalog.kinds.count)
    }

    // MARK: Removing

    func split(original: [Float], voice: [Float]) -> VoiceSplit.Masks {
        VoiceSplit.analyze(original: original, noiseRemoved: original, voiceOnly: voice).masks
    }

    @Test func betweenWordsTheSoundBecomesRoomTone() {
        let room = noise(Int(4 * rate), level: 0.003)
        let v = voice()
        let b = burst(at: 2.0)
        let take = add(add(v, room), b.samples)
        let masks = split(original: take, voice: v)
        let target = SoundRemoval.Target(id: UUID(), range: b.range)
        let (out, outcomes) = SoundRemoval.apply(take, original: take, targets: [target], voiceStart: Int(0.4 * rate), voiceMask: masks, sampleRate: rate)
        #expect(outcomes.first?.method == .roomTone)
        let before = rms(take, b.range), after = rms(out, b.range)
        #expect(20 * log10(before / after) > 20)
        // Not dead silence: about as loud as the room around it.
        let around = rms(take, Int(1.7 * rate)..<Int(1.95 * rate))
        #expect(abs(20 * log10(after / around)) < 6)
        // The words either side are untouched.
        #expect(out[Int(1.0 * rate)] == take[Int(1.0 * rate)] && out[Int(3.0 * rate)] == take[Int(3.0 * rate)])
    }

    @Test func overWordsTheSoundIsTurnedDownAndTheVoiceKept() {
        let room = noise(Int(4 * rate), level: 0.002)
        let v = voice()
        let b = burst(at: 1.0, level: 0.4)
        let take = add(add(v, room), b.samples)
        let masks = split(original: take, voice: v)
        let target = SoundRemoval.Target(id: UUID(), range: b.range)
        let (out, outcomes) = SoundRemoval.apply(take, original: take, targets: [target], voiceStart: Int(0.4 * rate), voiceMask: masks, sampleRate: rate)
        #expect(outcomes.first?.method == .reduced)
        // What's left of the burst, against the voice alone.
        let residualBefore = rms(zip(take, v).map { $0 - $1 }, b.range)
        let residualAfter = rms(zip(out, v).map { $0 - $1 }, b.range)
        #expect(20 * log10(residualBefore / residualAfter) > 10)
        // Outside the sound, nothing changes.
        #expect(out[Int(3.0 * rate)] == take[Int(3.0 * rate)])
    }

    /// A breath nearly as loud as a quiet voice still goes completely, and
    /// the word after it stays.
    @Test func aBreathGoesAndTheWordAfterItStays() {
        let take = BreathPlacerTests.recording(breath: true)
        let target = SoundRemoval.Target(id: UUID(), range: Int(1.6 * rate)..<Int(2.0 * rate), isBreath: true)
        let (out, outcomes) = SoundRemoval.apply(take, original: take, targets: [target], voiceStart: 0,
                                                 voiceMask: split(original: take, voice: take), sampleRate: rate)
        #expect(outcomes.first?.method == .roomTone)
        let breath = Int(1.65 * rate)..<Int(1.95 * rate), word = Int(2.15 * rate)..<Int(2.6 * rate)
        #expect(20 * log10(rms(take, breath) / rms(out, breath)) > 20)
        #expect(out[word] == take[word])
    }

    /// A mark from before breaths were placed exactly: the word isn't replaced.
    @Test func aBreathMarkOnAWordNeverSilencesIt() {
        let take = BreathPlacerTests.recording(breath: true)
        let word = Int(2.15 * rate)..<Int(2.6 * rate)
        let (out, _) = SoundRemoval.apply(take, original: take, targets: [SoundRemoval.Target(id: UUID(), range: word, isBreath: true)],
                                          voiceStart: 0, voiceMask: split(original: take, voice: take), sampleRate: rate)
        #expect(out == take)
    }

    @Test func withoutTheSplitTheShareComesFromNoiseRemoval() {
        let v = voice()
        let b = burst(at: 2.0)
        let take = add(add(v, noise(Int(4 * rate), level: 0.003)), b.samples)
        // A denoiser that removed most of the burst.
        let denoised = add(v, b.samples.map { $0 * 0.1 })
        let (out, outcomes) = SoundRemoval.apply(denoised, original: take, targets: [SoundRemoval.Target(id: UUID(), range: b.range)],
                                                 voiceStart: Int(0.4 * rate), sampleRate: rate)
        #expect(outcomes.first?.method == .roomTone)
        #expect(out.count == take.count)
    }

    @Test func mouthClicksAreSoftenedAndAPlainVoiceLeftAlone() {
        var v = voice()
        let plain = v
        #expect(Declick.process(&v, sampleRate: rate) == 0)
        #expect(v == plain)
        let clicks = [Int(0.7 * rate), Int(1.1 * rate), Int(2.8 * rate)]
        for c in clicks { v[c] += 0.4; v[c + 1] -= 0.3 }
        // Counting them leaves the sound alone.
        let clicked = v
        let counted = Declick.process(&v, softens: false, sampleRate: rate)
        #expect(v == clicked)
        let found = Declick.process(&v, sampleRate: rate)
        #expect(found == counted)
        #expect(found >= clicks.count)
        for c in clicks { #expect(abs(v[c] - plain[c]) < 0.2) }
    }

    /// The level above 3 kHz around `at`, in dB.
    func hiss(_ x: [Float], around at: Int) -> Double {
        var power = 0.0
        for f in stride(from: 3_000.0, to: 14_000, by: 250) {
            var re = 0.0, im = 0.0
            for n in (at - 240)..<(at + 480) {
                let p = 2 * .pi * f * Double(n) / rate
                re += Double(x[n]) * cos(p)
                im += Double(x[n]) * sin(p)
            }
            power += re * re + im * im
        }
        return 10 * log10(power)
    }

    @Test(arguments: [3_500.0, 5_000, 7_000, 9_000], [0.0003, 0.0005, 0.001])
    func aMouthClickGetsQuieter(frequency: Double, seconds: Double) {
        let at = Int(2.8 * rate)
        var x = noise(Int(4 * rate), level: 0.0003)
        for k in 0..<Int(seconds * rate) { x[at + k] += Float(0.05 * sin(2 * .pi * frequency * Double(k) / rate)) }
        let before = x
        #expect(Declick.process(&x, sampleRate: rate) >= 1)
        let change = hiss(x, around: at) - hiss(before, around: at)
        #expect(change < -8, "\(change)")
        // Only around the click.
        #expect(x[..<(at - 480)] == before[..<(at - 480)] && x[(at + 480)...] == before[(at + 480)...])
    }

    /// A sharp start to an "s" may be taken for a click: the "s" must keep its sound.
    @Test func sibilantsKeepTheirSound() {
        var x = noise(Int(4 * rate), level: 0.0003)
        let s = Int(1.0 * rate)..<Int(1.15 * rate)
        let hissing = noise(s.count, level: 0.1)
        for (k, i) in s.enumerated() { x[i] += hissing[k] }
        let before = x
        Declick.process(&x, sampleRate: rate)
        #expect(abs(20 * log10(rms(x, s) / rms(before, s))) < 0.3)
    }

    /// Room tone put in for a sound isn't undone by one over words nearby.
    @Test func aFillNextToASoundOverWordsStays() {
        let v = voice()
        var take = add(v, noise(Int(4 * rate), level: 0.002))
        // One in the gap, and one just after that runs into the next word.
        let near = Int(2.30 * rate)..<Int(2.42 * rate), over = Int(2.44 * rate)..<Int(2.7 * rate)
        for i in Array(near) + Array(over) { take[i] += 0.2 * Float(sin(Double(i) * 0.4)) }
        let targets = [near, over].map { SoundRemoval.Target(id: UUID(), range: $0) }
        let (out, outcomes) = SoundRemoval.apply(take, original: take, targets: targets, voiceStart: Int(0.2 * rate),
                                                 voiceMask: split(original: take, voice: v), sampleRate: rate)
        #expect(outcomes.map(\.method) == [.roomTone, .reduced])
        #expect(outcomes.map(\.id) == targets.map(\.id))
        let end = Int(2.385 * rate)..<near.upperBound
        #expect(20 * log10(rms(out, end) / rms(take, Int(1.7 * rate)..<Int(2.2 * rate))) < 6)
    }

    @Test func theChainRunsTheEditorAndDeclick() throws {
        final class Box: @unchecked Sendable { var start = -1 }
        let box = Box()
        var settings = NaturalChain.Settings()
        settings.declick = true
        let input = add(voice(), noise(Int(4 * rate), level: 0.003))
        _ = try NaturalChain.render(input, sampleRate: rate, startFrame: Int(0.4 * rate), settings: settings, editor: { x, original, start in
            box.start = start
            #expect(original.count == x.count)
            return x
        })
        #expect(box.start == Int(0.4 * rate))
    }

    // MARK: Saving

    @Test func soundsAreSavedWithTheTakeAndOlderIndexesStillLoad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TakeStore(folder: folder)
        try store.ensureFolderExists()
        let (name, url) = try store.prepareNewTake()
        try WAVFile.write([Float](repeating: 0, count: 4_800), sampleRate: rate, to: url)
        let take = try store.add(name: name, url: url, createdAt: .now, duration: 0.1, roomTone: nil)
        #expect(take.sounds == nil)
        let event = SoundEvent(kind: "knock", startFrame: 100, endFrame: 900, sampleRate: rate, confidence: 0.7, remove: true)
        try store.setSounds(take, to: [event])
        let listed = try store.list().first
        #expect(listed?.sounds == [event] && listed?.soundsToRemove == [event])

        let old = #"{"id":"6F1C2A4E-0000-0000-0000-000000000000","name":"T","fileName":"t.wav","createdAt":0}"#
        #expect(try JSONDecoder().decode(Take.self, from: Data(old.utf8)).sounds == nil)

        var o = CleanOptions()
        #expect(!o.removeClicks && !o.chainSettings.declick)
        o.removeClicks = true
        #expect(o.chainSettings.declick && o.summary.contains("mouth clicks softened"))
        #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o)).removeClicks)
    }
}
