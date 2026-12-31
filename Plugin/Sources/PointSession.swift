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
import AppKit
import IsiXPluginKit
import AnySegEngine

/// A gesture and its preview belong to one viewer, series and phase. No ROI
/// is added until the user applies the preview.
@MainActor final class PointSession: NSObject {
    private let viewer: IsiXViewer
    private let bundle: Bundle
    private let engine = AnySegEngine()
    private let checkpoint: Checkpoint
    private let overlay = BrushOverlay()
    private var panel: ReviewPanel?
    private var observations = [IsiXObservation]()
    private var work: Task<Void, Never>?
    private var press: IsiXViewerInput?
    private var source: SeriesSource?
    private var prompt = BrushPrompt()
    private var preview: AnySegEngine.Preview?
    private var choice = 0
    private var reviewingVolume = false
    private(set) var active = false
    var onStop: (() -> Void)?

    init(viewer: IsiXViewer, bundle: Bundle, checkpoint: Checkpoint) {
        self.viewer = viewer
        self.bundle = bundle
        self.checkpoint = checkpoint
    }

    func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

    func arm(_ context: IsiXPluginContext, window: NSWindow?) throws {
        observations.append(try context.observe([.viewerOpened, .viewerWillClose, .sliceChanged]) { [weak self] event in
            guard let self else { return }
            switch event {
            case .viewerOpened(let id), .viewerWillClose(let id):
                if id == viewer.id { stop() }
            case .sliceChanged(let id, let position):
                guard id == viewer.id, let origin = overlay.origin else { return }
                if position.phase != origin.phase || (!reviewingVolume && position != origin) { stop() }
            default: break
            }
        })
        observations.append(try context.interceptInput { [weak self] in self?.handle($0) ?? false })
        observations.append(try viewer.addOverlay { [weak self] in self?.overlay.draw($0) })
        active = true
        panel = ReviewPanel(session: self, window: window)
        reset()
    }

    @objc func stop() {
        guard active else { return }
        active = false
        work?.cancel()
        work = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if viewer.isOpen { viewer.setNeedsDisplay() }
        panel?.close()
        panel = nil
        onStop?()
    }

    @objc func reset() {
        guard active, work == nil else { return }
        press = nil
        source = nil
        overlay.origin = nil
        overlay.masks = [:]
        overlay.line = []
        prompt = BrushPrompt()
        preview = nil
        choice = 0
        reviewingVolume = false
        panel?.update(text("click"))
        viewer.setNeedsDisplay()
    }

    private func handle(_ event: IsiXViewerInput) -> Bool {
        guard active, event.viewerID == viewer.id else { return false }
        let point = BrushPoint(event.location.x, event.location.y)
        switch event.kind {
        case .keyDown:
            guard event.keyCode == 53 else { return false }
            stop()
        case .mouseDown:
            guard event.modifierFlags.intersection([.command, .control, .shift]).isEmpty else { return false }
            guard work == nil, !reviewingVolume else { return true }
            let excluding = event.modifierFlags.contains(.option)
            guard !excluding || !prompt.include.isEmpty else {
                panel?.update(text("positive"))
                return true
            }
            if let origin = overlay.origin, event.position != origin { stop(); return true }
            press = event
            overlay.origin = event.position
            overlay.excluding = excluding
            overlay.line = [point]
            viewer.setNeedsDisplay()
        case .mouseDragged, .mouseUp:
            guard let down = press else { return work != nil || reviewingVolume }
            guard event.position == down.position, event.windowNumber == down.windowNumber else {
                stop()
                return true
            }
            if overlay.line.last != point { overlay.line.append(point) }
            viewer.setNeedsDisplay()
            if event.kind == .mouseUp {
                press = nil
                var proposed = prompt
                proposed.append(overlay.line, excluding: overlay.excluding)
                panel?.update(text("prepare"))
                work = Task { [weak self] in await self?.segment(proposed, at: down.position) }
            }
        @unknown default: return false
        }
        return true
    }

    private func segment(_ proposed: BrushPrompt, at position: IsiXSlicePosition) async {
        do {
            try Task.checkCancellation()
            guard let anchor = proposed.include.first?.first else { throw SegmentationError.invalidImage }
            let series = try source ?? SeriesSource(viewer, at: position)
            let image = try series.plane(position.slice, anchor: anchor)
            guard let library = bundle.url(forResource: "mlx", withExtension: "metallib") else {
                throw SegmentationError.unsupportedGPU
            }
            let model = try await checkpoint.prepare()
            try Task.checkCancellation()
            panel?.update(text("working"))
            let result = try await engine.preview(image, prompt: proposed, library: library, checkpoint: model)
            try Task.checkCancellation()
            try series.check()
            source = series
            prompt = proposed
            preview = result
            work = nil
            choice = 0
            showChoice()
        } catch { failed(error) }
    }

    private func showChoice(message: String? = nil) {
        guard let source, let preview else { return }
        overlay.line = []
        overlay.masks = [source.position.slice: preview.masks[choice]]
        let count = preview.masks.count
        panel?.update(message ?? String(format: text("review"), choice + 1, count), choices: count, ready: true,
                      canTrack: source.count > 1, canReset: true)
        viewer.setNeedsDisplay()
    }

    @objc func nextMask() {
        guard active, work == nil, let preview, !reviewingVolume else { return }
        choice = (choice+1) % preview.masks.count
        showChoice()
    }

    @objc func propagate() {
        guard active, work == nil, let source, let preview, let panel,
              let anchor = prompt.include.first?.first, !reviewingVolume else { return }
        let index = source.position.slice
        let n = min(source.count, panel.distance)
        let range = max(0,index-n)...min(source.count-1,index+n)
        panel.update(text("working"))
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await engine.propagate(preview, selection: choice, from: index,
                    frameCount: source.count, range: range) { [weak self] slice in
                        guard let self else { throw CancellationError() }
                        return try await self.load(slice, source: source, anchor: anchor)
                    }
                try Task.checkCancellation()
                try source.check()
                work = nil
                reviewingVolume = true
                overlay.masks = result
                let message: String
                if result.count == 1 {
                    message = text("singleSlice")
                } else if let volume = source.volume(of: result) {
                    message = String(format: text("volume"), MaskVolume.text(volume), result.count)
                } else {
                    message = String(format: text("volumeUnavailable"), result.count)
                }
                panel.update(message, ready: true, canReset: true)
                viewer.setNeedsDisplay()
            } catch { failed(error) }
        }
    }

    private func load(_ slice: Int, source: SeriesSource, anchor: BrushPoint) throws -> PlanarImage {
        guard active else { throw CancellationError() }
        panel?.update(String(format: text("tracking"), slice+1, source.count))
        return try source.plane(slice, anchor: anchor)
    }

    @objc func apply() {
        guard active, work == nil, let source, preview != nil else { return }
        do {
            try source.commit(overlay.masks, name: text("roi"))
            stop()
        } catch { failed(error) }
    }

    private func failed(_ error: Error) {
        guard active else { return }
        work = nil
        if error is CancellationError || Task.isCancelled { stop(); return }
        if case SegmentationError.noObject = error, preview != nil, !reviewingVolume {
            showChoice(message: text("unchanged"))
            return
        }
        reset()
        let message: String
        switch error {
        case SegmentationError.invalidImage: message = "invalid"
        case SegmentationError.noObject: message = "empty"
        case SegmentationError.invalidModel, is URLError: message = "download"
        case SegmentationError.unsupportedGPU: message = "gpu"
        default: message = "failure"
        }
        panel?.update(text(message))
    }
}
#endif
