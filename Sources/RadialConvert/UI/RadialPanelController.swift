import AppKit
import SwiftUI

@MainActor
final class RadialPanelController {
    private var panel: NSPanel?
    private var outsideClickMonitor: Any?
    private var pressOrigin: CGPoint?
    private var pointer = WheelPointerInput()
    /// The wheel's frame in global CG coordinates (top-left origin on the primary display) while shown, else nil.
    var onPresentationChanged: ((CGRect?) -> Void)?
    var isVisible: Bool { panel?.isVisible == true }

    func show(at eventPoint: CGPoint, context: SelectionContext, pressHeld: Bool, onResult: @escaping (ConversionResult, Bool) -> Void) {
        dismiss()
        pointer = WheelPointerInput()
        pressOrigin = pressHeld ? eventPoint : nil
        let view = RadialGlassWheel(context: context, pointer: pointer, onDismiss: { [weak self] in self?.dismiss() }, onResult: onResult)
        let hosting = FirstClickHostingView(rootView: view)
        let side = WheelGeometry().diameter
        hosting.frame = NSRect(x: 0, y: 0, width: side, height: side)
        let newPanel = WheelPanel(contentRect: hosting.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        newPanel.contentView = hosting
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.level = .popUpMenu
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.ignoresMouseEvents = false
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        // CG event coordinates are top-left based on the primary display, regardless of which screen was clicked.
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let appPoint = CGPoint(x: eventPoint.x, y: primaryHeight - eventPoint.y)
        let visibleFrame = (NSScreen.screens.first { $0.frame.contains(appPoint) } ?? NSScreen.main)?.visibleFrame
        newPanel.setFrameOrigin(Self.wheelOrigin(centeredAt: appPoint, size: hosting.frame.size, within: visibleFrame))
        // Key status (without activating the app) lets SwiftUI deliver taps, hover and Escape to the wheel.
        newPanel.makeKeyAndOrderFront(nil)
        newPanel.makeFirstResponder(hosting)
        panel = newPanel
        onPresentationChanged?(CGRect(x: newPanel.frame.minX, y: primaryHeight - newPanel.frame.maxY,
                                      width: newPanel.frame.width, height: newPanel.frame.height))
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak newPanel] _ in
            guard let panel = newPanel else { return }
            if !panel.frame.contains(NSEvent.mouseLocation) { Task { @MainActor in self?.dismiss() } }
        }
    }
    /// Centers the wheel on the pointer, shifted just enough to stay clear of screen edges, the menu bar and the Dock.
    nonisolated static func wheelOrigin(centeredAt point: CGPoint, size: CGSize, within visibleFrame: CGRect?) -> CGPoint {
        var origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        guard let visibleFrame else { return origin }
        origin.x = min(max(origin.x, visibleFrame.minX), visibleFrame.maxX - size.width)
        origin.y = min(max(origin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        return origin
    }

    /// Drag of the press that opened the wheel: highlight the slice under the pointer.
    func pressDragged(to globalPoint: CGPoint) {
        guard pressOrigin != nil else { return }
        pointer.dragLocation = localPoint(globalPoint)
    }

    /// Release of the press that opened the wheel. A release after a deliberate drag picks the slice
    /// under the pointer; a release in place leaves the wheel open for a normal click.
    func pressReleased(at globalPoint: CGPoint) {
        guard let origin = pressOrigin else { return }
        pressOrigin = nil
        pointer.dragLocation = nil
        guard hypot(globalPoint.x - origin.x, globalPoint.y - origin.y) >= 30, let local = localPoint(globalPoint) else { return }
        pointer.release(at: local)
    }

    /// Global CG point (top-left origin on the primary display) to wheel-local SwiftUI coordinates.
    private func localPoint(_ globalPoint: CGPoint) -> CGPoint? {
        guard let frame = panel?.frame else { return nil }
        return WheelGeometry.localPoint(globalPoint, panelFrame: frame, primaryScreenHeight: NSScreen.screens.first?.frame.maxY ?? 0)
    }

    func dismiss() {
        pressOrigin = nil
        let wasVisible = panel != nil
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        panel?.orderOut(nil); panel = nil
        if wasVisible { onPresentationChanged?(nil) }
    }
}

/// Borderless panels refuse key status by default, which makes SwiftUI drop clicks on the wheel.
private final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The wheel appears under the cursor and must act on the very first click, not use it to focus the window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pointer events the wheel can't receive itself: the opening press was consumed by the event tap,
/// so its drag and release are forwarded here.
@MainActor @Observable
final class WheelPointerInput {
    var dragLocation: CGPoint?
    private(set) var releaseLocation: CGPoint = .zero
    private(set) var releaseCount = 0
    func release(at point: CGPoint) {
        releaseLocation = point
        releaseCount += 1
    }
}
