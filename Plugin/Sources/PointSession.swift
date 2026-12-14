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

/// A single gesture belongs to one viewer. Releasing the observations hands
/// the viewer's previous mouse tool back without changing its selection.
@MainActor final class PointSession: NSObject {
    let viewer: IsiXViewer
    private let bundle: Bundle
    private let engine: AnySegEngine
    private let checkpoint: Checkpoint
    private let status = NSTextField(labelWithString: "")
    private var panel: NSPanel?
    private var events: IsiXObservation?
    private var input: IsiXObservation?
    private var work: Task<Void, Never>?
    private var press: IsiXViewerInput?
    private(set) var active = false

    init(viewer: IsiXViewer, bundle: Bundle, engine: AnySegEngine, checkpoint: Checkpoint) {
        self.viewer = viewer
        self.bundle = bundle
        self.engine = engine
        self.checkpoint = checkpoint
    }

    private func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

    func arm(_ context: IsiXPluginContext, window: NSWindow?) throws {
        events = try context.observe([.viewerOpened, .viewerWillClose, .sliceChanged]) { [weak self] event in
            guard let self else { return }
            switch event {
            case .viewerOpened(let id), .viewerWillClose(let id):
                if id == viewer.id { stop() }
            case .sliceChanged(let id, _):
                if id == viewer.id && (work != nil || press != nil) { stop() }
            default: break
            }
        }
        input = try context.interceptInput { [weak self] in self?.handle($0) ?? false }
        active = true
        showStatus(window)
    }

    private func showStatus(_ window: NSWindow?) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = text("title")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        status.stringValue = text("click")
        let cancel = NSButton(title: text("cancel"), target: self, action: #selector(stop))
        let stack = NSStackView(views: [status, cancel])
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        panel.contentView = stack
        panel.setContentSize(NSSize(width: max(stack.fittingSize.width, 430), height: stack.fittingSize.height))
        if let window {
            window.addChildWindow(panel, ordered: .above)
            panel.setFrameTopLeftPoint(NSPoint(x: window.frame.midX - panel.frame.width/2, y: window.frame.maxY - 88))
        } else { panel.center() }
        panel.orderFront(nil)
        self.panel = panel
    }

    @objc func stop() {
        active = false
        work?.cancel()
        work = nil
        press = nil
        events?.invalidate()
        input?.invalidate()
        events = nil
        input = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
        panel = nil
    }

    private func handle(_ event: IsiXViewerInput) -> Bool {
        guard active, event.viewerID == viewer.id else { return false }
        switch event.kind {
        case .keyDown:
            guard event.keyCode == 53 else { return false }
            stop()
        case .mouseDown:
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            else { return false }
            press = event
        case .mouseDragged:
            return press != nil
        case .mouseUp:
            guard let down = press else { return false }
            press = nil
            if work == nil, down.position == event.position, down.windowNumber == event.windowNumber {
                status.stringValue = text("prepare")
                work = Task { [weak self] in await self?.segment(down) }
            }
        @unknown default: return false
        }
        return true
    }

    private func segment(_ event: IsiXViewerInput) async {
        defer { stop() }
        do {
            try Task.checkCancellation()
            guard active, try viewer.currentPosition() == event.position else { return }
            let image = try viewer.image()
            let levels = try viewer.windowLevel()
            guard let gray = image.scalarPixels else { throw SegmentationError.invalidImage }
            let plane = try PlanarImage(pixels: gray.samples, width: gray.width, height: gray.height,
                x: event.location.x, y: event.location.y, center: levels.center, window: levels.width)
            guard let library = bundle.url(forResource: "mlx", withExtension: "metallib") else {
                throw SegmentationError.unsupportedGPU
            }
            let model = try await checkpoint.prepare()
            try Task.checkCancellation()
            status.stringValue = text("working")
            let values = try await engine.segment(plane, library: library, checkpoint: model)
            try Task.checkCancellation()
            guard active, viewer.isOpen, try viewer.currentPosition() == event.position else { return }
            let current = try viewer.image()
            guard image.version == current.version, image.geometry == current.geometry,
                  image.attributes.seriesInstanceUID == current.attributes.seriesInstanceUID,
                  image.attributes.sopInstanceUID == current.attributes.sopInstanceUID,
                  gray.samples == current.scalarPixels?.samples else { return }
            let mask = try IsiXROIMask(width: gray.width, height: gray.height, values: values)
            _ = try viewer.addROI(IsiXROIDraft(mask: mask, name: text("roi"), slice: image.slice, phase: image.phase))
        } catch {
            guard active, !Task.isCancelled else { return }
            let alert = NSAlert()
            alert.messageText = "AnySeg"
            switch error {
            case SegmentationError.invalidImage: alert.informativeText = text("invalid")
            case SegmentationError.noObject: alert.informativeText = text("empty")
            case SegmentationError.invalidModel, is URLError: alert.informativeText = text("download")
            case SegmentationError.unsupportedGPU: alert.informativeText = text("gpu")
            default: alert.informativeText = text("failure")
            }
            stop()
            alert.runModal()
        }
    }
}
#endif
