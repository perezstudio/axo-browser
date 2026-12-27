// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "AxoUI",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "AxoUI", targets: ["AxoUI"]),
    ],
    dependencies: [
        .package(path: "../AxoCore"),
        .package(path: "../AxoWeb"),
        .package(url: "https://github.com/groue/GRDBQuery", from: "0.11.0"),
        // Axo's icons (AxoSymbols). Exact: pre-1.0 releases can redraw icons.
        .package(url: "https://github.com/Perez-Studio/opal-icons", exact: "0.0.1"),
    ],
    targets: [
        .target(
            name: "AxoUI",
            dependencies: [
                "AxoCore",
                "AxoWeb",
                .product(name: "GRDBQuery", package: "GRDBQuery"),
                .product(name: "OpalIcons", package: "opal-icons"),
            ],
            // The photos the empty page shows (EmptyPagePhoto); PHOTOS.md lists their credits.
            resources: [.copy("Resources/EmptyPagePhotos")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "AxoUIPackageTests",
            dependencies: [
                "AxoUI",
                .product(name: "AxoWebTestSupport", package: "AxoWeb"),
                .product(name: "OpalIcons", package: "opal-icons"),
            ]
        ),
    ]
)
