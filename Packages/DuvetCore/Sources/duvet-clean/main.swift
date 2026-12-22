import Foundation
import DuvetCore

// Runs the Natural chain on a WAV file, for checking the chain outside the app.
//
//   swift run -c release duvet-clean in.wav out.wav [--start-seconds 3]
//       [--high-pass Hz] [--deplosive 0|1] [--boom-cut dB] [--dynamic-boom dB]
//       [--ratio N] [--de-ess dB] [--soften-tone dB] [--tone -1…1] [--presence dB] [--target LUFS]

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> Double? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count, let value = Double(args[i + 1]) else { return nil }
    args.removeSubrange(i...(i + 1))
    return value
}
let startSeconds = option("--start-seconds") ?? 0
var settings = NaturalChain.Settings()
if let v = option("--tone") {
    var options = CleanOptions()
    options.setTone(v)
    settings = options.chainSettings
}
if let v = option("--high-pass") { settings.highPassHz = v }
if let v = option("--deplosive") { settings.deplosive = v != 0 }
if let v = option("--boom-cut") { settings.boomCutDB = v }
if let v = option("--dynamic-boom") { settings.dynamicBoomMaxDB = v }
if let v = option("--ratio") { settings.compressionRatio = v }
if let v = option("--de-ess") { settings.deEssMaxDB = v }
if let v = option("--soften-tone") { settings.harshMaxDB = v }
if let v = option("--presence") { settings.presenceDB = v }
if let v = option("--target") { settings.targetLUFS = v }
guard args.count == 2 else {
    FileHandle.standardError.write(Data("usage: duvet-clean in.wav out.wav [--start-seconds s] [options]\n(noise removal needs Core ML and runs only in the app)\n".utf8))
    exit(2)
}

do {
    let input = try WAVFile.read(URL(fileURLWithPath: args[0]))
    let clock = ContinuousClock()
    let began = clock.now
    let result = try NaturalChain.render(
        input.samples, sampleRate: input.sampleRate,
        startFrame: Int(startSeconds * input.sampleRate),
        settings: settings
    )
    let elapsed = clock.now - began
    try WAVFile.write(result.samples, sampleRate: input.sampleRate, to: URL(fileURLWithPath: args[1]))
    let r = result.report
    print(String(format: "input %.2f LUFS → output %.2f LUFS, true peak %.2f dBTP, gain %+.1f dB, limiting %.1f dB%@",
                 r.inputLUFS, r.outputLUFS, r.outputTruePeakDB, r.gainDB, r.limitedDB,
                 r.reachedTarget ? "" : " (target not reached: too quiet or too peaky)"))
    print("rendered \(String(format: "%.1f", Double(input.samples.count) / input.sampleRate)) s in \(elapsed)")
} catch {
    FileHandle.standardError.write(Data("duvet-clean: \(error)\n".utf8))
    exit(1)
}
