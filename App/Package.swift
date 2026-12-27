// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Remuse",
    platforms: [.macOS(.v14)],
    targets: [
        // xxHash by Yann Collet, only the header
        .target(name: "CXXHash", exclude: ["LICENSE"]),
        .target(name: "RemuxCore", dependencies: ["CXXHash"]),
        .executableTarget(name: "RemuxApp", dependencies: ["RemuxCore"]),
        // Reads image subtitles, as a program of its own inside the app
        .executableTarget(name: "PgsToSrt"),
        // Checks without XCTest, which needs the full Xcode: swift run CoreCheck
        .executableTarget(name: "CoreCheck", dependencies: ["RemuxCore"]),
        .executableTarget(name: "DolbyCheck", dependencies: ["RemuxCore"]),
    ]
)
