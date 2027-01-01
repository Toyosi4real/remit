// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "remit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "remit", targets: ["remit"]),
        .library(name: "RemitCore", targets: ["RemitCore"]),
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite"])]
        ),
        .target(name: "RemitCore", dependencies: ["CSQLite"]),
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
        .testTarget(name: "RemitCoreTests", dependencies: ["RemitCore"]),
        .testTarget(name: "RemitServerTests", dependencies: ["remit", "RemitCore"]),
    ]
)
