import AppKit
import SwiftMath

/// Whether a drawing the model wrote is safe to put on screen. An SVG can ask for things
/// from outside (an image, a font, a stylesheet), and fetching one would tell whoever
/// serves it that the answer was read, and can carry words out in its address. So only a
/// drawing made of plain shapes and text, pointing at nothing but its own parts, is ever
/// drawn; anything else is shown as its source instead.
///
/// It's read as XML, once, element by element: only the listed elements pass, and every
/// attribute is checked. (Searching the text for bad patterns can be dodged with CSS and
/// XML escapes, and can be made to take minutes.)
enum SVGSafety {
    /// Bigger than any drawing worth waiting for.
    static let maxLength = 200_000
    static let maxElements = 5_000
    static let maxDepth = 64

    /// Shapes, text, and what styles or reuses them. No `style`, `script`, `image`,
    /// `foreignObject`, `a`, filters or animation.
    static let allowedElements: Set<String> = [
        "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan", "textpath",
        "defs", "lineargradient", "radialgradient", "stop", "clippath", "mask", "marker", "pattern", "symbol", "use",
        "title", "desc",
    ]

    static func isSafe(_ svg: String) -> Bool {
        let data = Data(svg.utf8)
        guard data.count <= maxLength else { return false }
        let lower = svg.lowercased()
        // A document type can define entities that pull in files; none is needed to draw.
        guard lower.hasPrefix("<svg"), !lower.contains("<!doctype"), !lower.contains("<!entity") else { return false }
        let parser = XMLParser(data: data)
        let checker = Checker()
        parser.delegate = checker
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        return parser.parse() && checker.isSafe && checker.sawDrawing
    }

    /// One attribute. Addresses may only point inside the drawing (`#name`), and nothing
    /// may carry a script, an escape, or an address of any kind.
    static func isSafe(attribute name: String, value: String) -> Bool {
        let name = name.lowercased()
        let local = name.split(separator: ":").last.map(String.init) ?? name
        // Namespace declarations are web addresses by definition, and are never fetched.
        if name == "xmlns" || name.hasPrefix("xmlns:") { return true }
        if local.hasPrefix("on") || local == "base" { return false }
        let value = value.lowercased().filter { !$0.isWhitespace }
        if local == "href" || local == "src" { return value.hasPrefix("#") }
        if value.contains("\\") || value.contains("://") || value.contains("@import") { return false }
        for scheme in ["javascript:", "data:", "file:", "http:", "https:", "ftp:"] where value.contains(scheme) {
            return false
        }
        // url(...) is how a fill or a marker names a gradient or an arrowhead: its own, only.
        var rest = value[...]
        while let found = rest.range(of: "url(") {
            let target = rest[found.upperBound...].drop { $0 == "\"" || $0 == "'" }
            guard target.hasPrefix("#") else { return false }
            rest = rest[found.upperBound...]
        }
        return !value.contains("image-set(") && !value.contains("expression(")
    }

    private final class Checker: NSObject, XMLParserDelegate {
        private(set) var isSafe = true
        private(set) var sawDrawing = false
        private var elements = 0
        private var depth = 0

        private func refuse(_ parser: XMLParser) {
            isSafe = false
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            elements += 1
            depth += 1
            let name = elementName.lowercased()
            if name == "svg" { sawDrawing = true }
            guard elements <= SVGSafety.maxElements, depth <= SVGSafety.maxDepth,
                  SVGSafety.allowedElements.contains(name),
                  attributes.allSatisfy({ SVGSafety.isSafe(attribute: $0.key, value: $0.value) }) else {
                return refuse(parser)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            refuse(parser)
        }

        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
            refuse(parser)
            return nil
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            isSafe = false
        }
    }
}

/// Drawings and formulas as pictures, made once: an answer is laid out again for every
/// word that arrives.
@MainActor
enum AnswerPictures {
    private static let drawings: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 50
        return cache
    }()
    private static let formulas: NSCache<NSString, MathPicture> = {
        let cache = NSCache<NSString, MathPicture>()
        cache.countLimit = 300
        return cache
    }()
    /// No drawing is shown bigger than this, whatever size it claims.
    static let maxDrawingSide: CGFloat = 4_000
    /// The typesetter reads nested braces by calling itself, so deep nesting is refused.
    static let maxFormulaDepth = 30

    /// Short enough and shallow enough to hand to the typesetter on the main thread.
    static func isTypesettable(_ latex: String) -> Bool {
        guard latex.count <= maxFormulaLength else { return false }
        var depth = 0
        for character in latex {
            if character == "{" {
                depth += 1
                if depth > maxFormulaDepth { return false }
            } else if character == "}" {
                depth = max(depth - 1, 0)
            }
        }
        return true
    }
    /// What couldn't be drawn, so it isn't tried again for every word that arrives.
    private static var failed: Set<String> = []
    private static let maxFailed = 500
    /// Longer than any formula; typesetting happens on the main thread.
    static let maxFormulaLength = 2_000

    private static func noteFailure(_ key: String) {
        if failed.count >= maxFailed { failed.removeAll() }
        failed.insert(key)
    }

    /// A formula typeset: the picture and how far it hangs below the line it sits on.
    final class MathPicture {
        let image: NSImage
        let descent: CGFloat

        init(image: NSImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    /// The drawing, or nil when it isn't safe or isn't an SVG the system can read.
    static func drawing(_ svg: String) -> NSImage? {
        if let cached = drawings.object(forKey: svg as NSString) { return cached }
        guard !failed.contains(svg) else { return nil }
        guard SVGSafety.isSafe(svg), let image = NSImage(data: Data(svg.utf8)), image.isValid,
              image.size.width > 0, image.size.height > 0,
              image.size.width <= maxDrawingSide, image.size.height <= maxDrawingSide else {
            noteFailure(svg)
            return nil
        }
        drawings.setObject(image, forKey: svg as NSString)
        return image
    }

    /// The formula typeset in `color`, or nil when it isn't LaTeX the typesetter knows
    /// (or its fonts aren't there): it's then shown as written.
    static func formula(_ latex: String, size: CGFloat, color: NSColor, display: Bool) -> MathPicture? {
        let name = "\(display)|\(size)|\(color.description)|\(latex)"
        let key = name as NSString
        if let cached = formulas.object(forKey: key) { return cached }
        guard !failed.contains(name), isTypesettable(latex), MathFonts.isAvailable else { return nil }
        var math = MathImage(latex: latex, fontSize: size, textColor: color,
                             labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, image.size.width > 0, image.size.height > 0 else {
            noteFailure(name)
            return nil
        }
        let picture = MathPicture(image: image, descent: layout?.descent ?? 0)
        formulas.setObject(picture, forKey: key)
        return picture
    }
}

/// The typesetter's fonts travel beside the build, not inside the app (a Swift package's
/// resources can't sit where a signed app allows), and the typesetter stops the app if
/// they're missing. So before every formula that isn't already drawn, the fonts are
/// checked for on disk; without them formulas are shown as written.
enum MathFonts {
    /// In the app's Info.plist: where `build.sh` left the fonts.
    static let infoKey = "LocalFlowMathFonts"
    static let bundleName = "SwiftMath_SwiftMath.bundle"
    /// The font formulas are set in, and its table of measurements.
    static let needed = ["mathFonts.bundle/latinmodern-math.otf", "mathFonts.bundle/latinmodern-math.plist"]

    /// Only to ask which bundle this code was loaded from.
    private final class Here {}

    static var isAvailable: Bool {
        // Beside the program itself, or beside whatever holds this code (a test bundle).
        let holders = [Bundle.main, Bundle(for: Here.self)] + Bundle.allBundles
        return isAvailable(info: Bundle.main.infoDictionary,
                           beside: [Bundle.main.bundleURL] + holders.map { $0.bundleURL.deletingLastPathComponent() })
    }

    /// The installed app says where they were built. Run straight from the build folder
    /// (tests, `swift run`) there's no such note, and they sit beside the program.
    static func isAvailable(info: [String: Any]?, beside folders: [URL],
                            exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let candidates = (info?[infoKey] as? String).map { [URL(fileURLWithPath: $0)] }
            ?? folders.map { $0.appendingPathComponent(bundleName) }
        return candidates.contains { bundle in
            needed.allSatisfy { exists(bundle.appendingPathComponent($0).path) }
        }
    }
}
