import Foundation
import WritelessCore

/// Model files on disk. Everything is derived from `ModelFolderLayout`, so the
/// rules for "is this model usable offline" are unit-tested in WritelessCore.
nonisolated struct ModelStore: Sendable {
    let base: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(base: support.appending(path: "Writeless/Models"))
    }

    init(base: URL) {
        self.base = base
    }

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func folder(for model: WhisperKitModel) -> URL {
        ModelFolderLayout.modelFolder(base: base, folder: model.folder)
    }

    var tinyASRFolder: URL { ModelFolderLayout.tinyASRFolder(base: base) }

    /// Everything the engine needs from us is there. WhisperKit fetches its
    /// tokenizer separately on the first load, so that is not part of this check.
    func hasModelFiles(_ model: SpeechModel) -> Bool {
        switch model.source {
        case .whisperKit(let whisper): ModelFolderLayout.hasRequiredFiles(base: base, folder: whisper.folder)
        case .tinyASR(let setup): setup.files.allSatisfy(hasFile)
        }
    }

    func hasFile(_ file: TinyASRFile) -> Bool {
        ModelFolderLayout.hasFile(file, base: base)
    }

    /// Whether this model has been loaded successfully before, which tells a
    /// slow first Neural Engine specialization from a fast cached load. TinyASR
    /// runs on the CPU and has no slow first time.
    func hasLoadedBefore(_ model: SpeechModel) -> Bool {
        switch model.source {
        case .whisperKit(let whisper): ModelFolderLayout.hasLoadedBefore(base: base, folder: whisper.folder)
        case .tinyASR: true
        }
    }

    func markLoaded(_ model: SpeechModel) {
        guard case .whisperKit(let whisper) = model.source else { return }
        let marker = ModelFolderLayout.readyMarker(base: base, folder: whisper.folder)
        try? Data().write(to: marker)
    }

    func bytesOnDisk(_ model: WhisperKitModel) -> Int64 {
        ModelFolderLayout.bytesOnDisk(base: base, folder: model.folder)
    }

    /// Everything under the base: every model, the tokenizers and the Hub's
    /// partial downloads. This is what Settings calls the model cache.
    func totalBytesOnDisk() -> Int64 {
        ModelFolderLayout.totalBytesOnDisk(base: base)
    }

    /// Wipes every downloaded model, tokenizer and partial download, and puts
    /// the directory back so the next download starts into a clean tree.
    ///
    /// The caller must unload any live pipeline first: on APFS this unlinks
    /// files Core ML has mapped, which succeeds but leaves the pipeline reading
    /// an inode nothing can reach — and reclaims no space.
    func removeAllDownloads() throws {
        // Even a delete that fails halfway has to leave a usable directory
        // behind, or the next preparation fails before it starts. Recreating it
        // is also what re-applies the backup exclusion, which lives on the
        // folder itself.
        defer { try? prepareDirectory() }
        let manager = FileManager.default
        guard manager.fileExists(atPath: base.path) else { return }
        try manager.removeItem(at: base)
    }

    /// Wipes a broken download, including the Hub's metadata, so the next
    /// attempt starts clean instead of resuming onto damaged files.
    func removeDownload(_ model: SpeechModel) {
        let manager = FileManager.default
        switch model.source {
        case .whisperKit(let whisper):
            try? manager.removeItem(at: folder(for: whisper))
            try? manager.removeItem(at: ModelFolderLayout.downloadCacheFolder(base: base, folder: whisper.folder))
        case .tinyASR(let setup):
            // Not the folder: other languages keep their packs in it.
            for file in setup.files {
                try? manager.removeItem(at: tinyASRFolder.appending(path: file.name))
            }
        }
    }
}
