//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


// Point and mask heads adapted to Swift from MedMLX/medsam2-mlx.
// Apache-2.0 attribution and changes are in NOTICE.
import MLX

struct DecodedMask {
    let logits: [Float]
    let pointer: MLXArray
}

extension PointNetwork {
    private func encode(_ coordinates: MLXArray) -> MLXArray {
        let gaussian = self["sam_prompt_encoder.pe_layer.positional_encoding_gaussian_matrix"]
        let angles = matmul(2 * coordinates - 1, gaussian) * Float(2 * Double.pi)
        return concatenated([sin(angles), cos(angles)], axis: -1)
    }

    private func attention(_ q: MLXArray, _ k: MLXArray, _ v: MLXArray, _ key: String) -> MLXArray {
        let out = attend(linear(q, key + ".q_proj"), linear(k, key + ".k_proj"),
                         linear(v, key + ".v_proj"), heads: 8)
        return linear(out, key + ".out_proj")
    }

    private func head(_ x: MLXArray, _ name: String, depth: Int = 3) -> MLXArray {
        var result = x
        for layer in 0..<depth {
            result = linear(result, name + ".layers.\(layer)")
            if layer < depth - 1 { result = maximum(result, 0) }
        }
        return result
    }

    private func upscale(_ x: MLXArray, _ key: String) -> MLXArray {
        let w = self[key + ".weight"]
        let side = x.dim(1)
        let projection = matmul(x, w.reshaped([w.dim(0), -1]))
        return projection.reshaped([1, side, side, w.dim(1), 2, 2])
            .transposed(0, 1, 4, 2, 5, 3).reshaped([1, 2*side, 2*side, -1]) + self[key + ".bias"]
    }

    func decode(_ levels: [MLXArray], image: PlanarImage, prompts: [BrushPrompt.Token],
                conditioned: MLXArray? = nil) throws -> [DecodedMask] {
        let mask = "sam_mask_decoder."
        let prompt = "sam_prompt_encoder."
        let transformer = mask + "transformer."
        let padding = self[prompt + "not_a_point_embed.weight"]
        var embeddings = [self[mask + "obj_score_token.weight"], self[mask + "iou_token.weight"],
                          self[mask + "mask_tokens.weight"]]
        for token in prompts {
            let coords = [Float(token.point.x) / Float(image.width), Float(token.point.y) / Float(image.height)]
            let point = encode(MLXArray(coords, [1,2]) + (Float(0.5) / 512))
            embeddings.append(point + self[prompt + "point_embeddings.\(token.label).weight"])
        }
        // Tracking has a dummy point as well as the usual padding token.
        if prompts.isEmpty { embeddings.append(padding) }
        embeddings.append(padding)
        let tokens = concatenated(embeddings, axis: 0).reshaped([1,-1,256])
        var grid = [Float]()
        for y in 0..<32 {
            for x in 0..<32 {
                grid.append((Float(x)+0.5)/32)
                grid.append((Float(y)+0.5)/32)
            }
        }
        let position = encode(MLXArray(grid, [1, 1024, 2]))
        var queries = tokens
        let frame = conditioned ?? (levels[2] + self["no_mem_embed"])
        var keys = frame.reshaped([1,1024,256]) + self[prompt + "no_mask_embed.weight"]
        for i in 0..<2 {
            let p = transformer + "layers.\(i)."
            let q = i == 0 ? queries : queries + tokens
            let attended = attention(q, q, queries, p + "self_attn")
            queries = norm(i == 0 ? attended : queries + attended, p + "norm1")
            let forward = attention(queries + tokens, keys + position, keys, p + "cross_attn_token_to_image")
            queries = norm(queries + forward, p + "norm2")
            queries = norm(queries + head(queries, p + "mlp", depth: 2), p + "norm3")
            let back = attention(keys + position, queries + tokens, queries, p + "cross_attn_image_to_token")
            keys = norm(keys + back, p + "norm4")
        }
        let last = attention(queries + tokens, keys + position, keys, transformer + "final_attn_token_to_image")
        let result = norm(queries + last, transformer + "norm_final_attn")
        let presence = head(result[0...,0,0...], mask + "pred_obj_score_head")
        guard presence.item(Float.self) > 0 else { throw SegmentationError.noObject }
        let scores = sigmoid(head(result[0...,1,0...], mask + "iou_prediction_head")).asArray(Float.self)
        let ranked = (1...3).sorted { scores[$0] > scores[$1] }
        let prefix = mask + "output_upscaling."
        let first = upscale(keys.reshaped([1,32,32,256]), prefix + "0") + levels[1]
        let centered = first - first.mean(axis: -1, keepDims: true)
        let variance = (centered * centered).mean(axis: -1, keepDims: true)
        let normalized = centered / sqrt(variance + Float(1e-6))
        let hidden = gelu(normalized * self[prefix + "1.weight"] + self[prefix + "1.bias"])
        let features = gelu(upscale(hidden, prefix + "3") + levels[0])
        func logits(_ index: Int) -> [Float] {
            let vector = head(result[0...,2+index,0...], mask + "output_hypernetworks_mlps.\(index)")
            return matmul(features.reshaped([-1,32]), vector.T).asArray(Float.self)
        }
        func pointer(_ index: Int) -> MLXArray {
            head(result[0...,2+index,0...], "obj_ptr_proj")
        }
        if prompts.count > 1 {
            // Box and multiple points use the single-mask token. Preserve
            // its pointer even when the stability fallback changes the mask.
            let single = logits(0)
            let union = single.lazy.filter { $0 > -0.05 }.count
            let inside = single.lazy.filter { $0 > 0.05 }.count
            let stable = union == 0 || Float(inside) >= 0.98 * Float(union)
            return [DecodedMask(logits: stable ? single : logits(ranked[0]), pointer: pointer(0))]
        }
        return ranked.prefix(prompts.isEmpty ? 1 : 3).map {
            DecodedMask(logits: logits($0), pointer: pointer($0))
        }
    }
}
