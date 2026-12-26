import AppKit
import SwiftUI

/// Lets the existing opaque player backdrop continue beneath native window chrome.
/// Attach once behind the player; keep foreground controls inside the safe area.
@MainActor
struct MacPlayerWindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowBridge {
        let view = WindowBridge(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: WindowBridge, context: Context) {
        view.updateWindowAttachment()
    }

    static func dismantleNSView(_ view: WindowBridge, coordinator: Void) {
        view.dismantle()
    }

    final class WindowBridge: NSView {
        // Source-context replacement can briefly attach two bridges to one window.
        // Restore its original chrome only after the last bridge leaves.
        private static let leases = NSMapTable<NSWindow, WindowLease>(
            keyOptions: .weakMemory, valueOptions: .strongMemory
        )
        private var lease: WindowLease?
        private var isDismantled = false
        private var isUpdatingChrome = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateWindowAttachment()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if !isUpdatingChrome, lease?.window !== newWindow { releaseWindow() }
            super.viewWillMove(toWindow: newWindow)
        }

        func updateWindowAttachment() {
            guard !isUpdatingChrome else { return }
            isUpdatingChrome = true
            defer { isUpdatingChrome = false }
            guard !isDismantled, let window, window.styleMask.contains(.titled) else {
                releaseWindow()
                return
            }
            if let lease, lease.window === window {
                Self.reconcile(lease)
                return
            }
            releaseWindow()
            let acquired = Self.leases.object(forKey: window) ?? WindowLease(window: window)
            if acquired.owners == 0 { Self.leases.setObject(acquired, forKey: window) }
            acquired.owners += 1
            lease = acquired
            Self.reconcile(acquired)
        }

        func dismantle() {
            isDismantled = true
            releaseWindow()
        }

        private func releaseWindow() {
            guard let released = lease else { return }
            lease = nil
            released.owners -= 1
            let wasUpdatingChrome = isUpdatingChrome
            isUpdatingChrome = true
            defer { isUpdatingChrome = wasUpdatingChrome }
            Self.reconcile(released)
        }

        private static func reconcile(_ lease: WindowLease) {
            lease.reconcile()
            // A nested acquisition/release keeps the same original snapshot until
            // the outer native mutation has reconciled its final ownership.
            guard !lease.isReconciling, lease.owners == 0, let window = lease.window,
                  leases.object(forKey: window) === lease else { return }
            leases.removeObject(forKey: window)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }

        @MainActor
        private final class WindowLease {
            weak var window: NSWindow?
            var owners = 0
            private(set) var isReconciling = false
            private let hadFullSizeContent: Bool
            private let hadTransparentTitlebar: Bool
            private let previousSeparator: NSTitlebarSeparatorStyle

            init(window: NSWindow) {
                self.window = window
                hadFullSizeContent = window.styleMask.contains(.fullSizeContentView)
                hadTransparentTitlebar = window.titlebarAppearsTransparent
                previousSeparator = window.titlebarSeparatorStyle
            }

            func reconcile() {
                guard !isReconciling, let window else { return }
                isReconciling = true
                defer { isReconciling = false }
                while true {
                    let isOwned = owners > 0
                    let fullSize = isOwned || hadFullSizeContent
                    let transparent = isOwned || hadTransparentTitlebar
                    let separator: NSTitlebarSeparatorStyle = isOwned ? .none : previousSeparator
                    if window.styleMask.contains(.fullSizeContentView) != fullSize {
                        if fullSize { window.styleMask.insert(.fullSizeContentView) }
                        else { window.styleMask.remove(.fullSizeContentView) }
                    }
                    if window.titlebarAppearsTransparent != transparent {
                        window.titlebarAppearsTransparent = transparent
                    }
                    if window.titlebarSeparatorStyle != separator {
                        window.titlebarSeparatorStyle = separator
                    }
                    // Native style changes can synchronously attach/dismantle a
                    // different bridge. Finish in the final owners' desired state.
                    if (owners > 0) == isOwned { return }
                }
            }
        }
    }
}
