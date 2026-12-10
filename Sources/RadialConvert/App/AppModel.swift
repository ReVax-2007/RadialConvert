import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var isListening = false
    @Published var permissionGranted = false
    @Published var lastMessage = "Ready when you are"
    @Published var shortcutStatus = "Shortcut is off"
    @Published var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var shortcut = ShortcutModifiers(rawValue: UserDefaults.standard.string(forKey: "shortcutModifiers") ?? "") ?? .controlCommand {
        didSet {
            UserDefaults.standard.set(shortcut.rawValue, forKey: "shortcutModifiers")
            interceptor.modifiers = shortcut
            if isListening { shortcutStatus = "Ready · \(shortcut.spelledOut) + click" }
        }
    }
    @Published var loginItemMessage: String?
    @Published var outputFolder: URL? = OutputNamer.customFolder {
        didSet { OutputNamer.customFolder = outputFolder }
    }
    @Published var availableUpdate: UpdateChecker.Release?
    @Published var removesLocation = UserDefaults.standard.bool(forKey: "removeLocationWhenConverting") {
        didSet { UserDefaults.standard.set(removesLocation, forKey: "removeLocationWhenConverting") }
    }
    /// Names of the HelperTool programs found on this Mac; refreshed whenever the menu opens.
    @Published var installedTools = Set(HelperTool.all.filter(\.isInstalled).map(\.name))
    let panelController = RadialPanelController()
    private let interceptor = ClickInterceptor()

    func start() {
        permissionGranted = ClickInterceptor.hasAccessibilityPermission
        interceptor.modifiers = shortcut
        interceptor.onModifiedClick = { [weak self] point in
            Task { @MainActor in self?.presentWheel(at: point, pressHeld: true) }
        }
        interceptor.onPressDrag = { [weak self] point in
            Task { @MainActor in self?.panelController.pressDragged(to: point) }
        }
        interceptor.onPressRelease = { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                if self.isResolvingSelection { self.pendingRelease = point } else { self.panelController.pressReleased(at: point) }
            }
        }
        interceptor.onEscape = { [weak self] in
            guard let self else { return false }
            Task { @MainActor in self.panelController.dismiss() }
            return self.panelController.isVisible
        }
        panelController.onPresentationChanged = { [weak self] wheelFrame in
            self?.interceptor.presentedWheelFrame = wheelFrame
        }
        if permissionGranted { startListening() }
        checkForUpdates(manual: false)
    }

    /// Asks where outputs should go; cancelling keeps the current choice.
    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Converted files will be saved in this folder."
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { outputFolder = url }
    }

    /// Opens the wheel for the files or image on the clipboard. A copied image is saved first, to the
    /// chosen output folder or Downloads.
    func convertClipboard() {
        let folder = outputFolder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        do {
            presentWheel(for: try ClipboardImporter.files(from: .general, savingImagesIn: folder))
        } catch {
            lastMessage = error.localizedDescription
        }
    }

    /// At launch this checks at most once a day and stays quiet on failure; from the menu it reports the result.
    func checkForUpdates(manual: Bool) {
        let lastCheckKey = "lastUpdateCheck"
        if !manual, let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        Task {
            let release = await UpdateChecker.latestRelease()
            if release != nil { UserDefaults.standard.set(Date(), forKey: lastCheckKey) }
            if let release, UpdateChecker.isNewer(release.version, than: UpdateChecker.currentVersion) {
                availableUpdate = release
            } else if manual {
                lastMessage = release == nil ? "Couldn't check for updates" : "RadialConvert \(UpdateChecker.currentVersion) is up to date"
            }
            if release == nil { Log.app.notice("Update check failed") }
        }
    }

    func requestPermissionAndStart() {
        if !ClickInterceptor.hasAccessibilityPermission {
            _ = ClickInterceptor.requestAccessibilityPermission()
            shortcutStatus = "Grant Accessibility access in System Settings. RadialConvert will start as soon as access is enabled."
            Task { @MainActor [weak self] in
                for _ in 0..<120 {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    self.permissionGranted = ClickInterceptor.hasAccessibilityPermission
                    if self.permissionGranted {
                        self.startListening()
                        return
                    }
                }
            }
            return
        }
        startListening()
    }

    func refreshHelperTools() {
        let installed = Set(HelperTool.all.filter(\.isInstalled).map(\.name))
        if installed != installedTools { installedTools = installed }
    }

    /// A missing tool: copies its Homebrew command to paste into Terminal, or opens its download page.
    func getHelperTool(_ tool: HelperTool) {
        if let command = tool.brewCommand {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            lastMessage = "Copied \"\(command)\". Paste it in Terminal."
        } else if let url = tool.downloadURL {
            NSWorkspace.shared.open(url)
            lastMessage = tool.manualSteps ?? "Opened \(url.host ?? "the download page")"
        }
    }

    func refreshShortcut() {
        permissionGranted = ClickInterceptor.hasAccessibilityPermission
        if permissionGranted, !isListening { startListening() }
    }

    private func startListening() {
        isListening = interceptor.start()
        shortcutStatus = isListening ? "Ready · \(shortcut.spelledOut) + click" : (interceptor.failureReason ?? "Shortcut could not start")
        if !isListening { Log.app.error("Shortcut did not start: \(self.shortcutStatus, privacy: .public)") }
    }

    private var isResolvingSelection = false
    private var pendingRelease: CGPoint?

    func presentWheel(at point: CGPoint, pressHeld: Bool = false) {
        guard !isResolvingSelection else { return }
        isResolvingSelection = true
        pendingRelease = nil
        Task {
            let context = await FinderSelectionResolver.resolve(at: point)
            isResolvingSelection = false
            show(context, at: point, pressHeld: pressHeld)
            // A quick press-drag-release can finish before the selection lookup does.
            if let release = pendingRelease {
                pendingRelease = nil
                panelController.pressReleased(at: release)
            }
        }
    }

    /// Files handed over by the "Open in RadialConvert" service (Finder's right-click menu), shown at the pointer.
    func presentWheel(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        show(SelectionContext(urls: urls), at: Self.pointerInGlobalCoordinates(), pressHeld: false)
    }

    private func show(_ context: SelectionContext, at point: CGPoint, pressHeld: Bool) {
        lastMessage = context.urls.first?.lastPathComponent ?? "Choose an action"
        panelController.show(at: point, context: context, pressHeld: pressHeld) { [weak self] result, isError in
            self?.handle(result, isError: isError)
        }
    }

    /// The pointer in CG global coordinates (top-left origin on the primary display).
    private static func pointerInGlobalCoordinates() -> CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    /// Results land here even after the wheel closes. Long jobs finished in the background get a notification.
    private func handle(_ result: ConversionResult, isError: Bool) {
        lastMessage = result.message
        guard !panelController.isVisible, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = isError ? "Conversion failed" : "Conversion finished"
            content.body = result.message
            content.userInfo = ["outputs": result.outputs.map(\.path)]
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemMessage = nil
        } catch {
            loginItemMessage = error.localizedDescription
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        if status == .requiresApproval {
            loginItemMessage = "Approve RadialConvert in System Settings › General › Login Items."
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func presentWheelAtPointer() {
        presentWheel(at: Self.pointerInGlobalCoordinates())
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 24, weight: .medium)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("RadialConvert").font(.headline)
                    Text("Local actions, one gesture away").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Label(model.isListening ? "Listening for  \(model.shortcut.symbols) click" : model.shortcutStatus, systemImage: model.isListening ? "dot.radiowaves.left.and.right" : "hand.raised")
                .font(.system(size: 12, weight: .medium))
            Text(model.lastMessage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Toggle("Remove Location When Converting", isOn: $model.removesLocation)
                .toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
                .help("Converted, resized and compressed photos leave out where they were taken")
            Toggle("Open at Login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                .toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
            if let message = model.loginItemMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let update = model.availableUpdate {
                Button("Get RadialConvert \(update.version)…") { NSWorkspace.shared.open(update.htmlURL) }
                    .buttonStyle(.bordered).tint(.green)
            }
            HStack {
                Button("Open Convert Wheel") { model.presentWheelAtPointer() }
                    .buttonStyle(.borderedProminent)
                Button("Convert Clipboard") { model.convertClipboard() }
                    .buttonStyle(.bordered)
                    .help("Open the wheel for copied files, or for a copied image saved as Pasted Image.png")
            }
            Menu {
                Button("Beside the Original") { model.outputFolder = nil }
                Button("Choose Folder…") { model.chooseOutputFolder() }
            } label: {
                Label("Save to: \(model.outputFolder?.lastPathComponent ?? "Beside the Original")", systemImage: "folder")
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
            .help(model.outputFolder?.path ?? "Converted files are saved next to the files they came from")
            Menu {
                ForEach(HelperTool.all) { tool in
                    if model.installedTools.contains(tool.name) {
                        Button { } label: { Label("\(tool.name): \(tool.unlocks)", systemImage: "checkmark.circle.fill") }
                            .disabled(true)
                    } else {
                        Button { model.getHelperTool(tool) } label: {
                            Label("Get \(tool.name): \(tool.unlocks)", systemImage: tool.brewCommand == nil ? "safari" : "doc.on.clipboard")
                        }
                    }
                }
                Divider()
                Text("Getting a Homebrew tool copies its install command for Terminal.")
            } label: {
                Label("Helper Tools: \(model.installedTools.count) of \(HelperTool.all.count) installed", systemImage: "wrench.and.screwdriver")
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
            .help("Optional tools that add formats and actions")
            if !model.permissionGranted {
                Text("Accessibility access is needed to catch the global shortcut.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Enable Shortcut…") { model.requestPermissionAndStart() }.buttonStyle(.bordered)
            } else if !model.isListening {
                Button("Try Shortcut Again") { model.requestPermissionAndStart() }.buttonStyle(.bordered)
            }
            Divider()
            HStack {
                Picker("Shortcut", selection: $model.shortcut) {
                    ForEach(ShortcutModifiers.allCases) { option in Text("\(option.symbols) Click").tag(option) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                .help("Modifier keys to hold while clicking a file")
                Spacer()
                Button("Check for Updates") { model.checkForUpdates(manual: true) }.buttonStyle(.plain).foregroundStyle(.secondary)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(16).frame(width: 300)
        .onAppear { model.refreshShortcut(); model.refreshHelperTools() }
    }
}
