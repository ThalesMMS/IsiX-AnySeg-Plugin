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

/// A tightly cropped mask for review and the final ROI. Only the current
/// frame and the model's fixed-size memory need uncropped buffers.
public struct MaskPlane: Sendable, Equatable {
    public let column, row, width, height, area: Int
    public let values: [UInt8]

    init(_ pixels: [UInt8], width: Int) throws {
        var x0 = width, y0 = pixels.count, x1 = -1, y1 = -1, count = 0
        for i in pixels.indices where pixels[i] != 0 {
            let x = i % width, y = i / width
            x0 = min(x0, x)
            x1 = max(x1, x)
            y0 = min(y0, y)
            y1 = max(y1, y)
            count += 1
        }
        guard count > 0 else { throw SegmentationError.noObject }
        column = x0
        row = y0
        area = count
        self.width = x1 - x0 + 1
        height = y1 - y0 + 1
        var cropped = [UInt8]()
        cropped.reserveCapacity(self.width * height)
        for y in y0...y1 { cropped += pixels[(y*width+x0)...(y*width+x1)] }
        values = cropped
    }

    func expanded(width: Int, height: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: width * height)
        for y in 0..<self.height {
            let start = (row+y)*width + column
            result.replaceSubrange(start..<(start+self.width), with: values[y*self.width..<(y+1)*self.width])
        }
        return result
    }

    /// A conservative stopping rule, independent of the predicted presence.
    /// Never bridge a gap or jump from a small target to its enclosing organ.
    func continues(_ other: MaskPlane) -> Bool {
        guard area <= 3 * other.area, other.area <= 4 * area else { return false }
        let x0 = max(column, other.column), x1 = min(column+width, other.column+other.width)
        let y0 = max(row, other.row), y1 = min(row+height, other.row+other.height)
        guard x0 < x1, y0 < y1 else { return false }
        var common = 0
        for y in y0..<y1 {
            for x in x0..<x1 where values[(y-row)*width+x-column] != 0
                && other.values[(y-other.row)*other.width+x-other.column] != 0 {
                common += 1
            }
        }
        return 10 * common >= area + other.area
    }
}
