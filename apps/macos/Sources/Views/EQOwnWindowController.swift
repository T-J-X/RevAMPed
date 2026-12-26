import AppKit
import Observation
import SwiftUI

/// Actual state of the window containing the accessor, not app-global key-window guesses.
public struct EQOwnWindowState: Equatable, Sendable {
    public let isAttached: Bool
    public let isVisible: Bool
    public let isActive: Bool
    public let isFullScreen: Bool
    public let supportsFullScreen: Bool
    public static let detached = Self(isAttached: false, isVisible: false, isActive: false,
                                      isFullScreen: false, supportsFullScreen: false)
}

/// A narrow presentation accessor. It never changes window delegates, scenes or playback.
@MainActor @Observable
public final class EQOwnWindowController: NSObject {
    public private(set) var state = EQOwnWindowState.detached
    @ObservationIgnored private weak var attachedWindow: NSWindow?

    public override init() { super.init() }

    isolated deinit { NotificationCenter.default.removeObserver(self) }

    /// Calls native fullscreen on the actual attached window. State changes follow observations.
    @discardableResult
    public func toggleFullScreen() -> Bool {
        guard let window = attachedWindow, window.isVisible,
              window.styleMask.contains(.fullScreen) || window.collectionBehavior.contains(.fullScreenPrimary)
                || window.collectionBehavior.contains(.fullScreenAuxiliary) else { return false }
        window.toggleFullScreen(nil)
        return true
    }

    fileprivate func attach(_ window: NSWindow?) {
        guard attachedWindow !== window else { return }
        NotificationCenter.default.removeObserver(self)
        attachedWindow = window
        guard let window else { state = .detached; return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didUpdateNotification,
            NSWindow.willCloseNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
        refresh()
    }

    @objc private func windowChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, attachedWindow === window else { return }
        if notification.name == NSWindow.willCloseNotification { attach(nil) }
        else { refresh() }
    }

    private func refresh() {
        guard let window = attachedWindow else { state = .detached; return }
        state = .init(isAttached: true,
                      isVisible: window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible),
                      isActive: window.isKeyWindow,
                      isFullScreen: window.styleMask.contains(.fullScreen),
                      supportsFullScreen: window.styleMask.contains(.fullScreen)
                        || window.collectionBehavior.contains(.fullScreenPrimary)
                        || window.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}

/// Place one accessor in the same view tree as its associated surface/window controller.
@MainActor
public struct EQOwnWindowAccessor: NSViewRepresentable {
    public let controller: EQOwnWindowController

    public init(controller: EQOwnWindowController) { self.controller = controller }

    public func makeNSView(context: Context) -> CaptureView {
        CaptureView(controller: controller)
    }

    public func updateNSView(_ view: CaptureView, context: Context) {
        view.updateController(controller)
    }

    public static func dismantleNSView(_ view: CaptureView, coordinator: ()) {
        view.detach()
    }

    public final class CaptureView: NSView {
        private weak var controller: EQOwnWindowController?
        private var attachmentTask: Task<Void, Never>?

        fileprivate init(controller: EQOwnWindowController) {
            self.controller = controller
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleAttachment()
        }

        fileprivate func updateController(_ newController: EQOwnWindowController) {
            guard controller !== newController else { return }
            controller?.attach(nil)
            controller = newController
            scheduleAttachment()
        }

        private func scheduleAttachment() {
            attachmentTask?.cancel()
            attachmentTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.controller?.attach(self.window)
            }
        }

        fileprivate func detach() {
            attachmentTask?.cancel()
            attachmentTask = nil
            controller?.attach(nil)
            controller = nil
        }

        public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
