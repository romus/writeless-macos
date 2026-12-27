import Foundation

/// A file in the TinyASR repository. It is stored gzipped there, as
/// `models/<name>.gz`, and unpacked on disk here.
public struct TinyASRFile: Sendable, Hashable {
    public let name: String
    public let downloadBytes: Int64
    public let unpackedBytes: Int64
    /// Of the gzipped file, as downloaded.
    public let sha256: String

    public init(name: String, downloadBytes: Int64, unpackedBytes: Int64, sha256: String) {
        self.name = name
        self.downloadBytes = downloadBytes
        self.unpackedBytes = unpackedBytes
        self.sha256 = sha256
    }

    public var remoteURL: URL {
        URL(string: "https://huggingface.co/\(TinyASRCatalog.repo)/resolve/\(TinyASRCatalog.revision)/models/\(name).gz")!
    }
}

/// One recogniser and the languages it is used for, in `LanguageCatalog` codes.
public struct TinyASRPack: Sendable, Hashable {
    public let file: TinyASRFile
    public let languages: [String]
}

/// What has to be on disk, and loaded, for the chosen language: one pack for a
/// fixed language, or every pack automatic detection may land in.
public struct TinyASRSetup: Sendable, Hashable {
    public let packs: [TinyASRPack]

    public var files: [TinyASRFile] {
        packs.map(\.file) + [TinyASRCatalog.voiceActivity, TinyASRCatalog.languageDetector]
    }

    public var downloadBytes: Int64 { files.reduce(0) { $0 + $1.downloadBytes } }
}

/// TinyASR's models: small recognisers for one to six languages each, pinned to
/// a revision of the repository.
public enum TinyASRCatalog {
    public static let repo = "TelegramMessenger/TinyASR"
    public static let revision = "7a22af6ecb5b28aab96afb92be6b528b079a4d7d"

    /// Silero VAD, which finds the speech for everything else.
    public static let voiceActivity = TinyASRFile(
        name: "silero_vad.onnx", downloadBytes: 1_936_861, unpackedBytes: 2_204_103,
        sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"
    )

    /// Picks the language: a recogniser has to be told exactly one.
    public static let languageDetector = TinyASRFile(
        name: "tinylid.bin", downloadBytes: 3_877_996, unpackedBytes: 4_443_098,
        sha256: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"
    )

    /// Every language is listed once, under the pack the authors benchmark it
    /// with, even when other packs know it too.
    public static let packs: [TinyASRPack] = [
        pack(
            "en-ru-uk", ["en", "ru", "uk"],
            33_400_935, unpacked: 38_257_705,
            sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"
        ),
        pack(
            "am", ["am"],
            36_730_123, unpacked: 41_182_851,
            sha256: "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827"
        ),
        pack(
            "ar", ["ar"],
            31_288_180, unpacked: 47_732_701,
            sha256: "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3"
        ),
        pack(
            "be", ["be"],
            36_771_925, unpacked: 41_182_431,
            sha256: "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744"
        ),
        pack(
            "bg-sr-hr-bs-sl-mk", ["bg", "sr", "hr", "bs", "sl", "mk"],
            36_792_910, unpacked: 41_178_617,
            sha256: "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189"
        ),
        pack(
            "bn", ["bn"],
            35_834_382, unpacked: 40_115_488,
            sha256: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791"
        ),
        pack(
            "el", ["el"],
            35_845_004, unpacked: 40_113_843,
            sha256: "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361"
        ),
        pack(
            "en-es-it-pt", ["es", "it", "pt"],
            32_201_841, unpacked: 36_923_569,
            sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20"
        ),
        pack(
            "en-km", ["km"],
            30_127_841, unpacked: 34_618_350,
            sha256: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590"
        ),
        pack(
            "fa", ["fa"],
            35_815_690, unpacked: 40_114_515,
            sha256: "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f"
        ),
        pack(
            "fr-de", ["fr", "de"],
            32_274_593, unpacked: 37_013_290,
            sha256: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226"
        ),
        pack(
            "gu-bn-pa-si-or-as", ["gu", "pa", "si", "as"],
            38_290_793, unpacked: 42_788_832,
            sha256: "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d"
        ),
        pack(
            "he", ["he"],
            37_799_563, unpacked: 42_249_722,
            sha256: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365"
        ),
        pack(
            "hi-mr-ur", ["hi", "mr", "ur"],
            31_845_582, unpacked: 42_916_681,
            sha256: "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed"
        ),
        pack(
            "hu-fi-et", ["hu", "fi", "et"],
            37_774_766, unpacked: 42_240_304,
            sha256: "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353"
        ),
        pack(
            "id-ms", ["id", "ms"],
            31_307_736, unpacked: 37_020_915,
            sha256: "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac"
        ),
        pack(
            "ja", ["ja"],
            38_764_152, unpacked: 43_302_166,
            sha256: "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7"
        ),
        pack(
            "ka-hy", ["ka", "hy"],
            36_813_389, unpacked: 41_183_471,
            sha256: "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b"
        ),
        pack(
            "kk-ky", ["kk"],
            37_766_858, unpacked: 42_249_763,
            sha256: "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12"
        ),
        pack(
            "ko", ["ko"],
            37_771_646, unpacked: 42_241_406,
            sha256: "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0"
        ),
        pack(
            "lt-lv", ["lt", "lv"],
            36_807_639, unpacked: 41_175_992,
            sha256: "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991"
        ),
        pack(
            "mn", ["mn"],
            36_715_471, unpacked: 41_184_009,
            sha256: "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295"
        ),
        pack(
            "my", ["my"],
            35_838_550, unpacked: 40_117_529,
            sha256: "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce"
        ),
        pack(
            "nl-sv-no-da-is-af", ["nl", "sv", "no", "nn", "da", "is", "af"],
            38_278_216, unpacked: 42_774_575,
            sha256: "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234"
        ),
        pack(
            "pl-cs-sk", ["pl", "cs", "sk"],
            31_813_763, unpacked: 39_697_123,
            sha256: "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd"
        ),
        pack(
            "ro-sq", ["ro", "sq"],
            36_809_390, unpacked: 41_175_750,
            sha256: "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91"
        ),
        pack(
            "ta-te-kn-ml", ["ta", "te", "kn", "ml"],
            38_749_394, unpacked: 43_324_246,
            sha256: "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853"
        ),
        pack(
            "tg", ["tg"],
            36_742_394, unpacked: 41_182_427,
            sha256: "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69"
        ),
        pack(
            "th-lo", ["th", "lo"],
            36_804_870, unpacked: 41_183_271,
            sha256: "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8"
        ),
        pack(
            "tk", ["tk"],
            36_778_359, unpacked: 41_178_490,
            sha256: "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967"
        ),
        pack(
            "tr-az", ["tr", "az"],
            31_313_496, unpacked: 37_020_527,
            sha256: "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78"
        ),
        pack(
            "tt-ba", ["tt", "ba"],
            37_754_681, unpacked: 42_248_672,
            sha256: "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052"
        ),
        pack(
            "uz", ["uz"],
            34_192_838, unpacked: 39_151_265,
            sha256: "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546"
        ),
        pack(
            "vi", ["vi"],
            36_794_068, unpacked: 41_179_177,
            sha256: "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"
        ),
        pack(
            "yue", ["yue"],
            39_728_127, unpacked: 44_359_429,
            sha256: "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e"
        ),
        pack(
            "zh", ["zh"],
            37_248_428, unpacked: 49_852_403,
            sha256: "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59"
        ),
    ]

    /// Always told apart by automatic detection: they share the first pack, so
    /// neither costs a download of its own.
    private static let alwaysDetected = ["en", "ru"]

    public static func pack(for language: String) -> TinyASRPack? {
        packs.first { $0.languages.contains(language) }
    }

    /// The library's name for a language, where it differs from ours.
    public static func libraryCode(for language: String) -> String {
        switch language {
        case "no": "no-Bokm\u{E5}l"
        case "nn": "no-Nynorsk"
        case "zh": "zh-Hans"
        case "uz": "uz-Latn"
        default: language
        }
    }

    /// The languages automatic detection chooses between: English, Russian and
    /// whatever the user has in macOS.
    ///
    /// Not all of them, for two reasons. Every candidate needs its pack on disk
    /// before anyone speaks it. And close languages are easy to confuse on a
    /// short phrase: offered Ukrainian, the detector heard it in Russian speech.
    public static func detectedLanguages(preferredLanguages: [String]) -> [String] {
        let preferred = preferredLanguages.compactMap { identifier -> String? in
            let code = Locale(identifier: identifier).language.languageCode?.identifier
            return code == "nb" ? "no" : code
        }
        return preferred.reduce(into: alwaysDetected) { result, code in
            if !result.contains(code), pack(for: code) != nil { result.append(code) }
        }
    }

    /// `language` is `nil` for automatic detection.
    public static func setup(language: String?, preferredLanguages: [String]) -> TinyASRSetup {
        let languages = language.map { [$0] } ?? detectedLanguages(preferredLanguages: preferredLanguages)
        return TinyASRSetup(packs: languages.compactMap(pack(for:)).reduce(into: []) { result, pack in
            if !result.contains(pack) { result.append(pack) }
        })
    }

    private static func pack(
        _ name: String, _ languages: [String],
        _ downloadBytes: Int64, unpacked: Int64, sha256: String
    ) -> TinyASRPack {
        TinyASRPack(
            file: TinyASRFile(
                name: "\(name).tzf", downloadBytes: downloadBytes, unpackedBytes: unpacked, sha256: sha256
            ),
            languages: languages
        )
    }
}
