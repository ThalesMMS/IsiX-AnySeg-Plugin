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
import IsiXPluginKit

@main struct MaskVolumeTests {
    static func main() {
        // Reverse coronal stack with in-plane drift. Neither Z, slice
        // thickness nor the reported interval gives the plane separation.
        func plane(_ y: Double, spacing: Double = 0.5) -> IsiXImageGeometry {
            IsiXImageGeometry(columns: 40, rows: 30, columnSpacing: spacing, rowSpacing: 2,
                imagePosition: IsiXVector3(x: 2 * y, y: y, z: 10),
                rowDirection: IsiXVector3(x: 1, y: 0, z: 0), columnDirection: IsiXVector3(x: 0, y: 0, z: 1),
                sliceThickness: 5, sliceInterval: 99, sliceLocation: 0)
        }
        let masks = [7: 200, 6: 200, 8: 200]
        func measure(_ positions: [Double], counts: [Int: Int] = [6: 200, 7: 200, 8: 200]) -> Double? {
            MaskVolume.cubicCentimetres(pixelCounts: counts) { plane(positions[$0 - 6]) }
        }
        let regular = measure([6, 3, 0])!
        precondition(abs(regular - 1.2) < 1e-9)
        precondition(abs(measure([0, 3, 6])! - regular) < 1e-9)
        // 2 mm × 150 mm² + 6 mm × 250 mm² = 1800 mm³.
        let uneven = measure([0, 2, 8], counts: [6: 100, 7: 200, 8: 300])!
        precondition(abs(uneven - 1.8) < 1e-9)
        precondition(MaskVolume.text(regular, locale: Locale(identifier: "pt_BR")) == "1,200 cm³")
        precondition(MaskVolume.text(uneven, locale: Locale(identifier: "en_US")) == "1.800 cm³")
        precondition(measure([0], counts: [6: 200]) == nil)
        precondition(measure([0, 1, 2], counts: [6: 200, 8: 200]) == nil)
        precondition(measure([0, 0, 1]) == nil)
        precondition(measure([0, 2, 1]) == nil)
        precondition(measure([0, .nan, 2]) == nil)
        precondition(MaskVolume.cubicCentimetres(pixelCounts: masks) { $0 == 7 ? nil : plane(Double($0)) } == nil)
        precondition(MaskVolume.cubicCentimetres(pixelCounts: masks) { plane(Double($0), spacing: 0) } == nil)
        print("PASS: regular and uneven volumes, reversed planes, both locales and missing geometry")
    }
}
