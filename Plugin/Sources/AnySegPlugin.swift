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
import IsiXPluginKit
#if arch(arm64)
import AnySegEngine
#endif

public final class AnySegPlugin: IsiXPlugin {
    private var bundle = Bundle.main
    #if arch(arm64)
    private let checkpoint = Checkpoint()
    private var session: PointSession?
    private var consent = false
    #endif

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        bundle = Bundle(url: context.info.bundleURL) ?? .main
        let command = IsiXCommand(id: "segment", title: "AnySeg", placement: .roiTools, requirement: .viewer)
        try context.register(command) { [weak self, weak context] invocation in
            guard let self, let context, let viewer = invocation.viewer else { return }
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
            guard viewer.isOpen, try context.frontmostViewer()?.id == viewer.id else { return }
            let next = PointSession(viewer: viewer, bundle: bundle, checkpoint: checkpoint)
            next.onStop = { [weak self] in self?.session = nil }
            try next.arm(context, window: invocation.parentWindow)
            session = next
            #else
            let alert = NSAlert()
            alert.messageText = "AnySeg"
            alert.informativeText = text("intel")
            alert.runModal()
            #endif
        }
    }

    private func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

    public func deactivate() {
        #if arch(arm64)
        session?.stop()
        session = nil
        consent = false
        #endif
    }
}
