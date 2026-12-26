// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Remuse",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "RemuxCore"),
        .executableTarget(name: "RemuxApp", dependencies: ["RemuxCore"]),
        // Reads image subtitles, as a program of its own inside the app
        .executableTarget(name: "PgsToSrt"),
        // Checks without XCTest, which needs the full Xcode: swift run CoreCheck
        .executableTarget(name: "CoreCheck", dependencies: ["RemuxCore"]),
        .executableTarget(name: "DolbyCheck", dependencies: ["RemuxCore"]),
    ]
)
