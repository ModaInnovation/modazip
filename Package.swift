// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "modaZip",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/ModaInnovation/ModaKit.git", exact: "0.7.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
        .package(url: "https://github.com/ZipArchive/ZipArchive.git", exact: "2.6.0"),
        // PLzmaSDK 1.6.2 uses compiler flags that require a revision pin in SwiftPM.
        .package(url: "https://github.com/OlehKulykov/PLzmaSDK.git", revision: "4dbac7ac03ffd7f69ea5b03ec149683a351c37a9"),
    ],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "CZipWriter", dependencies: ["ZipArchive"]),
        .executableTarget(name: "modaZipSeven", dependencies: ["PLzmaSDK"]),
        .target(name: "CSeven"),
        .executableTarget(
            name: "modaZip",
            dependencies: [
                "CArchive",
                "CZipWriter",
                "CSeven",
                "ZIPFoundation",
                .product(name: "ModaDesign", package: "ModaKit"),
                .product(name: "ModaAppCore", package: "ModaKit"),
                .product(name: "ModaDiagnostics", package: "ModaKit"),
                .product(name: "ModaUpdate", package: "ModaKit"),
            ]
        ),
        .testTarget(name: "modaZipTests", dependencies: ["modaZip", "ZIPFoundation"],
                    resources: [.copy("Fixtures")]),
    ]
)
