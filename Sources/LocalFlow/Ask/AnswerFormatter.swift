import Foundation

/// A table in an answer: a header row and the rows under it, every row the same width.
struct AnswerTable: Equatable {
    let header: [String]
    let rows: [[String]]

    /// The first column names the rows (a payoff matrix: the corner cell is empty), so
    /// it's drawn like the header.
    var labelsRows: Bool {
        header.first?.trimmingCharacters(in: .whitespaces).isEmpty == true && header.count > 1
    }
}

/// Splits a model answer into what each part is drawn as: prose, code, headings, tables,
/// formulas and drawings. Works on partial text mid-stream: an unclosed code fence is
/// code so far, a table is its rows so far, and a drawing still being written is a
/// placeholder rather than a wall of SVG.
enum AnswerFormatter {
    enum Segment: Equatable {
        case prose(String)
        case code(String)
        /// `#` to `######`, as a level from 1.
        case heading(Int, String)
        case table(AnswerTable)
        /// A formula on its own lines, as LaTeX.
        case math(String)
        /// A finished drawing, as SVG.
        case picture(String)
        /// A drawing that hasn't finished arriving.
        case drawing
    }

    /// Fences whose contents are a formula or a drawing, not code to show.
    private static let mathFences: Set<String> = ["math", "latex", "tex"]
    private static let pictureFences: Set<String> = ["svg"]

    /// - Parameter isComplete: the answer has finished arriving. A drawing left unfinished
    ///   then (the answer was cut off) is shown as what was written, not as still drawing.
    static func segments(_ text: String, isComplete: Bool = false) -> [Segment] {
        var segments: [Segment] = []
        var prose: [Substring] = []
        // "\r\n" is one character to Swift, so it's made a plain line break first.
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var index = 0

        func flushProse() {
            // Blank lines around it go; the first line keeps its indent (a nested list).
            var kept = prose[...]
            while let first = kept.first, first.allSatisfy(\.isWhitespace) { kept = kept.dropFirst() }
            while let last = kept.last, last.allSatisfy(\.isWhitespace) { kept = kept.dropLast() }
            prose = []
            var joined = kept.joined(separator: "\n")
            while joined.last?.isWhitespace == true { joined.removeLast() }
            if kept.count == 1 { joined = joined.trimmingCharacters(in: .whitespaces) }
            if !joined.isEmpty { segments.append(.prose(bulleted(joined))) }
        }

        /// A drawing that never closed: still on its way, or (the answer over) what there is of it.
        func unfinishedDrawing(_ written: String) -> Segment {
            isComplete ? .code(written) : .drawing
        }

        /// The lines from `start` up to one that `closes` (not included), and where to
        /// carry on. With no closing line, everything that's left and `closed` false.
        func block(from start: Int, until closes: (Substring) -> Bool) -> (lines: [Substring], next: Int, closed: Bool) {
            var end = start
            while end < lines.count, !closes(lines[end]) { end += 1 }
            return (Array(lines[start..<end]), min(end + 1, lines.count), end < lines.count)
        }

        func body(_ lines: [Substring]) -> String {
            lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```"), !trimmed.dropFirst(3).contains("```") {
                flushProse()
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                let fenced = block(from: index + 1) { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
                let content = body(fenced.lines)
                index = fenced.next
                if pictureFences.contains(language) || (content.hasPrefix("<svg") && ["xml", "html", ""].contains(language)) {
                    if content.contains("</svg>") {
                        segments.append(.picture(content))
                    } else if !fenced.closed {
                        segments.append(unfinishedDrawing(content))
                    } else if !content.isEmpty {
                        segments.append(.code(content)) // the fence closed on something that isn't a whole drawing
                    }
                } else if mathFences.contains(language) {
                    if !content.isEmpty { segments.append(.math(content)) }
                } else if !content.isEmpty {
                    segments.append(.code(content))
                }
            } else if opensDrawing(trimmed) {
                // A drawing written straight into the answer, without a fence.
                flushProse()
                if trimmed.contains("</svg>") {
                    segments.append(.picture(trimmed))
                    index += 1
                } else {
                    let drawn = block(from: index + 1) { $0.contains("</svg>") }
                    let closing = drawn.closed ? [lines[drawn.next - 1]] : []
                    let written = body([line] + drawn.lines + closing)
                    segments.append(drawn.closed ? .picture(written) : unfinishedDrawing(written))
                    index = drawn.next
                }
            } else if let formula = displayMath(at: index, in: lines) {
                flushProse()
                if !formula.latex.isEmpty { segments.append(.math(formula.latex)) }
                index = formula.next
            } else if let table = table(at: index, in: lines) {
                flushProse()
                segments.append(.table(table.table))
                index = table.next
            } else if let heading = heading(trimmed) {
                flushProse()
                segments.append(.heading(heading.level, heading.text))
                index += 1
            } else {
                prose.append(line)
                index += 1
            }
        }
        flushProse()
        return segments
    }

    /// A line that starts an SVG's own tag (`<svg viewBox=…`), not a sentence about `<svg>`.
    private static func opensDrawing(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("<svg") else { return false }
        return ["xmlns", "viewbox", "width=", "height="].contains(where: trimmed.lowercased().contains)
    }

    /// `$$ … $$` or `\[ … \]`, on one line or opening and closing on lines of their own.
    /// One that hasn't closed yet stays prose until it does, and so does one with words
    /// after it on its line (that's a formula in a sentence).
    private static func displayMath(at index: Int, in lines: [Substring]) -> (latex: String, next: Int)? {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where trimmed.hasPrefix(open) {
            let rest = trimmed.dropFirst(open.count)
            if rest.hasSuffix(close), trimmed.count >= open.count + close.count {
                let latex = rest.dropLast(close.count)
                return latex.contains(close) ? nil : (latex.trimmingCharacters(in: .whitespaces), index + 1)
            }
            if rest.contains(close) { return nil }
            var collected = [String(rest)]
            var end = index + 1
            while end < lines.count {
                let line = lines[end].trimmingCharacters(in: .whitespaces)
                // A blank line ends a paragraph: whatever opened above it wasn't a formula.
                if line.isEmpty { return nil }
                if line.hasSuffix(close) {
                    collected.append(String(line.dropLast(close.count)))
                    let latex = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    return (latex, end + 1)
                }
                collected.append(line)
                end += 1
            }
            return nil
        }
        return nil
    }

    /// A header row, the `|---|` row under it, and the rows that follow.
    private static func table(at index: Int, in lines: [Substring]) -> (table: AnswerTable, next: Int)? {
        guard index + 1 < lines.count, isRow(lines[index]), isSeparator(lines[index + 1]) else { return nil }
        let header = cells(lines[index])
        var rows: [[String]] = []
        var end = index + 2
        while end < lines.count, isRow(lines[end]) {
            rows.append(cells(lines[end]))
            end += 1
        }
        let width = max(header.count, rows.map(\.count).max() ?? 0)
        func padded(_ row: [String]) -> [String] { row + Array(repeating: "", count: width - row.count) }
        return (AnswerTable(header: padded(header), rows: rows.map(padded)), end)
    }

    private static func isRow(_ line: Substring) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") && trimmed.count > 1
    }

    private static func isSeparator(_ line: Substring) -> Bool {
        guard isRow(line) else { return false }
        let marks = cells(line)
        return !marks.isEmpty && marks.allSatisfy { cell in
            cell.contains("-") && cell.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " }
        }
    }

    /// A row's cells, split on the bars that aren't escaped (`\|`).
    static func cells(_ line: Substring) -> [String] {
        var trimmed = Substring(line.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("|") { trimmed = trimmed.dropFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed = trimmed.dropLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        // Inside a formula a bar is an absolute value, not the end of the cell.
        var inFormula = false
        for character in trimmed {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "$" {
                inFormula.toggle()
                current.append(character)
            } else if character == "|", !inFormula {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).hasPrefix(" ") else { return nil }
        let text = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    /// List dashes and stars become bullets, keeping how far each is indented.
    private static func bulleted(_ prose: String) -> String {
        prose.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            let rest = line.dropFirst(indent.count)
            guard rest.hasPrefix("- ") || rest.hasPrefix("* ") else { return String(line) }
            return indent + "•" + rest.dropFirst(1)
        }.joined(separator: "\n")
    }
}

/// Prose split into ordinary words and the formulas written among them.
enum AnswerInline {
    enum Run: Equatable {
        case text(String)
        /// LaTeX from `$…$` or `\(…\)`.
        case math(String)
    }

    /// `$…$` counts as a formula only when it hugs what's inside it and no digit follows,
    /// so "$5 and $10" stays money.
    static func runs(_ text: String) -> [Run] {
        var runs: [Run] = []
        var plain = ""
        var index = text.startIndex

        func flush() {
            if !plain.isEmpty { runs.append(.text(plain)) }
            plain = ""
        }

        while index < text.endIndex {
            if let formula = formula(in: text, at: index) {
                flush()
                runs.append(.math(formula.latex))
                index = formula.end
            } else {
                plain.append(text[index])
                index = text.index(after: index)
            }
        }
        flush()
        return runs
    }

    private static func formula(in text: String, at index: String.Index) -> (latex: String, end: String.Index)? {
        let rest = text[index...]
        if rest.hasPrefix("\\(") {
            let start = text.index(index, offsetBy: 2)
            guard let close = text.range(of: "\\)", range: start..<text.endIndex) else { return nil }
            let latex = text[start..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            return latex.isEmpty || latex.contains(where: \.isNewline) ? nil : (latex, close.upperBound)
        }
        if rest.hasPrefix("$$") {
            // A set-apart formula written inside a sentence.
            let start = text.index(index, offsetBy: 2)
            guard let close = text.range(of: "$$", range: start..<text.endIndex) else { return nil }
            let latex = text[start..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            return latex.isEmpty || latex.contains(where: \.isNewline) ? nil : (latex, close.upperBound)
        }
        guard rest.hasPrefix("$") else { return nil }
        // Not an escaped dollar, and not the tail of a word like "US$".
        if index > text.startIndex {
            let before = text[text.index(before: index)]
            if before == "\\" || before == "$" { return nil }
        }
        let start = text.index(after: index)
        guard start < text.endIndex, !text[start].isWhitespace else { return nil }
        var cursor = start
        while cursor < text.endIndex {
            let character = text[cursor]
            if character.isNewline { return nil }
            if character == "\\" {
                // Skip what's escaped, a dollar included.
                cursor = text.index(cursor, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            }
            if character == "$" {
                let latex = text[start..<cursor]
                let after = text.index(after: cursor)
                let digitFollows = after < text.endIndex && text[after].isNumber
                guard let last = latex.last, !last.isWhitespace, !digitFollows else { return nil }
                return (String(latex), after)
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }
}
