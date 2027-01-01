//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#if !OSIRIX
import AppKit
import IsiXPluginKit

public final class AnySegPlugin: IsiXPlugin {
    private let tool = AnySegTool()

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        let bundle = Bundle(url: context.info.bundleURL) ?? .main
        let command = IsiXCommand(id: "segment", title: "AnySeg", placement: .roiTools, requirement: .viewer)
        try context.register(command) { [weak self, weak context] invocation in
            guard let self, let context, let viewer = invocation.viewer else { return }
            try tool.toggle(bundle: bundle) {
                guard viewer.isOpen, try context.frontmostViewer()?.id == viewer.id else { return nil }
                return SessionViewer(viewer, context: context, window: invocation.parentWindow)
            }
        }
    }

    public func deactivate() { tool.deactivate() }
}

typealias SlicePosition = IsiXSlicePosition
typealias ViewerInput = IsiXViewerInput

@MainActor final class SessionViewer {
    let viewer: IsiXViewer
    let window: NSWindow?
    private let context: IsiXPluginContext
    private var observations = [IsiXObservation]()

    init(_ viewer: IsiXViewer, context: IsiXPluginContext, window: NSWindow?) {
        self.viewer = viewer
        self.context = context
        self.window = window
    }

    #if arch(arm64)
    func attach(to session: PointSession) throws {
        let id = viewer.id
        observations.append(try context.observe([.viewerOpened, .viewerWillClose, .sliceChanged]) { [weak session] event in
            switch event {
            case .viewerOpened(let viewerID), .viewerWillClose(let viewerID):
                if viewerID == id { session?.stop() }
            case .sliceChanged(let viewerID, let position):
                if viewerID == id { session?.moved(to: position) }
            default: break
            }
        })
        observations.append(try context.interceptInput { [weak session] event in
            event.viewerID == id && (session?.handle(event) ?? false)
        })
        observations.append(try viewer.addOverlay { [weak session] context in
            session?.overlay.draw(in: context.cgContext, position: context.position, pointSize: context.pointSize)
        })
    }

    func detach() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if viewer.isOpen { viewer.setNeedsDisplay() }
    }

    func setNeedsDisplay() { viewer.setNeedsDisplay() }
    #endif
}
#endif
