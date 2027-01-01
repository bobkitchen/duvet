import Foundation
import Testing
@testable import DuvetCore

@Suite("Saying what a setting did")
struct SoundChangeTests {
    static func change(_ edit: (inout CleanOptions) -> Void) -> SoundChange? {
        var new = CleanOptions().with(style: .clean)
        edit(&new)
        return SoundChange(from: CleanOptions().with(style: .clean), to: new)
    }

    static func report(lufs: Double = -16, _ edit: (inout NaturalChain.Report) -> Void = { _ in }) -> NaturalChain.Report {
        var report = NaturalChain.Report(inputLUFS: -30, outputLUFS: lufs, outputTruePeakDB: -1, gainDB: 14, limitedDB: 1, reachedTarget: true)
        edit(&report)
        return report
    }

    @Test func itKnowsWhichSettingMoved() {
        #expect(Self.change { _ in } == nil)
        #expect(Self.change { $0.reduceBoom = .high } == .boom)
        #expect(Self.change { $0.loudness = .loud } == .loudness)
        #expect(Self.change { $0.strength = .strong } == .evenness)
        #expect(Self.change { $0.evenness = 0.1 } == .evenness)
        #expect(Self.change { $0.bass = -0.3 } == .bass)
        #expect(Self.change { $0.removeClicks = true } == .clicks)
        #expect(Self.change { $0.softenBreaths = false } == .breaths)
        #expect(Self.change { $0.softenTone = true } == .harshness)
        #expect(Self.change { $0.style = .natural } == .quality)
        #expect(Self.change { $0.esses = 0.9 } == .esses)
        #expect(Self.change { $0.roomEchoDB = -50 } == .echo)
    }

    @Test func aSettingThatMovesOthersIsStillOneChange() {
        #expect(Self.change { $0.setTone(-0.6) } == .tone)
        #expect(Self.change { $0.setTone(0.6) } == .tone)
        #expect(Self.change { $0.backgroundDB = -40 } == .background)
    }

    @Test func twoAtOnceAreSeveral() {
        #expect(Self.change { $0.reduceBoom = .low; $0.loudness = .loud } == .several)
    }

    @Test func boomSaysWhereAndHowMuchOrThatThereWasNone() {
        var options = CleanOptions()
        options.reduceBoom = .automatic
        let found = Self.report { $0.boomHz = 145.2; $0.boomCutDB = 5.9 }
        #expect(SoundChange.boom.outcome(options: options, report: found) == "took 6 dB off at 145 Hz")
        #expect(SoundChange.boom.outcome(options: options, report: Self.report()) == "no boom found, so nothing was cut")
        options.reduceBoom = .off
        #expect(SoundChange.boom.outcome(options: options, report: Self.report()) == "left as it was recorded")
    }

    @Test func theSlidersAnswerInWords() {
        var options = CleanOptions()
        #expect(SoundChange.background.outcome(options: options, report: Self.report()) == "now mostly gone")
        #expect(SoundChange.tone.outcome(options: options, report: Self.report()) == "now as recorded")
        options.backgroundDB = 0
        options.setTone(0.4)
        #expect(SoundChange.background.outcome(options: options, report: Self.report()) == "left as it was recorded")
        #expect(SoundChange.tone.outcome(options: options, report: Self.report()) == "now more")
    }

    @Test func bassSaysHowMuchAndWhere() {
        var options = CleanOptions()
        #expect(SoundChange.bass.outcome(options: options, report: Self.report()) == "left as it was recorded")
        options.bass = -0.4
        #expect(SoundChange.bass.outcome(options: options, report: Self.report { $0.bassHz = 163.2 }) == "took 4 dB off at 163 Hz")
        options.bass = 0.75
        #expect(SoundChange.bass.outcome(options: options, report: Self.report { $0.bassHz = 160 }) == "added 3 dB around 160 Hz")
    }

    @Test func loudnessOwnsUpWhenItFallsShort() {
        let options = CleanOptions()
        #expect(SoundChange.loudness.outcome(options: options, report: Self.report(lufs: -16.1)) == "now −16 LUFS")
        #expect(SoundChange.loudness.outcome(options: options, report: Self.report(lufs: -21.4)) == "now −21 LUFS, kept below −16 so it doesn't distort")
    }

    @Test func theReportSaysWhatWasCut() throws {
        var settings = NaturalChain.Settings()
        settings.automaticBoom = true
        let report = try NaturalChain.render(BoomTests.voice(extra: 6), sampleRate: rate, settings: settings).report
        let place = try #require(report.boomHz), cut = try #require(report.boomCutDB)
        #expect(abs(place - 125) < 15 && cut > 7 && cut <= 10.05, "\(place) Hz, \(cut) dB")
        #expect(try NaturalChain.render(BoomTests.voice(), sampleRate: rate, settings: settings).report.boomHz == nil)
        // It's saved beside the cleaned copy, so the message survives a restart.
        let saved = try JSONDecoder().decode(NaturalChain.Report.self, from: JSONEncoder().encode(report))
        #expect(abs((saved.boomHz ?? 0) - place) < 0.001 && abs((saved.boomCutDB ?? 0) - cut) < 0.001, "\(report) → \(saved)")
    }

    @Test func theControlFillsTicksAndGoesBack() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var progress = ApplyProgress(startedAt: start, expected: 1)
        let waiting = stride(from: 0.0, through: 60, by: 0.5).map { progress.look(at: start + $0) }
        #expect(waiting.map(\.fill) == waiting.map(\.fill).sorted())
        // However long it takes, it isn't full or ticked until it's ready.
        #expect(waiting.allSatisfy { $0.fill <= 0.9 && $0.tick == 0 })
        progress.finishedAt = start + 1
        let atFinish = progress.look(at: start + 1).fill
        #expect(abs(atFinish - waiting[2].fill) < 1e-9)
        #expect(progress.look(at: start + 2) == .init(fill: 1, tick: 1, opacity: 1))
        #expect(progress.look(at: start + 1 + ApplyProgress.ending + 0.01) == .none)
    }
}
