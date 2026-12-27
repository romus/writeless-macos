import Foundation

/// One loaded model, whichever library runs it. `TranscriptionEngine` owns the
/// lifecycle and holds one of these at a time; an actor each, because neither
/// library's objects may leave the place they were made in.
nonisolated protocol SpeechBackend: Actor {
    /// `samples` is 16 kHz mono; a nil `language` asks for detection.
    func transcribe(samples: [Float], language: String?) async throws -> String
    func unload() async
}

nonisolated enum SpeechBackendError: LocalizedError {
    case incompleteDownload
    case notReady
    case library(String)

    var errorDescription: String? {
        switch self {
        case .incompleteDownload: "The model download is incomplete."
        case .notReady: "The model is not ready."
        case .library(let message): message
        }
    }
}
