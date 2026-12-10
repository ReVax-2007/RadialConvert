import SwiftUI
import AppKit
import UserNotifications

@main
struct RadialConvertApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let icon = NSImage(contentsOf: iconURL) {
                icon.isTemplate = false
                icon.size = NSSize(width: 18, height: 18)
                button.image = icon
                button.imageScaling = .scaleProportionallyDown
            } else {
                button.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: "RadialConvert")
            }
            button.toolTip = "RadialConvert"
            // Clicks open the menu; files dropped on the icon open the wheel for them.
            let dropView = StatusItemDropView(frame: button.bounds)
            dropView.onClick = { [weak self] in self?.togglePopover(nil) }
            dropView.onDrop = { [weak self] urls in self?.model.presentWheel(for: urls) }
            button.addSubview(dropView)
        }
        popover.behavior = .transient
        popover.animates = true
        let menu = NSHostingController(rootView: MenuBarView().environmentObject(model))
        menu.sizingOptions = .preferredContentSize
        popover.contentViewController = menu
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        // "Open in RadialConvert" in Finder's right-click menu (declared under NSServices in Info.plist).
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        model.start()
    }

    /// Service handler for "Open in RadialConvert": the files Finder sent, on the wheel at the pointer.
    @objc func openFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            error.pointee = "RadialConvert didn't receive any files." as NSString
            return
        }
        model.presentWheel(for: urls)
    }

    /// Clicking a "Conversion finished" notification reveals the new files in Finder.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let paths = response.notification.request.content.userInfo["outputs"] as? [String] ?? []
        guard !paths.isEmpty else { return }
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(sender) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}
