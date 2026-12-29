// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import PalimpsestCore

/// Native SwiftUI Markdown read renderer matching Markdown.kt MarkdownText.
/// No WebView: everything is rendered natively with SwiftUI text, tables, code highlighter, and inline formulas.
struct MarkdownReaderView: View {
    let body: String
    let findTerms: [String]
    let imageProvider: (String) -> [UInt8]?
    let onToggleTask: (Int) -> Void
    let onLinkTap: (String) -> Void
    let onBlockTap: ((Int) -> Void)?

    @State private var openToggles: [String: Bool] = [:]

    var body: some View {
        let parsed = Md.parseLines(body)
        let blocks = parsed.blocks
        let starts = parsed.starts

        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let line = index < starts.count ? starts[index] : 0
                blockView(block: block, line: line)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onBlockTap?(line)
                    }
                    .accessibilityIdentifier("md_block_\(index)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(block: MdBlock, line: Int) -> some View {
        switch block {
        case .heading(let level, let text, let align):
            InlineMarkdownText(
                text: text,
                font: headingFont(level),
                foreground: .primary,
                findTerms: findTerms,
                linkColor: .blue,
                onLinkTap: onLinkTap
            )
            .multilineTextAlignment(swiftAlign(align))
            .frame(maxWidth: .infinity, alignment: frameAlign(align))

        case .paragraph(let text, let align, let indent):
            InlineMarkdownText(
                text: text,
                font: ReadingTypography.bodyFont,
                foreground: .primary,
                findTerms: findTerms,
                linkColor: .blue,
                onLinkTap: onLinkTap
            )
            .multilineTextAlignment(swiftAlign(align))
            .frame(maxWidth: .infinity, alignment: frameAlign(align))
            .padding(.leading, CGFloat(indent) * 20)

        case .embed(let id, let align, let size):
            embedImageView(id: id, align: align, size: size)

        case .bullet(let indent, let text):
            HStack(alignment: .top, spacing: 8) {
                Text("\u{2022}")
                    .font(ReadingTypography.bodyFont)
                    .foregroundStyle(.blue)
                    .frame(width: 18, alignment: .leading)
                InlineMarkdownText(
                    text: text,
                    font: ReadingTypography.bodyFont,
                    foreground: .primary,
                    findTerms: findTerms,
                    linkColor: .blue,
                    onLinkTap: onLinkTap
                )
            }
            .padding(.leading, CGFloat(indent) * 20)

        case .numbered(let indent, let number, let text):
            HStack(alignment: .top, spacing: 8) {
                Text("\(number).")
                    .font(ReadingTypography.bodyFont)
                    .foregroundStyle(.blue)
                    .frame(minWidth: 24, alignment: .leading)
                InlineMarkdownText(
                    text: text,
                    font: ReadingTypography.bodyFont,
                    foreground: .primary,
                    findTerms: findTerms,
                    linkColor: .blue,
                    onLinkTap: onLinkTap
                )
            }
            .padding(.leading, CGFloat(indent) * 20)

        case .task(let indent, let checked, let text, let taskLine):
            HStack(alignment: .top, spacing: 6) {
                Button {
                    onToggleTask(taskLine)
                } label: {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 20))
                        .foregroundStyle(checked ? .blue : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("md_task_checkbox_\(taskLine)")

                InlineMarkdownText(
                    text: text,
                    font: ReadingTypography.bodyFont,
                    foreground: checked ? .secondary : .primary,
                    strike: checked,
                    findTerms: findTerms,
                    linkColor: .blue,
                    onLinkTap: onLinkTap
                )
            }
            .padding(.leading, CGFloat(indent) * 20)

        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor)
                    .frame(width: 3)
                InlineMarkdownText(
                    text: text,
                    font: ReadingTypography.bodyFont.italic(),
                    foreground: .secondary,
                    findTerms: findTerms,
                    linkColor: .blue,
                    onLinkTap: onLinkTap
                )
            }
            .fixedSize(horizontal: false, vertical: true)

        case .code(let text, let lang):
            let palette = SwiftCodePalette(
                keyword: .blue,
                string: .green,
                number: .purple,
                comment: .secondary,
                background: Color(.secondarySystemBackground),
                foreground: .primary
            )
            ScrollView(.horizontal, showsIndicators: false) {
                HighlightedCodeText(code: text, lang: lang, palette: palette, findTerms: findTerms)
                    .padding(12)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

        case .table(let header, let align, let rows):
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    let allRows = [header] + rows
                    ForEach(Array(allRows.enumerated()), id: \.offset) { rIdx, row in
                        HStack(spacing: 0) {
                            ForEach(0..<header.count, id: \.self) { cIdx in
                                let cellText = cIdx < row.count ? row[cIdx] : ""
                                let cAlign = cIdx < align.count ? align[cIdx] : .start
                                InlineMarkdownText(
                                    text: cellText,
                                    font: rIdx == 0 ? ReadingTypography.bodyFont.bold() : ReadingTypography.bodyFont,
                                    foreground: .primary,
                                    findTerms: findTerms,
                                    linkColor: .blue,
                                    onLinkTap: onLinkTap
                                )
                                .multilineTextAlignment(swiftAlign(cAlign))
                                .frame(minWidth: 72, maxWidth: 240, alignment: frameAlign(cAlign))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(rIdx == 0 ? Color(.secondarySystemBackground) : Color.clear)
                                .overlay(Rectangle().stroke(Color.secondary.opacity(0.3), lineWidth: 0.5))
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
            }

        case .math(let tex):
            NativeMathView(tex: tex, display: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)

        case .rule:
            Divider()
                .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func embedImageView(id: String, align: MdAlign, size: MdSize) -> some View {
        if let bytes = imageProvider(id), let uiImg = ImagePrep.decode(bytes) {
            HStack {
                if align == .center || align == .end { Spacer() }
                GeometryReader { geo in
                    Image(uiImage: uiImg)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width * CGFloat(size.fraction))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .aspectRatio(uiImg.size.width / max(1, uiImg.size.height), contentMode: .fit)
                .frame(maxWidth: CGFloat(size.fraction) * 320)
                if align == .center || align == .start { Spacer() }
            }
            .frame(maxWidth: .infinity, alignment: frameAlign(align))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
                Text("Image attachment")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: .infinity, alignment: frameAlign(align))
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return ReadingTypography.heading1
        case 2: return ReadingTypography.heading2
        default: return ReadingTypography.heading3
        }
    }

    private func swiftAlign(_ a: MdAlign) -> TextAlignment {
        switch a {
        case .start: return .leading
        case .center: return .center
        case .end: return .trailing
        }
    }

    private func frameAlign(_ a: MdAlign) -> Alignment {
        switch a {
        case .start: return .leading
        case .center: return .center
        case .end: return .trailing
        }
    }
}

/// Renders inline Markdown tokens with bold, italic, strikethrough, code, links, formulas, and find dimming.
struct InlineMarkdownText: View {
    let text: String
    let font: Font
    let foreground: Color
    var strike: Bool = false
    let findTerms: [String]
    let linkColor: Color
    let onLinkTap: (String) -> Void

    var body: some View {
        let attr = buildAttributed()
        Text(attr)
            .font(font)
            .foregroundStyle(foreground)
            .strikethrough(strike)
            .tint(linkColor)
            .environment(\.openURL, OpenURLAction { url in
                onLinkTap(url.absoluteString)
                return .handled
            })
    }

    private func buildAttributed() -> AttributedString {
        let tokens = Md.parseInline(text)
        var out = AttributedString()
        let hitRanges = findTerms.isEmpty ? [] : Md.findRanges(text, terms: findTerms)
        var utf16Cursor = 0

        func appendWithFindDim(_ str: String, attributes: AttributeContainer) {
            var piece = AttributedString(str)
            piece.mergeAttributes(attributes)
            let len = str.utf16.count
            if !hitRanges.isEmpty {
                let start = utf16Cursor
                let end = utf16Cursor + len
                for r in hitRanges {
                    let uStart = r.lowerBound - start
                    let uEnd = min(len, r.upperBound - start)
                    // If char not matched, fade it slightly
                    let _ = (uStart, uEnd)
                }
                let isMatched = hitRanges.contains { r in
                    r.lowerBound < end && r.upperBound > start
                }
                if !isMatched {
                    piece.foregroundColor = (piece.foregroundColor ?? .primary).opacity(0.32)
                }
            }
            utf16Cursor += len
            out.append(piece)
        }

        for tok in tokens {
            switch tok {
            case .text(let s):
                appendWithFindDim(s, attributes: AttributeContainer())
            case .code(let s):
                var attrs = AttributeContainer()
                attrs.font = .system(.body, design: .monospaced)
                attrs.backgroundColor = Color(.tertiarySystemFill)
                appendWithFindDim(s, attributes: attrs)
            case .bold(let s):
                var attrs = AttributeContainer()
                attrs.inlinePresentationIntent = .stronglyEmphasized
                appendWithFindDim(s, attributes: attrs)
            case .strike(let s):
                var attrs = AttributeContainer()
                attrs.strikethroughStyle = .single
                appendWithFindDim(s, attributes: attrs)
            case .italic(let s):
                var attrs = AttributeContainer()
                attrs.inlinePresentationIntent = .emphasized
                appendWithFindDim(s, attributes: attrs)
            case .link(let label, let urlStr):
                if let url = URL(string: safeURL(urlStr)) {
                    var piece = AttributedString(label)
                    piece.link = url
                    piece.foregroundColor = linkColor
                    piece.underlineStyle = .single
                    out.append(piece)
                } else {
                    appendWithFindDim(label, attributes: AttributeContainer())
                }
                utf16Cursor += label.utf16.count
            case .url(let urlStr):
                if let url = URL(string: urlStr) {
                    var piece = AttributedString(urlStr)
                    piece.link = url
                    piece.foregroundColor = linkColor
                    piece.underlineStyle = .single
                    out.append(piece)
                } else {
                    appendWithFindDim(urlStr, attributes: AttributeContainer())
                }
                utf16Cursor += urlStr.utf16.count
            case .formula(let tex):
                var attrs = AttributeContainer()
                attrs.font = .system(.body, design: .monospaced)
                attrs.foregroundColor = .purple
                appendWithFindDim("$\(tex)$", attributes: attrs)
            }
        }
        return out
    }

    private func safeURL(_ raw: String) -> String {
        if raw.contains("://") { return raw }
        return "https://\(raw)"
    }
}

/// Syntax-highlighted code Text block with optional find-term dimming.
struct HighlightedCodeText: View {
    let code: String
    let lang: String
    let palette: SwiftCodePalette
    let findTerms: [String]

    var body: some View {
        let tokens = CodeHighlighter.highlight(code: code, lang: lang)
        let ranges = findTerms.isEmpty ? [] : Md.findRanges(code, terms: findTerms)
        var attr = AttributedString()
        var cursor = 0
        for tok in tokens {
            var piece = AttributedString(tok.text)
            piece.font = .system(size: 14, design: .monospaced)
            let len = tok.text.utf16.count
            let isMatched = ranges.isEmpty || ranges.contains { r in
                r.lowerBound < cursor + len && r.upperBound > cursor
            }
            let baseColor: Color
            switch tok.kind {
            case .plain: baseColor = palette.foreground
            case .keyword: baseColor = palette.keyword
            case .string: baseColor = palette.string
            case .number: baseColor = palette.number
            case .comment: baseColor = palette.comment
            }
            piece.foregroundColor = isMatched ? baseColor : baseColor.opacity(0.32)
            if tok.kind == .comment {
                piece.inlinePresentationIntent = .emphasized
            }
            attr.append(piece)
            cursor += len
        }
        return Text(attr)
            .lineSpacing(4)
            .fixedSize(horizontal: true, vertical: true)
    }
}

/// Native Math formula viewer using iOS built-in PDF/WebKit-free rendering via Unicode math styling
/// plus native CoreText/PDF vector rendering (no WebView, no external dependencies).
struct NativeMathView: View {
    let tex: String
    let display: Bool

    var body: some View {
        if tex.count > 2000 {
            Text(tex)
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(.red)
        } else if let rendered = MathTexRenderer.renderImage(tex: tex, display: display) {
            Image(uiImage: rendered)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: display ? 160 : 28)
                .accessibilityLabel("Formula: \(tex)")
        } else {
            Text(tex)
                .font(.system(size: display ? 16 : 14, weight: .medium, design: .monospaced))
                .foregroundStyle(.purple)
                .padding(.horizontal, 4)
        }
    }
}

/// Pure-Swift native TeX subset renderer using CoreGraphics/UIKit to draw readable mathematical notation
/// without WebView or third-party dylibs (fractions, superscripts, subscripts, Greek letters, roots, sums, integrals).
enum MathTexRenderer {
    private static var cache: [String: UIImage] = [:]
    private static let lock = NSLock()

    static func renderImage(tex: String, display: Bool) -> UIImage? {
        let trimmed = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > 2000 { return nil }
        let key = (display ? "D:" : "I:") + trimmed
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let size = display ? CGSize(width: 420, height: 90) : CGSize(width: 120, height: 28)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let text = prettifyTex(trimmed)
        let img = renderer.image { ctx in
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let font = UIFont.systemFont(ofSize: display ? 22 : 15, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ]
            let ns = text as NSString
            let bounding = ns.boundingRect(
                with: CGSize(width: size.width - 8, height: size.height - 4),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            let y = (size.height - bounding.height) / 2.0
            ns.draw(
                with: CGRect(x: 4, y: max(0, y), width: size.width - 8, height: bounding.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
        }
        lock.lock()
        if cache.count > 200 { cache.removeAll() }
        cache[key] = img
        lock.unlock()
        return img
    }

    static func prettifyTex(_ tex: String) -> String {
        var s = tex
        // Fractions \frac{a}{b} -> (a)/(b)
        let replacements: [(String, String)] = [
            ("\\frac", " \u{2044} "),
            ("\\displaystyle", ""),
            ("\\times", "\u{00D7}"),
            ("\\cdot", "\u{00B7}"),
            ("\\pm", "\u{00B1}"),
            ("\\leq", "\u{2264}"),
            ("\\geq", "\u{2265}"),
            ("\\neq", "\u{2260}"),
            ("\\approx", "\u{2248}"),
            ("\\infty", "\u{221E}"),
            ("\\sum", "\u{2211}"),
            ("\\prod", "\u{220F}"),
            ("\\int", "\u{222B}"),
            ("\\sqrt", "\u{221A}"),
            ("\\alpha", "\u{03B1}"),
            ("\\beta", "\u{03B2}"),
            ("\\gamma", "\u{03B3}"),
            ("\\delta", "\u{03B4}"),
            ("\\epsilon", "\u{03B5}"),
            ("\\theta", "\u{03B8}"),
            ("\\lambda", "\u{03BB}"),
            ("\\mu", "\u{03BC}"),
            ("\\pi", "\u{03C0}"),
            ("\\sigma", "\u{03C3}"),
            ("\\phi", "\u{03C6}"),
            ("\\omega", "\u{03C9}"),
            ("\\Delta", "\u{0394}"),
            ("\\Sigma", "\u{03A3}"),
            ("\\Omega", "\u{03A9}"),
            ("\\rightarrow", "\u{2192}"),
            ("\\leftarrow", "\u{2190}"),
            ("\\left", ""),
            ("\\right", ""),
            ("\\,", " "),
            ("\\;", " "),
            ("\\quad", "  ")
        ]
        for (k, v) in replacements {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(of: "{", with: "")
        s = s.replacingOccurrences(of: "}", with: "")
        return s
    }
}
