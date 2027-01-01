// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "remit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "remit", targets: ["remit"]),
        .library(name: "RemitCore", targets: ["RemitCore"]),
    ],
    dependencies: [
        // Swift has no password hashing or SHA-256 of its own on Linux. This is Apple's, and the only package Remit asks for.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite"])]
        ),
        .target(name: "RemitCore", dependencies: [
            "CSQLite", .product(name: "Crypto", package: "swift-crypto"), .product(name: "CryptoExtras", package: "swift-crypto"),
        ]),
        .executableTarget(
            name: "remit",
            dependencies: ["RemitCore"],
            resources: [
                .embedInCode("ui/index.html"),
                .embedInCode("ui/app.js"),
                .embedInCode("ui/style.css"),
                .embedInCode("ui/invoice.css"), .embedInCode("ui/boot.js"), .embedInCode("ui/print.js"),
            ]
        ),
        .testTarget(name: "RemitCoreTests", dependencies: ["RemitCore"], exclude: ["Fixtures"]),
        .testTarget(name: "RemitServerTests", dependencies: ["remit", "RemitCore"]),
    ]
)
