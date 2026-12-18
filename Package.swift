// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dictate",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Dictate", targets: ["Dictate"])
    ],
    dependencies: [
        .package(url: "https://github.com/RealChar/libfvad-spm.git", revision: "c3a048491e0a9a8e3dfc494f21ba04e25069af3b"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.0.0")
    ],
    targets: [
        .target(
            name: "ParakeetCore",
            path: "Sources/ParakeetCore"
        ),
        .executableTarget(
            name: "Dictate",
            dependencies: ["ParakeetCore", .product(name: "libfvad", package: "libfvad-spm"), .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Dictate"
        ),
        .testTarget(name: "DictateTests", dependencies: ["Dictate", "ParakeetCore"])
    ]
)
