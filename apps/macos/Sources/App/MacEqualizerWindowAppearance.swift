import AppKit
import SwiftUI

/// Native window backing, distinct from the Liquid Glass controls above it.
/// AppKit blends the real backdrop and handles accessibility material changes.
struct MacEqualizerWindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> BackdropView {
        BackdropView(frame: .zero)
    }

    func updateNSView(_ view: BackdropView, context: Context) {}

    final class BackdropView: NSVisualEffectView {
        private var previousChrome: (fullSize: Bool, transparent: Bool, separator: NSTitlebarSeparatorStyle)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            material = .hudWindow
            blendingMode = .behindWindow
            state = .followsWindowActiveState
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, previousChrome == nil else { return }
            previousChrome = (window.styleMask.contains(.fullSizeContentView),
                              window.titlebarAppearsTransparent, window.titlebarSeparatorStyle)
            // Only the backing ignores the safe area; controls remain below native chrome.
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow, let previousChrome {
                if !previousChrome.fullSize { window.styleMask.remove(.fullSizeContentView) }
                window.titlebarAppearsTransparent = previousChrome.transparent
                window.titlebarSeparatorStyle = previousChrome.separator
                self.previousChrome = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
