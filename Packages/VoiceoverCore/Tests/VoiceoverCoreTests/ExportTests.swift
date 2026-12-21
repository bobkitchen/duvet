import Foundation
import Testing
@testable import VoiceoverCore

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
        codingHistory: "A=PCM,F=48000,W=24,M=mono,T=Voiceover\r\n"
    )

    @Test func bextHasTheStandardLayout() {
        let body = info.encoded()
        #expect(body.count == BroadcastInfo.fixedSize + info.codingHistory.utf8.count)
        let b = [UInt8](body)
        #expect(String(decoding: b[0..<16], as: UTF8.self) == "Thank you, Renee")   // accent folded to ASCII
        #expect(b[16] == 0)
        #expect(String(decoding: b[256..<265], as: UTF8.self) == "Voiceover")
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

    @Test func presetsResolveToTheirFormats() {
        var s = ExportSettings()
        #expect(s.resolvedFormat == .m4a && s.resolvedEncoding == nil && s.resolvedParts == [.cleaned])
        #expect(!s.broadcastMetadata && !s.resolvedSettingsFile)

        s.preset = .editor
        s.parts = [.original, .cleaned]
        #expect(s.resolvedFormat == .wav && s.resolvedEncoding == .int24)
        #expect(s.resolvedParts == [.cleaned, .original])
        #expect(s.broadcastMetadata && s.resolvedSettingsFile)

        s.preset = .custom
        s.format = .flac
        s.encoding = .float32
        #expect(s.resolvedEncoding == .int24)                                       // FLAC holds no float
        s.format = .m4a
        #expect(s.resolvedEncoding == nil && !s.broadcastMetadata)
    }

    @Test func settingsDecodeWithMissingOrUnknownFields() throws {
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"preset":"editor","format":"mp3"}"#.utf8))
        #expect(decoded.preset == .editor)
        #expect(decoded.format == .wav)
        #expect(decoded.parts == [.cleaned])
        let s = ExportSettings()
        #expect(try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func fileNamesAreReadableAndUnique() {
        #expect(ExportNaming.fileName(takeName: "Take 3", part: .cleaned, style: .natural, fileExtension: "wav") == "Take 3 – Cleaned (Natural).wav")
        #expect(ExportNaming.fileName(takeName: "A/B: test", part: .original, style: .clean, fileExtension: "aif") == "A-B- test – Original.aif")
        #expect(ExportNaming.fileName(takeName: "  ", part: .unmastered, style: .studio, fileExtension: "flac") == "Take – Unmastered (Studio).flac")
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
        #expect(o.summary == "Natural style, medium strength, boom medium, noise medium, s sounds softened 50%, -23 LUFS")
        #expect(o.summary.unicodeScalars.allSatisfy { $0.isASCII })
    }

    // MARK: Unmastered render

    @Test func unmasteredSkipsDynamicsAndLoudness() throws {
        let take = fixtureTake()
        let start = Int(3 * rate)
        var settings = NaturalChain.Settings()
        settings.mastering = false
        let (raw, report) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: settings)
        let (mastered, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start)
        #expect(raw.count == mastered.count)
        #expect(report.limitedDB == 0)
        #expect(Loudness.truePeakDB(raw) <= -1 + 0.05)
        let lufs = Loudness.integratedLUFS(raw, sampleRate: rate)
        #expect(lufs < -18, "stays near the working level, not the −16 target: \(lufs)")
        // Uncompressed audio keeps more of its peaks relative to its loudness.
        let crest = { (x: [Float]) in Loudness.truePeakDB(x) - Loudness.integratedLUFS(x, sampleRate: rate) }
        #expect(crest(raw) > crest(mastered))
    }

    @Test func masteringDecodesAsOnWhenMissing() throws {
        let old = try JSONDecoder().decode(NaturalChain.Settings.self, from: Data("{}".utf8))
        #expect(old.mastering)
    }
}
