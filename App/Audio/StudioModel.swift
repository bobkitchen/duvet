import CoreML
import CryptoKit
import Foundation
import Observation

/// The Studio style's model (Sidon v0.1, Core ML, 8-bit predictor), about
/// 430 MB, which is too big to ship inside the app. It's downloaded on first
/// use from a fixed commit of the Core ML conversion on Hugging Face, every
/// file is checked against its SHA-256, and the models are compiled for this
/// Mac and kept in Application Support.
@MainActor @Observable
final class StudioModel {
    enum State: Equatable {
        case notInstalled
        /// Fraction of bytes downloaded, 0–1.
        case downloading(Double)
        case installing
        case ready
        case failed(String)
    }

    private(set) var state: State = .notInstalled

    /// Where the compiled models live once installed.
    nonisolated static let folder: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Models", isDirectory: true)
        .appendingPathComponent("Sidon-v0.1-int8", isDirectory: true)
    nonisolated static var predictorURL: URL { folder.appendingPathComponent("Sidon-Predictor.mlmodelc") }
    nonisolated static var vocoderURL: URL { folder.appendingPathComponent("Sidon-Vocoder.mlmodelc") }

    /// The Hugging Face repository and the commit everything is pinned to.
    nonisolated static let repository = "aufklarer/Sidon-CoreML"
    nonisolated static let revision = "2114fb771ebce9ae929b8cb93c08e75b7d149901"

    struct RemoteFile: Sendable {
        let path: String
        let size: Int64
        let sha256: String
    }

    nonisolated static let files: [RemoteFile] = [
        RemoteFile(path: "int8/Sidon-Predictor.mlpackage/Manifest.json", size: 617,
                   sha256: "f2e37ab5f369000a069c16e686624621b519840695b147af0dd28d2cac8debeb"),
        RemoteFile(path: "int8/Sidon-Predictor.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 223_879,
                   sha256: "b445bce0306ba322e84e130ff2c91eea8765ae95c5af26272c6e26e6a7bb4300"),
        RemoteFile(path: "int8/Sidon-Predictor.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 321_345_536,
                   sha256: "1cd544698e71d13d29701ee2ce8a61a85f19797081e16184c5ae27a04bea9f17"),
        RemoteFile(path: "int8/Sidon-Vocoder.mlpackage/Manifest.json", size: 617,
                   sha256: "523ea654bb5dd2dc61120c8fa18d135473bf32fc2f991f97f340d9076acd85a1"),
        RemoteFile(path: "int8/Sidon-Vocoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 97_258,
                   sha256: "a124270a84d3570575e43d66260600526f92b8a80f49eead3e8053e4a6ec407d"),
        RemoteFile(path: "int8/Sidon-Vocoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 104_899_040,
                   sha256: "90bb3483aa8fec62a366eac787936b7699f31d13b3a629b6ec1b84bd678c4f25"),
    ]

    nonisolated static var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    enum InstallError: LocalizedError {
        case badResponse(String)
        case checksumMismatch(String)

        var errorDescription: String? {
            switch self {
            case .badResponse(let file): "The download of \(file) failed."
            case .checksumMismatch(let file): "\(file) didn't match its checksum, so it wasn't used."
            }
        }
    }

    private var task: Task<Void, Never>?

    init() {
        refresh()
    }

    var isReady: Bool { state == .ready }

    /// Rechecks the disk, unless a download is running.
    func refresh() {
        guard task == nil else { return }
        state = Self.isInstalled ? .ready : .notInstalled
    }

    nonisolated static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: predictorURL.path) && fm.fileExists(atPath: vocoderURL.path)
    }

    func install() {
        guard task == nil, state != .ready else { return }
        state = .downloading(0)
        task = Task { [weak self] in
            do {
                try await Self.downloadAndInstall { fraction in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.state = fraction >= 1 ? .installing : .downloading(fraction)
                    }
                }
                self?.task = nil
                self?.refresh()
            } catch is CancellationError {
                self?.task = nil
                self?.state = .notInstalled
            } catch {
                self?.task = nil
                self?.state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Removes the installed model (from the settings panel).
    func remove() {
        cancel()
        try? FileManager.default.removeItem(at: Self.folder)
        refresh()
    }

    // MARK: Downloading

    private nonisolated static func downloadAndInstall(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("Sidon-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        var done: Int64 = 0
        let total = totalBytes
        for file in files {
            try Task.checkCancellation()
            let remote = URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
            let base = done
            let (downloaded, response) = try await download(remote) { written in
                progress(min(Double(base + written) / Double(total), 0.999))
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw InstallError.badResponse((file.path as NSString).lastPathComponent)
            }
            guard try sha256(of: downloaded) == file.sha256 else {
                throw InstallError.checksumMismatch((file.path as NSString).lastPathComponent)
            }
            let target = staging.appendingPathComponent(file.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: downloaded, to: target)
            done += file.size
            progress(min(Double(done) / Double(total), 0.999))
        }
        progress(1)

        // Compile each package for this Mac, then move the results into place.
        let compiledFolder = staging.appendingPathComponent("compiled", isDirectory: true)
        try fm.createDirectory(at: compiledFolder, withIntermediateDirectories: true)
        for name in ["Sidon-Predictor", "Sidon-Vocoder"] {
            try Task.checkCancellation()
            let package = staging.appendingPathComponent("int8/\(name).mlpackage")
            let compiled = try await MLModel.compileModel(at: package)
            let dest = compiledFolder.appendingPathComponent("\(name).mlmodelc")
            try fm.moveItem(at: compiled, to: dest)
        }
        try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.moveItem(at: compiledFolder, to: folder)
    }

    private nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads `url` to a temporary file of ours, reporting bytes as they
    /// arrive (the async `URLSession.download` doesn't), and cancels with
    /// the calling task.
    private nonisolated static func download(
        _ url: URL,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> (URL, URLResponse) {
        let delegate = DownloadDelegate(onProgress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Int64) -> Void
        /// Set before the task starts; resumed exactly once.
        var continuation: CheckedContinuation<(URL, URLResponse), any Error>?
        private let lock = NSLock()

        init(onProgress: @escaping @Sendable (Int64) -> Void) {
            self.onProgress = onProgress
        }

        private func finish(_ result: Result<(URL, URLResponse), any Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            onProgress(totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // The system deletes `location` when this returns, so move it first.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.moveItem(at: location, to: kept)
                guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
                finish(.success((kept, response)))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error {
                finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
            }
        }
    }
}
