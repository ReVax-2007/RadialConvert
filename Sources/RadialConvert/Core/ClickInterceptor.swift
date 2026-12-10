import AppKit
import ApplicationServices
import CoreGraphics

/// The modifier keys held while clicking to open the wheel.
enum ShortcutModifiers: String, CaseIterable, Identifiable {
    case controlCommand, optionCommand, controlOption, controlShift
    var id: String { rawValue }
    var flags: CGEventFlags {
        switch self {
        case .controlCommand: [.maskControl, .maskCommand]
        case .optionCommand: [.maskAlternate, .maskCommand]
        case .controlOption: [.maskControl, .maskAlternate]
        case .controlShift: [.maskControl, .maskShift]
        }
    }
    var symbols: String {
        switch self {
        case .controlCommand: "⌃⌘"
        case .optionCommand: "⌥⌘"
        case .controlOption: "⌃⌥"
        case .controlShift: "⌃⇧"
        }
    }
    var spelledOut: String {
        switch self {
        case .controlCommand: "Control + Command"
        case .optionCommand: "Option + Command"
        case .controlOption: "Control + Option"
        case .controlShift: "Control + Shift"
        }
    }
    /// Exactly these modifiers: ⌃⌥⌘-click doesn't count as ⌃⌘-click.
    func matches(_ eventFlags: CGEventFlags) -> Bool {
        eventFlags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift]) == flags
    }
}

final class ClickInterceptor {
    var modifiers = ShortcutModifiers.controlCommand
    var onModifiedClick: ((CGPoint) -> Void)?
    /// While the opening press is held: pointer drags and the final release, in global CG coordinates.
    var onPressDrag: ((CGPoint) -> Void)?
    var onPressRelease: ((CGPoint) -> Void)?
    var onEscape: (() -> Bool)?
    /// The open wheel's frame in global CG coordinates, or nil when it's closed.
    var presentedWheelFrame: CGRect?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var consumeMouseUp = false
    private(set) var failureReason: String?
    private static var active: ClickInterceptor?

    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }
    static func requestAccessibilityPermission() -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func start() -> Bool {
        guard tap == nil else { return true }
        guard Self.hasAccessibilityPermission else {
            failureReason = "Allow RadialConvert in System Settings › Privacy & Security › Accessibility, then leave the app running."
            return false
        }
        Self.active = self
        let mask = (CGEventMask(1) << CGEventType.leftMouseDown.rawValue) |
            (CGEventMask(1) << CGEventType.leftMouseUp.rawValue) |
            (CGEventMask(1) << CGEventType.leftMouseDragged.rawValue) |
            (CGEventMask(1) << CGEventType.keyDown.rawValue)
        guard let eventTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                               options: .defaultTap, eventsOfInterest: mask,
                                               callback: { _, type, event, _ in
            guard let active = ClickInterceptor.active else { return Unmanaged.passUnretained(event) }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                DispatchQueue.main.async { active.reenableTap() }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
                if active.onEscape?() == true { return nil }
            }
            // The opening press belongs to the wheel: report its drag and release (for press-drag-release
            // selection) and keep them from reaching the app underneath, which never saw the press.
            if type == .leftMouseDragged, active.consumeMouseUp {
                let point = event.location
                DispatchQueue.main.async { active.onPressDrag?(point) }
                return nil
            }
            if type == .leftMouseUp, active.consumeMouseUp {
                active.consumeMouseUp = false
                let point = event.location
                DispatchQueue.main.async { active.onPressRelease?(point) }
                return nil
            }
            guard type == .leftMouseDown || type == .leftMouseUp else { return Unmanaged.passUnretained(event) }
            let flags = event.flags
            guard active.modifiers.matches(flags) else { return Unmanaged.passUnretained(event) }
            // On the open wheel, let the user click its controls even if they are still holding the
            // shortcut. AppKit turns Control-click into a secondary click, which SwiftUI never reports
            // as a tap, so strip the shortcut modifiers. A shortcut click elsewhere reopens the wheel there.
            if let wheelFrame = active.presentedWheelFrame, wheelFrame.contains(event.location) {
                event.flags = flags.subtracting(active.modifiers.flags)
                return Unmanaged.passUnretained(event)
            }
            guard type == .leftMouseDown else { return Unmanaged.passUnretained(event) }
            let point = event.location
            active.consumeMouseUp = true
            DispatchQueue.main.async { active.onModifiedClick?(point) }
            return nil // Consume the modified click so the target app does not perform its normal action.
        }, userInfo: nil) else {
            failureReason = "macOS did not create the global click listener. Check Accessibility access in System Settings, then quit and reopen RadialConvert."
            return false
        }
        tap = eventTap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        failureReason = nil
        return true
    }

    private func reenableTap() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; runLoopSource = nil
        if Self.active === self { Self.active = nil }
    }
    deinit { stop() }
}
