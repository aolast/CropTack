// swift-tools-version: 6.4
import PackageDescription

let core: Target.Dependency = .product(name: "ProofCore", package: "Core")
let standard: Target.Dependency = .product(name: "StandardProviders", package: "Core")
let package = Package(
    name: "CropTackLLM",
    platforms: [.macOS(.v27)],
    products: [.library(name: "CropTackLLM", type: .static, targets: ["CropTackLLM"])],
    dependencies: [
        .package(path: "Core"),
        .package(url: "https://github.com/anthropics/ClaudeForFoundationModels.git", exact: "0.2.3"),
        .package(url: "https://github.com/awslabs/aws-sdk-swift.git", exact: "1.8.50"),
        .package(url: "https://github.com/smithy-lang/smithy-swift", exact: "0.277.0"),
    ],
    targets: [
        .target(name: "ClaudeProvider", dependencies: [
            core, .product(name: "ClaudeForFoundationModels", package: "ClaudeForFoundationModels"),
        ]),
        .target(name: "CropTackLLM", dependencies: [core, standard, "ClaudeProvider"]),
        .executableTarget(name: "CropTackClaude", dependencies: [core, "ClaudeProvider"]),
        .executableTarget(name: "LLMChecks", dependencies: [
            "CropTackLLM", "ClaudeProvider", standard,
            .product(name: "AWSBedrockRuntime", package: "aws-sdk-swift"),
            .product(name: "SmithyHTTPAPI", package: "smithy-swift"),
        ], path: "Tests/CropTackLLMTests"),
    ]
)
