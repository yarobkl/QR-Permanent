// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PDFium",
    platforms: [
        .iOS(.v13),
        .macOS(.v10_15),
        .macCatalyst(.v13)
    ],
    products: [
        .library(
            name: "PDFium",
            targets: ["PDFium"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "PDFium",
            url: "https://github.com/espresso3389/pdfium-xcframework/releases/download/v158.0.8125.0-20261029-150241-20261029-151327/PDFium-chromium-8125-20261029-151327.xcframework.zip",
            checksum: "b7d5dd0f025f523fb8f770414e0345a16f977fc5916dc554e5c6334647a3ff9d"
        )
    ]
)
