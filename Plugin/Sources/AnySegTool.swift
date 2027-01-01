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

@MainActor final class AnySegTool {
    #if arch(arm64)
    private let checkpoint = Checkpoint()
    private var session: PointSession?
    private var consent = false
    #endif

    func toggle(bundle: Bundle, makeViewer: () throws -> SessionViewer?) throws {
        func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

        #if arch(arm64)
        if let session, session.active {
            session.stop()
            return
        }
        if !consent {
            let notice = NSAlert()
            notice.messageText = "AnySeg • MedSAM2"
            notice.informativeText = text("conditions")
            notice.addButton(withTitle: text("agree"))
            let cancel = notice.addButton(withTitle: text("cancel"))
            cancel.keyEquivalent = "\u{1b}"
            notice.window.defaultButtonCell = cancel.cell as? NSButtonCell
            guard notice.runModal() == .alertFirstButtonReturn else { return }
            consent = true
        }
        guard let viewer = try makeViewer() else { return }
        let next = PointSession(viewer: viewer, bundle: bundle, checkpoint: checkpoint)
        next.onStop = { [weak self] in self?.session = nil }
        try next.arm()
        session = next
        #else
        let alert = NSAlert()
        alert.messageText = "AnySeg"
        alert.informativeText = text("intel")
        alert.runModal()
        #endif
    }

    func deactivate() {
        #if arch(arm64)
        session?.stop()
        session = nil
        consent = false
        #endif
    }
}
