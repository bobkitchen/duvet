import Foundation

/// A one-off sound found in a take: a bark, a horn, a cough, a knock.
/// Saved with the take. Nothing is removed until the person says so in
/// Tidy Up, which sets `remove`.
public struct SoundEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The kind's key in `SoundCatalog`, e.g. "dog".
    public var kind: String
    /// Where it is in the take's file.
    public var startFrame: Int64
    public var endFrame: Int64
    public var sampleRate: Double
    /// The classifier's highest confidence for it, 0–1.
    public var confidence: Double
    public var remove: Bool

    public init(id: UUID = UUID(), kind: String, startFrame: Int64, endFrame: Int64, sampleRate: Double, confidence: Double, remove: Bool) {
        self.id = id
        self.kind = kind
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.sampleRate = sampleRate
        self.confidence = confidence
        self.remove = remove
    }

    public var startSeconds: Double { sampleRate > 0 ? Double(startFrame) / sampleRate : 0 }
    public var endSeconds: Double { sampleRate > 0 ? Double(endFrame) / sampleRate : 0 }
    public var title: String { SoundCatalog.kind(key: kind)?.title ?? kind }
    /// Worth offering to remove: a noise, not laughter or a breath.
    public var isUnwanted: Bool { SoundCatalog.kind(key: kind)?.isUnwanted ?? true }
}

/// The classes of Apple's sound classifier (SoundAnalysis, version 1) that
/// count as one-off sounds, grouped into plain kinds.
public enum SoundCatalog {
    public struct Kind: Sendable, Equatable {
        public let key: String
        public let title: String
        public let classes: [String]
        /// Tidy Up offers to remove noises, but not breathing or laughter.
        public let isUnwanted: Bool
        /// A short, sharp sound (a knock, a bark) whose start can be found
        /// precisely, rather than a long one (a siren, wind).
        public let impulsive: Bool
        /// Lowest classifier confidence that counts. Real one-off sounds
        /// score 0.9 or more; speech alone can reach 0.3 for some kinds.
        public let threshold: Double
    }

    public static let kinds: [Kind] = [
        Kind(key: "dog", title: "Dog bark", classes: ["dog", "dog_bark", "dog_howl", "dog_bow_wow", "dog_growl", "dog_whimper"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "cat", title: "Cat", classes: ["cat", "cat_meow"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "horn", title: "Horn", classes: ["car_horn", "air_horn", "foghorn"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "train", title: "Train horn", classes: ["train_horn", "train_whistle"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "siren", title: "Siren", classes: ["siren", "police_siren", "ambulance_siren", "fire_engine_siren", "emergency_vehicle", "civil_defense_siren"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "cough", title: "Cough", classes: ["cough"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "sneeze", title: "Sneeze", classes: ["sneeze"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "hiccup", title: "Hiccup", classes: ["hiccup", "burp"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "nose", title: "Nose blowing", classes: ["nose_blowing"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "knock", title: "Knock", classes: ["knock", "tap", "thump_thud"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "door", title: "Door", classes: ["door", "door_slam", "door_sliding", "drawer_open_close"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "doorbell", title: "Doorbell", classes: ["door_bell"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "phone", title: "Phone ringing", classes: ["ringtone", "telephone_bell_ringing", "telephone", "alarm_clock"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "beep", title: "Beep", classes: ["beep", "reverse_beeps", "smoke_detector"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "typing", title: "Typing", classes: ["typing", "typing_computer_keyboard", "typewriter"], isUnwanted: true, impulsive: false, threshold: 0.6),
        Kind(key: "dishes", title: "Dishes", classes: ["dishes_pots_pans", "cutlery_silverware"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "glass", title: "Glass clink", classes: ["glass_clink", "glass_breaking"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "keys", title: "Keys or coins", classes: ["keys_jangling", "coin_dropping"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "clap", title: "Clap or snap", classes: ["clapping", "finger_snapping", "slap_smack"], isUnwanted: true, impulsive: true, threshold: 0.5),
        Kind(key: "birds", title: "Birds", classes: ["bird", "bird_vocalization", "bird_chirp_tweet", "bird_squawk", "crow_caw", "pigeon_dove_coo", "rooster_crow"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "baby", title: "Baby crying", classes: ["baby_crying", "crying_sobbing"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "wind", title: "Wind on the mic", classes: ["wind_noise_microphone", "wind"], isUnwanted: true, impulsive: false, threshold: 0.5),
        Kind(key: "laughter", title: "Laughter", classes: ["laughter", "baby_laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"], isUnwanted: false, impulsive: false, threshold: 0.6),
        Kind(key: "breath", title: "Breath", classes: ["breathing", "gasp", "sigh"], isUnwanted: false, impulsive: false, threshold: 0.6),
    ]

    public static func kind(key: String) -> Kind? {
        kinds.first { $0.key == key }
    }

    /// Every classifier class the catalogue uses.
    public static var allClasses: Set<String> {
        Set(kinds.flatMap(\.classes))
    }
}

/// One window of the classifier's output.
public struct ClassifierWindow: Sendable, Equatable {
    /// Seconds from the start of the file.
    public var start: Double
    public var duration: Double
    /// Confidence by class identifier, 0–1.
    public var confidences: [String: Double]

    public init(start: Double, duration: Double, confidences: [String: Double]) {
        self.start = start
        self.duration = duration
        self.confidences = confidences
    }
}

/// Turns the classifier's windows into placed events.
public enum SoundFinder {
    /// Windows of the same kind that touch or overlap are one event.
    /// Its rough place is then refined from the audio: for a short, sharp
    /// sound, the strongest onset in the stretch; for a long one, the part
    /// of the stretch that's louder than the room around it.
    public static func events(
        windows: [ClassifierWindow],
        samples: [Float],
        sampleRate: Double,
        within range: Range<Int>? = nil
    ) -> [SoundEvent] {
        let bounds = range ?? 0..<samples.count
        var found: [SoundEvent] = []
        for kind in SoundCatalog.kinds {
            let hits = windows
                .map { w in (w, kind.classes.map { w.confidences[$0] ?? 0 }.max() ?? 0) }
                .filter { $0.1 >= kind.threshold }
                .sorted { $0.0.start < $1.0.start }
            var groups: [(start: Double, end: Double, confidence: Double)] = []
            for (w, c) in hits {
                if let last = groups.last, w.start <= last.end + 0.01 {
                    groups[groups.count - 1] = (last.start, max(last.end, w.start + w.duration), max(last.confidence, c))
                } else {
                    groups.append((w.start, w.start + w.duration, c))
                }
            }
            // A real sound is heard by several overlapping windows; one
            // window alone is too often a guess.
            for g in groups where hits.filter({ $0.0.start >= g.start && $0.0.start < g.end }).count >= 2 {
                let rough = max(bounds.lowerBound, Int(g.start * sampleRate))..<min(bounds.upperBound, Int(g.end * sampleRate))
                guard rough.count > 0 else { continue }
                let placed: Range<Int>
                if kind.key == "breath" {
                    // Not found: no mark, rather than one on a word.
                    guard let breath = BreathPlacer.place(samples, rough: rough, sampleRate: sampleRate, bounds: bounds) else { continue }
                    placed = breath
                } else {
                    placed = place(samples, rough: rough, sampleRate: sampleRate, bounds: bounds, impulsive: kind.impulsive)
                }
                found.append(SoundEvent(
                    kind: kind.key, startFrame: Int64(placed.lowerBound), endFrame: Int64(placed.upperBound),
                    sampleRate: sampleRate, confidence: g.confidence, remove: false
                ))
            }
        }
        return mergeOverlaps(found.sorted { $0.startFrame < $1.startFrame })
    }

    /// 5 ms blocks: fine enough to place an onset within a few ms.
    static let blockSeconds = 0.005

    static func levels(_ x: [Float], _ range: Range<Int>, block: Int) -> [Double] {
        stride(from: range.lowerBound, to: range.upperBound, by: block).map { s in
            let e = min(range.upperBound, s + block)
            var sum = 0.0
            for i in s..<e { sum += Double(x[i]) * Double(x[i]) }
            return 10 * log10(sum / Double(max(1, e - s)) + 1e-12)
        }
    }

    /// Places a sound found roughly by the classifier: it starts at the
    /// earliest rise in level that's nearly as sharp as the sharpest in the
    /// stretch, and ends after its last loud part, once the level has stayed
    /// low for a moment (longer for a long sound, which can waver).
    static func place(_ x: [Float], rough: Range<Int>, sampleRate: Double, bounds: Range<Int>, impulsive: Bool) -> Range<Int> {
        let block = max(1, Int(blockSeconds * sampleRate))
        let lead = Int(0.05 * sampleRate)
        let span = max(bounds.lowerBound, rough.lowerBound - lead)..<rough.upperBound
        // Onsets are found above 1 kHz, where a bark, horn or knock stands
        // out from vowels; the end is judged on the full signal.
        var high = Array(x[span])
        var filter = FilterCascade([
            Biquad.highPass(frequency: 1_000, sampleRate: sampleRate),
            Biquad.highPass(frequency: 1_000, sampleRate: sampleRate),
        ])
        filter.process(&high)
        let onsetLevel = levels(high, 0..<high.count, block: block)
        let level = levels(x, span, block: block)
        guard level.count > 12, onsetLevel.count == level.count else { return rough }
        let before = 6
        var rises = [Double](repeating: -.infinity, count: level.count)
        for i in before..<(level.count - 2) {
            let baseline = onsetLevel[(i - before)..<i].reduce(0, +) / Double(before)
            rises[i] = max(onsetLevel[i], onsetLevel[i + 1]) - baseline
        }
        let sharpest = rises.max() ?? 0
        guard sharpest >= 6 else { return impulsive ? rough : refineSustained(x, rough: rough, sampleRate: sampleRate) }
        guard let onset = rises.firstIndex(where: { $0 >= max(6, 0.6 * sharpest) }) else { return rough }
        let baseline = level[(onset - before)..<onset].reduce(0, +) / Double(before)
        // The end: back within 6 dB of the level before it, so a fading
        // tail, audible in a pause, is included.
        let floor = baseline + 6
        let allowedGap = Int((impulsive ? 0.25 : 0.5) / blockSeconds)
        var end = onset + 1, quiet = 0
        for i in (onset + 1)..<level.count {
            if level[i] > floor { end = i + 1; quiet = 0 } else {
                quiet += 1
                if quiet > allowedGap { break }
            }
        }
        let start = span.lowerBound + onset * block
        let stop = min(bounds.upperBound, span.lowerBound + end * block)
        return start..<min(bounds.upperBound, max(start + Int(0.08 * sampleRate), stop))
    }

    /// A long sound with no clear start: the part of the rough stretch
    /// louder than the quietest tenth of it by 6 dB, or the whole stretch.
    static func refineSustained(_ x: [Float], rough: Range<Int>, sampleRate: Double) -> Range<Int> {
        let block = max(1, Int(0.02 * sampleRate))
        let level = levels(x, rough, block: block)
        guard level.count > 4 else { return rough }
        let quiet = level.sorted()[level.count / 10]
        guard let first = level.firstIndex(where: { $0 > quiet + 6 }),
              let last = level.lastIndex(where: { $0 > quiet + 6 }) else { return rough }
        let start = rough.lowerBound + first * block
        let end = min(rough.upperBound, rough.lowerBound + (last + 1) * block)
        return start..<max(start + block, end)
    }

    /// Overlapping events become the more confident one, widened to cover both.
    static func mergeOverlaps(_ events: [SoundEvent]) -> [SoundEvent] {
        var out: [SoundEvent] = []
        for e in events {
            if let last = out.last, e.startFrame < last.endFrame {
                var keep = e.confidence > last.confidence ? e : last
                keep.startFrame = min(e.startFrame, last.startFrame)
                keep.endFrame = max(e.endFrame, last.endFrame)
                out[out.count - 1] = keep
            } else {
                out.append(e)
            }
        }
        return out
    }
}
