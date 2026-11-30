// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Glir",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Glir", targets: ["Glir"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "GlirCore",
                dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
                swiftSettings: v5),
        .executableTarget(name: "Glir", dependencies: ["GlirCore"], swiftSettings: v5),
        .testTarget(name: "GlirCoreTests", dependencies: ["GlirCore"],
                    resources: [.copy("Fixtures")], swiftSettings: v5),
    ]
)
