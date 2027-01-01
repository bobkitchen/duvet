import Foundation
import Testing
@testable import DuvetCore

@Suite("Export")
struct ExportTests {
    let tone: [Float] = (0..<4_800).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 48_000)) }

    // MARK: WAV

    @Test func integerWAVsRoundTripWithinOneStep() throws {
        for (encoding, step) in [(PCMEncoding.int16, 2.0 / 32_768), (.int24, 1.0 / 8_388_608)] {
            let data = WAVFile.encode(tone, sampleRate: 48_000, encoding: encoding)
            let audio = try WAVFile.decode(data)
            #expect(audio.sampleRate == 48_000 && audio.channelCount == 1)
            #expect(audio.samples.count == tone.count)
            let worst = zip(audio.samples, tone).map { abs(Double($0) - Double($1)) }.max() ?? 1
            #expect(worst <= step + 1e-9, "\(encoding): \(worst)")
            #expect(data.count == 44 + tone.count * encoding.bytesPerSample)
        }
    }

    @Test func floatWAVIsUnchangedByTheNewWriter() throws {
        #expect(WAVFile.encode(tone, sampleRate: 48_000) == WAVFile.encode(tone, sampleRate: 48_000, encoding: .float32))
        let back = try WAVFile.decode(WAVFile.encode(tone, sampleRate: 48_000)).samples
        #expect(back == tone)
    }

    @Test func integerSamplesClipAtFullScale() throws {
        let loud: [Float] = [2, -2, 1, -1]
        let back = try WAVFile.decode(WAVFile.encode(loud, sampleRate: 48_000, encoding: .int24)).samples
        #expect(back[0] < 1 && back[0] > 0.9999)
        #expect(back[1] == -1)
    }

    @Test func sixteenBitDitherIsRepeatable() {
        #expect(WAVFile.encode(tone, sampleRate: 48_000, encoding: .int16) == WAVFile.encode(tone, sampleRate: 48_000, encoding: .int16))
    }

    // MARK: Broadcast WAV

    let info = BroadcastInfo(
        description: "Thank you, Renée", originatorReference: "take-3",
        originationDate: "2026-12-19", originationTime: "11:42:03", timeReference: 1 << 33 | 7,
        codingHistory: "A=PCM,F=48000,W=24,M=mono,T=Duvet\r\n"
    )

    @Test func bextHasTheStandardLayout() {
        let body = info.encoded()
        #expect(body.count == BroadcastInfo.fixedSize + info.codingHistory.utf8.count)
        let b = [UInt8](body)
        #expect(String(decoding: b[0..<16], as: UTF8.self) == "Thank you, Renee")   // accent folded to ASCII
        #expect(b[16] == 0)
        #expect(String(decoding: b[256..<261], as: UTF8.self) == "Duvet")
        #expect(String(decoding: b[320..<330], as: UTF8.self) == "2026-12-19")
        #expect(String(decoding: b[330..<338], as: UTF8.self) == "11:42:03")
        #expect(b[338] == 7 && b[342] == 2)                                         // time reference, low then high
        #expect(b[346] == 1 && b[347] == 0)                                         // version 1
    }

    @Test func broadcastWAVRoundTripsAndStillReads() throws {
        let data = WAVFile.encode(tone, sampleRate: 48_000, encoding: .int24, broadcast: info)
        let audio = try WAVFile.decode(data)
        #expect(audio.samples.count == tone.count)
        var expected = info
        expected.description = "Thank you, Renee"
        #expect(audio.broadcast == expected)
        // The bext chunk sits between fmt and data, with an even size.
        let b = [UInt8](data)
        #expect(String(decoding: b[36..<40], as: UTF8.self) == "bext")
        let size = Int(b[40]) | Int(b[41]) << 8
        #expect(String(decoding: b[(44 + size + (size & 1))...].prefix(4), as: UTF8.self) == "data")
    }

    @Test func oddSizedBextIsPadded() throws {
        var odd = info
        odd.codingHistory = "A=PCM\r\n"                                          // 7 bytes: odd total
        let data = WAVFile.encode(tone, sampleRate: 48_000, encoding: .int16, broadcast: odd)
        #expect(data.count % 2 == 0)
        let history = try WAVFile.decode(data).broadcast?.codingHistory
        #expect(history == "A=PCM\r\n")
    }

    @Test func broadcastDatesComeFromTheTimeZone() throws {
        let date = Date(timeIntervalSince1970: 1_766_144_523)                       // 2025-12-19 11:42:03 UTC
        let utc = BroadcastInfo(description: "x", date: date, timeZone: try #require(TimeZone(identifier: "UTC")))
        #expect(utc.originationDate == "2025-12-19" && utc.originationTime == "11:42:03")
    }

    // MARK: AIFF

    @Test func aiffHasTheStandardLayout() throws {
        let data = try AIFFFile.encode(tone, sampleRate: 48_000, encoding: .int24)
        let b = [UInt8](data)
        #expect(String(decoding: b[0..<4], as: UTF8.self) == "FORM")
        #expect(String(decoding: b[8..<12], as: UTF8.self) == "AIFF")
        #expect(String(decoding: b[12..<16], as: UTF8.self) == "COMM")
        #expect(Array(b[20..<22]) == [0, 1])                                       // mono
        #expect(Int(b[22]) << 24 | Int(b[23]) << 16 | Int(b[24]) << 8 | Int(b[25]) == tone.count)
        #expect(Array(b[26..<28]) == [0, 24])
        #expect(Array(b[28..<38]) == [0x40, 0x0E, 0xBB, 0x80, 0, 0, 0, 0, 0, 0])    // 48 000 Hz
        #expect(String(decoding: b[38..<42], as: UTF8.self) == "SSND")
        let formSize = Int(b[4]) << 24 | Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
        #expect(formSize + 8 == data.count)
        #expect(data.count == 54 + tone.count * 3)
        // First samples, big-endian: the tone starts at zero and rises.
        let second = Int32(bitPattern: UInt32(b[57]) << 24 | UInt32(b[58]) << 16 | UInt32(b[59]) << 8) >> 8
        #expect(second == PCMQuantizer.int24([tone[1]])[0])
    }

    @Test func aiffRejectsFloatAndPadsOddData() throws {
        #expect(throws: AIFFFile.AIFFError.unsupportedEncoding) { try AIFFFile.encode(tone, sampleRate: 48_000, encoding: .float32) }
        let odd = try AIFFFile.encode([0.1, 0.2, 0.3], sampleRate: 44_100, encoding: .int24)
        #expect(odd.count % 2 == 0)
        #expect(Array(AIFFFile.extended80(44_100)) == [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])
    }

    // MARK: Settings and names

    @Test func whereItGoesDecidesTheRest() {
        var s = ExportSettings()
        #expect(s.format == .m4a && s.encoding == nil && s.parts == [.cleaned])
        #expect(!s.broadcastMetadata && s.choices.loudness == nil && !s.isCustomised)

        s.preset = .editor
        #expect(s.format == .wav && s.encoding == .int24 && s.parts == [.cleaned])
        #expect(s.broadcastMetadata && s.choices.loudness == .broadcast && !s.isCustomised)
    }

    @Test func optionsAreKeptForEachPlace() {
        var s = ExportSettings()
        s.preset = .editor
        s.choices.format = .flac
        s.choices.encoding = .float32
        s.choices.parts = [.original, .cleaned]
        #expect(s.encoding == .int24)                                       // FLAC holds no float
        #expect(s.parts == [.cleaned, .original])
        #expect(s.isCustomised)

        s.preset = .send
        #expect(s.format == .m4a && !s.isCustomised)

        s.preset = .editor
        #expect(s.format == .flac)
        s.resetChoices()
        #expect(s.format == .wav && !s.isCustomised)
    }

    @Test func settingsRoundTrip() throws {
        var s = ExportSettings()
        s.preset = .editor
        s.choices.loudness = nil
        s.choices.parts = [.stems]
        #expect(try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func settingsFromBeforeOptionsStillLoad() throws {
        func decode(_ json: String) throws -> ExportSettings {
            try JSONDecoder().decode(ExportSettings.self, from: Data(json.utf8))
        }
        let editor = try decode(#"{"preset":"editor","format":"mp3","parts":["cleaned","original"],"settingsFile":true}"#)
        #expect(editor.preset == .editor && editor.format == .wav && editor.parts == [.cleaned, .original])
        #expect(!editor.choices.settingsFile && editor.choices.loudness == .broadcast)

        let custom = try decode(#"{"preset":"custom","format":"alac","encoding":"int16","parts":["unmastered"],"settingsFile":true}"#)
        #expect(custom.preset == .editor && custom.format == .alac && custom.encoding == .int16)
        #expect(custom.parts == [.unmastered] && custom.choices.settingsFile && custom.choices.loudness == nil)

        #expect(try decode("{}") == ExportSettings())
    }

    @Test func fileNamesAreReadableAndUnique() {
        #expect(ExportNaming.fileName(takeName: "Take 3", part: .cleaned, fileExtension: "wav") == "Take 3.wav")
        #expect(ExportNaming.fileName(takeName: "A/B: test", part: .original, fileExtension: "aif") == "A-B- test – Original.aif")
        #expect(ExportNaming.fileName(takeName: "  ", part: .unmastered, fileExtension: "flac") == "Recording – Before Loudness.flac")
        #expect(ExportNaming.stemFileName(takeName: "Take 3", stem: .voice) == "Take 3 – Stem 2 Voice.wav")
        let existing: Set = ["Take 3 – Original.wav", "take 3 – original 2.WAV"]
        #expect(ExportNaming.unique("Take 3 – Original.wav", existing: existing) == "Take 3 – Original 3.wav")
        #expect(ExportNaming.unique("New.wav", existing: existing) == "New.wav")
    }

    @Test func everyFormatHasAnExtensionAndSensibleDepths() {
        for format in ExportFormat.allCases {
            #expect(!format.fileExtension.isEmpty)
            #expect(format.encodings.allSatisfy { $0 != .float32 } || format == .wav)
        }
    }

    // MARK: Options

    @Test func broadcastLoudnessAndSummary() {
        var o = CleanOptions()
        o.loudness = .broadcast
        #expect(o.chainSettings.targetLUFS == -23)
        #expect(o.summary == "Natural style, volume left uneven, boom off, noise -24 dB, s sounds left, harsh tone left, -23 LUFS")
        #expect(o.summary.unicodeScalars.allSatisfy { $0.isASCII })
    }

    // MARK: Unmastered render

    @Test func unmasteredSkipsDynamicsAndLoudness() throws {
        let take = fixtureTake()
        let start = Int(3 * rate)
        var evened = NaturalChain.Settings()
        evened.compressionRatio = 2.5
        var settings = evened
        settings.mastering = false
        let (raw, report) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: settings)
        let (mastered, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: evened)
        #expect(raw.count == mastered.count)
        #expect(report.limitedDB == 0)
        #expect(Loudness.truePeakDB(raw) <= -1 + 0.05)
        let lufs = Loudness.integratedLUFS(raw, sampleRate: rate)
        #expect(lufs < -18, "stays near the working level, not the −16 target: \(lufs)")

        // Quiet and loud passages stay further apart without compression.
        let uneven = fixtureTake(level: 0.04) + fixtureTake(level: 0.2, roomToneSeconds: 0)
        let (rawUneven, _) = try NaturalChain.render(uneven, sampleRate: rate, startFrame: start, settings: settings)
        let (masteredUneven, _) = try NaturalChain.render(uneven, sampleRate: rate, startFrame: start, settings: evened)
        let gap = { (x: [Float]) in
            Loudness.integratedLUFS(Array(x.suffix(x.count / 2)), sampleRate: rate)
                - Loudness.integratedLUFS(Array(x.prefix(x.count / 2)), sampleRate: rate)
        }
        #expect(gap(rawUneven) > gap(masteredUneven) + 1, "\(gap(rawUneven)) and \(gap(masteredUneven))")
    }

    @Test func masteringDecodesAsOnWhenMissing() throws {
        let old = try JSONDecoder().decode(NaturalChain.Settings.self, from: Data("{}".utf8))
        #expect(old.mastering)
    }
}
