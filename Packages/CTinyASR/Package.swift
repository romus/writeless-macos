// swift-tools-version: 6.0
import PackageDescription

// tinyasr (https://github.com/dkaraush/tinyasr, GPL-3.0-or-later) as a prebuilt
// static library, so building the app doesn't take a Rust toolchain.
// scripts/build_tinyasr.sh makes it, along with the archive of the exact source
// it was built from, which the GPL wants offered next to the binary.
let package = Package(
    name: "CTinyASR",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CTinyASR", targets: ["CTinyASR"])
    ],
    targets: [
        .binaryTarget(name: "CTinyASR", path: "CTinyASR.xcframework")
    ]
)
