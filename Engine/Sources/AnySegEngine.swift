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

/// The selected preview retains its own frame and object pointers for tracking.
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

    private struct Seed {
        let id: UUID
        let network: PointNetwork
        let frame: MLXArray
        let image: PlanarImage
        let decoded: [DecodedMask]
    }
    private var seed: Seed?

    public struct Preview: Sendable {
        fileprivate let id: UUID
        public let masks: [MaskPlane]
    }

    public func segment(_ image: PlanarImage, library: URL, checkpoint: URL) throws -> [UInt8] {
        var prompt = BrushPrompt()
        prompt.append([BrushPoint(Double(image.x), Double(image.y))], excluding: false)
        let result = try preview(image, prompt: prompt, library: library, checkpoint: checkpoint)
        return result.masks[0].expanded(width: image.width, height: image.height)
    }

    public func preview(_ image: PlanarImage, prompt: BrushPrompt, library: URL, checkpoint: URL) throws -> Preview {
        try Task.checkCancellation()
        let tokens = try prompt.tokens(width: image.width, height: image.height)
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7),
              (try? device.makeLibrary(URL: library)) != nil else { throw SegmentationError.unsupportedGPU }
        let pixels = try image.normalized()
        let data = try Data(contentsOf: checkpoint)
        try Self.verify(data)
        try Task.checkCancellation()
        if GPU.metallib != library { GPU.metallib = library }
        let network = PointNetwork(weights: try loadArrays(data: data))
        let levels = try network.features(pixels)
        let candidates = try network.decode(levels, image: image, prompts: tokens)
        var masks = [MaskPlane]()
        var decoded = [DecodedMask]()
        for mask in candidates {
            try Task.checkCancellation()
            guard let values = try? image.restore(mask.logits, requirePoint: false) else { continue }
            // An explicit exclusion must never be silently ignored.
            guard tokens.allSatisfy({ token in
                if token.label > 1 { return true }
                let x = min(image.width - 1, Int(token.point.x.rounded()))
                let y = min(image.height - 1, Int(token.point.y.rounded()))
                return (values[y*image.width+x] != 0) == (token.label == 1)
            }) else { continue }
            let plane = try MaskPlane(values, width: image.width)
            if masks.contains(plane) { continue }
            eval(mask.pointer)
            masks.append(plane)
            decoded.append(mask)
        }
        guard !masks.isEmpty else { throw SegmentationError.noObject }
        let id = UUID()
        // A rejected refinement leaves the last reviewed candidate usable.
        seed = Seed(id: id, network: network, frame: levels[2], image: image, decoded: decoded)
        return Preview(id: id, masks: masks)
    }

    /// Stream adjacent frames, independently reseeding each direction with
    /// the exact candidate the user selected. No partial result on cancellation.
    public func propagate(_ preview: Preview, selection: Int, from index: Int, frameCount: Int,
                          range: ClosedRange<Int>,
                          load: @Sendable (Int) async throws -> PlanarImage) async throws -> [Int: MaskPlane] {
        try Task.checkCancellation()
        guard let seed, seed.id == preview.id, seed.decoded.indices.contains(selection),
              range.contains(index), range.lowerBound >= 0, range.upperBound < frameCount
        else { throw SegmentationError.invalidImage }
        let network = seed.network
        let initial = try network.memory(frame: seed.frame, mask: seed.decoded[selection], seed: true)
        let positions = MemoryPositions()
        var output = [index: preview.masks[selection]]
        for step in [1, -1] {
            var bank = MemoryBank(seed: initial, frameCount: frameCount)
            var previous = preview.masks[selection]
            var slice = index + step
            while range.contains(slice) {
                try Task.checkCancellation()
                let image = try await load(slice)
                try Task.checkCancellation()
                guard self.seed?.id == seed.id else { throw CancellationError() }
                guard image.width == seed.image.width, image.height == seed.image.height,
                      image.low == seed.image.low, image.span == seed.image.span
                else { throw SegmentationError.invalidImage }
                guard let pixels = try? image.normalized() else { break }
                let levels = try network.features(pixels)
                let frame = try network.condition(levels[2], bank: bank, positions: positions)
                do {
                    let tracked = try network.decode(levels, image: image, prompts: [], conditioned: frame)[0]
                    let values = try image.restore(tracked.logits, requirePoint: false)
                    let candidate = try MaskPlane(values, width: image.width)
                    guard candidate.continues(previous) else { break }
                    bank.remember(try network.memory(frame: levels[2], mask: tracked, seed: false))
                    output[slice] = candidate
                    previous = candidate
                } catch SegmentationError.noObject { break }
                slice += step
            }
        }
        try Task.checkCancellation()
        return output
    }
}
