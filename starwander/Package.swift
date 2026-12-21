// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Starwander",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Starwander",
            path: "Sources/Starwander",
            swiftSettings: [.unsafeFlags(["-Ounchecked"])]
        )
    ]
)
