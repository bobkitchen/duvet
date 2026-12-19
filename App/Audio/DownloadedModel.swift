import CryptoKit
import Foundation
import Observation

/// A model too big to ship inside the app. It's downloaded on first use from
/// a fixed commit on Hugging Face, every file is checked against its SHA-256,
/// and the result is prepared for this Mac and kept in Application Support.
@MainActor @Observable
final class DownloadedModel {
    enum State: Equatable {
        case notInstalled
        /// Fraction of bytes downloaded, 0–1.
        case downloading(Double)
        case installing
        case ready
        case failed(String)
    }

    struct RemoteFile: Sendable {
        let path: String
        let size: Int64
        let sha256: String
    }

    /// What to download and how to install it.
    struct Spec: Sendable {
        /// Used for the staging folder.
        let name: String
        /// Where the model lives once installed.
        let folder: URL
        /// The Hugging Face repository and the commit everything is pinned to.
        let repository: String
        let revision: String
        let files: [RemoteFile]
        /// Paths inside `folder` that must exist for the model to count as installed.
        let installedPaths: [String]
        /// Turns the checked downloads (at their repository paths under the
        /// staging folder it's given) into a folder to move into place.
        let prepare: @Sendable (_ staging: URL) async throws -> URL

        var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

        var isInstalled: Bool {
            installedPaths.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        }
    }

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

    let spec: Spec
    private(set) var state: State = .notInstalled
    private var task: Task<Void, Never>?

    init(_ spec: Spec) {
        self.spec = spec
        refresh()
    }

    var isReady: Bool { state == .ready }

    /// Rechecks the disk, unless a download is running.
    func refresh() {
        guard task == nil else { return }
        state = spec.isInstalled ? .ready : .notInstalled
    }

    func install() {
        guard task == nil, state != .ready else { return }
        state = .downloading(0)
        let spec = spec
        task = Task { [weak self] in
            do {
                try await Self.downloadAndInstall(spec) { fraction in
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

    /// Removes the installed model.
    func remove() {
        cancel()
        try? FileManager.default.removeItem(at: spec.folder)
        refresh()
    }

    // MARK: Downloading

    private nonisolated static func downloadAndInstall(_ spec: Spec, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("\(spec.name)-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        var done: Int64 = 0
        let total = spec.totalBytes
        for file in spec.files {
            try Task.checkCancellation()
            let remote = URL(string: "https://huggingface.co/\(spec.repository)/resolve/\(spec.revision)/\(file.path)")!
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

        try Task.checkCancellation()
        let prepared = try await spec.prepare(staging)
        try fm.createDirectory(at: spec.folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: spec.folder.path) { try fm.removeItem(at: spec.folder) }
        try fm.moveItem(at: prepared, to: spec.folder)
    }

    nonisolated static func sha256(of url: URL) throws -> String {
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
