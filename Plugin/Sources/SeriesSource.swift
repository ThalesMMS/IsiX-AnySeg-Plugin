//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#if arch(arm64) && !OSIRIX
import AnySegEngine
import CryptoKit
import Foundation
import IsiXPluginKit

/// Keep identifiers and pixel digests for review, never an entire study.
@MainActor final class SeriesSource {
    private struct Stamp: Equatable {
        let version: IsiXImageVersion
        let geometry: IsiXImageGeometry
        let sop: String?
        let hash: SHA256.Digest

        init(_ image: IsiXImage) throws {
            guard let gray = image.scalarPixels else { throw SegmentationError.invalidImage }
            version = image.version
            geometry = image.geometry
            sop = image.attributes.sopInstanceUID
            hash = gray.samples.withUnsafeBytes { SHA256.hash(data: $0) }
        }
    }

    let position: IsiXSlicePosition
    let count: Int
    private let viewer: IsiXViewer
    private let levels: IsiXWindowLevel
    private let summary: IsiXSeriesSummary
    private let attributes: IsiXImageAttributes
    private let geometry: IsiXImageGeometry
    private var stamps = [Int: Stamp]()

    init(_ host: SessionViewer, at position: SlicePosition) throws {
        let viewer = host.viewer
        self.viewer = viewer
        self.position = position
        levels = try viewer.windowLevel()
        summary = try viewer.series()
        count = summary.sliceCount
        let seed = try viewer.image(slice: position.slice, phase: position.phase)
        attributes = seed.attributes
        geometry = seed.geometry
        stamps[position.slice] = try Stamp(seed)
    }

    func check(allowScroll: Bool = false) throws {
        guard viewer.isOpen else { throw CancellationError() }
        var current = try viewer.series()
        if allowScroll { current.currentSlice = summary.currentSlice }
        guard current == summary else { throw CancellationError() }
    }

    private func compatible(_ other: IsiXImageGeometry) -> Bool {
        geometry.columns == other.columns && geometry.rows == other.rows
            && abs(geometry.columnSpacing - other.columnSpacing) < 0.001
            && abs(geometry.rowSpacing - other.rowSpacing) < 0.001
            && (geometry.rowDirection - other.rowDirection).length < 0.001
            && (geometry.columnDirection - other.columnDirection).length < 0.001
    }

    private func read(_ index: Int) throws -> IsiXImage {
        let image = try viewer.image(slice: index, phase: position.phase)
        guard image.slice == index, image.phase == position.phase,
              image.attributes.studyInstanceUID == attributes.studyInstanceUID,
              image.attributes.seriesInstanceUID == attributes.seriesInstanceUID,
              compatible(image.geometry) else { throw SegmentationError.invalidImage }
        let stamp = try Stamp(image)
        if let saved = stamps[index], saved != stamp { throw CancellationError() }
        stamps[index] = stamp
        return image
    }

    func plane(_ index: Int, anchor: BrushPoint) throws -> PlanarImage {
        try Task.checkCancellation()
        try check()
        let image = try read(index)
        guard let gray = image.scalarPixels else { throw SegmentationError.invalidImage }
        return try PlanarImage(pixels: gray.samples, width: gray.width, height: gray.height,
                               x: anchor.x, y: anchor.y, center: levels.center, window: levels.width)
    }

    func volume(of masks: [Int: MaskPlane]) -> Double? {
        MaskVolume.cubicCentimetres(pixelCounts: masks.mapValues(\.area)) { index in
            guard let g = stamps[index]?.geometry else { return nil }
            let p = g.imagePosition, n = g.normal
            return MaskVolume.Plane(columnSpacing: g.columnSpacing, rowSpacing: g.rowSpacing,
                                    position: .init(p.x, p.y, p.z), normal: .init(n.x, n.y, n.z))
        }
    }

    func commit(_ masks: [Int: MaskPlane], name: String, allowScroll: Bool) throws {
        try check(allowScroll: allowScroll)
        guard masks[position.slice] != nil else { throw SegmentationError.noObject }
        let group = masks.count > 1 ? IsiXROIGroup() : nil
        // Check every affected slice immediately before the single, synchronous
        // insertion. A change on a different slice invalidates the whole result.
        let drafts = try masks.sorted { $0.key < $1.key }.map { index, plane in
            guard stamps[index] != nil else { throw CancellationError() }
            _ = try read(index)
            let mask = try IsiXROIMask(width: plane.width, height: plane.height,
                                       column: plane.column, row: plane.row, values: plane.values)
            return IsiXROIDraft(mask: mask, name: name, slice: index, phase: position.phase, group: group)
        }
        try viewer.addROIs(drafts)
    }
}
#endif
