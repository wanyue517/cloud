// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CloudlaneKit",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "CloudlaneKit",
            targets: ["CloudlaneKit"]
        )
    ],
    targets: [
        .target(
            name: "CloudlaneKit",
            path: "Sources/CloudlaneKit",
            swiftSettings: [
                .enableUpcomingFeature("BareSlashRegexLiterals")
            ]
        ),
        .testTarget(
            name: "CloudlaneKitTests",
            dependencies: ["CloudlaneKit"],
            path: "Tests/CloudlaneKitTests"
        )
    ]
)
