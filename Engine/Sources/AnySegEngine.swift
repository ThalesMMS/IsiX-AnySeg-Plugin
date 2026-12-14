//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


import CryptoKit
import Foundation
import Metal
import MLX

/// The plugin and callers testing the planar model share this inference boundary.
public actor AnySegEngine {
    public init() {}

    public static let revision = "e41ebc8914094fee09f147acc8f86b37d4661497"
    public static let fileName = "MedSAM2_latest.safetensors"
    public static let byteCount = 155906305
    public static let checksum = "6064a53ce41cbb6ede8affb1e1071d9bc961992fa5031fa2d85a649f5fae10d7"

    public static func verify(_ bytes: Data) throws {
        guard bytes.count == byteCount,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == checksum
        else { throw SegmentationError.invalidModel }
    }

    public func segment(_ image: PlanarImage, library: URL, checkpoint: URL) throws -> [UInt8] {
        try Task.checkCancellation()
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7),
              (try? device.makeLibrary(URL: library)) != nil else { throw SegmentationError.unsupportedGPU }
        let pixels = try image.normalized()
        let data = try Data(contentsOf: checkpoint)
        try Self.verify(data)
        try Task.checkCancellation()
        if GPU.metallib != library { GPU.metallib = library }
        let network = PointNetwork(weights: try loadArrays(data: data))
        let levels = try network.features(pixels)
        try Task.checkCancellation()
        let logits = try network.decode(levels, image: image)
        try Task.checkCancellation()
        return try image.restore(logits)
    }
}
