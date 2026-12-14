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

public struct BrushPoint: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

/// The raw strokes stay available to the overlay. The model sees a bounded
/// sequence of prompts independent of the mouse sampling rate.
public struct BrushPrompt: Sendable {
    public private(set) var include: [[BrushPoint]] = []
    public private(set) var exclude: [[BrushPoint]] = []
    public init() {}

    public mutating func append(_ stroke: [BrushPoint], excluding: Bool) {
        guard !stroke.isEmpty else { return }
        if excluding { exclude.append(stroke) } else { include.append(stroke) }
    }

    struct Token {
        let point: BrushPoint
        let label: Int
    }

    private func sample(_ stroke: [BrushPoint]) -> [BrushPoint] {
        guard let first = stroke.first, let last = stroke.last else { return [] }
        let lengths = zip(stroke, stroke.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) }
        let distance = lengths.reduce(0, +)
        if distance < 2 { return [first] }
        let intervals = min(8, max(2, Int(ceil(distance / 12))))
        var result = [first]
        var offset = 0.0
        for (i, length) in lengths.enumerated() where length > 0 {
            while result.count < intervals {
                let t = (distance * Double(result.count) / Double(intervals) - offset) / length
                if t > 1 { break }
                let a = stroke[i], b = stroke[i+1]
                result.append(BrushPoint(a.x + t*(b.x-a.x), a.y + t*(b.y-a.y)))
            }
            offset += length
        }
        result.append(last)
        return result
    }

    func tokens(width: Int, height: Int) throws -> [Token] {
        let positive = include.flatMap { $0 }
        guard let p = positive.first, (include + exclude).joined().allSatisfy({
            $0.x >= 0 && $0.x < Double(width) && $0.y >= 0 && $0.y < Double(height)
        }) else { throw SegmentationError.invalidImage }
        var prompts = [Token]()
        var left = p.x, right = p.x, top = p.y, bottom = p.y
        for point in positive {
            left = min(left, point.x)
            right = max(right, point.x)
            top = min(top, point.y)
            bottom = max(bottom, point.y)
        }
        // A line across the target gives its approximate diameter. Keep
        // negative strokes outside the calculation of the foreground extent.
        let diameter = max(right - left, bottom - top)
        if diameter >= 2 {
            let radius = diameter / 2 + max(4, diameter * 0.1)
            let x = (left + right) / 2, y = (top + bottom) / 2
            prompts.append(Token(point: BrushPoint(max(0, x-radius), max(0, y-radius)), label: 2))
            prompts.append(Token(point: BrushPoint(min(Double(width-1), x+radius),
                                                   min(Double(height-1), y+radius)), label: 3))
        }
        for (strokes, label) in [(include, 1), (exclude, 0)] {
            let points = strokes.flatMap(sample)
            let count = min(32, points.count)
            for i in 0..<count {
                let index = i * (points.count - 1) / max(1, count - 1)
                prompts.append(Token(point: points[index], label: label))
            }
        }
        return prompts
    }
}
