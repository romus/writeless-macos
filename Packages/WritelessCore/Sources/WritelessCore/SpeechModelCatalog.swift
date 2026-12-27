import Foundation

/// A speech model as offered in Settings, and what its engine needs to fetch it.
public struct SpeechModel: Sendable, Hashable, Identifiable {
    public enum Source: Sendable, Hashable {
        case whisperKit(WhisperKitModel)
        case tinyASR(TinyASRSetup)
    }

    public let id: String
    public let displayName: String
    /// Total download size, used for the progress readout.
    public let downloadBytes: Int64
    public let source: Source

    public init(id: String, displayName: String, downloadBytes: Int64, source: Source) {
        self.id = id
        self.displayName = displayName
        self.downloadBytes = downloadBytes
        self.source = source
    }
}

/// A Whisper model in the `argmaxinc/whisperkit-coreml` repository.
public struct WhisperKitModel: Sendable, Hashable {
    /// Folder name in the model repo; also the variant passed to `WhisperKit.download`.
    public let folder: String
    /// Hugging Face repo WhisperKit pulls the tokenizer from.
    public let tokenizerRepo: String
    /// Argmax doesn't list this model as supported on any Mac.
    public let isUnsupportedByVendor: Bool

    public init(folder: String, tokenizerRepo: String, isUnsupportedByVendor: Bool = false) {
        self.folder = folder
        self.tokenizerRepo = tokenizerRepo
        self.isUnsupportedByVendor = isUnsupportedByVendor
    }
}

public enum SpeechModelCatalog {
    public static let whisper: [SpeechModel] = [
        SpeechModel(
            id: "tiny", displayName: "Tiny", downloadBytes: 76_635_397,
            source: .whisperKit(WhisperKitModel(
                folder: "openai_whisper-tiny", tokenizerRepo: "openai/whisper-tiny"
            ))
        ),
        SpeechModel(
            id: "base", displayName: "Base", downloadBytes: 146_719_453,
            source: .whisperKit(WhisperKitModel(
                folder: "openai_whisper-base", tokenizerRepo: "openai/whisper-base"
            ))
        ),
        SpeechModel(
            id: "small", displayName: "Small", downloadBytes: 486_487_465,
            source: .whisperKit(WhisperKitModel(
                folder: "openai_whisper-small", tokenizerRepo: "openai/whisper-small"
            ))
        ),
        SpeechModel(
            id: "medium", displayName: "Medium", downloadBytes: 1_529_654_233,
            source: .whisperKit(WhisperKitModel(
                folder: "openai_whisper-medium", tokenizerRepo: "openai/whisper-medium",
                isUnsupportedByVendor: true
            ))
        ),
        // OpenAI's large-v3-turbo, compressed by Argmax: better and faster than
        // Medium at less than half the download.
        SpeechModel(
            id: "large", displayName: "Large", downloadBytes: 626_718_238,
            source: .whisperKit(WhisperKitModel(
                folder: "openai_whisper-large-v3-v20240930_626MB",
                tokenizerRepo: "openai/whisper-large-v3"
            ))
        ),
    ]

    public static let `default`: SpeechModel = whisper.first { $0.id == "large" } ?? whisper[0]

    public static let tinyASRID = "tinyasr"
    public static let tinyASRName = "TinyASR"

    /// Not a Whisper model: a tenth of Large's download and latency, and less
    /// accurate. Which files it consists of depends on the language.
    public static func tinyASR(language: String?, preferredLanguages: [String]) -> SpeechModel {
        let setup = TinyASRCatalog.setup(language: language, preferredLanguages: preferredLanguages)
        return SpeechModel(
            id: tinyASRID, displayName: tinyASRName,
            downloadBytes: setup.downloadBytes, source: .tinyASR(setup)
        )
    }

    /// The id a stored preference stands for, falling back to the default.
    public static func id(forPreference id: String?) -> String {
        guard let id, id == tinyASRID || whisper.contains(where: { $0.id == id }) else { return `default`.id }
        return id
    }

    /// The model for a pair of stored preferences.
    public static func model(
        forPreference id: String?,
        language: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> SpeechModel {
        let id = self.id(forPreference: id)
        guard id == tinyASRID else { return whisper.first { $0.id == id } ?? `default` }
        return tinyASR(
            language: LanguageCatalog.decodingLanguage(forPreference: language, modelID: id),
            preferredLanguages: preferredLanguages
        )
    }
}
