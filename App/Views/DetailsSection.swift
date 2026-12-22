import SwiftUI
import DuvetCore

/// How the recording came out (level, clipping, room noise, pace), the
/// result's loudness and the word check, closed until wanted. The script
/// check, when there is one, is always shown.
struct DetailsSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take
    let compare: () -> Void

    @State private var report: RecordingReport?
    @AppStorage("showsDetails") private var showsDetails = false

    private var info: CleanedInfo? { model.cleanedInfo[take.fileName] ?? nil }

    var body: some View {
        if take.scriptCheck != nil || model.checkingScript.contains(take.id) {
            SectionHeader("Script")
            ScriptCheckSection(take: take)
        }

        Hairline().padding(.top, 16)
        toggle
            .task(id: take.fileName) { await analyze() }
        if showsDetails {
            SectionHeader("Recording")
            recording

            SectionHeader("Result")
            loudness

            SectionHeader("Word check") {
                if model.isCleaned(take) {
                    Button(model.wordCheck(for: take) == nil ? "Check Words" : "Check Again") {
                        Task { await model.checkWords(take) }
                    }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                    .disabled(model.checkingWords.contains(take.id))
                    .help("Transcribe the original and the result and compare the words")
                }
            }
            words
        }
    }

    private var toggle: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { showsDetails.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(showsDetails ? 90 : 0))
                Text("Details").font(.flatLabel)
                if !showsDetails { summary }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.flatInk)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("The original's level, noise and pace, the result's loudness, and a check of the words")
        .accessibilityValue(showsDetails ? "Open" : "Closed")
    }

    /// The level in a few words, so a bad recording is seen without opening.
    private var summary: some View {
        let (text, color): (String, Color) = switch report?.advice {
        case .clipped: ("The recording is clipped", .flatRecord)
        case .hot: ("Recorded very close to clipping", .flatWarn)
        case .quiet: ("Recorded quietly", .flatWarn)
        case .good: ("Good recording level", .flatInk2)
        case nil: ("Level, loudness and word check", .flatInk2)
        }
        return Text(text).font(.flatMeta).foregroundStyle(color).lineLimit(1)
    }

    private func analyze() async {
        let url = model.url(for: take)
        let take = take
        report = await Task.detached(priority: .utility) { () -> RecordingReport? in
            guard let samples = try? CleanRenderer.readMono(url) else { return nil }
            let region = take.region(totalFrames: samples.count)
            let tone = region.roomToneFrames > 0 ? region.roomToneStart..<(region.roomToneStart + region.roomToneFrames) : nil
            return RecordingReport.analyze(samples, sampleRate: CleanRenderer.sampleRate, voice: region.start..<region.end, roomTone: tone)
        }.value
    }

    @ViewBuilder
    private var recording: some View {
        if let report {
            VStack(alignment: .leading, spacing: 0) {
                adviceRow(report)
                Hairline()
                row("Loudness", lufs(report.loudnessLUFS))
                Hairline()
                row("Loudest peak", String(format: "%.1f dBFS", report.peakDB))
                if let tone = report.roomToneDB {
                    Hairline()
                    row("Room noise", String(format: "%.0f dBFS", tone) + roomVerdict(tone))
                }
                if let pace = SpeechPace(words: transcripts.words(for: take.id), within: keptRange) {
                    Hairline()
                    row("Pace", String(format: "%.0f words a minute", pace.wordsPerMinute) + paceVerdict(pace.wordsPerMinute))
                    Hairline()
                    row("Longest pause", String(format: "%.1f s at %@", pace.longestPause, TrimSection.format(pace.longestPauseAt - take.hiddenLeadSeconds)))
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                note("Measuring the recording…")
            }
        }
    }

    private var keptRange: ClosedRange<Double> {
        let rate = CleanRenderer.sampleRate
        let duration = take.duration ?? .infinity
        let lower = max(Double(take.contentStartFrame) / rate, take.trim?.startSeconds ?? 0)
        return lower...max(lower, min(duration, take.trim?.endSeconds ?? duration))
    }

    private func adviceRow(_ report: RecordingReport) -> some View {
        let (icon, color, text): (String, Color, String) = switch report.advice {
        case .clipped(let places):
            ("exclamationmark.triangle.fill", .flatRecord,
             "Clipped in \(places == 1 ? "1 place" : "\(places) places"). Lower your mic gain; cleaning can't undo clipping.")
        case .hot:
            ("exclamationmark.triangle.fill", .flatWarn, "Very close to clipping. Lower your mic gain a little.")
        case .quiet(let raise):
            ("speaker.wave.1.fill", .flatWarn,
             "Recorded quietly. Raise your mic gain by about \(raise) dB, so cleaning needs less boost.")
        case .good:
            ("checkmark.circle.fill", .flatGood, "Good level: loud, with room to spare.")
        }
        return Label {
            Text(text).font(.flatMeta).foregroundStyle(Color.flatInk)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .padding(.vertical, 8)
    }

    private func roomVerdict(_ db: Double) -> String {
        db < -60 ? " · quiet" : db < -48 ? " · some noise" : " · noisy"
    }

    private func paceVerdict(_ wpm: Double) -> String {
        wpm < 120 ? " · unhurried" : wpm <= 170 ? " · conversational" : " · fast"
    }

    @ViewBuilder
    private var words: some View {
        if !model.isCleaned(take) {
            note("You can check the words once the recording is ready to play.")
        } else if model.checkingWords.contains(take.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                note("Checking the words…")
            }
        } else if let check = model.wordCheck(for: take) {
            if check.differences.isEmpty {
                note("All \(check.wordCount) words match the original.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(check.differences.enumerated()), id: \.offset) { index, difference in
                        if index > 0 { Hairline() }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(TrimSection.format(difference.start))
                                .font(.flatMeta)
                                .monospacedDigit()
                                .foregroundStyle(Color.flatInk3)
                            Text(describe(difference))
                                .font(.flatMeta)
                                .foregroundStyle(Color.flatInk)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                    Button("Compare to listen", systemImage: "arrow.left.arrow.right", action: compare)
                        .buttonStyle(.flatQuiet)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.top, 6)
                }
            }
        } else {
            note("Not checked yet.")
        }
    }

    private func describe(_ d: WordCheck.Difference) -> String {
        let before = d.original.joined(separator: " ")
        let after = d.cleaned.joined(separator: " ")
        switch d.kind {
        case .changed: return "“\(before)” came out as “\(after)”"
        case .missing: return "“\(before)” is missing"
        case .added: return "“\(after)” was added"
        }
    }

    @ViewBuilder
    private var loudness: some View {
        if let report = info?.report {
            VStack(alignment: .leading, spacing: 0) {
                row("Original", lufs(report.inputLUFS))
                Hairline()
                row("Result", lufs(report.outputLUFS) + (report.reachedTarget ? "" : " · under the target, so it isn't squashed"))
                Hairline()
                row("Loudest peak", String(format: "%.1f dBTP", report.outputTruePeakDB))
                Hairline()
                row("Raised by", String(format: "%.1f dB", report.gainDB))
                Hairline()
                row("Peaks limited by", String(format: "%.1f dB", report.limitedDB))
            }
        } else {
            note("You'll see how loud it comes out once the recording is ready to play.")
        }
    }

    private func lufs(_ value: Double) -> String {
        value.isFinite ? String(format: "%.1f LUFS", value) : "Silent"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.flatLabel).foregroundStyle(Color.flatInk)
            Spacer()
            Text(value).font(.flatMeta).monospacedDigit().foregroundStyle(Color.flatInk2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 8)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.flatMeta)
            .foregroundStyle(Color.flatInk2)
            .padding(.vertical, 6)
    }
}
