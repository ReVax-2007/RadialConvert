import AppKit

/// Renders Markdown to styled text for RTF and HTML export. Foundation parses the Markdown,
/// but converting its result straight to NSAttributedString loses block structure (headings,
/// lists, quotes, code blocks, even paragraph breaks), so blocks are laid out here.
enum MarkdownRenderer {
    static func render(_ markdown: String, baseSize: CGFloat = 13) throws -> NSAttributedString {
        let parsed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))
        let output = NSMutableAttributedString()
        var previous: PresentationIntent?
        var isFirstRun = true
        for run in parsed.runs {
            let intent = run.presentationIntent
            if isFirstRun || intent != previous {
                if !isFirstRun { output.append(NSAttributedString(string: separator(from: previous, to: intent))) }
                output.append(NSAttributedString(string: prefix(for: intent), attributes: [.font: NSFont.systemFont(ofSize: baseSize)]))
                previous = intent
                isFirstRun = false
            }
            output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes(for: run, block: intent, baseSize: baseSize)))
        }
        return output
    }

    /// Cells of one table row are tab-separated; every other block starts on a new line.
    private static func separator(from old: PresentationIntent?, to new: PresentationIntent?) -> String {
        guard let oldRow = rowIdentity(old), oldRow == rowIdentity(new) else { return "\n" }
        return "\t"
    }

    private static func rowIdentity(_ intent: PresentationIntent?) -> Int? {
        intent?.components.first { if case .tableRow = $0.kind { true } else if case .tableHeaderRow = $0.kind { true } else { false } }?.identity
    }

    private static func prefix(for intent: PresentationIntent?) -> String {
        guard let components = intent?.components else { return "" }
        var result = ""
        let listDepth = components.filter { if case .listItem = $0.kind { true } else { false } }.count
        if let item = components.first(where: { if case .listItem = $0.kind { true } else { false } }), case .listItem(let ordinal) = item.kind {
            let isOrdered = components.contains { if case .orderedList = $0.kind { true } else { false } }
            result += String(repeating: "    ", count: max(listDepth - 1, 0)) + (isOrdered ? "\(ordinal). " : "• ")
        }
        if components.contains(where: { if case .blockQuote = $0.kind { true } else { false } }) { result = "▎ " + result }
        if components.contains(where: { if case .thematicBreak = $0.kind { true } else { false } }) { result += "———" }
        return result
    }

    private static func attributes(for run: AttributedString.Runs.Run, block: PresentationIntent?, baseSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let kinds = block?.components.map(\.kind) ?? []
        var size = baseSize
        var traits: NSFontTraitMask = []
        var monospaced = false
        for kind in kinds {
            switch kind {
            case .header(let level): size = [26, 21, 17, 15, 13, 13][min(max(level, 1), 6) - 1] * baseSize / 13; traits.insert(.boldFontMask)
            case .codeBlock: monospaced = true
            default: break
            }
        }
        let inline = run.inlinePresentationIntent ?? []
        if inline.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
        if inline.contains(.emphasized) { traits.insert(.italicFontMask) }
        if inline.contains(.code) { monospaced = true }
        var font = monospaced ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular) : NSFont.systemFont(ofSize: size)
        if !traits.isEmpty { font = NSFontManager.shared.convert(font, toHaveTrait: traits) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = kinds.contains { if case .header = $0 { true } else { false } } ? 8 : 4
        var result: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        if inline.contains(.strikethrough) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link { result[.link] = link }
        return result
    }
}
