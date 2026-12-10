import AppKit
import ApplicationServices
import UniformTypeIdentifiers

struct SelectionContext {
    var urls: [URL]
    /// Shown on the wheel when the selection couldn't be read (for example, Automation access denied).
    var notice: String?
    var isApplication: Bool { urls.first?.pathExtension.lowercased() == "app" }
    var primaryType: UTType? { urls.first.flatMap { UTType(filenameExtension: $0.pathExtension) } }
}

enum FinderSelectionResolver {
    private static let finderBundleID = "com.apple.finder"

    /// Resolves what the user clicked, off the main thread.
    /// 1. The Finder item under the pointer (via Accessibility, which the shortcut already requires).
    ///    If that item is part of Finder's selection, the whole selection is used, so batches still work.
    /// 2. Otherwise, Finder's selection when Finder is frontmost.
    static func resolve(at point: CGPoint) async -> SelectionContext {
        let finderIsFrontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderBundleID }
        return await Task.detached(priority: .userInitiated) {
            let hovered = finderItem(at: point)
            guard hovered != nil || finderIsFrontmost else { return SelectionContext(urls: []) }
            let selection = finderSelection()
            switch (hovered, selection) {
            case (let item?, .success(let selected)):
                let standardized = selected.map(\.standardizedFileURL)
                return SelectionContext(urls: standardized.contains(item.standardizedFileURL) ? standardized : [item])
            case (let item?, .failure):
                return SelectionContext(urls: [item]) // The hovered item is enough; no need to nag about Automation.
            case (nil, .success(let selected)):
                return SelectionContext(urls: selected)
            case (nil, .failure(let notice)):
                return SelectionContext(urls: [], notice: notice.message)
            }
        }.value
    }

    /// The file URL of the Finder icon or row under a global (top-left origin) point.
    private static func finderItem(at point: CGPoint) -> URL? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == finderBundleID else { return nil }
        // The hit is often a label or image inside the item; walk up to the element that carries the URL.
        // List rows keep the URL on a child cell, so check a row's children too.
        for _ in 0..<6 {
            if let url = fileURL(of: element) { return url }
            if stringAttribute(element, kAXRoleAttribute) == kAXRowRole as String {
                for child in children(of: element) { if let url = fileURL(of: child) { return url } }
            }
            guard let parent: AXUIElement = attribute(element, kAXParentAttribute) else { return nil }
            element = parent
        }
        return nil
    }

    private struct Notice: Error { let message: String }

    /// Finder's selection via osascript, so a first-run Automation prompt never blocks the main thread.
    private static func finderSelection() -> Result<[URL], Notice> {
        let script = """
        tell application "Finder"
        set selectedPaths to {}
        repeat with selectedItem in (get selection)
            try
                set end of selectedPaths to POSIX path of (selectedItem as alias)
            end try
        end repeat
        set AppleScript's text item delimiters to linefeed
        return selectedPaths as text
        end tell
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return .failure(Notice(message: "Couldn't read Finder's selection.")) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // -1743: the user denied (or hasn't granted) Automation access to Finder.
            if errorText.contains("-1743") {
                return .failure(Notice(message: "Allow RadialConvert to control Finder in System Settings › Privacy & Security › Automation."))
            }
            return .failure(Notice(message: "Couldn't read Finder's selection."))
        }
        let paths = (String(data: data, encoding: .utf8) ?? "").components(separatedBy: .newlines).filter { !$0.isEmpty }
        return .success(paths.map { URL(fileURLWithPath: $0) })
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
    private static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) }
    private static func children(of element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) ?? [] }
    private static func fileURL(of element: AXUIElement) -> URL? {
        if let url: URL = attribute(element, kAXURLAttribute), url.isFileURL { return url }
        if let string: String = attribute(element, kAXURLAttribute), let url = URL(string: string), url.isFileURL { return url }
        return nil
    }
}
