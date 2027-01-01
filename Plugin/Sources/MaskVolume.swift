//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#if arch(arm64)
import Foundation
import simd

enum MaskVolume {
    struct Plane {
        let columnSpacing, rowSpacing: Double
        let position, normal: SIMD3<Double>
    }

    /// Match the viewer's trapezoidal volume between occupied planes. Tracking
    /// returns consecutive slices in either direction from the selected mask.
    static func cubicCentimetres(pixelCounts: [Int: Int], geometry: (Int) -> Plane?) -> Double? {
        let slices = pixelCounts.sorted { $0.key < $1.key }
        guard slices.count > 1, let start = slices.first?.key, start >= 0, let first = geometry(start) else { return nil }
        let normal = first.normal
        let length = simd_length(normal)
        guard length.isFinite, length > 0 else { return nil }
        let unitNormal = normal / length
        var previous: (position: Double, area: Double)?
        var direction: FloatingPointSign?
        var volume = 0.0
        for (offset, slice) in slices.enumerated() {
            guard slice.key - start == offset, slice.value > 0, let image = geometry(slice.key),
                  image.columnSpacing > 0, image.rowSpacing > 0,
                  simd_length(image.normal - normal) < 0.001 else { return nil }
            let position = simd_dot(image.position - first.position, unitNormal)
            let area = Double(slice.value) * image.columnSpacing * image.rowSpacing
            guard position.isFinite, area.isFinite else { return nil }
            if let previous {
                let step = position - previous.position
                guard abs(step) > 0.0001, direction == nil || direction == step.sign else { return nil }
                direction = step.sign
                volume += abs(step) * (area + previous.area) / 2
            }
            previous = (position, area)
        }
        let cm3 = volume / 1000
        return cm3.isFinite && cm3 > 0 ? cm3 : nil
    }

    static func text(_ cm3: Double, locale: Locale = .current) -> String {
        String(format: cm3 < 10 ? "%.3f cm³" : "%.1f cm³", locale: locale, cm3)
    }
}
#endif
