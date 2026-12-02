// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tracky",
    platforms: [
        .macOS(.v26)
    ],
    targets: [
        .executableTarget(
            name: "Tracky",
            path: "Sources/Tracky",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "TrackyTests",
            dependencies: ["Tracky"],
            path: "Tests/TrackyTests"
        )
    ]
)
