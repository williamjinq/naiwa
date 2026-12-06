import SwiftUI

/// Splits one of Naiwa's replies the way it's shown: a few chat bubbles (one per paragraph, like a
/// friend sending several texts). Older replies may end with a `<choices>` block from a retired
/// feature; it's dropped.
enum ReplyParts {
    struct Parsed: Equatable {
        var bubbles: [String]
        var plainText: String { bubbles.joined(separator: "\n\n") }
    }

    static func parse(_ raw: String) -> Parsed {
        var body = raw
        if let open = raw.range(of: "<choices>") {
            body = String(raw[..<open.lowerBound])
        }
        return Parsed(bubbles: split(body))
    }

    /// Blank-line-separated paragraphs, except that a list, table or code block stays with the line
    /// that introduces it, and a heading stays with what follows.
    static func split(_ text: String) -> [String] {
        var chunks: [String] = []
        var current: [Substring] = []
        var inFence = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle() }
            if trimmed.isEmpty && !inFence {
                if !current.isEmpty { chunks.append(current.joined(separator: "\n")); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }

        var bubbles: [String] = []
        for chunk in chunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let last = bubbles.last, belongsToPrevious(trimmed, previous: last) {
                bubbles[bubbles.count - 1] = last + "\n\n" + trimmed
            } else {
                bubbles.append(trimmed)
            }
        }
        return bubbles
    }

    private static func belongsToPrevious(_ chunk: String, previous: String) -> Bool {
        let first = chunk.prefix(while: { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("- ") || first.hasPrefix("* ") || first.hasPrefix("+ ") || first.hasPrefix("|") || first.hasPrefix("```") { return true }
        if first.range(of: #"^\d+[.)、]\s"#, options: .regularExpression) != nil { return true }
        let lastLine = previous.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if lastLine.hasSuffix("：") || lastLine.hasSuffix(":") { return true }
        if lastLine.hasPrefix("#") && !previous.contains("\n") { return true }
        return false
    }
}
