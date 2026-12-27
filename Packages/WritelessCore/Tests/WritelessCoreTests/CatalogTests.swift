import Foundation
import Testing

@testable import WritelessCore

@Suite("Speech model catalog")
struct SpeechModelCatalogTests {
    private func whisperKit(_ model: SpeechModel?) -> WhisperKitModel? {
        guard case .whisperKit(let whisper) = model?.source else { return nil }
        return whisper
    }

    @Test("Large v3 Turbo is the default")
    func defaultModel() {
        #expect(SpeechModelCatalog.default.id == "large")
        let whisper = whisperKit(SpeechModelCatalog.default)
        #expect(whisper?.folder == "openai_whisper-large-v3-v20240930_626MB")
        #expect(whisper?.tokenizerRepo == "openai/whisper-large-v3")
    }

    @Test("Five Whisper models, in ascending size order, each with a download size")
    func whisperModels() {
        #expect(SpeechModelCatalog.whisper.map(\.id) == ["tiny", "base", "small", "medium", "large"])
        for model in SpeechModelCatalog.whisper {
            #expect(model.downloadBytes > 0)
            #expect(whisperKit(model)?.folder.hasPrefix("openai_whisper-") == true)
            #expect(whisperKit(model)?.tokenizerRepo.hasPrefix("openai/whisper-") == true)
        }
    }

    @Test("Medium is flagged: Argmax lists no Mac as supporting it")
    func mediumIsFlagged() {
        #expect(whisperKit(SpeechModelCatalog.whisper.first { $0.id == "medium" })?.isUnsupportedByVendor == true)
        #expect(whisperKit(SpeechModelCatalog.default)?.isUnsupportedByVendor == false)
    }

    @Test("Unknown or missing preferences fall back to the default")
    func preferences() {
        #expect(SpeechModelCatalog.id(forPreference: "small") == "small")
        #expect(SpeechModelCatalog.id(forPreference: "tinyasr") == "tinyasr")
        #expect(SpeechModelCatalog.id(forPreference: "huge") == "large")
        #expect(SpeechModelCatalog.id(forPreference: nil) == "large")
        #expect(SpeechModelCatalog.model(forPreference: "small", language: "ru").id == "small")
        #expect(SpeechModelCatalog.model(forPreference: nil, language: nil) == SpeechModelCatalog.default)
    }

    @Test("The language changes which model TinyASR is, but never Whisper")
    func languageAndModel() {
        func model(_ id: String, _ language: String) -> SpeechModel {
            SpeechModelCatalog.model(forPreference: id, language: language, preferredLanguages: ["en-US"])
        }
        #expect(model("large", "ru") == model("large", "de"))
        #expect(model("tinyasr", "ru") != model("tinyasr", "de"))
        #expect(model("tinyasr", "ru") == model("tinyasr", "en"))
        #expect(model("tinyasr", "ru") == model("tinyasr", "auto"))
        // Not a TinyASR language, so the same as Automatic.
        #expect(model("tinyasr", "ca") == model("tinyasr", "auto"))
    }
}

@Suite("Language catalog")
struct LanguageCatalogTests {
    @Test("Every Whisper language, sorted by name, no duplicate codes")
    func catalog() {
        #expect(LanguageCatalog.all.count == 100)
        #expect(LanguageCatalog.all.map(\.name) == LanguageCatalog.all.map(\.name).sorted())
        #expect(Set(LanguageCatalog.all.map(\.code)).count == LanguageCatalog.all.count)
        #expect(LanguageCatalog.language(code: "ru")?.name == "Russian")
        #expect(LanguageCatalog.language(code: "en")?.name == "English")
        // Aliases such as "mandarin" collapse into the primary name.
        #expect(LanguageCatalog.language(code: "zh")?.name == "Chinese")
    }

    @Test("Automatic means no language is passed to the engine")
    func automatic() {
        for preference in [nil, "auto", "klingon"] {
            #expect(LanguageCatalog.decodingLanguage(forPreference: preference, modelID: "large") == nil)
        }
        #expect(LanguageCatalog.decodingLanguage(forPreference: "ru", modelID: "large") == "ru")
        #expect(LanguageCatalog.displayName(forPreference: "auto", modelID: "large") == "Automatic")
        #expect(LanguageCatalog.displayName(forPreference: "ru", modelID: "large") == "Russian")
    }

    @Test("TinyASR offers the languages it has and treats any other as Automatic")
    func tinyASR() {
        #expect(LanguageCatalog.languages(forModelID: "large") == LanguageCatalog.all)
        #expect(LanguageCatalog.languages(forModelID: "tinyasr").count == 71)
        #expect(LanguageCatalog.decodingLanguage(forPreference: "de", modelID: "tinyasr") == "de")
        #expect(LanguageCatalog.decodingLanguage(forPreference: "ca", modelID: "tinyasr") == nil)
        #expect(LanguageCatalog.displayName(forPreference: "ca", modelID: "tinyasr") == "Automatic")
    }

    @Test("Settings says what TinyASR can detect, and nothing otherwise")
    func detectionSubtitle() {
        func subtitle(_ preference: String, _ id: String, _ preferred: [String]) -> String? {
            LanguageCatalog.detectionSubtitle(forPreference: preference, modelID: id, preferredLanguages: preferred)
        }
        #expect(subtitle("auto", "tinyasr", ["en-US"]) == "Detects English and Russian")
        #expect(subtitle("auto", "tinyasr", ["de-DE", "en-US"]) == "Detects English, Russian, and German")
        #expect(subtitle("de", "tinyasr", ["en-US"]) == nil)
        #expect(subtitle("auto", "large", ["en-US"]) == nil)
    }
}

@Suite("Formatting")
struct FormattingTests {
    @Test(
        "Elapsed time",
        arguments: [(0.0, "0:00"), (7.4, "0:07"), (59.9, "0:59"), (65.0, "1:05"), (600.0, "10:00"), (-3.0, "0:00")]
    )
    func elapsed(seconds: Double, expected: String) {
        #expect(ClockFormat.elapsed(seconds) == expected)
    }

    @Test(
        "A position in a file shows hours only once it needs them",
        arguments: [(0.0, "0:00"), (1832.0, "30:32"), (3600.0, "1:00:00"), (4360.0, "1:12:40"), (-3.0, "0:00")]
    )
    func duration(seconds: Double, expected: String) {
        #expect(ClockFormat.duration(seconds) == expected)
    }

    @Test("Download progress reads in megabytes and never overshoots")
    func bytes() {
        #expect(ByteFormat.progress(downloaded: 312_000_000, total: 626_718_238) == "312 of 627 MB")
        #expect(ByteFormat.progress(downloaded: 700_000_000, total: 626_718_238) == "627 of 627 MB")
    }

    @Test(
        "A cache size reads in whole megabytes, or one decimal of a gigabyte",
        arguments: [
            (Int64(0), "0 MB"),
            (Int64(-5), "0 MB"),
            (Int64(4_096), "4 KB"),
            (Int64(626_718_238), "627 MB"),
            (Int64(999_400_000), "999 MB"),
            // The cutoff is on rounded megabytes, so this is "1.0 GB", never "1000 MB".
            (Int64(999_600_000), "1.0 GB"),
            (Int64(1_529_654_233), "1.5 GB"),
            (Int64(2_100_000_000), "2.1 GB"),
        ]
    )
    func cacheSize(bytes: Int64, expected: String) {
        #expect(ByteFormat.size(bytes) == expected)
    }
}
