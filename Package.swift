// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Orbit",
    platforms: [.macOS("26.0")],
    targets: [
        // The AI client lives in its own target with no dependencies, so it can't reference the vault.
        .target(name: "OrbitAI", path: "Sources/OrbitAI"),
        .testTarget(name: "OrbitAITests", dependencies: ["OrbitAI"], path: "Tests/OrbitAITests"),
        .executableTarget(
            name: "Orbit",
            dependencies: ["OrbitAI"],
            path: "Sources/Orbit",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
