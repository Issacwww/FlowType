import Foundation

enum TermList {
    private struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func parse(_ text: String) throws -> [String] {
        enum State { case plain, quoted, closed, trailing }
        var state = State.plain
        var terms: [String] = [], field = ""
        var line = 1, firstRowCount: Int?

        func finishField() throws {
            let term = field.trimmingCharacters(in: .whitespacesAndNewlines)
            field = ""
            state = .plain
            guard !term.isEmpty else { return }
            guard term.count <= 48 else {
                throw Invalid(message: L("第 \(line) 行的词条超过 48 个字符。",
                                         "Line \(line) contains an entry longer than 48 characters."))
            }
            guard !term.contains("<|"), !term.contains("|>"), !term.contains("\0") else {
                throw Invalid(message: L("第 \(line) 行的词条含有不支持的特殊标记。",
                                         "Line \(line) contains an unsupported marker."))
            }
            terms.append(term)
        }

        for ch in text.drop(while: { $0 == "\u{FEFF}" }) {
            if state == .quoted {
                if ch == "\"" { state = .closed } else { field.append(ch) }
            } else if ch == "," || ch == "，" || ch == "\t" || ch.isNewline {
                try finishField()
                if ch.isNewline, firstRowCount == nil, !terms.isEmpty { firstRowCount = terms.count }
            } else if ch == "\"", state == .closed {
                field.append(ch) // A doubled quote inside a quoted field.
                state = .quoted
            } else if state == .closed || state == .trailing {
                guard ch.isWhitespace else {
                    throw Invalid(message: L("第 \(line) 行的引号后缺少分隔符。",
                                             "Line \(line) needs a separator after the closing quote."))
                }
                state = .trailing
            } else if ch == "\"" {
                guard field.allSatisfy(\.isWhitespace) else {
                    throw Invalid(message: L("第 \(line) 行的引号应放在词条开头。",
                                             "Line \(line) has a quote in the middle of an entry."))
                }
                field = ""
                state = .quoted
            } else {
                field.append(ch)
            }
            if ch.isNewline { line += 1 }
        }
        guard state != .quoted else {
            throw Invalid(message: L("第 \(line) 行的引号未闭合。", "Line \(line) is missing a closing quote."))
        }
        try finishField()
        if firstRowCount == 1, terms.count > 1,
           ["词汇", "词条", "术语", "词语", "word", "words", "term", "terms", "vocabulary"]
            .contains(terms[0].lowercased()) {
            terms.removeFirst()
        }
        return terms
    }

    static func merge(_ input: [String], into existing: [String]) -> [String] {
        var seen = Set<String>()
        return (existing + input).reversed().filter { seen.insert($0.lowercased()).inserted }.reversed()
    }
}
