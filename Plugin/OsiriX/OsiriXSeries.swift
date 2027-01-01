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
import CryptoKit
import simd

/// OsiriX owns DCMPix and its float buffer. Only copied pixels leave the main actor.
@MainActor final class SeriesSource {
    private struct Stamp: Equatable {
        let id: ObjectIdentifier
        let study, series, sop: String?
        let frame, width, height: Int
        let dx, dy: Double
        let row, column: SIMD3<Double>
        let origin: SIMD3<Double>?
        let hash: SHA256.Digest

        init(_ pix: DCMPix, samples: UnsafeBufferPointer<Float>) {
            id = ObjectIdentifier(pix)
            study = pix.studyInstanceUID
            series = pix.seriesInstanceUID
            sop = pix.sopInstanceUID
            frame = pix.frameNo
            width = pix.pwidth
            height = pix.pheight
            dx = pix.pixelSpacingX
            dy = pix.pixelSpacingY
            var axes = [Double](repeating: 0, count: 9)
            pix.orientationDouble(&axes)
            row = .init(axes[0], axes[1], axes[2])
            column = .init(axes[3], axes[4], axes[5])
            origin = pix.isOriginDefined ? .init(pix.originX, pix.originY, pix.originZ) : nil
            hash = SHA256.hash(data: UnsafeRawBufferPointer(samples))
        }

        func compatible(with seed: Stamp) -> Bool {
            study == seed.study && series == seed.series && width == seed.width && height == seed.height
                && abs(dx-seed.dx) < 0.001 && abs(dy-seed.dy) < 0.001
                && simd_length(row-seed.row) < 0.001 && simd_length(column-seed.column) < 0.001
        }

        var plane: MaskVolume.Plane? {
            guard let origin else { return nil }
            return MaskVolume.Plane(columnSpacing: dx, rowSpacing: dy, position: origin, normal: simd_cross(row, column))
        }
    }

    let position: SlicePosition
    let count: Int
    private let viewer: SessionViewer
    private let center, window: Double
    private var stamps = [Int: Stamp]()

    init(_ viewer: SessionViewer, at position: SlicePosition) throws {
        guard viewer.position == position, let list = viewer.controller.pixList() else { throw CancellationError() }
        self.viewer = viewer
        self.position = position
        count = list.count
        center = Double(viewer.view.curWL)
        window = Double(viewer.view.curWW)
    }

    func check(allowScroll: Bool = false) throws {
        guard let current = viewer.position, current.phase == position.phase,
              allowScroll || current.slice == position.slice,
              viewer.controller.pixList()?.count == count else { throw CancellationError() }
    }

    private func read(_ index: Int, copyPixels: Bool) throws -> (DCMPix, [Float]) {
        guard let list = viewer.controller.pixList(), index >= 0, index < list.count,
              let pix = list[index] as? DCMPix else { throw CancellationError() }
        pix.checkLoad()
        let w = pix.pwidth, h = pix.pheight
        guard !pix.notAbleToLoadImage, !pix.isRGB, (2...16384).contains(w), (2...16384).contains(h),
              w*h <= 64*1024*1024, let buffer = pix.fImage else { throw SegmentationError.invalidImage }
        let samples = UnsafeBufferPointer(start: buffer, count: w*h)
        let stamp = Stamp(pix, samples: samples)
        if let saved = stamps[index], saved != stamp { throw CancellationError() }
        if index != position.slice {
            guard let seed = stamps[position.slice], stamp.compatible(with: seed) else {
                throw SegmentationError.invalidImage
            }
        }
        stamps[index] = stamp
        return (pix, copyPixels ? Array(samples) : [])
    }

    func plane(_ index: Int, anchor: BrushPoint) throws -> PlanarImage {
        try Task.checkCancellation()
        try check()
        let (pix, samples) = try read(index, copyPixels: true)
        return try PlanarImage(pixels: samples, width: pix.pwidth, height: pix.pheight,
                               x: anchor.x, y: anchor.y, center: center, window: window)
    }

    func volume(of masks: [Int: MaskPlane]) -> Double? {
        MaskVolume.cubicCentimetres(pixelCounts: masks.mapValues(\.area)) { stamps[$0]?.plane }
    }

    func commit(_ masks: [Int: MaskPlane], name: String, allowScroll: Bool) throws {
        try check(allowScroll: allowScroll)
        let controller = viewer.controller
        guard masks[position.slice] != nil, let lists = controller.roiList(), lists.count == count else {
            throw CancellationError()
        }
        // OsiriX can collect ROIs by name across slices. Keep separate
        // applications of AnySeg distinct, even in the same series.
        var names = Set<String>()
        for case let list as NSArray in lists {
            for case let roi as ROI in list {
                if let label = roi.name { names.insert(label) }
            }
        }
        var label = name, suffix = 2
        while names.contains(label) {
            label = "\(name) \(suffix)"
            suffix += 1
        }
        let group = Date.timeIntervalSinceReferenceDate
        // Validate every destination before mutating any ROI list. The texture
        // initializer copies the cropped brush and uses its source-pixel offset.
        var drafts = [(slice: Int, list: NSMutableArray, roi: ROI)]()
        for (index, mask) in masks.sorted(by: { $0.key < $1.key }) {
            guard stamps[index] != nil, let list = lists[index] as? NSMutableArray else { throw CancellationError() }
            let (pix, _) = try read(index, copyPixels: false)
            guard mask.column + mask.width <= pix.pwidth, mask.row + mask.height <= pix.pheight else {
                throw SegmentationError.invalidImage
            }
            var values = mask.values
            let roi: ROI? = values.withUnsafeMutableBufferPointer { bytes in
                ROI(texture: bytes.baseAddress, textWidth: Int32(mask.width), textHeight: Int32(mask.height),
                    textName: label, positionX: Int32(mask.column), positionY: Int32(mask.row),
                    spacingX: Float(pix.pixelSpacingX), spacingY: Float(pix.pixelSpacingY),
                    imageOrigin: DCMPix.originCorrected(accordingToOrientation: pix))
            }
            guard let roi else { throw SegmentationError.invalidImage }
            roi.pix = pix
            roi.setCurView(viewer.view)
            if masks.count > 1 { roi.groupID = group }
            drafts.append((index, list, roi))
        }
        try check(allowScroll: allowScroll)
        controller.add(toUndoQueue: "roi")
        for draft in drafts { draft.list.add(draft.roi) }
        for draft in drafts {
            NotificationCenter.default.post(name: .OsirixAddROI, object: viewer.view,
                                            userInfo: ["ROI": draft.roi, "sliceNumber": draft.slice])
            NotificationCenter.default.post(name: .OsirixROIChange, object: draft.roi)
        }
        controller.needsDisplayUpdate()
    }
}
#endif
