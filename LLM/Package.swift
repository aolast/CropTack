// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "CropTackLLM",
    platforms: [.macOS(.v27)],
    products: [.library(name: "CropTackLLM", type: .static, targets: ["CropTackLLM"])],
    dependencies: [
        .package(url: "https://github.com/anthropics/ClaudeForFoundationModels.git", exact: "0.2.3"),
        .package(url: "https://github.com/awslabs/aws-sdk-swift.git", exact: "1.8.50"),
        // Match the runtime pinned by AWSBedrockRuntime for explicit bearer authentication.
        .package(url: "https://github.com/smithy-lang/smithy-swift", exact: "0.277.0"),
    ],
    targets: [
        .target(name: "CropTackLLM", dependencies: [
            .product(name: "ClaudeForFoundationModels", package: "ClaudeForFoundationModels"),
            .product(name: "AWSBedrockRuntime", package: "aws-sdk-swift"),
            .product(name: "ClientRuntime", package: "smithy-swift"),
            .product(name: "SmithyHTTPAPI", package: "smithy-swift"),
            .product(name: "SmithyHTTPAuth", package: "smithy-swift"),
            .product(name: "SmithyIdentity", package: "smithy-swift"),
        ]),
        .executableTarget(name: "CropTackProof", dependencies: ["CropTackLLM"]),
        .executableTarget(name: "LLMChecks", dependencies: [
            "CropTackLLM",
            .product(name: "AWSBedrockRuntime", package: "aws-sdk-swift"),
            .product(name: "SmithyHTTPAPI", package: "smithy-swift"),
        ], path: "Tests/CropTackLLMTests"),
    ]
)
