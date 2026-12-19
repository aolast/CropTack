// swift-tools-version: 6.4
import PackageDescription

// Keep the default worker's entire dependency graph usable without Foundation Models.
let package = Package(
    name: "Core",
    platforms: [.macOS("15.2")],
    products: [
        .library(name: "ProofCore", targets: ["ProofCore"]),
        .library(name: "StandardProviders", targets: ["StandardProviders"]),
        .executable(name: "CropTackProof", targets: ["CropTackProof"]),
    ],
    dependencies: [
        .package(url: "https://github.com/awslabs/aws-sdk-swift.git", exact: "1.8.50"),
        // Match the runtime pinned by AWSBedrockRuntime for explicit bearer authentication.
        .package(url: "https://github.com/smithy-lang/smithy-swift", exact: "0.277.0"),
    ],
    targets: [
        .target(name: "ProofCore"),
        .target(name: "StandardProviders", dependencies: [
            "ProofCore",
            .product(name: "AWSBedrockRuntime", package: "aws-sdk-swift"),
            .product(name: "ClientRuntime", package: "smithy-swift"),
            .product(name: "SmithyHTTPAPI", package: "smithy-swift"),
            .product(name: "SmithyHTTPAuth", package: "smithy-swift"),
            .product(name: "SmithyIdentity", package: "smithy-swift"),
        ]),
        .executableTarget(name: "CropTackProof", dependencies: ["ProofCore", "StandardProviders"]),
    ]
)
