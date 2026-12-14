//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


// Hiera-T 512 inference adapted to Swift from MedMLX/medsam2-mlx.
// Apache-2.0 attribution and changes are in NOTICE.
import Foundation
import MLX

struct PointNetwork {
    // Only the exact, hash-verified checkpoint may enter this graph.
    let weights: [String: MLXArray]
    subscript(_ key: String) -> MLXArray { weights[key]! }

    func linear(_ x: MLXArray, _ key: String) -> MLXArray {
        addMM(self[key + ".bias"], x, self[key + ".weight"].T)
    }

    func norm(_ x: MLXArray, _ key: String, eps: Float = 1e-5) -> MLXArray {
        MLXFast.layerNorm(x, weight: self[key + ".weight"], bias: self[key + ".bias"], eps: eps)
    }

    func gelu(_ x: MLXArray) -> MLXArray {
        x * (1 + MLX.erf(x / Float(sqrt(2.0)))) / 2
    }

    func project(_ x: MLXArray, _ key: String) -> MLXArray {
        let w = self[key + ".weight"]
        return matmul(x, w.reshaped([w.dim(0), -1]).T) + self[key + ".bias"]
    }

    func attend(_ q: MLXArray, _ k: MLXArray, _ v: MLXArray, heads: Int) -> MLXArray {
        func split(_ x: MLXArray) -> MLXArray {
            x.reshaped([x.dim(0), -1, heads, x.dim(-1)/heads]).transposed(0, 2, 1, 3)
        }
        let scale = Float(1 / sqrt(Double(q.dim(-1)/heads)))
        let y = MLXFast.scaledDotProductAttention(queries: split(q), keys: split(k),
                                                  values: split(v), scale: scale, mask: nil)
        return y.transposed(0, 2, 1, 3).reshaped(q.shape)
    }

    private func pooled(_ x: MLXArray) -> MLXArray {
        x.reshaped([x.dim(0), x.dim(1)/2, 2, x.dim(2)/2, 2, x.dim(3)]).max(axes: [2,4])
    }

    private func block(_ input: MLXArray, _ index: Int, window: Int, channels: Int) -> MLXArray {
        let prefix = "image_encoder.trunk.blocks.\(index)."
        let reduce = channels != input.dim(-1)
        let z = norm(input, prefix + "norm1", eps: 1e-6)
        let residual = reduce ? pooled(linear(z, prefix + "proj")) : input
        let side = input.dim(1)
        let count = (side + window - 1) / window
        let pad = count * window - side
        let widths: [IntOrPair] = [0, [0, pad], [0, pad], 0]
        let full = pad == 0 ? z : padded(z, widths: widths)
        let windows = full.reshaped([count, window, count, window, -1])
            .transposed(0, 2, 1, 3, 4).reshaped([-1, window, window, input.dim(-1)])
        let qkv = linear(windows, prefix + "attn.qkv").reshaped([-1, window, window, 3, channels])
        let q = qkv[0..., 0..., 0..., 0, 0...]
        let attention = attend(reduce ? pooled(q) : q, qkv[0..., 0..., 0..., 1, 0...],
                               qkv[0..., 0..., 0..., 2, 0...], heads: channels/96)
        let w = reduce ? window/2 : window
        let out = residual.dim(1)
        let joined = linear(attention, prefix + "attn.proj")
            .reshaped([count, count, w, w, channels]).transposed(0, 2, 1, 3, 4)
            .reshaped([1, count*w, count*w, channels])
        let x = residual + joined[0..., 0..<out, 0..<out, 0...]
        let hidden = linear(norm(x, prefix + "norm2", eps: 1e-6), prefix + "mlp.layers.0")
        return x + linear(gelu(hidden), prefix + "mlp.layers.1")
    }

    // Bicubic resize of the learned 7 × 7 background. Replicate the boundary
    // samples and use the half-pixel centers of the training implementation.
    private func position() -> MLXArray {
        var indices = [[Int32]](repeating: [], count: 4)
        var coefficients = [[Float]](repeating: [], count: 4)
        for i in 0..<128 {
            let u = (Float(i) + 0.5) * 7 / 128 - 0.5
            let left = Int(floor(u))
            for j in (left-1)...(left+2) {
                let t = abs(u - Float(j))
                let a: Float = -0.75
                let value: Float
                if t <= 1 { value = ((a+2)*t - (a+3))*t*t + 1 }
                else { value = ((a*t - 5*a)*t + 8*a)*t - 4*a }
                let tap = j - left + 1
                indices[tap].append(Int32(max(0, min(6, j))))
                coefficients[tap].append(value)
            }
        }
        // Match the two separable passes and the accumulation order at clamped edges.
        var background = self["image_encoder.trunk.pos_embed"]
        for axis in [2, 3] {
            let shape = axis == 2 ? [1,1,128,1] : [1,1,1,128]
            let terms = (0..<4).map { tap in
                take(background, MLXArray(indices[tap]), axis: axis) * MLXArray(coefficients[tap], shape)
            }
            background = terms[0] + terms[1] + terms[2] + terms[3]
        }
        let window = tiled(self["image_encoder.trunk.pos_embed_window"], repetitions: [1,1,16,16])
        return (background + window).transposed(0, 2, 3, 1)
    }

    func features(_ pixels: [Float]) throws -> [MLXArray] {
        let gray = MLXArray(pixels, [1,512,512,1])
        let mean = MLXArray([Float(0.485), 0.456, 0.406])
        let std = MLXArray([Float(0.229), 0.224, 0.225])
        let kernel = self["image_encoder.trunk.patch_embed.proj.weight"].transposed(0, 2, 3, 1)
        let input = (gray - mean) / std
        let patch = conv2d(input, kernel, stride: 4, padding: 3) + self["image_encoder.trunk.patch_embed.proj.bias"]
        let pos = position()
        var x = patch + pos
        var levels = [MLXArray]()
        // A transition block still partitions in the preceding stage's grid.
        let sizes = [8,8,4,4,14,32,14,32,14,32,14,7]
        let ends = [0,2,9,11]
        for (i, window) in sizes.enumerated() {
            try Task.checkCancellation()
            let stage = ends.firstIndex(where: { i <= $0 })!
            x = block(x, i, window: window, channels: 96 << stage)
            if i == ends[stage] {
                levels.append(project(x, "image_encoder.neck.convs.\(3-stage).conv"))
                eval(x, levels[stage])
            }
        }
        let top = repeated(repeated(levels[3], count: 2, axis: 1), count: 2, axis: 2)
        return [project(levels[0], "sam_mask_decoder.conv_s0"),
                project(levels[1], "sam_mask_decoder.conv_s1"),
                levels[2] + top + self["no_mem_embed"]]
    }
}
