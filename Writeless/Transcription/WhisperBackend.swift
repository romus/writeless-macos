import Foundation
import WritelessCore

// The only file that touches WhisperKit. Its types are not Sendable, so they
// never leave this actor.
@preconcurrency import WhisperKit

/// Runs a Whisper model through WhisperKit.
actor WhisperBackend: SpeechBackend {
    private var kit: WhisperKit?

    init(_ model: WhisperKitModel, store: ModelStore) async throws {
        kit = try await Self.loadKit(model, store: store)
    }

    static func download(_ model: WhisperKitModel, store: ModelStore) async throws {
        _ = try await WhisperKit.download(
            variant: model.folder,
            downloadBase: store.base,
            from: ModelFolderLayout.modelRepo
        )
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        guard let kit else { throw SpeechBackendError.notReady }

        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language,
            temperature: 0,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            // Without this, a nil language silently prefills <|en|> and
            // everything comes back translated-looking English.
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            // The 1 second default clips the tail of every window, which makes
            // sub-second recordings decode to nothing at all.
            windowClipTime: 0,
            suppressBlank: true,
            chunkingStrategy: .vad
        )

        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        // Chunked (VAD) transcription swallows per-chunk cancellation.
        try Task.checkCancellation()
        return results.map(\.text).joined(separator: " ")
    }

    func unload() async {
        await kit?.unloadModels()
        kit = nil
    }

    // MARK: - Loading

    private static func loadKit(_ model: WhisperKitModel, store: ModelStore) async throws -> WhisperKit {
        do {
            return try await makeKit(model, store: store, compute: nil)
        } catch {
            // Argmax doesn't list Medium as supported on any Mac; if the Neural
            // Engine refuses it, fall back to CPU and GPU before giving up.
            guard model.isUnsupportedByVendor else { throw error }
            Log.model.error("Neural Engine load failed for \(model.folder, privacy: .public), retrying on GPU")
            return try await makeKit(
                model,
                store: store,
                compute: ModelComputeOptions(audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuAndGPU)
            )
        }
    }

    private static func makeKit(
        _ model: WhisperKitModel,
        store: ModelStore,
        compute: ModelComputeOptions?
    ) async throws -> WhisperKit {
        let config = WhisperKitConfig(
            model: model.folder,
            downloadBase: store.base,
            modelFolder: store.folder(for: model).path,
            // Without an explicit folder the tokenizer lands in ~/Documents and
            // macOS asks for Documents access.
            tokenizerFolder: store.base,
            computeOptions: compute,
            verbose: true,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: false
        )
        return try await WhisperKit(config)
    }
}
