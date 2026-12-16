// swift-tools-version: 6.2
// AnswerBarKit holds the platform-independent part of AnswerBar: domain models,
// deterministic labelling, validation, prompt construction, AI provider clients,
// multi-model verification, capture-session state and local text search.
// It depends only on Foundation (plus Observation), so it can later be reused by a
// non-macOS front end.
import PackageDescription

let package = Package(
    name: "AnswerBarKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AnswerBarKit", targets: ["AnswerBarKit"])
    ],
    targets: [
        .target(
            name: "AnswerBarKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "AnswerBarKitTests",
            dependencies: ["AnswerBarKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
