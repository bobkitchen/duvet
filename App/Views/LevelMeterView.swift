import SwiftUI
import VoiceoverCore

/// A flat level meter from −60 to 0 dBFS with the good range shaded green.
///
/// - Solid bar: smoothed RMS (how loud it sounds), ink while the level is fine,
///   amber when hot, red when clipping.
/// - Lighter bar: peak (the loudest moments).
/// - Thin line: held peak.
struct LevelMeterView: View {
    let meter: MeterBallistics
    let isActive: Bool

    static let minDB: Float = -60
    static let ticks: [Float] = [-60, -40, -30]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            bar
            scale
        }
        .opacity(isActive ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(isActive ? "\(Int(meter.heldPeakDB.rounded())) dB peak, \(meter.zone.advice)" : "Off")
    }

    private var bar: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.flatFill)

                Rectangle()
                    .fill(Color.flatGood.opacity(0.2))
                    .frame(width: x(LevelZone.hotFromDB, width) - x(LevelZone.goodFromDB, width))
                    .offset(x: x(LevelZone.goodFromDB, width))

                if isActive {
                    Rectangle()
                        .fill(barColor.opacity(0.3))
                        .frame(width: x(meter.peakDB, width))

                    Rectangle()
                        .fill(barColor)
                        .frame(width: x(meter.rmsDB, width))

                    Rectangle()
                        .fill(barColor.opacity(0.8))
                        .frame(width: 2)
                        .offset(x: max(0, x(meter.heldPeakDB, width) - 2))
                        .opacity(meter.heldPeakDB > Self.minDB ? 1 : 0)
                }
            }
            .clipShape(.rect(cornerRadius: 3))
            .animation(.linear(duration: 0.08), value: meter)
        }
        .frame(height: 6)
    }

    private var scale: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .topLeading) {
                // The dB numbers only fit a wide meter.
                if width >= 360 {
                    ForEach(Self.ticks, id: \.self) { tick in
                        label("\(Int(tick))", color: .flatInk3)
                            .position(x: max(10, x(tick, width)), y: 7)
                    }
                }
                label(meter.isClipping ? "Too loud" : "Good level", color: meter.isClipping ? .flatRecord : .flatGood)
                    .position(x: (x(LevelZone.goodFromDB, width) + x(LevelZone.hotFromDB, width)) / 2, y: 7)
                if width >= 360 {
                    label("0 dB", color: .flatInk3)
                        .position(x: width - 14, y: 7)
                }
            }
        }
        .frame(height: 14)
    }

    private func label(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.flatCaption)
            .foregroundStyle(color)
            .monospacedDigit()
            .fixedSize()
    }

    private var barColor: Color {
        switch meter.zone {
        case .silent, .tooQuiet, .good: .flatInk
        case .hot: .flatWarn
        case .clipping: .flatRecord
        }
    }

    private func x(_ dB: Float, _ width: CGFloat) -> CGFloat {
        let clamped = min(max(dB, Self.minDB), 0)
        return CGFloat((clamped - Self.minDB) / -Self.minDB) * width
    }
}
