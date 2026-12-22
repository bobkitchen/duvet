import Testing
@testable import DuvetCore

@Suite struct WaveformWindowTests {
    @Test func startsWithEverythingShown() {
        let window = WaveformWindow(whole: 1...21)
        #expect(window.shown == 1...21)
        #expect(!window.isZoomed)
    }

    @Test func zoomKeepsThePointUnderThePointer() {
        var window = WaveformWindow(whole: 0...20)
        window.zoom(by: 2, around: 5)
        #expect(window.shown == 2.5...12.5)
        window.zoom(by: 0.1, around: 5)
        #expect(window.shown == 0...20)
    }

    @Test func zoomStopsAtTheShortest() {
        var window = WaveformWindow(whole: 0...20)
        window.zoom(by: 1000, around: 10)
        #expect(abs(window.length - WaveformWindow.shortest) < 1e-9)
        #expect(!window.canZoomIn)
    }

    @Test func panStopsAtTheEnds() {
        var window = WaveformWindow(whole: 0...20)
        window.show(5...10)
        window.pan(by: 100)
        #expect(window.shown == 15...20)
        window.pan(by: -100)
        #expect(window.shown == 0...5)
    }

    @Test func aShortEditGetsRoomAndAShortRecordingShowsWhole() {
        var window = WaveformWindow(whole: 0...600)
        window.show(edit: 100...100.2)
        #expect(window.shown.lowerBound < 98.6 && window.shown.upperBound > 101.6)
        var short = WaveformWindow(whole: 0...2)
        short.show(edit: 1...1.2)
        #expect(short.shown == 0...2)
    }

    @Test func gripsStayInsideTheirLimits() {
        let limits = 2.0...8.0
        #expect(EditGrip.start.move(4...6, by: -5, within: limits) == 2...6)
        #expect(EditGrip.end.move(4...6, by: 5, within: limits) == 4...8)
        #expect(EditGrip.all.move(4...6, by: 5, within: limits) == 6...8)
        #expect(EditGrip.all.move(4...6, by: -5, within: limits) == 2...4)
        let least = EditGrip.start.move(4...6, by: 5, within: limits)
        #expect(abs(least.lowerBound - 5.97) < 1e-9)
    }

    @Test func limitsAreTheNeighboursOrTheTrim() {
        let kept = 1.0...20.0
        #expect(EditGrip.limits(of: 5...6, among: [2...3, 9...10], kept: kept) == 3...9)
        #expect(EditGrip.limits(of: 5...6, among: [], kept: kept) == 1...20)
        // An edit partly outside the trim can still be held where it is.
        #expect(EditGrip.limits(of: 0.5...2, among: [], kept: kept) == 0.5...20)
    }
}
