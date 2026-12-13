// swift-tools-version:6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "swift-ci",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "swift-ci", targets: ["swift-ci"]),
        .library(name: "SwiftCIKit", targets: ["SwiftCIKit"]),
        .plugin(name: "SwiftCIPlugin", targets: ["SwiftCIPlugin"]),
        .plugin(name: "SwiftCILintBuildPlugin", targets: ["SwiftCILintBuildPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/g-cqd/ProjectKit.git", from: "0.1.0")
    ],
    targets: [
        .target(
            name: "SwiftCIKit",
            dependencies: [.product(name: "ProjectKit", package: "ProjectKit")],
            swiftSettings: settings
        ),
        .executableTarget(
            name: "swift-ci",
            dependencies: ["SwiftCIKit", .product(name: "ProjectKit", package: "ProjectKit")],
            swiftSettings: settings
        ),
        .plugin(
            name: "SwiftCIPlugin",
            capability: .command(
                intent: .custom(
                    verb: "swift-ci",
                    description: "Plan, run and check CI stages locally, as CI runs them."
                )
            ),
            dependencies: ["swift-ci"]
        ),
        .plugin(
            name: "SwiftCILintBuildPlugin",
            capability: .buildTool(),
            dependencies: ["swift-ci"]
        ),
        .testTarget(
            name: "SwiftCIKitTests",
            dependencies: ["SwiftCIKit", .product(name: "ProjectKit", package: "ProjectKit")],
            resources: [.copy("Fixtures")],
            swiftSettings: settings
        )
    ]
)
