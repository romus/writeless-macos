import CTinyASR
import Foundation
import WritelessCore

/// Runs TinyASR models, one per group of languages. The library is plain C and synchronous: a call blocks
/// this actor's thread, for well under a second per minute of audio.
actor TinyASRBackend: SpeechBackend {
    /// Silero VAD misses speech that starts on the very first sample, and then a
    /// lone "yes" comes back as nothing at all.
    private static let paddingSeconds = 0.3
    private static let sampleRate = 16_000.0

    private var recognizers: [(languages: [String], recognizer: Recognizer)]
    private var detector: LanguageDetector?

    init(_ setup: TinyASRSetup, store: ModelStore) throws {
        let folder = store.tinyASRFolder
        let voiceActivity = folder.appending(path: TinyASRCatalog.voiceActivity.name)
        let threads = Self.threadCount()
        recognizers = try setup.packs.map { pack in
            let model = folder.appending(path: pack.file.name)
            return (pack.languages, try Recognizer(model: model, voiceActivity: voiceActivity, threads: threads))
        }
        detector = try LanguageDetector(
            model: folder.appending(path: TinyASRCatalog.languageDetector.name),
            voiceActivity: voiceActivity, threads: threads
        )
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        guard let detector else { throw SpeechBackendError.notReady }

        let padding = [Float](repeating: 0, count: Int(Self.paddingSeconds * Self.sampleRate))
        let padded = padding + samples + padding

        let spoken: String
        if let language {
            spoken = language
        } else {
            let candidates = TinyASRCatalog.detectedLanguages(preferredLanguages: Locale.preferredLanguages)
                .filter { recognizer(for: $0) != nil }
            // Nothing detected means no speech was heard, and the recogniser,
            // which listens through the same VAD, will find none either.
            guard let detected = detector.detect(in: padded, among: candidates) else { return "" }
            Log.model.info("Detected \(detected.code, privacy: .public), p \(detected.probability, privacy: .public)")
            spoken = detected.code
        }
        try Task.checkCancellation()
        guard let recognizer = recognizer(for: spoken) else { throw SpeechBackendError.notReady }
        return try recognizer.transcribe(padded, language: spoken)
    }

    private func recognizer(for language: String) -> Recognizer? {
        recognizers.first { $0.languages.contains(language) }?.recognizer
    }

    func unload() {
        recognizers = []
        detector = nil
    }

    /// The library asks for the fastest cores only, and gains nothing past four.
    private static func threadCount() -> UInt32 {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0 else { return 1 }
        return UInt32(min(4, max(1, cores)))
    }
}

// The C objects, freed when their owner lets go of them. Not Sendable: they
// stay inside the actor above.

nonisolated private final class Recognizer {
    private struct Word: Decodable {
        let text: String
        /// Set when it is written without a space before it, as in Chinese.
        let join: Bool?
    }

    private let models: OpaquePointer

    init(model: URL, voiceActivity: URL, threads: UInt32) throws {
        models = try withErrorMessage { message, length in
            tinyasr_load_file(model.path, voiceActivity.path, message, length)
        }
        tinyasr_set_threads(models, threads)
    }

    deinit { tinyasr_free(models) }

    func transcribe(_ samples: [Float], language: String) throws -> String {
        let job = try withErrorMessage { message, length in
            tinyasr_file_new(models, TinyASRCatalog.libraryCode(for: language), 0, message, length)
        }
        defer { tinyasr_file_free(job) }

        samples.withUnsafeBufferPointer { tinyasr_file_push(job, $0.baseAddress, $0.count) }
        tinyasr_file_finish(job)

        let decoder = JSONDecoder()
        var text = ""
        while let json = tinyasr_file_next(job) {
            try Task.checkCancellation()
            // The string is only valid until the next call.
            for word in try decoder.decode([Word].self, from: Data(bytes: json, count: strlen(json))) {
                if !text.isEmpty, word.join != true { text += " " }
                text += word.text
            }
        }
        return text
    }
}

nonisolated private final class LanguageDetector {
    private let model: OpaquePointer

    init(model url: URL, voiceActivity: URL, threads: UInt32) throws {
        let weights = try Data(contentsOf: url)
        guard let model = weights.withUnsafeBytes({
            tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }) else { throw SpeechBackendError.library("The language detection model could not be read.") }
        self.model = model

        let vad = try Data(contentsOf: voiceActivity)
        guard vad.withUnsafeBytes({
            tinylid_set_vad(model, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }) == 0 else { throw SpeechBackendError.library("The voice activity model could not be read.") }
        tinylid_set_threads(model, threads)
    }

    deinit { tinylid_free(model) }

    func detect(in samples: [Float], among candidates: [String]) -> (code: String, probability: Float)? {
        var code = [CChar](repeating: 0, count: 32)
        var probability: Float = 0
        let found = samples.withUnsafeBufferPointer {
            tinylid_detect(
                model, $0.baseAddress, $0.count,
                candidates.map(TinyASRCatalog.libraryCode).joined(separator: ","),
                &code, code.count, &probability
            )
        }
        guard found == 1 else { return nil }
        let detected = string(from: code)
        return candidates.first { TinyASRCatalog.libraryCode(for: $0) == detected }.map { ($0, probability) }
    }
}

/// Runs a call that returns NULL on failure and leaves the reason in a buffer.
nonisolated private func withErrorMessage(
    _ body: (UnsafeMutablePointer<CChar>, Int) -> OpaquePointer?
) throws -> OpaquePointer {
    var message = [CChar](repeating: 0, count: 512)
    let result = message.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
    guard let result else { throw SpeechBackendError.library(string(from: message)) }
    return result
}

nonisolated private func string(from buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
}
