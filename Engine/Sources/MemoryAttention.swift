//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// Adapted from medsam2-mlx memory_attention.py, transformer.py and _ops.py (see NOTICE).
import Foundation
import MLX

/// Positional encodings for the fixed Hiera-T grid, shared across both passes.
struct MemoryPositions {
    let image: MLXArray
    let memory: MLXArray
    let pointerScale: MLXArray
    let cosine: MLXArray
    let sine: MLXArray

    init() {
        func scales(_ half: Int) -> MLXArray {
            MLXArray((0..<half).map { pow(Float(10000), Float(2*($0/2)) / Float(half)) })
        }
        let xs = (0..<1024).map { Float($0 % 32) }
        let ys = (0..<1024).map { Float($0 / 32) }
        func table(_ channels: Int) -> MLXArray {
            let frequencies = scales(channels / 2)
            func axis(_ values: [Float]) -> MLXArray {
                let phase = (MLXArray(values,[1024,1]) + 1) / Float(32.000001) * Float(2*Double.pi) / frequencies
                let pair = phase.reshaped([1024,-1,2])
                return stacked([sin(pair[0...,0...,0]), cos(pair[0...,0...,1])], axis: -1)
                    .reshaped([1,1024,-1])
            }
            return concatenated([axis(ys), axis(xs)], axis: -1)
        }
        image = table(256)
        memory = table(64)
        pointerScale = scales(128)
        let frequencies = MLXArray((0..<64).map { 1 / pow(Float(10000), Float($0)/64) })
        let phase = concatenated([MLXArray(xs,[1024,1])*frequencies,
                                  MLXArray(ys,[1024,1])*frequencies], axis: -1)
        cosine = cos(phase)
        sine = sin(phase)
        eval(image, memory, pointerScale, cosine, sine)
    }

    /// Rotate only spatial keys. Object pointers already carry temporal positions.
    func rotate(_ tensor: MLXArray, spatial: Int) -> MLXArray {
        let pairs = tensor[0...,0..<spatial,0...].reshaped([-1,1024,128,2])
        let a = pairs[0...,0...,0...,0], b = pairs[0...,0...,0...,1]
        let rotated = stacked([a*cosine - b*sine, a*sine + b*cosine], axis: -1)
            .reshaped([1,spatial,256])
        if tensor.dim(1) == spatial { return rotated }
        return concatenated([rotated, tensor[0...,spatial...,0...]], axis: 1)
    }
}

/// One direction at a time. Keep the seed, six spatial maps and fifteen
/// previous pointers. The frame count never determines the GPU allocation.
struct MemoryBank {
    let seed: FrameMemory
    let limit: Int
    private(set) var count = 0
    private(set) var recent = [MLXArray]()
    private(set) var pointers = [MLXArray]()

    init(seed: FrameMemory, frameCount: Int) {
        self.seed = seed
        limit = max(1, min(frameCount,16) - 1)
    }

    mutating func remember(_ frame: FrameMemory) {
        count += 1
        recent.append(frame.spatial)
        if recent.count > 6 { recent.removeFirst() }
        pointers.insert(frame.pointer, at: 0)
        if pointers.count > limit { pointers.removeLast() }
    }
}

extension PointNetwork {
    func condition(_ frame: MLXArray, bank: MemoryBank, positions: MemoryPositions) throws -> MLXArray {
        var spatial = [bank.seed.spatial] + bank.recent
        let temporal = self["maskmem_tpos_enc"]
        var pos = [positions.memory + temporal[6]]
        for age in (0..<bank.recent.count).reversed() {
            pos.append(positions.memory + temporal[age])
        }
        let spatialCount = 1024 * spatial.count
        let pointers = [bank.seed.pointer] + bank.pointers
        let distances = [Float(bank.count+1)] + bank.pointers.indices.map { Float($0+1) }
        let phase = MLXArray(distances, [1,distances.count,1]) / Float(bank.limit) / positions.pointerScale
        let time = linear(concatenated([sin(phase), cos(phase)], axis: -1), "obj_ptr_tpos_proj")
        pos.append(repeated(time, count: 4, axis: 1))
        spatial.append(concatenated(pointers, axis: 0).reshaped([1,-1,64]))
        let values = concatenated(spatial.map { $0.asType(.float32) }, axis: 1)
        let keys = values + concatenated(pos, axis: 1)
        var x = frame.reshaped([1,1024,256]) + Float(0.1) * positions.image
        func attention(_ q: MLXArray, _ k: MLXArray, _ v: MLXArray, _ prefix: String,
                       rows: Int) -> MLXArray {
            let query = positions.rotate(linear(q, prefix + "q_proj"), spatial: 1024)
            let key = positions.rotate(linear(k, prefix + "k_proj"), spatial: rows)
            let value = linear(v, prefix + "v_proj")
            return linear(attend(query, key, value, heads: 1), prefix + "out_proj")
        }
        for i in 0..<4 {
            try Task.checkCancellation()
            let prefix = "memory_attention.layers.\(i)."
            let z = norm(x, prefix + "norm1")
            x = x + attention(z, z, z, prefix + "self_attn.", rows: 1024)
            x = x + attention(norm(x, prefix + "norm2"), keys, values,
                              prefix + "cross_attn_image.", rows: spatialCount)
            let inner = linear(norm(x, prefix + "norm3"), prefix + "linear1")
            x = x + linear(maximum(inner, 0), prefix + "linear2")
            eval(x)
        }
        return norm(x, "memory_attention.norm").reshaped([1,32,32,256])
    }
}
