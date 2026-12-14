import AppKit

extension NSAttributedString.Key {
    /// Marks a paragraph (a heading) that should not be left alone at the bottom of a page.
    static let keepWithNext = NSAttributedString.Key("RadialConvertKeepWithNext")
}

/// Renders Markdown (CommonMark with GitHub tables, strikethrough and task lists) to styled text for
/// RTF, HTML and PDF export. Foundation parses the Markdown; its result carries each run's block
/// structure as a `PresentationIntent`, which is laid out here with TextKit's own building blocks:
/// text blocks for quotes, code and dividers, and text tables for tables. Colors are fixed, not
/// dynamic, so output looks the same on paper whatever the Mac's appearance.
enum MarkdownRenderer {
    typealias Run = (text: String, inline: InlinePresentationIntent, link: URL?, image: URL?)

    /// `baseURL` is the folder relative image paths are resolved against.
    static func render(_ markdown: String, baseURL: URL? = nil, baseSize: CGFloat = 12,
                       contentWidth: CGFloat = PDFBuilder.textContentSize.width) throws -> NSAttributedString {
        // Relative paths resolve against a folder only when its URL ends in a slash.
        let folder = baseURL.map { $0.isFileURL ? URL(fileURLWithPath: $0.path, isDirectory: true) : $0 }
        let parsed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible),
                                          baseURL: folder)
        let builder = Builder(baseSize: baseSize, contentWidth: contentWidth)
        builder.lay(leaves(of: parsed))
        return builder.output
    }

    /// Plain text of rendered Markdown: list items read "• item" or "1. item", indented four spaces
    /// per level; table cells of a row are joined with tabs; hard line breaks become newlines; images
    /// are left out.
    static func plainText(of rendered: NSAttributedString) -> String {
        let text = rendered.string as NSString
        func style(at location: Int) -> NSParagraphStyle? {
            rendered.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        }
        var result = ""
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            var content = text.substring(with: paragraph)
            let next = NSMaxRange(paragraph)
            let current = style(at: paragraph.location)
            if let cell = current?.textBlocks.last as? NSTextTableBlock, next < text.length,
               let following = style(at: next)?.textBlocks.last as? NSTextTableBlock,
               following.table === cell.table, following.startingRow == cell.startingRow, content.hasSuffix("\n") {
                content = String(content.dropLast()) + "\t"
            }
            // A list item's marker hangs in its indent, separated from the text by a tab.
            if let current, current.headIndent > current.firstLineHeadIndent, let tab = content.firstIndex(of: "\t") {
                let depth = Int((current.headIndent / (current.headIndent - current.firstLineHeadIndent)).rounded())
                content = String(repeating: "    ", count: max(depth - 1, 0)) + content[..<tab] + " " + content[content.index(after: tab)...]
            }
            result += content
            location = next
        }
        return result.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    // MARK: Block structure

    /// One leaf block (paragraph, heading, code block, divider or table cell) with its inline runs.
    /// `path` runs from the outermost container (list, quote, table) to the leaf itself.
    struct Leaf {
        var path: [PresentationIntent.IntentType]
        var runs: [Run]
        var kind: PresentationIntent.Kind? { path.last?.kind }
    }

    static func leaves(of parsed: AttributedString) -> [Leaf] {
        var result: [Leaf] = []
        for run in parsed.runs {
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            let piece: Run = (String(parsed[run.range].characters), run.inlinePresentationIntent ?? [], run.link, run.imageURL)
            if let last = result.last, last.path.last?.identity == path.last?.identity {
                result[result.count - 1].runs.append(piece)
            } else {
                result.append(Leaf(path: path, runs: [piece]))
            }
        }
        return result
    }

    /// Table column widths: their natural (one-line) widths when those fit; otherwise each column gets
    /// its minimum (longest word) plus a share of what is left, in proportion to how much more it
    /// wants. If even the minimums don't fit, they are scaled down to fit.
    static func columnWidths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat) -> [CGFloat] {
        let minimum = zip(natural, minimum).map { Swift.min($0, $1) }
        if natural.reduce(0, +) <= available { return natural }
        let floor = minimum.reduce(0, +)
        guard floor < available else { return minimum.map { $0 * Swift.max(available, 0) / Swift.max(floor, 1) } }
        let wants = zip(natural, minimum).map { $0 - $1 }
        let wanted = wants.reduce(0, +)
        return zip(minimum, wants).map { $0 + $1 * (available - floor) / Swift.max(wanted, 1) }
    }

    // MARK: Layout

    enum Palette {
        static let text = NSColor(srgbRed: 0.12, green: 0.14, blue: 0.16, alpha: 1)
        static let secondary = NSColor(srgbRed: 0.35, green: 0.38, blue: 0.42, alpha: 1)
        static let link = NSColor(srgbRed: 0.04, green: 0.36, blue: 0.82, alpha: 1)
        static let rule = NSColor(srgbRed: 0.82, green: 0.84, blue: 0.86, alpha: 1)
        static let quoteBar = NSColor(srgbRed: 0.80, green: 0.82, blue: 0.85, alpha: 1)
        static let codeBackground = NSColor(srgbRed: 0.965, green: 0.97, blue: 0.976, alpha: 1)
        static let inlineCodeBackground = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.95, alpha: 1)
        static let headerBackground = NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
        static let stripe = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.985, alpha: 1)
    }

    private final class Builder {
        let baseSize: CGFloat
        let contentWidth: CGFloat
        let output = NSMutableAttributedString()
        /// Text blocks shared by every paragraph of one quote or code block, so each draws as one box.
        private var blocks: [Int: NSTextBlock] = [:]
        /// List items whose marker has been drawn: later paragraphs of the item only indent.
        private var markedItems: Set<Int> = []

        init(baseSize: CGFloat, contentWidth: CGFloat) {
            self.baseSize = baseSize
            self.contentWidth = contentWidth
        }

        private var listIndent: CGFloat { baseSize * 1.8 }

        func lay(_ leaves: [Leaf]) {
            var index = 0
            while index < leaves.count {
                if let table = leaves[index].path.first(where: { if case .table = $0.kind { true } else { false } }) {
                    var end = index
                    while end < leaves.count, leaves[end].path.contains(where: { $0.identity == table.identity }) { end += 1 }
                    layTable(Array(leaves[index..<end]), table: table)
                    index = end
                } else {
                    layLeaf(leaves[index], next: index + 1 < leaves.count ? leaves[index + 1] : nil)
                    index += 1
                }
            }
        }

        // MARK: Leaves

        private func layLeaf(_ leaf: Leaf, next: Leaf?) {
            let (style, textBlocks, indent) = containerStyle(for: leaf.path)
            var runs = leaf.runs
            var marker: String?
            if let item = leaf.path.last(where: { if case .listItem = $0.kind { true } else { false } }), !markedItems.contains(item.identity) {
                markedItems.insert(item.identity)
                marker = listMarker(for: leaf.path, item: item, runs: &runs)
            }

            switch leaf.kind {
            case .header(let level)?:
                let size = headingSize(level)
                style.paragraphSpacingBefore = output.length == 0 ? 0 : size * (level <= 2 ? 1.1 : 0.9)
                style.paragraphSpacing = size * 0.45
                style.lineHeightMultiple = 1.1
                if level <= 2 {
                    let underline = fullWidthBlock()
                    underline.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    underline.setBorderColor(Palette.rule, for: .maxY)
                    underline.setWidth(size * 0.25, type: .absoluteValueType, for: .padding, edge: .maxY)
                    underline.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
                    // Space below the rule, rather than between the text and the rule.
                    underline.setWidth(style.paragraphSpacing, type: .absoluteValueType, for: .margin, edge: .maxY)
                    style.paragraphSpacing = 0
                    style.textBlocks = textBlocks + [underline]
                    style.firstLineHeadIndent = 0
                    style.headIndent = 0
                }
                let font = NSFont.systemFont(ofSize: size, weight: level <= 2 ? .bold : .semibold)
                append(runs, font: font, color: level == 6 ? Palette.secondary : Palette.text, style: style, extra: [.keepWithNext: true])

            case .codeBlock?:
                let identity = leaf.path.last!.identity
                let block = sharedBlock(for: identity) {
                    let block = fullWidthBlock()
                    block.backgroundColor = Palette.codeBackground
                    block.setWidth(0.75, type: .absoluteValueType, for: .border)
                    block.setBorderColor(Palette.rule)
                    block.setWidth(baseSize * 0.75, type: .absoluteValueType, for: .padding)
                    return block
                }
                // Margins would be filled with the box's background, so a clear block around it holds
                // the list indent and the space below.
                let spacing = spacingAfter(leaf, next: next)
                let wrapper = sharedBlock(for: -identity - 1) {
                    let wrapper = fullWidthBlock()
                    wrapper.setWidth(indent, type: .absoluteValueType, for: .padding, edge: .minX)
                    wrapper.setWidth(spacing, type: .absoluteValueType, for: .padding, edge: .maxY)
                    return wrapper
                }
                style.textBlocks = textBlocks + [wrapper, block]
                style.firstLineHeadIndent = 0
                style.headIndent = 0
                style.lineHeightMultiple = 1.15
                var code = leaf.runs.map(\.text).joined()
                if code.hasSuffix("\n") { code.removeLast() }
                let font = NSFont.monospacedSystemFont(ofSize: baseSize * 0.88, weight: .regular)
                let lines = code.components(separatedBy: "\n")
                for line in lines {
                    output.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: Palette.text, .paragraphStyle: style]))
                }

            case .thematicBreak?:
                let rule = fullWidthBlock()
                rule.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                rule.setBorderColor(Palette.rule, for: .maxY)
                rule.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
                rule.setWidth(baseSize * 0.6, type: .absoluteValueType, for: .margin, edge: .minY)
                rule.setWidth(baseSize * 1.2, type: .absoluteValueType, for: .margin, edge: .maxY)
                style.textBlocks = textBlocks + [rule]
                style.firstLineHeadIndent = 0
                style.headIndent = 0
                style.minimumLineHeight = 1
                style.maximumLineHeight = 1
                style.lineHeightMultiple = 0
                // The divider's glyph stays in the text (for copying and plain text) but isn't drawn.
                output.append(NSAttributedString(string: "⸻\n", attributes: [.font: NSFont.systemFont(ofSize: 1), .foregroundColor: NSColor.clear, .paragraphStyle: style]))

            default: // paragraph
                style.paragraphSpacing = spacingAfter(leaf, next: next)
                // Line height scales images too; keep a picture's line its own height.
                if runs.contains(where: { $0.image != nil }) { style.lineHeightMultiple = 1 }
                if let marker {
                    style.firstLineHeadIndent = indent - listIndent
                    style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
                    let ordered = marker.first?.isNumber == true
                    output.append(NSAttributedString(string: marker + "\t", attributes: [
                        .font: ordered ? NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .regular) : NSFont.systemFont(ofSize: baseSize),
                        .foregroundColor: ordered ? Palette.text : Palette.secondary, .paragraphStyle: style]))
                }
                let quoted = leaf.path.contains { if case .blockQuote = $0.kind { true } else { false } }
                append(runs, font: .systemFont(ofSize: baseSize), color: quoted ? Palette.secondary : Palette.text, style: style)
            }
        }

        /// Paragraph style, enclosing text blocks and left indent for a leaf's containers: each quote
        /// becomes a text block with a bar on its left, and list levels indent what is inside them.
        private func containerStyle(for path: [PresentationIntent.IntentType]) -> (NSMutableParagraphStyle, [NSTextBlock], CGFloat) {
            var textBlocks: [NSTextBlock] = []
            var indent: CGFloat = 0
            for component in path.dropLast() {
                switch component.kind {
                case .listItem: indent += listIndent
                case .blockQuote:
                    let margin = indent
                    textBlocks.append(sharedBlock(for: component.identity) {
                        let block = fullWidthBlock()
                        block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                        block.setBorderColor(Palette.quoteBar, for: .minX)
                        block.setWidth(baseSize, type: .absoluteValueType, for: .padding, edge: .minX)
                        block.setWidth(margin, type: .absoluteValueType, for: .margin, edge: .minX)
                        return block
                    })
                    indent = 0
                default: break
                }
            }
            let style = NSMutableParagraphStyle()
            style.textBlocks = textBlocks
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.lineHeightMultiple = 1.2
            return (style, textBlocks, indent)
        }

        /// TextKit only lays out a text block as a box (with its padding, border and background on
        /// every line) when it has a width.
        private func fullWidthBlock() -> NSTextBlock {
            let block = NSTextBlock()
            block.setContentWidth(100, type: .percentageValueType)
            return block
        }

        private func sharedBlock(for identity: Int, make: () -> NSTextBlock) -> NSTextBlock {
            if let block = blocks[identity] { return block }
            let block = make()
            blocks[identity] = block
            return block
        }

        /// Bullets change with the depth of bulleted lists (as in a browser); ordered items show their
        /// number; task items show a checkbox in place of the `[ ]` or `[x]` that starts their text.
        private func listMarker(for path: [PresentationIntent.IntentType], item: PresentationIntent.IntentType, runs: inout [Run]) -> String {
            if let first = runs.first?.text, first.first == "[", first.count >= 3,
               let box = ["[ ]": "☐", "[x]": "☑", "[X]": "☑"][String(first.prefix(3))],
               first.count == 3 || first.dropFirst(3).first == " " {
                runs[0].text = String(first.dropFirst(min(4, first.count)))
                return box
            }
            let lists = path.filter { if case .orderedList = $0.kind { true } else if case .unorderedList = $0.kind { true } else { false } }
            guard let list = lists.last, case .listItem(let ordinal) = item.kind else { return "•" }
            if case .orderedList = list.kind { return "\(ordinal)." }
            let bulletDepth = lists.filter { if case .unorderedList = $0.kind { true } else { false } }.count
            return ["•", "◦", "▪"][(bulletDepth - 1) % 3]
        }

        /// List items sit close together; other blocks are separated by about half a line.
        private func spacingAfter(_ leaf: Leaf, next: Leaf?) -> CGFloat {
            let list = leaf.path.first { if case .orderedList = $0.kind { true } else if case .unorderedList = $0.kind { true } else { false } }
            if let list, let next, next.path.contains(where: { $0.identity == list.identity }) { return baseSize * 0.3 }
            return baseSize * 0.75
        }

        private func headingSize(_ level: Int) -> CGFloat {
            baseSize * [2.0, 1.55, 1.3, 1.12, 1.0, 0.92][min(max(level, 1), 6) - 1]
        }

        // MARK: Tables

        /// A GitHub table as a text table: borders, a shaded bold header row, striped body rows, and
        /// each column's alignment. Cells left empty in the Markdown (which have no runs) are filled in.
        private func layTable(_ cells: [Leaf], table component: PresentationIntent.IntentType) {
            guard case .table(let columns) = component.kind, !columns.isEmpty else { return }
            let (_, outerBlocks, indent) = containerStyle(for: Array(cells[0].path.prefix { $0.identity != component.identity }) + [component])
            let table = NSTextTable()
            table.numberOfColumns = columns.count
            table.layoutAlgorithm = .fixedLayoutAlgorithm
            table.collapsesBorders = true
            table.hidesEmptyCells = false
            table.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
            table.setWidth(baseSize * 0.75, type: .absoluteValueType, for: .margin, edge: .maxY)

            // Rows in order, each mapping a column to its cell.
            var rows: [(header: Bool, cells: [Int: Leaf])] = []
            var rowIdentity: Int?
            for leaf in cells {
                guard let row = leaf.path.first(where: { if case .tableRow = $0.kind { true } else if case .tableHeaderRow = $0.kind { true } else { false } }),
                      case .tableCell(let column)? = leaf.kind else { continue }
                if row.identity != rowIdentity {
                    rowIdentity = row.identity
                    if case .tableHeaderRow = row.kind { rows.append((true, [:])) } else { rows.append((false, [:])) }
                }
                rows[rows.count - 1].cells[column] = leaf
            }

            var cellBlocks: [(column: Int, block: NSTextTableBlock, text: NSRange)] = []
            let horizontalPadding = baseSize * 0.6
            for (rowIndex, row) in rows.enumerated() {
                for column in 0..<columns.count {
                    let cell = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    cell.setWidth(0.75, type: .absoluteValueType, for: .border)
                    cell.setBorderColor(Palette.rule)
                    cell.setWidth(baseSize * 0.35, type: .absoluteValueType, for: .padding, edge: .minY)
                    cell.setWidth(baseSize * 0.35, type: .absoluteValueType, for: .padding, edge: .maxY)
                    cell.setWidth(horizontalPadding, type: .absoluteValueType, for: .padding, edge: .minX)
                    cell.setWidth(horizontalPadding, type: .absoluteValueType, for: .padding, edge: .maxX)
                    if row.header { cell.backgroundColor = Palette.headerBackground } else if rowIndex % 2 == 0 { cell.backgroundColor = Palette.stripe }
                    let style = NSMutableParagraphStyle()
                    style.textBlocks = outerBlocks + [cell]
                    style.lineHeightMultiple = 1.15
                    style.alignment = switch columns[column].alignment {
                    case .center: .center
                    case .right: .right
                    default: .natural
                    }
                    let font = NSFont.systemFont(ofSize: baseSize * 0.95, weight: row.header ? .semibold : .regular)
                    let start = output.length
                    append(row.cells[column]?.runs ?? [], font: font, color: Palette.text, style: style)
                    cellBlocks.append((column, cell, NSRange(location: start, length: output.length - start - 1)))
                }
            }

            // Columns as wide as their content, never narrower than their longest word, sharing out
            // the text column when everything won't fit on one line.
            var natural = [CGFloat](repeating: baseSize * 1.5, count: columns.count)
            var minimum = natural
            for cell in cellBlocks {
                let text = NSMutableAttributedString(attributedString: output.attributedSubstring(from: cell.text))
                text.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: text.length))
                natural[cell.column] = max(natural[cell.column], ceil(text.size().width))
                (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { _, word, _, _ in
                    minimum[cell.column] = max(minimum[cell.column], ceil(text.attributedSubstring(from: word).size().width))
                }
            }
            let chrome = horizontalPadding * 2 + 0.75
            let available = contentWidth - indent - CGFloat(outerBlocks.count) * baseSize * 1.5 - chrome * CGFloat(columns.count)
            let widths = MarkdownRenderer.columnWidths(natural: natural, minimum: minimum, available: available)
            for cell in cellBlocks { cell.block.setContentWidth(widths[cell.column], type: .absoluteValueType) }
        }

        // MARK: Inline

        /// Appends a block's inline runs and its paragraph end. Strong, emphasis, code, strikethrough,
        /// links and hard line breaks are styled; local images are embedded, scaled to fit.
        private func append(_ runs: [Run], font base: NSFont, color: NSColor, style: NSParagraphStyle,
                                     extra: [NSAttributedString.Key: Any] = [:]) {
            for run in runs {
                var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .foregroundColor: color]
                attributes.merge(extra) { $1 }
                var font = base
                if run.inline.contains(.code) {
                    font = .monospacedSystemFont(ofSize: base.pointSize * 0.88, weight: base.fontDescriptor.symbolicTraits.contains(.bold) ? .semibold : .regular)
                    attributes[.backgroundColor] = Palette.inlineCodeBackground
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if run.inline.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if run.inline.contains(.emphasized) { traits.insert(.italic) }
                if !traits.isEmpty {
                    let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
                    font = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
                }
                attributes[.font] = font
                if run.inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link {
                    attributes[.link] = link
                    attributes[.foregroundColor] = Palette.link
                }
                if let imageURL = run.image {
                    if let attachment = imageAttachment(imageURL, indent: style.headIndent + CGFloat(style.textBlocks.count) * baseSize * 1.5) {
                        attributes.removeValue(forKey: .backgroundColor)
                        let image = NSMutableAttributedString(attachment: attachment)
                        image.addAttributes(attributes, range: NSRange(location: 0, length: image.length))
                        output.append(image)
                        continue
                    }
                    // Remote or missing images show their description instead; nothing is downloaded.
                    attributes[.foregroundColor] = Palette.secondary
                    attributes[.font] = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: font.pointSize) ?? font
                }
                output.append(NSAttributedString(string: run.inline.contains(.lineBreak) ? "\u{2028}" : run.text, attributes: attributes))
            }
            var end: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color, .paragraphStyle: style]
            end.merge(extra) { $1 }
            output.append(NSAttributedString(string: "\n", attributes: end))
        }

        /// A local image, never wider than the text column nor taller than most of a page.
        private func imageAttachment(_ url: URL, indent: CGFloat) -> NSTextAttachment? {
            guard url.isFileURL, let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
            let maxWidth = max(contentWidth - indent, 40)
            let maxHeight = PDFBuilder.textContentSize.height * 0.8
            let scale = min(1, maxWidth / image.size.width, maxHeight / image.size.height)
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            return attachment
        }
    }
}
