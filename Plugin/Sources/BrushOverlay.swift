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
import AnySegEngine
import AppKit
import IsiXPluginKit

/// Overlay geometry is in source pixels. The host takes care of zoom,
/// rotation, flips and panning. Retain just the last visible slice's path.
@MainActor final class BrushOverlay {
    var masks = [Int: MaskPlane]() { didSet { cached = nil } }
    var line = [BrushPoint]()
    var excluding = false
    var origin: IsiXSlicePosition?
    private var cached: (slice: Int, path: CGPath)?

    func draw(_ overlay: IsiXOverlayContext) {
        guard let origin, origin.phase == overlay.position.phase else { return }
        let cg = overlay.cgContext
        cg.saveGState()
        defer { cg.restoreGState() }
        let slice = overlay.position.slice
        if let plane = masks[slice] {
            if cached?.slice != slice { cached = (slice, Self.path(plane)) }
            if let path = cached?.path {
                cg.setShouldAntialias(false)
                cg.setFillColor(red: 0, green: 0.85, blue: 0.95, alpha: 0.40)
                cg.addPath(path)
                cg.fillPath()
                cg.setShouldAntialias(true)
            }
        }
        guard overlay.position == origin, let start = line.first else { return }
        let color = excluding ? NSColor.systemRed : NSColor.systemGreen
        cg.setStrokeColor(color.withAlphaComponent(0.88).cgColor)
        cg.setLineWidth(5 * overlay.pointSize)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.move(to: CGPoint(x: start.x, y: start.y))
        for point in line { cg.addLine(to: CGPoint(x: point.x, y: point.y)) }
        cg.strokePath()
    }

    private static func path(_ mask: MaskPlane) -> CGPath {
        let path = CGMutablePath()
        for y in 0..<mask.height {
            var x = 0
            while x < mask.width {
                while x < mask.width && mask.values[y*mask.width+x] == 0 { x += 1 }
                let start = x
                while x < mask.width && mask.values[y*mask.width+x] != 0 { x += 1 }
                if start < x {
                    path.addRect(CGRect(x: CGFloat(mask.column+start)-0.5, y: CGFloat(mask.row+y)-0.5,
                                        width: CGFloat(x-start), height: 1))
                }
            }
        }
        return path
    }
}
#endif
