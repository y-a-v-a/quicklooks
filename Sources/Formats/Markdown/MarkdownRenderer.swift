import AppKit

/// Markdown, rendered: headings, emphasis, lists, quotes, tables, links, and
/// code in green monospace.
///
/// Foundation's own CommonMark parser (with GitHub tables and strikethrough)
/// does the parsing. It returns the text with block structure attached as
/// `presentationIntent` and inline styling as `inlinePresentationIntent`, and
/// this file only turns those into AppKit attributes. What it leaves alone is
/// handled here: YAML front matter, task-list boxes and empty table cells.
enum MarkdownRenderer {

    /// Long lines are not cut as TextSource cuts them for the line-based
    /// previewers: this text wraps, and a wrapped paragraph of 2 MB is laid
    /// out as fast as 2 MB of short ones (0.6 s, measured). `maxBytes` is
    /// the bound.
    static func render(url: URL, maxBytes: Int = 2 << 20) throws -> NSAttributedString {
        let text = try TextSource.read(url, maxBytes: maxBytes, maxLines: .max)
        let source = text.lines.joined(separator: "\n")

        let (frontMatter, whole) = splitFrontMatter(source)
        let cut = firstScreen(of: whole)
        let markdown = cut ?? whole
        var options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        options.appliesSourcePositionAttributes = true
        let parsed = try AttributedString(markdown: markdown, options: options, baseURL: url)

        let out = text.header(url)
        if let frontMatter {
            let box = MarkdownBlock(.fill(MarkdownStyle.frontMatterFill), padding: 16, marginBelow: 18)
            out.append(NSAttributedString(string: frontMatter + "\n", attributes: [
                .font: MarkdownStyle.code, .foregroundColor: MarkdownStyle.secondary,
                .paragraphStyle: MarkdownStyle.paragraph(after: 0, lineSpacing: 2, blocks: [box])
            ]))
        }
        var writer = BlockWriter(out: out, source: markdown.split(omittingEmptySubsequences: false) {
            $0 == "\n" || $0 == "\r" || $0 == "\r\n"
        }.map { Array($0.utf8) })
        for (intent, range) in parsed.runs[\.presentationIntent] {
            writer.write(parsed[range], intent: intent)
        }
        writer.finish()
        if cut == nil { text.writeFooter(into: out) }
        return out
    }

    /// The start of `markdown` for a first screen: its first
    /// `FirstScreen.lines` lines, up to the next blank line outside a fenced
    /// code block, so a paragraph or a fence is not split. Nil when there is
    /// no first screen, or no such blank line before the end.
    ///
    /// Unlike the line-based previewers, this text is parsed: a link whose
    /// definition comes later, or a list that goes on, shows differently
    /// until the whole text replaces it.
    static func firstScreen(of markdown: String) -> String? {
        guard let screen = FirstScreen.current else { return nil }
        var fence: (marker: Character, length: Int)?
        var lineCount = 0
        var end = markdown.startIndex
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            lineCount += 1
            end = line.endIndex
            let marker = line.drop { $0 == " " }
            if line.count - marker.count <= 3, let first = marker.first, first == "`" || first == "~" {
                let run = marker.prefix { $0 == first }.count
                let rest = marker.dropFirst(run)
                if let open = fence {
                    if first == open.marker, run >= open.length, rest.allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                } else if run >= 3, first == "~" || !rest.contains("`") {
                    fence = (first, run)
                }
            }
            guard lineCount >= screen.lines, fence == nil,
                  line.allSatisfy({ $0 == " " || $0 == "\t" }) else { continue }
            guard end < markdown.endIndex else { return nil }
            screen.stop()
            return String(markdown[..<end])
        }
        return nil
    }

    /// A `---` block at the very top, as Jekyll, Hugo and Obsidian write it.
    static func splitFrontMatter(_ s: String) -> (String?, String) {
        guard s.hasPrefix("---\n") else { return (nil, s) }
        var lines = s.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) else { return (nil, s) }
        let front = lines[1..<end].joined(separator: "\n")
        lines.removeSubrange(0...end)
        return (front, lines.joined(separator: "\n"))
    }
}

/// Appends one parsed block at a time. Remembers the list items, quotes and
/// tables already started, since their paragraphs arrive one by one and must
/// share a marker, a bar or a grid.
private struct BlockWriter {

    let out: NSMutableAttributedString
    let source: [[UInt8]]           // the lines as the parser counts them, for what it does not report
    private var seenListItems: Set<Int> = []
    private var quoteBlocks: [Int: MarkdownBlock] = [:]
    private var table: (id: Int, grid: NSTextTable, columns: [PresentationIntent.TableColumn], around: [NSTextBlock])?
    private var row = -1
    private var nextColumn = 0
    private var previousList: Int?

    init(out: NSMutableAttributedString, source: [[UInt8]]) { self.out = out; self.source = source }

    mutating func write(_ text: AttributedSubstring, intent: PresentationIntent?) {
        let parts = intent?.components ?? []           // innermost first
        let lists = parts.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
        let outerList = lists.last?.identity
        if let previousList, previousList != outerList { spaceAfterLastParagraph(14) }
        previousList = outerList
        guard let kind = parts.first?.kind else {
            closeTable()
            out.append(inline(text, font: MarkdownStyle.body, paragraph: MarkdownStyle.paragraph()))
            return
        }
        // Outermost first: a quote inside a list item starts where the item's
        // text does, and only a quote around the list holds its marker.
        var blocks: [NSTextBlock] = []
        var depth = 0
        var item: PresentationIntent.IntentType?
        var itemBlocks: [NSTextBlock] = []
        var itemDepth = 0
        var marker: String?
        var list: PresentationIntent.IntentType?
        var listCount = 0
        let hanging: CGFloat = 24
        func markerStyle() -> NSParagraphStyle {
            MarkdownStyle.paragraph(indent: CGFloat(max(itemDepth - 1, 0)) * 24, hanging: hanging,
                                    after: 6, blocks: itemBlocks)
        }
        for p in parts.reversed() {
            switch p.kind {
            case .orderedList, .unorderedList:
                depth += 1
                listCount += 1
                list = p
            case .listItem:
                if let lone = marker {
                    closeTable()
                    out.append(bullet(lone + "\t\n", style: markerStyle()))
                }
                (item, itemBlocks, itemDepth) = (p, blocks, depth)
                marker = nil
                if let list, seenListItems.insert(p.identity).inserted {
                    marker = listMarker(p.kind, ordered: list.kind == .orderedList, depth: listCount)
                }
            case .blockQuote:
                let block = quoteBlocks[p.identity] ?? {
                    let b = MarkdownBlock(.quoteBar, marginBelow: blocks.isEmpty ? 14 : 0)
                    b.setWidth(14, type: .absoluteValueType, for: .padding, edge: .minX)
                    if depth > 0 { b.setWidth(CGFloat(depth) * 24, type: .absoluteValueType, for: .margin, edge: .minX) }
                    return b
                }()
                quoteBlocks[p.identity] = block
                blocks.append(block)
                depth = 0
            default:
                break
            }
        }
        let color = blocks.isEmpty ? MarkdownStyle.text : MarkdownStyle.secondary
        let indent = CGFloat(max(depth - 1, 0)) * 24
        let itemStyle = markerStyle()

        let inItem = item != nil && blocks.count == itemBlocks.count
        if !inItem, let lone = marker {
            closeTable()
            out.append(bullet(lone + "\t\n", style: itemStyle))
            marker = nil
        }

        // A table, code block or rule in a list item starts where the item's
        // text does: an unseen block around it holds that margin.
        var boxed = blocks
        if inItem {
            let inset = NSTextBlock()
            inset.setValue(100, type: .percentageValueType, for: .width)
            inset.setWidth(indent + hanging, type: .absoluteValueType, for: .margin, edge: .minX)
            boxed.append(inset)
        }

        if case .tableCell(let column) = kind {
            if let marker {
                closeTable()
                out.append(bullet(marker + "\t\n", style: itemStyle))
            }
            cell(text, column: column, parts: parts, around: boxed)
            return
        }
        closeTable()

        switch kind {
        case .header(let level):
            let rule: [NSTextBlock] = level <= 2 ? [MarkdownBlock(.dottedRule, marginBelow: 18)] : []
            let style = MarkdownStyle.paragraph(indent: inItem ? indent : 0, hanging: inItem ? hanging : 0,
                                                before: level <= 2 ? 14 : 8, after: level <= 2 ? 8 : 10,
                                                blocks: blocks + rule)
            if inItem { out.append(bullet((marker ?? "") + "\t", style: style)) }
            out.append(inline(text, font: MarkdownStyle.heading(level), paragraph: style, color: color))
        case .codeBlock(let language):
            if let marker { out.append(bullet(marker + "\t\n", style: itemStyle)) }
            var code = String(text.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            let box = MarkdownBlock(.fill(MarkdownStyle.codeFill), padding: 18, marginBelow: 16)
            let block = MarkdownCode.highlight(code + "\n", language: language)
            block.addAttribute(.paragraphStyle, value: MarkdownStyle.paragraph(
                after: 0, lineSpacing: 3, blocks: boxed + [box]),
                range: NSRange(location: 0, length: block.length))
            out.append(block)
        case .thematicBreak:
            if let marker { out.append(bullet(marker + "\t\n", style: itemStyle)) }
            out.append(NSAttributedString(string: "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 4),
                .paragraphStyle: MarkdownStyle.paragraph(after: 14, blocks: boxed + [MarkdownBlock(.dottedRule)])
            ]))
        default:
            if inItem {
                var body = inline(text, font: MarkdownStyle.body, paragraph: itemStyle, color: color)
                var lead = marker.map { $0 + "\t" } ?? "\t"
                (body, lead) = taskBox(body, bullet: lead, isFirst: marker != nil && startsWithTaskMarker(text))
                out.append(bullet(lead, style: itemStyle))
                out.append(body)
            } else {
                out.append(inline(text, font: MarkdownStyle.body,
                                  paragraph: MarkdownStyle.paragraph(blocks: blocks), color: color))
            }
        }
    }

    mutating func finish() { closeTable() }

    /// List items sit close together; the block after a list gets the
    /// normal paragraph gap again, by widening the list's last paragraph.
    private func spaceAfterLastParagraph(_ spacing: CGFloat) {
        guard out.length > 0 else { return }
        let range = (out.string as NSString).paragraphRange(for: NSRange(location: out.length - 1, length: 0))
        guard let style = out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              let wider = style.mutableCopy() as? NSMutableParagraphStyle else { return }
        wider.paragraphSpacing = max(wider.paragraphSpacing, spacing)
        out.addAttribute(.paragraphStyle, value: wider, range: range)
    }

    // MARK: lists

    private func bullet(_ text: String, style: NSParagraphStyle) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: MarkdownStyle.body, .foregroundColor: MarkdownStyle.secondary, .paragraphStyle: style
        ])
    }

    private func listMarker(_ kind: PresentationIntent.Kind, ordered: Bool, depth: Int) -> String {
        guard case .listItem(let ordinal) = kind else { return "\u{2022}" }
        if ordered { return "\(ordinal)." }
        return ["\u{2022}", "\u{25E6}", "\u{25AA}"][(depth - 1) % 3]
    }

    /// Whether the source of this text opens with `[ ] ` or `[x] ` right
    /// after its list marker. The parsed text alone cannot tell: `\\[x]`
    /// and `**[x]**` read the same there and are not task markers.
    private func startsWithTaskMarker(_ text: AttributedSubstring) -> Bool {
        guard let position = text.runs.first?.markdownSourcePosition,
              source.indices.contains(position.startLine - 1) else { return false }
        let line = source[position.startLine - 1], at = position.startColumn - 1
        guard at >= 1, at + 3 < line.count, line[at - 1] == UInt8(ascii: " ") || line[at - 1] == UInt8(ascii: "\t")
        else { return false }
        return line[at] == UInt8(ascii: "[") && " xX".utf8.contains(line[at + 1])
            && line[at + 2] == UInt8(ascii: "]") && line[at + 3] == UInt8(ascii: " ")
    }

    /// `[ ]` and `[x]` at the start of an item become a box instead of a bullet.
    private func taskBox(_ body: NSAttributedString, bullet: String, isFirst: Bool) -> (NSAttributedString, String) {
        guard isFirst else { return (body, bullet) }
        let s = body.string
        let box: String
        if s.hasPrefix("[ ] ") { box = "\u{2610}" }
        else if s.hasPrefix("[x] ") || s.hasPrefix("[X] ") { box = "\u{2611}" }
        else { return (body, bullet) }
        return (body.attributedSubstring(from: NSRange(location: 4, length: body.length - 4)), box + "\t")
    }

    // MARK: tables

    private mutating func cell(_ text: AttributedSubstring, column: Int, parts: [PresentationIntent.IntentType],
                               around: [NSTextBlock]) {
        guard let tableIntent = parts.first(where: { if case .table = $0.kind { return true }; return false }),
              case .table(let columns) = tableIntent.kind else { return }
        if table?.id != tableIntent.identity {
            closeTable()
            let grid = NSTextTable()
            grid.numberOfColumns = columns.count
            // Drawing collapsed borders, AppKit takes every enclosing block for a
            // table cell and throws on any other kind.
            grid.collapsesBorders = around.isEmpty
            grid.hidesEmptyCells = false
            table = (tableIntent.identity, grid, columns, around)
            row = -1
        }
        var rowIndex = 0
        for p in parts { if case .tableRow(let r) = p.kind { rowIndex = r } }
        if rowIndex != row { fillRow(); row = rowIndex; nextColumn = 0 }
        while nextColumn < column { appendCell(nil, column: nextColumn) }
        appendCell(text, column: column)
    }

    /// The parser drops empty cells, and NSTextTable needs every one of them.
    private mutating func fillRow() {
        guard let table, row >= 0 else { return }
        while nextColumn < table.columns.count { appendCell(nil, column: nextColumn) }
    }

    private mutating func appendCell(_ text: AttributedSubstring?, column: Int) {
        guard let table else { return }
        let block = NSTextTableBlock(table: table.grid, startingRow: max(row, 0), rowSpan: 1,
                                     startingColumn: column, columnSpan: 1)
        block.setWidth(0.5, type: .absoluteValueType, for: .border)
        block.setBorderColor(MarkdownStyle.tableBorder)
        block.setWidth(8, type: .absoluteValueType, for: .padding)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .maxX)
        if row == 0 { block.backgroundColor = MarkdownStyle.tableHeaderFill }
        let alignment: NSTextAlignment
        switch table.columns[safe: column]?.alignment {
        case .center: alignment = .center
        case .right: alignment = .right
        default: alignment = .natural
        }
        let style = MarkdownStyle.paragraph(after: 0, alignment: alignment, blocks: table.around + [block])
        let font = row == 0 ? NSFont.boldSystemFont(ofSize: MarkdownStyle.bodySize) : MarkdownStyle.body
        if let text {
            out.append(inline(text, font: font, paragraph: style))
        } else {
            out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
        }
        nextColumn = column + 1
    }

    private mutating func closeTable() {
        guard let around = table?.around else { return }
        fillRow()
        table = nil
        // Space after the grid; an empty paragraph outside the table.
        out.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 6), .paragraphStyle: MarkdownStyle.paragraph(after: 0, blocks: around)
        ]))
    }

    // MARK: inline

    /// One block's text with emphasis, code, links and images applied,
    /// ending in a newline so it is a paragraph of its own.
    private func inline(_ text: AttributedSubstring, font: NSFont, paragraph: NSParagraphStyle,
                        color: NSColor = MarkdownStyle.text) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            var s = String(text[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            // Breaks that follow each other share a run: one for each.
            if intent.contains(.lineBreak) { s = String(repeating: "\u{2028}", count: s.count) }   // new line, same paragraph
            if intent.contains(.softBreak) { s = String(repeating: " ", count: s.count) }

            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if intent.contains(.code) {
                attrs[.font] = traits.contains(.bold) ? MarkdownStyle.codeBold : MarkdownStyle.code
                attrs[.foregroundColor] = MarkdownStyle.codeText
                attrs[.backgroundColor] = MarkdownStyle.codeFill
                attrs[MarkdownStyle.inlineCode] = true
                // A little air inside the fill; no-break, so a wrap never
                // leaves an empty green box at the end of a line.
                s = "\u{202F}" + s + "\u{202F}"
            } else if intent.contains(.inlineHTML) || intent.contains(.blockHTML) {
                if intent.contains(.blockHTML), s.hasSuffix("\n") { s.removeLast() }   // we add our own
                attrs[.font] = MarkdownStyle.code
                attrs[.foregroundColor] = MarkdownStyle.secondary
            } else if !traits.isEmpty {
                let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
                attrs[.font] = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attrs[.link] = link }
            if run.imageURL != nil {
                s = "\u{1F5BC}\u{FE0E} " + (s.isEmpty ? (run.imageURL?.lastPathComponent ?? "image") : s)
                attrs[.foregroundColor] = MarkdownStyle.secondary
            }
            result.append(NSAttributedString(string: s, attributes: attrs))
        }
        result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
        return result
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
