import Foundation
import WritelessCore

/// Downloads, loads and runs the selected speech model. What differs between
/// WhisperKit and TinyASR is behind `SpeechBackend`; the lifecycle is here.
actor TranscriptionEngine {
    /// Status updates for the menu, Settings and the pill.
    nonisolated let statuses: AsyncStream<ModelStatus>

    private let store: ModelStore
    private let statusContinuation: AsyncStream<ModelStatus>.Continuation
    private var backend: (any SpeechBackend)?
    private var loadedModel: SpeechModel?
    /// The preparation in flight, and what it is preparing. Cleared when it
    /// finishes, so a later `prepare` of the same model starts fresh.
    private var preparation: (model: SpeechModel, task: Task<Void, Never>)?
    /// Bumped whenever a preparation starts or is abandoned, so a load that
    /// finishes late can tell that it is stale.
    private var generation = 0

    init(store: ModelStore) {
        self.store = store
        (statuses, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4))
    }

    /// Starts (or restarts) downloading and loading a model in the background.
    func prepare(_ model: SpeechModel) {
        if loadedModel == model, backend != nil {
            // Already loaded — but a preparation for some other model may still
            // be running, and it would overwrite this one when it lands.
            abandonPreparation()
            emit(.ready)
            return
        }
        if preparation?.model == model { return }

        abandonPreparation()
        let generation = self.generation
        preparation = (model, Task { await self.runPreparation(model, generation: generation) })
    }

    func transcribe(samples: [Float], model: SpeechModel, language: String?) async throws -> String {
        try await readyBackend(for: model).transcribe(samples: samples, language: language)
    }

    /// Waits for `model` to be loaded, starting its download and load if
    /// nothing has. The file job calls this before starting its clock, so a
    /// download is not counted as transcription time.
    func ensureReady(_ model: SpeechModel) async throws {
        _ = try await readyBackend(for: model)
    }

    func unload() async {
        abandonPreparation()
        await backend?.unload()
        backend = nil
        loadedModel = nil
    }

    /// Throws the loaded pipeline away and deletes everything downloaded.
    /// Nothing is fetched again here: the next dictation — or the Download
    /// button in Settings — starts the download.
    ///
    /// The order matters three times over:
    ///  - a preparation in flight has to be cancelled *and awaited*, or a
    ///    download still writing into the tree recreates part of what we just
    ///    deleted (`WhisperKit.download` resolves successfully when cancelled);
    ///  - the Core ML models are memory-mapped, so unloading has to precede the
    ///    delete, or the pipeline reads unlinked inodes and no space comes back;
    ///  - `.missing` goes out before the delete, so recording is refused from
    ///    the moment the files stop being there.
    func clearCache() async {
        // A loop, not an `if`: every `await` here releases the actor, so a
        // `prepare` from the model picker can slip in while we wait.
        while let inFlight = preparation {
            abandonPreparation()
            await inFlight.task.value
        }
        abandonPreparation()

        await backend?.unload()
        backend = nil
        loadedModel = nil
        emit(.missing)

        do {
            // Deliberately synchronous on the actor: that is what serialises the
            // delete against `prepare`, `transcribe` and `readyBackend` without any
            // extra state. The actor's executor is not the main thread.
            try store.removeAllDownloads()
            Log.model.info("Model cache cleared")
        } catch {
            Log.model.error("Could not clear the model cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Cancels whatever is in flight and makes its late results stale.
    private func abandonPreparation() {
        generation += 1
        guard let preparation else { return }
        preparation.task.cancel()
        self.preparation = nil
    }

    // MARK: - Preparation

    private func runPreparation(_ model: SpeechModel, generation: Int, allowRepair: Bool = true) async {
        // Clearing this on the way out is what lets a retry (or a switch back
        // to this model) start a new preparation instead of awaiting a task
        // that has already finished.
        defer { if generation == self.generation { preparation = nil } }

        do {
            try store.prepareDirectory()

            if !store.hasModelFiles(model) {
                try await download(model, generation: generation)
                // A cancelled download resolves successfully with a half-filled
                // folder, so check both cancellation and the files themselves.
                try Task.checkCancellation()
                guard store.hasModelFiles(model) else { throw SpeechBackendError.incompleteDownload }
            }

            guard generation == self.generation else { return }
            try Task.checkCancellation()

            emit(.preparing(firstRun: !store.hasLoadedBefore(model)))
            let loaded = try await load(model)

            guard generation == self.generation else {
                await loaded.unload()
                return
            }
            backend = loaded
            loadedModel = model
            store.markLoaded(model)
            emit(.ready)
            Log.model.info("Model \(model.id, privacy: .public) ready")
        } catch is CancellationError {
            Log.model.debug("Model preparation cancelled")
        } catch {
            guard generation == self.generation else { return }

            if allowRepair, store.hasModelFiles(model) {
                // Most load failures here mean damaged files: start over once.
                Log.model.error("Load failed, repairing \(model.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                store.removeDownload(model)
                await runPreparation(model, generation: generation, allowRepair: false)
                return
            }

            Log.model.error("Model preparation failed: \(error.localizedDescription, privacy: .public)")
            emit(.failed(error.localizedDescription))
        }
    }

    private func download(_ model: SpeechModel, generation: Int) async throws {
        switch model.source {
        case .whisperKit(let whisper):
            // The SDK weights progress per file, which jumps around; bytes on
            // disk move smoothly.
            let progress = pollDownloadProgress(model, generation: generation) { [store] in
                store.bytesOnDisk(whisper)
            }
            defer { progress.cancel() }
            try await WhisperBackend.download(whisper, store: store)
        case .tinyASR(let setup):
            let downloader = TinyASRDownloader(setup: setup, store: store)
            let progress = pollDownloadProgress(model, generation: generation) { downloader.bytesDownloaded }
            defer { progress.cancel() }
            try await downloader.download()
        }
    }

    private func load(_ model: SpeechModel) async throws -> any SpeechBackend {
        switch model.source {
        case .whisperKit(let whisper): try await WhisperBackend(whisper, store: store)
        case .tinyASR(let setup): try TinyASRBackend(setup, store: store)
        }
    }

    private func pollDownloadProgress(
        _ model: SpeechModel,
        generation: Int,
        bytes: @escaping @Sendable () -> Int64
    ) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled, generation == self.generation {
                emit(.downloading(downloaded: bytes(), total: model.downloadBytes))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func readyBackend(for model: SpeechModel) async throws -> any SpeechBackend {
        if backend == nil || loadedModel != model {
            // Waiting on a preparation for a *different* model would return a
            // pipeline we can't use, so start the right one first.
            if preparation?.model != model { prepare(model) }
            await preparation?.task.value
        }
        guard let backend, loadedModel == model else { throw SpeechBackendError.notReady }
        return backend
    }

    private func emit(_ status: ModelStatus) {
        statusContinuation.yield(status)
    }
}
