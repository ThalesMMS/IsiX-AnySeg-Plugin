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

final class PlanarTests: XCTestCase {
    func testNonSquareOriginAndRejection() throws {
        let image = try PlanarImage(pixels: [1,2,3,4,5,6], width: 3, height: 2, x: 2, y: 0, center: 3, window: 4)
        let pixels = try image.normalized()
        XCTAssertEqual(pixels.first, 0)
        XCTAssertEqual(pixels.last, 1)
        let mask = (0..<16384).map { Float($0 % 128 >= 80 && $0 / 128 < 64 ? 1 : -1) }
        XCTAssertEqual(try image.restore(mask), [0,0,255,0,0,0])
        XCTAssertThrowsError(try image.restore(mask.map { -$0 }))
        XCTAssertThrowsError(try PlanarImage(pixels: [1,2,3,4], width: 2, height: 2, x: -1, y: 0, center: 0, window: 2))
    }
}

final class PointInferenceTests: XCTestCase {
    func testTamperedWeights() {
        XCTAssertThrowsError(try AnySegEngine.verify(Data([1, 2, 3])))
    }

    func testSyntheticPointMatchesMLX() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/reference")
        let url = root.appendingPathComponent("reference.mask")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Run script/reference.py first") }
        let expected = try Data(contentsOf: url)
        var input = [Float](repeating: 0.1, count: 512*512)
        for i in input.indices {
            let x = i % 512 - 210, y = i / 512 - 283
            if x*x + y*y < 49*49 { input[i] = 0.9 }
        }
        let image = try PlanarImage(pixels: input, width: 512, height: 512,
                                    x: 210, y: 283, center: 0.5, window: 1)
        let output = try await AnySegEngine().segment(image, library: root.appendingPathComponent("mlx.metallib"),
            checkpoint: root.appendingPathComponent(AnySegEngine.fileName))
        XCTAssertEqual(expected.count, output.count)
        let intersection = zip(output, expected).filter { $0 != 0 && $1 != 0 }.count
        let count = output.filter { $0 != 0 }.count
        let dice = 2 * Double(intersection) / Double(count + expected.filter { $0 != 0 }.count)
        print("Reference Dice", dice, "Swift foreground", count)
        XCTAssertGreaterThan(dice, 0.995)
    }
}
