import SwiftUI
import VoiceoverCore

/// Horizontal level meter from −60 to 0 dBFS with the target zone marked.
///
/// - Solid bar: smoothed RMS (how loud it sounds).
/// - Lighter bar: peak (the loudest moments).
/// - Thin line: held peak.
/// - Light at the right: clip warning, held for a few seconds.
struct LevelMeterView: View {
    let meter: MeterBallistics
    let isActive: Bool

    static let minDB: Float = -60
    static let ticks: [Float] = [-60, -40, -30, LevelZone.goodFromDB, LevelZone.hotFromDB, 0]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                bar
                clipLight
            }
            scale
        }
        .opacity(isActive ? 1 : 0.45)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(isActive ? "\(Int(meter.heldPeakDB.rounded())) dB peak, \(meter.zone.advice)" : "Off")
    }

    private var bar: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.quaternary)

                // Target zone.
                Rectangle()
                    .fill(.green.opacity(0.18))
                    .frame(width: x(LevelZone.hotFromDB, width) - x(LevelZone.goodFromDB, width))
                    .offset(x: x(LevelZone.goodFromDB, width))

                Rectangle()
                    .fill(barColor.opacity(0.45))
                    .frame(width: x(meter.peakDB, width))

                Rectangle()
                    .fill(barColor)
                    .frame(width: x(meter.rmsDB, width))

                Rectangle()
                    .fill(Color.primary.opacity(0.7))
                    .frame(width: 2)
                    .offset(x: max(0, x(meter.heldPeakDB, width) - 2))
                    .opacity(meter.heldPeakDB > Self.minDB ? 1 : 0)
            }
            .clipShape(.rect(cornerRadius: 4))
            .animation(.linear(duration: 0.08), value: meter)
        }
        .frame(height: 14)
    }

    private var clipLight: some View {
        Circle()
            .fill(meter.isClipping ? Color.red : Color.secondary.opacity(0.25))
            .frame(width: 12, height: 12)
            .help("Lights when the input gets too close to full scale")
    }

    private var scale: some View {
        GeometryReader { geometry in
            ForEach(Self.ticks, id: \.self) { tick in
                Text(tick == 0 ? "0" : "\(Int(tick))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .position(x: x(tick, geometry.size.width), y: 6)
            }
        }
        .frame(height: 12)
        .padding(.trailing, 20)
    }

    private var barColor: Color {
        switch meter.zone {
        case .silent, .tooQuiet: .blue
        case .good: .green
        case .hot: .orange
        case .clipping: .red
        }
    }

    private func x(_ dB: Float, _ width: CGFloat) -> CGFloat {
        let clamped = min(max(dB, Self.minDB), 0)
        return CGFloat((clamped - Self.minDB) / -Self.minDB) * width
    }
}
