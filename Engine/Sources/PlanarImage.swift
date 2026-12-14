//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


import Foundation

public enum SegmentationError: Error {
    case invalidImage, invalidModel, unsupportedGPU, noObject
}

/// Coordinates use pixel centers in the original planar image.
public struct PlanarImage: Sendable {
    let pixels: [Float]
    let width, height: Int
    let x, y, low, span: Float

    public init(pixels: [Float], width: Int, height: Int, x: Double, y: Double,
                center: Double, window: Double) throws {
        guard (2...16384).contains(width), (2...16384).contains(height),
              width * height == pixels.count, width * height <= 64 * 1024 * 1024,
              x >= 0, x < Double(width), y >= 0, y < Double(height),
              Float(window).isNormal, window > 0, Float(center - window / 2).isFinite
        else { throw SegmentationError.invalidImage }
        self.width = width
        self.height = height
        self.x = Float(x)
        self.y = Float(y)
        self.pixels = pixels
        low = Float(center - window / 2)
        span = Float(window)
    }

    // Half-pixel bilinear sampling, including the first and last rows.
    static func samples(_ source: [Float], _ w: Int, _ h: Int, _ columns: Int, _ rows: Int,
                        _ write: (Int, Float) -> Void) {
        func axis(_ i: Int, _ n: Int, _ count: Int) -> (Int, Int, Float) {
            let a = max(0, (Float(i) + 0.5) * Float(n) / Float(count) - 0.5)
            let j = Int(a)
            return (j, min(j + 1, n - 1), a - Float(j))
        }
        let xs = (0..<columns).map { axis($0, w, columns) }
        for row in 0..<rows {
            let (a, b, dy) = axis(row, h, rows)
            for (col, (l, r, dx)) in xs.enumerated() {
                let top = source[a*w+l] * (1-dx) + source[a*w+r] * dx
                let bottom = source[b*w+l] * (1-dx) + source[b*w+r] * dx
                write(row*columns+col, top * (1-dy) + bottom * dy)
            }
        }
    }

    func normalized() throws -> [Float] {
        var plane = [Float](repeating: 0, count: 512*512)
        Self.samples(pixels, width, height, 512, 512) { index, value in
            plane[index] = min(1, max(0, (value-low) / span))
        }
        guard let first = plane.first, plane.contains(where: { $0 != first }) else {
            throw SegmentationError.invalidImage
        }
        return plane
    }

    func restore(_ logits: [Float], requirePoint: Bool = true) throws -> [UInt8] {
        guard logits.count == 128*128, logits.allSatisfy(\.isFinite) else { throw SegmentationError.noObject }
        var output = [UInt8](repeating: 0, count: width*height)
        Self.samples(Self.fillHoles(logits), 128, 128, width, height) { i, v in output[i] = v > 0 ? 255 : 0 }
        let column = min(width - 1, Int(x.rounded()))
        let row = min(height - 1, Int(y.rounded()))
        guard (requirePoint ? output[row * width + column] != 0 : output.contains(255)), output.contains(0) else { throw SegmentationError.noObject }
        return output
    }
}

extension PlanarImage {
    // The reference predictor fills small 8-connected background components
    // before interpolating the 128 × 128 logits back to the original plane.
    static func fillHoles(_ logits: [Float]) -> [Float] {
        var result = logits
        var visited = [Bool](repeating: false, count: logits.count)
        for seed in logits.indices where !visited[seed] && logits[seed] <= 0 {
            visited[seed] = true
            var region = [seed]
            var next = 0
            while next < region.count {
                let row = region[next]/128, col = region[next]%128
                next += 1
                for y in max(0,row-1)...min(127,row+1) {
                    for x in max(0,col-1)...min(127,col+1) {
                        let index = y*128+x
                        if !visited[index] && logits[index] <= 0 {
                            visited[index] = true
                            region.append(index)
                        }
                    }
                }
            }
            if region.count <= 8 {
                for pixel in region { result[pixel] = 0.1 }
            }
        }
        return result
    }
}
