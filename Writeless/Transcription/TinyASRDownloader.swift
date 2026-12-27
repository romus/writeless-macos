import CryptoKit
import Foundation
import os
import WritelessCore

/// Fetches the files of a TinyASR setup from Hugging Face: each file is checked against its
/// pinned SHA-256 and written whole, so an interrupted download never looks
/// like a finished one. Files that did finish are kept for the next attempt.
nonisolated final class TinyASRDownloader: NSObject, URLSessionTaskDelegate {
    enum DownloadError: LocalizedError {
        case badResponse(Int)
        case damaged(String)

        var errorDescription: String? {
            switch self {
            case .badResponse(let status): "The model server answered with status \(status)."
            case .damaged(let name): "The downloaded \(name) is damaged."
            }
        }
    }

    private struct Progress {
        var finishedBytes: Int64 = 0
        var current: URLSessionTask?
    }

    private let setup: TinyASRSetup
    private let store: ModelStore
    private let progress = OSAllocatedUnfairLock(uncheckedState: Progress())

    init(setup: TinyASRSetup, store: ModelStore) {
        self.setup = setup
        self.store = store
    }

    /// Can be read from anywhere while `download` runs.
    var bytesDownloaded: Int64 {
        progress.withLock { $0.finishedBytes + ($0.current?.countOfBytesReceived ?? 0) }
    }

    func download() async throws {
        let folder = store.tinyASRFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for file in setup.files {
            if !store.hasFile(file) { try await fetch(file, into: folder) }
            progress.withLock {
                $0.current = nil
                $0.finishedBytes += file.downloadBytes
            }
        }
    }

    private func fetch(_ file: TinyASRFile, into folder: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(
            from: file.remoteURL, delegate: self
        )
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DownloadError.badResponse(http.statusCode)
        }

        let archive = try Data(contentsOf: temporary)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else { throw DownloadError.damaged(file.name) }

        let unpacked = try Gzip.unpack(archive)
        try Task.checkCancellation()
        try unpacked.write(to: folder.appending(path: file.name), options: .atomic)
    }

    /// The async download API reports no progress, but it does hand over its
    /// task, and the task counts.
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        progress.withLock { $0.current = task }
    }
}
