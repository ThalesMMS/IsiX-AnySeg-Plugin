//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import XCTest
@testable import AnySegEngine

final class VolumeTests: XCTestCase {
    private func brush() -> BrushPrompt {
        var brush = BrushPrompt()
        brush.append([BrushPoint(262,240), BrushPoint(298,240)], excluding: false)
        brush.append([BrushPoint(231,240)], excluding: true)
        return brush
    }

    func testStrokeExtentAndExclusion() throws {
        let tokens = try brush().tokens(width: 512, height: 512)
        XCTAssertEqual(tokens.map(\.label), [2,3,1,1,1,1,0])
        XCTAssertEqual(tokens[0].point, BrushPoint(258,218))
        XCTAssertEqual(tokens[1].point, BrushPoint(302,262))
        XCTAssertEqual(tokens[3].point, BrushPoint(274,240))
        XCTAssertThrowsError(try brush().tokens(width: 140, height: 240))
        var negative = BrushPrompt()
        negative.append([BrushPoint(10,20)], excluding: true)
        XCTAssertThrowsError(try negative.tokens(width: 512, height: 512))
    }

    func testStopsOnJump() throws {
        let a = try MaskPlane([0,255,255,0, 0,0,0,0], width: 4)
        XCTAssertEqual(a.column, 1)
        XCTAssertEqual(a.values, [255,255])
        XCTAssertTrue(try MaskPlane([0,0,255,255, 0,0,0,0], width: 4).continues(a))
        XCTAssertFalse(try MaskPlane([0,0,0,0, 0,255,255,0], width: 4).continues(a))
        XCTAssertFalse(try MaskPlane(Array(repeating: 255, count: 8), width: 4).continues(a))
    }

    func testBidirectionalReference() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/reference")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("volume.mask").path)
        else { throw XCTSkip("Generate synthetic reference data with script/reference.py") }
        let expected = try Data(contentsOf: root.appendingPathComponent("volume.mask"))
        let input = try Data(contentsOf: root.appendingPathComponent("volume.i16"))
        let count = 512*512
        XCTAssertEqual(input.count, 19*count*2)
        @Sendable func image(_ index: Int) throws -> PlanarImage {
            let pixels = input.withUnsafeBytes { raw in
                raw.bindMemory(to: Int16.self)[index*count..<(index+1)*count].map { Float($0) }
            }
            return try PlanarImage(pixels: pixels, width: 512, height: 512, x: 262, y: 240,
                                   center: 500, window: 1000)
        }
        let engine = AnySegEngine()
        let preview = try await engine.preview(image(9), prompt: brush(),
            library: root.appendingPathComponent("mlx.metallib"),
            checkpoint: root.appendingPathComponent(AnySegEngine.fileName))
        var conflicting = brush()
        conflicting.append([BrushPoint(262,240)], excluding: true)
        do {
            _ = try await engine.preview(image(9), prompt: conflicting,
                library: root.appendingPathComponent("mlx.metallib"),
                checkpoint: root.appendingPathComponent(AnySegEngine.fileName))
            XCTFail("A pixel cannot be both inside and outside")
        } catch SegmentationError.noObject {}
        let result = try await engine.propagate(preview, selection: 0, from: 9, frameCount: 19, range: 0...18) {
            try image($0)
        }
        XCTAssertEqual(result.count, 19)
        for slice in result.keys.sorted() {
            let mask = try XCTUnwrap(result[slice]).expanded(width: 512, height: 512)
            let truth = expected[slice*count..<(slice+1)*count]
            var common = 0, total = 0
            for i in mask.indices {
                let a = mask[i] > 0, b = truth[truth.startIndex+i] > 0
                if a && b { common += 1 }
                if a { total += 1 }
                if b { total += 1 }
            }
            let dice = Double(common * 2) / Double(total)
            print("Dice slice", slice, dice)
            XCTAssertGreaterThan(dice, 0.99)
        }
        let bounds = try await engine.propagate(preview, selection: 0, from: 9, frameCount: 19, range: 8...9) {
            XCTAssertEqual($0, 8)
            return try image($0)
        }
        XCTAssertEqual(bounds[8], result[8])
        XCTAssertEqual(bounds.count, 2)
        let interrupted = try await engine.propagate(preview, selection: 0, from: 9, frameCount: 19, range: 8...12) { index in
            guard index != 10 else {
                return try PlanarImage(pixels: Array(repeating: 0, count: count), width: 512, height: 512,
                                       x: 262, y: 240, center: 500, window: 1000)
            }
            XCTAssertEqual(index, 8)
            return try image(index)
        }
        XCTAssertEqual(interrupted, bounds)
        do {
            _ = try await engine.propagate(preview, selection: 0, from: 9, frameCount: 19, range: 0...18) { _ in
                throw CancellationError()
            }
            XCTFail("Cancellation returned partial results")
        } catch is CancellationError {}
    }
}
