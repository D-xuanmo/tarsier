import SwiftUI
import AppKit

/// Release Notes Markdown 预处理与块级解析工具（无第三方依赖，适配 GitHub Releases 格式）
enum ReleaseNotesFormatter {
    enum Block: Identifiable, Equatable {
        case heading(id: Int, level: Int, text: String)
        case bullet(id: Int, level: Int, text: String)
        case numbered(id: Int, index: String, level: Int, text: String)
        case blockquote(id: Int, text: String)
        case codeBlock(id: Int, language: String?, code: String)
        case divider(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .bullet(let id, _, _),
                 .numbered(let id, _, _, _),
                 .blockquote(let id, _),
                 .codeBlock(let id, _, _),
                 .divider(let id),
                 .paragraph(let id, _):
                return id
            }
        }
    }

    /// 去除 Release 自动附加的安装说明与 SHA256 校验区块，保留核心更新说明
    static func cleanedMarkdown(from raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else { return "" }

        let lines = normalized.components(separatedBy: "\n")
        for idx in lines.indices {
            if isHorizontalRule(lines[idx]) {
                let tail = lines[(idx + 1)...].joined(separator: "\n")
                let lowerTail = tail.lowercased()
                if lowerTail.contains("安装说明")
                    || lowerTail.contains("sha256")
                    || lowerTail.contains("xattr -cr")
                    || lowerTail.contains("### installation") {
                    let main = lines[..<idx].joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return main
                }
            }
        }

        return normalized
    }

    static func parseBlocks(from raw: String) -> [Block] {
        let cleaned = cleanedMarkdown(from: raw)
        guard !cleaned.isEmpty else { return [] }

        let lines = cleaned.components(separatedBy: "\n")
        var blocks: [Block] = []
        var nextID = 0
        var i = 0

        func takeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. 围栏代码块 (``` 或 ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fenceChar = trimmed.first!
                let fencePrefix = String(repeating: fenceChar, count: 3)
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let currentTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if currentTrimmed.hasPrefix(fencePrefix) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                let code = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !code.isEmpty {
                    blocks.append(.codeBlock(id: takeID(), language: lang.isEmpty ? nil : lang, code: code))
                }
                continue
            }

            // 2. 分隔线 (--- / *** / ___)
            if isHorizontalRule(trimmed) {
                blocks.append(.divider(id: takeID()))
                i += 1
                continue
            }

            // 3. 标题 (# ~ ####)
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(id: takeID(), level: heading.level, text: heading.text))
                i += 1
                continue
            }

            // 4. 引用块 (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var content = String(qTrimmed.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                let quoteText = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !quoteText.isEmpty {
                    blocks.append(.blockquote(id: takeID(), text: quoteText))
                }
                continue
            }

            // 5. 无序列表 (- / * / +)
            if let bullet = parseBullet(line) {
                var textParts = [bullet.text]
                let baseIndent = bullet.indent
                i += 1
                while i < lines.count {
                    let nextLine = lines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty { break }
                    if isBlockBoundary(nextLine) { break }
                    let nextIndent = leadingIndentWidth(nextLine)
                    if nextIndent > baseIndent {
                        textParts.append(nextTrimmed)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bullet(id: takeID(), level: bullet.level, text: textParts.joined(separator: " ")))
                continue
            }

            // 6. 有序列表 (1. / 2.)
            if let numbered = parseOrderedItem(line) {
                var textParts = [numbered.text]
                let baseIndent = numbered.indent
                i += 1
                while i < lines.count {
                    let nextLine = lines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty { break }
                    if isBlockBoundary(nextLine) { break }
                    let nextIndent = leadingIndentWidth(nextLine)
                    if nextIndent > baseIndent {
                        textParts.append(nextTrimmed)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.numbered(id: takeID(), index: numbered.index, level: numbered.level, text: textParts.joined(separator: " ")))
                continue
            }

            // 7. 普通段落（合并连续非边界行）
            var paraLines: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let nextLine = lines[i]
                let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty || isBlockBoundary(nextLine) {
                    break
                }
                paraLines.append(nextTrimmed)
                i += 1
            }
            blocks.append(.paragraph(id: takeID(), text: paraLines.joined(separator: "\n")))
        }

        return blocks
    }

    private static func leadingIndentWidth(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 2 }
            else { break }
        }
        return count
    }

    private static func isHorizontalRule(_ rawLine: String) -> Bool {
        let stripped = rawLine.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy({ $0 == "-" })
            || stripped.allSatisfy({ $0 == "*" })
            || stripped.allSatisfy({ $0 == "_" })
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 }
            else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private static func parseBullet(_ line: String) -> (indent: Int, level: Int, text: String)? {
        let indent = leadingIndentWidth(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return nil }
        let first = trimmed.first!
        guard first == "-" || first == "*" || first == "+" else { return nil }
        let secondIndex = trimmed.index(after: trimmed.startIndex)
        guard trimmed[secondIndex] == " " || trimmed[secondIndex] == "\t" else { return nil }
        var text = String(trimmed[trimmed.index(after: secondIndex)...]).trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
            text = "✓ " + String(text.dropFirst(4))
        } else if text.hasPrefix("[ ] ") {
            text = "○ " + String(text.dropFirst(4))
        }
        guard !text.isEmpty else { return nil }
        let level = min(2, indent / 2)
        return (indent, level, text)
    }

    private static func parseOrderedItem(_ line: String) -> (indent: Int, level: Int, index: String, text: String)? {
        let indent = leadingIndentWidth(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var digitCount = 0
        for ch in trimmed {
            if ch.isNumber { digitCount += 1 }
            else { break }
        }
        guard digitCount > 0, digitCount <= 3 else { return nil }
        let dotIdx = trimmed.index(trimmed.startIndex, offsetBy: digitCount)
        guard dotIdx < trimmed.endIndex, trimmed[dotIdx] == "." || trimmed[dotIdx] == ")" else { return nil }
        let afterDot = trimmed.index(after: dotIdx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " || trimmed[afterDot] == "\t" else { return nil }
        let numberStr = String(trimmed[..<dotIdx])
        let text = String(trimmed[trimmed.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let level = min(2, indent / 2)
        return (indent, level, numberStr, text)
    }

    private static func isBlockBoundary(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
        if trimmed.hasPrefix(">") { return true }
        if isHorizontalRule(trimmed) { return true }
        if parseHeading(trimmed) != nil { return true }
        if parseBullet(line) != nil { return true }
        if parseOrderedItem(line) != nil { return true }
        return false
    }
}

/// 渲染 GitHub Release Notes 的原生 Markdown 视图（支持标题、列表、加粗、斜体、行内代码胶囊、代码块、引用与可点击链接）
struct ReleaseNotesMarkdownView: View {
    @Environment(\.colorScheme) private var colorScheme

    let markdown: String
    var compact: Bool = false
    var maxBlocks: Int? = nil

    private static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    private var bodyFontSize: CGFloat {
        compact ? 11.5 : 12.5
    }

    private var blockSpacing: CGFloat {
        compact ? 6 : 9
    }

    private var blocks: [ReleaseNotesFormatter.Block] {
        let all = ReleaseNotesFormatter.parseBlocks(from: markdown)
        if let maxBlocks, all.count > maxBlocks {
            return Array(all.prefix(maxBlocks))
        }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: ReleaseNotesFormatter.Block) -> some View {
        switch block {
        case .heading(_, let level, let text):
            let size: CGFloat = {
                switch level {
                case 1: return compact ? 13.5 : 15
                case 2: return compact ? 12.5 : 14
                default: return compact ? 12 : 13
                }
            }()
            Text(inlineAttributed(text, baseSize: size, isHeading: true))
                .lineSpacing(2)
                .padding(.top, block.id == 0 ? 0 : (compact ? 3 : 5))
                .fixedSize(horizontal: false, vertical: true)

        case .bullet(_, let level, let text):
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(level == 0 ? TarsierPalette.accent.opacity(0.85) : Color.secondary.opacity(0.6))
                    .frame(width: level == 0 ? 4.5 : 3.5, height: level == 0 ? 4.5 : 3.5)
                    .padding(.top, compact ? 5 : 6)
                Text(inlineAttributed(text, baseSize: bodyFontSize))
                    .lineSpacing(compact ? 2.5 : 3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 14)

        case .numbered(_, let index, let level, let text):
            HStack(alignment: .top, spacing: 6) {
                Text("\(index).")
                    .font(.system(size: bodyFontSize - 0.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.accent)
                    .frame(minWidth: 16, alignment: .trailing)
                    .padding(.top, 0.5)
                Text(inlineAttributed(text, baseSize: bodyFontSize))
                    .lineSpacing(compact ? 2.5 : 3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 14)

        case .blockquote(_, let text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(TarsierPalette.accent.opacity(0.55))
                    .frame(width: 2.5)
                Text(inlineAttributed(text, baseSize: bodyFontSize - 0.5, muted: true))
                    .lineSpacing(compact ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

        case .codeBlock(_, _, let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: compact ? 10.5 : 11.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .background(
                TarsierPalette.subtleSurface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
            )

        case .divider:
            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)
                .padding(.vertical, 2)

        case .paragraph(_, let text):
            Text(inlineAttributed(text, baseSize: bodyFontSize))
                .lineSpacing(compact ? 2.5 : 3.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inlineAttributed(
        _ raw: String,
        baseSize: CGFloat,
        isHeading: Bool = false,
        muted: Bool = false
    ) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace

        var attributed: AttributedString
        if let parsed = try? AttributedString(markdown: raw, options: options) {
            attributed = parsed
        } else {
            attributed = AttributedString(raw)
        }

        let baseColor: Color = {
            if isHeading { return .primary }
            if muted { return .secondary }
            return Color.primary.opacity(colorScheme == .dark ? 0.86 : 0.82)
        }()

        let codeForeground: Color = colorScheme == .dark
            ? Color(red: 0.78, green: 0.87, blue: 1.0)
            : Color(red: 0.13, green: 0.32, blue: 0.64)
        let codeBackground: Color = colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color(red: 0.08, green: 0.18, blue: 0.38).opacity(0.068)

        // 先收集所有 run 的范围与意图，再统一应用样式，避免遍历中修改索引
        struct RunSnapshot {
            let range: Range<AttributedString.Index>
            let intent: InlinePresentationIntent?
            let hasLink: Bool
        }

        let snapshots: [RunSnapshot] = attributed.runs.map { run in
            RunSnapshot(
                range: run.range,
                intent: run.inlinePresentationIntent,
                hasLink: run.link != nil
            )
        }

        attributed.font = .system(size: baseSize, weight: isHeading ? .semibold : .regular)
        attributed.foregroundColor = baseColor

        for snap in snapshots {
            if let intent = snap.intent {
                if intent.contains(.code) {
                    attributed[snap.range].font = .system(
                        size: max(10, baseSize - 0.8),
                        weight: .medium,
                        design: .monospaced
                    )
                    attributed[snap.range].foregroundColor = codeForeground
                    attributed[snap.range].backgroundColor = codeBackground
                } else {
                    let isBold = intent.contains(.stronglyEmphasized)
                    let isItalic = intent.contains(.emphasized)
                    if isBold && isItalic {
                        attributed[snap.range].font = .system(size: baseSize, weight: .semibold).italic()
                        attributed[snap.range].foregroundColor = .primary
                    } else if isBold {
                        attributed[snap.range].font = .system(size: baseSize, weight: .semibold)
                        attributed[snap.range].foregroundColor = .primary
                    } else if isItalic {
                        attributed[snap.range].font = .system(size: baseSize, weight: isHeading ? .semibold : .regular).italic()
                    }
                    if intent.contains(.strikethrough) {
                        attributed[snap.range].strikethroughStyle = .single
                    }
                }
            }

            if snap.hasLink {
                attributed[snap.range].foregroundColor = TarsierPalette.accent
            }
        }

        // 自动识别并高亮纯文本裸链接（如 **Full Changelog**: https://...）
        if let detector = Self.linkDetector {
            let fullString = String(attributed.characters)
            let fullNSRange = NSRange(fullString.startIndex..<fullString.endIndex, in: fullString)
            for match in detector.matches(in: fullString, options: [], range: fullNSRange) {
                guard let url = match.url,
                      let swiftRange = Range(match.range, in: fullString),
                      let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                      let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
                    continue
                }
                let attrRange = lower..<upper
                let skip = attributed[attrRange].runs.contains { run in
                    run.link != nil || (run.inlinePresentationIntent?.contains(.code) == true)
                }
                if !skip {
                    attributed[attrRange].link = url
                    attributed[attrRange].foregroundColor = TarsierPalette.accent
                }
            }
        }

        return attributed
    }
}
