import Foundation
import Testing
@testable import VoiceoverCore

@Suite("Level maths")
struct LevelTests {
    @Test func fullScaleIsZeroDB() {
        #expect(Level.dBFS(fromLinear: 1) == 0)
        #expect(Level.dBFS(fromLinear: -1) == 0)
    }

    @Test func halfScaleIsAboutMinusSix() {
        #expect(abs(Level.dBFS(fromLinear: 0.5) - -6.0206) < 0.001)
    }

    @Test func silenceIsTheFloor() {
        #expect(Level.dBFS(fromLinear: 0) == Level.floorDB)
        #expect(Level.dBFS(fromLinear: 1e-9) == Level.floorDB)
    }

    @Test(arguments: [-60, -18, -6, 0, 3] as [Float])
    func roundTrip(dB: Float) {
        #expect(abs(Level.dBFS(fromLinear: Level.linear(fromDBFS: dB)) - dB) < 0.0001)
    }

    @Test func peakAndRMSOfASquareWave() {
        let samples: [Float] = [0.5, -0.5, 0.5, -0.5]
        #expect(Level.peak(of: samples) == 0.5)
        #expect(abs(Level.rms(of: samples) - 0.5) < 1e-6)
    }

    @Test func rmsOfASineIsPeakOverRootTwo() {
        let samples = (0..<4800).map { Float(sin(2 * Double.pi * 1000 * Double($0) / 48000)) }
        #expect(abs(Level.rms(of: samples) - Float(1 / 2.0.squareRoot())) < 0.001)
        #expect(abs(Level.peak(of: samples) - 1) < 0.001)
    }

    @Test func emptyBuffersAreSilent() {
        #expect(Level.peak(of: [Float]()) == 0)
        #expect(Level.rms(of: [Float]()) == 0)
    }
}

@Suite("Level zones")
struct LevelZoneTests {
    @Test(arguments: [
        (-70, LevelZone.silent),
        (-30, .tooQuiet),
        (-18, .good),
        (-12, .good),
        (-6.1, .good),
        (-6, .hot),
        (-1, .clipping),
        (0, .clipping),
    ] as [(Float, LevelZone)])
    func classification(dB: Float, zone: LevelZone) {
        #expect(LevelZone(peakDBFS: dB) == zone)
    }
}

@Suite("Meter ballistics")
struct MeterBallisticsTests {
    @Test func peakRisesInstantly() {
        var meter = MeterBallistics()
        meter.update(peak: 0.5, rms: 0.1, seconds: 0.01)
        #expect(abs(meter.peakDB - -6.02) < 0.01)
        #expect(abs(meter.heldPeakDB - -6.02) < 0.01)
    }

    @Test func peakFallsAtTheSetRate() {
        var meter = MeterBallistics()
        meter.update(peak: 1, rms: 0, seconds: 0.01)
        meter.update(peak: 0, rms: 0, seconds: 0.5)
        #expect(abs(meter.peakDB - -10) < 0.01)  // 20 dB/s for 0.5 s
    }

    @Test func holdStaysThenFalls() {
        var meter = MeterBallistics()
        meter.update(peak: Level.linear(fromDBFS: -10), rms: 0, seconds: 0.01)
        meter.update(peak: 0, rms: 0, seconds: 1.0)
        #expect(abs(meter.heldPeakDB - -10) < 0.01)  // still within 1.5 s hold
        meter.update(peak: 0, rms: 0, seconds: 1.0)
        #expect(meter.heldPeakDB < -10)  // hold expired, now falling
    }

    @Test func clipLatchesThenClears() {
        var meter = MeterBallistics()
        meter.update(peak: 1.0, rms: 0.5, seconds: 0.01)
        #expect(meter.isClipping)
        #expect(meter.zone == .clipping)
        meter.update(peak: 0.01, rms: 0.01, seconds: 2)
        #expect(meter.isClipping)
        meter.update(peak: 0.01, rms: 0.01, seconds: 2)
        #expect(!meter.isClipping)
    }

    @Test func resetClipClearsImmediately() {
        var meter = MeterBallistics()
        meter.update(peak: 1.0, rms: 0.5, seconds: 0.01)
        meter.resetClip()
        #expect(!meter.isClipping)
    }

    @Test func rmsSettlesTowardsInput() {
        var meter = MeterBallistics()
        for _ in 0..<100 { meter.update(peak: 0.5, rms: 0.25, seconds: 0.05) }
        #expect(abs(meter.rmsDB - Level.dBFS(fromLinear: 0.25)) < 0.1)
    }

    @Test func resetKeepsSettings() {
        var meter = MeterBallistics()
        meter.peakFallDBPerSecond = 40
        meter.update(peak: 1, rms: 1, seconds: 0.1)
        meter.reset()
        #expect(meter.peakDB == Level.floorDB)
        #expect(meter.peakFallDBPerSecond == 40)
    }
}
