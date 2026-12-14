// swift-tools-version: 6.0

//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import PackageDescription

let package = Package(
    name: "IsiXAnySeg",
    platforms: [.macOS(.v15)],
    products: [.library(name: "AnySegEngine", targets: ["AnySegEngine"])],
    dependencies: [.package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.32.3")],
    targets: [
        .target(name: "AnySegEngine", dependencies: [.product(name: "MLX", package: "mlx-swift")],
                path: "Engine/Sources"),
        .testTarget(name: "AnySegEngineTests", dependencies: ["AnySegEngine"], path: "Engine/Tests")
    ])
