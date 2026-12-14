//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// Adapted from medsam2-mlx memory_encoder.py and sam2_base.py (see NOTICE).
import MLX

struct FrameMemory {
    let spatial: MLXArray
    let pointer: MLXArray
}

extension PointNetwork {
    private func spatialNorm(_ x: MLXArray, _ key: String) -> MLXArray {
        let centered = x - x.mean(axis: -1, keepDims: true)
        let variance = (centered * centered).mean(axis: -1, keepDims: true)
        return centered / sqrt(variance + Float(1e-6)) * self[key + ".weight"] + self[key + ".bias"]
    }

    func memory(frame: MLXArray, mask: DecodedMask, seed: Bool) throws -> FrameMemory {
        let root = "memory_encoder."
        let down = root + "mask_downsampler.encoder."
        // The initial prompted frame is consolidated after hole filling.
        // Tracked frames instead encode the unmodified, soft mask logits.
        let low = seed ? PlanarImage.fillHoles(mask.logits) : mask.logits
        var high = [Float](repeating: 0, count: 512*512)
        PlanarImage.samples(low, 128, 128, 512, 512) { i, value in
            high[i] = seed ? (value > 0 ? 1 : 0) : value
        }
        var x = MLXArray(high, [1,512,512,1])
        x = (seed ? x : sigmoid(x)) * 20 - 10
        for i in [0,3,6,9] {
            let key = down + String(i)
            let kernel = self[key + ".weight"].transposed(0,2,3,1)
            x = conv2d(x, kernel, stride: 2, padding: 1) + self[key + ".bias"]
            x = gelu(spatialNorm(x, down + String(i+1)))
        }
        x = project(frame, root + "pix_feat_proj") + project(x, down + "12")
        for i in 0..<2 {
            try Task.checkCancellation()
            let prefix = root + "fuser.layers.\(i)."
            let kernel = self[prefix + "dwconv.weight"].transposed(0,2,3,1)
            let depth = conv2d(x, kernel, padding: 3, groups: 256) + self[prefix + "dwconv.bias"]
            let hidden = gelu(linear(spatialNorm(depth, prefix + "norm"), prefix + "pwconv1"))
            x = x + self[prefix + "gamma"] * linear(hidden, prefix + "pwconv2")
        }
        let spatial = project(x, root + "out_proj").reshaped([1,1024,64]).asType(.bfloat16)
        eval(spatial, mask.pointer)
        return FrameMemory(spatial: spatial, pointer: mask.pointer)
    }
}
