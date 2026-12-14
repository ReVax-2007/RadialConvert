import AppKit
import SwiftUI

struct WheelAction: Identifiable, Hashable {
    enum Kind: Hashable {
        case chooseFile, convert(String), resize(ResizeMode), compressImage, removeBackground, removeLocation
        case combinePDF, imageSizedPDF, pdfPages(String), splitPDF, rotatePDF, compressPDF, extractText
        case trimSilence, extractFrame, contactSheet, archive(String), extractArchive
        case showContents, copyBundleID, extractIcon, signature
        /// A slice that opens `children` on the wheel instead of running.
        case group(String)
    }
    enum ResizeMode: Hashable { case half, fit(Int) }
    let title: String
    let symbol: String
    let kind: Kind
    var children: [WheelAction] = []
    var id: String { title }

    static func group(_ title: String, symbol: String, _ children: [WheelAction]) -> WheelAction {
        WheelAction(title: title, symbol: symbol, kind: .group(title), children: children)
    }
    /// The runnable actions: this one, or a group's children.
    var leaves: [WheelAction] { children.isEmpty ? [self] : children.flatMap(\.leaves) }
}

struct RadialGlassWheel: View {
    let context: SelectionContext
    let pointer: WheelPointerInput
    let onDismiss: () -> Void
    let onResult: (ConversionResult, Bool) -> Void
    @State private var hoverIndex: Int?
    @State private var page = 0
    @State private var appeared = false
    @State private var job: Task<Void, Never>?
    @State private var progress: Double?
    @State private var feedback: String?
    @State private var feedbackStyle = FeedbackStyle.success
    @State private var revealURLs: [URL] = []
    @State private var chosenURLs: [URL] = []
    @State private var openGroup: WheelAction?
    @State private var undoURLs: [URL] = []

    private enum FeedbackStyle { case working, success, warning, error }
    private let geometry = WheelGeometry()
    private var diameter: CGFloat { geometry.diameter }
    private var isBusy: Bool { job != nil }
    private var activeURLs: [URL] { chosenURLs.isEmpty ? context.urls : chosenURLs }
    private var allActions: [WheelAction] {
        if let openGroup { return openGroup.children }
        let actions = ConversionRouter.targets(for: activeURLs)
        return actions.isEmpty ? [WheelAction(title: "Choose File", symbol: "doc.badge.plus", kind: .chooseFile)] : actions
    }
    /// Explains an empty wheel for a selection whose items have nothing in common.
    private var noSharedActionsNotice: String? {
        activeURLs.count > 1 && ConversionRouter.targets(for: activeURLs).isEmpty
            ? "No action fits all \(activeURLs.count) selected items" : nil
    }
    private var pages: [[WheelAction]] { stride(from: 0, to: allActions.count, by: 8).map { Array(allActions[$0..<min($0 + 8, allActions.count)]) } }
    private var actions: [WheelAction] { pages.isEmpty ? [] : pages[page % pages.count] }

    var body: some View {
        ZStack {
            // Liquid Glass disc: the system glass refracts and lightly blurs what is behind it,
            // and a faint dark tint keeps the labels readable over busy content.
            Circle()
                .fill(Color.black.opacity(0.10))
                .glassEffect(.regular.tint(.white.opacity(0.04)), in: Circle())
                .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .contentShape(Circle())
                .accessibilityHidden(true)
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                SliceButton(action: action, selected: hoverIndex == index)
                    .frame(width: 88, height: 68)
                    .position(geometry.slotCenter(index, count: actions.count))
                    .allowsHitTesting(false) // The wheel-level sector math owns hover and taps.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(action.children.isEmpty ? action.title : "\(action.title), \(action.children.count) options")
                    .accessibilityHint(index < 9 ? "Press \(index + 1)" : "")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { run(action) }
            }
            centerButton
            VStack {
                HStack(spacing: 4) {
                    ForEach(pages.indices, id: \.self) { index in
                        Capsule().fill(Color.primary.opacity(index == page ? 0.8 : 0.2)).frame(width: index == page ? 12 : 4, height: 4)
                    }
                }
                .opacity(pages.count > 1 ? 1 : 0)
                .accessibilityElement()
                .accessibilityLabel("Page \(page + 1) of \(pages.count)")
                .accessibilityHidden(pages.count < 2)
                Spacer()
            }.padding(.top, 28).padding(.bottom, 32)
            .allowsHitTesting(false)
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(appeared ? 1 : 0.72)
        .opacity(appeared ? 1 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.80), value: appeared)
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) { appeared = true }
            if let notice = context.notice ?? noSharedActionsNotice { show(notice, style: .warning) }
        }
        .onChange(of: hoverIndex) { _, newValue in
            if newValue != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        .onContinuousHover { phase in
            guard case .active(let location) = phase else { hoverIndex = nil; return }
            hoverIndex = sectorIndex(at: location)
        }
        // Press-drag-release from the opening shortcut press, forwarded by the panel controller.
        .onChange(of: pointer.dragLocation) { _, location in
            if let location { hoverIndex = sectorIndex(at: location) }
        }
        .onChange(of: pointer.releaseCount) { _, _ in activateSlice(at: pointer.releaseLocation) }
        .contentShape(Circle())
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .local).onEnded { value in
            activateSlice(at: value.location)
        })
        .simultaneousGesture(DragGesture(minimumDistance: 8, coordinateSpace: .local).onEnded { value in
            guard hypot(value.translation.width, value.translation.height) >= 8 else { return }
            activateSlice(at: value.location)
        })
        .background(WheelInputView(onEscape: { openGroup == nil ? onDismiss() : closeGroup() }, onPage: turnPage, onSelect: selectSlice, onActivate: activateHovered).frame(width: 0, height: 0))
        .overlay(alignment: .bottom) { feedbackPill }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Convert wheel")
    }

    /// Close, Back out of a group, or Cancel while a job runs.
    private var centerButton: some View {
        Button {
            if let job { job.cancel() } else if openGroup != nil { closeGroup() } else { onDismiss() }
        } label: {
            ZStack {
                if let progress {
                    Circle().trim(from: 0, to: progress)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(3)
                        .animation(.linear(duration: 0.2), value: progress)
                } else if isBusy {
                    ProgressView().controlSize(.large).opacity(0.5)
                }
                VStack(spacing: 3) {
                    Image(systemName: isBusy ? "stop.fill" : openGroup != nil ? "chevron.left" : "xmark").font(.system(size: 14, weight: .semibold))
                    Text(isBusy ? "CANCEL" : openGroup != nil ? "BACK" : "CLOSE").font(.system(size: 8, weight: .bold, design: .rounded)).tracking(0.8)
                }
            }
            .foregroundStyle(.primary.opacity(0.78))
            .frame(width: 66, height: 66)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help(isBusy ? "Cancel" : openGroup != nil ? "Back (Esc)" : "Close (Esc)")
        .accessibilityLabel(isBusy ? "Cancel conversion" : openGroup != nil ? "Back" : "Close")
        .accessibilityValue(progress.map { "\(Int($0 * 100)) percent" } ?? "")
    }

    /// What the wheel will act on, shown when there's no result to report.
    private var selectionSummary: String? {
        guard let first = activeURLs.first?.lastPathComponent else { return nil }
        return activeURLs.count == 1 ? first : "\(activeURLs.count) items · \(first) + \(activeURLs.count - 1) more"
    }

    @ViewBuilder private var feedbackPill: some View {
        if let text = feedback ?? selectionSummary {
            HStack(spacing: 8) {
                Label(text, systemImage: feedback == nil ? (activeURLs.count > 1 ? "doc.on.doc" : "doc") : feedbackSymbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(feedback == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(text)
                    .accessibilityLabel(feedback == nil ? "Selected: \(text)" : text)
                if feedback != nil, !revealURLs.isEmpty {
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting(revealURLs) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Reveal in Finder")
                }
                if feedback != nil, !undoURLs.isEmpty {
                    Button("Undo") { undoLastResult() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .help("Move the files just made to the Trash")
                        .accessibilityLabel("Undo: move the new files to the Trash")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: diameter - 24)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.8))
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var feedbackSymbol: String {
        switch feedbackStyle {
        case .working: "hourglass"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "exclamationmark.circle.fill"
        }
    }

    private func show(_ message: String, style: FeedbackStyle, reveal: [URL] = [], undo: [URL] = []) {
        feedback = message
        feedbackStyle = style
        revealURLs = reveal
        undoURLs = undo
        if style != .working { AccessibilityNotification.Announcement(message).post() }
    }

    /// Moves the files the last action created to the Trash, where they can still be put back.
    private func undoLastResult() {
        let (message, failed) = OutputTrash.moveToTrash(undoURLs)
        show(message, style: failed == 0 ? .success : .warning)
    }

    private func closeGroup() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { openGroup = nil; page = 0; hoverIndex = nil }
    }

    private func turnPage(_ step: Int) {
        guard pages.count > 1 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
            page = (page + step + pages.count) % pages.count
            hoverIndex = nil
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
    private func selectSlice(_ index: Int) {
        guard actions.indices.contains(index) else { return }
        hoverIndex = index
        run(actions[index])
    }
    private func activateHovered() {
        if let hoverIndex { selectSlice(hoverIndex) }
    }
    private func sectorIndex(at point: CGPoint) -> Int? { geometry.sector(at: point, count: actions.count) }
    private func activateSlice(at point: CGPoint) {
        guard let index = sectorIndex(at: point), actions.indices.contains(index) else { return }
        run(actions[index])
    }
    private func run(_ action: WheelAction) {
        if case .group = action.kind {
            guard !isBusy else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { openGroup = action; page = 0; hoverIndex = nil }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            return
        }
        if case .chooseFile = action.kind {
            let picker = NSOpenPanel()
            picker.title = "Choose a file for RadialConvert"
            picker.prompt = "Choose"
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = true
            // The wheel floats at pop-up menu level; keep the picker above it and in front of other apps.
            picker.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            NSApp.activate()
            guard picker.runModal() == .OK else {
                show("No file selected", style: .error)
                return
            }
            chosenURLs = picker.urls
            openGroup = nil
            page = 0
            if let notice = noSharedActionsNotice { show(notice, style: .warning) }
            else { show("Selected \(picker.urls.count) file\(picker.urls.count == 1 ? "" : "s") · Choose a format", style: .success) }
            return
        }
        guard !activeURLs.isEmpty, !isBusy else { return }
        let urls = activeURLs
        let batchCount = ConversionRouter.isBatchable(action.kind) ? urls.count : 1
        let batchText = { (done: Int) in "\(action.title): \(done) of \(batchCount) done · \(min(ConversionRouter.batchWidth, batchCount)) at a time" }
        show(batchCount > 1 ? batchText(0) : "Working…", style: .working)
        progress = nil
        // Runs off the main actor; keeps going if the wheel closes, and the app model then posts a notification.
        job = Task {
            do {
                let result = try await ConversionRouter.performBatch(action.kind, on: urls) { fraction in
                    Task { @MainActor in
                        guard job != nil else { return }
                        progress = fraction
                        // A batch reports one step per finished file.
                        if batchCount > 1 { show(batchText(Int((fraction * Double(batchCount)).rounded())), style: .working) }
                    }
                }
                job = nil; progress = nil
                show(result.message, style: result.failures > 0 ? .warning : .success, reveal: result.outputs, undo: result.outputs)
                onResult(result, false)
            } catch is CancellationError {
                job = nil; progress = nil
                show("Cancelled", style: .warning)
            } catch {
                job = nil; progress = nil
                show(error.localizedDescription, style: .error)
                onResult(ConversionResult(message: error.localizedDescription), true)
            }
        }
    }
}

private struct SliceButton: View {
    let action: WheelAction
    let selected: Bool
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: action.symbol).font(.system(size: selected ? 23 : 20, weight: .medium)).symbolRenderingMode(.hierarchical)
            Text(action.children.isEmpty ? action.title : "\(action.title) ›").font(.system(size: 10, weight: selected ? .semibold : .medium, design: .rounded)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(.primary.opacity(selected ? 1 : 0.82))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .background(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.28)) : AnyShapeStyle(Color.white.opacity(0.07)))
        )
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.white.opacity(selected ? 0.45 : 0.16), lineWidth: 0.8))
        .scaleEffect(selected ? 1.09 : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: selected)
        .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }
}

/// Escape, Return, number keys, arrow keys and the scroll wheel for the wheel's window. Local monitors are used because the
/// SwiftUI hosting view, not this helper, is first responder and owns hit testing.
private struct WheelInputView: NSViewRepresentable {
    let onEscape: () -> Void
    let onPage: (Int) -> Void
    let onSelect: (Int) -> Void
    let onActivate: () -> Void
    func makeNSView(context: Context) -> InputView { InputView(onEscape: onEscape, onPage: onPage, onSelect: onSelect, onActivate: onActivate) }
    func updateNSView(_ nsView: InputView, context: Context) {
        nsView.onEscape = onEscape; nsView.onPage = onPage; nsView.onSelect = onSelect; nsView.onActivate = onActivate
    }
    final class InputView: NSView {
        var onEscape: () -> Void
        var onPage: (Int) -> Void
        var onSelect: (Int) -> Void
        var onActivate: () -> Void
        private var monitor: Any?
        private var scrollAccumulator: CGFloat = 0
        init(onEscape: @escaping () -> Void, onPage: @escaping (Int) -> Void, onSelect: @escaping (Int) -> Void, onActivate: @escaping () -> Void) {
            self.onEscape = onEscape; self.onPage = onPage; self.onSelect = onSelect; self.onActivate = onActivate
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                return self.handle(event) ? nil : event
            }
        }
        private func handle(_ event: NSEvent) -> Bool {
            if event.type == .keyDown {
                switch event.keyCode {
                case 53: onEscape()
                case 123, 126: onPage(-1) // left, up
                case 124, 125: onPage(1)  // right, down
                case 36, 76: onActivate() // Return, Enter: run the highlighted slice
                default:
                    // 1–8 pick a slice on the current page, clockwise from the top.
                    guard let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...8).contains(digit) else { return false }
                    onSelect(digit - 1)
                }
                return true
            }
            // Trackpads send many small deltas; turn one page per deliberate swipe.
            if event.phase == .began || event.phase == [] && event.momentumPhase == [] { scrollAccumulator = 0 }
            guard event.momentumPhase == [] else { return true }
            scrollAccumulator += abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 30 : 1
            if abs(scrollAccumulator) >= threshold {
                onPage(scrollAccumulator > 0 ? -1 : 1)
                scrollAccumulator = 0
            }
            return true
        }
    }
}
