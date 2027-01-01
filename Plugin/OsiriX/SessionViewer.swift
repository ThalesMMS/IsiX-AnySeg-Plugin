//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

enum ViewerError: Error { case unavailable }

struct SlicePosition: Equatable {
    let slice, phase: Int
}

struct ViewerInput {
    enum Kind { case mouseDown, mouseDragged, mouseUp, keyDown }
    let kind: Kind
    let position: SlicePosition
    let location: CGPoint
    let windowNumber: Int
    let modifierFlags: NSEvent.ModifierFlags
    let keyCode: UInt16?
}

@MainActor final class SessionViewer: NSObject {
    let controller: ViewerController
    let view: DCMView
    let window: NSWindow
    private let series: ObjectIdentifier

    init?(_ controller: ViewerController) {
        guard !controller.windowWillClose(), let view = controller.imageView(), let window = view.window,
              let list = controller.pixList(), let pix = view.curDCM, !pix.isRGB else { return nil }
        self.controller = controller
        self.view = view
        self.window = window
        series = ObjectIdentifier(list)
        super.init()
        guard position != nil else { return nil }
    }

    var position: SlicePosition? {
        guard !controller.windowWillClose(), view.window === window, controller.imageView() === view,
              let list = controller.pixList(), ObjectIdentifier(list) == series else { return nil }
        let slice = Int(view.curImage), phase = Int(controller.curMovieIndex())
        guard phase >= 0, slice >= 0, slice < list.count, let pix = view.curDCM,
              list[slice] as? DCMPix === pix else { return nil }
        return SlicePosition(slice: slice, phase: phase)
    }

    #if arch(arm64)
    private weak var session: PointSession?
    private let canvas = PreviewCanvas()
    private let preview = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    private var monitor: Any?
    private var timer: Timer?
    private var tracking = false

    func attach(to session: PointSession) throws {
        self.session = session
        canvas.overlay = session.overlay
        // A transparent child window stays above the OpenGL surface without
        // changing the host view's layer backing or inserting temporary ROIs.
        preview.isReleasedWhenClosed = false
        preview.contentView = canvas
        preview.isOpaque = false
        preview.backgroundColor = .clear
        preview.hasShadow = false
        preview.ignoresMouseEvents = true
        preview.collectionBehavior = .fullScreenAuxiliary
        refresh()
        window.addChildWindow(preview, ordered: .above)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(closeViewer(_:)), name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(closeViewer(_:)), name: .OsirixViewerWillChange, object: controller)
        center.addObserver(self, selector: #selector(indexChanged(_:)), name: .OsirixDCMViewIndexChanged, object: view)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) {
            [weak self] event in
            self?.consume(event) == true ? nil : event
        }
        guard monitor != nil else { throw ViewerError.unavailable }
        // Pan, zoom, flips and rotation can change without a slice notification.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func detach() {
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
        window.removeChildWindow(preview)
        preview.close()
        session = nil
    }

    @objc nonisolated private func closeViewer(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { session?.stop() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.session?.stop() }
        }
    }

    @objc nonisolated private func indexChanged(_ notification: Notification) {
        // Let OsiriX finish updating curImage and curDCM before comparing them.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func setNeedsDisplay() { canvas.needsDisplay = true }

    private func refresh() {
        guard let session else { return }
        guard let position, !view.isHiddenOrHasHiddenAncestor else { session.stop(); return }
        session.moved(to: position)
        guard self.session != nil else { return }
        let frame = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        if preview.frame != frame { preview.setFrame(frame, display: true) }
        guard let pix = view.curDCM, pix.pwidth > 0, pix.pheight > 0 else { return }
        // Sample the host's transform across the image to preserve precision
        // on high-DPI displays and when pixels are non-square.
        func project(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let local = view.convert(fromGL2NSView: CGPoint(x: x, y: y))
            let pt = window.convertPoint(toScreen: view.convert(local, to: nil))
            return CGPoint(x: pt.x - frame.minX, y: pt.y - frame.minY)
        }
        let w = CGFloat(pix.pwidth), h = CGFloat(pix.pheight)
        let o = project(0, 0), x = project(w, 0), y = project(0, h)
        let transform = CGAffineTransform(a: (x.x-o.x)/w, b: (x.y-o.y)/w, c: (y.x-o.x)/h,
                                          d: (y.y-o.y)/h, tx: o.x, ty: o.y)
        canvas.update(position, transform: transform)
    }

    private func consume(_ event: NSEvent) -> Bool {
        guard event.window === window, let session, session.active else { return false }
        guard let position else { session.stop(); return false }
        let kind: ViewerInput.Kind
        var location = CGPoint.zero
        switch event.type {
        case .keyDown:
            guard event.keyCode == 53 else { return false }
            kind = .keyDown
        case .leftMouseDown:
            guard let content = window.contentView,
                  let hit = content.hitTest(event.locationInWindow),
                  hit === view || hit.isDescendant(of: view) else { return false }
            kind = .mouseDown
        case .leftMouseDragged, .leftMouseUp:
            guard tracking else { return false }
            kind = event.type == .leftMouseUp ? .mouseUp : .mouseDragged
        default: return false
        }
        if kind != .keyDown {
            location = view.convert(fromNSView2GL: view.convert(event.locationInWindow, from: nil))
            guard let pix = view.curDCM, location.x.isFinite, location.y.isFinite,
                  pix.pwidth > 0, pix.pheight > 0 else { session.stop(); return false }
            if kind == .mouseDown && !CGRect(x: 0, y: 0, width: pix.pwidth, height: pix.pheight).contains(location) {
                return false
            }
            location.x = max(0, min(location.x, CGFloat(pix.pwidth-1)))
            location.y = max(0, min(location.y, CGFloat(pix.pheight-1)))
        }
        let handled = session.handle(ViewerInput(kind: kind, position: position, location: location,
                                                 windowNumber: window.windowNumber, modifierFlags: event.modifierFlags,
                                                 keyCode: kind == .keyDown ? event.keyCode : nil))
        if kind == .mouseDown { tracking = handled }
        if kind == .mouseUp { tracking = false }
        return handled
    }
    #endif
}

#if arch(arm64)
private final class PreviewCanvas: NSView {
    weak var overlay: BrushOverlay?
    private var position: SlicePosition?
    private var transform = CGAffineTransform.identity

    func update(_ position: SlicePosition, transform: CGAffineTransform) {
        if self.position == position && self.transform == transform { return }
        self.position = position
        self.transform = transform
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.clear(dirtyRect)
        let scale = hypot(transform.a, transform.b)
        guard let position, scale.isFinite, scale > 0 else { return }
        cg.saveGState()
        cg.concatenate(transform)
        overlay?.draw(in: cg, position: position, pointSize: 1 / scale)
        cg.restoreGState()
    }
}
#endif
