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

@objc(AnySegOsiriXFilter)
final class AnySegFilter: PluginFilter {
    // OsiriX may create a different filter for each invocation.
    @MainActor private static let tool = AnySegTool()
    @MainActor private static let toolbar = ViewerToolbar()

    override func initPlugin() {
        DispatchQueue.main.async { Self.toolbar.start() }
    }

    override func isCertifiedForMedicalImaging() -> Bool { false }

    override func filterImage(_ menuName: String!) -> Int {
        guard Thread.isMainThread else { return -1 }
        return MainActor.assumeIsolated {
            let bundle = Bundle(for: AnySegFilter.self)
            let controller = ViewerController.frontMostDisplayed2DViewer()
            do {
                try Self.tool.toggle(bundle: bundle) {
                    guard let controller, ViewerController.frontMostDisplayed2DViewer() === controller,
                          let viewer = SessionViewer(controller) else { throw ViewerError.unavailable }
                    return viewer
                }
                return 0
            } catch {
                let alert = NSAlert()
                alert.messageText = "AnySeg"
                alert.informativeText = bundle.localizedString(forKey: "viewer", value: nil, table: nil)
                alert.runModal()
                return -1
            }
        }
    }

    override func willUnload() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { Self.deactivate() }
        } else {
            DispatchQueue.main.async { Self.deactivate() }
        }
    }

    @MainActor private static func deactivate() {
        toolbar.stop()
        tool.deactivate()
    }
}
