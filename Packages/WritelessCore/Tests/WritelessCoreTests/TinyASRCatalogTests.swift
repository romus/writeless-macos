import Foundation
import Testing

@testable import WritelessCore

@Suite("TinyASR catalog")
struct TinyASRCatalogTests {
    @Test("Each language is in one pack, and every pack has a use")
    func packs() {
        let languages = TinyASRCatalog.packs.flatMap(\.languages)
        #expect(Set(languages).count == languages.count)
        #expect(languages.allSatisfy { LanguageCatalog.language(code: $0) != nil })
        #expect(TinyASRCatalog.packs.allSatisfy { !$0.languages.isEmpty && $0.file.sha256.count == 64 })
        #expect(Set(TinyASRCatalog.packs.map(\.file.name)).count == TinyASRCatalog.packs.count)
    }

    @Test("Downloads are pinned to a revision")
    func downloads() {
        #expect(
            TinyASRCatalog.pack(for: "ru")?.file.remoteURL.absoluteString
                == "https://huggingface.co/TelegramMessenger/TinyASR/resolve/"
                + "7a22af6ecb5b28aab96afb92be6b528b079a4d7d/models/en-ru-uk.tzf.gz"
        )
        #expect(TinyASRCatalog.setup(language: "ru", preferredLanguages: []).downloadBytes == 39_215_792)
    }

    @Test(
        "Automatic tells apart English, Russian and the languages of macOS",
        arguments: [
            ([], ["en", "ru"]),
            (["en-US", "ru-RU"], ["en", "ru"]),
            (["uk-UA"], ["en", "ru", "uk"]),
            (["de-DE", "nb-NO", "zh-Hant-TW"], ["en", "ru", "de", "no", "zh"]),
            // Catalan is not one of TinyASR's.
            (["ca-ES"], ["en", "ru"]),
        ]
    )
    func detected(preferred: [String], expected: [String]) {
        #expect(TinyASRCatalog.detectedLanguages(preferredLanguages: preferred) == expected)
    }

    @Test("A fixed language needs its own pack; Automatic, one for each it may hear")
    func setups() {
        func names(_ language: String?, _ preferred: [String]) -> [String] {
            TinyASRCatalog.setup(language: language, preferredLanguages: preferred).files.map(\.name)
        }
        let shared = ["silero_vad.onnx", "tinylid.bin"]
        #expect(names("de", ["ja-JP"]) == ["fr-de.tzf"] + shared)
        #expect(names(nil, ["uk-UA"]) == ["en-ru-uk.tzf"] + shared)
        #expect(names(nil, ["de-DE", "fr-FR", "ja-JP"]) == ["en-ru-uk.tzf", "fr-de.tzf", "ja.tzf"] + shared)
    }

    @Test("A file counts once it is there at its full size")
    func files() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "writeless-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }

        let folder = ModelFolderLayout.tinyASRFolder(base: base)
        #expect(folder.path == base.path + "/models/TelegramMessenger/TinyASR/7a22af6")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let file = TinyASRFile(name: "a", downloadBytes: 1, unpackedBytes: 10, sha256: "")
        #expect(!ModelFolderLayout.hasFile(file, base: base))
        try Data(count: 9).write(to: folder.appending(path: "a"))
        #expect(!ModelFolderLayout.hasFile(file, base: base))
        try Data(count: 10).write(to: folder.appending(path: "a"))
        #expect(ModelFolderLayout.hasFile(file, base: base))
    }
}

@Suite("Gzip")
struct GzipTests {
    /// "hello hello hello\n", with and without a stored file name.
    private static let named = "H4sICAAAAAAC/2hlbGxvLnR4dADLSM3JyVfIQJBcADt8it8SAAAA"
    private static let bare = "H4sIAAAAAAAC/8tIzcnJV8hAkFwAO3yK3xIAAAA="

    @Test("Unpacks with and without a file name in the header", arguments: [named, bare])
    func unpacks(base64: String) throws {
        let data = try #require(Data(base64Encoded: base64))
        #expect(String(decoding: try Gzip.unpack(data), as: UTF8.self) == "hello hello hello\n")
    }

    @Test("Anything else is refused", arguments: [Data(), Data("<html>not a model</html>".utf8), Data([0x1f, 0x8b, 8])])
    func refuses(data: Data) {
        #expect(throws: Gzip.Failure.notGzip) { try Gzip.unpack(data) }
    }
}
