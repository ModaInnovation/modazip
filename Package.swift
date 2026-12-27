// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "modaZip",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/ModaInnovation/ModaKit.git", exact: "0.6.2"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
    ],
    targets: [
        .systemLibrary(name: "CArchive"),
        .executableTarget(
            name: "modaZip",
            dependencies: [
                "CArchive",
                "ZIPFoundation",
                .product(name: "ModaDesign", package: "ModaKit"),
                .product(name: "ModaAppCore", package: "ModaKit"),
                .product(name: "ModaDiagnostics", package: "ModaKit"),
            ]
        ),
        .testTarget(name: "modaZipTests", dependencies: ["modaZip", "ZIPFoundation"],
                    resources: [.copy("Fixtures")]),
    ]
)
