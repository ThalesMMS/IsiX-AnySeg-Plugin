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

@MainActor final class ReviewPanel {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
                                backing: .buffered, defer: false)
    let status = NSTextField(labelWithString: "")
    private let next = NSButton()
    private let reset = NSButton()
    private let propagate = NSButton()
    private let apply = NSButton()
    private let limits = NSPopUpButton()
    private let distances = [Int.max, 10, 25, 50, 100]
    var distance: Int { distances[limits.indexOfSelectedItem] }

    init(session: PointSession, window: NSWindow?) {
        panel.title = session.text("title")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        let cancel = NSButton()
        for (button, title, action) in [
            (next, "next", #selector(PointSession.nextMask)),
            (reset, "reset", #selector(PointSession.reset)),
            (propagate, "propagate", #selector(PointSession.propagate)),
            (apply, "apply", #selector(PointSession.apply)),
            (cancel, "cancel", #selector(PointSession.stop))
        ] {
            button.title = session.text(title)
            button.target = session
            button.action = action
            button.bezelStyle = .rounded
        }
        cancel.keyEquivalent = "\u{1b}"
        limits.addItems(withTitles: [session.text("all")] + distances.dropFirst().map { "± \($0)" })
        limits.toolTip = session.text("range")
        limits.setAccessibilityLabel(session.text("range"))
        let controls = NSStackView(views: [next, reset, limits, propagate, apply, cancel])
        controls.spacing = 8
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [status, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 12, bottom: 8, right: 12)
        panel.contentView = stack
        panel.setContentSize(NSSize(width: max(560, stack.fittingSize.width + 16), height: stack.fittingSize.height))
        if let window {
            window.addChildWindow(panel, ordered: .above)
            panel.setFrameTopLeftPoint(NSPoint(x: window.frame.midX - panel.frame.width/2, y: window.frame.maxY - 82))
        } else { panel.center() }
        panel.orderFront(nil)
    }

    func update(_ message: String, choices: Int = 0, ready: Bool = false,
                canTrack: Bool = false, canReset: Bool = false) {
        status.stringValue = message
        status.toolTip = message
        next.isEnabled = choices > 1
        apply.isEnabled = ready
        propagate.isEnabled = canTrack
        limits.isEnabled = canTrack
        reset.isEnabled = canReset
    }

    func close() {
        panel.parent?.removeChildWindow(panel)
        panel.close()
    }
}
#endif
