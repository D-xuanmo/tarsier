// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tarsier",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Tarsier", targets: ["Tarsier"]),
        .executable(name: "TarsierFanHelper", targets: ["TarsierFanHelper"]),
        .executable(name: "TarsierKeyLock", targets: ["TarsierKeyLock"])
    ],
    targets: [
        .target(
            name: "TarsierFanCore",
            path: "Sources/TarsierFanCore",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "TarsierFanHelper",
            dependencies: ["TarsierFanCore"],
            path: "Sources/TarsierFanHelper",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "TarsierKeyLock",
            dependencies: ["TarsierFanCore"],
            path: "Sources/TarsierKeyLock",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .target(
            name: "CNVMeSMART",
            path: "Sources/CNVMeSMART",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "Tarsier",
            dependencies: ["TarsierFanCore", "CNVMeSMART"],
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
            dependencies: ["Tarsier", "TarsierFanCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
