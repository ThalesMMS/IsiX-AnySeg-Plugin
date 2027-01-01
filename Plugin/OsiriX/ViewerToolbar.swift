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

/// OsiriX supplies the toolbar item's target, action, and icon from Info.plist.
/// Offer it once on the first 2D viewer, then leave customization to the user.
@MainActor final class ViewerToolbar {
    private let identifier = NSToolbarItem.Identifier("AnySeg")
    private let installedKey = "com.thalesmms.osirix.anyseg.toolbarPlaced"
    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil, !UserDefaults.standard.bool(forKey: installedKey) else { return }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            // Wait for the viewer to finish restoring its saved layout.
            DispatchQueue.main.async { self?.placeIfReady() }
        }
        placeIfReady()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func placeIfReady() {
        guard observer != nil, let viewer = ViewerController.frontMostDisplayed2DViewer(),
              !viewer.windowWillClose(), let toolbar = viewer.toolbar(),
              !toolbar.customizationPaletteIsRunning else { return }
        let current = toolbar.items.map(\.itemIdentifier)
        if !current.contains(identifier) {
            guard toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar).contains(identifier) == true else { return }
            let index = current.firstIndex(of: .init("Tools")).map { $0 + 1 } ?? current.count
            toolbar.insertItem(withItemIdentifier: identifier, at: index)
            guard toolbar.items.contains(where: { $0.itemIdentifier == identifier }) else { return }
        }
        UserDefaults.standard.set(true, forKey: installedKey)
        stop()
    }
}
