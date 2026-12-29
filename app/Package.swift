// swift-tools-version:5.9
import PackageDescription

let coreLibDir = "/Users/bj/hermes-workspace/dictapp/core/target/release"
let ebLibDir = "/Users/bj/.local/lib"

let package = Package(
    name: "DictApp",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "CEBP",
            path: "Sources/CEBP",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "DictApp",
            dependencies: ["CEBP"],
            path: "Sources/DictApp",
            linkerSettings: [
                .unsafeFlags([
                    "-L", coreLibDir, "-ldictcore",
                    "-L", ebLibDir, "-leb", "-lz", "-liconv", "-lresolv"
                ])
            ]
        ),
        .testTarget(
            name: "DictAppTests",
            dependencies: ["DictApp"],
            path: "Tests/DictAppTests"
        )
    ]
)
