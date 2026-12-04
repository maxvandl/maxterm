// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MaxTerm",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Exact: PtyTerminalView reaches SwiftTerm's internal Terminal by reflection (see `engine`).
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4"),
    ],
    targets: [
        .executableTarget(
            name: "MaxTerm",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            resources: [.copy("Resources/AppIcon.png")]
        ),
        .testTarget(name: "MaxTermTests", dependencies: ["MaxTerm"]),
    ]
)
