import AppKit
import SwiftUI

/// The colors an answer is drawn in: light on the black answer window, or the system's
/// own in Ask Chats.
struct AnswerPalette {
    let text: Color
    let secondary: Color
    /// Behind code, and a table's header.
    let fill: Color
    let line: Color
    /// What formulas are typeset in (they're pictures, so they need a fixed color).
    let ink: NSColor

    static let window = AnswerPalette(
        text: AnswerView.primary, secondary: AnswerView.secondary, fill: Color.white.opacity(0.07),
        line: Color.white.opacity(0.16), ink: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))

    static func system(_ scheme: ColorScheme) -> AnswerPalette {
        AnswerPalette(text: .primary, secondary: .secondary, fill: Color.primary.opacity(0.06),
                      line: Color.primary.opacity(0.16), ink: scheme == .dark ? .white : .black)
    }
}

/// An answer as it's read: prose with its formulas typeset in line, headings, code,
/// tables, formulas on their own lines and drawings.
struct RichAnswer: View {
    static let bodySize: CGFloat = 15

    let answer: String
    /// False while the answer is still arriving: a drawing being written shows as on its way.
    var isComplete = true
    var palette = AnswerPalette.window
    var spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(AnswerFormatter.segments(answer, isComplete: isComplete).enumerated()), id: \.offset) { _, segment in
                block(segment)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func block(_ segment: AnswerFormatter.Segment) -> some View {
        switch segment {
        case .prose(let text):
            Self.inline(text, size: Self.bodySize, palette: palette)
                .lineSpacing(3)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Self.inline(text, size: level <= 1 ? 19 : level == 2 ? 17 : Self.bodySize, palette: palette)
                .fontWeight(.semibold)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
        case .code(let code):
            codeBlock(code)
        case .table(let table):
            AnswerTableView(table: table, palette: palette)
        case .math(let latex):
            if let formula = AnswerPictures.formula(latex, size: Self.bodySize + 3, color: palette.ink, display: true) {
                let picture = Image(nsImage: formula.image).accessibilityLabel("Formula: \(latex)")
                // One too wide for the window scrolls sideways rather than shrink out of reading size.
                ViewThatFits(in: .horizontal) {
                    picture
                    ScrollView(.horizontal, showsIndicators: false) { picture }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
            } else {
                codeBlock(latex)
            }
        case .picture(let svg):
            if let image = AnswerPictures.drawing(svg) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
                    .frame(maxWidth: image.size.width)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    // Drawn for the answer window: light lines, so always on its black.
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.92)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.line))
                    .accessibilityLabel("Drawing")
            } else {
                codeBlock(svg)
            }
        case .drawing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Drawing…").font(.system(size: 13)).foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.fill))
        }
    }

    private func codeBlock(_ code: String) -> some View {
        Text(code)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(palette.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.fill))
    }

    /// Words with their bold, italics and `code`, and each formula among them typeset
    /// and set on the line of text it belongs to.
    static func inline(_ text: String, size: CGFloat, palette: AnswerPalette) -> Text {
        AnswerInline.runs(text).reduce(Text("")) { line, run in
            switch run {
            case .text(let words):
                return Text("\(line)\(Text(AnswerView.inlineMarkdown(words)))")
            case .math(let latex):
                guard let formula = AnswerPictures.formula(latex, size: size, color: palette.ink, display: false) else {
                    return Text("\(line)\(Text(latex).font(.system(size: size - 1.5, design: .monospaced)))")
                }
                let picture = Text(Image(nsImage: formula.image)).baselineOffset(-formula.descent)
                return Text("\(line)\(picture.accessibilityLabel(latex))")
            }
        }
        .font(.system(size: size))
    }
}

/// A table: a header row, lines between the cells, and when the first column names the
/// rows (a payoff matrix), that column set like the header.
struct AnswerTableView: View {
    let table: AnswerTable
    let palette: AnswerPalette

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(table.header.enumerated()), id: \.offset) { column, text in
                    cell(text, row: 0, column: column, isLabel: true)
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { row, cells in
                GridRow {
                    ForEach(Array(cells.enumerated()), id: \.offset) { column, text in
                        cell(text, row: row + 1, column: column, isLabel: column == 0 && table.labelsRows)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(_ text: String, row: Int, column: Int, isLabel: Bool) -> some View {
        RichAnswer.inline(text, size: 13.5, palette: palette)
            .fontWeight(isLabel ? .semibold : .regular)
            .foregroundStyle(palette.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isLabel ? palette.fill : Color.clear)
            .overlay(alignment: .leading) {
                if column > 0 { Rectangle().fill(palette.line).frame(width: 1) }
            }
            .overlay(alignment: .top) {
                if row > 0 { Rectangle().fill(palette.line).frame(height: 1) }
            }
    }
}
