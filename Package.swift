// swift-tools-version: 6.0

//
//  Package.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import PackageDescription

let package = Package(
    name: "RemoteApp",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "RemoteApp", targets: ["RemoteApp"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "RemoteApp",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/RemoteApp",
            linkerSettings: [.linkedLibrary("z")]
        ),
        .testTarget(name: "RemoteAppTests", dependencies: ["RemoteApp"], path: "Tests/RemoteAppTests")
    ],
    swiftLanguageModes: [.v5]
)
