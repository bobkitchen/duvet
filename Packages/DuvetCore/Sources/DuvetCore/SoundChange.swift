import Foundation

/// The sound setting a person just changed, and what it did to the recording.
public enum SoundChange: Sendable, Hashable, CaseIterable {
    case background, echo, clicks, breaths, bass, tone, esses, harshness, boom, evenness, loudness, quality
    /// More than one at once: Reset, a named sound, undoing either.
    case several

    /// Nil when nothing you'd hear has changed.
    public init?(from old: CleanOptions, to new: CleanOptions) {
        var changes: [SoundChange] = []
        if old.style != new.style { changes.append(.quality) }
        if old.mix.voice != new.mix.voice { changes.append(.several) }
        // Room echo follows Background, and "s" sounds follow Tone.
        if old.mix.noise != new.mix.noise { changes.append(.background) } else if old.mix.echo != new.mix.echo { changes.append(.echo) }
        if old.tone != new.tone || old.harshness != new.harshness || old.clarity != new.clarity {
            changes.append(.tone)
        } else if old.esses != new.esses {
            changes.append(.esses)
        }
        if old.removeClicks != new.removeClicks { changes.append(.clicks) }
        if old.softenBreaths != new.softenBreaths { changes.append(.breaths) }
        if old.softenTone != new.softenTone { changes.append(.harshness) }
        if old.reduceBoom != new.reduceBoom { changes.append(.boom) }
        if old.bass != new.bass { changes.append(.bass) }
        if old.evenness != new.evenness { changes.append(.evenness) }
        if old.loudness != new.loudness { changes.append(.loudness) }
        guard let first = changes.first else { return nil }
        self = changes.count == 1 ? first : .several
    }

    /// As the setting is called in the Sound panel.
    public var title: String {
        switch self {
        case .background: "Noise and echo"
        case .echo: "Room echo"
        case .clicks: "Mouth clicks"
        case .breaths: "Breaths"
        case .bass: "Bass"
        case .tone: "Treble"
        case .esses: "“S” sounds"
        case .harshness: "Harsh voices"
        case .boom: "Boom"
        case .evenness: "Even out volume"
        case .loudness: "Loudness"
        case .quality: "Quality"
        case .several: "Sound"
        }
    }

    /// What the setting did, in a few words: measured where it can be.
    public func outcome(options: CleanOptions, report: NaturalChain.Report) -> String {
        switch self {
        case .background:
            if options.backgroundDB > -0.5 { return "left as it was recorded" }
            return "now " + options.backgroundText.lowercased()
        case .echo:
            if options.roomEchoDB > -0.5 { return "left as it was recorded" }
            return options.roomEchoDB <= CleanOptions.Mix.offDB ? "all taken out" : "turned down by \(Self.db(-options.roomEchoDB))"
        case .clicks: return options.removeClicks ? "now softened" : "left as they were recorded"
        case .breaths: return options.softenBreaths ? "now turned down" : "left as they were recorded"
        case .bass:
            let amount = options.chainSettings.bassDB
            guard abs(amount) >= 0.5, let place = report.bassHz else { return "left as it was recorded" }
            return "\(amount < 0 ? "took" : "added") \(Self.db(abs(amount))) \(amount < 0 ? "off at" : "around") \(Int(place.rounded())) Hz"
        case .tone:
            return "now " + options.trebleText.lowercased()
        case .esses:
            return options.esses <= 0 ? "left as they were recorded" : "softening set to \(Int((options.esses * 100).rounded()))%"
        case .harshness:
            if !options.softenTone { return "left as they are" }
            return report.harshCutDB.map { "took \(Self.db($0)) off the harsh part" } ?? "this one isn't harsh, so nothing was cut"
        case .boom:
            if options.reduceBoom == .off { return "left as it was recorded" }
            guard let cut = report.boomCutDB, let place = report.boomHz else { return "no boom found, so nothing was cut" }
            return "took \(Self.db(cut)) off at \(Int(place.rounded())) Hz"
        case .evenness:
            return switch options.strength {
            case .off: "quiet and loud words left as they were"
            case .light: "quiet and loud words evened out a little"
            case .medium: "quiet and loud words evened out"
            case .strong: "quiet and loud words evened out strongly"
            }
        case .loudness:
            guard report.outputLUFS.isFinite else { return "nothing to turn up" }
            let now = "\(Self.whole(report.outputLUFS)) LUFS"
            let target = options.chainSettings.targetLUFS
            // Held back so the loudest words don't start to crunch.
            return report.outputLUFS < target - 1 ? "now \(now), kept below \(Self.whole(target)) so it doesn't distort" : "now \(now)"
        case .quality: return options.style == .clean ? "now Best, which also takes out room echo" : "now Fast, which leaves room echo in"
        case .several: return "settings updated"
        }
    }

    private static func db(_ amount: Double) -> String { "\(max(1, Int(amount.rounded()))) dB" }

    private static func whole(_ level: Double) -> String {
        let n = Int(level.rounded())
        return n < 0 ? "−\(-n)" : "\(n)"
    }
}

/// How far along a change is, for the control that was changed: it fills up
/// while the sound is worked out, shows a tick, and goes back to normal.
/// How long a render takes isn't known beforehand, so the fill slows towards
/// the end and only gets there when the sound is really ready.
public struct ApplyProgress: Sendable, Equatable {
    public var startedAt: Date
    /// About how many seconds it should take.
    public var expected: Double
    public var finishedAt: Date?

    public init(startedAt: Date, expected: Double, finishedAt: Date? = nil) {
        self.startedAt = startedAt
        self.expected = expected
        self.finishedAt = finishedAt
    }

    public struct Look: Sendable, Equatable {
        /// How much is filled, from the left: 0 to 1.
        public var fill: Double
        /// How visible the tick is, in place of the label.
        public var tick: Double
        /// How visible the fill is.
        public var opacity: Double
        public static let none = Look(fill: 0, tick: 0, opacity: 0)
    }

    private static let filling = 0.3, ticking = 1.1, fading = 0.3
    /// Seconds from the sound being ready to the control being itself again.
    public static let ending = filling + ticking + fading

    public func look(at now: Date) -> Look {
        func waiting(_ date: Date) -> Double {
            0.9 * (1 - exp(-2 * max(0, date.timeIntervalSince(startedAt)) / max(expected, 0.1)))
        }
        guard let finishedAt else { return Look(fill: waiting(now), tick: 0, opacity: 1) }
        let t = max(0, now.timeIntervalSince(finishedAt)), reached = waiting(finishedAt)
        if t < Self.filling { return Look(fill: reached + (1 - reached) * t / Self.filling, tick: 0, opacity: 1) }
        if t < Self.filling + Self.ticking { return Look(fill: 1, tick: min(1, (t - Self.filling) / 0.12), opacity: 1) }
        let left = max(0, 1 - (t - Self.filling - Self.ticking) / Self.fading)
        return left > 0 ? Look(fill: 1, tick: left, opacity: left) : .none
    }
}
