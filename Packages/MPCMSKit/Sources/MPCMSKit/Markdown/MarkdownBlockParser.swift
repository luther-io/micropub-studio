import Foundation

public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String?, code: String)
    case blockquote([MarkdownBlock])
    case unorderedList([String])
    case orderedList(start: Int, items: [String])
    case thematicBreak
    case image(alt: String, url: URL)
}

public enum MarkdownBlockParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        return parseLines(lines)
    }

    private static func parseLines(_ lines: [String]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // Fenced code block (``` or ~~~)
            if let fence = matchFenceStart(trimmed) {
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence.marker),
                       candidate.allSatisfy({ $0 == fence.char })
                    {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // ATX Heading (# to ######)
            if let heading = matchHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            // Thematic break (---, ***, ___)
            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                index += 1
                continue
            }

            // Standalone Markdown image: ![alt](https://...)
            if let image = matchStandaloneImage(trimmed) {
                blocks.append(.image(alt: image.alt, url: image.url))
                index += 1
                continue
            }

            // Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let qt = lines[index].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    var stripped = String(qt.dropFirst())
                    if stripped.hasPrefix(" ") {
                        stripped = String(stripped.dropFirst())
                    }
                    quoteLines.append(stripped)
                    index += 1
                }
                blocks.append(.blockquote(parseLines(quoteLines)))
                continue
            }

            // Unordered list (- , * , + )
            if matchUnorderedListItem(trimmed) != nil {
                var items: [String] = []
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = matchUnorderedListItem(t) else { break }
                    items.append(item)
                    index += 1
                }
                blocks.append(.unorderedList(items))
                continue
            }

            // Ordered list (1. , 2. ...)
            if let first = matchOrderedListItem(trimmed) {
                let start = first.number
                var items: [String] = [first.text]
                index += 1
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let next = matchOrderedListItem(t) else { break }
                    items.append(next.text)
                    index += 1
                }
                blocks.append(.orderedList(start: start, items: items))
                continue
            }

            // Paragraph
            var paragraphLines: [String] = [line]
            index += 1
            while index < lines.count {
                let nextLine = lines[index]
                let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty
                    || matchFenceStart(nextTrimmed) != nil
                    || matchHeading(nextTrimmed) != nil
                    || isThematicBreak(nextTrimmed)
                    || matchStandaloneImage(nextTrimmed) != nil
                    || nextTrimmed.hasPrefix(">")
                    || matchUnorderedListItem(nextTrimmed) != nil
                    || matchOrderedListItem(nextTrimmed) != nil
                {
                    break
                }
                paragraphLines.append(nextLine)
                index += 1
            }
            blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
        }

        return blocks
    }

    private static func matchFenceStart(_ line: String) -> (marker: String, char: Character, language: String?)? {
        for char: Character in ["`", "~"] {
            let prefix = String(repeating: char, count: 3)
            if line.hasPrefix(prefix) {
                var count = 0
                for c in line {
                    if c == char { count += 1 } else { break }
                }
                let marker = String(repeating: char, count: count)
                let rest = String(line.dropFirst(count)).trimmingCharacters(in: .whitespaces)
                return (marker, char, rest.isEmpty ? nil : rest)
            }
        }
        return nil
    }

    private static func matchHeading(_ line: String) -> (level: Int, text: String)? {
        var hashes = 0
        for char in line {
            if char == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let remainder = line.dropFirst(hashes)
        guard remainder.first == " " else { return nil }
        var text = String(remainder).trimmingCharacters(in: .whitespaces)
        // Strip optional closing hashes
        while text.hasSuffix("#") {
            let candidate = text.dropLast()
            if candidate.last == " " || candidate.last == "#" {
                text = String(candidate)
            } else {
                break
            }
        }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let stripped = line.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        return (first == "-" || first == "*" || first == "_") && stripped.allSatisfy { $0 == first }
    }

    private static func matchStandaloneImage(_ line: String) -> (alt: String, url: URL)? {
        guard line.hasPrefix("!["), line.hasSuffix(")"),
              let midRange = line.range(of: "](")
        else {
            return nil
        }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<midRange.lowerBound])
        let urlPart = String(line[midRange.upperBound..<line.index(before: line.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: urlPart),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }
        return (alt, url)
    }

    private static func matchUnorderedListItem(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func matchOrderedListItem(_ line: String) -> (number: Int, text: String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, let num = Int(digits), idx < line.endIndex else { return nil }
        let sep = line[idx]
        guard sep == "." || sep == ")" else { return nil }
        let afterSep = line.index(after: idx)
        guard afterSep < line.endIndex, line[afterSep] == " " else { return nil }
        let text = String(line[line.index(after: afterSep)...])
        return (num, text)
    }
}
