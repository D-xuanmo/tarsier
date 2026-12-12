// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tarsier",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Tarsier", targets: ["Tarsier"])
    ],
    targets: [
        .executableTarget(
            name: "Tarsier",
            path: "Sources/Tarsier",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "TarsierTests",
            dependencies: ["Tarsier"]
        )
    ],
    swiftLanguageModes: [.v5]
)
