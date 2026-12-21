// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "TinycastLocalExtensions",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "my-tools", targets: ["MyTools"]),
        .executable(name: "pt-clip-llm", targets: ["ClipLLM"])
    ],
    targets: [
        .target(name: "ExtensionProtocol"),
        .target(
            name: "ExtensionRuntime",
            dependencies: ["ExtensionProtocol"]),
        .executableTarget(
            name: "MyTools",
            dependencies: ["ExtensionProtocol", "ExtensionRuntime"]),
        .executableTarget(
            name: "ClipLLM",
            dependencies: ["ExtensionProtocol", "ExtensionRuntime"])
    ]
)
