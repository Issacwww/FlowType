import Foundation

@main
struct TermListTests {
    static func main() throws {
        func check(_ input: String, _ expected: [String]) throws {
            let actual = try TermList.parse(input)
            precondition(actual == expected)
        }
        try check(" \t,\n，\r\n", [])
        try check(" 词汇 ", ["词汇"])
        try check("Word, Swift\n词汇", ["Word", "Swift", "词汇"])
        try check("\u{FEFF}\"词汇\"\r\n  FlowType  ，飞书\tQwen3 ASR\n中  英", ["FlowType", "飞书", "Qwen3 ASR", "中  英"])
        try check("\nTerms\n \"Smith, Jane\" ,\"甲，乙\",\"\"\"ASR\"\" 记录\",,",
                  ["Smith, Jane", "甲，乙", "\"ASR\" 记录"])
        try check("\"a\tb\"\n\"two\nlines\"", ["a\tb", "two\nlines"])
        let full = String(repeating: "👩‍💻", count: 48)
        try check(full, [full])
        for (locale, prefix) in [("zh-Hans", "第 2 行"), ("en", "Line 2 ")] {
            L10n.apply(locale)
            try check("词汇\n飞书,FlowType", ["飞书", "FlowType"])
            for invalid in [full + "a", "<|eot|>", "foo|>", "x\0y", "\"abc", "ab\"c", "\"a\"b", "\"a\" \"b\""] {
                do {
                    _ = try TermList.parse("有效词条\n" + invalid)
                    preconditionFailure("Expected a localized validation error")
                } catch {
                    precondition(error.localizedDescription.hasPrefix(prefix))
                }
            }
        }
        let merged = TermList.merge(["swift", "飞书", "MLX", "Swift", "mlx"],
                                    into: ["SWIFT", "飞书", "FlowType", "FLOWTYPE", "Qwen3 ASR"])
        precondition(merged == ["FLOWTYPE", "Qwen3 ASR", "飞书", "Swift", "mlx"])
        precondition(TermList.merge(["a  b"], into: ["a b"]) == ["a b", "a  b"])
        print("PASS term list CSV, BOM, headers, localized validation and latest spelling")
    }
}
