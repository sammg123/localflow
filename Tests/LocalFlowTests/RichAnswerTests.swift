import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LocalFlow

@Suite("Answers: tables, formulas and drawings")
struct RichAnswerParsingTests {
    private typealias Segment = AnswerFormatter.Segment

    // MARK: Tables

    @Test("a payoff matrix comes out as a table whose first column names the rows")
    func payoffMatrix() {
        let text = """
        Here it is:

        |   | L | C | R |
        |---|---|---|---|
        | **U** | 3, 2 | 1, 1 | 0, 4 |
        | **M** | 2, 3 | 4, 0 | 1, 1 |
        | **D** | 1, 0 | 2, 2 | 3, 3 |

        The equilibrium is (D, R).
        """
        let table = AnswerTable(header: ["", "L", "C", "R"], rows: [
            ["**U**", "3, 2", "1, 1", "0, 4"], ["**M**", "2, 3", "4, 0", "1, 1"], ["**D**", "1, 0", "2, 2", "3, 3"],
        ])
        #expect(AnswerFormatter.segments(text) == [.prose("Here it is:"), .table(table), .prose("The equilibrium is (D, R).")])
        #expect(table.labelsRows)
        #expect(!AnswerTable(header: ["Player", "Payoff"], rows: []).labelsRows)
    }

    @Test("a table still arriving shows the rows it has; short rows are filled out, alignment marks accepted")
    func partialAndRaggedTables() {
        #expect(AnswerFormatter.segments("| a | b |\n|:--|--:|\n| 1 | 2 |\n| 3")
            == [.table(AnswerTable(header: ["a", "b"], rows: [["1", "2"], ["3", ""]]))])
        // Only a header so far: not a table yet.
        #expect(AnswerFormatter.segments("| a | b |") == [.prose("| a | b |")])
        #expect(AnswerFormatter.segments("| a | b |\n|---|---|") == [.table(AnswerTable(header: ["a", "b"], rows: []))])
    }

    @Test("a bar inside a cell is kept when it's escaped, and a formula in a cell keeps its backslashes")
    func cells() {
        #expect(AnswerFormatter.cells("| a \\| b | $\\frac{1}{2}$ |") == ["a | b", "$\\frac{1}{2}$"])
        #expect(AnswerFormatter.cells("x | y") == ["x", "y"])
    }

    // MARK: Formulas

    @Test("a formula on its own lines is set apart: $$ on one line, across lines, or in \\[ \\]")
    func displayMath() {
        #expect(AnswerFormatter.segments("So:\n$$E = mc^2$$\nDone.") == [.prose("So:"), .math("E = mc^2"), .prose("Done.")])
        #expect(AnswerFormatter.segments("$$\n\\begin{pmatrix} 1 & 2 \\\\ 3 & 4 \\end{pmatrix}\n$$")
            == [.math("\\begin{pmatrix} 1 & 2 \\\\ 3 & 4 \\end{pmatrix}")])
        #expect(AnswerFormatter.segments("\\[ \\sum_{i=1}^n i \\]") == [.math("\\sum_{i=1}^n i")])
        #expect(AnswerFormatter.segments("```latex\nx^2\n```") == [.math("x^2")])
    }

    @Test("a formula that hasn't closed yet stays as the words written so far")
    func unclosedDisplayMath() {
        #expect(AnswerFormatter.segments("$$\n\\frac{1}{2}") == [.prose("$$\n\\frac{1}{2}")])
    }

    @Test("formulas among words are picked out; money isn't mistaken for one")
    func inlineMath() {
        #expect(AnswerInline.runs("Let $x^2$ and \\(y\\) be.") == [.text("Let "), .math("x^2"), .text(" and "), .math("y"), .text(" be.")])
        #expect(AnswerInline.runs("It costs $5 and $10 more.") == [.text("It costs $5 and $10 more.")])
        #expect(AnswerInline.runs("Pay $5, or $x$ if less.") == [.text("Pay $5, or "), .math("x"), .text(" if less.")])
        #expect(AnswerInline.runs("A \\$ sign and $a\\$b$.") == [.text("A \\$ sign and "), .math("a\\$b"), .text(".")])
        #expect(AnswerInline.runs("No close $x here") == [.text("No close $x here")])
        #expect(AnswerInline.runs("") == [])
    }

    // MARK: Drawings

    private let svg = ##"<svg viewBox="0 0 100 60" width="100" height="60" xmlns="http://www.w3.org/2000/svg"><path d="M5 55 L95 5" stroke="#f5f5f7" fill="none"/></svg>"##

    @Test("a finished drawing is a picture; one still being written is a placeholder, never a wall of SVG")
    func drawings() {
        #expect(AnswerFormatter.segments("Look:\n```svg\n\(svg)\n```\nSee?") == [.prose("Look:"), .picture(svg), .prose("See?")])
        #expect(AnswerFormatter.segments("Look:\n```svg\n<svg viewBox=\"0 0 10 10\"><path d=\"M0") == [.prose("Look:"), .drawing])
        // Written without a fence, or in one marked xml.
        #expect(AnswerFormatter.segments(svg) == [.picture(svg)])
        #expect(AnswerFormatter.segments("```xml\n\(svg)\n```") == [.picture(svg)])
        #expect(AnswerFormatter.segments("<svg viewBox=\"0 0 10 10\">\n<circle r=\"2\"/>\n</svg>\nDone.")
            == [.picture("<svg viewBox=\"0 0 10 10\">\n<circle r=\"2\"/>\n</svg>"), .prose("Done.")])
        #expect(AnswerFormatter.segments("<svg viewBox=\"0 0 10 10\">\n<circle") == [.drawing])
    }

    @Test("a drawing that only draws is safe: shapes, text, gradients, arrowheads and reuse of its own parts")
    func safeDrawings() {
        #expect(SVGSafety.isSafe(svg))
        #expect(SVGSafety.isSafe(##"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 10"><defs><marker id="a"><path d="M0 0"/></marker><linearGradient id="g"><stop offset="0" stop-color="#fff"/></linearGradient></defs><path style="stroke:#fff" fill="url(#g)" marker-end="url( '#a' )" d="M0 0"/><use xlink:href="#a"/><text font-family="Helvetica">u(x) &lt; 3</text><title>A line</title></svg>"##))
    }

    @Test("each attribute is checked: addresses only inside the drawing, no handlers, escapes or schemes")
    func attributes() {
        #expect(SVGSafety.isSafe(attribute: "fill", value: "url(#grad)"))
        #expect(SVGSafety.isSafe(attribute: "xlink:href", value: " #arrow"))
        #expect(SVGSafety.isSafe(attribute: "xmlns", value: "http://www.w3.org/2000/svg"))
        #expect(SVGSafety.isSafe(attribute: "style", value: "fill: #4da3ff; stroke-width: 2"))
        for (name, value) in [
            ("href", "https://evil.example"), ("xlink:href", "a.svg#b"), ("src", "x.png"), ("onclick", "x()"),
            ("xml:base", "https://evil.example/"), ("fill", "url(https://evil.example/p)"),
            ("style", "fill:url( 'HTTPS://evil.example' )"), ("style", "background:\\75rl(x)"),
            ("style", "fill:image-set('x.png' 1x)"), ("fill", "url(#a) url(//evil.example)"),
            ("font-family", "x; src: url(data:font/woff;base64,AA)"), ("href", "javascript:alert(1)"),
        ] {
            #expect(!SVGSafety.isSafe(attribute: name, value: value), "\(name)=\(value) got through")
        }
    }

    @Test("a drawing that reaches outside itself, or brings a script, is refused", arguments: [
        #"<svg><image href="https://evil.example/x.png?q=secret"/></svg>"#,
        #"<svg><script>fetch('https://evil.example')</script></svg>"#,
        #"<svg onload="x()"><path d="M0 0"/></svg>"#,
        #"<svg><a href="https://evil.example"><text>x</text></a></svg>"#,
        #"<svg><use xlink:href="https://evil.example/a.svg#b"/></svg>"#,
        #"<svg><rect fill="url(https://evil.example/p)"/></svg>"#,
        #"<svg><style>@import url("https://evil.example/s.css");</style></svg>"#,
        #"<svg><foreignObject><iframe src="https://evil.example"/></foreignObject></svg>"#,
        #"<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]><svg>&x;</svg>"#,
        #"<svg><set attributeName="href" to="https://evil.example"/></svg>"#,
        #"<svg><rect style="fill:url('//evil.example/p')"/></svg>"#,
        ##"<svg><style>.a{fill:url(https://evil.example/p)}</style></svg>"##,
        ##"<svg><style>@\69mport 'https://evil.example/s.css';</style></svg>"##,
        ##"<svg xmlns:x="http://www.w3.org/2000/svg"><x:image href="https://evil.example/x.png"/></svg>"##,
        ##"<svg><filter id="f"><feImage href="https://evil.example/x.png"/></filter></svg>"##,
        ##"<svg><?xml-stylesheet href="https://evil.example/s.css"?><path d="M0 0"/></svg>"##,
        ##"<svg><path d="M0 0" style="fill:\75rl(https://evil.example)"/></svg>"##,
        "<svg><path d=\"M0 0\"/>", // never closed
        "<p>not a drawing</p>",
    ])
    func unsafeDrawings(svg: String) {
        #expect(!SVGSafety.isSafe(svg))
    }

    @Test("a drawing built to stall the check is answered at once", .timeLimit(.minutes(1)))
    func stallingDrawing() {
        let started = ContinuousClock.now
        let spaces = String(repeating: " ", count: 150_000)
        #expect(SVGSafety.isSafe("<svg viewBox=\"0 0 1 1\"><g href=\(spaces)\"#a\"/></svg>") == true)
        #expect(!SVGSafety.isSafe("<svg><g href=\(spaces)\"x\"/></svg>"))
        let deep = String(repeating: "<g>", count: 500) + String(repeating: "</g>", count: 500)
        #expect(!SVGSafety.isSafe("<svg>\(deep)</svg>"))
        #expect(started.duration(to: .now) < .seconds(2))
    }

    @Test("a drawing too big to be worth waiting for is refused")
    func hugeDrawing() {
        #expect(!SVGSafety.isSafe("<svg>" + String(repeating: "<path d=\"M0 0\"/>", count: 20_000) + "</svg>"))
    }

    // MARK: The rest

    @Test("headings, bullets and code keep working beside them")
    func headingsBulletsCode() {
        let text = "## Setup\n- one\n  * two\n1. three\n```swift\nlet x = 1\n```\n#hashtag isn't a heading"
        #expect(AnswerFormatter.segments(text) == [
            .heading(2, "Setup"), .prose("• one\n  • two\n1. three"), .code("let x = 1"), .prose("#hashtag isn't a heading"),
        ])
    }

    @Test("the fonts formulas need are checked for on disk: where the app says they were built, or beside the program")
    func mathFonts() {
        let built = "/x/release/SwiftMath_SwiftMath.bundle"
        let files = Set(MathFonts.needed.map { built + "/" + $0 })
        let note: [String: Any] = [MathFonts.infoKey: built]
        #expect(MathFonts.isAvailable(info: note, beside: [], exists: files.contains))
        // The folder is there but a font was removed, or the whole build folder is gone.
        #expect(!MathFonts.isAvailable(info: note, beside: [], exists: { $0.hasSuffix(".otf") }))
        #expect(!MathFonts.isAvailable(info: note, beside: [], exists: { _ in false }))
        // Run from the build folder: no note, and they're beside the program.
        let beside = [URL(fileURLWithPath: "/elsewhere"), URL(fileURLWithPath: "/x/release")]
        #expect(MathFonts.isAvailable(info: nil, beside: beside, exists: files.contains))
        #expect(!MathFonts.isAvailable(info: nil, beside: [URL(fileURLWithPath: "/elsewhere")], exists: files.contains))
        #expect(MathFonts.isAvailable) // here, in the tests
    }

    @Test("an answer that was cut off shows what was written of a drawing, not an endless placeholder")
    func cutOffDrawing() {
        let partial = "Look:\n```svg\n<svg viewBox=\"0 0 10 10\"><path d=\"M0"
        #expect(AnswerFormatter.segments(partial) == [.prose("Look:"), .drawing])
        #expect(AnswerFormatter.segments(partial, isComplete: true)
            == [.prose("Look:"), .code("<svg viewBox=\"0 0 10 10\"><path d=\"M0")])
        // A fence that closed on half a drawing is over either way.
        #expect(AnswerFormatter.segments("```svg\n<svg viewBox=\"0 0 1 1\">\n```") == [.code("<svg viewBox=\"0 0 1 1\">")])
        // A sentence about the tag isn't a drawing.
        #expect(AnswerFormatter.segments("<svg> elements are scalable.\nMore.") == [.prose("<svg> elements are scalable.\nMore.")])
    }

    @Test("Windows line endings split like any others")
    func windowsLineEndings() {
        #expect(AnswerFormatter.segments("# T\r\n\r\n| a | b |\r\n|---|---|\r\n| 1 | 2 |\r\nEnd")
            == [.heading(1, "T"), .table(AnswerTable(header: ["a", "b"], rows: [["1", "2"]])), .prose("End")])
    }

    @Test("a set-apart formula with words after it is a formula in that sentence, and doesn't swallow the lines below")
    func displayMathInASentence() {
        #expect(AnswerFormatter.segments("$$E=mc^2$$ is famous.\n\nNext $$x$$.") == [.prose("$$E=mc^2$$ is famous.\n\nNext $$x$$.")])
        #expect(AnswerInline.runs("$$E=mc^2$$ is famous.") == [.math("E=mc^2"), .text(" is famous.")])
        // An opening with no close before the paragraph ends was never a formula.
        #expect(AnswerFormatter.segments("$$\nx\n\nAnother paragraph\n$$") == [.prose("$$\nx\n\nAnother paragraph\n$$")])
    }

    @Test("bars inside a formula don't split a cell; backticks closed on their own line aren't a fence; a list keeps its indent")
    func smallCases() {
        #expect(AnswerFormatter.cells("| $|x|$ | y |") == ["$|x|$", "y"])
        #expect(AnswerFormatter.segments("```x``` is inline\nmore") == [.prose("```x``` is inline\nmore")])
        #expect(AnswerFormatter.segments("\n  - nested\n  - list\n") == [.prose("  • nested\n  • list")])
    }

    @Test("a formula too long or too deeply nested is never handed to the typesetter")
    @MainActor
    func formulaLimits() {
        #expect(AnswerPictures.isTypesettable("\\frac{1}{2}"))
        #expect(!AnswerPictures.isTypesettable(String(repeating: "{", count: 200)))
        #expect(!AnswerPictures.isTypesettable(String(repeating: "x", count: AnswerPictures.maxFormulaLength + 1)))
        #expect(AnswerPictures.formula(String(repeating: "^{", count: 200), size: 15, color: .white, display: false) == nil)
    }
}

@MainActor
@Suite("Answers: drawn")
struct RichAnswerRenderTests {
    private let svg = ##"<svg viewBox="0 0 200 120" width="200" height="120" xmlns="http://www.w3.org/2000/svg"><path d="M10 110 L190 10" stroke="#f5f5f7" stroke-width="2" fill="none"/></svg>"##

    @Test("a formula is typeset into a picture, in line or set apart; nonsense comes back as nothing")
    func formulas() throws {
        let inline = try #require(AnswerPictures.formula("x^2 + \\frac{1}{2}", size: 15, color: .white, display: false))
        #expect(inline.image.size.width > 20 && inline.image.size.height > 10)
        #expect(inline.descent > 0) // the fraction hangs below the line
        let matrix = try #require(AnswerPictures.formula("\\begin{pmatrix} 3,2 & 1,1 \\\\ 0,4 & 2,2 \\end{pmatrix}",
                                                         size: 18, color: .white, display: true))
        #expect(matrix.image.size.height > 30)
        #expect(AnswerPictures.formula("\\notacommand{", size: 15, color: .white, display: false) == nil)
        // The same formula again is the same picture, not typeset twice.
        #expect(AnswerPictures.formula("x^2 + \\frac{1}{2}", size: 15, color: .white, display: false) === inline)
    }

    @Test("a safe drawing becomes a picture at its own size; an unsafe one never does")
    func drawings() throws {
        let image = try #require(AnswerPictures.drawing(svg))
        #expect(image.size == NSSize(width: 200, height: 120))
        #expect(AnswerPictures.drawing(#"<svg><image href="https://evil.example/x.png"/></svg>"#) == nil)
        #expect(AnswerPictures.drawing("<svg>not really</svg") == nil)
    }

    @Test("an answer with a matrix, formulas and a graph draws in both palettes", arguments: [true, false])
    func wholeAnswer(dark: Bool) throws {
        let answer = """
        ## Payoff matrix
        Player 1 picks the row, player 2 the column, with $u_1, u_2$ in each cell.

        |   | L | C | R |
        |---|---|---|---|
        | **U** | 3, 2 | 1, 1 | 0, 4 |
        | **M** | 2, 3 | 4, 0 | 1, 1 |
        | **D** | 1, 0 | 2, 2 | 3, 3 |

        The expected payoff is
        $$E[u_1] = \\sum_{j} \\sigma_2(j)\\, u_1(i, j) = \\frac{1}{3}(3 + 1 + 0)$$
        - (D, R) is the only Nash equilibrium.

        ```svg
        <svg viewBox="0 0 320 180" width="320" height="180" xmlns="http://www.w3.org/2000/svg">
        <line x1="40" y1="150" x2="300" y2="150" stroke="#f5f5f7" stroke-width="1.5"/>
        <line x1="40" y1="150" x2="40" y2="15" stroke="#f5f5f7" stroke-width="1.5"/>
        <path d="M40 140 Q150 130 290 25" stroke="#4da3ff" stroke-width="2.5" fill="none"/>
        <text x="300" y="166" fill="#f5f5f7" font-size="12" text-anchor="end">q</text>
        <text x="28" y="22" fill="#f5f5f7" font-size="12" text-anchor="end">u</text>
        </svg>
        ```
        """
        let palette = dark ? AnswerPalette.window : AnswerPalette.system(.light)
        let view = RichAnswer(answer: answer, palette: palette)
            .padding(18)
            .frame(width: 460)
            .background(dark ? Color.black : Color.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2

        let image = try #require(renderer.nsImage)

        #expect(image.size.width == 460)
        #expect(image.size.height > 420) // the table, the formula and the graph each take room
        if let dir = ProcessInfo.processInfo.environment["LOCALFLOW_SNAPSHOT_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("rich-answer-\(dark ? "dark" : "light").png"))
        }
    }
}
