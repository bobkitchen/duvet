import Foundation
import Testing
@testable import VoiceoverCore

@Suite("Import and trim")
struct ImportTrimTests {
    let rate = 48_000.0

    func noise(_ seconds: Double, level: Float = 0.001) -> [Float] {
        var g = SystemRandomNumberGenerator()
        return (0..<Int(seconds * rate)).map { _ in Float.random(in: -level...level, using: &g) }
    }

    func tone(_ seconds: Double, level: Double = 0.3) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(level * sin(2 * .pi * 220 * Double($0) / rate)) }
    }

    // MARK: Regions

    @Test func recordedTakesKeepTheirRoomToneInFront() {
        var take = Take(name: "Take 1", fileName: "a.wav", createdAt: .now,
                        roomTone: RoomTone(frameCount: 300, sampleRate: 100))
        #expect(take.region(totalFrames: 1_000) == TakeRegion(roomToneFrames: 300, start: 300, end: 1_000))
        take.trim = TakeTrim(startFrame: 400, endFrame: 900, sampleRate: 100)
        let region = take.region(totalFrames: 1_000)
        #expect(region == TakeRegion(roomToneFrames: 300, start: 400, end: 900))
        let samples = (0..<1_000).map(Float.init)
        let input = region.chainInput(samples)
        #expect(input.count == 300 + 500)
        #expect(input[299] == 299 && input[300] == 400 && input.last == 899)
        #expect(region.voice(samples).first == 400 && region.voice(samples).count == 500)
    }

    @Test func aTrimIntoTheRoomToneStartsAfterIt() {
        var take = Take(name: "T", fileName: "a.wav", createdAt: .now, roomTone: RoomTone(frameCount: 300, sampleRate: 100))
        take.trim = TakeTrim(startFrame: 100, endFrame: 5_000, sampleRate: 100)
        #expect(take.region(totalFrames: 1_000) == TakeRegion(roomToneFrames: 300, start: 300, end: 1_000))
    }

    @Test func importsLearnFromTheirQuietStretchAndKeepEverything() {
        var take = Take(name: "Imported", fileName: "b.wav", createdAt: .now,
                        roomTone: RoomTone(startFrame: 500, frameCount: 100, sampleRate: 100), importedFrom: "b.m4a")
        #expect(take.isImported && take.contentStartFrame == 0)
        let samples = (0..<1_000).map(Float.init)
        var region = take.region(totalFrames: 1_000)
        #expect(region == TakeRegion(roomToneStart: 500, roomToneFrames: 100, start: 0, end: 1_000))
        var input = region.chainInput(samples)
        #expect(input.count == 1_100 && input[0] == 500 && input[99] == 599 && input[100] == 0)
        take.trim = TakeTrim(startFrame: 50, endFrame: 950, sampleRate: 100)
        region = take.region(totalFrames: 1_000)
        input = region.chainInput(samples)
        #expect(input[100] == 50 && input.last == 949 && region.voiceFrames == 900)
        // No quiet stretch: nothing in front.
        take.roomTone = nil
        #expect(take.region(totalFrames: 1_000).chainInput(samples).first == 50)
    }

    @Test func oldIndexEntriesDecodeWithoutTheNewFields() throws {
        let json = #"[{"id":"9C3A9F38-1B6C-4F0E-9B39-3C3C8A1B2D11","name":"Take 1","fileName":"x.wav","createdAt":"2026-12-19T11:42:03Z"}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let takes = try decoder.decode([Take].self, from: Data(json.utf8))
        #expect(takes.first?.trim == nil && takes.first?.importedFrom == nil)
    }

    @Test func importedNamesComeFromTheFile() {
        #expect(TakeNaming.importedName(fileName: "Margaret thank you.m4a") == "Margaret thank you")
        #expect(TakeNaming.importedName(fileName: "   .wav") == "Imported")
    }

    // MARK: Store

    @Test func storeKeepsImportsAndTrims() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportTrim-\(UUID().uuidString)")
        let store = TakeStore(folder: folder, timeZone: TimeZone(identifier: "UTC")!)
        let date = Date(timeIntervalSince1970: 1_797_680_523)
        let url = try store.prepareImport(name: "Margaret", at: date)
        #expect(url.lastPathComponent == "2026-12-19 11.42.03 Margaret.wav")
        try Data([0, 1]).write(to: url)
        let added = try store.add(name: "Margaret", url: url, createdAt: date, duration: 2, roomTone: nil, importedFrom: "Margaret.mp3")
        let trim = TakeTrim(startFrame: 10, endFrame: 20, sampleRate: 48_000)
        try store.setTrim(added, to: trim)
        let listed = try #require(try store.list().first)
        #expect(listed.importedFrom == "Margaret.mp3" && listed.trim == trim)
        // A second import of the same name gets its own file.
        #expect(try store.prepareImport(name: "Margaret", at: date).lastPathComponent == "2026-12-19 11.42.03 Margaret 2.wav")
        try store.setTrim(listed, to: nil)
        #expect(try store.list().first?.trim == nil)
        // Renaming keeps the trim and the import.
        try store.setTrim(listed, to: trim)
        let renamed = try store.rename(try #require(try store.list().first), to: "Thanks")
        #expect(renamed.trim == trim && renamed.isImported)
    }

    // MARK: Quiet stretch

    @Test func findsTheQuietPartOfAnImport() throws {
        let file = tone(2) + noise(1.5) + tone(2)
        let quiet = try #require(Silence.quietestStretch(file, sampleRate: rate))
        #expect(quiet.startSeconds >= 1.95 && quiet.startSeconds <= 2.1, "\(quiet.startSeconds)")
        #expect(quiet.durationSeconds >= 1.3 && quiet.durationSeconds <= 1.6, "\(quiet.durationSeconds)")
        #expect(quiet.isUsable == false)                        // under 2.4 s: not a full room tone
    }

    @Test func noQuietStretchInConstantSound() {
        #expect(Silence.quietestStretch(tone(4), sampleRate: rate) == nil)
        #expect(Silence.quietestStretch(tone(0.2), sampleRate: rate) == nil)
    }

    // MARK: Trim silence

    @Test func trimSilenceKeepsTheVoiceAndHandles() throws {
        let file = noise(1.2) + tone(2) + noise(0.8)
        let trim = try #require(Silence.voicedBounds(file, sampleRate: rate))
        #expect(abs(trim.startSeconds - 0.9) < 0.05, "\(trim.startSeconds)")
        #expect(abs(trim.endSeconds - 3.5) < 0.05, "\(trim.endSeconds)")
    }

    @Test func trimSilenceStaysInsideTheGivenRange() throws {
        let file = noise(3) + tone(1) + noise(1)
        let trim = try #require(Silence.voicedBounds(file, sampleRate: rate, from: Int(3 * rate), to: Int(4.2 * rate)))
        #expect(trim.startFrame == Int64(3 * rate))             // handle clipped at the room tone
        #expect(trim.endFrame == Int64(4.2 * rate))             // and at the end of the range
    }

    @Test func trimSilenceIgnoresAClickAndFlatFiles() {
        var file = noise(1) + tone(1) + noise(1)
        file[Int(0.3 * rate)] = 0.9                              // one-sample click before the voice
        let trim = Silence.voicedBounds(file, sampleRate: rate)
        #expect(trim.map { abs($0.startSeconds - 0.7) < 0.05 } == true)
        #expect(Silence.voicedBounds(noise(2), sampleRate: rate) == nil)
    }

    // MARK: Mono

    @Test func foldingDropsASilentSideAndAveragesTheRest() {
        let left: [Float] = [0.5, -0.5, 0.5, -0.5]
        #expect(Silence.foldToMono([left, [0, 0, 0, 0]]) == left)
        #expect(Silence.foldToMono([left, left.map { $0 * 0.5 }]) == [0.375, -0.375, 0.375, -0.375])
        #expect(Silence.foldToMono([left]) == left)
        #expect(Silence.foldToMono([]).isEmpty)
    }
}
