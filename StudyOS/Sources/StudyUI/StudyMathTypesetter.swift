import CoreGraphics
import CoreText
import Foundation
import UIKit

struct StudyVectorMathPicture: Sendable {
    let pdfData: Data
    let size: CGSize
    let usedFallback: Bool
}

private final class StudyVectorMathCacheBox: NSObject {
    let picture: StudyVectorMathPicture
    init(_ picture: StudyVectorMathPicture) {
        self.picture = picture
    }
}

/// Pure CoreText + CoreGraphics offline LaTeX-to-vector-PDF typesetter with zero external dependencies.
/// Supports fractions, roots, scripts, large operators, accents, `\left...\right`, matrices/cases,
/// upright text/functions, and 70+ STEM symbols, gracefully falling back to monospace PDF on parse error.
enum StudyMathTypesetter {
    private static let cache: NSCache<NSString, StudyVectorMathCacheBox> = {
        let c = NSCache<NSString, StudyVectorMathCacheBox>()
        c.countLimit = 128
        return c
    }()

    static func render(
        latex: String,
        fontSize: CGFloat = 17,
        isDark: Bool = false
    ) -> StudyVectorMathPicture {
        let clampedSize = max(10, min(42, fontSize.isFinite ? fontSize : 17))
        let cacheKey = "\(latex)|\(clampedSize)|\(isDark)" as NSString
        if let hit = cache.object(forKey: cacheKey) {
            return hit.picture
        }

        let stripped = stripOuterDelimiters(latex)
        let inkColor: CGColor = isDark
            ? CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0)
            : CGColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)

        let picture: StudyVectorMathPicture
        if stripped.isEmpty {
            picture = renderMonospaceFallback(latex, fontSize: clampedSize, inkColor: inkColor, usedFallback: false)
        } else {
            do {
                let parser = MathParser(source: stripped)
                let root = try parser.parseDocument()
                let ctx = LayoutContext(inkColor: inkColor)
                let box = ctx.layout(root, size: clampedSize, isDisplay: true)
                let data = renderVectorPDF(box: box, inkColor: inkColor)
                picture = StudyVectorMathPicture(pdfData: data, size: CGSize(width: ceil(box.width + 12), height: ceil(box.ascent + box.descent + 8)), usedFallback: false)
            } catch {
                picture = renderMonospaceFallback(stripped, fontSize: clampedSize * 0.92, inkColor: inkColor, usedFallback: true)
            }
        }

        cache.setObject(StudyVectorMathCacheBox(picture), forKey: cacheKey)
        return picture
    }

    // MARK: - Delimiter Stripping

    private static func stripOuterDelimiters(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("$$"), s.hasSuffix("$$"), s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if s.hasPrefix("\\["), s.hasSuffix("\\]"), s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if s.hasPrefix("\\("), s.hasSuffix("\\)"), s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if s.hasPrefix("$"), s.hasSuffix("$"), s.count >= 2 {
            let inner = String(s.dropFirst(1).dropLast(1))
            if !inner.contains("$") {
                s = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return s
    }

    // MARK: - AST

    private enum AccentKind {
        case vec
        case overline
        case bar
        case hat
        case tilde
    }

    private enum MatrixKind: String {
        case cases
        case pmatrix
        case bmatrix
        case vmatrix
        case aligned
        case matrix
    }

    private indirect enum MathNode {
        case empty
        case seq([MathNode])
        case glyph(text: String, italic: Bool, bold: Bool, upright: Bool)
        case space(CGFloat)
        case fraction(num: MathNode, den: MathNode)
        case sqrt(index: MathNode?, body: MathNode)
        case script(base: MathNode, sup: MathNode?, sub: MathNode?)
        case bigOp(symbol: String, isWord: Bool, lower: MathNode?, upper: MathNode?)
        case accent(kind: AccentKind, body: MathNode)
        case delimited(left: String, right: String, body: MathNode)
        case matrix(kind: MatrixKind, rows: [[MathNode]])
    }

    private struct MathParseError: Error {}

    // MARK: - Symbol Tables (70+ Greek & STEM symbols)

    private static let symbolMap: [String: String] = [
        // Lowercase Greek
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "omicron": "ο", "pi": "π", "varpi": "ϖ", "rho": "ρ",
        "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ",
        "psi": "ψ", "omega": "ω",
        // Uppercase Greek
        "Alpha": "Α", "Beta": "Β", "Gamma": "Γ", "Delta": "Δ",
        "Epsilon": "Ε", "Zeta": "Ζ", "Eta": "Η", "Theta": "Θ",
        "Iota": "Ι", "Kappa": "Κ", "Lambda": "Λ", "Mu": "Μ",
        "Nu": "Ν", "Xi": "Ξ", "Omicron": "Ο", "Pi": "Π",
        "Rho": "Ρ", "Sigma": "Σ", "Tau": "Τ", "Upsilon": "Υ",
        "Phi": "Φ", "Chi": "Χ", "Psi": "Ψ", "Omega": "Ω",
        // Binary operators & arithmetic
        "pm": "±", "mp": "∓", "times": "×", "div": "÷",
        "cdot": "·", "bullet": "•", "circ": "∘", "ast": "∗", "star": "⋆",
        "oplus": "⊕", "otimes": "⊗",
        // Relations
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥",
        "ne": "≠", "neq": "≠", "approx": "≈", "equiv": "≡",
        "cong": "≅", "sim": "∼", "simeq": "≃", "propto": "∝",
        "ll": "≪", "gg": "≫", "doteq": "≐",
        // Arrows
        "to": "→", "rightarrow": "→", "leftarrow": "←", "gets": "←",
        "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
        "Leftrightarrow": "⇔", "implies": "⇒", "iff": "⇔",
        "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
        "longrightarrow": "→", "Longrightarrow": "⇒",
        // Sets & logic
        "in": "∈", "notin": "∉", "ni": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "setminus": "∖",
        "emptyset": "∅", "varnothing": "∅",
        "forall": "∀", "exists": "∃", "nexists": "∄",
        "neg": "¬", "land": "∧", "lor": "∨",
        // Calculus, physics & geometry
        "infty": "∞", "partial": "∂", "nabla": "∇",
        "perp": "⊥", "parallel": "∥", "triangle": "△", "angle": "∠",
        "degree": "°", "prime": "′",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
        "therefore": "∴", "because": "∵",
        "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ",
        "iint": "∬", "iiint": "∭", "oint": "∮",
        // Escaped punctuation & delimiters
        "lbrace": "{", "rbrace": "}", "langle": "⟨", "rangle": "⟩",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "vert": "|", "Vert": "‖"
    ]

    private static let bigOpMap: [String: (String, Bool)] = [
        "sum": ("∑", false),
        "prod": ("∏", false),
        "coprod": ("∐", false),
        "int": ("∫", false),
        "oint": ("∮", false),
        "iint": ("∬", false),
        "bigcup": ("⋃", false),
        "bigcap": ("⋂", false),
        "lim": ("lim", true),
        "limsup": ("lim sup", true),
        "liminf": ("lim inf", true)
    ]

    private static let uprightFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "lg", "exp", "max", "min", "sup", "inf",
        "det", "dim", "arg", "deg", "gcd", "mod", "ker", "rank"
    ]

    private static let blackboardMap: [String: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼"
    ]

    // MARK: - Recursive Descent Parser

    private final class MathParser {
        private let chars: [Character]
        private var index: Int = 0

        init(source: String) {
            self.chars = Array(source)
        }

        private var isAtEnd: Bool { index >= chars.count }
        private var current: Character { chars[index] }

        func parseDocument() throws -> MathNode {
            let node = try parseSequence(stopAt: [], stopCommands: [])
            if !isAtEnd {
                throw MathParseError()
            }
            return node
        }

        private func skipWhitespace() {
            while !isAtEnd, current.isWhitespace {
                index += 1
            }
        }

        private func parseSequence(stopAt: Set<Character>, stopCommands: Set<String>) throws -> MathNode {
            var items: [MathNode] = []

            while !isAtEnd {
                skipWhitespace()
                guard !isAtEnd else { break }

                if stopAt.contains(current) {
                    break
                }

                if current == "\\" {
                    let saved = index
                    let cmd = peekCommandName()
                    if stopCommands.contains(cmd) {
                        index = saved
                        break
                    }
                    if cmd == "\\" {
                        // Row separator inside environments stops outer sequence if caller wants it.
                        if stopAt.contains("\n") {
                            break
                        }
                    }
                }

                let base = try parseAtom()
                let withScripts = try parseScriptsIfPresent(base: base)
                items.append(withScripts)
            }

            if items.isEmpty { return .empty }
            if items.count == 1 { return items[0] }
            return .seq(items)
        }

        private func parseScriptsIfPresent(base: MathNode) throws -> MathNode {
            var sup: MathNode?
            var sub: MathNode?

            while true {
                skipWhitespace()
                guard !isAtEnd else { break }
                if current == "^" {
                    index += 1
                    sup = try parseScriptArg()
                } else if current == "_" {
                    index += 1
                    sub = try parseScriptArg()
                } else {
                    break
                }
            }

            guard sup != nil || sub != nil else { return base }

            if case .bigOp(let symbol, let isWord, let oldLower, let oldUpper) = base {
                return .bigOp(symbol: symbol, isWord: isWord, lower: sub ?? oldLower, upper: sup ?? oldUpper)
            }
            return .script(base: base, sup: sup, sub: sub)
        }

        private func parseScriptArg() throws -> MathNode {
            skipWhitespace()
            guard !isAtEnd else { throw MathParseError() }
            if current == "{" {
                return try parseBracedGroup()
            }
            return try parseAtom()
        }

        private func parseBracedGroup() throws -> MathNode {
            skipWhitespace()
            guard !isAtEnd, current == "{" else { throw MathParseError() }
            index += 1
            let content = try parseSequence(stopAt: ["}"], stopCommands: [])
            guard !isAtEnd, current == "}" else { throw MathParseError() }
            index += 1
            return content
        }

        private func parseOptionalBracketGroup() throws -> MathNode? {
            skipWhitespace()
            guard !isAtEnd, current == "[" else { return nil }
            index += 1
            let content = try parseSequence(stopAt: ["]"], stopCommands: [])
            guard !isAtEnd, current == "]" else { throw MathParseError() }
            index += 1
            return content
        }

        private func parseAtom() throws -> MathNode {
            skipWhitespace()
            guard !isAtEnd else { throw MathParseError() }

            let ch = current
            if ch == "{" {
                return try parseBracedGroup()
            }
            if ch == "}" {
                throw MathParseError()
            }
            if ch == "\\" {
                return try parseCommand()
            }
            index += 1
            if ch == "-" {
                return .glyph(text: "−", italic: false, bold: false, upright: true)
            }
            if ch.isLetter && ch.isASCII {
                return .glyph(text: String(ch), italic: true, bold: false, upright: false)
            }
            return .glyph(text: String(ch), italic: false, bold: false, upright: true)
        }

        private func readCommandName() -> String {
            guard !isAtEnd, current == "\\" else { return "" }
            index += 1
            guard !isAtEnd else { return "" }
            if current.isLetter && current.isASCII {
                let start = index
                while !isAtEnd, chars[index].isLetter, chars[index].isASCII {
                    index += 1
                }
                return String(chars[start..<index])
            } else {
                let c = current
                index += 1
                return String(c)
            }
        }

        private func peekCommandName() -> String {
            let saved = index
            let cmd = readCommandName()
            index = saved
            return cmd
        }

        private func parseCommand() throws -> MathNode {
            let cmd = readCommandName()
            guard !cmd.isEmpty else { throw MathParseError() }

            switch cmd {
            case ",", ";", ":":
                return .space(0.22)
            case "!":
                return .space(-0.12)
            case " ":
                return .space(0.32)
            case "quad":
                return .space(0.85)
            case "qquad":
                return .space(1.5)
            case "{", "}", "%", "$", "&", "#", "_":
                return .glyph(text: cmd, italic: false, bold: false, upright: true)
            case "frac", "dfrac", "tfrac":
                let num = try parseScriptArg()
                let den = try parseScriptArg()
                return .fraction(num: num, den: den)
            case "sqrt":
                let opt = try parseOptionalBracketGroup()
                let body = try parseScriptArg()
                return .sqrt(index: opt, body: body)
            case "vec":
                return .accent(kind: .vec, body: try parseScriptArg())
            case "overline":
                return .accent(kind: .overline, body: try parseScriptArg())
            case "bar":
                return .accent(kind: .bar, body: try parseScriptArg())
            case "hat", "widehat":
                return .accent(kind: .hat, body: try parseScriptArg())
            case "tilde", "widetilde":
                return .accent(kind: .tilde, body: try parseScriptArg())
            case "text", "mathrm", "operatorname", "textrm":
                let raw = try readRawBracedText()
                return .glyph(text: raw, italic: false, bold: false, upright: true)
            case "mathbf", "boldsymbol", "bm":
                let raw = try readRawBracedText()
                return .glyph(text: raw, italic: false, bold: true, upright: true)
            case "mathit":
                let raw = try readRawBracedText()
                return .glyph(text: raw, italic: true, bold: false, upright: false)
            case "mathbb":
                let raw = try readRawBracedText()
                let mapped = raw.map { StudyMathTypesetter.blackboardMap[String($0)] ?? String($0) }.joined()
                return .glyph(text: mapped, italic: false, bold: false, upright: true)
            case "left":
                let leftDelim = try readDelimiter()
                let body = try parseSequence(stopAt: [], stopCommands: ["right"])
                guard peekCommandName() == "right" else { throw MathParseError() }
                _ = readCommandName()
                let rightDelim = try readDelimiter()
                return .delimited(left: leftDelim, right: rightDelim, body: body)
            case "right":
                throw MathParseError()
            case "begin":
                let envName = try readRawBracedText().trimmingCharacters(in: .whitespaces)
                guard let kind = MatrixKind(rawValue: envName) else {
                    throw MathParseError()
                }
                return try parseMatrixEnvironment(kind: kind, envName: envName)
            case "end":
                throw MathParseError()
            case "limits", "nolimits", "displaystyle", "textstyle":
                return .empty
            default:
                if let op = StudyMathTypesetter.bigOpMap[cmd] {
                    return .bigOp(symbol: op.0, isWord: op.1, lower: nil, upper: nil)
                }
                if StudyMathTypesetter.uprightFunctions.contains(cmd) {
                    return .glyph(text: cmd, italic: false, bold: false, upright: true)
                }
                if let sym = StudyMathTypesetter.symbolMap[cmd] {
                    return .glyph(text: sym, italic: false, bold: false, upright: true)
                }
                throw MathParseError()
            }
        }

        private func readRawBracedText() throws -> String {
            skipWhitespace()
            guard !isAtEnd, current == "{" else { throw MathParseError() }
            index += 1
            var depth = 1
            let start = index
            while !isAtEnd, depth > 0 {
                let c = chars[index]
                if c == "{" { depth += 1 }
                else if c == "}" { depth -= 1 }
                if depth > 0 { index += 1 }
            }
            guard depth == 0 else { throw MathParseError() }
            let raw = String(chars[start..<index])
            index += 1
            return raw
        }

        private func readDelimiter() throws -> String {
            skipWhitespace()
            guard !isAtEnd else { throw MathParseError() }
            if current == "\\" {
                let cmd = readCommandName()
                if cmd == "{" || cmd == "}" || cmd == "|" { return cmd }
                if let sym = StudyMathTypesetter.symbolMap[cmd] { return sym }
                throw MathParseError()
            }
            let c = current
            index += 1
            if c == "." { return "" }
            return String(c)
        }

        private func parseMatrixEnvironment(kind: MatrixKind, envName: String) throws -> MathNode {
            var rows: [[MathNode]] = []
            var currentRow: [MathNode] = []

            while true {
                let cell = try parseSequence(stopAt: ["&", "\n"], stopCommands: ["end"])
                currentRow.append(cell)
                skipWhitespace()

                if isAtEnd { throw MathParseError() }

                if current == "&" {
                    index += 1
                    continue
                }

                if current == "\\" {
                    let cmd = readCommandName()
                    if cmd == "\\" {
                        rows.append(currentRow)
                        currentRow = []
                        continue
                    }
                    if cmd == "end" {
                        let closing = try readRawBracedText().trimmingCharacters(in: .whitespaces)
                        guard closing == envName else { throw MathParseError() }
                        if !currentRow.isEmpty {
                            let allEmpty = currentRow.allSatisfy {
                                if case .empty = $0 { return true }
                                return false
                            }
                            if !allEmpty || rows.isEmpty {
                                rows.append(currentRow)
                            }
                        }
                        break
                    }
                    throw MathParseError()
                }
                throw MathParseError()
            }

            return .matrix(kind: kind, rows: rows)
        }
    }

    // MARK: - Layout Box & CoreGraphics / CoreText Renderer

    private final class LayoutBox {
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let drawOp: (CGContext, CGPoint) -> Void

        var height: CGFloat { ascent + descent }

        init(
            width: CGFloat,
            ascent: CGFloat,
            descent: CGFloat,
            drawOp: @escaping (CGContext, CGPoint) -> Void
        ) {
            self.width = max(0, width)
            self.ascent = max(0, ascent)
            self.descent = max(0, descent)
            self.drawOp = drawOp
        }

        static let empty = LayoutBox(width: 0, ascent: 0, descent: 0) { _, _ in }
    }

    private struct LayoutContext {
        let inkColor: CGColor

        func font(size: CGFloat, italic: Bool, bold: Bool, upright: Bool) -> CTFont {
            let safeSize = max(6, size)
            if bold {
                let desc = UIFont.systemFont(ofSize: safeSize, weight: .semibold).fontDescriptor
                let serif = desc.withDesign(.serif) ?? desc
                return CTFontCreateWithFontDescriptor(serif, safeSize, nil)
            }
            if italic && !upright {
                if let uiFont = UIFont(name: "Georgia-Italic", size: safeSize)
                    ?? UIFont(name: "TimesNewRomanPS-ItalicMT", size: safeSize) {
                    return CTFontCreateWithFontDescriptor(uiFont.fontDescriptor, safeSize, nil)
                }
                let fallback = UIFont.italicSystemFont(ofSize: safeSize)
                return CTFontCreateWithFontDescriptor(fallback.fontDescriptor, safeSize, nil)
            }
            if let uiFont = UIFont(name: "Georgia", size: safeSize)
                ?? UIFont(name: "TimesNewRomanPSMT", size: safeSize) {
                return CTFontCreateWithFontDescriptor(uiFont.fontDescriptor, safeSize, nil)
            }
            let desc = UIFont.systemFont(ofSize: safeSize, weight: .regular).fontDescriptor
            let serif = desc.withDesign(.serif) ?? desc
            return CTFontCreateWithFontDescriptor(serif, safeSize, nil)
        }

        func makeTextBox(_ text: String, size: CGFloat, italic: Bool, bold: Bool, upright: Bool) -> LayoutBox {
            let ctFont = font(size: size, italic: italic, bold: bold, upright: upright)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): inkColor
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let italicPad: CGFloat = italic ? max(1.0, size * 0.08) : 0
            return LayoutBox(width: width + italicPad, ascent: ascent, descent: descent) { ctx, origin in
                ctx.textPosition = origin
                CTLineDraw(line, ctx)
            }
        }

        func layout(_ node: MathNode, size: CGFloat, isDisplay: Bool) -> LayoutBox {
            let axis = size * 0.28

            switch node {
            case .empty:
                return .empty

            case .space(let em):
                return LayoutBox(width: max(0, em * size), ascent: 0, descent: 0) { _, _ in }

            case .glyph(let text, let italic, let bold, let upright):
                return makeTextBox(text, size: size, italic: italic, bold: bold, upright: upright)

            case .seq(let children):
                let boxes = children.map { layout($0, size: size, isDisplay: isDisplay) }
                let totalW = boxes.reduce(0) { $0 + $1.width }
                let maxAsc = boxes.map(\.ascent).max() ?? size * 0.7
                let maxDesc = boxes.map(\.descent).max() ?? size * 0.2
                return LayoutBox(width: totalW, ascent: maxAsc, descent: maxDesc) { ctx, origin in
                    var x = origin.x
                    for b in boxes {
                        b.drawOp(ctx, CGPoint(x: x, y: origin.y))
                        x += b.width
                    }
                }

            case .fraction(let num, let den):
                let subSize = max(size * (isDisplay ? 0.86 : 0.74), 8)
                let numBox = layout(num, size: subSize, isDisplay: false)
                let denBox = layout(den, size: subSize, isDisplay: false)
                let ruleThickness = max(0.75, size * 0.055)
                let hPad = max(2.5, size * 0.16)
                let vGap = max(2.0, size * 0.14)
                let width = max(numBox.width, denBox.width) + hPad * 2
                let ascent = axis + ruleThickness * 0.5 + vGap + numBox.height
                let descent = max(0, vGap + denBox.height + ruleThickness * 0.5 - axis)
                let color = inkColor
                return LayoutBox(width: width, ascent: ascent, descent: descent) { ctx, origin in
                    let barY = origin.y + axis
                    ctx.saveGState()
                    ctx.setStrokeColor(color)
                    ctx.setLineWidth(ruleThickness)
                    ctx.move(to: CGPoint(x: origin.x + 1, y: barY))
                    ctx.addLine(to: CGPoint(x: origin.x + width - 1, y: barY))
                    ctx.strokePath()
                    ctx.restoreGState()

                    let numX = origin.x + (width - numBox.width) * 0.5
                    let numY = barY + ruleThickness * 0.5 + vGap + numBox.descent
                    numBox.drawOp(ctx, CGPoint(x: numX, y: numY))

                    let denX = origin.x + (width - denBox.width) * 0.5
                    let denY = barY - ruleThickness * 0.5 - vGap - denBox.ascent
                    denBox.drawOp(ctx, CGPoint(x: denX, y: denY))
                }

            case .sqrt(let indexNode, let body):
                let bodyBox = layout(body, size: size, isDisplay: isDisplay)
                let idxBox = indexNode.map { layout($0, size: max(size * 0.56, 7), isDisplay: false) }
                let ruleW = max(0.8, size * 0.055)
                let topGap = max(2.0, size * 0.14)
                let radicalLead = max(8.0, size * 0.55)
                let idxLead = idxBox.map { max(0, $0.width - radicalLead * 0.35) } ?? 0
                let tailPad = max(2.0, size * 0.12)
                let topYOffset = bodyBox.ascent + topGap
                let bottomYOffset = bodyBox.descent + 1.0
                let width = idxLead + radicalLead + bodyBox.width + tailPad
                let color = inkColor
                return LayoutBox(width: width, ascent: topYOffset + ruleW + 1, descent: bottomYOffset) { ctx, origin in
                    let xStart = origin.x + idxLead
                    let yTop = origin.y + topYOffset
                    let yBottom = origin.y - bottomYOffset
                    let yMid = origin.y + bodyBox.ascent * 0.25

                    ctx.saveGState()
                    ctx.setStrokeColor(color)
                    ctx.setLineWidth(ruleW)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.move(to: CGPoint(x: xStart + 1.0, y: yMid))
                    ctx.addLine(to: CGPoint(x: xStart + radicalLead * 0.32, y: yMid + 1.5))
                    ctx.addLine(to: CGPoint(x: xStart + radicalLead * 0.62, y: yBottom))
                    ctx.addLine(to: CGPoint(x: xStart + radicalLead - 1.0, y: yTop))
                    ctx.addLine(to: CGPoint(x: origin.x + width - 1.0, y: yTop))
                    ctx.strokePath()
                    ctx.restoreGState()

                    if let idxBox {
                        let ix = origin.x + max(0, (idxLead + radicalLead * 0.45) - idxBox.width)
                        let iy = yMid + max(2.5, size * 0.18)
                        idxBox.drawOp(ctx, CGPoint(x: ix, y: iy))
                    }

                    bodyBox.drawOp(ctx, CGPoint(x: xStart + radicalLead, y: origin.y))
                }

            case .script(let base, let sup, let sub):
                let baseBox = layout(base, size: size, isDisplay: isDisplay)
                let scriptSize = max(size * 0.68, 7.5)
                let supBox = sup.map { layout($0, size: scriptSize, isDisplay: false) }
                let subBox = sub.map { layout($0, size: scriptSize, isDisplay: false) }
                let gap = max(1.0, size * 0.05)
                let scriptW = max(supBox?.width ?? 0, subBox?.width ?? 0)
                let supShift = max(baseBox.ascent * 0.56, axis + 1.5)
                let subShift = max(baseBox.descent * 0.5 + scriptSize * 0.22, size * 0.22)
                let ascent = max(baseBox.ascent, supBox.map { supShift + $0.ascent } ?? 0)
                let descent = max(baseBox.descent, subBox.map { subShift + $0.descent } ?? 0)
                let width = baseBox.width + gap + scriptW
                return LayoutBox(width: width, ascent: ascent, descent: descent) { ctx, origin in
                    baseBox.drawOp(ctx, origin)
                    let sx = origin.x + baseBox.width + gap
                    if let supBox {
                        supBox.drawOp(ctx, CGPoint(x: sx, y: origin.y + supShift))
                    }
                    if let subBox {
                        subBox.drawOp(ctx, CGPoint(x: sx, y: origin.y - subShift))
                    }
                }

            case .bigOp(let symbol, let isWord, let lower, let upper):
                let opSize = isWord ? size : size * 1.48
                let opBox = makeTextBox(symbol, size: opSize, italic: false, bold: false, upright: true)
                let limitSize = max(size * 0.66, 7.5)
                let upperBox = upper.map { layout($0, size: limitSize, isDisplay: false) }
                let lowerBox = lower.map { layout($0, size: limitSize, isDisplay: false) }
                let vGap = max(1.5, size * 0.1)
                let width = max(opBox.width, upperBox?.width ?? 0, lowerBox?.width ?? 0) + max(2.0, size * 0.16)
                let opVertCenterOffset = (opBox.ascent - opBox.descent) * 0.5 - axis
                let opAsc = opBox.ascent - opVertCenterOffset
                let opDesc = opBox.descent + opVertCenterOffset
                let ascent = opAsc + (upperBox.map { vGap + $0.height } ?? 0)
                let descent = opDesc + (lowerBox.map { vGap + $0.height } ?? 0)
                return LayoutBox(width: width, ascent: ascent, descent: descent) { ctx, origin in
                    let ox = origin.x + (width - opBox.width) * 0.5
                    let oy = origin.y - opVertCenterOffset
                    opBox.drawOp(ctx, CGPoint(x: ox, y: oy))
                    if let upperBox {
                        let ux = origin.x + (width - upperBox.width) * 0.5
                        let uy = origin.y + opAsc + vGap + upperBox.descent
                        upperBox.drawOp(ctx, CGPoint(x: ux, y: uy))
                    }
                    if let lowerBox {
                        let lx = origin.x + (width - lowerBox.width) * 0.5
                        let ly = origin.y - opDesc - vGap - lowerBox.ascent
                        lowerBox.drawOp(ctx, CGPoint(x: lx, y: ly))
                    }
                }

            case .accent(let kind, let body):
                let bodyBox = layout(body, size: size, isDisplay: isDisplay)
                let extraH = max(4.0, size * 0.28)
                let strokeW = max(0.75, size * 0.055)
                let color = inkColor
                return LayoutBox(width: bodyBox.width, ascent: bodyBox.ascent + extraH, descent: bodyBox.descent) { ctx, origin in
                    bodyBox.drawOp(ctx, origin)
                    let yBase = origin.y + bodyBox.ascent + max(1.6, size * 0.09)
                    let x0 = origin.x
                    let x1 = origin.x + max(6, bodyBox.width)
                    let xm = (x0 + x1) * 0.5

                    ctx.saveGState()
                    ctx.setStrokeColor(color)
                    ctx.setLineWidth(strokeW)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)

                    switch kind {
                    case .overline, .bar:
                        ctx.move(to: CGPoint(x: x0, y: yBase))
                        ctx.addLine(to: CGPoint(x: x1, y: yBase))
                    case .vec:
                        ctx.move(to: CGPoint(x: x0, y: yBase + 1.0))
                        ctx.addLine(to: CGPoint(x: x1, y: yBase + 1.0))
                        ctx.move(to: CGPoint(x: x1 - 2.6, y: yBase + 2.8))
                        ctx.addLine(to: CGPoint(x: x1, y: yBase + 1.0))
                        ctx.addLine(to: CGPoint(x: x1 - 2.6, y: yBase - 0.8))
                    case .hat:
                        let hw = min(bodyBox.width * 0.45, size * 0.34)
                        ctx.move(to: CGPoint(x: xm - hw, y: yBase))
                        ctx.addLine(to: CGPoint(x: xm, y: yBase + 3.0))
                        ctx.addLine(to: CGPoint(x: xm + hw, y: yBase))
                    case .tilde:
                        let hw = min(bodyBox.width * 0.45, size * 0.34)
                        ctx.move(to: CGPoint(x: xm - hw, y: yBase + 0.5))
                        ctx.addCurve(
                            to: CGPoint(x: xm + hw, y: yBase + 0.5),
                            control1: CGPoint(x: xm - hw * 0.35, y: yBase + 3.4),
                            control2: CGPoint(x: xm + hw * 0.35, y: yBase - 2.0)
                        )
                    }

                    ctx.strokePath()
                    ctx.restoreGState()
                }

            case .delimited(let left, let right, let body):
                let bodyBox = layout(body, size: size, isDisplay: isDisplay)
                let pad = max(2.0, size * 0.14)
                let delimW: (String) -> CGFloat = { d in
                    if d.isEmpty { return 0 }
                    return max(5.0, size * 0.34)
                }
                let lw = delimW(left)
                let rw = delimW(right)
                let totalW = lw + (lw > 0 ? pad : 0) + bodyBox.width + (rw > 0 ? pad : 0) + rw
                let ascent = max(bodyBox.ascent, size * 0.78) + 1.5
                let descent = max(bodyBox.descent, size * 0.25) + 1.5
                let color = inkColor
                return LayoutBox(width: totalW, ascent: ascent, descent: descent) { ctx, origin in
                    let yTop = origin.y + ascent
                    let yBottom = origin.y - descent
                    if !left.isEmpty {
                        Self.drawDelimiter(left, in: ctx, x: origin.x, width: lw, yBottom: yBottom, yTop: yTop, color: color, strokeWidth: max(0.9, size * 0.06))
                    }
                    let bodyX = origin.x + lw + (lw > 0 ? pad : 0)
                    bodyBox.drawOp(ctx, CGPoint(x: bodyX, y: origin.y))
                    if !right.isEmpty {
                        let rx = bodyX + bodyBox.width + pad
                        Self.drawDelimiter(right, in: ctx, x: rx, width: rw, yBottom: yBottom, yTop: yTop, color: color, strokeWidth: max(0.9, size * 0.06))
                    }
                }

            case .matrix(let kind, let rows):
                let cellSize = max(size * 0.9, 8.5)
                let grid = rows.map { $0.map { layout($0, size: cellSize, isDisplay: false) } }
                let colCount = grid.map(\.count).max() ?? 0
                guard colCount > 0, !grid.isEmpty else { return .empty }

                var colWidths = Array(repeating: CGFloat(0), count: colCount)
                var rowAsc = Array(repeating: CGFloat(0), count: grid.count)
                var rowDesc = Array(repeating: CGFloat(0), count: grid.count)

                for r in 0..<grid.count {
                    for c in 0..<grid[r].count {
                        colWidths[c] = max(colWidths[c], grid[r][c].width)
                        rowAsc[r] = max(rowAsc[r], grid[r][c].ascent)
                        rowDesc[r] = max(rowDesc[r], grid[r][c].descent)
                    }
                    rowAsc[r] = max(rowAsc[r], cellSize * 0.65)
                    rowDesc[r] = max(rowDesc[r], cellSize * 0.25)
                }

                let colGap = max(8.0, size * 0.65)
                let rowGap = max(5.0, size * 0.34)
                let contentW = colWidths.reduce(0, +) + CGFloat(max(0, colCount - 1)) * colGap
                let totalH = zip(rowAsc, rowDesc).reduce(0) { $0 + $1.0 + $1.1 } + CGFloat(max(0, grid.count - 1)) * rowGap

                let leftDelim: String
                let rightDelim: String
                switch kind {
                case .cases: leftDelim = "{"; rightDelim = ""
                case .pmatrix: leftDelim = "("; rightDelim = ")"
                case .bmatrix: leftDelim = "["; rightDelim = "]"
                case .vmatrix: leftDelim = "|"; rightDelim = "|"
                case .aligned, .matrix: leftDelim = ""; rightDelim = ""
                }

                let lw: CGFloat = leftDelim.isEmpty ? 0 : max(7.0, size * 0.45)
                let rw: CGFloat = rightDelim.isEmpty ? 0 : max(7.0, size * 0.45)
                let dPad: CGFloat = max(3.0, size * 0.18)
                let totalW = lw + (lw > 0 ? dPad : 0) + contentW + (rw > 0 ? dPad : 0) + rw
                let ascent = totalH * 0.5 + axis
                let descent = totalH * 0.5 - axis
                let color = inkColor
                let alignLeft = (kind == .cases || kind == .aligned)

                return LayoutBox(width: totalW, ascent: ascent, descent: max(0, descent)) { ctx, origin in
                    let yTop = origin.y + ascent
                    let yBottom = origin.y - max(0, descent)
                    if !leftDelim.isEmpty {
                        Self.drawDelimiter(leftDelim, in: ctx, x: origin.x, width: lw, yBottom: yBottom, yTop: yTop, color: color, strokeWidth: max(0.95, size * 0.06))
                    }
                    var cursorY = yTop
                    let startX = origin.x + lw + (lw > 0 ? dPad : 0)
                    for r in 0..<grid.count {
                        let baselineY = cursorY - rowAsc[r]
                        var cursorX = startX
                        for c in 0..<colCount {
                            if c < grid[r].count {
                                let cell = grid[r][c]
                                let cx = alignLeft ? cursorX : (cursorX + (colWidths[c] - cell.width) * 0.5)
                                cell.drawOp(ctx, CGPoint(x: cx, y: baselineY))
                            }
                            cursorX += colWidths[c] + colGap
                        }
                        cursorY -= rowAsc[r] + rowDesc[r] + rowGap
                    }
                    if !rightDelim.isEmpty {
                        let rx = startX + contentW + dPad
                        Self.drawDelimiter(rightDelim, in: ctx, x: rx, width: rw, yBottom: yBottom, yTop: yTop, color: color, strokeWidth: max(0.95, size * 0.06))
                    }
                }
            }
        }

        private static func drawDelimiter(
            _ delim: String,
            in ctx: CGContext,
            x: CGFloat,
            width: CGFloat,
            yBottom: CGFloat,
            yTop: CGFloat,
            color: CGColor,
            strokeWidth: CGFloat
        ) {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(strokeWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let midY = (yBottom + yTop) * 0.5
            let midX = x + width * 0.5

            switch delim {
            case "(":
                ctx.move(to: CGPoint(x: x + width * 0.8, y: yTop))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.8, y: yBottom), control: CGPoint(x: x + width * 0.05, y: midY))
                ctx.strokePath()
            case ")":
                ctx.move(to: CGPoint(x: x + width * 0.2, y: yTop))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.2, y: yBottom), control: CGPoint(x: x + width * 0.95, y: midY))
                ctx.strokePath()
            case "[":
                ctx.move(to: CGPoint(x: x + width * 0.82, y: yTop))
                ctx.addLine(to: CGPoint(x: x + width * 0.25, y: yTop))
                ctx.addLine(to: CGPoint(x: x + width * 0.25, y: yBottom))
                ctx.addLine(to: CGPoint(x: x + width * 0.82, y: yBottom))
                ctx.strokePath()
            case "]":
                ctx.move(to: CGPoint(x: x + width * 0.18, y: yTop))
                ctx.addLine(to: CGPoint(x: x + width * 0.75, y: yTop))
                ctx.addLine(to: CGPoint(x: x + width * 0.75, y: yBottom))
                ctx.addLine(to: CGPoint(x: x + width * 0.18, y: yBottom))
                ctx.strokePath()
            case "{":
                ctx.move(to: CGPoint(x: x + width * 0.88, y: yTop))
                ctx.addQuadCurve(to: CGPoint(x: midX, y: yTop - min(6, (yTop - yBottom) * 0.22)), control: CGPoint(x: midX, y: yTop))
                ctx.addLine(to: CGPoint(x: midX, y: midY + 3))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.12, y: midY), control: CGPoint(x: midX, y: midY))
                ctx.addQuadCurve(to: CGPoint(x: midX, y: midY - 3), control: CGPoint(x: midX, y: midY))
                ctx.addLine(to: CGPoint(x: midX, y: yBottom + min(6, (yTop - yBottom) * 0.22)))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.88, y: yBottom), control: CGPoint(x: midX, y: yBottom))
                ctx.strokePath()
            case "}":
                ctx.move(to: CGPoint(x: x + width * 0.12, y: yTop))
                ctx.addQuadCurve(to: CGPoint(x: midX, y: yTop - min(6, (yTop - yBottom) * 0.22)), control: CGPoint(x: midX, y: yTop))
                ctx.addLine(to: CGPoint(x: midX, y: midY + 3))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.88, y: midY), control: CGPoint(x: midX, y: midY))
                ctx.addQuadCurve(to: CGPoint(x: midX, y: midY - 3), control: CGPoint(x: midX, y: midY))
                ctx.addLine(to: CGPoint(x: midX, y: yBottom + min(6, (yTop - yBottom) * 0.22)))
                ctx.addQuadCurve(to: CGPoint(x: x + width * 0.12, y: yBottom), control: CGPoint(x: midX, y: yBottom))
                ctx.strokePath()
            case "|":
                ctx.move(to: CGPoint(x: midX, y: yTop))
                ctx.addLine(to: CGPoint(x: midX, y: yBottom))
                ctx.strokePath()
            case "‖":
                ctx.move(to: CGPoint(x: midX - 1.8, y: yTop))
                ctx.addLine(to: CGPoint(x: midX - 1.8, y: yBottom))
                ctx.move(to: CGPoint(x: midX + 1.8, y: yTop))
                ctx.addLine(to: CGPoint(x: midX + 1.8, y: yBottom))
                ctx.strokePath()
            default:
                let ctFont = CTFontCreateWithName("Georgia" as CFString, max(12, yTop - yBottom), nil)
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
                ]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: delim, attributes: attrs))
                ctx.textPosition = CGPoint(x: x, y: yBottom)
                CTLineDraw(line, ctx)
            }
        }
    }

    // MARK: - PDF Generation

    private static func renderVectorPDF(box: LayoutBox, inkColor: CGColor) -> Data {
        let padX: CGFloat = 6
        let padY: CGFloat = 4
        let pageW = max(8, ceil(box.width + padX * 2))
        let pageH = max(12, ceil(box.ascent + box.descent + padY * 2))
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        ctx.beginPDFPage(nil)
        ctx.textMatrix = .identity
        let origin = CGPoint(x: padX, y: padY + box.descent)
        box.drawOp(ctx, origin)
        ctx.endPDFPage()
        ctx.closePDF()

        return pdfData as Data
    }

    private static func renderMonospaceFallback(
        _ raw: String,
        fontSize: CGFloat,
        inkColor: CGColor,
        usedFallback: Bool
    ) -> StudyVectorMathPicture {
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(10, fontSize), weight: .medium)
        let ctFont = CTFontCreateWithFontDescriptor(monoFont.fontDescriptor, monoFont.pointSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): inkColor
        ]
        let attrStr = NSAttributedString(string: raw, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let box = LayoutBox(width: width, ascent: max(ascent, fontSize * 0.75), descent: max(descent, fontSize * 0.25)) { ctx, origin in
            ctx.textPosition = origin
            CTLineDraw(line, ctx)
        }
        let data = renderVectorPDF(box: box, inkColor: inkColor)
        return StudyVectorMathPicture(
            pdfData: data,
            size: CGSize(width: max(8, ceil(box.width + 12)), height: max(12, ceil(box.ascent + box.descent + 8))),
            usedFallback: usedFallback
        )
    }
}
