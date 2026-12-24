import Foundation
import Synchronization
import DuvetCore

/// Runs the noise removers on a take once and keeps what they made, so a
/// slider only re-mixes it near-instantly. The signal processing is in
/// DuvetCore's `VoiceSplit`; this class runs the models and remembers the
/// last few results. The slow model's result is also kept on disk, so a
/// take opened again another day is ready in a moment.
final class VoiceSplitter: Sendable {
    static let shared = VoiceSplitter()

    /// At most this many takes, and this many samples (about 20 minutes) in
    /// all: a long take is kept alone. The one in use always stays.
    static let keep = 2
    static let keepSamples = 20 * 60 * 48_000

    /// How many of the oldest to drop, given the sample counts, oldest first.
    static func excess(_ counts: [Int]) -> Int {
        var total = 0, kept = 0
        for count in counts.reversed() {
            total += count
            if kept > 0, kept >= keep || total > keepSamples { break }
            kept += 1
        }
        return counts.count - kept
    }

    /// Lets go of what's kept in memory when the Mac runs short of it.
    private let pressure: any DispatchSourceMemoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init() {
        pressure.setEventHandler { [weak self] in
            self?.analyses.withLock { $0.entries.removeAll() }
            self?.denoised.withLock { $0.entries.removeAll() }
        }
        pressure.activate()
    }

    enum SplitError: LocalizedError {
        case modelMissing

        var errorDescription: String? {
            "The full cleaning needs a one-time download. Get it under Sound."
        }
    }

    private struct Entry<Value: Sendable>: Sendable {
        let key: Key
        let value: Value
    }

    fileprivate struct Key: Equatable, Sendable {
        let count: Int
        let hash: UInt64
    }

    private struct Cache<Value: Sendable>: Sendable {
        var entries: [Entry<Value>] = []

        mutating func value(for key: Key) -> Value? {
            guard let i = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries.remove(at: i)
            entries.append(entry)
            return entry.value
        }

        mutating func add(_ value: Value, for key: Key) {
            entries.removeAll { $0.key == key }
            entries.append(Entry(key: key, value: value))
            entries.removeFirst(VoiceSplitter.excess(entries.map(\.key.count)))
        }
    }

    private struct Engine: ~Copyable {
        var reuse: ReuseEngine?
    }

    private let analyses = Mutex(Cache<VoiceSplit.Analysis>())
    private let denoised = Mutex(Cache<[Float]>())
    private let timings = Mutex("")
    /// Held while the slow model runs, so the same take is never split twice
    /// at once. The caches have their own locks: a slider can still re-mix
    /// one take while another is being split.
    private let engine = Mutex(Engine())
    /// The same for the quick noise remover.
    private let denoising = Mutex(())

    /// How long the last split's steps took, for the self-test.
    var lastTimings: String { timings.withLock { $0 } }

    /// True if `samples` (as the denoiser gets them) are already split, or
    /// can be in a moment.
    func isReady(for samples: [Float], owner: UUID? = nil) -> Bool {
        let key = Self.key(samples)
        return analyses.withLock { $0.value(for: key) != nil } || SplitStore.has(key.name(owner), count: key.count)
    }

    /// Deletes what's saved on disk for a deleted take.
    static func forget(_ owner: UUID) { SplitStore.remove { $0 == owner } }

    /// Deletes what's saved for takes that are gone.
    static func forgetAll(except kept: Set<UUID>) { SplitStore.remove { $0.map { !kept.contains($0) } ?? false } }

    /// The split of `samples`, from the cache or by running both models.
    /// `owner` is the take they're from, so the saved result goes with it.
    func analysis(for samples: [Float], owner: UUID? = nil) throws -> VoiceSplit.Analysis {
        let key = Self.key(samples), name = key.name(owner)
        if let known = analyses.withLock({ $0.value(for: key) }) { return known }
        let start = Date()
        // A saved result doesn't wait for the model, which may be busy with
        // another take for a minute or more.
        let voiceOnly = try SplitStore.read(name, count: key.count) ?? engine.withLock { engine in
            // Another caller may have split it while this one waited.
            if let saved = SplitStore.read(name, count: key.count) { return saved }
            guard CleanModel.isInstalled else { throw SplitError.modelMissing }
            let reuse = try engine.reuse ?? ReuseEngine(weightsURL: CleanModel.weightsURL)
            engine.reuse = reuse
            let model: ReUse.Model = { magnitude, phase, frames, bins in
                try reuse.run(magnitude: magnitude, phase: phase, frames: frames, bins: bins)
            }
            let voiceOnly = try ReUse.enhance(samples, sampleRate: CleanRenderer.sampleRate, model: model)
            SplitStore.write(voiceOnly, name: name)
            return voiceOnly
        }
        let noiseRemoved = try noiseRemoved(from: samples)
        let modelSeconds = Date().timeIntervalSince(start)
        let maskStart = Date()
        let analysis = VoiceSplit.analyze(original: samples, noiseRemoved: noiseRemoved, voiceOnly: voiceOnly)
        timings.withLock {
            $0 = String(format: "models %.2f s, masks %.2f s", modelSeconds, Date().timeIntervalSince(maskStart))
        }
        analyses.withLock { $0.add(analysis, for: key) }
        return analysis
    }

    /// `samples` with all the noise DeepFilterNet can find taken out, from
    /// the cache or by running it (about four seconds a minute).
    func noiseRemoved(from samples: [Float]) throws -> [Float] {
        let key = Self.key(samples)
        if let known = denoised.withLock({ $0.value(for: key) }) { return known }
        guard let url = NoiseRemover.modelURL else { throw NoiseRemover.NoiseRemoverError.unexpectedOutput }
        return try denoising.withLock { _ in
            if let known = denoised.withLock({ $0.value(for: key) }) { return known }
            let result = try NoiseRemover.denoise(samples, attenuationLimitDB: .infinity, modelURL: url)
            denoised.withLock { $0.add(result, for: key) }
            return result
        }
    }

    /// A denoiser for `NaturalChain.render` with the levels in `options`.
    func denoiser(options: CleanOptions, owner: UUID? = nil) -> NaturalChain.Denoiser {
        if options.style == .clean {
            let gains = options.mix.renderGains
            return { [self] samples, _ in VoiceSplit.mix(try analysis(for: samples, owner: owner), gains: gains) }
        }
        // DeepFilterNet's own limit blends the original back in, so blending
        // its full result gives the same sound without running it again.
        return { [self] samples, limitDB in
            let clean = try noiseRemoved(from: samples)
            guard clean.count == samples.count, limitDB.isFinite else { return clean }
            let kept = Float(pow(10, -abs(limitDB) / 20))
            var out = clean
            out.withUnsafeMutableBufferPointer { out in
                samples.withUnsafeBufferPointer { original in
                    for i in out.indices { out[i] = out[i] * (1 - kept) + original[i] * kept }
                }
            }
            return out
        }
    }

    /// FNV-1a over every sample's bits: cheap next to the models, and any
    /// change to the take or the chain's input gives a new key.
    private static func key(_ samples: [Float]) -> Key {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        samples.withUnsafeBufferPointer { buffer in
            for x in buffer {
                hash = (hash ^ UInt64(x.bitPattern)) &* 0x0000_0100_0000_01b3
            }
        }
        return Key(count: samples.count, hash: hash)
    }
}

fileprivate extension VoiceSplitter.Key {
    /// The file name of its saved result: a new model gives a new name.
    /// Starts with the take it's from, so it can be deleted with it.
    func name(_ owner: UUID?) -> String {
        "\(owner?.uuidString ?? "none")_\(CleanModel.spec.revision.prefix(8))-\(count)-\(String(hash, radix: 16))"
    }
}

/// The slow model's results on disk, in the app's Caches folder: macOS may
/// clear them, and then the model just runs again.
private enum SplitStore {
    static let maxBytes = 500_000_000
    static let maxAge: TimeInterval = 30 * 24 * 3600

    static let folder = URL.cachesDirectory.appendingPathComponent("Splits", isDirectory: true)

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name + ".f32") }

    static func has(_ name: String, count: Int) -> Bool {
        // Results saved before their names said which take they're from.
        if let mark = name.firstIndex(of: "_"), !FileManager.default.fileExists(atPath: url(name).path) {
            try? FileManager.default.moveItem(at: url(String(name[name.index(after: mark)...])), to: url(name))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url(name).path))?[.size] as? Int
        return size == count * MemoryLayout<Float>.size
    }

    static func read(_ name: String, count: Int) -> [Float]? {
        guard has(name, count: count), let data = try? Data(contentsOf: url(name)) else { return nil }
        // Used again, so it's kept longer.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url(name).path)
        return [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            _ = data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer))
            initialized = count
        }
    }

    static func write(_ samples: [Float], name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? samples.withUnsafeBytes { Data($0) }.write(to: url(name), options: .atomic)
        prune()
    }

    /// Deletes the results whose take matches; nil for one that names none.
    static func remove(where matches: (UUID?) -> Bool) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let owner = name.split(separator: "_").first.flatMap { UUID(uuidString: String($0)) }
            if matches(owner) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
    }

    /// Drops results not used for a month, then the oldest past the limit.
    static func prune() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .map { url -> (url: URL, date: Date, size: Int) in
                let values = try? url.resourceValues(forKeys: keys)
                return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }
        var total = 0
        for (index, file) in files.enumerated() {
            total += file.size
            if index > 0, total > maxBytes || Date().timeIntervalSince(file.date) > maxAge {
                try? FileManager.default.removeItem(at: file.url)
            }
        }
    }
}
