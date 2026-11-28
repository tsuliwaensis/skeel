// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SkeelCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "SkeelCore", targets: ["SkeelCore"])],
    dependencies: [.package(url: "https://github.com/awslabs/aws-sdk-swift", .upToNextMinor(from: "1.8.33"))],
    targets: [
        .target(name: "SkeelCore", dependencies: [.product(name: "AWSS3", package: "aws-sdk-swift")]),
        .testTarget(name: "SkeelCoreTests", dependencies: ["SkeelCore"])
    ]
)
